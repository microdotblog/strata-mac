#import "MBNotesSync.h"

@interface MBNotesSync ()
@property (strong) MBNotesStore* store;
@property (strong) MBClient* client;
@property (strong) NSTimer* refreshTimer;
@property (strong) NSTimer* saveTimer;
@property (copy) void (^pendingCompletion)(void);
@property (assign) BOOL refreshAfterWrite;
@property (strong) NSNumber* lastSyncTime;
@property (strong) NSNumber* pendingSyncTime;
@property (strong) NSArray* notebooks;
@property (strong) NSArray* initialDownloadIDs;
@property (strong) NSMutableArray* incoming;
@property (strong) NSMutableSet* incomingIDs;
@property (strong) NSMutableSet* unreadableIDs;
@property (strong) NSMutableSet* unreadableDigests;
@property (strong) NSMutableSet<MBNote*>* rejectedNotes;
@property (assign) BOOL decryptedNote;
@property (assign) NSUInteger decryptionFailures;
@property (copy) NSString* warning;
@property (assign) BOOL stopped;
@property (assign) BOOL ready;
@property (assign) BOOL busy;
@property (assign) BOOL savingDraft;
@property (strong) NSError* error;
@end

@implementation MBNotesSync

- (instancetype) initWithStore:(MBNotesStore *)store client:(MBClient *)client
{
	self = [super init];
	if (self) {
		_store = store;
		_client = client;
	}
	return self;
}

- (NSString *) secretKeyPreview
{
	NSString* key = self.client.secretKey;
	return key.length > 8 ? [[key substringToIndex:8] stringByAppendingString:@"…"] : nil;
}

- (void) start
{
	[self.store.log record:@"Sync started"];
	[self restoreCheckpoint];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(scheduleSave:) name:MBNotesEdited object:self.store];
	__weak typeof(self) weak_self = self;
	self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:120 repeats:YES block:^(NSTimer* timer) {
		[weak_self refreshAutomatically];
	}];
	[self refreshAutomatically];
}

- (void) restoreCheckpoint
{
	// A new key must unlock real server notes before we allow uploads.
	NSString* json = [MBNote decryptText:self.store.syncCheckpoint withKey:self.client.secretKey];
	if (!json) {
		return;
	}
	NSDictionary* state = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
	if (![state isKindOfClass:NSDictionary.class] || ![self.client.username isEqual:state[@"username"]] ||
		![state[@"time"] isKindOfClass:NSNumber.class] || [state[@"time"] longLongValue] <= 0 ||
		![state[@"skipped"] isKindOfClass:NSArray.class]) {
		return;
	}
	for (MBNote* note in self.store.notes) {
		// An interrupted create needs a full comparison against the server ciphertext.
		if (note.pendingCreate) {
			return;
		}
	}
	self.unreadableIDs = [NSMutableSet setWithArray:state[@"skipped"]];
	self.warning = state[@"warning"];
	self.lastSyncTime = state[@"time"];
}

