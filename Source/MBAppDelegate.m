#import "MBAppDelegate.h"
#import "MBNotesController.h"
#import "MBLogsController.h"
#import "MBSignIn.h"
#import "MBNotesKeyPanel.h"
#import "MBNoteExport.h"
#import "NSMenuItem+RSCore.h"
#import <AuthenticationServices/AuthenticationServices.h>
#import <Sparkle/Sparkle.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface MBAppDelegate () <ASWebAuthenticationPresentationContextProviding, NSOpenSavePanelDelegate, NSMenuDelegate>
@property (strong) MBNotesController* main;
@property (strong) MBLogsController* logs;
@property (strong) SPUStandardUpdaterController* updaterController;
@property (strong) NSMenu* noteMenu;
@property (strong) NSMenuItem* duplicateNoteItem;
@property (strong) NSMenuItem* dictateNoteItem;
@property (strong) NSMenuItem* signInItem;
@property (strong) NSMenuItem* signOutItem;
@property (strong) MBClient* client;
@property (strong) MBClient* pendingClient;
@property (strong) NSURL* root;
@property (strong) ASWebAuthenticationSession* authSession;
@property (assign) BOOL signingIn;
@property (copy) NSArray<NSURL*>* launchFiles;
@property (strong) NSTimer* terminationTimer;
@end

@implementation MBAppDelegate

- (void) applicationDidFinishLaunching:(NSNotification *)notification
{
	if (![NSUserDefaults.standardUserDefaults boolForKey:@"ShowMenuIcons"]) {
		[NSMenuItem rs_disableIcons];
	}
	BOOL testing = NSClassFromString(@"XCTestCase") != nil;
	self.updaterController = [[SPUStandardUpdaterController alloc] initWithStartingUpdater:!testing updaterDelegate:nil userDriverDelegate:nil];
	[self setupMenus];
	if (testing) {
		return;
	}
	NSURL* support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
	self.root = [support URLByAppendingPathComponent:@"Strata" isDirectory:YES];
	NSDictionary* credentials = [MBClient savedCredentials];
	if (credentials[@"username"] && credentials[@"token"] && [MBNote cleanKey:credentials[@"key"]]) {
		self.client = [[MBClient alloc] initWithCredentials:credentials];
	}
	[self openMainWindow];
	[self.client checkDictationAccess:nil];
	if (self.launchFiles.count) {
		[self application:NSApp openURLs:self.launchFiles];
		self.launchFiles = nil;
	}
}

- (void) openMainWindow
{
	NSError* error = nil;
	MBNotesStore* store = [[MBNotesStore alloc] initWithRoot:self.root username:self.client.username error:&error];
	if (!store) {
		[NSApp presentError:error];
		[NSApp terminate:nil];
		return;
	}
	self.main = [[MBNotesController alloc] initWithStore:store];
	self.logs.log = store.log;
	self.duplicateNoteItem.target = self.main;
	[self.main configureNoteMenu:self.noteMenu];
	[NSApp.mainMenu itemWithTitle:@"View"].submenu = self.main.viewMenu;
	[self.main showWindow:nil];
	[self.main restoreSession];
	if (self.client) {
		[self startSync];
	}
}

- (void) startSync
{
	[self.main.sync stop];
	self.main.sync = [[MBNotesSync alloc] initWithStore:self.main.store client:self.client];
	[self.main.sync start];
	[self.client reportStats];
}

- (void) applicationDidBecomeActive:(NSNotification *)notification
{
	[self.client reportStats];
	[self.client checkDictationAccess:nil];
	[self.main.sync refreshAutomatically];
}

- (void) applicationDidResignActive:(NSNotification *)notification
{
	if (!self.terminationTimer) {
		[self.main saveSession];
		[self.main.store flush];
		[self.main.sync pushPendingChangesWithCompletion:nil];
	}
}

- (BOOL) applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)hasVisibleWindows
{
	[self.main showWindow:nil];
	return YES;
}

