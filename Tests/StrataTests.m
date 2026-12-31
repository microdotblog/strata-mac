#import <XCTest/XCTest.h>
#import <CloudKit/CloudKit.h>
#import "MBAppDelegate.h"
#import "MBAudioNoteController.h"
#import <AVFoundation/AVFoundation.h>
#import "MBEditorPreferences.h"
#import "MBMarkdownPreview.h"
#import "MBNotesController.h"
#import "MBNotesDatabase.h"
#import "MBNoteExport.h"
#import "MBNotesKeyPanel.h"
#import "MBSettingsController.h"
#import "MBSignIn.h"
#import "MBVersionsController.h"

@interface MBClient (Testing)
- (NSURLRequest *) requestWithMethod:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters;
- (void) reportStatsWithDefaults:(NSUserDefaults *)defaults;
@end

@interface MBAudioNoteController (Testing)
- (BOOL) prepareWriter;
- (void) captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)buffer fromConnection:(AVCaptureConnection *)connection;
- (void) pollForTranscript;
- (void) uploadRecordedFile;
@end

@interface MBAppDelegate (Testing)
- (void) requestKeyForClient:(MBClient *)account;
- (void) signOut:(id)sender;
@end

@interface MBEditorController (Testing)
- (void) copySharedLinkToPasteboard:(NSPasteboard *)pasteboard;
@end

@interface MBNotesController (Testing) <NSMenuItemValidation>
- (void) copySelectedNoteToPasteboard:(NSPasteboard *)pasteboard asHTML:(BOOL)html;
@end

@interface MBVersionsController (Testing)
- (void) copyVersionToPasteboard:(NSPasteboard *)pasteboard;
@end

static NSString* TestKey(void)
{
	return [@"a0" stringByPaddingToLength:64 withString:@"ba" startingAtIndex:0];
}

@interface MBCloudKeyLookup : NSObject
- (void) startWithContainer:(CKContainer *)container completion:(void (^)(NSArray* keys))completion;
@end

// Drive the real record and page callbacks without contacting iCloud.
@interface StubCloudLookup : MBCloudKeyLookup
@property (copy) NSArray* pages;
@property (strong) NSMutableArray* cursors;
@end

@implementation StubCloudLookup
- (void) accountStatusWithCompletionHandler:(void (^)(CKAccountStatus, NSError*))completion
{
	completion(CKAccountStatusAvailable, nil);
}

- (id) privateCloudDatabase
{
	return self;
}

- (CKQueryOperation *) queryForCursor:(CKQueryCursor *)cursor
{
	[self.cursors addObject:cursor ?: NSNull.null];
	return [[CKQueryOperation alloc] init];
}

- (void) addOperation:(CKQueryOperation *)operation
{
	NSUInteger page = self.cursors.count - 1;
	for (id value in self.pages[page]) {
		CKRecord* record = [[CKRecord alloc] initWithRecordType:@"Setting"];
		if (value == NSNull.null) {
			operation.recordMatchedBlock(record.recordID, nil, [MBClient errorWithMessage:@"Record unavailable"]);
		}
		else {
			record[@"notesKey"] = value;
			operation.recordMatchedBlock(record.recordID, record, nil);
		}
	}
	operation.queryCompletionBlock(page + 1 < self.pages.count ? (id)@(page + 1) : nil, nil);
}
@end

@interface StubClient : MBClient
@property (copy) NSString* path;
@property (copy) NSString* method;
@property (copy) NSDictionary* params;
@property (copy) MBResponse completion;
@property (copy) NSDictionary* verificationResponse;
@property (assign) NSUInteger posts;
@property (assign) NSUInteger statsChecks;
@property (copy) NSArray* cloudKeys;
@property (assign) NSUInteger cloudRequests;
@property (assign) BOOL savedCredentials;
@end

@implementation StubClient

- (void) reportStats
{
	self.statsChecks++;
}

- (BOOL) saveCredentials
{
	self.savedCredentials = YES;
	return YES;
}

- (void) fetchCloudKeysWithCompletion:(void (^)(NSArray* keys))completion
{
	self.cloudRequests++;
	completion(self.cloudKeys);
}

- (NSURLSessionDataTask *) request:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters completion:(MBResponse)completion
{
	if (self.verificationResponse && [path isEqual:@"/account/verify"]) {
		completion(self.verificationResponse, nil);
		return nil;
	}
	NSAssert(!self.completion, @"Overlapping requests");
	self.method = method;
	self.path = path;
	self.params = parameters;
	self.completion = completion;
	if ([method isEqual:@"POST"]) {
		self.posts++;
	}
	return nil;
}

- (void) reply:(NSDictionary *)json
{
	MBResponse callback = self.completion;
	self.completion = nil;
	NSAssert(callback, @"Unexpected response");
	callback(json, json ? nil : [MBClient errorWithMessage:@"Offline"]);
}

@end

// Stop before microphone permission. The test supplies a synthetic PCM buffer.
@interface SyntheticAudioClient : StubClient
@end

@implementation SyntheticAudioClient
- (void) checkDictationAccess:(void (^)(NSError* error))completion
{
}
@end

@interface UnwritableKeychainClient : StubClient
@end

@implementation UnwritableKeychainClient
- (BOOL) saveCredentials
{
	return NO;
}
@end

@interface TerminationProbe : NSObject
@property (assign) NSUInteger replies;
@property (assign) BOOL approved;
@end

@implementation TerminationProbe
- (void) replyToApplicationShouldTerminate:(BOOL)approved
{
	self.replies++;
	self.approved = approved;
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
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=0");
	[self.client reply:@{ @"items": @[ @{ @"id": @10, @"title": @"Notebook" } ] }];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks/10?count=100&offset=0");
}

- (void) testEditorSessionAcrossLaunches
{
	[self openStore:@"test"];
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @20, @"title": @"Reading" } ];
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	MBNote* saved = [self.store newNoteInNotebook:@20];
	[self.store editNote:saved text:[@"# Reading\n" stringByPaddingToLength:9000 withString:@"An entry\n" startingAtIndex:0]];
	[self.store editNote:[self.store newNoteInNotebook:@20] text:@"Newest"];
	[self.store editNote:[self.store newNoteInNotebook:@10] text:@"Default"];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	[main selectNotebookID:@20];
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
	XCTAssertEqual(main.editor.note, saved);
	NSTextView* text = main.editor.textView;
	[main.window layoutIfNeeded];
	[text.layoutManager ensureLayoutForTextContainer:text.textContainer];
	[main.window makeFirstResponder:text];
	text.selectedRange = NSMakeRange(328, 5);
	[text scrollPoint:NSMakePoint(0, 485)];
	CGFloat y = text.enclosingScrollView.contentView.bounds.origin.y;
	XCTAssertGreaterThan(y, 400);
	[main close];
	[self openStore:@"other"];
	XCTAssertNil(self.store.editorSession);
	[self openStore:@"test"];
	main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	[main restoreSession];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
	XCTAssertEqualObjects(main.selectedNotebookID, @20);
	XCTAssertEqual(main.window.firstResponder, main.editor.textView);
	XCTAssertEqualObjects(main.editor.note.localID, saved.localID);
	XCTAssertTrue(NSEqualRanges(main.editor.textView.selectedRange, NSMakeRange(328, 5)));
	XCTAssertEqualWithAccuracy(main.editor.textView.enclosingScrollView.contentView.bounds.origin.y, y, 1);
	[main close];
	[self.store editNote:main.editor.note text:@"Short"];
	[main restoreSession];
	XCTAssertEqual(main.editor.textView.selectedRange.location, 5);
	XCTAssertEqual(main.editor.textView.selectedRange.length, 0);
	[self.store deleteNote:main.editor.note];
	[main restoreSession];
	XCTAssertEqualObjects(main.editor.note.text, @"Newest");
}

- (void) testEditorPromptOnlyWhenThereAreNoNotes
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	NSTextField* prompt = [main.editor valueForKey:@"emptyLabel"];
	XCTAssertEqualObjects(prompt.stringValue, @"Create a note with ⌘N");
	XCTAssertFalse(prompt.hidden);

	[main newNote:nil];
	MBNote* note = main.editor.note;
	XCTAssertTrue(prompt.hidden);
	[main.tableView deselectAll:nil];
	XCTAssertNil(main.editor.note);
	XCTAssertTrue(prompt.hidden);

	// The final note is still queued for deletion.
	note.noteID = @42;
	[self.store deleteNote:note];
	XCTAssertFalse(prompt.hidden);
	[main close];
}

- (void) testEmptyNotebookSessionAndMove
{
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @20, @"title": @"Reading" } ];
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main selectNotebookID:@20];
	[main saveSession];
	[main selectNotebookID:@10];
	[main restoreSession];
	XCTAssertEqualObjects(main.selectedNotebookID, @20);
	XCTAssertNil(main.editor.note);
	[main newNote:nil];
	MBNote* note = main.editor.note;
	[self.store editNote:note text:@"Moving"];
	[main saveSession];
	[self.store moveNote:note toNotebookID:@10];
	[main restoreSession];
	XCTAssertEqualObjects(main.selectedNotebookID, @10);
	XCTAssertEqual(main.editor.note, note);
	[main close];
}

- (void) testMarkdownExport
{
	NSMenu* file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
	NSMenu* exportMenu = [file itemWithTitle:@"Export"].submenu;
	XCTAssertEqualObjects([exportMenu.itemArray valueForKey:@"title"], (@[@"Notebook…", @"Note…"]));
	XCTAssertEqualObjects(NSStringFromSelector([exportMenu itemWithTitle:@"Notebook…"].action), @"exportNotebook:");
	XCTAssertEqualObjects(NSStringFromSelector([exportMenu itemWithTitle:@"Note…"].action), @"exportNote:");
	MBNote* first = [self.store newNoteInNotebook:nil];
	NSString* source = @"# Field Notes\n\nBirds 🐦\n";
	[self.store editNote:first text:source];
	MBNoteExport* single = [[MBNoteExport alloc] initWithNote:first];
	XCTAssertEqualObjects(single.name, @"Field Notes.md");
	[self.store editNote:first text:@"# Field Notes\nEdited"];
	NSError* error = nil;
	NSURL* saved = [single writeToURL:[self.root URLByAppendingPathComponent:single.name] error:&error];
	XCTAssertEqualObjects([NSString stringWithContentsOfURL:saved encoding:NSUTF8StringEncoding error:NULL], source);
	[self.store editNote:[self.store newNoteInNotebook:nil] text:@"# Field Notes\nAnother"];
	[self.store editNote:[self.store newNoteInNotebook:nil] text:@"# ../Sub:folder/Name"];
	[self.store editNote:[self.store newNoteInNotebook:@33] text:@"Other notebook"];
	MBNote* deleted = [self.store newNoteInNotebook:nil];
	deleted.noteID = @77;
	[self.store deleteNote:deleted];
	MBNoteExport* notebook = [[MBNoteExport alloc] initWithNotebookID:nil store:self.store];
	XCTAssertEqual(notebook.count, 3);
	NSURL* folder = [notebook writeToURL:self.root error:&error];
	XCTAssertNotNil(folder, @"%@", error);
	NSArray* names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder.path error:NULL];
	XCTAssertEqualObjects([NSSet setWithArray:names], ([NSSet setWithArray:@[@"Field Notes.md", @"Field Notes 2.md", @"Sub-folder-Name.md"]]));
	NSURL* next = [notebook writeToURL:self.root error:&error];
	XCTAssertEqualObjects(next.lastPathComponent, @"Notebook 2");
	XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:folder.path]);
	XCTAssertTrue(first.needsSync);
}

- (void) testNotebookExportUsesAllNotesDespiteSearch
{
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @20, @"title": @"Home/Work" } ];
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	[self.store editNote:[self.store newNoteInNotebook:nil] text:@"Default"];
	[self.store editNote:[self.store newNoteInNotebook:@20] text:@"# Monday\nMeetings"];
	[self.store editNote:[self.store newNoteInNotebook:@20] text:@"# monday\nErrands"];
	[self.store editNote:[self.store newNoteInNotebook:@20] text:[@"🌳" stringByPaddingToLength:200 withString:@"🌳" startingAtIndex:0]];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main selectNotebookID:@20];
	NSSearchField* search = [[main valueForKey:@"searchItem"] searchField];
	search.stringValue = @"Errands";
	[search sendAction:search.action to:search.target];
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	MBNoteExport* export = [[MBNoteExport alloc] initWithNotebookID:main.selectedNotebookID store:self.store];
	XCTAssertEqual(export.count, 3);
	NSError* error = nil;
	NSURL* folder = [export writeToURL:self.root error:&error];
	XCTAssertEqualObjects(folder.lastPathComponent, @"Home-Work", @"%@", error);
	MBNoteImport* imported = [[MBNoteImport alloc] initWithURL:folder error:&error];
	XCTAssertEqual(imported.texts.count, 3);
	XCTAssertTrue([imported.texts containsObject:@"# Monday\nMeetings"]);
	XCTAssertTrue([imported.texts containsObject:@"# monday\nErrands"]);
	XCTAssertFalse([imported.texts containsObject:@"Default"]);
	[main close];
}

- (void) testOpenFileInCurrentNotebook
{
	NSMenu* file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
	XCTAssertEqualObjects([file itemWithTitle:@"Open…"].keyEquivalent, @"o");
	XCTAssertNil([file itemWithTitle:@"Open Note in New Window"]);
	XCTAssertTrue([self.store connectAccount:@"test"]);
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @20, @"title": @"Writing" } ];
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main selectNotebookID:@20];
	NSSearchToolbarItem* search = [main valueForKey:@"searchItem"];
	search.searchField.stringValue = @"nonmatching";
	NSURL* url = [self.root URLByAppendingPathComponent:@"Draft.MD"];
	NSString* text = @"# A draft\n\nOriginal text 🌵";
	XCTAssertTrue([text writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	[app setValue:main forKey:@"main"];
	[app application:NSApp openURLs:@[url]];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"note != nil"] evaluatedWithObject:main.editor handler:nil];
	[self waitForExpectationsWithTimeout:3 handler:nil];
	MBNote* imported = main.editor.note;
	XCTAssertEqualObjects(imported.text, text);
	XCTAssertEqualObjects(imported.notebookID, @20);
	XCTAssertEqualObjects(search.searchField.stringValue, @"");
	XCTAssertEqual(main.tableView.selectedRow, 0);
	XCTAssertEqualObjects([self.store.folder readFile:imported.filename], text);
	[self.store editNote:imported text:@"Only in Strata"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects([NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL], text);
	[main close];
}

- (void) testImportFolderOfflineThenSignIn
{
	NSURL* folder = [self.root URLByAppendingPathComponent:@"Field Notes" isDirectory:YES];
	NSURL* nested = [folder URLByAppendingPathComponent:@"Nested" isDirectory:YES];
	XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtURL:nested withIntermediateDirectories:YES attributes:nil error:NULL]);
	NSArray* names = @[ @"a.md", @"a.txt", @"c.TEXT", @"image.jpg", @".hidden.md", @"Nested/skip.md" ];
	for (NSString* name in names) {
		XCTAssertTrue([name writeToURL:[folder URLByAppendingPathComponent:name] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	}
	XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtURL:[folder URLByAppendingPathComponent:@"alias.md"]
		withDestinationURL:[folder URLByAppendingPathComponent:@"a.md"] error:NULL]);
	NSError* error = nil;
	MBNoteImport* source = [[MBNoteImport alloc] initWithURL:folder error:&error];
	XCTAssertNil(error);
	XCTAssertEqualObjects(source.folderName, @"Field Notes");
	XCTAssertEqualObjects(source.texts, (@[ @"a.md", @"a.txt", @"c.TEXT" ]));
	MBNote* imported = [self.store importNotes:source notebookID:nil error:&error];
	XCTAssertNotNil(imported);
	NSNumber* localID = imported.notebookID;
	XCTAssertLessThan(localID.longLongValue, 0);
	[self openStore:@""];
	XCTAssertEqualObjects(self.store.notebooks.firstObject[@"id"], localID);
	XCTAssertEqual(self.store.notes.count, 3);
	for (MBNote* note in self.store.notes) {
		XCTAssertEqualObjects(note.notebookID, localID);
		XCTAssertEqualObjects([self.store.folder readFile:note.filename], note.text);
	}
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main selectNotebookID:localID];
	[self startSync];
	main.sync = self.sync;
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks");
	XCTAssertEqualObjects(self.client.params[@"name"], @"Field Notes");
	[self.client reply:@{ @"id": @45, @"name": @"Field Notes" }];
	XCTAssertEqualObjects(main.selectedNotebookID, @45);
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @45, @"title": @"Field Notes" } ];
	[self.client reply:@{ @"items": books }];
	[self.client reply:@{ @"items": @[] }];
	[self.client reply:@{ @"items": @[] }];
	for (NSInteger i = 0; i < 3; i++) {
		XCTAssertEqualObjects(self.client.path, @"/notes");
		XCTAssertEqualObjects(self.client.params[@"notebook_id"], @45);
		XCTAssertEqualObjects(self.client.params[@"is_encrypted"], @YES);
		[self.client reply:[self serverNote:@(100 + i) ciphertext:self.client.params[@"text"]]];
	}
	XCTAssertFalse(self.sync.busy);
	XCTAssertEqual(main.tableView.numberOfRows, 3);
	[main close];
	[self openStore:@""];
	XCTAssertEqual(self.store.notebooks.count, 0);
	XCTAssertEqual(self.store.notes.count, 0);
	[self openStore:@"test"];
	XCTAssertEqualObjects(self.store.notebooks, books);
	for (MBNote* note in self.store.notes) {
		XCTAssertEqualObjects(note.notebookID, @45);
		XCTAssertFalse(note.needsSync);
	}
}