- (void) saveCheckpoint
{
	// Bind the checkpoint to this key without storing the key in the database.
	NSMutableDictionary* state = [@{ @"username": self.client.username, @"time": self.lastSyncTime,
		@"skipped": self.unreadableIDs.allObjects } mutableCopy];
	state[@"warning"] = self.warning;
	NSData* data = [NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
	NSString* json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
	[self.store saveSyncCheckpoint:[MBNote encryptText:json withKey:self.client.secretKey]];
}

- (void) stop
{
	if (!self.stopped) {
		[self.store.log record:@"Sync stopped"];
	}
	self.stopped = YES;
	self.pendingCompletion = nil;
	self.ready = NO;
	[self.store discardInitialPage];
	[self.refreshTimer invalidate];
	[self.saveTimer invalidate];
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSDictionary *) draftIDsFromEditURL:(NSString *)editURL
{
	if (![editURL isKindOfClass:NSString.class]) {
		return nil;
	}
	NSURL* url = [NSURL URLWithString:editURL];
	NSArray* parts = url.pathComponents;
	if (![url.host isEqual:@"micro.blog"] || parts.count != 6 || ![parts[1] isEqual:@"account"] ||
		![parts[2] isEqual:@"posts"] || ![parts[4] isEqual:@"edit"]) {
		return nil;
	}
	NSNumber* siteID = @([parts[3] longLongValue]);
	NSNumber* postID = @([parts[5] longLongValue]);
	if (siteID.longLongValue <= 0 || postID.longLongValue <= 0 ||
		![siteID.stringValue isEqual:parts[3]] || ![postID.stringValue isEqual:parts[5]]) {
		return nil;
	}
	return @{ @"site_id": siteID, @"id": postID };
}

- (void) saveDraftPostForNote:(MBNote *)note completion:(void (^)(NSError* error))completion
{
	if (self.stopped || self.savingDraft || note.isDeleted || ![self.store.notes containsObject:note] ||
		![self.client.username isEqual:self.store.username] || ![note.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
		completion([MBClient errorWithMessage:@"This note can’t be saved as a draft right now."]);
		return;
	}
	NSMutableDictionary* post = [note.postProperties mutableCopy];
	// Micro.blog sends leading @-mentions as replies even for drafts.
	NSString* body = post[@"content"];
	if ([body hasPrefix:@"@"]) {
		post[@"content"] = [@"&#64;" stringByAppendingString:[body substringFromIndex:1]];
	}
	self.savingDraft = YES;
	void (^finish)(NSError*) = ^(NSError* error) {
		self.savingDraft = NO;
		if (!self.stopped) {
			if (error) {
				[self.store.log recordError:error operation:@"Saving a draft post"];
			}
			else {
				[self.store.log record:@"Draft post saved"];
			}
			completion(error);
			[self completePendingWritesIfIdle];
		}
	};
	void (^create)(void) = ^{
		// Omit mp-destination to use the default blog for new drafts only.
		NSDictionary* params = @{ @"h": @"entry", @"mp-channel": @"default", @"post-status": @"draft",
			@"name": post[@"name"], @"content": post[@"content"] };
		[self.client request:@"POST" path:@"/micropub" parameters:params completion:^(NSDictionary* response, NSError* error) {
			if (self.stopped || error || note.isDeleted || ![self.store.notes containsObject:note]) {
				finish(error);
				return;
			}
			if (![self draftIDsFromEditURL:response[@"edit"]]) {
				finish([MBClient errorWithMessage:@"Couldn’t identify the saved draft. Check Drafts before trying again."]);
				return;
			}
			note.draftEditURL = response[@"edit"];
			note.draftURL = [response[@"url"] isKindOfClass:NSString.class] ? response[@"url"] : nil;
			finish([self.store saveNote:note] ? nil : self.store.saveError);
		}];
	};
	if (!note.draftEditURL) {
		create();
		return;
	}
	NSMutableDictionary* params = [[self draftIDsFromEditURL:note.draftEditURL] mutableCopy];
	if (!params) {
		finish([MBClient errorWithMessage:@"Couldn’t identify the original draft."]);
		return;
	}
	params[@"title"] = post[@"name"];
	params[@"text"] = post[@"content"];
	[self updateDraftForNote:note parameters:params completion:^(BOOL needsNewDraft, NSError* error) {
		if (needsNewDraft && !self.stopped && !note.isDeleted && [self.store.notes containsObject:note]) {
			// The draft was deleted or published. Never retry ambiguous failures as creates.
			create();
			return;
		}
		finish(error);
	}];
}

- (void) updateDraftForNote:(MBNote *)note parameters:(NSMutableDictionary *)params completion:(void (^)(BOOL needsNewDraft, NSError* error))completion
{
	void (^update)(void) = ^{
		// Autosave checks that the ID still belongs to a draft at write time.
		[self.client request:@"POST" path:@"/pages/autosave" parameters:params completion:^(NSDictionary* response, NSError* error) {
			if (!error && ![response[@"id"] isEqual:params[@"id"]]) {
				error = [MBClient errorWithMessage:@"Micro.blog didn’t confirm the draft update."];
			}
			BOOL gone = [error.domain isEqual:@"Micro.blog"] && (error.code == 404 || error.code == 409);
			completion(gone, error);
		}];
	};
	if (!note.draftURL.length) {
		update();
		return;
	}
	// Autosave replaces the summary and categories, including edits made outside Strata.
	NSString* url = [note.draftURL stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
	NSString* path = [NSString stringWithFormat:@"/micropub?q=source&url=%@&mp-destination=%@", url, url];
	[self.client request:@"GET" path:path parameters:nil completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped || note.isDeleted || ![self.store.notes containsObject:note]) {
			completion(NO, [MBClient errorWithMessage:@"This note is no longer available."]);
			return;
		}
		if (error) {
			// A published post can have a different permalink. Check the stable ID.
			if ([error.domain isEqual:@"Micro.blog"] && error.code == 400 && [error.localizedDescription isEqual:@"The post with the requested URL was not found."]) {
				update();
			}
			else {
				completion(NO, error);
			}
			return;
		}
		NSDictionary* properties = response[@"properties"];
		if (![properties isKindOfClass:NSDictionary.class] || ![properties[@"uid"] isEqual:@[params[@"id"]]]) {
			completion(NO, [MBClient errorWithMessage:@"Couldn’t verify the original draft."]);
			return;
		}
		if ([properties[@"post-status"] isEqual:@[@"published"]]) {
			completion(YES, nil);
			return;
		}
		if (![properties[@"post-status"] isEqual:@[@"draft"]] || ![properties[@"category"] isKindOfClass:NSArray.class] ||
			![properties[@"summary"] isKindOfClass:NSArray.class] || ![[properties[@"summary"] firstObject] isKindOfClass:NSString.class]) {
			completion(NO, [MBClient errorWithMessage:@"Couldn’t read the draft details."]);
			return;
		}
		params[@"categories[]"] = properties[@"category"];
		params[@"summary"] = [properties[@"summary"] firstObject];
		update();
	}];
}

- (void) fetchVersionsForNote:(MBNote *)note completion:(void (^)(NSArray* items, NSError* error))completion
{
	NSNumber* noteID = note.noteID;
	if (self.stopped || !noteID || note.isDeleted || ![self.store.notes containsObject:note] || ![self.client.username isEqual:self.store.username]) {
		completion(nil, [MBClient errorWithMessage:@"This note isn’t available on Micro.blog."]);
		return;
	}
	// A history read is independent of the sync queue and never merges into the store.
	NSString* path = [NSString stringWithFormat:@"/notes/%@/versions", noteID];
	[self.client request:@"GET" path:path parameters:nil completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped || note.isDeleted || ![note.noteID isEqual:noteID]) {
			return;
		}
		NSArray* items = response[@"items"];
		if (error || ![items isKindOfClass:NSArray.class]) {
			NSError* failure = error ?: [MBClient errorWithMessage:@"Couldn’t load note versions."];
			[self.store.log recordError:failure operation:@"Loading note versions"];
			completion(nil, failure);
			return;
		}
		for (NSDictionary* item in items) {
			if (![item isKindOfClass:NSDictionary.class] || ![item[@"content_text"] isKindOfClass:NSString.class]) {
				[self.store.log record:@"Error — Unexpected note version data"];
				completion(nil, [MBClient errorWithMessage:@"Unexpected note version data."]);
				return;
			}
		}
		completion(items, nil);
	}];
}