- (NSApplicationTerminateReply) applicationShouldTerminate:(NSApplication *)sender
{
	if (self.terminationTimer) {
		return NSTerminateLater;
	}
	[self.main saveSession];
	if (self.main && ![self.main.store flush]) {
		[NSApp presentError:self.main.store.saveError];
		return NSTerminateCancel;
	}
	__weak typeof(self) weak_self = self;
	BOOL waiting = [self.main.sync pushPendingChangesWithCompletion:^{
		[weak_self finishTermination:sender];
	}];
	if (waiting) {
		// Keep AppKit responsive and leave unconfirmed changes on disk if offline.
		self.terminationTimer = [NSTimer timerWithTimeInterval:5 repeats:NO block:^(NSTimer* timer) {
			[weak_self finishTermination:sender];
		}];
		[NSRunLoop.mainRunLoop addTimer:self.terminationTimer forMode:NSRunLoopCommonModes];
		return NSTerminateLater;
	}
	[self.main.sync stop];
	return NSTerminateNow;
}

- (void) finishTermination:(NSApplication *)sender
{
	if (!self.terminationTimer) {
		return;
	}
	[self.terminationTimer invalidate];
	self.terminationTimer = nil;
	if (![self.main.store flush]) {
		[sender replyToApplicationShouldTerminate:NO];
		[NSApp presentError:self.main.store.saveError];
		return;
	}
	[self.main.sync stop];
	[sender replyToApplicationShouldTerminate:YES];
}

- (NSMenu *) addMenu:(NSString *)title
{
	NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""];
	item.submenu = [[NSMenu alloc] initWithTitle:title];
	[NSApp.mainMenu addItem:item];
	return item.submenu;
}