- (void) testImportedFolderStaysLocalWithoutNotebookPlan
{
	self.client = [[StubClient alloc] initWithCredentials:@{ @"username": @"test", @"plan": @"free", @"key": TestKey(), @"token": @"test" }];
	[self startSync];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	NSURL* folder = [self.root URLByAppendingPathComponent:@"Local" isDirectory:YES];
	XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
	XCTAssertTrue([@"Local text" writeToURL:[folder URLByAppendingPathComponent:@"draft.text"] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	MBNoteImport* source = [[MBNoteImport alloc] initWithURL:folder error:NULL];
	XCTAssertTrue([main importNotes:source notebookID:nil error:NULL]);
	NSNumber* selected = main.selectedNotebookID;
	XCTAssertLessThan(selected.longLongValue, 0);
	XCTAssertEqualObjects(main.editor.note.text, @"Local text");
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqualObjects(main.selectedNotebookID, selected);
	XCTAssertEqual(self.store.notebooks.count, 2);
	XCTAssertFalse(self.sync.canDeleteNotebook);
	XCTAssertEqual(self.client.posts, 0);
	MBNote* regular = [self.store newNoteInNotebook:@10];
	[self.store editNote:regular text:@"Normal sync"];
	[self.sync pushChanges];
	XCTAssertEqualObjects(self.client.params[@"notebook_id"], @10);
	[self.client reply:[self serverNote:@90 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(self.sync.busy);
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertEqualObjects(main.editor.note.notebookID, selected);
	[main close];
}

- (void) testInvalidFolderImport
{
	NSURL* folder = [self.root URLByAppendingPathComponent:@"Empty" isDirectory:YES];
	XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
	NSError* error = nil;
	XCTAssertNil([[MBNoteImport alloc] initWithURL:folder error:&error]);
	XCTAssertNotNil(error);
	XCTAssertTrue([@"Good text" writeToURL:[folder URLByAppendingPathComponent:@"a.md"] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	NSData* invalid = [NSData dataWithBytes:"\xff\xff" length:2];
	XCTAssertTrue([invalid writeToURL:[folder URLByAppendingPathComponent:@"b.txt"] atomically:YES]);
	error = nil;
	XCTAssertNil([[MBNoteImport alloc] initWithURL:folder error:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(self.store.notes.count, 0);
	XCTAssertEqual(self.store.notebooks.count, 0);
}

- (void) testLocalFilesAndAccountIsolation
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"# An idea\n\nA local note. 🌵"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects([self.store.folder readFile:note.filename], note.text);
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 1);
	MBNote* saved = self.store.notes.firstObject;
	XCTAssertNil(saved.noteID);
	XCTAssertEqualObjects(saved.text, note.text);
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:@"Extra.md"];
	XCTAssertTrue([@"From Finder" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	[self.store importFiles:[NSSet setWithObject:@"Extra.md"]];
	XCTAssertEqual(self.store.notes.count, 2);
	NSString* filename = saved.filename;
	[self.store deleteNote:saved];
	XCTAssertNil([self.store.folder readFile:filename]);
	XCTAssertTrue([self.store connectAccount:@"test"]);
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 0);
	[self openStore:@"test"];
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"From Finder");
	XCTAssertTrue([self.store.notes.firstObject needsSync]);
}

- (void) testBetaFilesKeepTheirOriginalAccountsAndIDs
{
	MBNotesDatabase* db = [self.store valueForKey:@"database"];
	MBNote* beta = [MBNote new];
	beta.noteID = @31;
	beta.notebookID = @10;
	beta.text = @"Private account A note";
	beta.fileDigest = [MBNote digestForText:beta.text];
	XCTAssertTrue([db saveNote:beta username:@"other"]);
	NSURL* legacy = [self.store.folder.url URLByAppendingPathComponent:[beta.localID stringByAppendingPathExtension:@"md"]];
	XCTAssertTrue([beta.text writeToURL:legacy atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	MBNote* interrupted = [MBNote new];
	interrupted.text = @"Interrupted save";
	XCTAssertTrue([db saveNote:interrupted username:@"third"]);
	NSURL* second = [self.store.folder.url URLByAppendingPathComponent:[interrupted.localID stringByAppendingPathExtension:@"md"]];
	XCTAssertTrue([interrupted.text writeToURL:second atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	for (NSString* column in @[@"filename", @"file_id", @"generated_stem"]) {
		XCTAssertTrue([db executeUpdate:[@"ALTER TABLE notes DROP COLUMN " stringByAppendingString:column] withArgumentsInArray:@[]]);
	}
	[self openStore:@"test"];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertEqual(self.store.notes.count, 0);
	XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:legacy.path]);
	[self openStore:@"other"];
	XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:legacy.path]);
	XCTAssertEqualObjects([self.store.folder readFile:@"Private account A note.md"], beta.text);
	[self openStore:@"other"];
	XCTAssertEqual(self.store.notes.count, 1);
	MBNote* restored = self.store.notes.firstObject;
	XCTAssertEqualObjects(restored.localID, beta.localID);
	XCTAssertEqualObjects(restored.noteID, beta.noteID);
	XCTAssertFalse(restored.needsSync);
	[self openStore:@"third"];
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertEqualObjects([self.store.notes.firstObject localID], interrupted.localID);
	XCTAssertEqualObjects([self.store.folder readFile:@"Interrupted save.md"], interrupted.text);
}

- (void) testTitleFilenames
{
	MBNotesFolder* folder = self.store.folder;
	MBNote* first = [self.store newNoteInNotebook:nil text:@"# Plans/ideas:notes.md\nBody"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(first.filename, @"Plans-ideas-notes.md");
	MBNote* second = [self.store newNoteInNotebook:nil text:@"plans-ideas-notes\nOther"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(second.filename, @"plans-ideas-notes 2.md");
	[self.store editNote:first text:@"# Revised"];
	XCTAssertTrue([self.store flush]);
	XCTAssertNil([folder readFile:@"Plans-ideas-notes.md"]);
	XCTAssertEqualObjects([folder readFile:@"Revised.md"], first.text);
	[self.store editNote:first text:@"# revised"];
	[self.store editNote:second text:@"plans-ideas-notes\nNew body"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(second.filename, @"plans-ideas-notes 2.md");
	XCTAssertTrue([folder.filenames containsObject:@"revised.md"]);
	XCTAssertEqualObjects([folder readFile:second.filename], second.text);
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 2);
	MBNote* blank = [self.store newNoteInNotebook:nil];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(blank.filename, @"New Note.md");
	[self.store editNote:blank text:[@"🌵" stringByPaddingToLength:180 withString:@"🌵" startingAtIndex:0]];
	XCTAssertTrue([self.store flush]);
	XCTAssertLessThanOrEqual([blank.filename lengthOfBytesUsingEncoding:NSUTF8StringEncoding], 203);
	XCTAssertEqualObjects([self.store.folder readFile:blank.filename], blank.text);
}

- (void) testMarkdownFilenamesUseVisibleText
{
	NSString* path = [@"article" stringByPaddingToLength:160 withString:@"-long" startingAtIndex:0];
	NSString* source = [NSString stringWithFormat:@"## [**Reuters**](https://example.org/%@) on *Strata*\nBody", path];
	MBNote* note = [self.store newNoteInNotebook:nil text:source];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(note.filename, @"Reuters on Strata.md");
	XCTAssertEqualObjects([self.store.folder readFile:note.filename], source);
	XCTAssertEqualObjects([[MBNoteExport alloc] initWithNote:note].name, note.filename);

	MBNote* other = [self.store newNoteInNotebook:nil text:@"**Reuters on Strata**"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(other.filename, @"Reuters on Strata 2.md");
	[self.store editNote:note text:@"**And this** is a test. Hello, one, two, three."];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(note.filename, @"And this is a test. Hello, one, two, three.md");
	[self.store editNote:note text:@"> ![Photo](photo.jpg) and `code_name`"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(note.filename, @"Photo and code_name.md");
}

- (void) testFinderRenamePreservesSyncedNote
{
	[self startSync];
	[self.client reply:@{ @"items": @[ [self serverNote:@12 ciphertext:[MBNote encryptText:@"# Title" withKey:TestKey()]] ] }];
	MBNote* note = self.store.notes.firstObject;
	NSString* identity = note.localID;
	NSURL* folder = self.store.folder.url;
	XCTAssertEqualObjects(note.filename, @"Title.md");
	NSURL* manual = [folder URLByAppendingPathComponent:@"My own name.md"];
	XCTAssertTrue([NSFileManager.defaultManager moveItemAtURL:[folder URLByAppendingPathComponent:note.filename] toURL:manual error:NULL]);
	[self.store importFiles:[NSSet setWithObjects:@"Title.md", manual.lastPathComponent, nil]];
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertFalse(note.needsSync);
	XCTAssertFalse(note.hasExternalEdit);
	XCTAssertEqualObjects(note.text, @"# Title");
	XCTAssertEqualObjects(note.filename, manual.lastPathComponent);
	[self openStore:@"test"];
	note = self.store.notes.firstObject;
	XCTAssertEqualObjects(note.localID, identity);
	XCTAssertEqualObjects(note.noteID, @12);
	[self.store editNote:note text:@"# Changed"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects([self.store.folder readFile:manual.lastPathComponent], note.text);
	XCTAssertEqualObjects(self.store.folder.filenames, @[manual.lastPathComponent]);
}

- (void) testFinderCopyAndRenameWhileClosed
{
	MBNote* original = [self.store newNoteInNotebook:nil text:@"Original"];
	XCTAssertTrue([self.store flush]);
	NSURL* folder = self.store.folder.url;
	NSURL* old = [folder URLByAppendingPathComponent:original.filename];
	NSURL* renamed = [folder URLByAppendingPathComponent:@"Custom.md"];
	NSURL* copy = [folder URLByAppendingPathComponent:@"Copy.md"];
	self.store = nil;
	XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:old toURL:copy error:NULL]);
	XCTAssertTrue([NSFileManager.defaultManager moveItemAtURL:old toURL:renamed error:NULL]);
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 2);
	for (MBNote* note in self.store.notes) {
		if ([note.localID isEqual:original.localID]) {
			XCTAssertEqualObjects(note.filename, @"Custom.md");
			XCTAssertEqualObjects(note.fileID, original.fileID);
		}
		else {
			XCTAssertEqualObjects(note.filename, @"Copy.md");
			[self.store editNote:note text:@"Edited copy"];
		}
	}
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects([self.store.folder readFile:@"Custom.md"], @"Original");
	XCTAssertEqualObjects([self.store.folder readFile:@"Copy.md"], @"Edited copy");
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 2);
}

- (void) testFinderRenameWithReplacementFileID
{
	MBNote* note = [self.store newNoteInNotebook:nil text:@"One"];
	XCTAssertTrue([self.store flush]);
	NSURL* folder = self.store.folder.url;
	NSURL* original = [folder URLByAppendingPathComponent:note.filename];
	NSURL* replacement = [folder URLByAppendingPathComponent:@"Renamed.md"];
	// A copy followed by removal preserves the extended attribute but changes the inode.
	XCTAssertTrue([NSFileManager.defaultManager copyItemAtURL:original toURL:replacement error:NULL]);
	XCTAssertTrue([NSFileManager.defaultManager removeItemAtURL:original error:NULL]);
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 1);
	MBNote* restored = self.store.notes.firstObject;
	XCTAssertEqualObjects(restored.localID, note.localID);
	XCTAssertNotEqualObjects(restored.fileID, note.fileID);
	XCTAssertEqualObjects(restored.filename, @"Renamed.md");
}

- (void) testFinderRenameDuringPendingSave
{
	MBNote* note = [self.store newNoteInNotebook:nil text:@"First"];
	XCTAssertTrue([self.store flush]);
	NSURL* folder = self.store.folder.url;
	NSURL* manual = [folder URLByAppendingPathComponent:@"Manual.md"];
	[self.store editNote:note text:@"New title"];
	XCTAssertTrue([NSFileManager.defaultManager moveItemAtURL:[folder URLByAppendingPathComponent:note.filename] toURL:manual error:NULL]);
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(note.filename, @"Manual.md");
	XCTAssertEqualObjects([self.store.folder readFile:@"Manual.md"], @"New title");
	[self openStore:@""];
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertEqualObjects([self.store.notes.firstObject localID], note.localID);
	[self.store deleteNote:self.store.notes.firstObject];
	XCTAssertEqual(self.store.folder.filenames.count, 0);
}

- (void) testFilenameFallbackAndAccountIsolation
{
	[self openStore:@"one"];
	MBNote* note = [self.store newNoteInNotebook:nil text:@"Title"];
	XCTAssertTrue([self.store flush]);
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:note.filename];
	XCTAssertTrue([@"Updated" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	[self.store importFiles:[NSSet setWithObject:note.filename]];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(note.filename, @"Updated.md");
	XCTAssertEqual(self.store.notes.count, 1);
	[self openStore:@"two"];
	XCTAssertEqual(self.store.notes.count, 0);
	MBNote* other = [self.store newNoteInNotebook:nil text:@"Updated"];
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects(other.filename, @"Updated 2.md");
	[self openStore:@"one"];
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertEqualObjects([self.store.notes.firstObject localID], note.localID);
}

- (void) startSyncWithCheckpoint
{
	XCTAssertTrue([self.store connectAccount:@"test"]);
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[self.sync start];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=0");
	[self.client reply:@{ @"items": @[@{ @"id": @10, @"title": @"Notebook" }], @"_microblog": @{ @"sync_time": @100 } }];
	[self.client reply:@{ @"items": @[
		[self serverNote:@1 ciphertext:[MBNote encryptText:@"First" withKey:TestKey()]],
		[self serverNote:@2 ciphertext:[MBNote encryptText:@"Second" withKey:TestKey()]]
	] }];
	XCTAssertTrue(self.sync.ready);
}

- (NSDictionary *) changedNote:(NSNumber *)noteID text:(NSString *)text book:(NSNumber *)book
{
	NSMutableDictionary* item = [[self serverNote:noteID ciphertext:[MBNote encryptText:text withKey:TestKey()]] mutableCopy];
	item[@"_microblog"] = @{ @"notebook_id": book, @"is_encrypted": @YES };
	return item;
}

- (void) testIncrementalRefreshOnActivationAndTimer
{
	[self startSyncWithCheckpoint];
	MBNote* first = self.store.notes.firstObject;
	MBAppDelegate* app = [self appWithSync];
	[app applicationDidBecomeActive:[NSNotification notificationWithName:NSApplicationDidBecomeActiveNotification object:NSApp]];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=100");
	NSDictionary* unchanged = @{ @"since_time": @100, @"total": @2, @"ids": @[@1, @2], @"items": @[] };
	[self.client reply:@{ @"items": self.store.notebooks, @"_microblog": @{ @"sync_time": @110, @"changes": unchanged } }];
	XCTAssertNil(self.client.completion);
	XCTAssertFalse(self.sync.busy);
	XCTAssertEqual(first, self.store.notes.firstObject);

	[[self.sync valueForKey:@"refreshTimer"] fire];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=110");
	NSArray* books = [self.store.notebooks arrayByAddingObject:@{ @"id": @20, @"title": @"Travel" }];
	NSDictionary* changes = @{ @"since_time": @110, @"total": @2, @"ids": @[@1, @3],
		@"items": @[ [self changedNote:@1 text:@"Edited" book:@20], [self changedNote:@3 text:@"New" book:@10] ] };
	[self.client reply:@{ @"items": books, @"_microblog": @{ @"sync_time": @120, @"changes": changes } }];
	XCTAssertNil(self.client.completion);
	XCTAssertEqualObjects(first.text, @"Edited");
	XCTAssertEqualObjects(first.notebookID, @20);
	XCTAssertEqualObjects([self.store.notes valueForKey:@"noteID"], (@[@1, @3]));
	XCTAssertEqualObjects([self.store.notes.lastObject text], @"New");
	[self.sync refresh];
	[self returnNotebooks];
	MBNotesController* main = [app valueForKey:@"main"];
	[main close];
}

- (void) testIncrementalRefreshAfterRelaunchAndKeyChange
{
	[self startSyncWithCheckpoint];
	[self openStore:@"test"];
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[self.sync start];
	XCTAssertFalse(self.sync.ready);
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=100");
	[self.client reply:nil];
	XCTAssertFalse(self.sync.ready);
	[self.sync refreshAutomatically];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=100");
	NSDictionary* changes = @{ @"since_time": @100, @"total": @2, @"ids": @[@1, @2],
		@"items": @[ [self changedNote:@2 text:@"New version" book:@10] ] };
	[self.client reply:@{ @"items": self.store.notebooks, @"_microblog": @{ @"sync_time": @120, @"changes": changes } }];
	XCTAssertEqualObjects([self.store.notes.lastObject text], @"New version");
	XCTAssertTrue(self.sync.ready);
	[self.sync stop];
	NSString* otherKey = [@"ff" stringByPaddingToLength:64 withString:@"ff" startingAtIndex:0];
	self.client = [self.client clientWithSecretKey:otherKey];
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[self.sync start];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[[self serverNote:@1 ciphertext:[MBNote encryptText:@"First" withKey:TestKey()]]] }];
	XCTAssertFalse(self.sync.ready);
	XCTAssertEqual(self.client.posts, 0u);
}

- (void) testIncrementalRefreshKeepsSkippedNotesAcrossLaunches
{
	[self startSyncWithCheckpoint];
	[self.sync refresh];
	[self.client reply:@{ @"items": self.store.notebooks, @"_microblog": @{ @"sync_time": @105 } }];
	[self.client reply:@{ @"items": @[
		[self serverNote:@1 ciphertext:@"invalid"],
		[self serverNote:@2 ciphertext:[MBNote encryptText:@"Second" withKey:TestKey()]]
	] }];
	XCTAssertTrue(self.sync.ready);
	[self openStore:@"test"];
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[self.sync start];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=105");
	NSDictionary* changes = @{ @"since_time": @105, @"total": @2, @"ids": @[@1, @2], @"items": @[] };
	[self.client reply:@{ @"items": self.store.notebooks, @"_microblog": @{ @"sync_time": @110, @"changes": changes } }];
	XCTAssertTrue(self.sync.ready);
	XCTAssertNil(self.client.completion);
	XCTAssertTrue([self.sync.warning containsString:@"1 note"]);
	MBNote* skipped = [self.store.notes filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"noteID == 1"]].firstObject;
	XCTAssertTrue([self.sync isNoteUnreadable:skipped]);
	XCTAssertEqualObjects(skipped.text, @"First");
	[self.store editNote:skipped text:@"Pending"];
	[self.sync pushChanges];
	XCTAssertEqual(self.client.posts, 0u);
}

- (void) testIncrementalRefreshPreservesLocalEditsAndDetectsDeletion
{
	[self startSyncWithCheckpoint];
	MBNote* first = self.store.notes.firstObject;
	[self.store editNote:first text:@"Local edit"];
	[self.sync refreshAutomatically];
	NSDictionary* changes = @{ @"since_time": @100, @"total": @1, @"ids": @[@1], @"items": @[] };
	[self.client reply:@{ @"items": self.store.notebooks, @"_microblog": @{ @"sync_time": @110, @"changes": changes } }];
	XCTAssertEqualObjects(self.store.notes, @[first]);
	XCTAssertEqualObjects(first.text, @"Local edit");
	XCTAssertTrue(first.needsSync);
	XCTAssertNil(self.client.completion);
	[self.sync pushChanges];
	XCTAssertEqualObjects(self.client.params[@"id"], @1);
	[self.client reply:[self serverNote:@1 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(first.needsSync);
}

- (void) testIncompleteChangesFallBackWithoutApplyingPartialResults
{
	[self startSyncWithCheckpoint];
	[self.sync refreshAutomatically];
	NSDictionary* changes = @{ @"since_time": @100, @"total": @2, @"ids": @[@1, @3],
		@"items": @[ [self changedNote:@1 text:@"Partial" book:@10] ] };
	[self.client reply:@{ @"items": self.store.notebooks, @"_microblog": @{ @"sync_time": @110, @"changes": changes } }];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks/10?count=100&offset=0");
	XCTAssertEqualObjects([self.store.notes valueForKey:@"text"], (@[@"First", @"Second"]));
	[self.client reply:nil];
	XCTAssertFalse(self.sync.ready);
	[self.sync refreshAutomatically];
	[self returnNotebooks];
	XCTAssertEqualObjects([self.store.notes valueForKey:@"text"], (@[@"First", @"Second"]));
}

- (void) testAutomaticRefreshAndDelayedUpload
{
	[self startSync];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	XCTAssertFalse([[main.window.toolbar.items valueForKey:@"itemIdentifier"] containsObject:@"Account"]);
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	[app setValue:main forKey:@"main"];
	NSNotification* activation = [NSNotification notificationWithName:NSApplicationDidBecomeActiveNotification object:NSApp];
	[app applicationDidBecomeActive:activation];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertNil(self.client.completion);

	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"First"];
	NSTimer* first = [self.sync valueForKey:@"saveTimer"];
	[self.store editNote:note text:@"First and last"];
	XCTAssertFalse(first.valid);
	NSTimer* last = [self.sync valueForKey:@"saveTimer"];
	XCTAssertEqualWithAccuracy(last.fireDate.timeIntervalSinceNow, 3, 0.25);
	[app applicationDidBecomeActive:activation];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqual(self.client.posts, 0);
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"posts == 1"] evaluatedWithObject:self.client handler:nil];
	[self waitForExpectationsWithTimeout:5 handler:nil];
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], @"First and last");

	// Returning during a write should produce one fetch after the write finishes.
	[app applicationDidBecomeActive:activation];
	[app applicationDidBecomeActive:activation];
	NSDictionary* saved = [self serverNote:@41 ciphertext:self.client.params[@"text"]];
	[self.client reply:saved];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[saved] }];
	XCTAssertNil(self.client.completion);
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertFalse(note.needsSync);
	[main close];
}

- (MBAppDelegate *) appWithSync
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	[app setValue:main forKey:@"main"];
	return app;
}

- (void) testBackgroundPushAndQuitDuringUpload
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBAppDelegate* app = [self appWithSync];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"Before switching apps"];
	NSTimer* save = [self.sync valueForKey:@"saveTimer"];
	[app applicationDidResignActive:[NSNotification notificationWithName:NSApplicationDidResignActiveNotification object:NSApp]];
	XCTAssertFalse(save.valid);
	XCTAssertEqualObjects([self.store.folder readFile:note.filename], note.text);
	XCTAssertEqual(self.client.posts, 1);
	NSDictionary* initial = [self serverNote:@73 ciphertext:self.client.params[@"text"]];
	[self.store editNote:note text:@"One last edit"];
	TerminationProbe* probe = [[TerminationProbe alloc] init];
	XCTAssertEqual([app applicationShouldTerminate:(id)probe], NSTerminateLater);
	XCTAssertEqual(self.client.posts, 1);
	[self.client reply:initial];
	XCTAssertEqual(probe.replies, 0);
	XCTAssertEqualObjects(self.client.params[@"id"], @73);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], @"One last edit");
	[self.client reply:[self serverNote:@73 ciphertext:self.client.params[@"text"]]];
	XCTAssertEqual(probe.replies, 1);
	XCTAssertTrue(probe.approved);
	XCTAssertFalse(note.needsSync);
	XCTAssertNil([app valueForKey:@"terminationTimer"]);
}

- (void) testQuitTimeoutKeepsPendingCreateForNextLaunch
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBAppDelegate* app = [self appWithSync];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"Keep this edit"];
	TerminationProbe* probe = [[TerminationProbe alloc] init];
	XCTAssertEqual([app applicationShouldTerminate:(id)probe], NSTerminateLater);
	XCTAssertEqual(self.client.posts, 1);
	NSDictionary* saved = [self serverNote:@74 ciphertext:self.client.params[@"text"]];
	[[app valueForKey:@"terminationTimer"] fire];
	XCTAssertTrue(probe.approved);
	[self.client reply:saved];
	XCTAssertEqual(probe.replies, 1);
	[self openStore:@"test"];
	XCTAssertTrue([self.store.notes.firstObject needsSync]);
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"Keep this edit");
	[self startSync];
	[self.client reply:@{ @"items": @[saved] }];
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertFalse([self.store.notes.firstObject needsSync]);
}

- (void) testQuitDuringRefreshOnlyWaitsForPendingChanges
{
	[self startSync];
	MBAppDelegate* app = [self appWithSync];
	TerminationProbe* probe = [[TerminationProbe alloc] init];
	XCTAssertEqual([app applicationShouldTerminate:(id)probe], NSTerminateNow);
	[self.client reply:@{ @"items": @[] }];
	[self startSync];
	app = [self appWithSync];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"During sync"];
	XCTAssertEqual([app applicationShouldTerminate:(id)probe], NSTerminateLater);
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertEqual(probe.replies, 0);
	[self.client reply:nil];
	XCTAssertTrue(probe.approved);
	XCTAssertTrue(note.needsSync);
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
	XCTAssertEqualObjects([self.store.folder readFile:note.filename], note.text);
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
	XCTAssertEqual(self.store.folder.filenames.count, 0);
}

- (void) testFirstSyncShowsEditablePageBeforeDownloadingRemainingNotes
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[self startSync];
	main.sync = self.sync;
	NSMutableArray* page = [NSMutableArray array];
	for (NSInteger i = 1; i <= 100; i++) {
		[page addObject:[self serverNote:@(i) ciphertext:[MBNote encryptText:@"First page" withKey:TestKey()]]];
	}
	[self.client reply:@{ @"items": page }];
	XCTAssertTrue([self.client.path hasSuffix:@"offset=100"]);
	XCTAssertTrue(self.sync.busy);
	XCTAssertFalse(self.sync.ready);
	XCTAssertEqualObjects(main.selectedNotebookID, @10);
	XCTAssertEqual(main.tableView.numberOfRows, 100);
	XCTAssertEqualObjects(main.editor.textView.string, @"First page");
	MBNote* selected = main.editor.note;
	[main.editor.textView insertText:@" edited" replacementRange:NSMakeRange(10, 0)];
	[self.sync pushChanges];
	XCTAssertEqual(self.client.posts, 0);
	[self.client reply:@{ @"items": @[[self sharedNote:@101 text:@"Last page"]] }];
	XCTAssertEqual(main.tableView.numberOfRows, 101);
	XCTAssertEqual(main.editor.note, selected);
	XCTAssertEqualObjects(main.editor.textView.string, @"First page edited");
	XCTAssertEqualObjects(self.client.params[@"id"], selected.noteID);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], selected.text);
	[self.client reply:[self serverNote:selected.noteID ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(self.sync.busy);
	XCTAssertTrue(self.sync.ready);
	XCTAssertEqual(self.client.posts, 1);
	[main close];
	[self openStore:@"test"];
	XCTAssertEqual(self.store.notes.count, 101);
}

- (void) testFirstSyncShowsNotebookMenuAndKeepsSelection
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	XCTAssertTrue([self.store connectAccount:@"test"]);
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	main.sync = self.sync;
	[self.sync start];
	NSArray* books = @[@{@"id": @20, @"title": @"Reading"}, @{@"id": @10, @"title": @"Notebook"}];
	[self.client reply:@{ @"items": books }];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks/10?count=100&offset=0");
	[self.client reply:@{ @"items": @[[self sharedNote:@1 text:@"First"]] }];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks/20?count=100&offset=0");
	XCTAssertTrue(self.sync.busy);
	NSPopUpButton* popup = [main valueForKey:@"notebookButton"];
	XCTAssertEqualObjects(popup.titleOfSelectedItem, @"Notebook");
	XCTAssertEqualObjects([popup itemAtIndex:0].title, @"Reading");
	XCTAssertEqualObjects([main.viewMenu itemAtIndex:0].representedObject, @20);
	XCTAssertEqualObjects(main.editor.note.text, @"First");
	[main selectNotebookID:@20];
	[self.client reply:@{ @"items": @[[self sharedNote:@2 text:@"Second"]] }];
	XCTAssertEqualObjects(main.selectedNotebookID, @20);
	XCTAssertEqualObjects(main.editor.note.text, @"Second");
	XCTAssertEqual(self.store.notes.count, 2);

	// An ordinary refresh must leave the existing cache intact until complete.
	[self.sync refresh];
	[self.client reply:@{ @"items": books }];
	[self.client reply:@{ @"items": @[[self sharedNote:@2 text:@"Changed"]] }];
	XCTAssertEqualObjects(main.editor.note.text, @"Second");
	[self.client reply:nil];
	XCTAssertEqual(self.store.notes.count, 2);
	XCTAssertEqualObjects(main.editor.note.text, @"Second");
	[main close];
}

- (void) testFirstPageEditsSurviveInterruptedSync
{
	XCTAssertTrue([self.store connectAccount:@"test"]);
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[self.sync start];
	NSArray* books = @[@{@"id": @10, @"title": @"Notebook"}, @{@"id": @20, @"title": @"Reading"}];
	[self.client reply:@{ @"items": books }];
	[self.client reply:@{ @"items": @[[self sharedNote:@1 text:@"Original"], [self sharedNote:@2 text:@"Untouched"]] }];
	XCTAssertEqual(self.store.notes.count, 2);
	MBNote* edited = self.store.notes.firstObject;
	[self.store editNote:edited text:@"Keep this edit"];
	[self.client reply:nil];
	XCTAssertNotNil(self.sync.error);
	XCTAssertFalse(self.sync.ready);
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertEqualObjects(self.store.notes, (@[edited]));
	[self openStore:@"test"];
	XCTAssertEqualObjects(self.store.notebooks, books);
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"Keep this edit");
	XCTAssertTrue([self.store.notes.firstObject needsSync]);
}

- (void) testWrongKeyAndIncompleteSync
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"Offline"];
	[self startSync];
	NSString* wrong_key = [@"ff" stringByPaddingToLength:64 withString:@"ff" startingAtIndex:0];
	NSDictionary* remote = [self serverNote:@2 ciphertext:[MBNote encryptText:@"Private" withKey:wrong_key]];
	[self.client reply:@{ @"items": @[ remote, [self sharedNote:@3 text:@"Shared"], [self serverNote:@4 ciphertext:@""] ] }];
	XCTAssertNotNil(self.sync.error);
	XCTAssertTrue([self.sync.error.localizedDescription containsString:@"Settings → Security"]);
	XCTAssertNil(self.sync.warning);
	XCTAssertFalse(self.sync.ready);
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
	XCTAssertEqual(self.store.notes.count, 101);
	[self.client reply:nil];
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertEqual(self.store.notes.count, 1);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": page }];
	XCTAssertEqual(self.store.notes.count, 101);
	[self.sync stop];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqualObjects(self.store.notes, (@[note]));
	XCTAssertEqual(self.client.posts, 0);
}

- (void) testNoteRejectionDoesNotBlockOtherUploads
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* good = [self.store newNoteInNotebook:@10 text:@"Good"];
	MBNote* rejected = [self.store newNoteInNotebook:@10 text:@"Rejected"];
	[self.sync pushChanges];
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], rejected.text);
	MBResponse reply = self.client.completion;
	self.client.completion = nil;
	reply(nil, [NSError errorWithDomain:@"Micro.blog" code:422 userInfo:@{ NSLocalizedDescriptionKey: @"Private server response" }]);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], good.text);
	NSDictionary* saved = [self serverNote:@11 ciphertext:self.client.params[@"text"]];
	[self.client reply:saved];
	XCTAssertFalse(self.sync.busy);
	XCTAssertFalse(good.needsSync);
	XCTAssertTrue(rejected.needsSync);
	XCTAssertNil(rejected.pendingCreate);
	XCTAssertEqual(self.sync.error.code, 422);
	NSString* log = [self.store.log.displayLines componentsJoinedByString:@"\n"];
	XCTAssertTrue([log containsString:@"HTTP 422"]);
	XCTAssertFalse([log containsString:@"Private server response"]);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[saved] }];
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], rejected.text);
	[self.client reply:[self serverNote:@12 ciphertext:self.client.params[@"text"]]];
	XCTAssertNil(self.sync.error);
	XCTAssertFalse(rejected.needsSync);
}