- (NSString *) textForVersion:(NSDictionary *)item
{
	NSString* text = item[@"content_text"];
	if (self.stopped || !text.length) {
		return self.stopped ? nil : text;
	}
	// The feed reports today's sharing status even for older versions. Check
	// for Base64 long enough to contain a nonce and authentication tag.
	NSString* trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	if (![MBNote encryptedDataFromText:trimmed]) {
		return text;
	}
	NSString* decoded = [MBNote decryptText:trimmed withKey:self.client.secretKey];
	// Normal sentences can look like Base64 after the decoder removes spaces.
	// Keep plaintext readable, but never offer a failed wrapped payload for restore.
	if (!decoded && [trimmed containsString:@" "] &&
		[trimmed rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound) {
		return text;
	}
	return decoded;
}

- (BOOL) canCreateNotebook
{
	// Older entries in the Keychain lack a plan. In that case let the server decide.
	NSString* plan = self.client.plan;
	return !plan || (plan.length && ![plan isEqual:@"free"] && ![plan isEqual:@"one"]);
}

- (void) saveNotebookID:(NSNumber *)notebookID name:(NSString *)name colors:(NSDictionary *)colors completion:(MBResponse)completion
{
	NSString* trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	if (!notebookID && !self.canCreateNotebook) {
		completion(nil, [MBClient errorWithMessage:@"This plan doesn’t support new notebooks."]);
		return;
	}
	if (!trimmed.length && (name || !notebookID || !colors)) {
		completion(nil, [MBClient errorWithMessage:@"Enter a notebook name."]);
		return;
	}
	NSMutableDictionary* params = [NSMutableDictionary dictionary];
	params[@"name"] = trimmed;
	params[@"id"] = notebookID;
	params[@"color_light"] = colors[@"light"];
	params[@"color_dark"] = colors[@"dark"];
	[self changeNotebookID:notebookID parameters:params completion:completion];
}

- (BOOL) canDeleteNotebook
{
	// Only the server feed counts toward keeping one notebook on Micro.blog.
	return self.notebooks.count > 1;
}

- (void) deleteNotebookID:(NSNumber *)notebookID completion:(MBResponse)completion
{
	if (!notebookID || !self.canDeleteNotebook) {
		completion(nil, [MBClient errorWithMessage:@"Keep at least one notebook."]);
		return;
	}
	[self changeNotebookID:notebookID parameters:nil completion:completion];
}

- (void) changeNotebookID:(NSNumber *)notebookID parameters:(NSDictionary *)params completion:(MBResponse)completion
{
	if (self.stopped || !self.ready || self.busy || ![self.client.username isEqual:self.store.username] ||
		(notebookID && (notebookID.longLongValue <= 0 || ![[self.store.notebooks valueForKey:@"id"] containsObject:notebookID]))) {
		completion(nil, [MBClient errorWithMessage:@"Wait for sync to finish and check the notebook list before trying again."]);
		return;
	}
	// Serialize notebook changes with note writes and full refreshes.
	self.busy = YES;
	if (self.stateChanged) {
		self.stateChanged();
	}
	NSString* path = params ? @"/notes/notebooks" : [NSString stringWithFormat:@"/notes/notebooks/%@", notebookID];
	[self.client request:params ? @"POST" : @"DELETE" path:path parameters:params completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped) {
			return;
		}
		NSNumber* savedID = response[@"id"];
		if (!error && params && (![savedID isKindOfClass:NSNumber.class] || savedID.longLongValue <= 0 ||
			(notebookID && ![savedID isEqual:notebookID]) || (params[@"name"] && ![response[@"name"] isEqual:params[@"name"]]))) {
			error = [MBClient errorWithMessage:@"Couldn’t confirm the notebook change. Sync to check your notebooks."];
		}
		if (error) {
			[self finishWithError:error];
			completion(nil, error);
			return;
		}
		// The feed includes notebook type, colors, and any changes to the default notebook.
		[self.store.log record:params ? (notebookID ? @"Notebook updated" : @"Notebook created") : @"Notebook deleted"];
		self.ready = NO;
		self.busy = NO;
		completion(response, nil);
		[self refreshAutomatically];
	}];
}

