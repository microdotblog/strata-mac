#import "MBSettingsController.h"
#import "MBNotesController.h"
#import "MBAppDelegate.h"
#import "MBNotesKeyPanel.h"
#import "MBEditorPreferences.h"
#import "MBFontPickerController.h"
#import "NSMenuItem+RSCore.h"

static NSString* const GeneralPane = @"General";
static NSString* const NotebooksPane = @"Notebooks";
static NSString* const SecurityPane = @"Security";
static const CGFloat SecretKeyEditorHeight = 348;
static const CGFloat SecretKeyPreviewHeight = 276;

@interface MBSettingsController () <NSToolbarDelegate, NSWindowDelegate, NSTextFieldDelegate>
@property (weak) MBNotesController* main;
@property (weak) MBAppDelegate* app;
@property (strong) NSView* generalPane;
@property (strong) NSButton* fontFamily;
@property (strong) NSPopover* fontPopover;
@property (strong) NSPopUpButton* fontSize;
@property (strong) NSPopUpButton* lineHeight;
@property (strong) NSPopUpButton* editorWidth;
@property (strong) NSView* notebooksPane;
@property (strong) NSView* keyPane;
@property (copy) NSString* keyUsername;
@property (strong) NSTextField* keyAccount;
@property (strong) NSTextField* keyDetail;
@property (strong) NSTextField* keyPreview;
@property (strong) NSButton* editKeyButton;
@property (strong) NSButton* cancelKeyButton;
@property (assign) BOOL editingKey;
@property (strong) NSSecureTextField* keyField;
@property (strong) NSLayoutConstraint* keyFieldHeight;
@property (strong) NSTextField* keyStatus;
@property (strong) NSButton* saveKeyButton;
@property (strong) NSButton* findKeyButton;
@property (strong) NSTableView* table;
@property (strong) NSTextField* account;
@property (strong) NSButton* addButton;
@property (strong) NSButton* editButton;
@property (strong) NSButton* deleteButton;
@property (strong) NSStackView* signedOut;
@property (strong) NSTextField* setupMessage;
@property (strong) NSButton* setupButton;
@property (copy) NSArray* items;
@property (strong) NSCountedSet* counts;
@property (strong) NSNumber* createdID;
@end

@implementation MBSettingsController

- (instancetype) initWithMainController:(MBNotesController *)main
{
	NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 490, 360)
		styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
	self = [super initWithWindow:window];
	if (self) {
		_main = main;
		_app = (MBAppDelegate *)NSApp.delegate;
		window.title = @"Settings";
		window.releasedWhenClosed = NO;
		window.delegate = self;
		window.toolbarStyle = NSWindowToolbarStylePreference;
		NSToolbar* toolbar = [[NSToolbar alloc] initWithIdentifier:@"StrataSettings"];
		toolbar.delegate = self;
		toolbar.displayMode = NSToolbarDisplayModeIconAndLabel;
		window.toolbar = toolbar;
		toolbar.selectedItemIdentifier = GeneralPane;
		self.notebooksPane = window.contentView;
		[self setupNotebooks];
		[self setupSecretKey];
		[self setupGeneral];
		[self displayPane:self.generalPane];
		[window center];
	}
	return self;
}

- (NSArray *) toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
	return @[GeneralPane, NotebooksPane, SecurityPane];
}