- (void) testWrappedAndUnpaddedNoteData
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	NSString* encrypted = [MBNote encryptText:@"ABC" withKey:TestKey()];
	NSString* unpadded = [encrypted stringByReplacingOccurrencesOfString:@"=" withString:@""];
	XCTAssertEqualObjects([self.sync textForVersion:[self sharedNote:@1 text:unpadded]], @"ABC");
	NSMutableString* wrapped = [unpadded mutableCopy];
	[wrapped insertString:@"\r\n" atIndex:12];
	XCTAssertEqualObjects([MBNote decryptText:wrapped withKey:TestKey()], @"ABC");
	XCTAssertEqualObjects([self.sync textForVersion:[self serverNote:@1 ciphertext:wrapped]], @"ABC");
	NSMutableString* damaged = [wrapped mutableCopy];
	[damaged replaceCharactersInRange:NSMakeRange(0, 1) withString:[wrapped hasPrefix:@"A"] ? @"B" : @"A"];
	XCTAssertNil([self.sync textForVersion:[self serverNote:@1 ciphertext:damaged]]);
	NSString* plain = @"This was previously a shared note with several words in it";
	XCTAssertEqualObjects([self.sync textForVersion:[self sharedNote:@2 text:plain]], plain);
	[wrapped insertString:@"!" atIndex:15];
	XCTAssertNil([MBNote decryptText:wrapped withKey:TestKey()]);
}

- (void) testUnreadableNoteDoesNotBlockLaterPages
{
	MBNote* local = [self.store newNoteInNotebook:nil];
	[self.store editNote:local text:@"Local draft"];
	[self startSync];
	NSDictionary* locked = [self serverNote:@4 ciphertext:[MBNote encryptText:@"Other key" withKey:[@"ff" stringByPaddingToLength:64 withString:@"ff" startingAtIndex:0]]];
	NSDictionary* readable = [self serverNote:@5 ciphertext:[MBNote encryptText:@"Readable" withKey:TestKey()]];
	NSMutableArray* page = [NSMutableArray arrayWithObject:locked];
	for (NSInteger i = 10; i < 109; i++) {
		[page addObject:[self sharedNote:@(i) text:@"Shared"]];
	}
	[self.client reply:@{ @"items": page }];
	XCTAssertTrue([self.client.path hasSuffix:@"offset=100"]);
	XCTAssertEqual(self.client.posts, 0);
	[self.client reply:@{ @"items": @[readable] }];
	XCTAssertEqualObjects(self.client.path, @"/notes");
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], local.text);
	[self.client reply:[self serverNote:@123 ciphertext:self.client.params[@"text"]]];
	XCTAssertTrue(self.sync.ready);
	XCTAssertNil(self.sync.error);
	XCTAssertTrue([self.sync.warning containsString:@"1 note"]);
	XCTAssertEqual(self.store.notes.count, 101);
	XCTAssertTrue([[self.store.notes valueForKey:@"text"] containsObject:@"Readable"]);
	XCTAssertFalse([[self.store.notes valueForKey:@"noteID"] containsObject:@4]);
}

- (void) testUnreadableNotePreservesCacheAndPendingEdit
{
	[self startSync];
	NSDictionary* first = [self serverNote:@1 ciphertext:[MBNote encryptText:@"Original" withKey:TestKey()]];
	NSDictionary* second = [self serverNote:@2 ciphertext:[MBNote encryptText:@"Readable" withKey:TestKey()]];
	[self.client reply:@{ @"items": @[first, second] }];
	MBNote* cached = self.store.notes.firstObject;
	[self.store editNote:cached text:@"Pending change"];
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[ [self serverNote:@1 ciphertext:@"truncated"], second ] }];
	XCTAssertTrue(self.sync.ready);
	XCTAssertTrue([self.sync isNoteUnreadable:cached]);
	XCTAssertEqualObjects(cached.noteID, @1);
	XCTAssertEqualObjects(cached.text, @"Pending change");
	XCTAssertTrue(cached.needsSync);
	[self.sync pushChanges];
	XCTAssertEqual(self.client.posts, 0);
	[self.sync setShared:YES forNote:cached completion:^(NSError* error) {
		XCTAssertNotNil(error);
	}];
	XCTAssertEqual(self.client.posts, 0);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[first, second] }];
	XCTAssertNil(self.sync.warning);
	XCTAssertEqualObjects(self.client.params[@"id"], @1);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], cached.text);
	[self.client reply:[self serverNote:@1 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(cached.needsSync);
}

- (void) testMalformedNotesDoNotBlameKeyOrUpload
{
	[self.store editNote:[self.store newNoteInNotebook:nil] text:@"Local"];
	[self startSync];
	[self.client reply:@{ @"items": @[ [self serverNote:@7 ciphertext:@"not encrypted data"] ] }];
	XCTAssertTrue([self.sync.error.localizedDescription containsString:@"unreadable note data"]);
	XCTAssertEqual(self.client.posts, 0);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[ @{} ] }];
	XCTAssertTrue([self.sync.error.localizedDescription containsString:@"valid ID"]);
	XCTAssertEqual(self.client.posts, 0);
}

- (void) testSkippedNoteDoesNotDuplicateUnconfirmedCreate
{
	MBNote* local = [self.store newNoteInNotebook:nil];
	[self.store editNote:local text:@"Local draft"];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	NSString* pending = self.client.params[@"text"];
	[self.client reply:nil];
	XCTAssertEqualObjects(local.pendingCreate, pending);
	[self.sync refresh];
	[self returnNotebooks];
	NSDictionary* readable = [self serverNote:@1 ciphertext:[MBNote encryptText:@"First" withKey:TestKey()]];
	NSDictionary* incomplete = @{ @"id": @2, @"content_text": pending };
	[self.client reply:@{ @"items": @[readable, incomplete] }];
	XCTAssertTrue([self.sync isNoteUnreadable:local]);
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertNil(self.client.completion);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[readable, [self serverNote:@2 ciphertext:pending]] }];
	XCTAssertEqualObjects(local.noteID, @2);
	XCTAssertNil(local.pendingCreate);
	XCTAssertNil(self.sync.warning);
	XCTAssertEqual(self.client.posts, 1);
}

- (void) testBookTitleRequiresAnAttachmentInBothEditors
{
	NSMutableDictionary* item = [[self serverNote:@93 ciphertext:[MBNote encryptText:@"A note" withKey:TestKey()]] mutableCopy];
	NSMutableDictionary* metadata = [item[@"_microblog"] mutableCopy];
	item[@"_microblog"] = metadata;
	metadata[@"attached_book_title"] = @"A book";
	metadata[@"attached_book_isbn"] = @"9781234567890";
	[self startSync];
	[self.client reply:@{ @"items": @[item] }];
	[self openStore:@"test"];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	[main openRow:nil];
	MBNote* note = main.editor.note;
	NSWindowController* window = [main valueForKey:@"windows"][note.localID];
	NSTextField* label = [main.editor valueForKey:@"infoLabel"];
	NSTextField* other = [window.contentViewController valueForKey:@"infoLabel"];
	XCTAssertEqualObjects(label.stringValue, @"A book");
	XCTAssertEqualObjects(other.stringValue, @"A book");
	// Unchanged text and modification date, but the API returns a title without an attachment.
	metadata[@"attached_book_isbn"] = @"";
	[self startSync];
	[self.client reply:@{ @"items": @[item] }];
	XCTAssertNil(note.attachedBookTitle);
	XCTAssertTrue(label.hidden);
	XCTAssertTrue(other.hidden);
	XCTAssertEqualObjects(label.stringValue, @"");
	XCTAssertEqualObjects(other.stringValue, @"");
	[main closeEditors];
	[main close];
	[self openStore:@"test"];
	XCTAssertNil([self.store.notes.firstObject attachedBookTitle]);
}

- (void) testLegacyBookTitleWithoutISBNDoesNotAppearOnLaunch
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"No attachment"];
	XCTAssertTrue([self.store flush]);
	MBNotesDatabase* db = [self.store valueForKey:@"database"];
	XCTAssertTrue([db executeUpdate:@"ALTER TABLE notes DROP COLUMN attached_book_isbn"]);
	XCTAssertTrue([db executeUpdate:@"UPDATE notes SET attached_book_title = 'Unrelated title'"]);
	[self openStore:@""];
	XCTAssertNil([self.store.notes.firstObject attachedBookTitle]);
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"No attachment");
}

- (void) testCommandDeleteAsksBeforeDeletingNote
{
	MBAppDelegate* app = [self appWithSync];
	MBNotesController* main = [app valueForKey:@"main"];
	[main newNote:nil];
	MBNote* note = main.editor.note;
	[main.editor.textView insertText:@"Test" replacementRange:NSMakeRange(0, 0)];
	NSMenu* file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
	NSMenuItem* deleteNote = [file itemWithTitle:@"Delete Note"];
	XCTAssertEqual([file indexOfItem:deleteNote], [file indexOfItemWithTitle:@"Duplicate Note"] + 1);
	XCTAssertEqual(deleteNote.keyEquivalentModifierMask, NSEventModifierFlagCommand);
	// The test host runs without a key window, so exercise the enabled command in isolation.
	NSMenu* menu = [[NSMenu alloc] init];
	menu.autoenablesItems = NO;
	deleteNote = [deleteNote copy];
	deleteNote.enabled = YES;
	deleteNote.target = app;
	[menu addItem:deleteNote];
	// AppKit translates keyboard Delete (key code 51) when matching menu equivalents.
	CGEventRef key = CGEventCreateKeyboardEvent(NULL, 51, true);
	CGEventSetFlags(key, 0);
	NSEvent* plain = [NSEvent eventWithCGEvent:key];
	XCTAssertFalse([menu performKeyEquivalent:plain]);
	main.editor.textView.selectedRange = NSMakeRange(note.text.length, 0);
	[main.editor.textView deleteBackward:nil];
	XCTAssertEqualObjects(note.text, @"Tes");
	CFRelease(key);
	key = CGEventCreateKeyboardEvent(NULL, 51, true);
	CGEventSetFlags(key, kCGEventFlagMaskCommand);
	XCTAssertTrue([menu performKeyEquivalent:[NSEvent eventWithCGEvent:key]]);
	CFRelease(key);
	XCTAssertNotNil(main.window.attachedSheet);
	XCTAssertFalse(note.isDeleted);
	[main.window.attachedSheet cancelOperation:nil];
	[main close];
}

- (void) testLogsShortcutAndLiveUpdates
{
	MBAppDelegate* app = [self appWithSync];
	NSMenuItem* logs = [NSApp.windowsMenu itemWithTitle:@"Logs"];
	id target = logs.target;
	logs.target = app;
	NSEvent* shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
		modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift timestamp:0 windowNumber:0
		context:nil characters:@"L" charactersIgnoringModifiers:@"L" isARepeat:NO keyCode:37];
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	logs.target = target;
	NSWindowController* controller = [app valueForKey:@"logs"];
	XCTAssertTrue(controller.window.isVisible);
	NSScrollView* scroll = (id)controller.window.contentView;
	NSTableView* table = scroll.documentView;
	XCTAssertTrue(table.usesAlternatingRowBackgroundColors);
	XCTAssertNil(table.headerView);
	XCTAssertEqual(table.numberOfColumns, 2);
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	NSTableCellView* first = [table viewAtColumn:1 row:0 makeIfNecessary:YES];
	NSTableCellView* last = [table viewAtColumn:1 row:table.numberOfRows - 1 makeIfNecessary:YES];
	[scroll layoutSubtreeIfNeeded];
	XCTAssertLessThan(NSHeight([table rectOfRow:0]), 45);
	XCTAssertGreaterThan(NSWidth(first.textField.visibleRect), 100);
	XCTAssertGreaterThanOrEqual(NSHeight(first.textField.visibleRect), 15);
	XCTAssertTrue([first.textField.stringValue hasPrefix:@"Refreshed"]);
	XCTAssertEqualObjects(last.textField.stringValue, @"Sync started");
	[controller close];
	[self.store.log record:@"While closed  with spaces"];
	[controller showWindow:nil];
	first = [table viewAtColumn:1 row:0 makeIfNecessary:YES];
	XCTAssertEqualObjects(first.textField.stringValue, @"While closed  with spaces");
	NSTableCellView* date = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
	NSString* stamp = [self.store.log.displayLines.firstObject componentsSeparatedByString:@"  "].firstObject;
	NSString* expected = [NSDateFormatter localizedStringFromDate:[MBNote dateFromString:stamp]
		dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
	XCTAssertEqualObjects(date.textField.stringValue, expected);
	[controller close];
	MBNotesController* main = [app valueForKey:@"main"];
	[main close];
}

- (void) testSyncLogRetentionAndPrivacy
{
	MBSyncLog* log = self.store.log;
	XCTAssertEqualObjects(log.fileURL.lastPathComponent, @"Syncing.log");
	for (NSUInteger i = 0; i < 1002; i++) {
		[log record:[NSString stringWithFormat:@"Event %lu", (unsigned long)i]];
	}
	NSString* file = [NSString stringWithContentsOfURL:log.fileURL encoding:NSUTF8StringEncoding error:NULL];
	NSArray* lines = [[file stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"];
	XCTAssertEqual(lines.count, 1000);
	XCTAssertTrue([lines.firstObject hasSuffix:@"Event 2"]);
	XCTAssertTrue([lines.lastObject hasSuffix:@"Event 1001"]);
	[self openStore:@""];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* note = [self.store newNoteInNotebook:@10 text:@"This must remain private"];
	[self.sync pushChanges];
	NSString* ciphertext = self.client.params[@"text"];
	[self.client reply:[self serverNote:@44 ciphertext:ciphertext]];
	NSArray* display = self.store.log.displayLines;
	XCTAssertEqual(display.count, 1000);
	XCTAssertTrue([display.firstObject hasSuffix:@"Note uploaded"]);
	XCTAssertTrue([display.lastObject hasSuffix:@"Event 6"]);
	NSString* text = [display componentsJoinedByString:@"\n"];
	for (NSString* secret in @[note.text, ciphertext, TestKey()]) {
		XCTAssertFalse([text containsString:secret]);
	}
}

- (void) testRefreshShortcut
{
	self.client.verificationResponse = @{ @"username": @"test", @"token": @"test", @"is_using_ai": @YES };
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBAppDelegate* app = [self appWithSync];
	[app setValue:self.client forKey:@"client"];
	NSMenuItem* refresh = [[NSApp.mainMenu itemWithTitle:@"File"].submenu itemWithTitle:@"Refresh"];
	id originalTarget = refresh.target;
	refresh.target = app;
	NSEvent* shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
		modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift timestamp:0 windowNumber:0
		context:nil characters:@"R" charactersIgnoringModifiers:@"R" isARepeat:NO keyCode:15];
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	refresh.target = originalTarget;
	XCTAssertTrue(self.client.usingAI);
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=0");
	if (self.client.completion) {
		[self returnNotebooks];
		[self.client reply:@{ @"items": @[] }];
	}
}

// The test host can run without a key window. Start at this window's first responder.
- (NSResponder *) targetForItem:(NSMenuItem *)item inWindow:(NSWindow *)window
{
	for (NSResponder* target = window.firstResponder; target; target = target.nextResponder) {
		if ([target respondsToSelector:item.action]) {
			return target;
		}
	}
	return nil;
}

- (void) testCopyFromFocusedNotesList
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	NSPasteboard* board = [NSPasteboard pasteboardWithUniqueName];
	@try {
		[main showWindow:nil];
		[main newNote:nil];
		NSString* markdown = @"# Café\n\n**Tea** & [coffee](https://example.com)";
		[self.store editNote:main.editor.note text:markdown];
		[main newNote:nil];
		[self.store editNote:main.editor.note text:@"Another note"];
		[main.window makeFirstResponder:main.tableView];
		[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
		NSMenu* edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
		NSMenuItem* copy = [edit itemWithTitle:@"Copy"];
		NSMenuItem* html = [edit itemWithTitle:@"Copy HTML"];
		XCTAssertEqual([edit indexOfItem:html], [edit indexOfItem:copy] + 1);
		XCTAssertEqual([self targetForItem:copy inWindow:main.window], main);
		XCTAssertEqual([self targetForItem:html inWindow:main.window], main);
		XCTAssertTrue([main validateMenuItem:copy]);
		XCTAssertTrue([main validateMenuItem:html]);
		[main copySelectedNoteToPasteboard:board asHTML:NO];
		XCTAssertEqualObjects([board stringForType:NSPasteboardTypeString], markdown);
		[main copySelectedNoteToPasteboard:board asHTML:YES];
		NSString* source = [board stringForType:NSPasteboardTypeString];
		XCTAssertTrue([source containsString:@"<h1>Café</h1>"]);
		XCTAssertTrue([source containsString:@"<strong>Tea</strong> &amp; <a href=\"https://example.com\">coffee</a>"]);
		XCTAssertEqualObjects(main.editor.note.text, markdown);

		[main.window makeFirstResponder:main.editor.textView];
		main.editor.textView.selectedRange = NSMakeRange(2, 4);
		XCTAssertEqual([self targetForItem:copy inWindow:main.window], main.editor.textView);
		XCTAssertFalse([main validateMenuItem:html]);
		[main.window makeFirstResponder:main.tableView];
		[main.tableView deselectAll:nil];
		XCTAssertFalse([main validateMenuItem:copy]);
		XCTAssertFalse([main validateMenuItem:html]);
		[main copySelectedNoteToPasteboard:board asHTML:NO];
		XCTAssertEqualObjects([board stringForType:NSPasteboardTypeString], source);
	}
	@finally {
		[board releaseGlobally];
		[main close];
	}
}

- (void) testReturnOpensSelectedNoteAndShortcutRestoresMainWindow
{
	MBAppDelegate* app = [self appWithSync];
	MBNotesController* main = [app valueForKey:@"main"];
	[main newNote:nil];
	[self.store editNote:main.editor.note text:@"One"];
	[main newNote:nil];
	[self.store editNote:main.editor.note text:@"Two"];
	NSTableView* table = main.tableView;
	[main.window makeFirstResponder:table];
	[table selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
	MBNote* selected = main.editor.note;
	XCTAssertNotNil(selected);
	NSEvent* enter = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
		timestamp:0 windowNumber:main.window.windowNumber context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
	[main.window sendEvent:enter];
	NSDictionary* windows = [main valueForKey:@"windows"];
	NSWindowController* separate = windows[selected.localID];
	XCTAssertTrue(separate.window.isVisible);
	XCTAssertEqual([(MBEditorController *)separate.contentViewController note], selected);
	XCTAssertEqual(windows.count, 1);

	NSMenuItem* notes = [NSApp.windowsMenu itemWithTitle:@"Notes"];
	id originalTarget = notes.target;
	notes.target = app;
	NSEvent* shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
		modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift timestamp:0 windowNumber:separate.window.windowNumber
		context:nil characters:@"O" charactersIgnoringModifiers:@"O" isARepeat:NO keyCode:31];
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	XCTAssertLessThan(main.window.orderedIndex, separate.window.orderedIndex);
	[main close];
	XCTAssertFalse(main.window.isVisible);
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	XCTAssertTrue(main.window.isVisible);
	XCTAssertEqual(windows.count, 1);
	notes.target = originalTarget;
	[main closeEditors];
	[main close];
}

- (void) testBothEditors
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	[main.window.contentView layoutSubtreeIfNeeded];
	XCTAssertGreaterThan(main.tableView.enclosingScrollView.frame.size.width, 170);
	XCTAssertGreaterThan(main.editor.textView.enclosingScrollView.frame.size.width, 250);
	NSPredicate* accountItem = [NSPredicate predicateWithFormat:@"itemIdentifier == %@", @"Account"];
	NSToolbarItem* account = [main.window.toolbar.items filteredArrayUsingPredicate:accountItem].firstObject;
	NSButton* signIn = (NSButton *)account.view;
	XCTAssertEqualObjects(signIn.title, @"Sign in to Micro.blog");
	XCTAssertNotNil(signIn.image);
	XCTAssertEqual(signIn.imagePosition, NSImageLeft);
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

- (NSDictionary *) authorizationParameters:(MBSignIn *)attempt
{
	NSMutableDictionary* params = [NSMutableDictionary dictionary];
	for (NSURLQueryItem* item in [NSURLComponents componentsWithURL:attempt.authorizationURL resolvingAgainstBaseURL:NO].queryItems) {
		params[item.name] = item.value;
	}
	return params;
}

- (void) testSyncKeyPanel
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	MBNotesKeyPanel* panel = [[MBNotesKeyPanel alloc] initWithUsername:@"test"];
	XCTestExpectation* saved = [self expectationWithDescription:@"Accepted full key"];
	[main.window beginSheet:panel completionHandler:^(NSModalResponse result) {
		XCTAssertEqual(result, NSModalResponseOK);
		XCTAssertEqualObjects(panel.secretKey, TestKey());
		[saved fulfill];
	}];
	[panel layoutIfNeeded];
	XCTAssertEqualObjects(panel.title, @"Sync notes with @test?");
	NSSecureTextField* field = (id)panel.initialFirstResponder;
	XCTAssertTrue([field isKindOfClass:NSSecureTextField.class]);
	XCTAssertTrue(field.cell.wraps);
	XCTAssertGreaterThanOrEqual(field.frame.size.height, 90);
	XCTAssertEqualObjects(panel.defaultButtonCell.title, @"Sync Notes");
	field.stringValue = @"incomplete";
	[panel.defaultButtonCell performClick:nil];
	XCTAssertNil(panel.secretKey);
	XCTAssertEqual(main.window.attachedSheet, panel);
	field.stringValue = [@"mkey" stringByAppendingString:TestKey()];
	[panel.defaultButtonCell performClick:nil];
	[self waitForExpectationsWithTimeout:3 handler:nil];
	[main close];
}

- (void) testCancelSyncKeyPanel
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	MBNotesKeyPanel* panel = [[MBNotesKeyPanel alloc] initWithUsername:@"test"];
	XCTestExpectation* cancelled = [self expectationWithDescription:@"Cancelled key entry"];
	[main.window beginSheet:panel completionHandler:^(NSModalResponse result) {
		XCTAssertEqual(result, NSModalResponseCancel);
		XCTAssertNil(panel.secretKey);
		[cancelled fulfill];
	}];
	[(NSSecureTextField *)panel.initialFirstResponder setStringValue:TestKey()];
	[panel cancelOperation:nil];
	[self waitForExpectationsWithTimeout:3 handler:nil];
	[main close];
}

- (void) testStatsRequireSignInAndThrottleAcrossLaunches
{
	NSString* suite = NSUUID.UUID.UUIDString;
	NSUserDefaults* defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
	[self addTeardownBlock:^{
		[defaults removePersistentDomainForName:suite];
	}];
	for (NSDictionary* credentials in @[@{}, @{ @"username": @"test" }, @{ @"token": @"test" }]) {
		StubClient* local = [[StubClient alloc] initWithCredentials:credentials];
		[local reportStatsWithDefaults:defaults];
		XCTAssertEqual(local.posts, 0u);
	}
	XCTAssertNil([defaults objectForKey:@"StatsInstallID"]);
	XCTAssertNil([defaults objectForKey:@"StatsLastSubmissionDate"]);

	[self.client reportStatsWithDefaults:defaults];
	XCTAssertEqual(self.client.posts, 1u);
	NSURLRequest* request = [self.client requestWithMethod:self.client.method path:self.client.path parameters:self.client.params];
	XCTAssertEqualObjects(request.URL.absoluteString, @"https://micro.blog/account/stats");
	XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Authorization"], @"Bearer test");
	XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Content-Type"], @"application/json");
	NSDictionary* stats = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:NULL];
	XCTAssertEqualObjects(stats[@"app_name"], @"Strata");
	XCTAssertEqualObjects(stats[@"platform"], @"macos");
	XCTAssertTrue([stats[@"install_id"] length] > 0);
	XCTAssertNil(stats[@"token"]);
	XCTAssertNil(stats[@"key"]);
	[self.client reply:nil];

	StubClient* next = [[StubClient alloc] initWithCredentials:@{ @"username": @"test", @"token": @"test" }];
	[next reportStatsWithDefaults:defaults];
	XCTAssertEqual(next.posts, 0u);
	[defaults setObject:[NSDate dateWithTimeIntervalSinceNow:-3601] forKey:@"StatsLastSubmissionDate"];
	[next reportStatsWithDefaults:defaults];
	XCTAssertEqual(next.posts, 1u);
	XCTAssertEqualObjects(next.params[@"install_id"], stats[@"install_id"]);
}

- (void) testStatsOnActivationSkipPendingSignIn
{
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	NSNotification* activation = [NSNotification notificationWithName:NSApplicationDidBecomeActiveNotification object:NSApp];
	[app setValue:self.client forKey:@"pendingClient"];
	[app applicationDidBecomeActive:activation];
	XCTAssertEqual(self.client.statsChecks, 0u);
	[app setValue:nil forKey:@"pendingClient"];
	[app setValue:self.client forKey:@"client"];
	self.client.verificationResponse = @{ @"username": @"test", @"token": @"test" };
	[app applicationDidBecomeActive:activation];
	XCTAssertEqual(self.client.statsChecks, 1u);
}

