#import "MBNotesStore.h"
#import "MBNotesDatabase.h"

NSNotificationName const MBNotesChanged = @"StrataNotesChanged";
NSNotificationName const MBNotesEdited = @"StrataNotesEdited";
NSNotificationName const MBNotesSaveFailed = @"StrataNotesSaveFailed";

@interface MBNotesStore ()
@property (strong) MBNotesDatabase* database;
@property (strong) NSMutableArray* records;
@property (strong) NSMutableSet* unsavedInitialNotes;
@property (strong) NSMutableSet* pendingFiles;
@property (strong) NSTimer* fileTimer;
@end

@implementation MBNotesStore

- (instancetype) initWithRoot:(NSURL *)root username:(NSString *)username error:(NSError **)error
{
	self = [super init];
	if (self) {
		_username = [username copy] ?: @"";
		_log = [[MBSyncLog alloc] initWithRoot:root];
		_database = [[MBNotesDatabase alloc] initWithRoot:root error:error];
		if (!_database) {
			[_log recordError:error ? *error : nil operation:@"Opening the notes database"];
			return nil;
		}
		_records = [[_database notesForUser:_username] mutableCopy];
		if (!_records) {
			[_log recordError:_database.lastError operation:@"Loading local notes"];
			if (error) {
				*error = _database.lastError;
			}
			return nil;
		}
		_notebooks = [_database notebooksForUser:_username];
		_pendingFiles = [NSMutableSet set];
		__weak typeof(self) weak_self = self;
		NSArray* mappings = [_database fileMappings];
		if (!mappings) {
			[_log recordError:_database.lastError operation:@"Loading Markdown filenames"];
			if (error) {
				*error = _database.lastError;
			}
			return nil;
		}
		_folder = [[MBNotesFolder alloc] initWithRoot:root mappings:mappings changeHandler:^(NSSet* names) {
			if (names) {
				[weak_self importFiles:names];
			}
			else {
				[weak_self scanForExternalEdits];
			}
		} error:error];
		if (!_folder) {
			[_log recordError:error ? *error : nil operation:@"Opening the Notes folder"];
			return nil;
		}
		if (!_folder.watching) {
			[_log record:@"Error — File monitoring unavailable. Checking for edits on refresh."];
		}
		[self reconcileFiles];
	}
	return self;
}

- (NSArray *) notes
{
	return [self.records copy];
}

- (void) saveEditorSession:(NSDictionary *)session
{
	[self.database saveEditorSession:session username:self.username];
}

- (NSDictionary *) editorSession
{
	return [self.database editorSessionForUser:self.username];
}

- (NSString *) syncCheckpoint
{
	return [self.database syncCheckpointForUser:self.username];
}

- (void) saveSyncCheckpoint:(NSString *)checkpoint
{
	if (![self.database saveSyncCheckpoint:checkpoint username:self.username]) {
		[self.log record:@"Could not cache the sync checkpoint"];
	}
}

- (NSNumber *) defaultNotebookID
{
	return [self defaultNotebookIDForNotebooks:self.notebooks];
}

- (NSNumber *) defaultNotebookIDForNotebooks:(NSArray *)notebooks
{
	// Imported folders have temporary negative IDs and are never the default.
	NSNumber* first = nil;
	for (NSDictionary* item in notebooks) {
		NSNumber* notebookID = item[@"id"];
		if (notebookID.longLongValue > 0) {
			if ([item[@"title"] isEqual:@"Notebook"]) {
				return notebookID;
			}
			first = first ?: notebookID;
		}
	}
	return first;
}

- (NSArray *) initialDownloadIDsForNotebooks:(NSArray *)notebooks
{
	// A retry can already have the notebook list. Only cached server notes
	// and unconfirmed creates need to wait for the complete merge.
	for (MBNote* note in self.records) {
		if (note.noteID || note.pendingCreate) {
			return nil;
		}
	}
	// Download the default notebook first without changing menu shortcuts.
	NSNumber* defaultID = [self defaultNotebookIDForNotebooks:notebooks];
	NSMutableArray* ids = [[notebooks valueForKey:@"id"] mutableCopy];
	NSUInteger index = [ids indexOfObject:defaultID];
	if (index != NSNotFound && index != 0) {
		[ids removeObjectAtIndex:index];
		[ids insertObject:defaultID atIndex:0];
	}
	return ids;
}

