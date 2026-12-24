#import <XCTest/XCTest.h>
#import "MBNotesController.h"

static NSString* TestKey(void)
{
	return [@"a0" stringByPaddingToLength:64 withString:@"ba" startingAtIndex:0];
}

@interface StubClient : MBClient
@property (copy) NSString* path;
@property (copy) NSString* method;
@property (copy) NSDictionary* params;
@property (copy) MBResponse completion;
@property (assign) NSUInteger posts;
@end

@implementation StubClient

- (void) request:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters completion:(MBResponse)completion
{
	NSAssert(!self.completion, @"Overlapping requests");
	self.method = method;
	self.path = path;
	self.params = parameters;
	self.completion = completion;
	if ([method isEqual:@"POST"]) {
		self.posts++;
	}
}

- (void) reply:(NSDictionary *)json
{
	MBResponse callback = self.completion;
	self.completion = nil;
	NSAssert(callback, @"Unexpected response");
	callback(json, json ? nil : [MBClient errorWithMessage:@"Offline"]);
}

@end

@interface StrataTests : XCTestCase
@property (strong) NSURL* root;
@property (strong) MBNotesStore* store;
@property (strong) StubClient* client;
@property (strong) MBNotesSync* sync;
@end

@implementation StrataTests

- (void) setUp
{
	[super setUp];
	self.root = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
	self.client = [[StubClient alloc] initWithCredentials:@{ @"username": @"test", @"key": TestKey(), @"token": @"test" }];
	[self openStore:@""];
}

- (void) openStore:(NSString *)username
{
	[self.sync stop];
	self.sync = nil;
	self.store = nil;
	NSError* error = nil;
	self.store = [[MBNotesStore alloc] initWithRoot:self.root username:username error:&error];
	XCTAssertNotNil(self.store, @"%@", error);
}

- (void) tearDown
{
	[self.sync stop];
	self.sync = nil;
	self.store = nil;
	[[NSFileManager defaultManager] removeItemAtURL:self.root error:NULL];
	[super tearDown];
}

- (NSDictionary *) serverNote:(NSNumber *)noteID ciphertext:(NSString *)text
{
	return @{ @"id": noteID, @"content_text": text, @"date_modified": @"2026-01-20T17:15:10Z",
		@"date_published": @"2026-01-20T17:15:10Z", @"_microblog": @{ @"is_encrypted": @YES, @"is_shared": @NO } };
}

- (void) startSync
{
	if (!self.store.username.length) {
		XCTAssertTrue([self.store connectAccount:@"test"]);
	}
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[self.sync start];
	[self returnNotebooks];
}

- (void) returnNotebooks
{
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks");
	[self.client reply:@{ @"items": @[ @{ @"id": @10, @"title": @"Notebook" } ] }];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks/10?count=100&offset=0");
}

- (void) testLocalFilesAndAccountIsolation
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"# An idea\n\nA local note. 🌵"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects([self.store.folder readFile:note.localID], note.text);
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 1);
	MBNote* saved = self.store.notes.firstObject;
	XCTAssertNil(saved.noteID);
	XCTAssertEqualObjects(saved.text, note.text);
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:@"Extra.md"];
	XCTAssertTrue([@"From Finder" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	[self.store importFiles:[NSSet setWithObject:@"Extra"]];
	XCTAssertEqual(self.store.notes.count, 2);
	[self.store deleteNote:saved];
	XCTAssertNil([self.store.folder readFile:saved.localID]);
	XCTAssertTrue([self.store connectAccount:@"test"]);
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 0);
	[self openStore:@"test"];
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"From Finder");
	XCTAssertTrue([self.store.notes.firstObject needsSync]);
}