- (NSArray *) toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
	return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (NSArray *) toolbarSelectableItemIdentifiers:(NSToolbar *)toolbar
{
	return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (NSToolbarItem *) toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier willBeInsertedIntoToolbar:(BOOL)flag
{
	BOOL key = [identifier isEqual:SecurityPane];
	BOOL general = [identifier isEqual:GeneralPane];
	NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
	item.label = identifier;
	item.image = [NSImage imageWithSystemSymbolName:general ? @"gearshape" : (key ? @"key" : @"books.vertical") accessibilityDescription:identifier];
	item.target = self;
	item.action = general ? @selector(showGeneral:) : (key ? @selector(showSecretKey:) : @selector(showNotebooks:));
	return item;
}

- (void) showGeneral:(id)sender
{
	[self showPane:self.generalPane identifier:GeneralPane];
}

- (void) showNotebooks:(id)sender
{
	[self showPane:self.notebooksPane identifier:NotebooksPane];
}

- (void) showSecretKey:(id)sender
{
	NSWorkspace* workspace = NSWorkspace.sharedWorkspace;
	NSURL* browser = [workspace URLForApplicationToOpenURL:MBNotesKeyPanel.settingsURL];
	NSImage* icon = browser.path.length ? [[workspace iconForFile:browser.path] copy] : nil;
	icon.size = NSMakeSize(16, 16);
	self.findKeyButton.image = icon ?: [NSImage imageWithSystemSymbolName:@"globe" accessibilityDescription:nil];
	self.findKeyButton.imagePosition = NSImageLeft;
	[self showPane:self.keyPane identifier:SecurityPane];
}

- (void) showPane:(NSView *)pane identifier:(NSString *)identifier
{
	NSWindow* window = self.window;
	if (window.attachedSheet) {
		[window makeKeyAndOrderFront:nil];
		return;
	}
	window.toolbar.selectedItemIdentifier = identifier;
	if (window.contentView != pane) {
		[self.fontPopover close];
		[window makeFirstResponder:nil];
		[self resetKeyEditor];
		if (pane == self.keyPane) {
			[self updateKeyStatus];
		}
		[self displayPane:pane];
	}
	[self showWindow:nil];
	if (pane == self.keyPane && self.keyField.enabled) {
		[window makeFirstResponder:self.keyField];
	}
}

- (void) displayPane:(NSView *)pane
{
	NSWindow* window = self.window;
	CGFloat height = self.keyPreview.hidden ? SecretKeyEditorHeight : SecretKeyPreviewHeight;
	CGFloat delta = (pane == self.keyPane ? height : pane.frame.size.height) - window.contentView.frame.size.height;
	BOOL switchingPanes = window.contentView != pane;
	if (switchingPanes) {
		window.contentView = pane;
	}
	if (delta != 0) {
		NSRect frame = window.frame;
		frame.origin.y -= delta;
		frame.size.height += delta;
		BOOL animate = switchingPanes && window.visible && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
		[window setFrame:frame display:YES animate:animate];
	}
}

- (void) windowWillClose:(NSNotification *)notification
{
	[self.fontPopover close];
	[self resetKeyEditor];
}

- (void) resetKeyEditor
{
	[self.keyField abortEditing];
	self.keyField.stringValue = @"";
	self.editingKey = NO;
}

- (NSPopUpButton *) preferencePopup:(NSString *)label
{
	NSPopUpButton* popup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	[popup setAccessibilityLabel:label];
	popup.target = self;
	popup.action = @selector(changeEditorPreferences:);
	return popup;
}

- (void) setupGeneral
{
	self.generalPane = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 490, 266)];
	NSTextField* title = [NSTextField labelWithString:@"Editor"];
	title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
	NSImage* chevron = [NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:nil];
	chevron = [chevron imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:10 weight:NSFontWeightSemibold]];
	CGFloat gap = 4;
	NSSize size = NSMakeSize(chevron.size.width + gap, chevron.size.height);
	NSImage* paddedChevron = [NSImage imageWithSize:size flipped:NO drawingHandler:^BOOL(NSRect rect) {
		[chevron drawAtPoint:NSMakePoint(gap, 0) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
		return YES;
	}];
	paddedChevron.template = YES;
	self.fontFamily = [NSButton buttonWithTitle:@"System Font" image:paddedChevron target:self action:@selector(showFontPicker:)];
	self.fontFamily.imagePosition = NSImageRight;
	self.fontFamily.bezelStyle = NSBezelStylePush;
	self.fontFamily.alignment = NSTextAlignmentLeft;
	self.fontFamily.cell.lineBreakMode = NSLineBreakByTruncatingTail;
	[self.fontFamily setAccessibilityLabel:@"Font"];
	[self.fontFamily setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
	self.fontSize = [self preferencePopup:@"Size"];
	for (NSInteger size = MBEditorMinimumFontSize; size <= MBEditorMaximumFontSize; size++) {
		[self.fontSize addItemWithTitle:@(size).stringValue];
		self.fontSize.lastItem.tag = size;
	}
	self.lineHeight = [self preferencePopup:@"Line height"];
	for (NSNumber* height in MBEditorPreferences.lineHeights) {
		[self.lineHeight addItemWithTitle:[NSString stringWithFormat:@"%.1f", height.doubleValue]];
		self.lineHeight.lastItem.representedObject = height;
	}
	self.editorWidth = [self preferencePopup:@"Width"];
	[self.editorWidth addItemsWithTitles:@[@"Wide", @"Medium", @"Narrow"]];
	[self.editorWidth itemAtIndex:0].tag = 840;
	[self.editorWidth itemAtIndex:1].tag = 680;
	[self.editorWidth itemAtIndex:2].tag = 540;
	// Measure System Font before restoring a potentially longer family name.
	CGFloat controlWidth = ceil(self.fontFamily.intrinsicContentSize.width);
	[self displayPreferences:MBEditorPreferences.current];
	NSGridView* grid = [NSGridView gridViewWithViews:@[
		@[[NSTextField labelWithString:@"Font:"], self.fontFamily],
		@[[NSTextField labelWithString:@"Size:"], self.fontSize],
		@[[NSTextField labelWithString:@"Line height:"], self.lineHeight],
		@[[NSTextField labelWithString:@"Width:"], self.editorWidth]
	]];
	grid.rowSpacing = 14;
	grid.columnSpacing = 12;
	grid.yPlacement = NSGridCellPlacementCenter;
	[grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
	[grid columnAtIndex:1].xPlacement = NSGridCellPlacementLeading;
	NSImage* icon = [NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil];
	NSButton* folder = [NSButton buttonWithTitle:@"Show Notes Folder" image:icon target:self action:@selector(showNotesFolder:)];
	folder.imagePosition = NSImageLeft;
	for (NSView* view in @[title, grid, folder]) {
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[self.generalPane addSubview:view];
	}
	[NSLayoutConstraint activateConstraints:@[
		[title.leadingAnchor constraintEqualToAnchor:self.generalPane.leadingAnchor constant:20],
		[title.topAnchor constraintEqualToAnchor:self.generalPane.topAnchor constant:16],
		[grid.centerXAnchor constraintEqualToAnchor:self.generalPane.centerXAnchor constant:-40],
		[grid.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:18],
		[self.fontFamily.widthAnchor constraintGreaterThanOrEqualToConstant:controlWidth],
		[self.fontFamily.widthAnchor constraintLessThanOrEqualToConstant:232],
		[self.fontSize.widthAnchor constraintEqualToConstant:controlWidth],
		[self.lineHeight.widthAnchor constraintEqualToConstant:controlWidth],
		[self.editorWidth.widthAnchor constraintEqualToConstant:controlWidth],
		[folder.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[folder.bottomAnchor constraintEqualToAnchor:self.generalPane.bottomAnchor constant:-18]
	]];
}

- (void) showNotesFolder:(id)sender
{
	[NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[self.main.store.folder.url]];
}

- (void) showFontPicker:(id)sender
{
	if (self.fontPopover.shown) {
		[self.fontPopover close];
		return;
	}
	__weak typeof(self) weak_self = self;
	MBFontPickerController* picker = [[MBFontPickerController alloc] initWithFamily:MBEditorPreferences.current.fontFamily selection:^(NSString* family) {
		MBEditorPreferences* preferences = MBEditorPreferences.current;
		preferences.fontFamily = family;
		[preferences save];
		[weak_self displayPreferences:preferences];
		[weak_self.fontPopover close];
	}];
	self.fontPopover = [NSPopover new];
	self.fontPopover.behavior = NSPopoverBehaviorTransient;
	self.fontPopover.contentViewController = picker;
	[self.fontPopover showRelativeToRect:self.fontFamily.bounds ofView:self.fontFamily preferredEdge:NSRectEdgeMaxY];
}

- (void) displayPreferences:(MBEditorPreferences *)preferences
{
	self.fontFamily.title = preferences.fontFamily ?: @"System Font";
	self.fontFamily.toolTip = self.fontFamily.title;
	[self.fontFamily setAccessibilityValue:self.fontFamily.title];
	[self.fontSize selectItemWithTag:preferences.fontSize];
	[self.lineHeight selectItemAtIndex:[self.lineHeight indexOfItemWithRepresentedObject:@(preferences.lineHeight)]];
	[self.editorWidth selectItemWithTag:preferences.editorWidth];
}

- (void) changeEditorPreferences:(id)sender
{
	MBEditorPreferences* preferences = MBEditorPreferences.current;
	preferences.fontSize = self.fontSize.selectedTag;
	preferences.lineHeight = [self.lineHeight.selectedItem.representedObject doubleValue];
	preferences.editorWidth = self.editorWidth.selectedTag;
	[preferences save];
}

- (void) setupSecretKey
{
	self.keyPane = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 490, SecretKeyEditorHeight)];
	NSTextField* title = [NSTextField labelWithString:@"Secret Key"];
	title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
	self.keyAccount = [NSTextField labelWithString:@""];
	self.keyAccount.textColor = NSColor.secondaryLabelColor;
	self.keyAccount.lineBreakMode = NSLineBreakByTruncatingTail;
	NSTextField* explanation = [NSTextField wrappingLabelWithString:@"Notes in Strata and Micro.blog are encrypted. To sync notes across devices, you will need to save a secret key so the notes can be decrypted later. If you lose your key, you will lose access to your notes too."];
	self.keyDetail = [NSTextField wrappingLabelWithString:@""];
	self.keyPreview = [NSTextField labelWithString:@""];
	self.keyPreview.font = [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];
	[self.keyPreview setAccessibilityLabel:@"Saved secret key prefix"];
	self.editKeyButton = [NSButton buttonWithTitle:@"Edit" target:self action:@selector(editKey:)];
	self.cancelKeyButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelKeyEdit:)];
	self.cancelKeyButton.keyEquivalent = @"\x1b";
	self.keyField = [MBNotesKeyPanel secretKeyField];
	self.keyFieldHeight = [self.keyField.heightAnchor constraintEqualToConstant:84];
	self.keyField.delegate = self;
	self.keyField.target = self;
	self.keyField.action = @selector(saveKey:);
	self.keyStatus = [NSTextField wrappingLabelWithString:@""];
	self.keyStatus.font = [NSFont systemFontOfSize:12];
	self.keyStatus.maximumNumberOfLines = 2;
	self.findKeyButton = [NSButton buttonWithTitle:@"Notes Settings on Micro.blog" target:MBNotesKeyPanel.class action:@selector(openSettings:)];
	self.saveKeyButton = [NSButton buttonWithTitle:@"Save & Sync" target:self action:@selector(saveKey:)];
	NSView* pane = self.keyPane;
	for (NSView* view in @[title, self.keyAccount, explanation, self.keyDetail, self.keyPreview, self.editKeyButton,
		self.keyField, self.keyStatus, self.findKeyButton, self.cancelKeyButton, self.saveKeyButton]) {
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[pane addSubview:view];
	}
	[NSLayoutConstraint activateConstraints:@[
		[title.topAnchor constraintEqualToAnchor:pane.topAnchor constant:16],
		[title.leadingAnchor constraintEqualToAnchor:pane.leadingAnchor constant:20],
		[self.keyAccount.trailingAnchor constraintEqualToAnchor:pane.trailingAnchor constant:-20],
		[self.keyAccount.leadingAnchor constraintGreaterThanOrEqualToAnchor:title.trailingAnchor constant:12],
		[self.keyAccount.firstBaselineAnchor constraintEqualToAnchor:title.firstBaselineAnchor],
		[explanation.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12],
		[explanation.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[explanation.trailingAnchor constraintEqualToAnchor:self.keyAccount.trailingAnchor],
		[self.keyDetail.topAnchor constraintEqualToAnchor:explanation.bottomAnchor constant:12],
		[self.keyDetail.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[self.keyDetail.trailingAnchor constraintEqualToAnchor:self.keyAccount.trailingAnchor],
		[self.keyField.topAnchor constraintEqualToAnchor:self.keyDetail.bottomAnchor constant:12],
		[self.keyField.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[self.keyField.trailingAnchor constraintEqualToAnchor:self.keyAccount.trailingAnchor],
		self.keyFieldHeight,
		[self.keyPreview.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[self.keyPreview.centerYAnchor constraintEqualToAnchor:self.keyField.centerYAnchor],
		[self.editKeyButton.leadingAnchor constraintEqualToAnchor:self.keyPreview.trailingAnchor constant:12],
		[self.editKeyButton.centerYAnchor constraintEqualToAnchor:self.keyPreview.centerYAnchor],
		[self.keyStatus.topAnchor constraintEqualToAnchor:self.keyField.bottomAnchor constant:8],
		[self.keyStatus.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[self.keyStatus.trailingAnchor constraintEqualToAnchor:self.keyAccount.trailingAnchor],
		[self.saveKeyButton.trailingAnchor constraintEqualToAnchor:self.keyAccount.trailingAnchor],
		[self.saveKeyButton.bottomAnchor constraintEqualToAnchor:pane.bottomAnchor constant:-18],
		[self.cancelKeyButton.trailingAnchor constraintEqualToAnchor:self.saveKeyButton.leadingAnchor constant:-10],
		[self.cancelKeyButton.centerYAnchor constraintEqualToAnchor:self.saveKeyButton.centerYAnchor],
		[self.findKeyButton.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[self.findKeyButton.centerYAnchor constraintEqualToAnchor:self.saveKeyButton.centerYAnchor]
	]];
}

- (void) updateKeyStatus
{
	MBNotesSync* sync = self.main.sync;
	NSString* username = sync ? self.main.store.username : self.app.pendingUsername;
	NSString* preview = sync.secretKeyPreview ?: @"";
	if (![self.keyUsername isEqual:username] || ![self.keyPreview.stringValue isEqual:preview]) {
		[self resetKeyEditor];
		self.keyUsername = username;
		self.keyPreview.stringValue = preview;
	}
	BOOL showPreview = preview.length && !self.editingKey;
	self.keyAccount.stringValue = username ? [@"@" stringByAppendingString:username] : @"On My Mac";
	self.keyPreview.hidden = !showPreview;
	self.editKeyButton.hidden = !showPreview;
	self.keyField.hidden = showPreview;
	self.keyField.enabled = username.length > 0 && !showPreview;
	self.keyFieldHeight.constant = showPreview ? 32 : 84;
	self.cancelKeyButton.hidden = !self.editingKey;
	self.saveKeyButton.hidden = showPreview;
	self.saveKeyButton.title = username ? @"Save & Sync" : @"Sign in to Micro.blog…";
	[self updateSaveKeyButton];
	self.keyStatus.textColor = NSColor.secondaryLabelColor;
	if (sync) {
		self.keyDetail.stringValue = showPreview ? @"Your secret key is saved in the Keychain." : @"Enter a replacement secret key for this account. Strata will save it in the Keychain and sync your notes.";
		self.keyField.placeholderString = @"Replacement secret key (mkey…)";
		self.keyStatus.stringValue = sync.error.localizedDescription ?: (sync.busy ? @"Syncing…" : sync.warning ?: @"");
		self.keyStatus.toolTip = sync.error.localizedDescription ?: sync.warning;
	}
	else {
		self.keyDetail.stringValue = username ? @"Strata will upload notes from this Mac to this account, keep a local copy, and save your secret key in the Keychain." : @"Sign in to Micro.blog to set up your Notes secret key and sync your notes across devices.";
		self.keyField.placeholderString = @"Secret key (mkey…)";
		self.keyStatus.stringValue = @"";
		self.keyStatus.toolTip = nil;
	}
	if (self.window.contentView == self.keyPane) {
		[self displayPane:self.keyPane];
	}
}

- (void) editKey:(id)sender
{
	self.editingKey = YES;
	[self updateKeyStatus];
	[self.window makeFirstResponder:self.keyField];
}

- (void) cancelKeyEdit:(id)sender
{
	[self resetKeyEditor];
	[self updateKeyStatus];
}

- (void) updateSaveKeyButton
{
	MBNotesSync* sync = self.main.sync;
	self.saveKeyButton.enabled = !self.keyUsername || (self.keyField.stringValue.length && !sync.busy && !sync.savingDraft);
}

- (void) controlTextDidChange:(NSNotification *)notification
{
	[self updateSaveKeyButton];
	self.keyStatus.stringValue = @"";
	self.keyStatus.toolTip = nil;
}

- (void) saveKey:(id)sender
{
	if (!self.keyUsername) {
		[self signIn:sender];
		return;
	}
	if (!self.saveKeyButton.enabled) {
		return;
	}
	NSError* error = [self.app saveSecretKey:self.keyField.stringValue forUsername:self.keyUsername];
	if (error) {
		self.keyStatus.textColor = NSColor.systemRedColor;
		self.keyStatus.stringValue = error.localizedDescription;
		[self.keyField selectText:nil];
		return;
	}
	[self resetKeyEditor];
	[self updateKeyStatus];
}

- (void) setupNotebooks
{
	NSTextField* title = [NSTextField labelWithString:@"Notebooks"];
	title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
	self.account = [NSTextField labelWithString:@""];
	self.account.textColor = NSColor.secondaryLabelColor;

	self.table = [[NSTableView alloc] init];
	self.table.headerView = nil;
	self.table.style = NSTableViewStyleInset;
	self.table.rowHeight = 36;
	self.table.allowsMultipleSelection = NO;
	self.table.dataSource = self;
	self.table.delegate = self;
	self.table.target = self;
	self.table.doubleAction = @selector(editNotebook:);
	[self.table setAccessibilityLabel:@"Notebooks"];
	NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"Notebook"];
	column.resizingMask = NSTableColumnAutoresizingMask;
	[self.table addTableColumn:column];
	self.table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
	NSScrollView* scroll = [[NSScrollView alloc] init];
	scroll.hasVerticalScroller = YES;
	scroll.documentView = self.table;
	scroll.wantsLayer = YES;
	scroll.layer.cornerRadius = 10;
	scroll.layer.masksToBounds = YES;

	self.addButton = [NSButton buttonWithTitle:@"New Notebook…" target:self action:@selector(addNotebook:)];
	self.editButton = [NSButton buttonWithTitle:@"Edit…" target:self action:@selector(editNotebook:)];
	self.deleteButton = [NSButton buttonWithTitle:@"Delete…" target:self action:@selector(deleteNotebook:)];

	self.setupMessage = [NSTextField labelWithString:@""];
	self.setupMessage.textColor = NSColor.secondaryLabelColor;
	self.setupButton = [NSButton buttonWithTitle:@"" target:self action:@selector(signIn:)];
	self.signedOut = [NSStackView stackViewWithViews:@[self.setupMessage, self.setupButton]];
	self.signedOut.orientation = NSUserInterfaceLayoutOrientationVertical;
	self.signedOut.spacing = 12;

	NSView* content = self.window.contentView;
	for (NSView* view in @[title, self.account, scroll, self.signedOut, self.addButton, self.editButton, self.deleteButton]) {
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[content addSubview:view];
	}
	[NSLayoutConstraint activateConstraints:@[
		[title.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
		[title.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
		[self.account.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
		[self.account.firstBaselineAnchor constraintEqualToAnchor:title.firstBaselineAnchor],
		[scroll.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12],
		// Inset tables draw their rounded selection 10 points inside the scroll view.
		[scroll.leadingAnchor constraintEqualToAnchor:title.leadingAnchor constant:-10],
		[scroll.trailingAnchor constraintEqualToAnchor:self.account.trailingAnchor constant:10],
		[self.addButton.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-18],
		[self.signedOut.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
		[self.signedOut.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
		[self.addButton.topAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:12],
		[self.addButton.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[self.deleteButton.trailingAnchor constraintEqualToAnchor:self.account.trailingAnchor],
		[self.editButton.trailingAnchor constraintEqualToAnchor:self.deleteButton.leadingAnchor constant:-8],
		[self.editButton.centerYAnchor constraintEqualToAnchor:self.addButton.centerYAnchor],
		[self.deleteButton.centerYAnchor constraintEqualToAnchor:self.addButton.centerYAnchor]
	]];
}

- (void) showWindow:(id)sender
{
	BOOL opening = !self.window.visible;
	[super showWindow:sender];
	[self updateStatus];
	if (opening) {
		[self selectID:self.main.selectedNotebookID];
	}
}

- (NSDictionary *) selectedItem
{
	NSInteger row = self.table.selectedRow;
	return row >= 0 && row < self.items.count ? self.items[row] : nil;
}

- (void) selectID:(NSNumber *)notebookID
{
	if (!self.items.count) {
		return;
	}
	NSUInteger index = [[self.items valueForKey:@"id"] indexOfObject:notebookID];
	if (index == NSNotFound) {
		index = 0;
	}
	[self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
	[self.table scrollRowToVisible:index];
}

- (void) updateStatus
{
	if (!self.window.visible && !self.createdID) {
		return;
	}
	MBNotesStore* store = self.main.store;
	MBNotesSync* sync = self.main.sync;
	[self updateKeyStatus];
	self.signedOut.hidden = sync != nil || store.notebooks.count > 0;
	self.account.stringValue = self.keyAccount.stringValue;
	if (!self.signedOut.hidden) {
		BOOL pending = self.app.pendingUsername.length > 0;
		self.setupMessage.stringValue = pending ? @"Enter your secret key to sync your notebooks." : @"Sign in to manage your Micro.blog notebooks.";
		self.setupButton.title = pending ? @"Set Up Secret Key…" : @"Sign in to Micro.blog…";
		self.setupButton.action = pending ? @selector(showSecretKey:) : @selector(signIn:);
	}
	self.addButton.enabled = sync.ready && !sync.busy && sync.canCreateNotebook;
	NSCountedSet* counts = [NSCountedSet set];
	for (MBNote* note in store.notes) {
		if (!note.isDeleted && note.notebookID) {
			[counts addObject:note.notebookID];
		}
	}
	if (self.items != store.notebooks || ![self.counts isEqual:counts]) {
		NSNumber* selected = self.selectedItem[@"id"];
		self.items = store.notebooks;
		self.counts = counts;
		[self.table reloadData];
		[self selectID:selected];
	}
	if (self.createdID && [[self.items valueForKey:@"id"] containsObject:self.createdID]) {
		NSNumber* created = self.createdID;
		self.createdID = nil;
		[self selectID:created];
		[self.main selectNotebookID:created];
	}
	[self updateButtons];
}

- (void) updateButtons
{
	BOOL enabled = self.main.sync.ready && !self.main.sync.busy && [self.selectedItem[@"id"] longLongValue] > 0;
	self.editButton.enabled = enabled;
	self.deleteButton.enabled = enabled && self.main.sync.canDeleteNotebook;
}

- (void) tableViewSelectionDidChange:(NSNotification *)notification
{
	[self updateButtons];
}

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return self.items.count;
}

- (NSView *) tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
	MBNotebook* notebook = [MBNotebook notebookWithItem:self.items[row]];
	NSTextField* name = [NSTextField labelWithString:notebook.name];
	name.lineBreakMode = NSLineBreakByTruncatingTail;
	[name setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSUInteger n = [self.counts countForObject:notebook.notebookID];
	NSTextField* count = [NSTextField labelWithString:[NSString stringWithFormat:@"%lu %@", (unsigned long)n, n == 1 ? @"note" : @"notes"]];
	count.textColor = NSColor.secondaryLabelColor;
	count.font = [NSFont systemFontOfSize:12];
	NSStackView* cell = [NSStackView stackViewWithViews:@[[NSImageView imageViewWithImage:notebook.swatch], name, count]];
	cell.edgeInsets = NSEdgeInsetsMake(0, 8, 0, 10);
	[name setContentHuggingPriority:NSLayoutPriorityDefaultLow - 1 forOrientation:NSLayoutConstraintOrientationHorizontal];
	return cell;
}

- (void) signIn:(id)sender
{
	[self close];
	[self.app signIn:sender];
}

- (void) showError:(NSError *)error
{
	if (self.window.visible) {
		[[NSAlert alertWithError:error] beginSheetModalForWindow:self.window completionHandler:nil];
	}
}

- (void) addNotebook:(id)sender
{
	[self editItem:nil];
}

- (void) editNotebook:(id)sender
{
	if (self.editButton.enabled && (sender != self.table || self.table.clickedRow >= 0)) {
		[self editItem:self.selectedItem];
	}
}

- (void) editItem:(NSDictionary *)item
{
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = item ? @"Edit Notebook" : @"New Notebook";
	[alert addButtonWithTitle:item ? @"Save" : @"Create"];
	[alert addButtonWithTitle:@"Cancel"];
	NSTextField* name = [NSTextField textFieldWithString:item[@"title"] ?: @""];
	name.placeholderString = @"Notebook name";
	[name setAccessibilityLabel:@"Notebook name"];
	NSPopUpButton* color = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	[color setAccessibilityLabel:@"Notebook color"];
	MBNotebook* current = item ? [MBNotebook notebookWithItem:item] : nil;
	NSInteger match = -1;
	for (NSDictionary* preset in MBNotebook.colorPresets) {
		[color addItemWithTitle:preset[@"name"]];
		color.lastItem.rs_shouldShowImage = YES;
		color.lastItem.image = [MBNotebook swatchForColors:preset];
		color.lastItem.representedObject = preset;
		if (current && [current.lightColor isEqual:[MBNotebook colorFromHex:preset[@"light"]]] &&
			[current.darkColor isEqual:[MBNotebook colorFromHex:preset[@"dark"]]]) {
			match = color.numberOfItems - 1;
		}
	}
	if (item && match < 0) {
		[color addItemWithTitle:@"Current Color"];
		color.lastItem.rs_shouldShowImage = YES;
		color.lastItem.image = current.swatch;
		match = color.numberOfItems - 1;
	}
	[color selectItemAtIndex:item ? match : 0];
	NSGridView* form = [NSGridView gridViewWithViews:@[
		@[ [NSTextField labelWithString:@"Name"], name ],
		@[ [NSTextField labelWithString:@"Color"], color ]
	]];
	form.rowSpacing = 10;
	[form columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
	[form columnAtIndex:1].xPlacement = NSGridCellPlacementFill;
	[name.widthAnchor constraintEqualToConstant:210].active = YES;
	[form setFrameSize:form.fittingSize];
	alert.accessoryView = form;
	alert.window.initialFirstResponder = name;
	[alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
		if (result != NSAlertFirstButtonReturn || !self.main) {
			return;
		}
		// Only send fields the user changed, preserving custom colors and remote renames.
		NSDictionary* colors = color.indexOfSelectedItem == match ? nil : color.selectedItem.representedObject;
		NSString* newName = [name.stringValue isEqual:item[@"title"]] ? nil : name.stringValue;
		if (!newName && !colors) {
			return;
		}
		[self.main.sync saveNotebookID:item[@"id"] name:newName colors:colors completion:^(NSDictionary* response, NSError* error) {
			if (error) {
				[self showError:error];
			}
			else if (!item) {
				self.createdID = response[@"id"];
			}
		}];
	}];
}

- (void) deleteNotebook:(id)sender
{
	NSDictionary* item = self.selectedItem;
	if (!item || !self.deleteButton.enabled) {
		return;
	}
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = [NSString stringWithFormat:@"Delete “%@”?", item[@"title"]];
	alert.informativeText = @"This permanently deletes the notebook and all its notes from Micro.blog and your synced devices. Shared notes will also be removed from your blog.";
	[alert addButtonWithTitle:@"Cancel"];
	[alert addButtonWithTitle:@"Delete Notebook"].hasDestructiveAction = YES;
	[alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
		if (result == NSAlertSecondButtonReturn) {
			[self.main.sync deleteNotebookID:item[@"id"] completion:^(NSDictionary* response, NSError* error) {
				if (error) {
					[self showError:error];
				}
			}];
		}
	}];
}

@end