- (void) setupMenus
{
	NSApp.mainMenu = [[NSMenu alloc] init];
	NSMenu* app = [self addMenu:@"Strata"];
	[app addItemWithTitle:@"About Strata" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
	[app addItemWithTitle:@"Check for Updates…" action:@selector(checkForUpdates:) keyEquivalent:@""].target = self.updaterController;
	[app addItem:NSMenuItem.separatorItem];
	[app addItemWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","].target = self;
	[app addItem:NSMenuItem.separatorItem];
	[app addItemWithTitle:@"Hide Strata" action:@selector(hide:) keyEquivalent:@"h"];
	[app addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
	[app addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
	[app addItem:NSMenuItem.separatorItem];
	[app addItemWithTitle:@"Quit Strata" action:@selector(terminate:) keyEquivalent:@"q"];

	NSMenu* file = [self addMenu:@"File"];
	file.delegate = self;
	[file addItemWithTitle:@"New Note" action:@selector(newNote:) keyEquivalent:@"n"].target = self;
	self.dictateNoteItem = [file addItemWithTitle:@"Dictate Note…" action:@selector(dictateNote:) keyEquivalent:@""];
	self.dictateNoteItem.target = self;
	self.dictateNoteItem.hidden = YES;
	[file addItemWithTitle:@"Open…" action:@selector(openFiles:) keyEquivalent:@"o"].target = self;
	[file addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
	[file addItemWithTitle:@"Save" action:@selector(saveNotes:) keyEquivalent:@"s"].target = self;
	[file addItem:NSMenuItem.separatorItem];
	NSMenu* exportMenu = [[NSMenu alloc] initWithTitle:@"Export"];
	[file addItemWithTitle:exportMenu.title action:NULL keyEquivalent:@""].submenu = exportMenu;
	[exportMenu addItemWithTitle:@"Notebook…" action:@selector(exportNotebook:) keyEquivalent:@""].target = self;
	[exportMenu addItemWithTitle:@"Note…" action:@selector(exportNote:) keyEquivalent:@""].target = self;
	[file addItem:NSMenuItem.separatorItem];
	[file addItemWithTitle:@"Refresh" action:@selector(refresh:) keyEquivalent:@"R"].target = self;
	self.duplicateNoteItem = [file addItemWithTitle:@"Duplicate Note" action:@selector(duplicateNote:) keyEquivalent:@"d"];
	// AppKit matches the Mac Delete key to the backspace menu equivalent.
	NSMenuItem* deleteNote = [file addItemWithTitle:@"Delete Note" action:@selector(deleteNote:) keyEquivalent:@"\b"];
	deleteNote.target = self;
	deleteNote.keyEquivalentModifierMask = NSEventModifierFlagCommand;

	[file addItem:NSMenuItem.separatorItem];
	self.signInItem = [file addItemWithTitle:@"Sign in to Micro.blog…" action:@selector(signIn:) keyEquivalent:@""];
	self.signInItem.target = self;
	self.signOutItem = [file addItemWithTitle:@"Sign Out" action:@selector(signOut:) keyEquivalent:@""];
	self.signOutItem.target = self;

	NSMenu* edit = [self addMenu:@"Edit"];
	[edit addItemWithTitle:@"Undo" action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"];
	[edit addItemWithTitle:@"Redo" action:NSSelectorFromString(@"redo:") keyEquivalent:@"Z"];
	[edit addItem:NSMenuItem.separatorItem];
	[edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
	[edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
	[edit addItemWithTitle:@"Copy HTML" action:@selector(copyHTML:) keyEquivalent:@""];
	[edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
	[edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
	[edit addItem:NSMenuItem.separatorItem];
	[edit addItemWithTitle:@"Search" action:@selector(focusSearch:) keyEquivalent:@"f"].target = self;
	[edit addItemWithTitle:@"Find Next" action:@selector(findNextMatch:) keyEquivalent:@"g"].target = self;
	[edit addItemWithTitle:@"Find Previous" action:@selector(findPreviousMatch:) keyEquivalent:@"G"].target = self;

	[self addMenu:@"View"];
	self.noteMenu = [self addMenu:@"Note"];

	NSMenu* format = [self addMenu:@"Format"];
	[format addItemWithTitle:@"Bold" action:@selector(applyFormatBold:) keyEquivalent:@"b"];
	[format addItemWithTitle:@"Italic" action:@selector(applyFormatItalic:) keyEquivalent:@"i"];
	[format addItemWithTitle:@"Link" action:@selector(applyFormatLink:) keyEquivalent:@"k"];

	NSMenu* window = [self addMenu:@"Window"];
	[window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
	[window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
	[window addItem:NSMenuItem.separatorItem];
	[window addItemWithTitle:@"Notes" action:@selector(showMain:) keyEquivalent:@"O"].target = self;
	[window addItemWithTitle:@"Logs" action:@selector(showLogs:) keyEquivalent:@"L"].target = self;
	NSApp.windowsMenu = window;
}

- (void) menuNeedsUpdate:(NSMenu *)menu
{
	BOOL hasAccount = self.client || self.pendingClient;
	NSError* error = self.main.sync.error;
	BOOL expired = [error.domain isEqual:@"Micro.blog"] && error.code == 401;
	self.signInItem.hidden = hasAccount && !expired;
	self.signOutItem.hidden = !hasAccount;
	self.dictateNoteItem.hidden = !self.client.usingAI;
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(findNextMatch:) || item.action == @selector(findPreviousMatch:)) {
		MBEditorController* editor = self.activeEditor;
		return editor.hasSearchMatches && !editor.view.window.attachedSheet;
	}
	if (item.action == @selector(openFiles:) || item.action == @selector(dictateNote:)) {
		return !self.main.window.attachedSheet;
	}
	if (item.action == @selector(exportNote:) || item.action == @selector(exportNotebook:)) {
		MBEditorController* editor = self.activeEditor;
		return editor && !NSApp.keyWindow.attachedSheet &&
			(item.action == @selector(exportNotebook:) || (editor.note && !editor.note.isDeleted));
	}
	if (item.action == @selector(deleteNote:)) {
		return [NSApp.keyWindow.contentViewController isKindOfClass:MBEditorController.class] ||
			(NSApp.keyWindow == self.main.window && self.main.editor.note != nil);
	}
	if (item.action == @selector(signOut:)) {
		return (self.client || self.pendingClient) && !self.signingIn && !self.main.window.attachedSheet;
	}
	if (item.action == @selector(refresh:)) {
		return self.main != nil && !self.signingIn;
	}
	if (item.action == @selector(signIn:)) {
		return !self.signingIn && !self.main.window.attachedSheet;
	}
	return YES;
}

- (void) showMain:(id)sender
{
	[self.main showWindow:nil];
}

- (void) showLogs:(id)sender
{
	if (!self.logs) {
		self.logs = [MBLogsController new];
		self.logs.log = self.main.store.log;
	}
	[self.logs showWindow:sender];
}

- (void) showSettings:(id)sender
{
	[self.main showSettings:sender];
}

- (void) newNote:(id)sender
{
	[self.main newNote:sender];
}

- (void) dictateNote:(id)sender
{
	[self.main dictateNote:sender];
}

- (BOOL) panel:(id)sender shouldEnableURL:(NSURL *)url
{
	return url.hasDirectoryPath || [MBNoteImport supportsFile:url];
}

- (MBEditorController *) activeEditor
{
	NSWindow* window = NSApp.keyWindow ?: self.main.window;
	if (window == self.main.window) {
		return self.main.editor;
	}
	return [window.contentViewController isKindOfClass:MBEditorController.class] ? (id)window.contentViewController : nil;
}

- (void) exportNote:(id)sender
{
	[self presentExport:[[MBNoteExport alloc] initWithNote:self.activeEditor.note]];
}

- (void) exportNotebook:(id)sender
{
	MBEditorController* editor = self.activeEditor;
	NSNumber* notebookID = editor == self.main.editor ? self.main.selectedNotebookID : editor.note.notebookID;
	[self presentExport:[[MBNoteExport alloc] initWithNotebookID:notebookID store:self.main.store]];
}

- (void) presentExport:(MBNoteExport *)export
{
	NSWindow* parent = NSApp.keyWindow ?: self.main.window;
	if (!export || !parent || parent.attachedSheet) {
		return;
	}
	NSSavePanel* panel;
	if (export.isNotebook) {
		NSOpenPanel* folder = [NSOpenPanel openPanel];
		folder.canChooseDirectories = YES;
		folder.canChooseFiles = NO;
		folder.canCreateDirectories = YES;
		folder.message = [NSString stringWithFormat:@"Choose where to create the “%@” folder with %lu unencrypted Markdown %@.",
			export.name, (unsigned long)export.count, export.count == 1 ? @"file" : @"files"];
		panel = folder;
	}
	else {
		panel = [NSSavePanel savePanel];
		panel.allowedContentTypes = @[ [UTType typeWithFilenameExtension:@"md"] ];
		panel.nameFieldStringValue = export.name;
		panel.message = @"Save an unencrypted copy of this note as Markdown.";
	}
	panel.prompt = @"Export";
	MBNotesStore* store = self.main.store;
	NSString* username = store.username;
	[panel beginSheetModalForWindow:parent completionHandler:^(NSModalResponse result) {
		if (result != NSModalResponseOK || !panel.URL) {
			return;
		}
		if (self.main.store != store || ![username isEqual:store.username]) {
			[self message:@"Account Changed" detail:@"Please export again from the original account."];
			return;
		}
		NSURL* url = panel.URL;
		if (!export.isNotebook && [url.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath.path isEqual:store.folder.url.URLByResolvingSymlinksInPath.path]) {
			[self message:@"Choose Another Folder" detail:@"Strata manages the files in this folder. Export your copy somewhere else."];
			return;
		}
		dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			BOOL scoped = [url startAccessingSecurityScopedResource];
			NSError* error = nil;
			NSURL* saved = [export writeToURL:url error:&error];
			if (scoped) {
				[url stopAccessingSecurityScopedResource];
			}
			dispatch_async(dispatch_get_main_queue(), ^{
				if (!saved) {
					[self message:@"Couldn’t Export Markdown" detail:error.localizedDescription ?: @"Choose another location and try again."];
				}
				else if (export.isNotebook) {
					[NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[saved]];
				}
			});
		});
	}];
}

- (void) openFiles:(id)sender
{
	[self.main showWindow:nil];
	NSOpenPanel* panel = [NSOpenPanel openPanel];
	panel.canChooseDirectories = YES;
	panel.canChooseFiles = YES;
	panel.allowsMultipleSelection = YES;
	panel.allowedContentTypes = @[ UTTypeFolder, UTTypePlainText, [UTType typeWithFilenameExtension:@"md"] ];
	panel.delegate = self;
	panel.message = @"Open text files as notes, or a folder as a new notebook.";
	[panel beginSheetModalForWindow:self.main.window completionHandler:^(NSModalResponse result) {
		if (result == NSModalResponseOK) {
			[self application:NSApp openURLs:panel.URLs];
		}
	}];
}

- (void) application:(NSApplication *)application openURLs:(NSArray<NSURL*> *)urls
{
	// Finder and Dock opens can arrive before applicationDidFinishLaunching:.
	if (!self.main) {
		self.launchFiles = [(self.launchFiles ?: @[]) arrayByAddingObjectsFromArray:urls];
		return;
	}
	MBNotesController* main = self.main;
	NSNumber* notebookID = main.selectedNotebookID;
	NSString* username = main.store.username;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		for (NSURL* url in urls) {
			if (!url.isFileURL) {
				continue;
			}
			NSError* readError = nil;
			MBNoteImport* source = [[MBNoteImport alloc] initWithURL:url error:&readError];
			dispatch_async(dispatch_get_main_queue(), ^{
				if (main != self.main || ![username isEqual:main.store.username]) {
					[self message:@"Account Changed" detail:@"Open the file again in the account where you want to save it."];
					return;
				}
				NSError* error = readError;
				[main showWindow:nil];
				if (!source || ![main importNotes:source notebookID:notebookID error:&error]) {
					[self message:@"Couldn’t Import Notes" detail:error.localizedDescription ?: @"Check the selected files and try again."];
				}
			});
		}
	});
}

- (void) deleteNote:(id)sender
{
	[self.main deleteNote:sender];
}

- (void) focusSearch:(id)sender
{
	[self.main focusSearch:sender];
}

- (void) findNextMatch:(id)sender
{
	[self.activeEditor findMatchBackwards:NO];
}

- (void) findPreviousMatch:(id)sender
{
	[self.activeEditor findMatchBackwards:YES];
}

- (void) saveNotes:(id)sender
{
	if (![self.main.store flush]) {
		[NSApp presentError:self.main.store.saveError];
	}
	[self.main.sync pushChanges];
}

- (void) refresh:(id)sender
{
	if (!self.main.sync) {
		[self.main.store scanForExternalEdits];
		return;
	}
	[self.client checkDictationAccess:nil];
	[self.main.sync refresh];
}

- (void) message:(NSString *)title detail:(NSString *)detail
{
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = title;
	alert.informativeText = detail;
	[alert addButtonWithTitle:@"OK"];
	[alert beginSheetModalForWindow:self.main.window completionHandler:nil];
}

- (ASPresentationAnchor) presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session
{
	return self.main.window;
}

- (void) signIn:(id)sender
{
	[self.main showWindow:nil];
	if (self.signingIn || self.main.window.attachedSheet) {
		return;
	}
	MBSignIn* attempt = [[MBSignIn alloc] initWithClient:[[MBClient alloc] initWithCredentials:nil]];
	if (!attempt.authorizationURL) {
		[self message:@"Couldn’t Sign In" detail:@"Unable to start a new sign-in request. Please try again."];
		return;
	}

	self.signingIn = YES;
	ASWebAuthenticationSessionCompletionHandler handler = ^(NSURL* url, NSError* error) {
		dispatch_async(dispatch_get_main_queue(), ^{
			self.authSession = nil;
			if (error || !url) {
				self.signingIn = NO;
				if (![error.domain isEqual:ASWebAuthenticationSessionErrorDomain] || error.code != ASWebAuthenticationSessionErrorCodeCanceledLogin) {
					[self message:@"Couldn’t Sign In" detail:@"Micro.blog sign-in didn’t finish. Please try again."];
				}
				return;
			}
			[attempt finishWithURL:url completion:^(NSDictionary* credentials, NSError* error) {
				self.signingIn = NO;
				[self.main showWindow:nil];
				if (error) {
					[self.main.store.log recordError:error operation:@"Signing in"];
					[self message:@"Couldn’t Sign In" detail:error.localizedDescription];
				}
				else if (self.client && ![self.client.username isEqual:credentials[@"username"]]) {
					[self message:@"Different Micro.blog account" detail:@"Sign out before connecting another account."];
				}
				else {
					[self requestKeyForClient:[[MBClient alloc] initWithCredentials:credentials]];
				}
			}];
		});
	};
	if (@available(macOS 14.4, *)) {
		ASWebAuthenticationSessionCallback* callback = [ASWebAuthenticationSessionCallback callbackWithCustomScheme:@"strata"];
		self.authSession = [[ASWebAuthenticationSession alloc] initWithURL:attempt.authorizationURL callback:callback completionHandler:handler];
	}
	else {
		self.authSession = [[ASWebAuthenticationSession alloc] initWithURL:attempt.authorizationURL callbackURLScheme:@"strata" completionHandler:handler];
	}
	self.authSession.presentationContextProvider = self;
	if (![self.authSession start]) {
		self.authSession = nil;
		self.signingIn = NO;
		[self message:@"Couldn’t Sign In" detail:@"Unable to open the browser. Please try again."];
	}
}

- (NSString *) pendingUsername
{
	return self.pendingClient.username;
}

- (NSError *) saveSecretKey:(NSString *)key forUsername:(NSString *)username
{
	MBClient* account = self.client ?: self.pendingClient;
	if (![username isEqual:account.username] || self.signingIn || self.main.window.attachedSheet) {
		return [MBClient errorWithMessage:@"Finish signing in before saving your secret key."];
	}
	return [self saveSecretKey:key forClient:account];
}

- (NSError *) saveSecretKey:(NSString *)key forClient:(MBClient *)account
{
	NSString* cleaned = [MBNote cleanKey:key];
	if (!cleaned) {
		return [MBClient errorWithMessage:@"Enter the full key from Notes settings, including all 64 hexadecimal digits."];
	}
	if (self.main.store.username.length && ![self.main.store.username isEqual:account.username]) {
		return [MBClient errorWithMessage:@"Sign out before connecting another account."];
	}
	MBClient* client = [account clientWithSecretKey:cleaned];
	if (![client saveCredentials]) {
		[self.main.store.log record:@"Error — Couldn’t save credentials to the Keychain"];
		return [MBClient errorWithMessage:@"Couldn’t save your key to the Keychain. Your notes remain on this Mac."];
	}
	BOOL restore = !self.main.store.username.length && !self.main.store.notes.count;
	if (!self.main.store.username.length && ![self.main.store connectAccount:client.username]) {
		[MBClient removeCredentials];
		return [MBClient errorWithMessage:@"Couldn’t save notes. Check available disk space and try again."];
	}
	self.pendingClient = nil;
	self.client = client;
	if (restore) {
		[self.main restoreSession];
	}
	[self startSync];
	return nil;
}

- (void) requestKeyForClient:(MBClient *)account
{
	// Reauthorization should keep the key already in use on this Mac.
	if (self.client && [self.client.username isEqual:account.username]) {
		[self finishSignInForClient:account key:self.client.secretKey];
		return;
	}
	self.pendingClient = account;
	self.signingIn = YES;
	[account fetchCloudKeysWithCompletion:^(NSArray* keys) {
		if (self.pendingClient != account) {
			return;
		}
		self.signingIn = NO;
		// The shared Setting records have no Micro.blog username. Don't guess between distinct keys.
		NSMutableSet* candidates = [NSMutableSet set];
		for (NSString* value in keys) {
			NSString* key = [MBNote cleanKey:value];
			if (key) {
				[candidates addObject:key.lowercaseString];
			}
		}
		[self finishSignInForClient:account key:candidates.count == 1 ? candidates.anyObject : nil];
	}];
}

- (void) finishSignInForClient:(MBClient *)account key:(NSString *)key
{
	if (key) {
		NSError* error = [self saveSecretKey:key forClient:account];
		if (error) {
			[self.main updateStatus];
			[self.main.window presentError:error];
		}
		return;
	}
	// Keep a verified first sign-in in memory so setup can resume in Settings.
	[self.main updateStatus];
	MBNotesKeyPanel* panel = [[MBNotesKeyPanel alloc] initWithUsername:account.username];
	[self.main.window beginSheet:panel completionHandler:^(NSModalResponse result) {
		if (result != NSModalResponseOK || !panel.secretKey) {
			return;
		}
		NSError* error = [self saveSecretKey:panel.secretKey forClient:account];
		if (error) {
			[self.main.window presentError:error];
		}
	}];
}

- (void) signOut:(id)sender
{
	if (!self.client) {
		self.pendingClient = nil;
		self.signingIn = NO;
		[self.main updateStatus];
		return;
	}
	[self.main showWindow:nil];
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = [NSString stringWithFormat:@"Sign out of @%@?", self.client.username];
	alert.informativeText = @"This account’s notes stay on disk and will reappear when you sign in again. Any unsynced changes will wait until then.";
	[alert addButtonWithTitle:@"Sign Out"];
	[alert addButtonWithTitle:@"Cancel"];
	[alert beginSheetModalForWindow:self.main.window completionHandler:^(NSModalResponse result) {
		if (result != NSAlertFirstButtonReturn) {
			return;
		}
		if (![self.main.store flush] || ![MBClient removeCredentials]) {
			[self message:@"Couldn’t Sign Out" detail:@"Check your available disk space and access to the Keychain, then try again."];
			return;
		}
		[self.main.sync stop];
		[self.main.store.log record:@"Signed out"];
		[self.main closeEditors];
		[self.main close];
		self.client = nil;
		[self openMainWindow];
	}];
}

@end