- (void) testEditingDuringFirstUploadAndDelete
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"Saved before sign-in"];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqualObjects(self.client.method, @"POST");
	XCTAssertEqualObjects(self.client.path, @"/notes");
	XCTAssertNil(self.client.params[@"id"]);
	XCTAssertEqualObjects(self.client.params[@"is_encrypted"], @YES);
	NSString* ciphertext = self.client.params[@"text"];
	XCTAssertNotEqualObjects(ciphertext, note.text);
	XCTAssertEqualObjects([MBNote decryptText:ciphertext withKey:TestKey()], note.text);
	[self.store editNote:note text:@"Changed during upload"];
	[self.sync pushChanges];
	XCTAssertEqual(self.client.posts, 1);
	[self.client reply:[self serverNote:@41 ciphertext:ciphertext]];
	XCTAssertEqualObjects(self.client.params[@"id"], @41);
	XCTAssertEqualObjects(note.text, @"Changed during upload");
	[self.client reply:[self serverNote:@41 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(self.sync.busy);
	XCTAssertFalse(note.needsSync);
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects([self.store.folder readFile:note.localID], note.text);
	[self.store deleteNote:note];
	[self.sync pushChanges];
	XCTAssertEqualObjects(self.client.method, @"DELETE");
	XCTAssertEqualObjects(self.client.path, @"/notes/41");
	[self.client reply:@{}];
	[self openStore:@"test"];
	XCTAssertEqual(self.store.notes.count, 0);
}

- (void) testInterruptedCreateAndRemoteDeletion
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"Keep me once"];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	NSDictionary* acknowledged = [self serverNote:@123 ciphertext:self.client.params[@"text"]];
	[self.client reply:nil];
	XCTAssertNotNil(self.sync.error);
	[self openStore:@"test"];
	[self startSync];
	[self.client reply:@{ @"items": @[acknowledged] }];
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertEqualObjects([self.store.notes.firstObject noteID], @123);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqual(self.store.notes.count, 0);
	XCTAssertEqual(self.store.folder.fileIDs.count, 0);
}

- (void) testWrongKeyAndIncompleteSync
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"Offline"];
	[self startSync];
	NSString* wrong_key = [@"ff" stringByPaddingToLength:64 withString:@"ff" startingAtIndex:0];
	NSDictionary* remote = [self serverNote:@2 ciphertext:[MBNote encryptText:@"Private" withKey:wrong_key]];
	[self.client reply:@{ @"items": @[ remote ] }];
	XCTAssertNotNil(self.sync.error);
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertEqualObjects(note.text, @"Offline");
	[self.sync refresh];
	[self returnNotebooks];
	NSMutableArray* page = [NSMutableArray array];
	for (NSInteger i = 1; i <= 100; i++) {
		[page addObject:[self serverNote:@(i) ciphertext:[MBNote encryptText:@"hello" withKey:TestKey()]]];
	}
	[self.client reply:@{ @"items": page }];
	XCTAssertTrue([self.client.path hasSuffix:@"offset=100"]);
	[self.client reply:nil];
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertEqual(self.store.notes.count, 1);
}

- (void) testBothEditors
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	[main.window.contentView layoutSubtreeIfNeeded];
	XCTAssertGreaterThan(main.tableView.enclosingScrollView.frame.size.width, 170);
	XCTAssertGreaterThan(main.editor.textView.enclosingScrollView.frame.size.width, 250);
	XCTAssertTrue([main.window.toolbar.items valueForKey:@"label"] && [[main.window.toolbar.items valueForKey:@"label"] containsObject:@"Sign in to Micro.blog"]);
	[main newNote:nil];
	MBNote* note = main.editor.note;
	XCTAssertEqual(main.window.firstResponder, main.editor.textView);
	[main.editor.textView insertText:@"One" replacementRange:NSMakeRange(0, 0)];
	XCTAssertEqualObjects(note.text, @"One");
	[main.tableView sendAction:main.tableView.doubleAction to:main.tableView.target];
	NSDictionary* windows = [main valueForKey:@"windows"];
	NSWindowController* window = windows[note.localID];
	MBEditorController* other = (id)window.contentViewController;
	XCTAssertNotNil(other);
	XCTAssertEqualObjects(other.textView.string, @"One");
	[other.textView insertText:@" two" replacementRange:NSMakeRange(3, 0)];
	XCTAssertEqualObjects(main.editor.textView.string, @"One two");
	[main.editor.textView insertText:@" three" replacementRange:NSMakeRange(7, 0)];
	XCTAssertEqualObjects(other.textView.string, @"One two three");
	[main openRow:nil];
	XCTAssertEqual(windows.count, 1);
	[main newNote:nil];
	[other.textView insertText:@"!" replacementRange:NSMakeRange(13, 0)];
	XCTAssertEqualObjects(main.editor.textView.string, @"");
	XCTAssertEqualObjects(note.text, @"One two three!");
	[self.store deleteNote:note];
	XCTAssertEqual(windows.count, 0);
	[main close];
}