- (BOOL) connectAccount:(NSString *)username
{
	if (self.username.length || !username.length || ![self flush]) {
		return NO;
	}
	NSArray* cached = [self.database notesForUser:username];
	if (!cached || ![self.database claimLocalNotesForUser:username]) {
		return NO;
	}
	// Keep the same objects in both editors across the first sign-in.
	_username = [username copy];
	for (MBNote* note in self.records) {
		note.needsSync = YES;
	}
	[self.records addObjectsFromArray:cached];
	_notebooks = [self.database notebooksForUser:username];
	[self reconcileFiles];
	[self notifyChange:nil];
	return YES;
}

- (void) notifyChange:(MBNote *)note
{
	[[NSNotificationCenter defaultCenter] postNotificationName:MBNotesChanged object:self userInfo:note ? @{ @"note": note } : nil];
}

- (void) reportError:(NSError *)error
{
	if (!_saveError) {
		_saveError = error ?: [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:nil];
		[self.log recordError:_saveError operation:@"Saving local notes"];
		[[NSNotificationCenter defaultCenter] postNotificationName:MBNotesSaveFailed object:self];
	}
}

- (BOOL) saveNote:(MBNote *)note
{
	// A local change makes a first-page note durable even if a later page fails.
	[self.unsavedInitialNotes removeObject:note];
	if (![self.database saveNote:note username:self.username]) {
		[self reportError:self.database.lastError];
		[self.pendingFiles addObject:note];
		return NO;
	}
	if (note.isDeleted || ![note.fileDigest isEqual:[MBNote digestForText:note.text]] || [self.folder needsRename:note]) {
		[self.pendingFiles addObject:note];
		if (!self.fileTimer.valid) {
			__weak typeof(self) weak_self = self;
			self.fileTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:NO block:^(NSTimer* timer) {
				[weak_self flush];
			}];
		}
	}
	return YES;
}

- (BOOL) flush
{
	[self.fileTimer invalidate];
	_saveError = nil;
	NSArray* pending = self.pendingFiles.allObjects;
	[self.folder checkForRenames:pending];
	for (MBNote* note in pending) {
		NSError* error = nil;
		BOOL ok = note.isDeleted ? [self.folder removeNote:note error:&error] : [self.folder writeNote:note error:&error];
		if (!ok) {
			[self reportError:error];
			continue;
		}
		note.fileDigest = note.isDeleted ? nil : [MBNote digestForText:note.text];
		if (![self.database saveNote:note username:self.username]) {
			[self reportError:self.database.lastError];
			continue;
		}
		[self.pendingFiles removeObject:note];
	}
	return self.pendingFiles.count == 0;
}

- (void) noteEdited:(MBNote *)note
{
	[self saveNote:note];
	[self notifyChange:note];
	[[NSNotificationCenter defaultCenter] postNotificationName:MBNotesEdited object:self];
}

- (MBNote *) newNoteInNotebook:(NSNumber *)notebookID
{
	return [self newNoteInNotebook:notebookID text:@""];
}

- (MBNote *) newNoteInNotebook:(NSNumber *)notebookID text:(NSString *)text
{
	MBNote* note = [[MBNote alloc] init];
	note.notebookID = notebookID;
	note.text = text;
	note.needsSync = text.length > 0;
	[self.records insertObject:note atIndex:0];
	[self noteEdited:note];
	return note;
}

- (MBNote *) importNotes:(MBNoteImport *)source notebookID:(NSNumber *)notebookID error:(NSError **)error
{
	NSArray* books = self.notebooks;
	if (source.folderName) {
		// Micro.blog IDs are positive. Keep the folder together through launch,
		// offline edits and sign-in until the notebook receives its server ID.
		do {
			notebookID = @(-1 - (NSInteger)arc4random());
		} while ([[books valueForKey:@"id"] containsObject:notebookID]);
		books = [books arrayByAddingObject:@{ @"id": notebookID, @"title": source.folderName }];
	}
	else if (notebookID && ![[books valueForKey:@"id"] containsObject:notebookID]) {
		if (error) {
			*error = [NSError errorWithDomain:@"Strata" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"The selected notebook changed. Open the file again." }];
		}
		return nil;
	}

	// Commit the entire import before exposing it to the editors or sync.
	NSMutableArray* notes = [NSMutableArray array];
	for (NSString* text in source.texts) {
		MBNote* note = [[MBNote alloc] init];
		note.text = text;
		note.notebookID = notebookID;
		note.needsSync = YES;
		[notes addObject:note];
	}
	if (![self.database importNotes:notes notebooks:source.folderName ? books : nil username:self.username]) {
		if (error) {
			*error = self.database.lastError;
		}
		return nil;
	}
	_notebooks = books;
	[self.records addObjectsFromArray:notes];
	[self.pendingFiles addObjectsFromArray:notes];
	[self flush];
	[self notifyChange:nil];
	[[NSNotificationCenter defaultCenter] postNotificationName:MBNotesEdited object:self];
	return notes.lastObject;
}

