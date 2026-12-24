#import "MBAppDelegate.h"
#import "MBNotesController.h"

static NSString* const kSignInRequested = @"SignInRequested";

@interface MBAppDelegate ()
@property (strong) MBNotesController* main;
@property (strong) MBClient* client;
@property (strong) NSURL* root;
@property (strong) NSURL* launchURL;
@property (assign) BOOL signingIn;
@end

@implementation MBAppDelegate

- (void) applicationDidFinishLaunching:(NSNotification *)notification
{
	[self setupMenus];
	if (NSClassFromString(@"XCTestCase")) {
		return;
	}
	NSURL* support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
	self.root = [support URLByAppendingPathComponent:@"Strata" isDirectory:YES];
	NSDictionary* credentials = [MBClient savedCredentials];
	if (credentials[@"username"] && credentials[@"token"] && [MBNote cleanKey:credentials[@"key"]]) {
		self.client = [[MBClient alloc] initWithCredentials:credentials];
	}
	[self openMainWindow];
	if (self.launchURL) {
		[self application:NSApp openURLs:@[self.launchURL]];
		self.launchURL = nil;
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
	[self.main showWindow:nil];
	if (self.client) {
		[self startSync];
	}
}

- (void) startSync
{
	[self.main.sync stop];
	self.main.sync = [[MBNotesSync alloc] initWithStore:self.main.store client:self.client];
	[self.main.sync start];
}

- (BOOL) applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)hasVisibleWindows
{
	[self.main showWindow:nil];
	return YES;
}