- (void) testSignInLink
{
	NSString* code = @"123456789ABCDEF0123456789ABCDEF0";
	NSString* link = [@"strata://signin/" stringByAppendingString:code];
	XCTAssertEqualObjects([MBClient codeFromURL:[NSURL URLWithString:link]], code);
	XCTAssertNil([MBClient codeFromURL:[NSURL URLWithString:@"strata://signin/nope"]]);
	XCTAssertNil([MBClient codeFromURL:[NSURL URLWithString:[link stringByAppendingString:@"?extra"]]]);
	XCTAssertNil([MBNote cleanKey:@"mkeyFAKE"]);
	XCTAssertEqualObjects([MBNote cleanKey:[@"mkey" stringByAppendingString:TestKey()]], TestKey());
}

- (void) testToolbarSearch
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main.window setFrameAutosaveName:@""];
	NSSplitViewController* split = (id)main.window.contentViewController;
	split.splitView.autosaveName = nil;
	[main showWindow:nil];
	[main newNote:nil];
	[self.store editNote:main.editor.note text:@"Reading list\nBooks to pick up this weekend"];
	[main newNote:nil];
	[self.store editNote:main.editor.note text:@"Travel plans\nThursday morning"];

	NSSearchToolbarItem* search = [main valueForKey:@"searchItem"];
	XCTAssertTrue([main.window.toolbar.items containsObject:search]);
	XCTAssertTrue(split.splitViewItems.firstObject.allowsFullHeightLayout);
	for (NSNumber* width in @[@900, @610]) {
		[main.window setContentSize:NSMakeSize(width.doubleValue, 500)];
		[split.splitView setPosition:265 ofDividerAtIndex:0];
		[main.window layoutIfNeeded];
		for (NSView* view in @[ main.tableView.enclosingScrollView, main.editor.textView.enclosingScrollView ]) {
			NSRect frame = [view convertRect:view.bounds toView:nil];
			XCTAssertLessThanOrEqual(NSMaxY(frame), NSMaxY(main.window.contentLayoutRect));
		}

		NSInteger count = main.tableView.numberOfRows;
		[main focusSearch:nil];
		// AppKit may animate the search field open in a narrow window.
		NSPredicate* focused = [NSPredicate predicateWithFormat:@"currentEditor != nil"];
		[self expectationForPredicate:focused evaluatedWithObject:search.searchField handler:nil];
		[self waitForExpectationsWithTimeout:2 handler:nil];
		search.searchField.stringValue = @"books";
		[search.searchField sendAction:search.searchField.action to:search.searchField.target];
		XCTAssertEqual(main.tableView.numberOfRows, 1);
		[main newNote:nil];
		XCTAssertEqualObjects(search.searchField.stringValue, @"");
		XCTAssertEqual(main.tableView.numberOfRows, count + 1);
	}
	[main close];
}

