#import "MBNotesStore.h"
#import "MBNotesDatabase.h"

NSNotificationName const MBNotesChanged = @"StrataNotesChanged";
NSNotificationName const MBNotesEdited = @"StrataNotesEdited";
NSNotificationName const MBNotesSaveFailed = @"StrataNotesSaveFailed";

@interface MBNotesStore ()
@property (strong) MBNotesDatabase* database;
@property (strong) NSMutableArray* records;
@property (strong) NSMutableSet* pendingFiles;
@property (strong) NSTimer* fileTimer;
@end

@implementation MBNotesStore

- (instancetype) initWithRoot:(NSURL *)root username:(NSString *)username error:(NSError **)error
{
	self = [super init];
	if (self) {
		_username = [username copy] ?: @"";
		_database = [[MBNotesDatabase alloc] initWithRoot:root error:error];
		if (!_database) {
			return nil;
		}
		_records = [[_database notesForUser:_username] mutableCopy];
		if (!_records) {
			if (error) {
				*error = _database.lastError;
			}
			return nil;
		}
		_notebooks = [_database notebooksForUser:_username];
		_pendingFiles = [NSMutableSet set];
		__weak typeof(self) weak_self = self;
		_folder = [[MBNotesFolder alloc] initWithRoot:root changeHandler:^(NSSet* ids) {
			[weak_self importFiles:ids];
		} error:error];
		if (!_folder) {
			return nil;
		}
		[self reconcileFiles];
	}
	return self;
}

- (NSArray *) notes
{
	return [self.records copy];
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
		[[NSNotificationCenter defaultCenter] postNotificationName:MBNotesSaveFailed object:self];
	}
}

- (BOOL) saveNote:(MBNote *)note
{
	if (![self.database saveNote:note username:self.username]) {
		[self reportError:self.database.lastError];
		[self.pendingFiles addObject:note];
		return NO;
	}
	if (note.isDeleted || ![note.fileDigest isEqual:[MBNote digestForText:note.text]]) {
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
	for (MBNote* note in self.pendingFiles.allObjects) {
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
	MBNote* note = [[MBNote alloc] init];
	note.notebookID = notebookID;
	[self.records insertObject:note atIndex:0];
	[self noteEdited:note];
	return note;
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
	NSSet* ids = [NSSet setWithArray:self.folder.fileIDs];
	[self importFiles:ids];
	for (MBNote* note in self.records) {
		if (note.isDeleted || ![ids containsObject:note.localID] || ![note.fileDigest isEqual:[MBNote digestForText:note.text]]) {
			[self.pendingFiles addObject:note];
		}
	}
	[self flush];
}

- (void) importFiles:(NSSet *)ids
{
	NSDictionary* by_id = [NSDictionary dictionaryWithObjects:self.records forKeys:[self.records valueForKey:@"localID"]];
	for (NSString* local_id in ids) {
		MBNote* note = by_id[local_id];
		// Other accounts' Markdown files remain associated with their own SQLite rows.
		if (note.isDeleted || (!note && [self.database containsFile:local_id])) {
			continue;
		}
		NSString* text = [self.folder readFile:local_id];
		if (!text || [text isEqual:note.text]) {
			continue;
		}
		NSData* digest = [MBNote digestForText:text];
		if ([note.fileDigest isEqual:digest]) {
			continue;
		}
		if (note && ![note.fileDigest isEqual:[MBNote digestForText:note.text]]) {
			// SQLite has a newer edit too. writeNote: keeps a conflict copy.
			[self.pendingFiles addObject:note];
			[self flush];
			continue;
		}
		if (!note) {
			note = [[MBNote alloc] init];
			note.localID = local_id;
			[self.records addObject:note];
		}
		note.text = text;
		note.fileDigest = digest;
		note.updatedAt = [NSDate date];
		// Preserve the Mac pane's local-only external edits for synced notes.
		note.hasExternalEdit = note.noteID != nil || note.pendingCreate != nil;
		note.needsSync = !note.hasExternalEdit;
		[self noteEdited:note];
	}
}

- (BOOL) mergeNotes:(NSArray *)remote notebooks:(NSArray *)notebooks
{
	// Called only after all notebooks and all pages have loaded successfully.
	if (![self.database saveNotebooks:notebooks username:self.username]) {
		[self reportError:self.database.lastError];
		return NO;
	}
	_notebooks = [notebooks copy];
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

	NSMutableSet* seen = [NSMutableSet set];
	for (MBNote* incoming in remote) {
		[seen addObject:incoming.noteID];
		MBNote* note = existing[incoming.noteID] ?: pending[incoming.serverDigest];
		if (note.isDeleted) {
			note.noteID = incoming.noteID;
			note.pendingCreate = nil;
		}
		else {
			BOOL was_dirty = note.needsSync;
			if (was_dirty && [note.text isEqual:incoming.text]) {
				note.needsSync = NO;
			}
			if (note.needsSync && note.noteID && ![note.text isEqual:incoming.text] &&
				(![note.serverDigest isEqual:incoming.serverDigest] || note.isEncrypted != incoming.isEncrypted || note.isShared != incoming.isShared)) {
				// Another client changed the same note. Keep the local version as a private copy.
				note.noteID = nil;
				note.serverDigest = nil;
				note.isShared = NO;
				note.sharedURL = nil;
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
			else if (!note.pendingCreate && !was_dirty && [note.serverDigest isEqual:incoming.serverDigest] && [note.notebookID isEqual:incoming.notebookID] &&
				note.isShared == incoming.isShared && note.isEncrypted == incoming.isEncrypted && [note.updatedAt isEqual:incoming.updatedAt] &&
				[note.sharedURL ?: @"" isEqual:incoming.sharedURL ?: @""] && [note.attachedBookTitle ?: @"" isEqual:incoming.attachedBookTitle ?: @""]) {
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

	NSSet* notebookIDs = [NSSet setWithArray:[notebooks valueForKey:@"id"]];
	for (MBNote* note in self.notes) {
		BOOL missingNotebook = note.notebookID && ![notebookIDs containsObject:note.notebookID];
		if (note.noteID && ![seen containsObject:note.noteID]) {
			if (note.isDeleted || (!note.needsSync && !note.hasExternalEdit)) {
				[self forgetNote:note];
				continue;
			}
			note.noteID = nil;
			note.serverDigest = nil;
			note.isShared = NO;
			note.sharedURL = nil;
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
		}
		if (![self saveNote:note]) {
			return NO;
		}
	}
	[self notifyChange:nil];
	return [self flush];
}

@end