- (void) testOAuthSignIn
{
	MBSignIn* attempt = [[MBSignIn alloc] initWithClient:self.client];
	NSDictionary* params = [self authorizationParameters:attempt];
	XCTAssertTrue([attempt.authorizationURL.absoluteString hasPrefix:@"https://micro.blog/indieauth/auth?"]);
	XCTAssertEqualObjects(params[@"client_id"], @"https://strata.micro.blog/client.json");
	XCTAssertEqualObjects(params[@"redirect_uri"], @"strata://auth/callback");
	XCTAssertEqualObjects(params[@"scope"], @"read write");
	XCTAssertEqualObjects(params[@"response_type"], @"code");
	XCTAssertEqualObjects(params[@"code_challenge_method"], @"S256");
	XCTAssertNil(params[@"code_verifier"]);
	XCTAssertGreaterThan([params[@"state"] length], 0);
	NSDictionary* another = [self authorizationParameters:[[MBSignIn alloc] initWithClient:self.client]];
	XCTAssertNotEqualObjects(params[@"state"], another[@"state"]);
	XCTAssertNotEqualObjects(params[@"code_challenge"], another[@"code_challenge"]);

	NSURL* callback = [NSURL URLWithString:[NSString stringWithFormat:@"strata://auth/callback?code=abc123&state=%@&iss=https%%3A%%2F%%2Fmicro.blog", params[@"state"]]];
	__block NSDictionary* credentials = nil;
	[attempt finishWithURL:callback completion:^(NSDictionary* result, NSError* error) {
		XCTAssertNil(error);
		credentials = result;
	}];
	XCTAssertEqualObjects(self.client.method, @"POST");
	XCTAssertEqualObjects(self.client.path, @"/indieauth/token");
	XCTAssertEqualObjects(self.client.params[@"client_id"], params[@"client_id"]);
	XCTAssertEqualObjects(self.client.params[@"redirect_uri"], params[@"redirect_uri"]);
	XCTAssertEqualObjects(self.client.params[@"grant_type"], @"authorization_code");
	XCTAssertEqualObjects(self.client.params[@"code"], @"abc123");
	NSString* verifier = self.client.params[@"code_verifier"];
	XCTAssertEqual(verifier.length, 43);
	NSString* challenge = [[MBNote digestForText:verifier] base64EncodedStringWithOptions:0];
	challenge = [challenge stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
	challenge = [challenge stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
	XCTAssertEqualObjects([params[@"code_challenge"] stringByAppendingString:@"="], challenge);
	[attempt finishWithURL:callback completion:^(NSDictionary* result, NSError* error) {
		XCTAssertNotNil(error);
	}];
	XCTAssertEqual(self.client.posts, 1);
	[self.client reply:@{ @"access_token": @"initial", @"scope": @"read write" }];
	XCTAssertNil(credentials);
	XCTAssertEqualObjects(self.client.path, @"/account/verify");
	XCTAssertEqualObjects(self.client.params, (@{ @"token": @"initial" }));
	[self.client reply:@{ @"username": @"test", @"token": @"renewed", @"plan": @"standard", @"name": @"Test", @"is_using_ai": @YES }];
	XCTAssertEqualObjects(credentials, (@{ @"username": @"test", @"token": @"renewed", @"plan": @"standard", @"is_using_ai": @YES }));
	MBClient* verified = [[MBClient alloc] initWithCredentials:credentials];
	XCTAssertTrue([verified clientWithSecretKey:TestKey()].usingAI);
}

- (void) testOAuthRejectsInvalidCallbacks
{
	for (NSString* value in @[
		@"strata://signin/123456789ABCDEF0123456789ABCDEF0",
		@"other://auth/callback?code=c&state=STATE",
		@"strata://auth/callback/extra?code=c&state=STATE",
		@"strata://auth/callback?code=c&state=wrong",
		@"strata://auth/callback?code=c",
		@"strata://auth/callback?state=STATE",
		@"strata://auth/callback?state=STATE&code=c&iss=https://example.org",
		@"strata://auth/callback?state=STATE&code=c&code=d",
		@"strata://auth/callback?state=STATE&code=c#error",
		@"strata://auth/callback?state=STATE&error=access_denied&code=c"
	]) {
		MBSignIn* attempt = [[MBSignIn alloc] initWithClient:self.client];
		NSString* state = [self authorizationParameters:attempt][@"state"];
		NSURL* callback = [NSURL URLWithString:[value stringByReplacingOccurrencesOfString:@"STATE" withString:state]];
		__block NSError* failure = nil;
		[attempt finishWithURL:callback completion:^(NSDictionary* result, NSError* error) {
			XCTAssertNil(result);
			failure = error;
		}];
		XCTAssertNotNil(failure);
		XCTAssertEqual(self.client.posts, 0);
	}
}

- (void) testOAuthRequiresVerifiedAccountAndWriteAccess
{
	for (NSDictionary* reply in @[ @{}, @{ @"access_token": @"test", @"scope": @"read" }, @{ @"access_token": @"test", @"scope": @"write" } ]) {
		MBSignIn* attempt = [[MBSignIn alloc] initWithClient:self.client];
		NSString* state = [self authorizationParameters:attempt][@"state"];
		NSURL* callback = [NSURL URLWithString:[@"strata://auth/callback?code=c&state=" stringByAppendingString:state]];
		__block NSError* failure = nil;
		[attempt finishWithURL:callback completion:^(NSDictionary* result, NSError* error) {
			XCTAssertNil(result);
			failure = error;
		}];
		[self.client reply:reply];
		if ([reply[@"scope"] isEqual:@"write"]) {
			XCTAssertEqualObjects(self.client.path, @"/account/verify");
			[self.client reply:@{ @"username": @"test" }];
		}
		XCTAssertNotNil(failure);
	}
}

- (void) testSecretKeyFormat
{
	XCTAssertNil([MBNote cleanKey:@"mkeyFAKE"]);
	XCTAssertEqualObjects([MBNote cleanKey:[@"mkey" stringByAppendingString:TestKey()]], TestKey());
}

- (NSMenu *) menuForRow:(NSInteger)row inController:(MBNotesController *)main
{
	[main.window layoutIfNeeded];
	NSTableView* table = main.tableView;
	NSRect rect = [table rectOfRow:row];
	NSPoint location = [table convertPoint:NSMakePoint(NSMidX(rect), NSMidY(rect)) toView:nil];
	NSEvent* event = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:location modifierFlags:0 timestamp:0
		windowNumber:main.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
	NSMenu* menu = [table menuForEvent:event];
	[menu update];
	XCTAssertEqual(table.clickedRow, row);
	return menu;
}

- (void) testMenuIconPreference
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main newNote:nil];
	NSMenu* menu = [NSApp.mainMenu itemWithTitle:@"Note"].submenu;
	[main configureNoteMenu:menu];
	NSMenu* context = [self menuForRow:0 inController:main];
	BOOL showIcons = [NSUserDefaults.standardUserDefaults boolForKey:@"ShowMenuIcons"];
	XCTAssertEqual([context itemWithTitle:@"Delete Note"].image != nil, showIcons);
	for (NSMenu* commands in @[menu, context]) {
		XCTAssertEqual([commands itemWithTitle:@"Move to Notebook"].image != nil, showIcons);
		NSMenu* move = [commands itemWithTitle:@"Move to Notebook"].submenu;
		XCTAssertNotNil(move.itemArray.firstObject.image);
	}
	[menu removeAllItems];
	[main close];
}

- (void) testDuplicateNoteUsesClickedNoteAndOnlyCopiesMarkdown
{
	NSArray* books = @[@{@"id": @10, @"title": @"Notebook"}, @{@"id": @20, @"title": @"Writing"}];
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main selectNotebookID:@20];
	[main newNote:nil];
	MBNote* original = main.editor.note;
	[self.store editNote:original text:@"# A story\n\n**One**"];
	original.isShared = YES;
	original.isEncrypted = NO;
	original.sharedURL = @"https://example.com/shared";
	original.draftEditURL = @"https://micro.blog/account/posts/1/edit/2";
	original.noteID = @123;
	[self.store setPinned:YES forNote:original];
	[main newNote:nil];
	[self.store editNote:main.editor.note text:@"Second note"];
	NSMenu* context = [self menuForRow:0 inController:main];
	NSMenuItem* duplicate = [context itemWithTitle:@"Duplicate Note"];
	XCTAssertEqualObjects(duplicate.keyEquivalent, @"d");
	XCTAssertEqual(duplicate.representedObject, original);
	[context performActionForItemAtIndex:[context indexOfItem:duplicate]];
	MBNote* copy = main.editor.note;
	XCTAssertEqual(self.store.notes.count, 3u);
	XCTAssertEqualObjects(copy.notebookID, @20);
	XCTAssertEqualObjects(copy.text, original.text);
	XCTAssertNotEqualObjects(copy.localID, original.localID);
	XCTAssertNil(copy.noteID);
	XCTAssertNil(copy.draftEditURL);
	XCTAssertNil(copy.sharedURL);
	XCTAssertFalse(copy.isShared);
	XCTAssertFalse(copy.isPinned);
	XCTAssertTrue(copy.isEncrypted);
	XCTAssertTrue(copy.needsSync);
	XCTAssertTrue(original.isShared);
	XCTAssertEqualObjects(original.noteID, @123);
	XCTAssertTrue([self.store flush]);
	XCTAssertEqualObjects([self.store.folder readFile:copy.filename], original.text);
	context = [self menuForRow:0 inController:main];
	[context performActionForItemAtIndex:[context indexOfItemWithTitle:@"Preview"]];
	XCTAssertEqual(main.editor.note, original);
	XCTAssertTrue(main.editor.previewing);
	NSMenu* file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
	NSMenuItem* command = [file itemWithTitle:@"Duplicate Note"];
	XCTAssertEqual([file indexOfItem:command], [file indexOfItemWithTitle:@"Refresh"] + 1);
	id originalTarget = command.target;
	command.target = main;
	NSEvent* shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
		timestamp:0 windowNumber:0 context:nil characters:@"d" charactersIgnoringModifiers:@"d" isARepeat:NO keyCode:2];
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	XCTAssertEqual(self.store.notes.count, 4u);
	XCTAssertNotEqual(main.editor.note, original);
	XCTAssertEqualObjects(main.editor.note.text, original.text);
	XCTAssertFalse(main.editor.previewing);
	command.target = originalTarget;
	command.representedObject = nil;
	[main close];
}

- (void) testPreviewHeadingStyles
{
	NSAttributedString* result = [MBMarkdownPreview render:@"# Title\n\n## Section\n\n### Topic\n\nBody" preferences:[MBEditorPreferences new]];
	NSArray* words = @[@"Title", @"Section", @"Topic", @"Body"];
	NSArray* sizes = @[@23, @19, @16, @15];
	NSArray* spacing = @[@10, @8, @6, @0];
	for (NSUInteger i = 0; i < words.count; i++) {
		NSUInteger index = [result.string rangeOfString:words[i]].location;
		NSFont* font = [result attribute:NSFontAttributeName atIndex:index effectiveRange:NULL];
		NSParagraphStyle* style = [result attribute:NSParagraphStyleAttributeName atIndex:index effectiveRange:NULL];
		XCTAssertEqual(font.pointSize, [sizes[i] doubleValue]);
		XCTAssertEqual(style.paragraphSpacing, [spacing[i] doubleValue]);
	}
}

- (void) testMarkdownPreviewRendering
{
	NSString* text = @"# Title\n\n**Bold** and *italic*\n\n- One\n- Two\n\n1. First\n2. Second\n\n> Quote\n\n```\ncode\n```\n\n[Web](https://example.com/)\n\n[Local](file:///etc/hosts)\n\n![Image](https://example.com/img.png)";
	NSAttributedString* result = [MBMarkdownPreview render:text preferences:[MBEditorPreferences new]];
	XCTAssertTrue([result.string hasPrefix:@"Title\nBold and italic\n•  One\n•  Two\n1.  First\n2.  Second\nQuote\ncode\nWeb\nLocal\nImage"]);
	for (NSString* word in @[@"Bold", @"italic", @"code"]) {
		NSFont* font = [result attribute:NSFontAttributeName atIndex:[result.string rangeOfString:word].location effectiveRange:NULL];
		if ([word isEqual:@"code"]) {
			XCTAssertTrue(font.isFixedPitch);
		}
		else {
			NSFontTraitMask trait = [word isEqual:@"Bold"] ? NSBoldFontMask : NSItalicFontMask;
			XCTAssertTrue([NSFontManager.sharedFontManager traitsOfFont:font] & trait);
		}
	}
	NSRange link = [result.string rangeOfString:@"Web"];
	XCTAssertEqualObjects([result attribute:NSLinkAttributeName atIndex:link.location effectiveRange:NULL], [NSURL URLWithString:@"https://example.com/"]);
	XCTAssertNil([result attribute:NSLinkAttributeName atIndex:NSMaxRange(link) effectiveRange:NULL]);
	XCTAssertNil([result attribute:NSLinkAttributeName atIndex:[result.string rangeOfString:@"Local"].location effectiveRange:NULL]);
	XCTAssertNil([result attribute:NSAttachmentAttributeName atIndex:[result.string rangeOfString:@"Image"].location effectiveRange:NULL]);
}

- (void) testPreviewShortcutSelectionAndWindowUpdates
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main newNote:nil];
	NSMenuItem* view = [NSApp.mainMenu itemWithTitle:@"View"];
	NSMenu* original = view.submenu;
	view.submenu = main.viewMenu;
	NSMenuItem* preview = [main.viewMenu itemWithTitle:@"Preview"];
	XCTAssertEqualObjects(preview.keyEquivalent, @"P");
	MBEditorController* editor = main.editor;
	NSString* text = @"# Heading\n\nA **note**";
	[editor.textView insertText:text replacementRange:NSMakeRange(0, 0)];
	editor.textView.selectedRange = NSMakeRange(2, 7);
	NSDate* updated = editor.note.updatedAt;
	NSEvent* shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift
		timestamp:0 windowNumber:0 context:nil characters:@"P" charactersIgnoringModifiers:@"P" isARepeat:NO keyCode:35];
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	XCTAssertTrue(editor.previewing);
	NSTextView* rendered = [editor valueForKey:@"preview"];
	XCTAssertFalse(rendered.editable);
	XCTAssertFalse(rendered.enclosingScrollView.hidden);
	XCTAssertEqualObjects(rendered.string, @"Heading\nA note");
	[main.viewMenu update];
	XCTAssertEqual(preview.state, NSControlStateValueOn);
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	XCTAssertFalse(editor.previewing);
	XCTAssertEqualObjects(editor.note.updatedAt, updated);
	XCTAssertEqualObjects(editor.textView.string, text);
	XCTAssertTrue(NSEqualRanges(editor.textView.selectedRange, NSMakeRange(2, 7)));
	XCTAssertTrue(editor.textView.undoManager.canUndo);
	[main openRow:nil];
	NSWindowController* window = [main valueForKey:@"windows"][editor.note.localID];
	MBEditorController* other = (id)window.contentViewController;
	other.previewing = YES;
	[editor.textView insertText:@"Edited" replacementRange:NSMakeRange(2, 7)];
	XCTAssertEqualObjects([[other valueForKey:@"preview"] string], @"Edited\nA note");
	XCTAssertFalse(editor.previewing);
	NSButton* close = [other valueForKey:@"closePreviewButton"];
	XCTAssertFalse(close.hidden);
	XCTAssertEqualObjects(close.title, @"Preview");
	XCTAssertNotNil(close.image);
	XCTAssertEqual(close.imagePosition, NSImageLeft);
	[close performClick:nil];
	XCTAssertFalse(other.previewing);
	XCTAssertTrue(close.hidden);
	editor.previewing = YES;
	[main newNote:nil];
	XCTAssertFalse(editor.previewing);
	XCTAssertFalse(editor.textView.enclosingScrollView.hidden);
	view.submenu = original;
	[main closeEditors];
	[main close];
}

- (void) testGeneralPreferencesApplyToOpenAndNewEditors
{
	NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
	NSDictionary* original = [defaults dictionaryForKey:@"EditorPreferences"];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main newNote:nil];
	MBNote* note = main.editor.note;
	[main.editor.textView insertText:@"Example **bold**" replacementRange:NSMakeRange(0, 0)];
	NSDate* updated = note.updatedAt;
	[main openRow:nil];
	NSWindowController* window = [main valueForKey:@"windows"][note.localID];
	MBEditorController* other = (id)window.contentViewController;
	[window.window setContentSize:NSMakeSize(760, 520)];
	other.previewing = YES;
	[main showSettings:nil];
	MBSettingsController* settings = [main valueForKey:@"settings"];
	@try {
		NSButton* family = [settings valueForKey:@"fontFamily"];
		NSPopUpButton* size = [settings valueForKey:@"fontSize"];
		NSPopUpButton* height = [settings valueForKey:@"lineHeight"];
		XCTAssertEqualObjects(height.itemTitles, (@[@"1.0", @"1.2", @"1.4", @"1.6"]));
		NSPopUpButton* width = [settings valueForKey:@"editorWidth"];
		XCTAssertEqualObjects(width.itemTitles, (@[@"Wide", @"Medium", @"Narrow"]));
		[defaults removeObjectForKey:@"EditorPreferences"];
		XCTAssertEqual(MBEditorPreferences.current.editorWidth, 840);
		XCTAssertEqualWithAccuracy(MBEditorPreferences.current.lineHeight, 1.2, 0.001);
		[defaults setObject:@{ @"width": @0, @"spacing": @4 } forKey:@"EditorPreferences"];
		XCTAssertEqual(MBEditorPreferences.current.editorWidth, 840);
		XCTAssertEqualWithAccuracy(MBEditorPreferences.current.lineHeight, 1.2, 0.001);
		[family performClick:nil];
		NSPopover* popover = [settings valueForKey:@"fontPopover"];
		popover.animates = NO;
		NSViewController* picker = popover.contentViewController;
		NSSearchField* search = [picker valueForKey:@"search"];
		NSTableView* table = [picker valueForKey:@"table"];
		NSTableCellView* system = [table viewAtColumn:0 row:0 makeIfNecessary:YES];
		XCTAssertEqualObjects(system.textField.stringValue, @"System Font");
		XCTAssertNotNil(system.imageView.image);
		NSNotification* change = [NSNotification notificationWithName:NSControlTextDidChangeNotification object:search];
		search.stringValue = @"no-such-font-family";
		[search.delegate controlTextDidChange:change];
		XCTAssertEqual(table.numberOfRows, 0);
		[search.delegate control:search textView:(id)search.currentEditor doCommandBySelector:@selector(insertNewline:)];
		XCTAssertTrue(popover.shown);
		search.stringValue = @"georgia";
		[search.delegate controlTextDidChange:change];
		XCTAssertEqual(table.selectedRow, 0);
		[search.delegate control:search textView:(id)search.currentEditor doCommandBySelector:@selector(insertNewline:)];
		XCTAssertEqualObjects(family.title, @"Georgia");
		XCTAssertEqualObjects(MBEditorPreferences.current.fontFamily, @"Georgia");
		[size selectItemWithTag:18];
		[height selectItemWithTitle:@"1.4"];
		[height sendAction:height.action to:height.target];
		XCTAssertEqualWithAccuracy(MBEditorPreferences.current.lineHeight, 1.4, 0.001);
		[width selectItemWithTag:540];
		[width sendAction:width.action to:width.target];
		[window.window layoutIfNeeded];
		XCTAssertGreaterThan(other.textView.textContainerInset.width, 80);
		XCTAssertEqual(MBEditorPreferences.current.editorWidth, 540);
		MBEditorController* next = [[MBEditorController alloc] initWithStore:self.store];
		next.note = note;
		[next loadViewIfNeeded];
		for (NSTextView* view in @[main.editor.textView, other.textView, [other valueForKey:@"preview"], next.textView]) {
			NSFont* font = [view.textStorage attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
			XCTAssertEqualObjects(font.familyName, @"Georgia");
			XCTAssertEqual(font.pointSize, 18);
			NSParagraphStyle* style = [view.textStorage attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL];
			XCTAssertEqualWithAccuracy(style.lineHeightMultiple, 1.4, 0.001);
			XCTAssertEqual(style.lineSpacing, 0);
			NSFont* bold = [view.textStorage attribute:NSFontAttributeName atIndex:10 effectiveRange:NULL];
			XCTAssertTrue([NSFontManager.sharedFontManager traitsOfFont:bold] & NSBoldFontMask);
		}
		XCTAssertEqualObjects(note.updatedAt, updated);
		XCTAssertTrue(main.editor.textView.undoManager.canUndo);
		[family performClick:nil];
		popover = [settings valueForKey:@"fontPopover"];
		table = [popover.contentViewController valueForKey:@"table"];
		[table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
		[table sendAction:table.action to:table.target];
		XCTAssertEqualObjects(family.title, @"System Font");
		[size selectItemWithTag:15];
		[height selectItemWithTitle:@"1.0"];
		[width selectItemWithTitle:@"Wide"];
		[width sendAction:width.action to:width.target];
		XCTAssertEqual(MBEditorPreferences.current.fontSize, 15);
		XCTAssertEqual(MBEditorPreferences.current.lineHeight, 1.0);
		XCTAssertEqual(MBEditorPreferences.current.editorWidth, 840);
		XCTAssertNil(MBEditorPreferences.current.fontFamily);
	}
	@finally {
		[defaults setObject:original forKey:@"EditorPreferences"];
		[NSNotificationCenter.defaultCenter postNotificationName:MBEditorPreferencesChanged object:MBEditorPreferences.current];
		[main closeEditors];
		[main close];
	}
}

- (void) testNoteMenusAndPinning
{
	MBNote* older = [self.store newNoteInNotebook:nil];
	[self.store editNote:older text:@"Older note"];
	MBNote* newer = [self.store newNoteInNotebook:nil];
	[self.store editNote:newer text:@"Newer note"];
	NSDate* modified = older.updatedAt;
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	XCTAssertEqual(main.editor.note, newer);
	NSMenu* context = [self menuForRow:1 inController:main];
	NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Note"];
	[main configureNoteMenu:menu];
	XCTAssertNil([menu itemWithTitle:@"Delete Note"]);
	XCTAssertNil([menu itemWithTitle:@"Duplicate Note"]);
	XCTAssertNil([menu itemWithTitle:@"Preview"]);
	XCTAssertNotNil([context itemWithTitle:@"Preview"]);
	XCTAssertNotNil([menu itemWithTitle:@"Versions…"]);
	XCTAssertNotNil([context itemWithTitle:@"Versions…"]);
	NSMutableArray* sharedTitles = [[context.itemArray valueForKey:@"title"] mutableCopy];
	[sharedTitles removeObject:@"Duplicate Note"];
	[sharedTitles removeObject:@"Preview"];
	[sharedTitles removeLastObject];
	[sharedTitles removeLastObject];
	XCTAssertEqualObjects([menu.itemArray valueForKey:@"title"], sharedTitles);
	XCTAssertTrue([context itemAtIndex:context.numberOfItems - 3].isSeparatorItem);
	XCTAssertEqualObjects([context itemAtIndex:context.numberOfItems - 2].title, @"Duplicate Note");
	XCTAssertEqualObjects(context.itemArray.lastObject.title, @"Delete Note");
	XCTAssertEqual([context itemAtIndex:0].representedObject, older);
	XCTAssertFalse([context itemAtIndex:1].enabled);
	[context performActionForItemAtIndex:0];
	XCTAssertTrue(older.isPinned);
	XCTAssertEqualObjects(older.updatedAt, modified);
	XCTAssertEqual(main.editor.note, newer);
	XCTAssertEqual(main.tableView.selectedRow, 1);
	XCTAssertEqual([self menuForRow:0 inController:main].itemArray.firstObject.representedObject, older);
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
	XCTAssertEqual(main.editor.note, older);
	[menu update];
	XCTAssertEqualObjects([menu itemAtIndex:0].title, @"Unpin Note");
	[menu performActionForItemAtIndex:0];
	XCTAssertFalse(older.isPinned);
	XCTAssertEqual(main.tableView.selectedRow, 1);
	[main close];
}

- (void) testContextDeleteConfirmsClickedNoteWithoutChangingSelection
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main newNote:nil];
	MBNote* clicked = main.editor.note;
	[self.store editNote:clicked text:@"Right-clicked note"];
	[self.store setPinned:YES forNote:clicked];
	[main newNote:nil];
	MBNote* selected = main.editor.note;
	[self.store editNote:selected text:@"Keep this note"];
	NSMenu* context = [self menuForRow:0 inController:main];
	NSMenuItem* item = [context itemWithTitle:@"Delete Note"];
	XCTAssertTrue(item.enabled);
	XCTAssertEqual(item.representedObject, clicked);
	XCTAssertEqual(main.editor.note, selected);
	[context performActionForItemAtIndex:[context indexOfItem:item]];
	XCTAssertNotNil(main.window.attachedSheet);
	XCTAssertFalse(clicked.isDeleted);
	[main.window endSheet:main.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"isDeleted == YES"] evaluatedWithObject:clicked handler:nil];
	[self waitForExpectationsWithTimeout:2 handler:nil];
	XCTAssertEqualObjects(self.store.notes, (@[selected]));
	XCTAssertEqual(main.editor.note, selected);
	[main close];
}