- (void) scheduleSave:(NSNotification *)notification
{
	[self.saveTimer invalidate];
	__weak typeof(self) weak_self = self;
	self.saveTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:NO block:^(NSTimer* timer) {
		[weak_self pushChanges];
	}];
}

- (void) finishWithError:(NSError *)error
{
	self.busy = NO;
	if (error || !self.rejectedNotes.count) {
		self.error = error;
	}
	if ([error.domain isEqual:@"Strata"]) {
		// Sync validation errors use fixed messages defined here. Keep server
		// responses and system error descriptions out of the log.
		[self.store.log record:[@"Error — " stringByAppendingString:error.localizedDescription]];
	}
	else if (error) {
		[self.store.log recordError:error operation:self.incoming ? @"Refreshing notes" : @"Sending changes"];
	}
	if (error && (!self.incoming || self.store.saveError)) {
		self.lastSyncTime = nil;
		[self.store saveSyncCheckpoint:nil];
	}
	self.incoming = nil;
	self.incomingIDs = nil;
	if (error) {
		[self.store discardInitialPage];
		// Reconcile an ambiguous write with the server before retrying.
		self.ready = NO;
	}
	if (self.refreshAfterWrite && !self.pendingCompletion) {
		[self refreshAutomatically];
		return;
	}
	if (self.stateChanged) {
		self.stateChanged();
	}
	[self completePendingWritesIfIdle];
}

- (void) refresh
{
	// A manual refresh also requests an immediate upload after the merge.
	if (self.stopped) {
		return;
	}
	[self.store scanForExternalEdits];
	[self.saveTimer invalidate];
	[self beginRefresh:YES];
}

- (void) refreshAutomatically
{
	if (!self.stopped && !self.store.folder.watching) {
		[self.store scanForExternalEdits];
	}
	[self beginRefresh:NO];
}

