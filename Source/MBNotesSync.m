#import "MBNotesSync.h"

@interface MBNotesSync ()
@property (strong) MBNotesStore* store;
@property (strong) MBClient* client;
@property (strong) NSTimer* refreshTimer;
@property (strong) NSTimer* saveTimer;
@property (strong) NSArray* notebooks;
@property (strong) NSMutableArray* incoming;
@property (strong) NSMutableSet* incomingIDs;
@property (assign) BOOL stopped;
@property (assign) BOOL ready;
@property (assign) BOOL busy;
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

- (void) start
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(scheduleSave:) name:MBNotesEdited object:self.store];
	__weak typeof(self) weak_self = self;
	self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:120 repeats:YES block:^(NSTimer* timer) {
		[weak_self refresh];
	}];
	[self refresh];
}

- (void) stop
{
	self.stopped = YES;
	self.ready = NO;
	[self.refreshTimer invalidate];
	[self.saveTimer invalidate];
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (BOOL) canCreateNotebook
{
	// Older Keychain entries lack a plan. In that case let the server decide.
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

- (void) deleteNotebookID:(NSNumber *)notebookID completion:(MBResponse)completion
{
	if (!notebookID || self.store.notebooks.count <= 1) {
		completion(nil, [MBClient errorWithMessage:@"Keep at least one notebook."]);
		return;
	}
	[self changeNotebookID:notebookID parameters:nil completion:completion];
}

- (void) changeNotebookID:(NSNumber *)notebookID parameters:(NSDictionary *)params completion:(MBResponse)completion
{
	if (self.stopped || !self.ready || self.busy || ![self.client.username isEqual:self.store.username] ||
		(notebookID && ![[self.store.notebooks valueForKey:@"id"] containsObject:notebookID])) {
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
		self.ready = NO;
		self.busy = NO;
		completion(response, nil);
		[self refresh];
	}];
}

- (void) scheduleSave:(NSNotification *)notification
{
	[self.saveTimer invalidate];
	__weak typeof(self) weak_self = self;
	self.saveTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:NO block:^(NSTimer* timer) {
		[weak_self pushChanges];
	}];
}

- (void) finishWithError:(NSError *)error
{
	self.busy = NO;
	self.error = error;
	self.incoming = nil;
	self.incomingIDs = nil;
	if (error) {
		// Reconcile an ambiguous write with the server before retrying.
		self.ready = NO;
	}
	if (self.stateChanged) {
		self.stateChanged();
	}
}

- (void) refresh
{
	if (self.stopped || self.busy || ![self.client.username isEqual:self.store.username] || !self.client.secretKey.length) {
		return;
	}
	self.busy = YES;
	self.error = nil;
	if (self.stateChanged) {
		self.stateChanged();
	}
	[self.client request:@"GET" path:@"/notes/notebooks" parameters:nil completion:^(NSDictionary* response, NSError* error) {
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
		self.incoming = [NSMutableArray array];
		self.incomingIDs = [NSMutableSet set];
		[self fetchNotebook:0 offset:0];
	}];
}

- (void) fetchNotebook:(NSUInteger)index offset:(NSUInteger)offset
{
	if (index == self.notebooks.count) {
		if (![self.store mergeNotes:self.incoming notebooks:self.notebooks]) {
			[self finishWithError:self.store.saveError ?: [MBClient errorWithMessage:@"Could not save your notes."]];
			return;
		}
		self.ready = YES;
		self.incoming = nil;
		self.incomingIDs = nil;
		[self sendNextNote];
		return;
	}

	NSNumber* notebook_id = self.notebooks[index][@"id"];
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
			MBNote* note = [MBNote noteWithDictionary:item notebookID:notebook_id secretKey:self.client.secretKey];
			if (!note) {
				[self finishWithError:[MBClient errorWithMessage:@"Could not read your notes. Check your secret key in the Account menu."]];
				return;
			}
			if ([self.incomingIDs containsObject:note.noteID]) {
				[self finishWithError:[MBClient errorWithMessage:@"Your notes changed during sync. Refresh to try again."]];
				return;
			}
			[self.incoming addObject:note];
			[self.incomingIDs addObject:note.noteID];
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
	if (!self.busy && !self.stopped && self.ready) {
		self.busy = YES;
		[self sendNextNote];
	}
}

- (void) sendNextNote
{
	// Serialize saves, including changes made while a new note is getting its server ID.
	MBNote* next = nil;
	for (MBNote* note in self.store.notes) {
		if (note.needsSync && (note.noteID || note.text.length || note.pendingCreate)) {
			next = note;
			break;
		}
	}
	if (!next) {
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
				[self finishWithError:error];
				return;
			}
			[self.store forgetNote:next];
			[self sendNextNote];
		}];
		return;
	}

	NSString* original = next.text;
	NSString* text = next.isEncrypted ? [MBNote encryptText:original withKey:self.client.secretKey] : original;
	if (!text) {
		[self finishWithError:[MBClient errorWithMessage:@"Could not encrypt this note. Check your secret key."]];
		return;
	}
	if (!next.noteID) {
		next.pendingCreate = text;
		if (![self.store saveNote:next]) {
			[self finishWithError:self.store.saveError];
			return;
		}
	}
	NSMutableDictionary* args = [@{ @"text": text, @"is_encrypted": @(next.isEncrypted) } mutableCopy];
	if (next.notebookID) {
		args[@"notebook_id"] = next.notebookID;
	}
	if (next.noteID) {
		args[@"id"] = next.noteID;
	}
	NSNumber* notebook_id = next.notebookID ?: [self defaultNotebookID];
	[self.client request:@"POST" path:@"/notes" parameters:args completion:^(NSDictionary* response, NSError* error) {
		if (self.stopped) {
			return;
		}
		MBNote* saved = [MBNote noteWithDictionary:response notebookID:notebook_id secretKey:self.client.secretKey];
		if (!saved || ![saved.text isEqual:original] || (next.noteID && ![saved.noteID isEqual:next.noteID])) {
			[self finishWithError:error ?: [MBClient errorWithMessage:@"Could not confirm the saved note."]];
			return;
		}
		next.needsSync = next.isDeleted || (!next.hasExternalEdit && ![next.text isEqual:original]);
		[next applyServerNote:saved];
		if (![self.store saveNote:next]) {
			[self finishWithError:self.store.saveError];
			return;
		}
		[self.store notifyChange:next];
		[self sendNextNote];
	}];
}

- (NSNumber *) defaultNotebookID
{
	for (NSDictionary* item in self.notebooks) {
		if ([item[@"title"] isEqual:@"Notebook"]) {
			return item[@"id"];
		}
	}
	return self.notebooks.firstObject[@"id"];
}

@end