- (void) testNotebookSwitching
{
	XCTAssertTrue([self.store connectAccount:@"test"]);
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @20, @"title": @"Reading" } ];
	NSDictionary* remote = [self serverNote:@77 ciphertext:[MBNote encryptText:@"Remote" withKey:TestKey()]];
	MBNote* note = [MBNote noteWithDictionary:remote notebookID:@10 secretKey:TestKey()];
	XCTAssertTrue([self.store mergeNotes:@[note] notebooks:books]);
	XCTAssertEqual(main.editor.note, note);

	NSPopUpButton* popup = [main valueForKey:@"notebookButton"];
	XCTAssertFalse(popup.hidden);
	[popup selectItemAtIndex:2];
	[popup sendAction:popup.action to:popup.target];
	XCTAssertEqual(main.tableView.numberOfRows, 0);
	XCTAssertNil(main.editor.note);
	[main newNote:nil];
	XCTAssertEqualObjects(main.editor.note.notebookID, @20);
	[popup selectItemAtIndex:0];
	[popup sendAction:popup.action to:popup.target];
	XCTAssertEqual(main.tableView.numberOfRows, 2);
	XCTAssertEqualObjects(main.editor.note.notebookID, @20);
	[main close];
}

- (void) testConflictPreservesBothVersions
{
	[self startSync];
	[self.client reply:@{ @"items": @[ [self serverNote:@44 ciphertext:[MBNote encryptText:@"Original" withKey:TestKey()]] ] }];
	MBNote* local = self.store.notes.firstObject;
	[self.store editNote:local text:@"Local"];
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[ [self serverNote:@44 ciphertext:[MBNote encryptText:@"Remote" withKey:TestKey()]] ] }];
	XCTAssertEqual(self.store.notes.count, 2);
	XCTAssertEqualObjects(local.text, @"Local");
	XCTAssertNil(self.client.params[@"id"]);
	XCTAssertEqualObjects(self.client.params[@"is_encrypted"], @YES);
	[self.client reply:[self serverNote:@45 ciphertext:self.client.params[@"text"]]];
	XCTAssertEqualObjects(local.noteID, @45);
	[self openStore:@"test"];
	XCTAssertEqual(self.store.notes.count, 2);
	XCTAssertEqualObjects([NSSet setWithArray:[self.store.notes valueForKey:@"text"]], ([NSSet setWithArray:@[ @"Local", @"Remote" ]]));
}

- (void) testExternalEditToSyncedNoteStaysLocal
{
	[self startSync];
	NSDictionary* page = @{ @"items": @[ [self serverNote:@12 ciphertext:[MBNote encryptText:@"Synced" withKey:TestKey()]] ] };
	[self.client reply:page];
	MBNote* note = self.store.notes.firstObject;
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:[note.localID stringByAppendingPathExtension:@"md"]];
	XCTAssertTrue([@"From another app" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	[self.store importFiles:[NSSet setWithObject:note.localID]];
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:page];
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertEqualObjects(note.text, @"From another app");
	[self openStore:@"test"];
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"From another app");
}

- (void) testOpenEditorsDuringSignInAndFirstRefresh
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	[main newNote:nil];
	MBNote* note = main.editor.note;
	[main.editor.textView insertText:@"Before" replacementRange:NSMakeRange(0, 0)];
	[main openRow:nil];
	NSWindowController* window = [main valueForKey:@"windows"][note.localID];
	MBEditorController* other = (id)window.contentViewController;
	[self startSync];
	main.sync = self.sync;
	XCTAssertFalse([[main.window.toolbar.items valueForKey:@"label"] containsObject:@"Sign in to Micro.blog"]);
	[other.textView insertText:@" + during" replacementRange:NSMakeRange(6, 0)];
	[self.client reply:@{ @"items": @[ [self serverNote:@5 ciphertext:[MBNote encryptText:@"Other" withKey:TestKey()]] ] }];
	XCTAssertEqual(main.tableView.numberOfRows, 2);
	XCTAssertEqual(main.editor.note, note);
	XCTAssertEqualObjects(main.editor.textView.string, @"Before + during");
	[self.client reply:[self serverNote:@6 ciphertext:self.client.params[@"text"]]];
	XCTAssertEqualObjects(other.note.noteID, @6);
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertEqual(other.note, main.editor.note);
	[main closeEditors];
	[main close];
}

@end