- (void) testMoveMenus
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Note"];
	[main configureNoteMenu:menu];
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" },
		@{ @"id": @20, @"title": @"Reading", @"_microblog": @{ @"colors": MBNotebook.colorPresets[3] } } ];
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	[main newNote:nil];
	MBNote* older = main.editor.note;
	[self.store editNote:older text:@"To read"];
	[self.store setPinned:YES forNote:older];
	[main newNote:nil];
	MBNote* selected = main.editor.note;
	[self.store editNote:selected text:@"Current note"];
	XCTAssertEqual(main.tableView.selectedRow, 1);
	NSMenu* context = [self menuForRow:0 inController:main];
	XCTAssertTrue([context itemWithTitle:@"Move to Notebook"].enabled);
	NSMenu* move = [context itemWithTitle:@"Move to Notebook"].submenu;
	[move update];
	XCTAssertEqualObjects([move.itemArray valueForKey:@"title"], (@[@"Notebook", @"Reading"]));
	XCTAssertEqual([move itemAtIndex:0].state, NSControlStateValueOn);
	XCTAssertFalse([move itemAtIndex:0].enabled);
	XCTAssertTrue([move itemAtIndex:1].enabled);
	XCTAssertEqual([move itemAtIndex:1].image, [main.viewMenu itemWithTitle:@"Reading"].image);
	XCTAssertEqualObjects([move itemAtIndex:1].keyEquivalent, @"");
	[move performActionForItemAtIndex:1];
	XCTAssertEqualObjects(older.notebookID, @20);
	XCTAssertTrue(older.isPinned);
	XCTAssertEqualObjects(main.selectedNotebookID, @10);
	XCTAssertEqual(main.editor.note, selected);
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	NSMenu* fromBar = [menu itemWithTitle:@"Move to Notebook"].submenu;
	[menu update];
	XCTAssertTrue([menu itemWithTitle:@"Move to Notebook"].enabled);
	[fromBar update];
	XCTAssertEqual([fromBar itemAtIndex:1].representedObject, selected);
	[fromBar performActionForItemAtIndex:1];
	XCTAssertEqual(main.tableView.numberOfRows, 0);
	XCTAssertNil(main.editor.note);
	[main selectNotebookID:@20];
	XCTAssertEqual(main.tableView.numberOfRows, 2);
	XCTAssertEqual(main.editor.note, older);
	[fromBar update];
	XCTAssertEqual([fromBar itemAtIndex:1].state, NSControlStateValueOn);
	XCTAssertTrue([fromBar itemAtIndex:0].enabled);
	[main close];
}

- (void) startSyncWithTwoNotebooks:(NSArray *)firstNotes
{
	[self openStore:@"test"];
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[self.sync start];
	NSArray* books = @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @20, @"title": @"Reading" } ];
	[self.client reply:@{ @"items": books }];
	[self.client reply:@{ @"items": firstNotes }];
	[self.client reply:@{ @"items": @[] }];
}

- (void) testMoveSurvivesRestartAndPreservesServerText
{
	NSString* text = [MBNote encryptText:@"Saved" withKey:TestKey()];
	NSDictionary* remote = [self serverNote:@37 ciphertext:text];
	[self startSyncWithTwoNotebooks:@[remote]];
	MBNote* note = self.store.notes.firstObject;
	NSString* localID = note.localID;
	[self.store moveNote:note toNotebookID:@20];
	[self startSyncWithTwoNotebooks:@[remote]];
	note = self.store.notes.firstObject;
	XCTAssertEqualObjects(note.localID, localID);
	XCTAssertEqualObjects(note.notebookID, @20);
	XCTAssertEqualObjects(self.client.path, @"/notes/37");
	[self.client reply:remote];
	XCTAssertEqualObjects(self.client.params, (@{ @"id": @37, @"notebook_id": @20, @"text": text, @"is_encrypted": @YES }));
	[self.client reply:remote];
	XCTAssertFalse(note.hasPendingMove);
	XCTAssertEqualObjects(note.text, @"Saved");
	XCTAssertEqual(self.client.posts, 1);
	[self openStore:@"test"];
	XCTAssertEqualObjects([self.store.notes.firstObject notebookID], @20);
	XCTAssertFalse([self.store.notes.firstObject hasPendingMove]);
}

- (void) testMoveDestinationDeletedWhileOffline
{
	NSDictionary* remote = [self sharedNote:@38 text:@"Shared note"];
	[self startSyncWithTwoNotebooks:@[remote]];
	MBNote* note = self.store.notes.firstObject;
	[self.store moveNote:note toNotebookID:@20];
	[self.sync pushChanges];
	[self.client reply:nil];
	XCTAssertTrue(note.hasPendingMove);
	XCTAssertNotNil(self.sync.error);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[remote] }];
	XCTAssertEqualObjects(note.notebookID, @10);
	XCTAssertFalse(note.hasPendingMove);
	XCTAssertTrue(note.isShared);
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertFalse(self.sync.busy);
}

- (void) testMoveSharedNote
{
	NSDictionary* remote = [self sharedNote:@38 text:@"Shared note"];
	[self startSyncWithTwoNotebooks:@[remote]];
	MBNote* note = self.store.notes.firstObject;
	NSURL* link = note.sharedLink;
	[self.store moveNote:note toNotebookID:@20];
	[self.sync pushChanges];
	[self.client reply:remote];
	XCTAssertEqualObjects(self.client.params, (@{ @"id": @38, @"notebook_id": @20, @"text": @"Shared note", @"is_encrypted": @NO }));
	[self.client reply:remote];
	XCTAssertEqualObjects(note.sharedLink, link);
	XCTAssertTrue(note.isShared);
	XCTAssertFalse(note.hasPendingMove);
	XCTAssertEqualObjects(note.notebookID, @20);
	XCTAssertFalse(self.sync.busy);
}

- (void) testMoveDuringFirstUpload
{
	[self startSyncWithTwoNotebooks:@[]];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"Draft"];
	[self.sync pushChanges];
	NSDictionary* saved = [self serverNote:@7 ciphertext:self.client.params[@"text"]];
	[self.store moveNote:note toNotebookID:@20];
	[self.client reply:saved];
	XCTAssertEqualObjects(note.notebookID, @20);
	XCTAssertEqualObjects(self.client.path, @"/notes/7");
	[self.client reply:saved];
	XCTAssertEqualObjects(self.client.params[@"id"], @7);
	XCTAssertEqualObjects(self.client.params[@"notebook_id"], @20);
	[self.client reply:saved];
	XCTAssertFalse(self.sync.busy);
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertFalse(note.hasPendingMove);
}

- (void) testPinMigration
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"Already on disk"];
	XCTAssertTrue([self.store flush]);
	MBNotesDatabase* database = [self.store valueForKey:@"database"];
	XCTAssertTrue([database executeUpdate:@"ALTER TABLE notes DROP COLUMN pinned"]);
	[self openStore:@""];
	MBNote* migrated = self.store.notes.firstObject;
	XCTAssertEqualObjects(migrated.text, note.text);
	XCTAssertFalse(migrated.isPinned);
	[self.store setPinned:YES forNote:migrated];
	[self openStore:@""];
	XCTAssertTrue([self.store.notes.firstObject isPinned]);
}

- (void) testPinPersistsWithoutUploading
{
	[self startSync];
	NSDictionary* page = @{ @"items": @[ [self serverNote:@80 ciphertext:[MBNote encryptText:@"First" withKey:TestKey()]] ] };
	[self.client reply:page];
	MBNote* note = self.store.notes.firstObject;
	[self.store setPinned:YES forNote:note];
	XCTAssertFalse(note.needsSync);
	[self.sync pushChanges];
	XCTAssertEqual(self.client.posts, 0);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[ [self serverNote:@80 ciphertext:[MBNote encryptText:@"Second" withKey:TestKey()]] ] }];
	XCTAssertTrue(note.isPinned);
	[self openStore:@"test"];
	MBNote* saved = self.store.notes.firstObject;
	XCTAssertTrue(saved.isPinned);
	XCTAssertEqualObjects(saved.text, @"Second");
	[self.store setPinned:NO forNote:saved];
	[self openStore:@"test"];
	XCTAssertFalse([self.store.notes.firstObject isPinned]);
}

- (void) resetVersionComparisonPreference
{
	NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
	NSString* key = @"CompareWithCurrentNote";
	id original = [defaults objectForKey:key];
	[self addTeardownBlock:^{
		[defaults setObject:original forKey:key];
	}];
	[defaults removeObjectForKey:key];
}

- (void) testVersionComparisonPreferenceAcrossWindows
{
	[self resetVersionComparisonPreference];
	[self startSync];
	[self.client reply:@{ @"items": @[[self sharedNote:@44 text:@"Current"]] }];
	MBNote* note = self.store.notes.firstObject;
	for (NSNumber* checked in @[@NO, @YES, @NO]) {
		MBVersionsController* versions = [[MBVersionsController alloc] initWithNote:note sync:self.sync];
		[versions loadVersions:nil];
		[self.client reply:@{ @"items": @[[self sharedNote:@1 text:@"Earlier"]] }];
		NSButton* compare = [versions valueForKey:@"comparison"];
		NSTextView* preview = [versions valueForKey:@"preview"];
		XCTAssertEqual(compare.state, checked.boolValue ? NSControlStateValueOn : NSControlStateValueOff);
		XCTAssertEqualObjects(preview.string, checked.boolValue ? @"−\tCurrent\n+\tEarlier\n" : @"Earlier");
		[compare performClick:nil];
		[versions close];
	}
}

- (void) testVersionSheet
{
	[self resetVersionComparisonPreference];
	[self startSync];
	NSDictionary* latest = [self serverNote:@44 ciphertext:[MBNote encryptText:@"Current note" withKey:TestKey()]];
	[self.client reply:@{ @"items": @[latest] }];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	[main showWindow:nil];
	NSMenu* menu = [self menuForRow:0 inController:main];
	XCTAssertTrue([menu itemAtIndex:1].enabled);
	[menu performActionForItemAtIndex:1];
	XCTAssertEqualObjects(self.client.method, @"GET");
	XCTAssertEqualObjects(self.client.path, @"/notes/44/versions");
	MBVersionsController* versions = [main valueForKey:@"versions"];
	XCTAssertNotNil(versions);
	XCTAssertEqual(main.window.attachedSheet, versions.window);
	NSDictionary* earlier = [self serverNote:@2 ciphertext:[MBNote encryptText:@"# My draft\nThis is the original text." withKey:TestKey()]];
	NSString* otherKey = [TestKey() stringByReplacingOccurrencesOfString:@"b" withString:@"c"];
	NSDictionary* invalid = [self serverNote:@1 ciphertext:[MBNote encryptText:@"Other key" withKey:otherKey]];
	NSDictionary* shared = [self serverNote:@3 ciphertext:@"Previously shared"];
	[self.client reply:@{ @"items": @[latest, shared, earlier, invalid] }];
	NSTableView* table = [versions valueForKey:@"table"];
	NSTextView* preview = [versions valueForKey:@"preview"];
	XCTAssertEqual(table.numberOfRows, 4);
	XCTAssertFalse(preview.editable);
	XCTAssertEqualObjects(preview.string, @"Current note");
	NSButton* restore = [versions valueForKey:@"restoreButton"];
	XCTAssertFalse(restore.enabled);
	[table selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
	XCTAssertEqualObjects(preview.string, @"Previously shared");
	[table selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
	XCTAssertEqualObjects(preview.string, @"# My draft\nThis is the original text.");
	XCTAssertTrue(restore.enabled);
	NSButton* compare = [versions valueForKey:@"comparison"];
	XCTAssertEqualObjects(compare.title, @"Compare with current note");
	XCTAssertEqual(compare.state, NSControlStateValueOff);
	[compare performClick:nil];
	XCTAssertEqual(compare.state, NSControlStateValueOn);
	XCTAssertTrue([preview.string containsString:@"−\tCurrent note"]);
	XCTAssertTrue([preview.string containsString:@"+\t# My draft"]);
	NSButton* copyButton = [versions valueForKey:@"versionCopyButton"];
	NSPasteboard* board = [NSPasteboard pasteboardWithUniqueName];
	[versions copyVersionToPasteboard:board];
	XCTAssertEqualObjects([board stringForType:NSPasteboardTypeString], @"# My draft\nThis is the original text.");
	[board releaseGlobally];
	XCTAssertEqualObjects(copyButton.title, @"✓ Copied");
	[compare performClick:nil];
	XCTAssertEqualObjects(copyButton.title, @"✓ Copied");
	XCTAssertEqualObjects(preview.string, @"# My draft\nThis is the original text.");
	[compare performClick:nil];
	[table selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
	XCTAssertTrue([preview.string containsString:@"−\tCurrent note"]);
	XCTAssertTrue([preview.string containsString:@"+\tPreviously shared"]);
	[table selectRowIndexes:[NSIndexSet indexSetWithIndex:3] byExtendingSelection:NO];
	XCTAssertFalse(compare.enabled);
	XCTAssertEqualObjects(copyButton.title, @"Copy Version");
	XCTAssertEqualObjects(preview.string, @"");
	XCTAssertFalse(restore.enabled);
	XCTAssertFalse(copyButton.enabled);
	XCTAssertEqualObjects(main.editor.note.text, @"Current note");
	XCTAssertFalse(main.editor.note.needsSync);
	XCTAssertEqual(self.client.posts, 0);
	[versions dismiss:nil];
	[main close];
}

- (void) testRestoreVersion
{
	[self resetVersionComparisonPreference];
	[self startSync];
	[self.client reply:@{ @"items": @[[self sharedNote:@44 text:@"Title\nNew\nEnd"]] }];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	[main showWindow:nil];
	MBNote* note = main.editor.note;
	NSMenu* menu = [self menuForRow:0 inController:main];
	[menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Versions…"]];
	MBVersionsController* versions = [main valueForKey:@"versions"];
	NSString* old = @"Title\nOld\nEnd";
	[self.client reply:@{ @"items": @[[self serverNote:@1 ciphertext:[MBNote encryptText:old withKey:TestKey()]]] }];
	NSButton* compare = [versions valueForKey:@"comparison"];
	[compare performClick:nil];
	NSTextView* preview = [versions valueForKey:@"preview"];
	XCTAssertEqualObjects(preview.string, @"\tTitle\n−\tNew\n+\tOld\n\tEnd\n");
	NSButton* restore = [versions valueForKey:@"restoreButton"];
	[restore performClick:nil];
	XCTAssertNotNil(versions.window.attachedSheet);
	[self.store editNote:note text:@"Changed while confirming"];
	[versions.window endSheet:versions.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"attachedSheet == nil"] evaluatedWithObject:versions.window handler:nil];
	[self waitForExpectationsWithTimeout:2 handler:nil];
	XCTAssertEqualObjects(note.text, @"Changed while confirming");
	[restore performClick:nil];
	[versions.window endSheet:versions.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"text == %@", old] evaluatedWithObject:note handler:nil];
	[self waitForExpectationsWithTimeout:2 handler:nil];
	XCTAssertEqualObjects(main.editor.textView.string, old);
	XCTAssertTrue(note.needsSync);
	XCTAssertTrue(note.isShared);
	XCTAssertEqualObjects(note.noteID, @44);
	[self.sync pushChanges];
	XCTAssertEqualObjects(self.client.params[@"text"], old);
	[self.client reply:[self sharedNote:@44 text:old]];
	XCTAssertFalse(note.needsSync);
	[main close];
}

- (NSDictionary *) sharedNote:(NSNumber *)noteID text:(NSString *)text
{
	NSMutableDictionary* response = [[self serverNote:noteID ciphertext:text] mutableCopy];
	response[@"_microblog"] = @{ @"is_encrypted": @NO, @"is_shared": @YES, @"shared_url": @"https://example.org/notes/test.html" };
	return response;
}

- (void) testVersionsRetryAndEmptyHistory
{
	[self startSync];
	[self.client reply:@{ @"items": @[ [self sharedNote:@8 text:@"Shared"] ] }];
	MBNote* note = self.store.notes.firstObject;
	MBVersionsController* versions = [[MBVersionsController alloc] initWithNote:note sync:self.sync];
	NSTextField* message = [versions valueForKey:@"message"];
	NSButton* retry = [versions valueForKey:@"retryButton"];
	[versions loadVersions:nil];
	[self.client reply:nil];
	XCTAssertEqualObjects(message.stringValue, @"Offline");
	XCTAssertFalse(retry.hidden);
	[retry sendAction:retry.action to:retry.target];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertTrue(retry.hidden);
	XCTAssertEqualObjects(message.stringValue, @"No saved versions yet.");
	XCTAssertFalse([[versions valueForKey:@"comparison"] isEnabled]);
	XCTAssertFalse([[versions valueForKey:@"versionCopyButton"] isEnabled]);
	NSString* original = [MBNote encryptText:@"Originally private" withKey:TestKey()];
	XCTAssertEqualObjects([self.sync textForVersion:[self sharedNote:@1 text:original]], @"Originally private");
	XCTAssertEqualObjects(note.text, @"Shared");
	XCTAssertNil(self.sync.error);
}

- (void) testCopySharedLink
{
	MBNote* note = [[MBNote alloc] init];
	note.isShared = YES;
	note.sharedURL = [@"https://example.org/notes/" stringByPaddingToLength:200 withString:@"a" startingAtIndex:0];
	NSPasteboard* board = [NSPasteboard pasteboardWithUniqueName];
	MBEditorController* editor = [[MBEditorController alloc] initWithStore:self.store];
	editor.note = note;
	[editor loadViewIfNeeded];
	NSButton* button = [editor valueForKey:@"linkCopyButton"];
	[editor copySharedLinkToPasteboard:board];
	XCTAssertEqualObjects(button.title, @"✓ Copied");
	XCTAssertEqualObjects([board stringForType:NSPasteboardTypeString], note.sharedURL);
	[self.store notifyChange:note];
	XCTAssertEqualObjects(button.title, @"✓ Copied");
	note.sharedURL = @"https://example.org/notes/updated.html";
	[self.store notifyChange:note];
	XCTAssertEqualObjects(button.title, @"Copy");
	NSInteger count = board.changeCount;
	note.isShared = NO;
	XCTAssertFalse([MBEditorController writeLinkForNote:note toPasteboard:board]);
	XCTAssertEqual(board.changeCount, count);
	[board releaseGlobally];
}

- (void) testShareAndUnshare
{
	[self startSync];
	NSDictionary* private = [self serverNote:@44 ciphertext:[MBNote encryptText:@"Testing" withKey:TestKey()]];
	[self.client reply:@{ @"items": @[private] }];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	[main showWindow:nil];
	MBNote* note = main.editor.note;
	NSMenu* menu = [self menuForRow:0 inController:main];
	XCTAssertFalse([menu itemWithTitle:@"Copy Link"].enabled);
	XCTAssertTrue([menu itemWithTitle:@"Share…"].enabled);
	[menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Share…"]];
	XCTAssertNotNil(main.window.attachedSheet);
	XCTAssertEqual(self.client.posts, 0);
	[main.window endSheet:main.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"posts == 1"] evaluatedWithObject:self.client handler:nil];
	[self waitForExpectationsWithTimeout:2 handler:nil];
	XCTAssertEqualObjects(self.client.path, @"/notes");
	XCTAssertEqualObjects(self.client.params, (@{ @"id": @44, @"notebook_id": @10, @"text": @"Testing", @"is_encrypted": @NO, @"is_sharing": @YES }));
	XCTAssertFalse(note.isShared);
	XCTAssertTrue(note.isEncrypted);
	[self.client reply:[self sharedNote:@44 text:@"Testing"]];
	XCTAssertTrue(note.isShared);
	XCTAssertFalse(note.isEncrypted);
	[main.window layoutIfNeeded];
	NSTextField* label = [main.editor valueForKey:@"sharedLabel"];
	NSTextField* footer = [main.editor valueForKey:@"sharedLink"];
	NSButton* button = [main.editor valueForKey:@"linkCopyButton"];
	XCTAssertFalse(button.hidden);
	XCTAssertEqualObjects(button.title, @"Copy");
	XCTAssertEqual(button.controlSize, NSControlSizeMini);
	XCTAssertEqual(button.target, main.editor);
	XCTAssertGreaterThanOrEqual(NSMinX(button.frame), NSMaxX(footer.frame));
	XCTAssertEqualWithAccuracy(NSMidY(button.frame), NSMidY(label.frame), 1);
	XCTAssertTrue([[main.editor valueForKey:@"infoLabel"] isHidden]);
	XCTAssertFalse(label.hidden);
	XCTAssertEqualObjects(label.stringValue, @"Shared •");
	XCTAssertLessThan(NSMaxX(label.frame), NSMinX(footer.frame));
	XCTAssertEqualWithAccuracy(NSMaxY(label.frame) - label.firstBaselineOffsetFromTop, NSMaxY(footer.frame) - footer.firstBaselineOffsetFromTop, 1);
	XCTAssertTrue(footer.usesSingleLineMode);
	XCTAssertEqualObjects(footer.stringValue, @"https://example.org/notes/test.html");
	XCTAssertEqualObjects([footer.attributedStringValue attribute:NSLinkAttributeName atIndex:0 effectiveRange:NULL], note.sharedLink);
	XCTAssertEqualObjects([footer.attributedStringValue attribute:NSCursorAttributeName atIndex:0 effectiveRange:NULL], NSCursor.arrowCursor);
	[self.store editNote:note text:@"Shared edit"];
	[self.sync pushChanges];
	XCTAssertEqualObjects(self.client.params[@"text"], @"Shared edit");
	XCTAssertNil(self.client.params[@"is_sharing"]);
	[self.client reply:[self sharedNote:@44 text:@"Shared edit"]];
	menu = [self menuForRow:0 inController:main];
	XCTAssertTrue([menu itemWithTitle:@"Copy Link"].enabled);
	[menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Unshare"]];
	XCTAssertEqualObjects(self.client.params[@"is_unsharing"], @YES);
	XCTAssertEqualObjects(self.client.params[@"is_encrypted"], @YES);
	XCTAssertNil(self.client.params[@"is_sharing"]);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], @"Shared edit");
	[self.store editNote:note text:@"Private edit during unshare"];
	[self.client reply:[self serverNote:@44 ciphertext:self.client.params[@"text"]]];
	XCTAssertTrue(note.isEncrypted);
	XCTAssertFalse(note.isShared);
	XCTAssertTrue(label.hidden);
	XCTAssertTrue(footer.hidden);
	XCTAssertTrue(button.hidden);
	XCTAssertNil(note.sharedLink);
	XCTAssertNil(self.client.completion);
	[[self.sync valueForKey:@"saveTimer"] fire];
	XCTAssertNil(self.client.params[@"is_unsharing"]);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], @"Private edit during unshare");
	[self.client reply:[self serverNote:@44 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(note.needsSync);
	[main close];
}

- (void) testUnconfirmedShare
{
	[self startSync];
	NSDictionary* original = [self serverNote:@44 ciphertext:[MBNote encryptText:@"Still private" withKey:TestKey()]];
	[self.client reply:@{ @"items": @[original] }];
	MBNote* note = self.store.notes.firstObject;
	__block NSError* failure = nil;
	[self.sync setShared:YES forNote:note completion:^(NSError* error) {
		failure = error;
	}];
	[self.client reply:[self sharedNote:@45 text:note.text]];
	XCTAssertNotNil(failure);
	XCTAssertFalse(self.sync.ready);
	XCTAssertFalse(note.isShared);
	XCTAssertTrue(note.isEncrypted);
	[self.store editNote:note text:@"Further edits"];
	[self.sync pushChanges];
	XCTAssertEqual(self.client.posts, 1);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[original] }];
	XCTAssertEqualObjects(self.client.params[@"is_encrypted"], @YES);
	XCTAssertNil(self.client.params[@"is_sharing"]);
	[self.client reply:[self serverNote:@44 ciphertext:self.client.params[@"text"]]];
}

- (void) testSidebarDragExportsCurrentMarkdownCopy
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"# First version"];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[self.store editNote:note text:@"# New title\n\nBody 🌵"];
	MBNote* other = [self.store newNoteInNotebook:nil];
	[self.store editNote:other text:@"Other note"];
	NSTableView* table = main.tableView;
	NSPasteboard* board = [NSPasteboard pasteboardWithUniqueName];
	id<NSPasteboardWriting> writer = [table.dataSource tableView:table pasteboardWriterForRow:1];
	XCTAssertNotNil(writer);
	if (writer) {
		XCTAssertTrue([board writeObjects:@[writer]]);
		NSURL* file = [board readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}].firstObject;
		XCTAssertEqualObjects(file.pathExtension, @"md");
		XCTAssertEqualObjects([NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:NULL], note.text);
		NSDraggingSession* session = nil;
		[table.dataSource tableView:table draggingSession:session endedAtPoint:NSZeroPoint operation:NSDragOperationNone];
		XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:file.path]);
	}
	[board releaseGlobally];
	[main close];
}