- (BOOL) replaceLocalNotebookID:(NSNumber *)localID withID:(NSNumber *)serverID
{
	NSMutableArray* books = [self.notebooks mutableCopy];
	NSUInteger index = [[books valueForKey:@"id"] indexOfObject:localID];
	if (index == NSNotFound || localID.longLongValue >= 0 || serverID.longLongValue <= 0) {
		return NO;
	}
	books[index] = @{ @"id": serverID, @"title": books[index][@"title"] };
	if (![self.database replaceLocalNotebookID:localID withID:serverID notebooks:books username:self.username]) {
		[self reportError:self.database.lastError];
		return NO;
	}
	_notebooks = [books copy];
	for (MBNote* note in self.records) {
		if ([note.notebookID isEqual:localID]) {
			note.notebookID = serverID;
		}
	}
	[[NSNotificationCenter defaultCenter] postNotificationName:MBNotesChanged object:self userInfo:@{ @"localNotebook": localID, @"serverNotebook": serverID }];
	return YES;
}

- (void) editNote:(MBNote *)note text:(NSString *)text
{
	if (!note || note.isDeleted || [note.text isEqual:text] || ![self.records containsObject:note]) {
		return;
	}
	note.text = text;
	note.updatedAt = [NSDate date];
	note.needsSync = YES;
	note.hasExternalEdit = NO;
	[self noteEdited:note];
}

- (void) moveNote:(MBNote *)note toNotebookID:(NSNumber *)notebookID
{
	NSNumber* current = note.notebookID ?: self.defaultNotebookID;
	BOOL onServer = note.noteID || note.pendingCreate;
	if (!note || note.isDeleted || ![self.records containsObject:note] || current.longLongValue == notebookID.longLongValue ||
		(notebookID ? ![[self.notebooks valueForKey:@"id"] containsObject:notebookID] : self.defaultNotebookID != nil) ||
		(onServer && notebookID.longLongValue <= 0)) {
		return;
	}
	note.notebookID = notebookID;
	note.hasPendingMove = onServer;
	[self saveNote:note];
	[self notifyChange:nil];
	[[NSNotificationCenter defaultCenter] postNotificationName:MBNotesEdited object:self];
}

- (void) setPinned:(BOOL)pinned forNote:(MBNote *)note
{
	if (!note || note.isDeleted || note.isPinned == pinned || ![self.records containsObject:note]) {
		return;
	}
	// Pins only affect local ordering. Leave the modification date and sync flags alone.
	note.isPinned = pinned;
	[self saveNote:note];
	[self notifyChange:nil];
}

- (void) deleteNote:(MBNote *)note
{
	if (!note || note.isDeleted) {
		return;
	}
	note.isDeleted = YES;
	note.needsSync = YES;
	if (!note.noteID && !note.pendingCreate) {
		[self forgetNote:note];
	}
	else {
		[self noteEdited:note];
		[self flush];
	}
}

- (void) forgetNote:(MBNote *)note
{
	note.isDeleted = YES;
	NSError* error = nil;
	[self.folder checkForRenames:@[note]];
	if (![self.folder removeNote:note error:&error] || ![self.database removeNote:note]) {
		[self reportError:error ?: self.database.lastError];
		[self saveNote:note];
	}
	else {
		[self.pendingFiles removeObject:note];
		[self.records removeObject:note];
	}
	[self notifyChange:note];
}

- (void) reconcileFiles
{
	NSSet* names = [NSSet setWithArray:self.folder.filenames];
	[self importFiles:names];
	for (MBNote* note in self.records) {
		if (note.isDeleted || !note.filename || ![names containsObject:note.filename] ||
			[self.folder needsRename:note] || ![note.fileDigest isEqual:[MBNote digestForText:note.text]]) {
			[self.pendingFiles addObject:note];
		}
	}
	[self flush];
}