- (void) beginRefresh:(BOOL)full
{
	if (self.stopped || ![self.client.username isEqual:self.store.username] || !self.client.secretKey.length) {
		return;
	}
	if (self.busy) {
		// An ongoing fetch already covers activation. A write needs a fetch afterward.
		self.refreshAfterWrite = self.incoming == nil;
		return;
	}
	self.refreshAfterWrite = NO;
	// Only reuse a completed download for this account and secret key.
	NSNumber* since = full ? nil : self.lastSyncTime;
	[self.store.log record:since ? @"Checking for note changes" : @"Refreshing notebooks and notes"];
	self.incoming = [NSMutableArray array];
	self.busy = YES;
	self.error = nil;
	if (self.stateChanged) {
		self.stateChanged();
	}
	NSString* path = [NSString stringWithFormat:@"/notes/notebooks?since_time=%@", since ?: @0];
	[self.client request:@"GET" path:path parameters:nil completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped) {
			return;
		}
		NSArray* items = response[@"items"];
		if (![items isKindOfClass:NSArray.class] || items.count == 0) {
			[self finishWithError:error ?: [MBClient errorWithMessage:@"Could not load your notebooks."]];
			return;
		}
		for (NSDictionary* item in items) {
			if (![item isKindOfClass:NSDictionary.class] || ![item[@"id"] isKindOfClass:NSNumber.class] ||
				[item[@"id"] longLongValue] <= 0 || ![item[@"title"] isKindOfClass:NSString.class]) {
				[self finishWithError:[MBClient errorWithMessage:@"Unexpected notebook data."]];
				return;
			}
		}
		self.notebooks = items;
		NSDictionary* metadata = response[@"_microblog"];
		NSNumber* time = [metadata isKindOfClass:NSDictionary.class] ? metadata[@"sync_time"] : nil;
		self.pendingSyncTime = [time isKindOfClass:NSNumber.class] && time.longLongValue > 0 ? time : nil;
		if (since && self.pendingSyncTime.longLongValue >= since.longLongValue && [self applyChanges:metadata[@"changes"]]) {
			return;
		}
		if (since) {
			[self.store.log record:@"Downloading all notes to reconcile changes"];
		}
		self.lastSyncTime = nil;
		[self.store saveSyncCheckpoint:nil];
		self.warning = nil;
		self.initialDownloadIDs = self.ready ? nil : [self.store initialDownloadIDsForNotebooks:items];
		self.incomingIDs = [NSMutableSet set];
		self.unreadableIDs = [NSMutableSet set];
		self.unreadableDigests = [NSMutableSet set];
		self.decryptedNote = NO;
		self.decryptionFailures = 0;
		[self fetchNotebook:0 offset:0];
	}];
}

// A partial feed is safe to merge only if every unchanged ID is accounted for.
// Otherwise use the paginated download, including its key and conflict checks.
- (BOOL) applyChanges:(NSDictionary *)changes
{
	if (![changes isKindOfClass:NSDictionary.class] || ![self.lastSyncTime isEqual:changes[@"since_time"]]) {
		return NO;
	}
	NSArray* ids = changes[@"ids"];
	NSArray* items = changes[@"items"];
	if (![ids isKindOfClass:NSArray.class] || ![items isKindOfClass:NSArray.class] || ![@(ids.count) isEqual:changes[@"total"]]) {
		return NO;
	}
	NSMutableSet* unchanged = [NSMutableSet setWithArray:ids];
	if (unchanged.count != ids.count) {
		return NO;
	}
	NSSet* books = [NSSet setWithArray:[self.notebooks valueForKey:@"id"]];
	NSMutableArray* updated = [NSMutableArray arrayWithCapacity:items.count];
	for (NSDictionary* item in items) {
		NSDictionary* metadata = [item isKindOfClass:NSDictionary.class] ? item[@"_microblog"] : nil;
		NSNumber* book = [metadata isKindOfClass:NSDictionary.class] ? metadata[@"notebook_id"] : nil;
		if (!book || ![books containsObject:book]) {
			return NO;
		}
		MBNote* note = [MBNote noteWithDictionary:item notebookID:book secretKey:self.client.secretKey];
		if (!note || ![unchanged containsObject:note.noteID]) {
			return NO;
		}
		[unchanged removeObject:note.noteID];
		[updated addObject:note];
	}
	NSMutableSet* known = [self.unreadableIDs mutableCopy];
	for (MBNote* note in self.store.notes) {
		if (note.noteID) {
			if ([unchanged containsObject:note.noteID] && ![books containsObject:note.notebookID]) {
				return NO;
			}
			[known addObject:note.noteID];
		}
	}
	if (![unchanged isSubsetOfSet:known] || ![self.unreadableIDs isSubsetOfSet:unchanged]) {
		return NO;
	}
	if (items.count || known.count != ids.count || ![self.store.notebooks isEqual:self.notebooks] || self.store.saveError) {
		if (![self.store mergeNotes:updated notebooks:self.notebooks preservingNoteIDs:unchanged]) {
			[self finishWithError:self.store.saveError ?: [MBClient errorWithMessage:@"Could not save your notes."]];
			return YES;
		}
	}
	[self.store.log record:[NSString stringWithFormat:@"Checked for changes, downloaded %lu notes", (unsigned long)items.count]];
	[self finishRefresh];
	return YES;
}

- (void) finishRefresh
{
	self.lastSyncTime = self.pendingSyncTime;
	if (self.lastSyncTime) {
		[self saveCheckpoint];
	}
	self.rejectedNotes = [NSMutableSet set];
	self.ready = YES;
	self.incoming = nil;
	self.incomingIDs = nil;
	[self sendNextNote];
}