- (void) testSaveDraftPostMenusAndRequest
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"# Draft & title #\r\n\r\n    Code 🌵"];
	MBNote* other = [self.store newNoteInNotebook:@10];
	[self.store editNote:other text:@"Other note"];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	NSString* title = @"Save as Draft Post";
	NSMenu* menu = [[NSMenu alloc] initWithTitle:@"Note"];
	[main configureNoteMenu:menu];
	XCTAssertFalse([menu itemWithTitle:title].enabled);
	main.sync = self.sync;
	[menu update];
	XCTAssertTrue([menu itemWithTitle:title].enabled);
	NSMenu* context = [self menuForRow:1 inController:main];
	XCTAssertEqual([context itemWithTitle:title].representedObject, note);
	[context performActionForItemAtIndex:[context indexOfItemWithTitle:title]];
	XCTAssertEqualObjects(self.client.method, @"POST");
	XCTAssertEqualObjects(self.client.path, @"/micropub");
	NSDictionary* params = @{ @"h": @"entry", @"mp-channel": @"default", @"post-status": @"draft",
		@"name": @"Draft & title", @"content": @"    Code 🌵" };
	XCTAssertEqualObjects(self.client.params, params);
	[menu update];
	XCTAssertFalse([menu itemWithTitle:title].enabled);
	[self.client reply:@{ @"edit": @"https://micro.blog/account/posts/1/edit/2" }];
	XCTAssertFalse(self.sync.savingDraft);
	XCTAssertTrue(note.isEncrypted);
	XCTAssertFalse(note.isShared);
	XCTAssertEqualObjects(note.text, @"# Draft & title #\r\n\r\n    Code 🌵");
	XCTAssertEqual(main.editor.note, other);
	if (main.window.attachedSheet) {
		[main.window endSheet:main.window.attachedSheet];
	}
	[main close];
}

- (void) testDraftLinkSurvivesMigrationRestartAndNoteSync
{
	[self openStore:@"test"];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"Before migration"];
	XCTAssertTrue([self.store flush]);
	MBNotesDatabase* db = [self.store valueForKey:@"database"];
	XCTAssertTrue([db executeUpdate:@"ALTER TABLE notes DROP COLUMN draft_edit_url"]);
	XCTAssertTrue([db executeUpdate:@"ALTER TABLE notes DROP COLUMN draft_url"]);
	[self openStore:@"test"];
	note = self.store.notes.firstObject;
	XCTAssertEqualObjects(note.text, @"Before migration");
	XCTAssertNil(note.draftEditURL);
	self.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	__block NSInteger saves = 0;
	void (^saved)(NSError*) = ^(NSError* error) {
		XCTAssertNil(error);
		saves++;
	};
	[self.sync saveDraftPostForNote:note completion:saved];
	NSString* edit = @"https://micro.blog/account/posts/42/edit/123";
	NSString* url = @"https://example.com/2026/12/25/first.html";
	[self.client reply:@{ @"edit": edit, @"url": url }];
	XCTAssertEqual(saves, 1);
	XCTAssertEqualObjects(note.draftEditURL, edit);
	[self openStore:@"test"];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	[self.client reply:[self serverNote:@80 ciphertext:self.client.params[@"text"]]];
	note = self.store.notes.firstObject;
	XCTAssertEqualObjects(note.noteID, @80);
	XCTAssertEqualObjects(note.draftEditURL, edit);
	XCTAssertEqualObjects(note.draftURL, url);
	[self.store editNote:note text:@"# Revised\n\n@writer Body"];
	[self.sync saveDraftPostForNote:note completion:saved];
	XCTAssertEqualObjects(self.client.method, @"GET");
	XCTAssertTrue([self.client.path hasPrefix:@"/micropub?q=source&url="]);
	XCTAssertTrue([self.client.path.stringByRemovingPercentEncoding containsString:url]);
	NSArray* categories = @[@"Journal", @"Field & Stream"];
	[self.client reply:@{ @"properties": @{ @"uid": @[@123], @"post-status": @[@"draft"],
		@"summary": @[@"Keep this"], @"category": categories } }];
	XCTAssertEqualObjects(self.client.method, @"POST");
	XCTAssertEqualObjects(self.client.path, @"/pages/autosave");
	NSDictionary* expected = @{ @"id": @123, @"site_id": @42, @"title": @"Revised", @"text": @"&#64;writer Body",
		@"summary": @"Keep this", @"categories[]": categories };
	XCTAssertEqualObjects(self.client.params, expected);
	[self.client reply:@{ @"id": @123 }];
	XCTAssertEqual(saves, 2);
	XCTAssertFalse(self.sync.savingDraft);
	XCTAssertTrue(note.needsSync);
	XCTAssertEqualObjects(note.draftEditURL, edit);
}

- (void) testDraftUpdateFailureDoesNotCreateAnotherPost
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"Short"];
	NSString* edit = @"https://micro.blog/account/posts/42/edit/123";
	note.draftEditURL = edit;
	note.draftURL = @"https://example.com/short/";
	__block NSInteger failures = 0;
	void (^failed)(NSError*) = ^(NSError* error) {
		XCTAssertNotNil(error);
		failures++;
	};
	[self.sync saveDraftPostForNote:note completion:failed];
	[self.client reply:nil];
	[self.sync saveDraftPostForNote:note completion:failed];
	[self.client reply:@{ @"properties": @{ @"uid": @[@999] } }];
	XCTAssertEqual(self.client.posts, 0);
	[self.sync saveDraftPostForNote:note completion:failed];
	[self.client reply:@{ @"properties": @{ @"uid": @[@123], @"post-status": @[@"draft"], @"category": @[], @"summary": @[@""] } }];
	[self.client reply:nil];
	XCTAssertEqual(failures, 3);
	XCTAssertEqualObjects(note.draftEditURL, edit);
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertNil(self.client.completion);
	XCTAssertFalse(self.sync.savingDraft);
}

- (void) testPublishedOrDeletedDraftGetsANewLink
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"Short post"];
	note.draftEditURL = @"https://micro.blog/account/posts/1/edit/2";
	note.draftURL = @"https://example.com/published/";
	void (^saved)(NSError*) = ^(NSError* error) { XCTAssertNil(error); };
	[self.sync saveDraftPostForNote:note completion:saved];
	[self.client reply:@{ @"properties": @{ @"uid": @[@2], @"post-status": @[@"published"] } }];
	XCTAssertEqualObjects(self.client.path, @"/micropub");
	XCTAssertEqualObjects(self.client.params[@"post-status"], @"draft");
	[self.client reply:@{ @"edit": @"https://micro.blog/account/posts/3/edit/4" }];
	[self.sync saveDraftPostForNote:note completion:saved];
	XCTAssertEqualObjects(self.client.path, @"/pages/autosave");
	XCTAssertEqualObjects(self.client.params[@"id"], @4);
	XCTAssertEqualObjects(self.client.params[@"site_id"], @3);
	MBResponse deleted = self.client.completion;
	self.client.completion = nil;
	deleted(nil, [NSError errorWithDomain:@"Micro.blog" code:404 userInfo:nil]);
	XCTAssertEqualObjects(self.client.path, @"/micropub");
	XCTAssertEqualObjects(self.client.params[@"post-status"], @"draft");
	NSString* edit = @"https://micro.blog/account/posts/3/edit/5";
	[self.client reply:@{ @"edit": edit }];
	XCTAssertEqualObjects(note.draftEditURL, edit);
	XCTAssertFalse(self.sync.savingDraft);
}

- (void) testDraftPublishedWhileSaving
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"Revised"];
	note.draftEditURL = @"https://micro.blog/account/posts/1/edit/2";
	note.draftURL = @"https://example.com/original/";
	__block BOOL saved = NO;
	[self.sync saveDraftPostForNote:note completion:^(NSError* error) {
		XCTAssertNil(error);
		saved = YES;
	}];
	[self.client reply:@{ @"properties": @{ @"uid": @[@2], @"post-status": @[@"draft"], @"category": @[], @"summary": @[@""] } }];
	XCTAssertEqualObjects(self.client.path, @"/pages/autosave");
	MBResponse conflict = self.client.completion;
	self.client.completion = nil;
	conflict(nil, [NSError errorWithDomain:@"Micro.blog" code:409 userInfo:nil]);
	XCTAssertFalse(saved);
	XCTAssertTrue(self.sync.savingDraft);
	XCTAssertEqualObjects(self.client.path, @"/micropub");
	XCTAssertEqualObjects(self.client.params[@"post-status"], @"draft");
	XCTAssertEqualObjects(self.client.params[@"content"], @"Revised");
	XCTAssertNil(self.client.params[@"id"]);
	[self.client reply:@{ @"edit": @"https://micro.blog/account/posts/1/edit/3", @"url": @"https://example.com/revised/" }];
	XCTAssertTrue(saved);
	XCTAssertEqualObjects(note.draftURL, @"https://example.com/revised/");
}

- (void) testDraftNeverSendsAReplyOrRetriesOnFailure
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* note = [self.store newNoteInNotebook:@10];
	[self.store editNote:note text:@"# Title\n\n@name Hello"];
	__block NSError* failure;
	[self.sync saveDraftPostForNote:note completion:^(NSError* error) {
		failure = error;
	}];
	XCTAssertEqualObjects(self.client.params[@"content"], @"&#64;name Hello");
	XCTAssertEqualObjects(self.client.params[@"post-status"], @"draft");
	[self.client reply:nil];
	XCTAssertNotNil(failure);
	XCTAssertFalse(self.sync.savingDraft);
	XCTAssertNil(self.client.completion);
	XCTAssertEqual(self.client.posts, 1);
	[self.store editNote:note text:@"  \n"];
	[self.sync saveDraftPostForNote:note completion:^(NSError* error) {
		XCTAssertNotNil(error);
	}];
	XCTAssertEqual(self.client.posts, 1);
}

- (void) testNewPostURL
{
	MBNote* note = [[MBNote alloc] init];
	note.text = @"## Title + #1 ##\n\nHello & welcome = 100% 🌵";
	NSURLComponents* url = [NSURLComponents componentsWithURL:note.postURL resolvingAgainstBaseURL:NO];
	XCTAssertEqualObjects(url.scheme, @"microblog");
	XCTAssertEqualObjects(url.host, @"post");
	XCTAssertEqualObjects(url.queryItems.firstObject.value, @"Hello & welcome = 100% 🌵");
	XCTAssertEqualObjects(url.queryItems.lastObject.value, @"Title + #1");
	note.text = @"#hashtag\nSecond line";
	url = [NSURLComponents componentsWithURL:note.postURL resolvingAgainstBaseURL:NO];
	XCTAssertEqualObjects(url.queryItems.firstObject.value, note.text);
	XCTAssertEqualObjects(url.queryItems.lastObject.value, @"");
}

- (NSArray<NSString*> *) highlightedStringsIn:(NSTextView *)view
{
	NSMutableArray* strings = [NSMutableArray array];
	for (NSUInteger i = 0; i < view.string.length; ) {
		NSRange range;
		NSColor* color = [view.layoutManager temporaryAttribute:NSBackgroundColorAttributeName atCharacterIndex:i
			longestEffectiveRange:&range inRange:NSMakeRange(0, view.string.length)];
		if (color) {
			[strings addObject:[view.string substringWithRange:range]];
		}
		i = NSMaxRange(range);
	}
	return strings;
}

- (void) testSearchHighlightsFollowEditsAndPreviewWithoutChangingTheNote
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main newNote:nil];
	MBNote* note = main.editor.note;
	NSTextView* source = main.editor.textView;
	[source insertText:@"# Books\n📚 **BOOKS** and books to read" replacementRange:NSMakeRange(0, 0)];
	source.selectedRange = NSMakeRange(2, 5);
	NSDate* modified = note.updatedAt;
	NSAttributedString* original = [source.textStorage copy];
	NSSearchField* search = [[main valueForKey:@"searchItem"] searchField];
	search.stringValue = @"books";
	[search sendAction:search.action to:search.target];
	NSArray* matches = @[@"Books", @"BOOKS", @"books"];
	XCTAssertEqualObjects([self highlightedStringsIn:source], matches);
	XCTAssertTrue(NSEqualRanges(source.selectedRange, NSMakeRange(2, 5)));
	XCTAssertTrue([source.textStorage isEqualToAttributedString:original]);
	XCTAssertEqualObjects(note.updatedAt, modified);
	XCTAssertTrue(source.undoManager.canUndo);

	main.editor.previewing = YES;
	NSTextView* preview = [main.editor valueForKey:@"preview"];
	XCTAssertEqualObjects([self highlightedStringsIn:preview], matches);
	search.stringValue = @"books to read";
	[search sendAction:search.action to:search.target];
	XCTAssertEqualObjects([self highlightedStringsIn:preview], (@[@"books to read"]));
	main.editor.previewing = NO;
	XCTAssertEqualObjects([self highlightedStringsIn:source], (@[@"books to read"]));
	[source insertText:@"BOOKS TO READ" replacementRange:NSMakeRange(2, 5)];
	XCTAssertEqualObjects([self highlightedStringsIn:source], (@[@"BOOKS TO READ", @"books to read"]));
	[self.store editNote:note text:@"New text: Books to Read"];
	XCTAssertEqualObjects([self highlightedStringsIn:source], (@[@"Books to Read"]));
	search.stringValue = @"";
	[search sendAction:search.action to:search.target];
	XCTAssertEqual([self highlightedStringsIn:source].count, 0u);
	XCTAssertEqual([self highlightedStringsIn:preview].count, 0u);
	main.editor.previewing = YES;
	XCTAssertEqual([self highlightedStringsIn:preview].count, 0u);
	[main close];
}

- (BOOL) rangeIsVisible:(NSRange)range inTextView:(NSTextView *)view
{
	[view.window layoutIfNeeded];
	NSLayoutManager* layout = view.layoutManager;
	NSRange glyphs = [layout glyphRangeForCharacterRange:range actualCharacterRange:NULL];
	NSRect rect = [layout boundingRectForGlyphRange:glyphs inTextContainer:view.textContainer];
	return NSIntersectsRect(view.visibleRect, NSOffsetRect(rect, view.textContainerOrigin.x, view.textContainerOrigin.y));
}

- (void) testSearchResultNavigation
{
	MBAppDelegate* app = [self appWithSync];
	MBNotesController* main = [app valueForKey:@"main"];
	[main newNote:nil];
	NSString* gap = [@"" stringByPaddingToLength:1800 withString:@"Another line.\n\n" startingAtIndex:0];
	NSString* body = [NSString stringWithFormat:@"%@**First** match%@Second MATCH%@Last match", gap, gap, gap];
	MBNote* result = main.editor.note;
	[self.store editNote:result text:body];
	[main newNote:nil];
	[self.store editNote:main.editor.note text:@"Different note"];
	[main.window layoutIfNeeded];
	NSSearchField* field = [[main valueForKey:@"searchItem"] searchField];
	field.stringValue = @"match";
	[field sendAction:field.action to:field.target];
	NSMenu* edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
	NSMenuItem* next = [edit itemWithTitle:@"Find Next"];
	NSMenuItem* previous = [edit itemWithTitle:@"Find Previous"];
	XCTAssertFalse([app validateMenuItem:next]);
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
	NSTextView* source = main.editor.textView;
	XCTAssertEqual(main.editor.note, result);
	XCTAssertTrue([self rangeIsVisible:[body rangeOfString:@"match"] inTextView:source]);
	XCTAssertEqual(source.selectedRange.length, 0u);
	XCTAssertTrue([app validateMenuItem:next]);
	XCTAssertTrue([app validateMenuItem:previous]);
	NSEvent* forward = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
		timestamp:0 windowNumber:0 context:nil characters:@"g" charactersIgnoringModifiers:@"g" isARepeat:NO keyCode:5];
	NSEvent* backward = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift
		timestamp:0 windowNumber:0 context:nil characters:@"G" charactersIgnoringModifiers:@"G" isARepeat:NO keyCode:5];
	id oldTarget = next.target;
	next.target = previous.target = app;
	@try {
		XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:forward]);
		XCTAssertTrue(NSEqualRanges(source.selectedRange, [body rangeOfString:@"MATCH"]));
		XCTAssertTrue([self rangeIsVisible:source.selectedRange inTextView:source]);
		XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:backward]);
		XCTAssertTrue(NSEqualRanges(source.selectedRange, [body rangeOfString:@"match"]));
		XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:backward]);
		XCTAssertTrue(NSEqualRanges(source.selectedRange, [body rangeOfString:@"match" options:NSBackwardsSearch]));
		XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:forward]);
		XCTAssertTrue(NSEqualRanges(source.selectedRange, [body rangeOfString:@"match"]));
		main.editor.previewing = YES;
		NSTextView* preview = [main.editor valueForKey:@"preview"];
		XCTAssertTrue([self rangeIsVisible:[preview.string rangeOfString:@"match"] inTextView:preview]);
		XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:forward]);
		XCTAssertTrue(NSEqualRanges(preview.selectedRange, [preview.string rangeOfString:@"MATCH"]));
		XCTAssertEqualObjects(result.text, body);
		field.stringValue = @"**First**";
		[field sendAction:field.action to:field.target];
		XCTAssertFalse([app validateMenuItem:next]);
		main.editor.previewing = NO;
		XCTAssertTrue([app validateMenuItem:next]);
		[main openRow:nil];
		NSWindowController* window = [main valueForKey:@"windows"][result.localID];
		MBEditorController* other = (id)window.contentViewController;
		XCTAssertTrue([self rangeIsVisible:[body rangeOfString:@"**First**"] inTextView:other.textView]);
		[other findMatchBackwards:YES];
		XCTAssertTrue(NSEqualRanges(other.textView.selectedRange, [body rangeOfString:@"**First**"]));
		field.stringValue = @"match";
		[field sendAction:field.action to:field.target];
		other.textView.selectedRange = NSMakeRange(NSMaxRange([body rangeOfString:@"MATCH"]), 0);
		[other findMatchBackwards:NO];
		XCTAssertTrue(NSEqualRanges(other.textView.selectedRange, [body rangeOfString:@"match" options:NSBackwardsSearch]));
		[other.textView insertText:@"edited" replacementRange:other.textView.selectedRange];
		[other findMatchBackwards:YES];
		XCTAssertTrue(NSEqualRanges(other.textView.selectedRange, [body rangeOfString:@"MATCH"]));
		field.stringValue = @"";
		[field sendAction:field.action to:field.target];
		XCTAssertFalse([app validateMenuItem:previous]);
		XCTAssertFalse(other.hasSearchMatches);
	}
	@finally {
		next.target = previous.target = oldTarget;
		[main closeEditors];
		[main close];
	}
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
	MBNote* reading = main.editor.note;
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
		NSEvent* enter = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
			timestamp:0 windowNumber:main.window.windowNumber context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
		search.searchField.stringValue = @"no matches";
		[search.searchField sendAction:search.searchField.action to:search.searchField.target];
		[main.window sendEvent:enter];
		XCTAssertNotNil(search.searchField.currentEditor);
		XCTAssertEqual(main.tableView.selectedRow, -1);
		search.searchField.stringValue = @"books";
		[search.searchField sendAction:search.searchField.action to:search.searchField.target];
		XCTAssertEqual(main.tableView.numberOfRows, 1);
		[main.window sendEvent:enter];
		XCTAssertEqual(main.window.firstResponder, main.tableView);
		XCTAssertEqual(main.tableView.selectedRow, 0);
		XCTAssertEqual(main.editor.note, reading);
		XCTAssertEqualObjects(search.searchField.stringValue, @"books");
		XCTAssertEqual([[main valueForKey:@"windows"] count], 0u);
		[main newNote:nil];
		XCTAssertEqualObjects(search.searchField.stringValue, @"");
		XCTAssertEqual(main.tableView.numberOfRows, count + 1);
	}
	[main close];
}

- (void) testFailedFirstKeySaveKeepsNotesLocal
{
	MBNote* note = [self.store newNoteInNotebook:nil];
	[self.store editNote:note text:@"Local note"];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	[app setValue:main forKey:@"main"];
	StubClient* account = [[UnwritableKeychainClient alloc] initWithCredentials:@{@"username": @"test", @"token": @"test"}];
	[app setValue:account forKey:@"pendingClient"];
	NSError* error = [app saveSecretKey:TestKey() forUsername:@"test"];
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(app.pendingUsername, @"test");
	XCTAssertNil(main.sync);
	XCTAssertFalse(self.store.username.length);
	XCTAssertEqualObjects(self.store.notes.firstObject, note);
	XCTAssertEqualObjects(note.text, @"Local note");
	[main close];
}

- (void) testCloudKeyLookupReadsAllPages
{
	NSString* key = [@"mkey" stringByAppendingString:TestKey()];
	NSString* other = [@"bc" stringByPaddingToLength:64 withString:@"cd" startingAtIndex:0];
	for (id last in @[key, other, NSNull.null]) {
		StubCloudLookup* lookup = [[StubCloudLookup alloc] init];
		lookup.cursors = [NSMutableArray array];
		lookup.pages = @[@[key, key], @[key], @[last]];
		XCTestExpectation* done = [self expectationWithDescription:@"Finished all iCloud pages"];
		[lookup startWithContainer:(id)lookup completion:^(NSArray* keys) {
			XCTAssertEqualObjects(lookup.cursors, (@[NSNull.null, @1, @2]));
			if (last == NSNull.null) {
				XCTAssertNil(keys);
			}
			else {
				XCTAssertEqualObjects([NSSet setWithArray:keys], ([NSSet setWithArray:@[key, last]]));
				XCTAssertEqual(keys.count, [last isEqual:key] ? 1u : 2u);
			}
			[done fulfill];
		}];
		[self waitForExpectationsWithTimeout:2 handler:nil];
	}
}

- (void) testCloudKeyStartsSyncWithoutPromptAndLocalKeyWinsOnReauthorization
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	[app setValue:main forKey:@"main"];
	StubClient* account = [[StubClient alloc] initWithCredentials:@{@"username": @"test", @"token": @"test"}];
	account.cloudKeys = @[@"invalid", [@"mkey" stringByAppendingString:TestKey()], TestKey().uppercaseString];
	[app requestKeyForClient:account];
	XCTAssertEqual(account.cloudRequests, 1u);
	XCTAssertNil(main.window.attachedSheet);
	XCTAssertNil(app.pendingUsername);
	self.client = [app valueForKey:@"client"];
	XCTAssertEqual(self.client.statsChecks, 1u);
	self.sync = main.sync;
	XCTAssertTrue(self.client.savedCredentials);
	XCTAssertEqualObjects(self.client.secretKey, TestKey());
	XCTAssertEqualObjects(self.store.username, @"test");
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=0");
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertTrue(self.sync.ready);

	StubClient* renewed = [[StubClient alloc] initWithCredentials:@{@"username": @"test", @"token": @"new", @"plan": @"standard"}];
	[app requestKeyForClient:renewed];
	XCTAssertEqual(renewed.cloudRequests, 0u);
	XCTAssertNil(main.window.attachedSheet);
	self.client = [app valueForKey:@"client"];
	self.sync = main.sync;
	XCTAssertTrue(self.client.savedCredentials);
	XCTAssertEqualObjects(self.client.plan, @"standard");
	XCTAssertEqualObjects(self.client.secretKey, TestKey());
	XCTAssertTrue(self.sync.busy);
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	[main close];
}

- (void) testInvalidOrAmbiguousCloudKeyFallsBackToManualEntry
{
	NSString* other = [@"bc" stringByPaddingToLength:64 withString:@"cd" startingAtIndex:0];
	for (NSArray* keys in @[@[], @[@"mkeyinvalid"], @[TestKey(), other]]) {
		MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
		[main showWindow:nil];
		MBAppDelegate* app = [[MBAppDelegate alloc] init];
		[app setValue:main forKey:@"main"];
		StubClient* account = [[StubClient alloc] initWithCredentials:@{@"username": @"test", @"token": @"test"}];
		account.cloudKeys = keys;
		[app requestKeyForClient:account];
		XCTAssertTrue([main.window.attachedSheet isKindOfClass:MBNotesKeyPanel.class]);
		XCTAssertEqualObjects(app.pendingUsername, @"test");
		XCTAssertNil(main.sync);
		XCTAssertFalse(self.store.username.length);
		[main.window.attachedSheet cancelOperation:nil];
		[self expectationForPredicate:[NSPredicate predicateWithFormat:@"attachedSheet == nil"] evaluatedWithObject:main.window handler:nil];
		[self waitForExpectationsWithTimeout:3 handler:nil];
		[app signOut:nil];
		[main close];
	}
}