- (NSApplicationTerminateReply) applicationShouldTerminate:(NSApplication *)sender
{
	if (self.main && ![self.main.store flush]) {
		[NSApp presentError:self.main.store.saveError];
		return NSTerminateCancel;
	}
	[self.main.sync stop];
	return NSTerminateNow;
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
	[app addItem:NSMenuItem.separatorItem];
	[app addItemWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","].target = self;
	[app addItem:NSMenuItem.separatorItem];
	[app addItemWithTitle:@"Hide Strata" action:@selector(hide:) keyEquivalent:@"h"];
	[app addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
	[app addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
	[app addItem:NSMenuItem.separatorItem];
	[app addItemWithTitle:@"Quit Strata" action:@selector(terminate:) keyEquivalent:@"q"];

	NSMenu* file = [self addMenu:@"File"];
	[file addItemWithTitle:@"New Note" action:@selector(newNote:) keyEquivalent:@"n"].target = self;
	[file addItemWithTitle:@"Open Note in New Window" action:@selector(openSelectedNote:) keyEquivalent:@"o"].target = self;
	[file addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
	[file addItemWithTitle:@"Save" action:@selector(saveNotes:) keyEquivalent:@"s"].target = self;
	[file addItem:NSMenuItem.separatorItem];
	[file addItemWithTitle:@"Show Notes Folder" action:@selector(showNotesFolder:) keyEquivalent:@""].target = self;
	[file addItemWithTitle:@"Delete Note…" action:@selector(deleteNote:) keyEquivalent:@"\x7f"].target = self;

	NSMenu* edit = [self addMenu:@"Edit"];
	[edit addItemWithTitle:@"Undo" action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"];
	[edit addItemWithTitle:@"Redo" action:NSSelectorFromString(@"redo:") keyEquivalent:@"Z"];
	[edit addItem:NSMenuItem.separatorItem];
	[edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
	[edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
	[edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
	[edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
	[edit addItem:NSMenuItem.separatorItem];
	[edit addItemWithTitle:@"Search Notes" action:@selector(focusSearch:) keyEquivalent:@"f"].target = self;
	NSMenu* format = [self addMenu:@"Format"];
	[format addItemWithTitle:@"Bold" action:@selector(applyFormatBold:) keyEquivalent:@"b"];
	[format addItemWithTitle:@"Italic" action:@selector(applyFormatItalic:) keyEquivalent:@"i"];
	[format addItemWithTitle:@"Link" action:@selector(applyFormatLink:) keyEquivalent:@"k"];

	NSMenu* account = [self addMenu:@"Account"];
	[account addItemWithTitle:@"Sign in to Micro.blog…" action:@selector(signIn:) keyEquivalent:@""].target = self;
	[account addItemWithTitle:@"Sync Now" action:@selector(syncNow:) keyEquivalent:@"r"].target = self;
	[account addItemWithTitle:@"Update Secret Key…" action:@selector(changeKey:) keyEquivalent:@""].target = self;
	[account addItemWithTitle:@"Notes Settings on Micro.blog…" action:@selector(openSettings:) keyEquivalent:@""].target = self;
	[account addItem:NSMenuItem.separatorItem];
	[account addItemWithTitle:@"Sign Out…" action:@selector(signOut:) keyEquivalent:@""].target = self;

	NSMenu* window = [self addMenu:@"Window"];
	[window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
	[window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
	[window addItem:NSMenuItem.separatorItem];
	[window addItemWithTitle:@"Show Notes" action:@selector(showMain:) keyEquivalent:@"1"].target = self;
	NSApp.windowsMenu = window;
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (NSApp.keyWindow != self.main.window && ![NSApp.keyWindow.contentViewController isKindOfClass:MBEditorController.class] &&
		(item.action == @selector(deleteNote:) || item.action == @selector(openSelectedNote:))) {
		return NO;
	}
	if (item.action == @selector(openSelectedNote:)) {
		return self.main.editor.note != nil;
	}
	if (item.action == @selector(deleteNote:)) {
		return [NSApp.keyWindow.contentViewController isKindOfClass:MBEditorController.class] || self.main.editor.note != nil;
	}
	if (item.action == @selector(syncNow:) || item.action == @selector(changeKey:) || item.action == @selector(signOut:)) {
		return self.client != nil && !self.signingIn;
	}
	if (item.action == @selector(signIn:)) {
		item.title = self.client ? @"Sign In Again…" : @"Sign in to Micro.blog…";
		return !self.signingIn;
	}
	return YES;
}

- (void) showMain:(id)sender
{
	[self.main showWindow:nil];
}

- (void) showSettings:(id)sender
{
	[self.main showSettings:sender];
}

- (void) newNote:(id)sender
{
	[self.main newNote:sender];
}

- (void) deleteNote:(id)sender
{
	[self.main deleteNote:sender];
}

- (void) openSelectedNote:(id)sender
{
	[self.main openRow:sender];
}

- (void) focusSearch:(id)sender
{
	[self.main focusSearch:sender];
}

- (void) saveNotes:(id)sender
{
	if (![self.main.store flush]) {
		[NSApp presentError:self.main.store.saveError];
	}
	[self.main.sync pushChanges];
}

- (void) showNotesFolder:(id)sender
{
	[[NSWorkspace sharedWorkspace] openURL:self.main.store.folder.url];
}

- (void) syncNow:(id)sender
{
	[self.main.sync refresh];
}

- (void) openSettings:(id)sender
{
	[[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://micro.blog/account/notes/settings"]];
}

- (void) message:(NSString *)title detail:(NSString *)detail
{
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = title;
	alert.informativeText = detail;
	[alert addButtonWithTitle:@"OK"];
	[alert beginSheetModalForWindow:self.main.window completionHandler:nil];
}

- (void) signIn:(id)sender
{
	[self.main showWindow:nil];
	if (self.signingIn || self.main.window.attachedSheet) {
		return;
	}
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = @"Sign in to Micro.blog";
	alert.informativeText = @"Enter your Micro.blog email address to get a sign-in link. Open the link on this Mac.";
	NSTextField* email = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 335, 25)];
	email.placeholderString = @"Email address";
	alert.accessoryView = email;
	[alert addButtonWithTitle:@"Send Link"];
	[alert addButtonWithTitle:@"Cancel"];
	alert.window.initialFirstResponder = email;
	[alert beginSheetModalForWindow:self.main.window completionHandler:^(NSModalResponse result) {
		if (result != NSAlertFirstButtonReturn) {
			return;
		}
		NSString* address = [email.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if (![address containsString:@"@"]) {
			[self message:@"Enter an email address" detail:@"Choose Sign In to try again."];
			return;
		}
		MBClient* client = [[MBClient alloc] initWithCredentials:nil];
		self.signingIn = YES;
		NSDictionary* params = @{ @"email": address, @"app_name": @"Strata", @"redirect_url": @"strata://signin/" };
		[client request:@"POST" path:@"/account/signin" parameters:params completion:^(NSDictionary* response, NSError* error) {
			self.signingIn = NO;
			if (error) {
				[self message:@"Couldn’t Sign In" detail:error.localizedDescription];
				return;
			}
			[NSUserDefaults.standardUserDefaults setObject:[NSDate date] forKey:kSignInRequested];
			[self message:@"Check your email" detail:@"Open the Micro.blog sign-in link on this Mac. You can keep writing while you wait."];
		}];
	}];
}

- (void) application:(NSApplication *)application openURLs:(NSArray *)urls
{
	NSURL* url = urls.firstObject;
	if (!self.main) {
		self.launchURL = url;
		return;
	}
	NSString* code = [MBClient codeFromURL:url];
	NSDate* requested = [NSUserDefaults.standardUserDefaults objectForKey:kSignInRequested];
	if (self.signingIn || !code || !requested || requested.timeIntervalSinceNow < -3600) {
		return;
	}
	[self.main showWindow:nil];
	self.signingIn = YES;
	MBClient* client = [[MBClient alloc] initWithCredentials:nil];
	[client request:@"POST" path:@"/account/verify" parameters:@{ @"token": code } completion:^(NSDictionary* response, NSError* error) {
		self.signingIn = NO;
		NSString* username = response[@"username"];
		NSString* token = response[@"token"];
		if (![username isKindOfClass:NSString.class] || !username.length || ![token isKindOfClass:NSString.class] || !token.length) {
			[self message:@"Couldn’t Sign In" detail:error.localizedDescription ?: @"Request a new sign-in link and try again."];
			return;
		}
		[NSUserDefaults.standardUserDefaults removeObjectForKey:kSignInRequested];
		if (self.client && ![self.client.username isEqual:username]) {
			[self message:@"Different Micro.blog account" detail:@"Sign out before connecting another account."];
			return;
		}
		NSMutableDictionary* credentials = [@{ @"username": username, @"token": token } mutableCopy];
		if ([response[@"plan"] isKindOfClass:NSString.class]) {
			credentials[@"plan"] = response[@"plan"];
		}
		[self requestKeyForCredentials:credentials];
	}];
}

- (void) changeKey:(id)sender
{
	[self.main showWindow:nil];
	[self requestKeyForCredentials:[MBClient savedCredentials]];
}

- (void) requestKeyForCredentials:(NSDictionary *)credentials
{
	if (!credentials) {
		[self message:@"Couldn’t read Keychain" detail:@"Sign in again to continue syncing."];
		return;
	}
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = [NSString stringWithFormat:@"Sync notes with @%@?", credentials[@"username"]];
	alert.informativeText = @"Enter your Micro.blog Notes secret key. Strata will upload notes created on this Mac to this account and keep a local copy. Your key stays in Keychain.";
	NSSecureTextField* field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 340, 24)];
	field.placeholderString = @"Secret key (mkey…)";
	alert.accessoryView = field;
	[alert addButtonWithTitle:@"Sync Notes"];
	[alert addButtonWithTitle:@"Cancel"];
	[alert addButtonWithTitle:@"Find My Key…"];
	alert.window.initialFirstResponder = field;
	[alert beginSheetModalForWindow:self.main.window completionHandler:^(NSModalResponse result) {
		if (result == NSAlertThirdButtonReturn) {
			[self openSettings:nil];
			[self requestKeyForCredentials:credentials];
		}
		else if (result == NSAlertFirstButtonReturn) {
			NSString* key = [MBNote cleanKey:field.stringValue];
			if (!key) {
				[self message:@"Check your secret key" detail:@"Use the full key from Micro.blog’s Notes settings, including all 64 hexadecimal digits."];
				[self requestKeyForCredentials:credentials];
				return;
			}
			NSMutableDictionary* info = [credentials mutableCopy];
			info[@"key"] = key;
			MBClient* client = [[MBClient alloc] initWithCredentials:info];
			if (![client saveCredentials]) {
				[self message:@"Couldn’t save to Keychain" detail:@"Your notes remain on this Mac. Sign in again to retry."];
				return;
			}
			if (!self.client && ![self.main.store connectAccount:client.username]) {
				[MBClient removeCredentials];
				[self message:@"Couldn’t save notes" detail:@"Check available disk space and try again."];
				return;
			}
			self.client = client;
			[self startSync];
		}
	}];
}

- (void) signOut:(id)sender
{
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
			[self message:@"Couldn’t Sign Out" detail:@"Check disk space and Keychain access and try again."];
			return;
		}
		[NSUserDefaults.standardUserDefaults removeObjectForKey:kSignInRequested];
		[self.main.sync stop];
		[self.main closeEditors];
		[self.main close];
		self.client = nil;
		[self openMainWindow];
	}];
}

@end