- (void) fetchNotebook:(NSUInteger)index offset:(NSUInteger)offset
{
	if (index == self.notebooks.count) {
		NSUInteger skipped = self.unreadableIDs.count;
		if (skipped && !self.decryptedNote) {
			// Plaintext and empty notes cannot confirm that the key works.
			NSString* message = self.decryptionFailures
				? @"No encrypted notes could be unlocked. Check the key in Settings → Security. Nothing was uploaded."
				: @"Micro.blog returned unreadable note data. Nothing was uploaded. Try syncing again.";
			[self finishWithError:[MBClient errorWithMessage:message]];
			return;
		}
		if (![self.store mergeNotes:self.incoming notebooks:self.notebooks preservingNoteIDs:self.unreadableIDs]) {
			[self finishWithError:self.store.saveError ?: [MBClient errorWithMessage:@"Could not save your notes."]];
			return;
		}
		if (skipped) {
			NSString* reason = self.decryptionFailures == skipped ? @"couldn’t be unlocked" : @"couldn’t be read";
			self.warning = skipped == 1
				? [NSString stringWithFormat:@"1 note skipped. Note %@ %@.", self.unreadableIDs.anyObject, reason]
				: [NSString stringWithFormat:@"%lu notes skipped because they %@.", (unsigned long)skipped, reason];
		}
		[self.store.log record:[NSString stringWithFormat:@"Refreshed %lu notebooks, %lu notes, %lu skipped",
			(unsigned long)self.notebooks.count, (unsigned long)self.incoming.count, (unsigned long)skipped]];
		[self finishRefresh];
		return;
	}

	NSNumber* notebook_id = self.initialDownloadIDs ? self.initialDownloadIDs[index] : self.notebooks[index][@"id"];
	NSString* path = [NSString stringWithFormat:@"/notes/notebooks/%@?count=100&offset=%lu", notebook_id, (unsigned long)offset];
	[self.client request:@"GET" path:path parameters:nil completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped) {
			return;
		}
		NSArray* items = response[@"items"];
		if (![items isKindOfClass:NSArray.class]) {
			[self finishWithError:error ?: [MBClient errorWithMessage:@"Could not load notes."]];
			return;
		}
		for (NSDictionary* item in items) {
			NSNumber* noteID = [item isKindOfClass:NSDictionary.class] ? item[@"id"] : nil;
			if (![noteID isKindOfClass:NSNumber.class] || noteID.longLongValue <= 0) {
				[self finishWithError:[MBClient errorWithMessage:@"Micro.blog returned a note without a valid ID. Try syncing again."]];
				return;
			}
			if ([self.incomingIDs containsObject:noteID]) {
				[self finishWithError:[MBClient errorWithMessage:@"Your notes changed during sync. Refresh to try again."]];
				return;
			}
			[self.incomingIDs addObject:noteID];
			MBNote* note = [MBNote noteWithDictionary:item notebookID:notebook_id secretKey:self.client.secretKey];
			if (!note) {
				[self.unreadableIDs addObject:noteID];
				if ([item[@"content_text"] isKindOfClass:NSString.class]) {
					[self.unreadableDigests addObject:[MBNote digestForText:item[@"content_text"]]];
				}
				NSDictionary* metadata = item[@"_microblog"];
				if ([metadata isKindOfClass:NSDictionary.class] && [metadata[@"is_encrypted"] isEqual:@YES] && [MBNote encryptedDataFromText:item[@"content_text"]]) {
					self.decryptionFailures++;
				}
				continue;
			}
			if (note.isEncrypted && [item[@"content_text"] length]) {
				self.decryptedNote = YES;
			}
			[self.incoming addObject:note];
		}
		BOOL morePages = items.count == 100 || index + 1 < self.notebooks.count;
		if (self.initialDownloadIDs && index == 0 && offset == 0 && morePages) {
			if (![self.store showInitialPage:self.incoming notebooks:self.notebooks]) {
				[self finishWithError:self.store.saveError ?: [MBClient errorWithMessage:@"Could not save your notebooks."]];
				return;
			}
		}
		if (items.count == 100) {
			[self fetchNotebook:index offset:offset + items.count];
		}
		else {
			[self fetchNotebook:index + 1 offset:0];
		}
	}];
}

- (void) pushChanges
{
	[self.saveTimer invalidate];
	if (!self.busy && !self.stopped && self.ready) {
		self.busy = YES;
		[self sendNextNote];
	}
}

- (BOOL) pushPendingChangesWithCompletion:(void (^)(void))completion
{
	if (self.stopped) {
		return NO;
	}
	[self.saveTimer invalidate];
	BOOL pending = self.nextPendingNote || self.nextPendingNotebook;
	if (pending && !self.busy) {
		if (self.ready) {
			[self pushChanges];
		}
		else {
			// Reconcile a failed or unconfirmed write before uploading again.
			[self refreshAutomatically];
		}
	}
	// A read-only refresh shouldn't hold up quitting.
	if (!self.savingDraft && (!self.busy || (self.incoming && !pending))) {
		return NO;
	}
	if (completion) {
		self.pendingCompletion = completion;
	}
	return YES;
}