- (void) testFirstKeyStartsSyncFromSignInSheet
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main showWindow:nil];
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	[app setValue:main forKey:@"main"];
	StubClient* account = [[StubClient alloc] initWithCredentials:@{@"username": @"test", @"token": @"test"}];
	[app requestKeyForClient:account];
	NSWindow* sheet = main.window.attachedSheet;
	XCTAssertNil(main.sync);
	[(NSSecureTextField *)sheet.initialFirstResponder setStringValue:TestKey()];
	[sheet.defaultButtonCell performClick:nil];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"sync.busy == YES"] evaluatedWithObject:main handler:nil];
	[self waitForExpectationsWithTimeout:3 handler:nil];
	self.sync = main.sync;
	self.client = [app valueForKey:@"client"];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks?since_time=0");
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertTrue(self.sync.ready);
	[main close];
}

- (void) testSettingsPanesAndFirstKeySync
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	MBAppDelegate* app = [[MBAppDelegate alloc] init];
	[app setValue:main forKey:@"main"];
	[main showSettings:nil];
	MBSettingsController* settings = [main valueForKey:@"settings"];
	[settings setValue:app forKey:@"app"];
	NSToolbar* toolbar = settings.window.toolbar;
	XCTAssertEqualObjects([toolbar.items valueForKey:@"label"], (@[@"General", @"Notebooks", @"Security"]));
	XCTAssertEqualObjects(toolbar.selectedItemIdentifier, @"General");
	NSButton* folder = nil;
	for (NSView* view in settings.window.contentView.subviews) {
		if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqual:@"Show Notes Folder"]) {
			folder = (NSButton *)view;
		}
	}
	XCTAssertEqual(folder.target, settings);
	XCTAssertNotNil(folder.image);
	XCTAssertEqual(folder.imagePosition, NSImageLeft);
	XCTAssertEqualObjects(NSStringFromSelector(folder.action), @"showNotesFolder:");
	[settings showNotebooks:nil];
	XCTAssertEqualObjects(toolbar.selectedItemIdentifier, @"Notebooks");
	CGFloat top = NSMaxY(settings.window.frame);
	CGFloat notebooksHeight = NSHeight(settings.window.frame);
	NSToolbarItem* key = toolbar.items.lastObject;
	[NSApp sendAction:key.action to:key.target from:key];
	XCTAssertEqualObjects(toolbar.selectedItemIdentifier, @"Security");
	XCTAssertLessThan(NSHeight(settings.window.frame), notebooksHeight);
	XCTAssertEqualWithAccuracy(NSMaxY(settings.window.frame), top, 1);
	NSSecureTextField* field = [settings valueForKey:@"keyField"];
	NSTextField* preview = [settings valueForKey:@"keyPreview"];
	NSButton* edit = [settings valueForKey:@"editKeyButton"];
	NSButton* cancel = [settings valueForKey:@"cancelKeyButton"];
	NSButton* save = [settings valueForKey:@"saveKeyButton"];
	XCTAssertTrue(preview.hidden);
	XCTAssertTrue(edit.hidden);
	XCTAssertFalse(field.enabled);
	XCTAssertEqualObjects(save.title, @"Sign in to Micro.blog…");
	StubClient* account = [[StubClient alloc] initWithCredentials:@{@"username": @"test", @"token": @"test", @"plan": @"standard"}];
	[main showWindow:nil];
	[app requestKeyForClient:account];
	[main.window.attachedSheet cancelOperation:nil];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"attachedSheet == nil"] evaluatedWithObject:main.window handler:nil];
	[self waitForExpectationsWithTimeout:3 handler:nil];
	XCTAssertEqualObjects(app.pendingUsername, @"test");
	[settings showNotebooks:nil];
	XCTAssertEqualWithAccuracy(NSHeight(settings.window.frame), notebooksHeight, 1);
	XCTAssertEqualWithAccuracy(NSMaxY(settings.window.frame), top, 1);
	NSButton* setup = [settings valueForKey:@"setupButton"];
	XCTAssertEqualObjects(setup.title, @"Set Up Secret Key…");
	[setup performClick:nil];
	XCTAssertEqualObjects(toolbar.selectedItemIdentifier, @"Security");
	[settings updateStatus];
	XCTAssertTrue(field.enabled);
	XCTAssertFalse(save.enabled);
	XCTAssertNil(main.sync);
	[(NSTextView *)field.currentEditor insertText:@"incomplete" replacementRange:NSMakeRange(0, 0)];
	XCTAssertTrue(save.enabled);
	[save performClick:nil];
	XCTAssertNil(main.sync);
	XCTAssertFalse(self.store.username.length);
	XCTAssertNotNil([app saveSecretKey:TestKey() forUsername:@"different"]);
	field.stringValue = [@"mkey" stringByAppendingString:TestKey()];
	[settings updateStatus];
	[save performClick:nil];
	self.client = [app valueForKey:@"client"];
	self.sync = main.sync;
	XCTAssertNil(app.pendingUsername);
	XCTAssertEqualObjects(self.client.secretKey, TestKey());
	XCTAssertEqualObjects(self.client.plan, @"standard");
	XCTAssertEqualObjects(self.store.username, @"test");
	XCTAssertEqualObjects(field.stringValue, @"");
	XCTAssertTrue(field.hidden);
	XCTAssertTrue(save.hidden);
	XCTAssertFalse(preview.hidden);
	XCTAssertEqualObjects(preview.stringValue, @"a0bababa…");
	XCTAssertFalse(edit.hidden);
	XCTAssertTrue(cancel.hidden);
	XCTAssertEqualWithAccuracy(NSMaxY(settings.window.frame), top, 1);
	XCTAssertTrue(self.sync.busy);
	XCTAssertEqualObjects(self.client.method, @"GET");
	[edit performClick:nil];
	XCTAssertTrue(preview.hidden);
	XCTAssertFalse(field.hidden);
	XCTAssertNotNil(field.currentEditor);
	XCTAssertEqualObjects(field.stringValue, @"");
	XCTAssertFalse(cancel.hidden);
	XCTAssertFalse(save.hidden);
	[(NSTextView *)field.currentEditor insertText:@"discard" replacementRange:NSMakeRange(0, 0)];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertTrue(self.sync.ready);
	XCTAssertEqualObjects(field.stringValue, @"discard");
	[cancel performClick:nil];
	XCTAssertEqualObjects(field.stringValue, @"");
	XCTAssertFalse(preview.hidden);
	XCTAssertEqualObjects(self.client.secretKey, TestKey());
	[edit performClick:nil];
	field.stringValue = @"discard";
	NSPopUpButton* picker = [main valueForKey:@"notebookButton"];
	NSMenuItem* selected = picker.selectedItem;
	[picker selectItemWithTitle:@"Manage Notebooks…"];
	[picker sendAction:picker.action to:picker.target];
	XCTAssertEqual(picker.selectedItem, selected);
	XCTAssertEqualObjects(toolbar.selectedItemIdentifier, @"Notebooks");
	XCTAssertEqualObjects(field.stringValue, @"");
	[NSApp sendAction:key.action to:key.target from:key];
	XCTAssertEqualObjects(toolbar.selectedItemIdentifier, @"Security");
	XCTAssertFalse(preview.hidden);
	[edit performClick:nil];
	NSString* replacement = [@"ab" stringByPaddingToLength:64 withString:@"cd" startingAtIndex:0];
	field.stringValue = replacement;
	[settings updateStatus];
	[save performClick:nil];
	XCTAssertFalse(self.sync.ready);
	self.client = [app valueForKey:@"client"];
	self.sync = main.sync;
	XCTAssertEqualObjects(self.client.secretKey, replacement);
	XCTAssertFalse(preview.hidden);
	XCTAssertEqualObjects(preview.stringValue, @"abcdcdcd…");
	XCTAssertTrue(field.hidden);
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	[edit performClick:nil];
	field.stringValue = @"discard";
	[main closeEditors];
	XCTAssertEqualObjects(field.stringValue, @"");
	[main close];
}

- (void) testDictationToolbarAndAccess
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	NSMenu* file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
	MBAppDelegate<NSMenuDelegate>* delegate = (MBAppDelegate<NSMenuDelegate>*)file.delegate;
	NSMenuItem* command = [file itemWithTitle:@"Dictate Note…"];
	[delegate menuNeedsUpdate:file];
	XCTAssertTrue(command.hidden);
	XCTAssertFalse([[main.window.toolbar.items valueForKey:@"itemIdentifier"] containsObject:@"DictateNote"]);
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	main.sync = self.sync;
	[delegate setValue:self.client forKey:@"client"];
	NSNotification* activation = [NSNotification notificationWithName:NSApplicationDidBecomeActiveNotification object:NSApp];
	[delegate applicationDidBecomeActive:activation];
	[self.client checkDictationAccess:nil];
	XCTAssertEqualObjects(self.client.path, @"/account/verify");
	[self.client reply:@{ @"username": @"test", @"token": @"test", @"is_using_ai": @NO }];
	[delegate menuNeedsUpdate:file];
	XCTAssertTrue(command.hidden);
	XCTAssertFalse([[main.window.toolbar.items valueForKey:@"itemIdentifier"] containsObject:@"DictateNote"]);
	[main dictateNote:nil];
	XCTAssertNil(main.window.attachedSheet);

	[delegate applicationDidBecomeActive:activation];
	[self.client reply:@{ @"username": @"test", @"token": @"test", @"is_using_ai": @YES }];
	[delegate menuNeedsUpdate:file];
	XCTAssertFalse(command.hidden);
	NSArray* identifiers = [main.window.toolbar.items valueForKey:@"itemIdentifier"];
	NSUInteger index = [identifiers indexOfObject:@"NewNote"];
	XCTAssertEqualObjects(identifiers[index + 1], @"DictateNote");
	NSToolbarItem* mic = main.window.toolbar.items[index + 1];
	XCTAssertNotNil(mic.image);
	XCTAssertEqual(mic.action, @selector(dictateNote:));
	XCTAssertEqual(command.action, mic.action);
	[NSApp sendAction:mic.action to:mic.target from:mic];
	MBAudioNoteController* audio = [[main valueForKey:@"audioNotes"] anyObject];
	XCTAssertEqual(main.window.attachedSheet, audio.window);
	XCTAssertEqualObjects(self.client.path, @"/account/verify");
	[self.client reply:@{ @"username": @"test", @"token": @"test", @"is_using_ai": @NO }];
	[delegate menuNeedsUpdate:file];
	XCTAssertTrue(command.hidden);
	XCTAssertFalse([[main.window.toolbar.items valueForKey:@"itemIdentifier"] containsObject:@"DictateNote"]);
	[delegate setValue:nil forKey:@"client"];
	XCTAssertTrue([[[audio valueForKey:@"statusField"] stringValue] containsString:@"Enable AI"]);
	XCTAssertFalse([[audio valueForKey:@"uploadButton"] isEnabled]);
	[audio cancel:nil];
	XCTAssertEqual([[main valueForKey:@"audioNotes"] count], 0u);
	XCTAssertNil(self.client.completion);
	XCTAssertEqual(self.store.notes.count, 0u);
	[main close];
}

- (void) testDictationRecordingAndTranscription
{
	self.client = [[SyntheticAudioClient alloc] initWithCredentials:@{ @"username": @"test", @"token": @"test", @"key": TestKey(), @"is_using_ai": @YES }];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	NSArray* books = @[@{@"id": @10, @"title": @"Notebook"}, @{@"id": @20, @"title": @"Reading"}];
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	[main selectNotebookID:@20];
	[main dictateNote:nil];
	MBAudioNoteController* audio = [[main valueForKey:@"audioNotes"] anyObject];
	NSButton* save = [audio valueForKey:@"uploadButton"];
	XCTAssertFalse(save.enabled);
	NSURL* file = [self.root URLByAppendingPathComponent:@"test.m4a"];
	[audio setValue:file forKey:@"fileURL"];
	dispatch_queue_t queue = [audio valueForKey:@"captureQueue"];
	dispatch_sync(queue, ^{
		XCTAssertTrue([audio prepareWriter]);
		AudioStreamBasicDescription format = { .mSampleRate = 44100, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4, .mChannelsPerFrame = 1, .mBitsPerChannel = 32 };
		CMAudioFormatDescriptionRef description = NULL;
		XCTAssertEqual(CMAudioFormatDescriptionCreate(NULL, &format, 0, NULL, 0, NULL, NULL, &description), noErr);
		CMBlockBufferRef block = NULL;
		XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(NULL, NULL, 4096 * sizeof(float), NULL, NULL, 0, 4096 * sizeof(float), 0, &block), noErr);
		float samples[4096];
		for (NSUInteger i = 0; i < 4096; i++) {
			samples[i] = 0.5 * sin(i * 2 * M_PI * 440 / 44100);
		}
		CMBlockBufferReplaceDataBytes(samples, block, 0, sizeof(samples));
		CMSampleBufferRef buffer = NULL;
		XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, description, 4096, CMTimeMake(0, 44100), NULL, &buffer), noErr);
		[audio captureOutput:nil didOutputSampleBuffer:buffer fromConnection:nil];
		CFRelease(buffer);
		CFRelease(block);
		CFRelease(description);
	});
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"enabled == YES"] evaluatedWithObject:save handler:nil];
	[self waitForExpectationsWithTimeout:3 handler:nil];
	NSArray* levels = [[audio valueForKey:@"waveformView"] valueForKey:@"levels"];
	XCTAssertEqualWithAccuracy([levels.lastObject floatValue], 0.5, 0.01);
	[save performClick:nil];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"path == '/notes/audio'"] evaluatedWithObject:self.client handler:nil];
	[self waitForExpectationsWithTimeout:5 handler:nil];
	XCTAssertEqualObjects(self.client.method, @"POST");
	NSData* data = self.client.params[@"file"];
	XCTAssertGreaterThan(data.length, 0u);
	NSURLRequest* upload = [self.client requestWithMethod:@"POST" path:self.client.path parameters:self.client.params];
	XCTAssertEqualObjects([upload valueForHTTPHeaderField:@"Authorization"], @"Bearer test");
	XCTAssertTrue([[upload valueForHTTPHeaderField:@"Content-Type"] hasPrefix:@"multipart/form-data; boundary="]);
	XCTAssertNotEqual([upload.HTTPBody rangeOfData:data options:0 range:NSMakeRange(0, upload.HTTPBody.length)].location, NSNotFound);
	[self.client reply:nil];
	XCTAssertTrue(save.enabled);
	[save performClick:nil];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"posts == 2"] evaluatedWithObject:self.client handler:nil];
	[self waitForExpectationsWithTimeout:3 handler:nil];
	XCTAssertEqualObjects(self.client.params[@"file"], data);
	[self.client reply:@{ @"id": @"ours" }];
	XCTAssertTrue(audio.isProcessing);
	XCTAssertEqualObjects([[main valueForKey:@"spinner"] toolTip], @"Transcribing audio…");
	[main selectNotebookID:@10];
	[main newNote:nil];
	MBNote* current = main.editor.note;
	[audio pollForTranscript];
	XCTAssertEqualObjects(self.client.method, @"GET");
	XCTAssertEqualObjects(self.client.path, @"/notes/audio");
	[self.client reply:@{ @"tasks": @[@{@"id": @"other", @"status": @"completed", @"text": @"Ignore"}] }];
	XCTAssertEqual(self.store.notes.count, 1u);
	[audio pollForTranscript];
	[self.client reply:@{ @"tasks": @[@{@"id": @"ours", @"status": @"completed", @"text": @"Recorded words"}] }];
	XCTAssertFalse(audio.isProcessing);
	XCTAssertNil([[main valueForKey:@"spinner"] toolTip]);
	XCTAssertEqual(main.editor.note, current);
	XCTAssertEqualObjects(main.selectedNotebookID, @10);
	XCTAssertEqual(self.store.notes.count, 2u);
	MBNote* saved = self.store.notes.firstObject;
	XCTAssertEqualObjects(saved.notebookID, @20);
	XCTAssertEqualObjects(saved.text, @"Recorded words");
	XCTAssertTrue(saved.isEncrypted);
	XCTAssertFalse(saved.isShared);
	XCTAssertEqualObjects([self.store.folder readFile:saved.filename], saved.text);
	XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:file.path]);
	[[self.sync valueForKey:@"saveTimer"] fire];
	XCTAssertEqualObjects(self.client.path, @"/notes");
	XCTAssertEqualObjects(self.client.params[@"notebook_id"], @20);
	XCTAssertEqualObjects(self.client.params[@"is_encrypted"], @YES);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], saved.text);
	[self.client reply:[self serverNote:@88 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(saved.needsSync);
	[main close];
}

- (void) testDictationTranscriptionErrors
{
	NSArray* responses = @[
		@{ @"tasks": @[@{ @"id": @"ours", @"status": @"failed", @"error": @"Transcription failed" }] },
		@{ @"tasks": @[@{ @"id": @"ours", @"status": @"completed", @"text": @"  \n" }] },
		@{ @"tasks": NSNull.null }
	];
	for (NSDictionary* response in responses) {
		__block NSError* failure;
		MBAudioNoteController* audio = [[MBAudioNoteController alloc] initWithClient:self.client completion:^(NSString* text, NSError* error) {
			XCTAssertNil(text);
			failure = error;
		}];
		[audio setValue:@"ours" forKey:@"audioID"];
		[audio setValue:[NSDate date] forKey:@"pollingStartedAt"];
		[audio pollForTranscript];
		[self.client reply:nil];
		XCTAssertTrue(audio.isProcessing);
		XCTAssertNil(failure);
		[audio pollForTranscript];
		[self.client reply:response];
		XCTAssertFalse(audio.isProcessing);
		XCTAssertNotNil(failure);
	}
}

- (void) testDictationCancellationAndLateResponse
{
	self.client = [[SyntheticAudioClient alloc] initWithCredentials:@{ @"username": @"test", @"token": @"test", @"key": TestKey(), @"is_using_ai": @YES }];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = self.sync;
	[main dictateNote:nil];
	MBAudioNoteController* audio = [[main valueForKey:@"audioNotes"] anyObject];
	NSURL* file = [self.root URLByAppendingPathComponent:@"test.m4a"];
	XCTAssertTrue([[@"audio" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:file atomically:YES]);
	[audio setValue:file forKey:@"fileURL"];
	[audio uploadRecordedFile];
	[self.client reply:@{ @"id": @"task" }];
	[audio pollForTranscript];
	main.sync = nil;
	XCTAssertFalse(audio.isProcessing);
	[self.client reply:@{ @"tasks": @[@{@"id": @"task", @"status": @"completed", @"text": @"Too late"}] }];
	XCTAssertEqual(self.store.notes.count, 0u);
	XCTAssertEqual([[main valueForKey:@"audioNotes"] count], 0u);
	[main close];
}

- (void) testProgressBesideNotebookPicker
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main.window setFrameAutosaveName:@""];
	NSSplitViewController* split = (id)main.window.contentViewController;
	split.splitView.autosaveName = nil;
	[main showWindow:nil];
	NSPopUpButton* popup = [main valueForKey:@"notebookButton"];
	NSProgressIndicator* spinner = [main valueForKey:@"spinner"];
	NSView* controls = main.window.toolbar.items.firstObject.view;
	XCTAssertTrue([spinner isDescendantOf:controls]);
	XCTAssertFalse(spinner.displayedWhenStopped);
	[self startSync];
	main.sync = self.sync;
	XCTAssertEqualObjects(spinner.toolTip, @"Syncing…");
	for (NSNumber* width in @[@210, @380, @440]) {
		[split.splitView setPosition:width.doubleValue ofDividerAtIndex:0];
		[main.window layoutIfNeeded];
		NSView* sidebar = split.splitViewItems.firstObject.viewController.view;
		NSRect list = [main.tableView.enclosingScrollView convertRect:main.tableView.enclosingScrollView.bounds toView:nil];
		NSRect area = [sidebar convertRect:sidebar.bounds toView:nil];
		NSRect button = [popup convertRect:popup.bounds toView:nil];
		NSRect progress = [spinner convertRect:spinner.bounds toView:nil];
		XCTAssertEqualWithAccuracy(NSMinY(list), NSMinY(area), 1);
		XCTAssertFalse(spinner.hiddenOrHasHiddenAncestor);
		XCTAssertGreaterThan(NSMinX(progress), NSMaxX(button));
		XCTAssertLessThan(NSMaxX(progress), NSMaxX(area));
		XCTAssertEqualWithAccuracy(NSMidY(progress), NSMidY(button), 2);
	}
	NSRect before = popup.frame;
	[self.client reply:@{ @"items": @[] }];
	[main.window layoutIfNeeded];
	XCTAssertTrue(NSEqualRects(before, popup.frame));
	[main close];
}

- (void) testNotebookSettings
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main.window setFrameAutosaveName:@""];
	NSSplitViewController* split = (id)main.window.contentViewController;
	split.splitView.autosaveName = nil;
	[main showWindow:nil];
	NSPopUpButton* popup = [main valueForKey:@"notebookButton"];
	XCTAssertTrue([popup isDescendantOf:main.window.toolbar.items.firstObject.view]);
	[popup selectItem:popup.lastItem];
	[popup sendAction:popup.action to:popup.target];
	XCTAssertNil(main.selectedNotebookID);
	NSWindowController* settings = [main valueForKey:@"settings"];
	XCTAssertTrue(settings.window.visible);
	NSButton* add = [settings valueForKey:@"addButton"];
	NSButton* remove = [settings valueForKey:@"deleteButton"];
	XCTAssertFalse(add.enabled);
	[self startSync];
	main.sync = self.sync;
	[self.client reply:@{ @"items": @[] }];
	XCTAssertTrue(add.enabled);
	XCTAssertFalse(remove.enabled);

	[add performClick:nil];
	NSWindow* sheet = settings.window.attachedSheet;
	NSTextField* name = (id)sheet.initialFirstResponder;
	name.stringValue = @"  Books and articles for next year  ";
	[settings.window endSheet:sheet returnCode:NSAlertFirstButtonReturn];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"method == 'POST'"] evaluatedWithObject:self.client handler:nil];
	[self waitForExpectationsWithTimeout:2 handler:nil];
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks");
	XCTAssertNil(self.client.params[@"id"]);
	XCTAssertEqualObjects(self.client.params[@"name"], @"Books and articles for next year");
	XCTAssertEqualObjects(self.client.params[@"color_light"], @"#fef9da");
	XCTAssertFalse(add.enabled);
	[self.client reply:@{ @"id": @20, @"name": self.client.params[@"name"] }];
	NSDictionary* first = @{ @"id": @10, @"title": @"Notebook" };
	NSDictionary* created = @{ @"id": @20, @"title": @"Books and articles for next year" };
	[self.client reply:@{ @"items": @[ first, created ] }];
	[self.client reply:@{ @"items": @[] }];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqualObjects(main.selectedNotebookID, @20);
	XCTAssertTrue(remove.enabled);
	[main.window setContentSize:NSMakeSize(610, 360)];
	[split.splitView setPosition:210 ofDividerAtIndex:0];
	[main.window layoutIfNeeded];
	XCTAssertTrue([main.window.toolbar.visibleItems containsObject:main.window.toolbar.items.firstObject]);
	XCTAssertEqualObjects(popup.titleOfSelectedItem, created[@"title"]);

	NSDictionary* colors = MBNotebook.colorPresets[3];
	[self.sync saveNotebookID:@20 name:@"Library" colors:colors completion:^(NSDictionary* result, NSError* error) {
		XCTAssertNil(error);
	}];
	XCTAssertEqualObjects(self.client.params, (@{ @"name": @"Library", @"id": @20, @"color_light": @"#dae4f9", @"color_dark": @"#4e78c8" }));
	[self.client reply:@{ @"id": @20, @"name": @"Library" }];
	NSDictionary* edited = @{ @"id": @20, @"title": @"Library", @"_microblog": @{ @"colors": colors, @"type": @"reading" } };
	[self.client reply:@{ @"items": @[ first, edited ] }];
	[self.client reply:@{ @"items": @[] }];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqualObjects(popup.titleOfSelectedItem, @"Library");
	XCTAssertEqualObjects(main.selectedNotebookID, @20);
	[remove performClick:nil];
	XCTAssertNotNil(settings.window.attachedSheet);
	[settings.window endSheet:settings.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"attachedSheet == nil"] evaluatedWithObject:settings.window handler:nil];
	[self waitForExpectationsWithTimeout:2 handler:nil];
	XCTAssertNil(self.client.completion);
	[main closeEditors];
	[main close];
	[self openStore:@"test"];
	XCTAssertEqualObjects(self.store.notebooks.lastObject, edited);
}