- (void) scanForExternalEdits
{
	[self importFiles:[NSSet setWithArray:self.folder.filenames]];
}

- (void) importFiles:(NSSet *)names
{
	NSDictionary* by_id = [NSDictionary dictionaryWithObjects:self.records forKeys:[self.records valueForKey:@"localID"]];
	NSDictionary* owners = [self.folder ownersForFilenames:names];
	for (NSString* name in owners) {
		id owner = owners[name];
		MBNote* note = by_id[owner];
		if (note.isDeleted || (owner != NSNull.null && !note)) {
			continue;
		}
		NSString* text = [self.folder readFile:name];
		if (!text) {
			continue;
		}
		BOOL existing = note != nil;
		if (!existing) {
			note = [[MBNote alloc] init];
		}
		BOOL renamed = ![note.filename isEqual:name];
		NSNumber* previousID = note.fileID;
		if (![self.folder trackFile:name forNote:note]) {
			continue;
		}
		if (renamed) {
			// An external name overrides title-based naming, even after restart.
			note.generatedStem = nil;
		}
		NSData* digest = [MBNote digestForText:text];
		if (existing && ([text isEqual:note.text] || [note.fileDigest isEqual:digest])) {
			if (renamed || ![previousID isEqual:note.fileID]) {
				[self saveNote:note];
			}
			continue;
		}
		if (existing && ![note.fileDigest isEqual:[MBNote digestForText:note.text]]) {
			// SQLite has a newer edit too. writeNote: keeps a conflict copy.
			[self.log record:@"Concurrent Markdown edit detected. Keeping a conflict copy."];
			[self.pendingFiles addObject:note];
			continue;
		}
		note.fileDigest = digest;
		if (existing) {
			[self.log record:@"Imported an external Markdown edit"];
			[self editNote:note text:text];
		}
		else {
			note.text = text;
			note.needsSync = text.length > 0;
			[self.records addObject:note];
			[self noteEdited:note];
		}
	}
}

- (BOOL) saveServerNotebooks:(NSArray *)notebooks
{
	for (NSDictionary* item in self.notebooks) {
		if ([item[@"id"] longLongValue] < 0) {
			notebooks = [notebooks arrayByAddingObject:item];
		}
	}
	if ([self.notebooks isEqual:notebooks]) {
		return YES;
	}
	if (![self.database saveNotebooks:notebooks username:self.username]) {
		[self reportError:self.database.lastError];
		return NO;
	}
	_notebooks = [notebooks copy];
	return YES;
}

- (BOOL) showInitialPage:(NSArray *)notes notebooks:(NSArray *)notebooks
{
	// The notebook list is complete. Cache it so edits made during the download
	// can still be opened in their notebook after a restart.
	if (![self saveServerNotebooks:notebooks]) {
		return NO;
	}
	self.unsavedInitialNotes = [NSMutableSet setWithArray:notes];
	[self.records addObjectsFromArray:notes];
	[self notifyChange:nil];
	return YES;
}

- (void) discardInitialPage
{
	if (self.unsavedInitialNotes.count) {
		for (MBNote* note in self.unsavedInitialNotes) {
			note.isDeleted = YES;
		}
		[self.records removeObjectsInArray:self.unsavedInitialNotes.allObjects];
		[self notifyChange:nil];
	}
	self.unsavedInitialNotes = nil;
}

- (BOOL) mergeNotes:(NSArray *)remote notebooks:(NSArray *)notebooks
{
	return [self mergeNotes:remote notebooks:notebooks preservingNoteIDs:nil];
}