- (void) completePendingWritesIfIdle
{
	if (self.pendingCompletion && !self.busy && !self.savingDraft) {
		void (^completion)(void) = self.pendingCompletion;
		self.pendingCompletion = nil;
		completion();
	}
}

- (BOOL) isNoteUnreadable:(MBNote *)note
{
	if (note.noteID) {
		return [self.unreadableIDs containsObject:note.noteID];
	}
	// A create whose response was lost may already be one of the skipped notes.
	return note.pendingCreate && self.unreadableDigests.count && [self.unreadableDigests containsObject:[MBNote digestForText:note.pendingCreate]];
}

- (MBNote *) nextPendingNote
{
	for (MBNote* note in self.store.notes) {
		// A fetch or a previous upload can finish while the user is still typing.
		if (self.saveTimer.valid && note.needsSync && !note.isDeleted) {
			continue;
		}
		if ([self isNoteUnreadable:note] || [self.rejectedNotes containsObject:note]) {
			continue;
		}
		if (note.notebookID.longLongValue >= 0 && (note.needsSync || note.hasPendingMove) && (note.noteID || note.text.length || note.pendingCreate)) {
			return note;
		}
	}
	return nil;
}

- (NSDictionary *) nextPendingNotebook
{
	if (self.canCreateNotebook && !self.store.saveError) {
		for (NSDictionary* book in self.store.notebooks) {
			if ([book[@"id"] longLongValue] < 0) {
				return book;
			}
		}
	}
	return nil;
}

- (void) handleWriteError:(NSError *)error forNote:(MBNote *)note
{
	// Only skip definite, per-note rejections. Stop on authentication, throttling,
	// connection failures and ambiguous writes until we reconcile with the server.
	if ([error.domain isEqual:@"Micro.blog"] &&
		[@[@400, @403, @404, @409, @413, @415, @422] containsObject:@(error.code)]) {
		if (!note.noteID && note.pendingCreate) {
			// No server copy to reconcile. A local delete or move can proceed normally.
			note.pendingCreate = nil;
			note.hasPendingMove = NO;
			if (note.isDeleted) {
				[self.store forgetNote:note];
			}
			else if (![self.store saveNote:note]) {
				[self finishWithError:self.store.saveError];
				return;
			}
		}
		[self.rejectedNotes addObject:note];
		self.error = error;
		[self.store.log recordError:error operation:@"Note rejected. Will retry after refresh"];
		[self sendNextNote];
	}
	else {
		[self finishWithError:error];
	}
}

- (void) sendNextNote
{
	// Serialize saves, including changes made while a new note is getting its server ID.
	MBNote* next = self.nextPendingNote;
	if (!next) {
		// Create imported folders after other saves, then refresh before sending
		// the imported notes. Never send a temporary ID or use the default book.
		NSDictionary* book = self.nextPendingNotebook;
		if (book) {
			self.busy = NO;
			[self saveNotebookID:nil name:book[@"title"] colors:nil completion:^(NSDictionary* response, NSError* error) {
				if (!error) {
					[self.store replaceLocalNotebookID:book[@"id"] withID:response[@"id"]];
				}
			}];
			return;
		}
		[self finishWithError:nil];
		return;
	}
	if (self.stateChanged) {
		self.stateChanged();
	}
	if (next.isDeleted) {
		if (!next.noteID) {
			[self finishWithError:[MBClient errorWithMessage:@"Refresh to finish removing this note."]];
			return;
		}
		NSString* path = [NSString stringWithFormat:@"/notes/%@", next.noteID];
		[self.client request:@"DELETE" path:path parameters:nil completion:^(NSDictionary* response, NSError* error) {
			if (self.stopped) {
				return;
			}
			if (error) {
				[self handleWriteError:error forNote:next];
				return;
			}
			[self.store.log record:@"Note deleted on Micro.blog"];
			[self.store forgetNote:next];
			[self sendNextNote];
		}];
		return;
	}

	if (next.hasPendingMove && !next.needsSync && next.noteID) {
		[self moveSavedNote:next];
		return;
	}
	[self postNote:next sharing:nil serverText:nil completion:nil];
}