- (void) testDeleteNotebookDuringEdit
{
	[self startSync];
	NSDictionary* page = @{ @"items": @[] };
	[self.client reply:page];
	[self.sync deleteNotebookID:@10 completion:^(NSDictionary* response, NSError* error) {
		XCTAssertNotNil(error);
	}];
	XCTAssertNil(self.client.completion);
	[self.sync refresh];
	[self.client reply:@{ @"items": @[ @{ @"id": @10, @"title": @"Notebook" }, @{ @"id": @20, @"title": @"Reading" } ] }];
	[self.client reply:page];
	[self.client reply:@{ @"items": @[
		[self serverNote:@7 ciphertext:[MBNote encryptText:@"Original" withKey:TestKey()]],
		[self serverNote:@8 ciphertext:[MBNote encryptText:@"Remove" withKey:TestKey()]]
	] }];
	MBNote* note = self.store.notes.firstObject;
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main selectNotebookID:@20];
	[self.sync deleteNotebookID:@20 completion:^(NSDictionary* response, NSError* error) {
		XCTAssertNil(error);
	}];
	XCTAssertEqualObjects(self.client.method, @"DELETE");
	XCTAssertEqualObjects(self.client.path, @"/notes/notebooks/20");
	[self.store editNote:note text:@"Keep this change"];
	[self.sync pushChanges];
	[self.client reply:@{}];
	[self returnNotebooks];
	[self.client reply:page];
	XCTAssertEqualObjects(main.selectedNotebookID, @10);
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertNil(self.client.params[@"id"]);
	XCTAssertNil(self.client.params[@"notebook_id"]);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], @"Keep this change");
	[self.client reply:[self serverNote:@9 ciphertext:self.client.params[@"text"]]];
	XCTAssertEqualObjects(note.notebookID, @10);
	[main close];
}

- (void) testInvalidAndFailedNotebookChanges
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBResponse failed = ^(NSDictionary* response, NSError* error) {
		XCTAssertNotNil(error);
	};
	[self.sync saveNotebookID:nil name:@"  " colors:nil completion:failed];
	[self.sync saveNotebookID:@99 name:@"Missing" colors:nil completion:failed];
	XCTAssertNil(self.client.completion);
	[self.sync saveNotebookID:@10 name:@"Renamed" colors:nil completion:failed];
	XCTAssertNil(self.client.params[@"color_light"]);
	[self.sync saveNotebookID:nil name:@"Busy" colors:nil completion:failed];
	[self.client reply:nil];
	XCTAssertNotNil(self.sync.error);
	XCTAssertEqualObjects(self.store.notebooks.firstObject[@"title"], @"Notebook");
	[self.sync saveNotebookID:nil name:@"Wait for refresh" colors:nil completion:failed];
	XCTAssertNil(self.client.completion);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertNil(self.sync.error);
	XCTAssertTrue(self.sync.ready);
}

- (void) testNotebookColorOnlyAndPlan
{
	self.client = [[StubClient alloc] initWithCredentials:@{ @"username": @"test", @"key": TestKey(), @"token": @"test", @"plan": @"one" }];
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertFalse(self.sync.canCreateNotebook);
	[self.sync saveNotebookID:nil name:@"Extra" colors:nil completion:^(NSDictionary* response, NSError* error) {
		XCTAssertNotNil(error);
	}];
	XCTAssertNil(self.client.completion);
	[self.sync saveNotebookID:@10 name:nil colors:MBNotebook.colorPresets[2] completion:^(NSDictionary* response, NSError* error) {
		XCTAssertNil(error);
	}];
	XCTAssertEqualObjects(self.client.params, (@{ @"id": @10, @"color_light": @"#e6f4eb", @"color_dark": @"#3e7a70" }));
	[self.client reply:@{ @"id": @10, @"name": @"Notebook" }];
	[self returnNotebooks];
	[self.client reply:@{ @"items": @[] }];
	XCTAssertTrue(self.sync.ready);
}

- (void) testNotebookMenuColors
{
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	NSPopUpButton* popup = [main valueForKey:@"notebookButton"];
	NSDictionary* colors = @{ @"light": @"#f00", @"dark": @"#00ff00ff" };
	NSDictionary* book = @{ @"id": @10, @"title": @"Reading", @"_microblog": @{ @"colors": colors } };
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:@[book]]);
	[popup.menu update];
	XCTAssertTrue([popup itemWithTitle:@"Reading"].enabled);
	XCTAssertEqualObjects([popup itemWithTitle:@"Reading"].representedObject, @10);
	[main selectNotebookID:@10];
	NSImage* swatch = popup.selectedItem.image;
	XCTAssertNotNil(swatch);
	XCTAssertFalse(swatch.isTemplate);
	XCTAssertEqualObjects([main.viewMenu itemWithTitle:@"Reading"].image, swatch);
	XCTAssertNil([main.viewMenu itemWithTitle:@"All Notes"]);
	XCTAssertNil([popup itemWithTitle:@"All Notes"]);
	for (NSString* appearance in @[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]) {
		NSBitmapImageRep* bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:16 pixelsHigh:16
			bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
		[NSGraphicsContext saveGraphicsState];
		NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
		[[NSAppearance appearanceNamed:appearance] performAsCurrentDrawingAppearance:^{
			[swatch drawInRect:NSMakeRect(0, 0, 16, 16)];
		}];
		[NSGraphicsContext restoreGraphicsState];
		NSColor* center = [bitmap colorAtX:8 y:8];
		XCTAssertGreaterThan([appearance isEqual:NSAppearanceNameAqua] ? center.redComponent : center.greenComponent, 0.9);
		XCTAssertEqualObjects([bitmap colorAtX:4 y:8], center);
		XCTAssertEqual([bitmap colorAtX:0 y:8].alphaComponent, 0);
	}
	[main close];
}

- (void) testSparkleUpdateMenuAndFeed
{
	NSMenu* app = [NSApp.mainMenu itemWithTitle:@"Strata"].submenu;
	NSMenuItem* updates = [app itemWithTitle:@"Check for Updates…"];
	XCTAssertEqual([app indexOfItem:updates], [app indexOfItemWithTitle:@"About Strata"] + 1);
	XCTAssertEqual(updates.action, NSSelectorFromString(@"checkForUpdates:"));
	XCTAssertTrue([updates.target isKindOfClass:NSClassFromString(@"SPUStandardUpdaterController")]);
	XCTAssertTrue([updates.target respondsToSelector:updates.action]);
	NSDictionary* info = NSBundle.mainBundle.infoDictionary;
	XCTAssertEqualObjects(info[@"SUFeedURL"], @"https://s3.amazonaws.com/micro.blog/mac/strata.xml");
	XCTAssertEqualObjects(info[@"SUEnableInstallerLauncherService"], @YES);
	NSData* key = [[NSData alloc] initWithBase64EncodedString:info[@"SUPublicEDKey"] options:0];
	XCTAssertEqual(key.length, 32u);
}

- (void) testFileMenuAccountCommands
{
	NSMenu* file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
	MBAppDelegate<NSMenuDelegate>* delegate = (MBAppDelegate<NSMenuDelegate>*)file.delegate;
	NSMenuItem* signIn = [file itemWithTitle:@"Sign in to Micro.blog…"];
	NSMenuItem* signOut = [file itemWithTitle:@"Sign Out"];
	[delegate menuNeedsUpdate:file];
	XCTAssertFalse(signIn.hidden);
	XCTAssertTrue(signOut.hidden);
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	main.sync = [[MBNotesSync alloc] initWithStore:self.store client:self.client];
	[delegate setValue:main forKey:@"main"];
	[delegate setValue:self.client forKey:@"client"];
	[delegate menuNeedsUpdate:file];
	XCTAssertTrue(signIn.hidden);
	XCTAssertFalse(signOut.hidden);
	[main.sync setValue:[NSError errorWithDomain:@"Micro.blog" code:401 userInfo:nil] forKey:@"error"];
	[delegate menuNeedsUpdate:file];
	XCTAssertFalse(signIn.hidden);
	XCTAssertEqualObjects(signIn.title, @"Sign in to Micro.blog…");
	[delegate setValue:nil forKey:@"client"];
	[delegate setValue:nil forKey:@"main"];
	[delegate menuNeedsUpdate:file];
	[main close];
}

- (void) testFileMenuAndNotebookShortcuts
{
	NSArray* titles = [NSApp.mainMenu.itemArray valueForKey:@"title"];
	XCTAssertEqualObjects([titles subarrayWithRange:NSMakeRange(1, 5)], (@[ @"File", @"Edit", @"View", @"Note", @"Format" ]));
	XCTAssertFalse([titles containsObject:@"Account"]);
	NSMenu* file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
	for (NSString* title in @[ @"Sign in to Micro.blog…", @"Refresh", @"Sign Out" ]) {
		XCTAssertNotNil([file itemWithTitle:title]);
	}
	XCTAssertTrue([file itemAtIndex:[file indexOfItemWithTitle:@"Save"] + 1].isSeparatorItem);
	for (NSString* title in @[ @"Notebooks", @"Show Notes Folder", @"Export Note…", @"Export Notebook…", @"Sign In Again…", @"Update Secret Key…", @"Notes Settings on Micro.blog…" ]) {
		XCTAssertNil([file itemWithTitle:title]);
	}
	XCTAssertNil([file itemWithTitle:@"Sync Now"]);
	XCTAssertEqualObjects([file itemWithTitle:@"Refresh"].keyEquivalent, @"R");
	XCTAssertNil([NSApp.windowsMenu itemWithTitle:@"Show Notes"]);
	NSMenuItem* notes = [NSApp.windowsMenu itemWithTitle:@"Notes"];
	XCTAssertEqualObjects(notes.keyEquivalent, @"O");

	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	NSMenuItem* view = [NSApp.mainMenu itemWithTitle:@"View"];
	NSMenu* original = view.submenu;
	view.submenu = main.viewMenu;
	NSMutableArray* books = [NSMutableArray array];
	for (NSInteger i = 1; i <= 10; i++) {
		[books addObject:@{ @"id": @(i * 10), @"title": [NSString stringWithFormat:@"Book %ld", (long)i] }];
	}
	XCTAssertTrue([self.store mergeNotes:@[] notebooks:books]);
	NSMenu* menu = view.submenu;
	XCTAssertEqualObjects([menu itemAtIndex:0].title, @"Book 1");
	XCTAssertEqualObjects([menu itemAtIndex:0].keyEquivalent, @"1");
	XCTAssertEqualObjects([menu itemAtIndex:8].keyEquivalent, @"9");
	XCTAssertEqualObjects([menu itemAtIndex:9].keyEquivalent, @"");
	XCTAssertFalse([[menu.itemArray valueForKey:@"keyEquivalent"] containsObject:@"0"]);
	XCTAssertNil([menu itemWithTitle:@"Manage Notebooks…"]);
	XCTAssertTrue([menu itemAtIndex:10].isSeparatorItem);
	XCTAssertEqualObjects(menu.itemArray.lastObject.title, @"Preview");
	[menu update];
	XCTAssertFalse(menu.itemArray.lastObject.enabled);
	NSEvent* shortcut = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand
		timestamp:0 windowNumber:0 context:nil characters:@"2" charactersIgnoringModifiers:@"2" isARepeat:NO keyCode:19];
	XCTAssertTrue([NSApp.mainMenu performKeyEquivalent:shortcut]);
	XCTAssertEqualObjects(main.selectedNotebookID, @20);
	XCTAssertEqual([menu itemAtIndex:1].state, NSControlStateValueOn);
	XCTAssertEqualObjects([[main valueForKey:@"notebookButton"] titleOfSelectedItem], @"Book 2");
	XCTAssertTrue(([self.store mergeNotes:@[] notebooks:@[ @{ @"id": @20, @"title": @"Renamed" } ]]));
	XCTAssertEqualObjects([menu itemAtIndex:0].title, @"Renamed");
	XCTAssertEqualObjects([menu itemAtIndex:0].keyEquivalent, @"1");
	XCTAssertEqual([menu itemAtIndex:0].state, NSControlStateValueOn);
	[menu performActionForItemAtIndex:0];
	XCTAssertEqualObjects(main.selectedNotebookID, @20);
	view.submenu = original;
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
	[popup selectItemAtIndex:1];
	[popup sendAction:popup.action to:popup.target];
	XCTAssertEqual(main.tableView.numberOfRows, 0);
	XCTAssertNil(main.editor.note);
	[main newNote:nil];
	XCTAssertEqualObjects(main.editor.note.notebookID, @20);
	[self.store editNote:main.editor.note text:@"Reading list"];
	[popup selectItemAtIndex:0];
	[popup sendAction:popup.action to:popup.target];
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	XCTAssertEqual(main.editor.note, note);

	NSSearchToolbarItem* search = [main valueForKey:@"searchItem"];
	search.searchField.stringValue = @"reading";
	[search.searchField sendAction:search.searchField.action to:search.searchField.target];
	XCTAssertEqual(main.tableView.numberOfRows, 0);
	[main.viewMenu performActionForItemAtIndex:1];
	XCTAssertEqualObjects(search.searchField.stringValue, @"reading");
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
	XCTAssertEqualObjects(main.editor.note.text, @"Reading list");
	XCTAssertEqualObjects([self highlightedStringsIn:main.editor.textView], (@[@"Reading"]));
	[main openRow:nil];
	NSWindowController* window = [main valueForKey:@"windows"][main.editor.note.localID];
	MBEditorController* other = (id)window.contentViewController;
	XCTAssertEqualObjects([self highlightedStringsIn:other.textView], (@[@"Reading"]));
	[main.viewMenu performActionForItemAtIndex:0];
	XCTAssertEqual(main.tableView.numberOfRows, 0);
	XCTAssertNil(main.editor.note);
	XCTAssertEqual([self highlightedStringsIn:other.textView].count, 0u);
	[main closeEditors];
	[main close];
}

- (void) testSearchSeparatesLocalDraftsFromImportedNotebooks
{
	MBNote* draft = [self.store newNoteInNotebook:nil];
	[self.store editNote:draft text:@"Weekend draft"];
	NSURL* folder = [self.root URLByAppendingPathComponent:@"Travel" isDirectory:YES];
	XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
	XCTAssertTrue([@"Weekend trip" writeToURL:[folder URLByAppendingPathComponent:@"trip.md"] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	MBNoteImport* source = [[MBNoteImport alloc] initWithURL:folder error:NULL];
	MBNote* imported = [self.store importNotes:source notebookID:nil error:NULL];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	XCTAssertEqual(main.editor.note, draft);
	NSSearchToolbarItem* search = [main valueForKey:@"searchItem"];
	search.searchField.stringValue = @"weekend";
	[search.searchField sendAction:search.searchField.action to:search.searchField.target];
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	[main selectNotebookID:imported.notebookID];
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
	XCTAssertEqual(main.editor.note, imported);
	[main.viewMenu performActionForItemAtIndex:0];
	XCTAssertEqual(main.tableView.numberOfRows, 1);
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
	XCTAssertEqual(main.editor.note, draft);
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

- (void) saveExternalText:(NSString *)text forNote:(MBNote *)note
{
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:note.filename];
	XCTAssertTrue([text writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	// The folder watcher ignores writes from the app process, including XCTest.
	[self.store importFiles:[NSSet setWithObject:note.filename]];
}

- (void) testRemoteDeletionDuringExternalSaveKeepsPrivateCopy
{
	[self startSync];
	[self.client reply:@{ @"items": @[[self sharedNote:@35 text:@"Original"]] }];
	MBNote* note = self.store.notes.firstObject;
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:note.filename];
	[self.sync refresh];
	[self returnNotebooks];
	// The editor saves while we wait for the server, before a watcher event.
	XCTAssertTrue([@"Unsynced local edit" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	[self.client reply:@{ @"items": @[] }];
	XCTAssertEqual(self.store.notes.count, 1);
	XCTAssertEqualObjects(note.text, @"Unsynced local edit");
	XCTAssertEqualObjects([self.store.folder readFile:note.filename], note.text);
	XCTAssertNil(note.noteID);
	XCTAssertFalse(note.isShared);
	XCTAssertTrue(note.isEncrypted);
	XCTAssertTrue(note.needsSync);
	[self openStore:@"test"];
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"Unsynced local edit");
}

- (void) testLastMinuteExternalEditGoesToConflicts
{
	MBNote* note = [self.store newNoteInNotebook:nil text:@"First"];
	XCTAssertTrue([self.store flush]);
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:note.filename];
	XCTAssertTrue([@"External" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	[self.store forgetNote:note];
	NSURL* conflicts = [self.store.folder.url URLByAppendingPathComponent:@"Conflicts"];
	NSArray* copies = [NSFileManager.defaultManager contentsOfDirectoryAtURL:conflicts includingPropertiesForKeys:nil options:0 error:NULL];
	XCTAssertEqual(copies.count, 1);
	XCTAssertEqualObjects([NSString stringWithContentsOfURL:copies.firstObject encoding:NSUTF8StringEncoding error:NULL], @"External");
}

- (void) testManualRefreshReadsMissedFileEvents
{
	[self startSync];
	NSDictionary* page = @{ @"items": @[[self serverNote:@38 ciphertext:[MBNote encryptText:@"First" withKey:TestKey()]]] };
	[self.client reply:page];
	MBNote* note = self.store.notes.firstObject;
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:note.filename];
	XCTAssertTrue([@"Last" writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	[self.sync refresh];
	[self returnNotebooks];
	[self.client reply:page];
	XCTAssertEqualObjects(note.text, @"Last");
	XCTAssertEqualObjects(self.client.params[@"id"], @38);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], @"Last");
	[self.client reply:[self serverNote:@38 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(note.needsSync);
}

- (void) testEditedNoteResortsBelowPinsWithoutLosingSelection
{
	MBNote* older = [self.store newNoteInNotebook:nil text:@"Older"];
	older.updatedAt = [NSDate dateWithTimeIntervalSinceNow:-10];
	MBNote* newer = [self.store newNoteInNotebook:nil text:@"Newer"];
	MBNote* pin = [self.store newNoteInNotebook:nil text:@"Pin"];
	[self.store setPinned:YES forNote:pin];
	MBNotesController* main = [[MBNotesController alloc] initWithStore:self.store];
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
	XCTAssertEqual(main.editor.note, older);
	[main.editor.textView insertText:@"!" replacementRange:NSMakeRange(5, 0)];
	XCTAssertEqualObjects([main valueForKey:@"currentNotes"], (@[pin, older, newer]));
	XCTAssertEqual(main.editor.note, older);
	XCTAssertEqual(main.tableView.selectedRow, 1);
	XCTAssertEqual(main.editor.textView.selectedRange.location, 6);
	XCTAssertTrue(main.editor.textView.undoManager.canUndo);
	NSSearchField* field = [[main valueForKey:@"searchItem"] searchField];
	field.stringValue = @"er";
	[field sendAction:field.action to:field.target];
	[main.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
	XCTAssertEqual(main.editor.note, newer);
	[main.editor.textView insertText:@"est" replacementRange:NSMakeRange(3, 2)];
	XCTAssertEqual(main.editor.note, newer);
	XCTAssertEqualObjects(newer.text, @"Newest");
	XCTAssertEqual(main.tableView.selectedRow, 0);
	[main close];
}

- (void) testExternalFileWatcherQueuesUpload
{
	[self startSync];
	NSDictionary* remote = [self serverNote:@31 ciphertext:[MBNote encryptText:@"Title" withKey:TestKey()]];
	[self.client reply:@{ @"items": @[remote] }];
	MBNote* note = self.store.notes.firstObject;
	NSURL* file = [self.store.folder.url URLByAppendingPathComponent:note.filename];
	NSURL* source = [self.root URLByAppendingPathComponent:@"Editor.txt"];
	NSString* text = @"Title\nEdited outside Strata";
	XCTAssertTrue([text writeToURL:source atomically:YES encoding:NSUTF8StringEncoding error:NULL]);

	// Write from a separate process so the real FSEvents watcher handles the save.
	NSError* error = nil;
	NSTask* writer = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/bin/cp"]
		arguments:@[source.path, file.path] error:&error terminationHandler:nil];
	XCTAssertNotNil(writer, @"%@", error);
	[writer waitUntilExit];
	XCTAssertEqual(writer.terminationStatus, 0);
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"posts == 1"] evaluatedWithObject:self.client handler:nil];
	[self waitForExpectationsWithTimeout:7 handler:nil];
	XCTAssertEqualObjects(note.text, text);
	XCTAssertEqualObjects(self.client.params[@"id"], @31);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], text);
	if (self.client.completion) {
		[self.client reply:[self serverNote:@31 ciphertext:self.client.params[@"text"]]];
	}
	XCTAssertFalse(note.needsSync);
}

- (void) testExternalEditsUploadAfterLastSave
{
	[self startSync];
	NSDictionary* page = @{ @"items": @[ [self serverNote:@12 ciphertext:[MBNote encryptText:@"Synced" withKey:TestKey()]] ] };
	[self.client reply:page];
	MBNote* note = self.store.notes.firstObject;
	[self saveExternalText:@"First edit" forNote:note];
	NSTimer* first = [self.sync valueForKey:@"saveTimer"];
	XCTAssertTrue(first.valid);
	[self saveExternalText:@"From another app" forNote:note];
	XCTAssertFalse(first.valid);
	XCTAssertTrue(note.needsSync);
	XCTAssertFalse(note.hasExternalEdit);
	[self.sync refreshAutomatically];
	[self returnNotebooks];
	[self.client reply:page];
	XCTAssertEqual(self.client.posts, 0);
	XCTAssertEqualObjects(note.text, @"From another app");
	[self expectationForPredicate:[NSPredicate predicateWithFormat:@"posts == 1"] evaluatedWithObject:self.client handler:nil];
	[self waitForExpectationsWithTimeout:5 handler:nil];
	XCTAssertEqualObjects(self.client.params[@"id"], @12);
	XCTAssertEqualObjects(self.client.params[@"is_encrypted"], @YES);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], note.text);
	[self.client reply:[self serverNote:@12 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(note.needsSync);
	[self openStore:@"test"];
	XCTAssertEqualObjects([self.store.notes.firstObject text], @"From another app");
	XCTAssertFalse([self.store.notes.firstObject needsSync]);
}

- (void) testExternalEditDuringFirstUpload
{
	[self startSync];
	[self.client reply:@{ @"items": @[] }];
	MBNote* note = [self.store newNoteInNotebook:@10 text:@"First"];
	XCTAssertTrue([self.store flush]);
	[self.sync pushChanges];
	NSDictionary* saved = [self serverNote:@72 ciphertext:self.client.params[@"text"]];
	[self saveExternalText:@"Later" forNote:note];
	[self.client reply:saved];
	XCTAssertEqualObjects(note.noteID, @72);
	XCTAssertEqualObjects(note.text, @"Later");
	XCTAssertTrue(note.needsSync);
	XCTAssertEqual(self.client.posts, 1);
	[[self.sync valueForKey:@"saveTimer"] fire];
	XCTAssertEqualObjects(self.client.params[@"id"], @72);
	XCTAssertEqualObjects([MBNote decryptText:self.client.params[@"text"] withKey:TestKey()], @"Later");
	[self.client reply:[self serverNote:@72 ciphertext:self.client.params[@"text"]]];
	XCTAssertFalse(note.needsSync);
	XCTAssertEqual(self.store.notes.count, 1);
}

- (void) testExternalEditAndMoveSurviveRestart
{
	NSDictionary* remote = [self sharedNote:@37 text:@"Original"];
	[self startSyncWithTwoNotebooks:@[remote]];
	MBNote* note = self.store.notes.firstObject;
	[self saveExternalText:@"Revised" forNote:note];
	[self.store moveNote:note toNotebookID:@20];
	[self startSyncWithTwoNotebooks:@[remote]];
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertEqualObjects(self.client.params, (@{ @"id": @37, @"notebook_id": @20, @"text": @"Revised", @"is_encrypted": @NO }));
	[self.client reply:[self sharedNote:@37 text:@"Revised"]];
	MBNote* saved = self.store.notes.firstObject;
	XCTAssertEqualObjects(saved.localID, note.localID);
	XCTAssertEqualObjects(saved.sharedLink, note.sharedLink);
	XCTAssertFalse(saved.needsSync);
	XCTAssertFalse(saved.hasPendingMove);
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
	XCTAssertFalse([[main.window.toolbar.items valueForKey:@"itemIdentifier"] containsObject:@"Account"]);
	[other.textView insertText:@" + during" replacementRange:NSMakeRange(6, 0)];
	[self.client reply:@{ @"items": @[ [self serverNote:@5 ciphertext:[MBNote encryptText:@"Other" withKey:TestKey()]] ] }];
	XCTAssertEqual(main.tableView.numberOfRows, 2);
	XCTAssertEqual(main.editor.note, note);
	XCTAssertEqualObjects(main.editor.textView.string, @"Before + during");
	XCTAssertEqual(self.client.posts, 0);
	[[self.sync valueForKey:@"saveTimer"] fire];
	[self.client reply:[self serverNote:@6 ciphertext:self.client.params[@"text"]]];
	XCTAssertEqualObjects(other.note.noteID, @6);
	XCTAssertEqual(self.client.posts, 1);
	XCTAssertEqual(other.note, main.editor.note);
	[main closeEditors];
	[main close];
}

@end