- (BOOL) mergeNotes:(NSArray *)remote notebooks:(NSArray *)notebooks preservingNoteIDs:(NSSet *)preservedIDs
{
	// A full download or a complete ID list establishes which remote notes were deleted.
	if (![self saveServerNotebooks:notebooks]) {
		return NO;
	}
	NSMutableDictionary* existing = [NSMutableDictionary dictionary];
	NSMutableDictionary* pending = [NSMutableDictionary dictionary];
	for (MBNote* note in self.records) {
		if (note.noteID) {
			existing[note.noteID] = note;
		}
		else if (note.pendingCreate) {
			// An earlier create may have succeeded before its reply reached us.
			pending[[MBNote digestForText:note.pendingCreate]] = note;
		}
	}

	NSSet* notebookIDs = [NSSet setWithArray:[self.notebooks valueForKey:@"id"]];
	NSMutableSet* seen = [NSMutableSet set];
	for (MBNote* incoming in remote) {
		[seen addObject:incoming.noteID];
		MBNote* note = existing[incoming.noteID] ?: pending[incoming.serverDigest];
		if (note.isDeleted) {
			note.noteID = incoming.noteID;
			note.pendingCreate = nil;
		}
		// First-page objects are already in the editors. Comparing a local edit
		// against itself would incorrectly clear its pending upload.
		else if (note != incoming) {
			if (note.hasPendingMove && ![notebookIDs containsObject:note.notebookID]) {
				// The destination was deleted while offline. Keep the server location.
				note.hasPendingMove = NO;
			}
			BOOL was_dirty = note.needsSync;
			if (was_dirty && [note.text isEqual:incoming.text]) {
				note.needsSync = NO;
			}
			if (note.needsSync && note.noteID && ![note.text isEqual:incoming.text] &&
				(![note.serverDigest isEqual:incoming.serverDigest] || note.isEncrypted != incoming.isEncrypted || note.isShared != incoming.isShared)) {
				// Another client changed the same note. Keep the local version as a private copy.
				[self.log record:@"Sync conflict. Preserving the local edit as a private note."];
				note.noteID = nil;
				note.hasPendingMove = NO;
				note.serverDigest = nil;
				note.isShared = NO;
				note.sharedURL = nil;
				note.attachedBookISBN = nil;
				note.attachedBookTitle = nil;
				note.isEncrypted = YES;
				if (![self saveNote:note]) {
					return NO;
				}
				note = nil;
			}
			if (!note) {
				note = incoming;
				[self.records addObject:note];
			}
			else if (!note.pendingCreate && !note.hasPendingMove && !was_dirty && [note.serverDigest isEqual:incoming.serverDigest] && [note.notebookID isEqual:incoming.notebookID] &&
				note.isShared == incoming.isShared && note.isEncrypted == incoming.isEncrypted && [note.updatedAt isEqual:incoming.updatedAt] &&
				[note.sharedURL ?: @"" isEqual:incoming.sharedURL ?: @""] && [note.attachedBookISBN ?: @"" isEqual:incoming.attachedBookISBN ?: @""] &&
				[note.attachedBookTitle ?: @"" isEqual:incoming.attachedBookTitle ?: @""]) {
				continue;
			}
			else {
				[note applyServerNote:incoming];
			}
		}
		if (![self saveNote:note]) {
			return NO;
		}
	}

	self.unsavedInitialNotes = nil;
	// A remote delete can arrive before the file watcher reports a save.
	// Resolve the whole directory once so simultaneous renames are respected.
	for (MBNote* note in self.notes) {
		if (note.noteID && !note.isDeleted && ![seen containsObject:note.noteID] && ![preservedIDs containsObject:note.noteID]) {
			[self scanForExternalEdits];
			break;
		}
	}
	for (MBNote* note in self.notes) {
		// Unchanged and unreadable notes are both still present on the server.
		if ([preservedIDs containsObject:note.noteID]) {
			continue;
		}
		BOOL missingNotebook = note.notebookID && ![notebookIDs containsObject:note.notebookID];
		if (note.noteID && ![seen containsObject:note.noteID]) {
			if (note.isDeleted || (!note.needsSync && !note.hasExternalEdit && !note.hasPendingMove)) {
				[self forgetNote:note];
				continue;
			}
			[self.log record:@"Remote note deleted. Preserving local changes as a private note."];
			note.noteID = nil;
			if (note.hasPendingMove) {
				note.hasPendingMove = NO;
				note.needsSync = !note.hasExternalEdit;
			}
			note.serverDigest = nil;
			note.isShared = NO;
			note.sharedURL = nil;
			note.attachedBookISBN = nil;
			note.attachedBookTitle = nil;
			note.isEncrypted = YES;
		}
		else if (note.isDeleted && !note.noteID) {
			[self forgetNote:note];
			continue;
		}
		else if (!missingNotebook || note.noteID) {
			continue;
		}
		// Keep drafts and local edits, but never upload them to a deleted notebook.
		if (missingNotebook) {
			note.notebookID = nil;
			note.hasPendingMove = NO;
		}
		if (![self saveNote:note]) {
			return NO;
		}
	}
	[self notifyChange:nil];
	return [self flush];
}

@end