- (void) moveSavedNote:(MBNote *)note
{
	// POST /notes requires text even for a move. Reuse the exact server bytes
	// so we don't create a new encrypted version or upload a local file edit.
	NSString* path = [NSString stringWithFormat:@"/notes/%@", note.noteID];
	[self.client request:@"GET" path:path parameters:nil completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped) {
			return;
		}
		MBNote* remote = [MBNote noteWithDictionary:response notebookID:nil secretKey:self.client.secretKey];
		if (error || ![remote.noteID isEqual:note.noteID]) {
			[self handleWriteError:error ?: [MBClient errorWithMessage:@"Couldn’t load the note to move it."] forNote:note];
			return;
		}
		if (![remote.serverDigest isEqual:note.serverDigest] || remote.isEncrypted != note.isEncrypted || remote.isShared != note.isShared) {
			// Merge edits from another device before retrying the move.
			self.busy = NO;
			[self beginRefresh:YES];
			return;
		}
		if (note.needsSync || note.isDeleted) {
			[self sendNextNote];
			return;
		}
		[self postNote:note sharing:nil serverText:response[@"content_text"] completion:nil];
	}];
}

- (void) setShared:(BOOL)shared forNote:(MBNote *)note completion:(void (^)(NSError* error))completion
{
	if (self.stopped || !self.ready || self.busy || !note.noteID || [self isNoteUnreadable:note] || note.isDeleted || note.isShared == shared ||
		(shared && !note.text.length) || ![self.store.notes containsObject:note] || ![self.client.username isEqual:self.store.username]) {
		completion([MBClient errorWithMessage:@"Sync your notes and check the sharing status before trying again."]);
		return;
	}
	self.busy = YES;
	if (self.stateChanged) {
		self.stateChanged();
	}
	[self postNote:note sharing:@(shared) serverText:nil completion:completion];
}

- (void) postNote:(MBNote *)next sharing:(NSNumber *)sharing serverText:(NSString *)serverText completion:(void (^)(NSError* error))completion
{
	// Only an explicit sharing command may change encryption. Keep the live
	// note in its last confirmed state until the server acknowledges the change.
	BOOL encrypted = sharing ? !sharing.boolValue : next.isEncrypted;
	NSString* original = next.text;
	NSString* text = serverText ?: (encrypted ? [MBNote encryptText:original withKey:self.client.secretKey] : original);
	if (!text) {
		NSError* error = [MBClient errorWithMessage:@"Could not encrypt this note. Check your secret key."];
		[self finishWithError:error];
		if (completion) {
			completion(error);
		}
		return;
	}
	if (!next.noteID) {
		next.pendingCreate = text;
		if (![self.store saveNote:next]) {
			[self finishWithError:self.store.saveError];
			return;
		}
	}
	NSMutableDictionary* args = [@{ @"text": text, @"is_encrypted": @(encrypted) } mutableCopy];
	if (sharing) {
		args[sharing.boolValue ? @"is_sharing" : @"is_unsharing"] = @YES;
	}
	if (next.notebookID) {
		args[@"notebook_id"] = next.notebookID;
	}
	if (next.noteID) {
		args[@"id"] = next.noteID;
	}
	NSNumber* notebook_id = next.notebookID ?: self.store.defaultNotebookID;
	[self.client request:@"POST" path:@"/notes" parameters:args completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped) {
			return;
		}
		MBNote* saved = [MBNote noteWithDictionary:response notebookID:notebook_id secretKey:self.client.secretKey];
		BOOL matches = serverText ? [response[@"content_text"] isEqual:serverText] : [saved.text isEqual:original];
		if (!saved || !matches || (next.noteID && ![saved.noteID isEqual:next.noteID]) ||
			saved.isEncrypted != encrypted || saved.isShared != (sharing ? sharing.boolValue : next.isShared) ||
			(sharing && (![response[@"_microblog"][@"is_shared"] isEqual:sharing] || (sharing.boolValue && !saved.sharedLink)))) {
			error = error ?: [MBClient errorWithMessage:@"Could not confirm the saved note. Sync to check its status."];
		}
		if (!error) {
			BOOL changed = ![next.text isEqual:original];
			if (sharing && !changed) {
				next.hasExternalEdit = NO;
			}
			next.needsSync = next.isDeleted || (!next.hasExternalEdit && changed);
			[next applyServerNote:saved];
			if (![self.store saveNote:next]) {
				error = self.store.saveError;
			}
			[self.store notifyChange:next];
		}
		if (error && !sharing) {
			[self handleWriteError:error forNote:next];
		}
		else if (error) {
			[self finishWithError:error];
		}
		else {
			[self.store.log record:sharing ? (sharing.boolValue ? @"Note shared" : @"Note unshared") :
				(serverText ? @"Note moved" : @"Note uploaded")];
			[self sendNextNote];
		}
		if (completion) {
			completion(error);
		}
	}];
}

@end
