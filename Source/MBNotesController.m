#import "MBAppDelegate.h"
#import "MBNotesController.h"
#import "MBNoteCell.h"
#import "MBSettingsController.h"

@interface MBNotesController ()
@property (strong) NSSearchToolbarItem* searchItem;
@property (strong) NSPopUpButton* notebookButton;
@property (strong) NSLayoutConstraint* notebookWidth;
@property (strong) NSNumber* selectedNotebookID;
@property (strong) MBSettingsController* settings;
@property (strong) NSTextField* statusLabel;
@property (strong) NSProgressIndicator* spinner;
@property (strong) NSMutableDictionary* windows;
@property (strong) NSArray* currentNotes;
@property (strong) NSArray* lastNotebooks;
@property (assign) BOOL isUpdatingNotesList;
@end

@implementation MBNotesController

- (instancetype) initWithStore:(MBNotesStore *)store
{
	NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 610)
		styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
		backing:NSBackingStoreBuffered defer:NO];
	self = [super initWithWindow:window];
	if (self) {
		_store = store;
		_windows = [NSMutableDictionary dictionary];
		window.title = @"Strata";
		window.titleVisibility = NSWindowTitleHidden;
		window.titlebarAppearsTransparent = YES;
		window.toolbarStyle = NSWindowToolbarStyleUnified;
		window.delegate = self;
		window.releasedWhenClosed = NO;
		window.contentMinSize = NSMakeSize(610, 360);
		[window center];
		[window setFrameAutosaveName:@"StrataMainWindow"];
		[self setupSplitView];
		NSToolbar* toolbar = [[NSToolbar alloc] initWithIdentifier:@"StrataToolbar"];
		toolbar.delegate = self;
		window.toolbar = toolbar;
		window.toolbar.displayMode = NSToolbarDisplayModeIconOnly;

		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(notesChanged:) name:MBNotesChanged object:store];
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(saveFailed:) name:MBNotesSaveFailed object:store];
		[self updateNotesList];
		[self updateStatus];
	}
	return self;
}

- (void) setupSplitView
{
	NSSplitViewController* split = [[NSSplitViewController alloc] init];
	split.splitView.vertical = YES;
	split.splitView.dividerStyle = NSSplitViewDividerStyleThin;
	NSViewController* sidebar = [[NSViewController alloc] init];
	sidebar.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 275, 610)];
	[self setupList:sidebar.view];
	NSSplitViewItem* item = [NSSplitViewItem sidebarWithViewController:sidebar];
	item.minimumThickness = 210;
	item.maximumThickness = 440;
	item.canCollapse = NO;
	item.allowsFullHeightLayout = YES;
	[split addSplitViewItem:item];

	_editor = [[MBEditorController alloc] initWithStore:self.store];
	NSSplitViewItem* detail = [NSSplitViewItem splitViewItemWithViewController:self.editor];
	detail.minimumThickness = 335;
	[split addSplitViewItem:detail];
	NSSize size = self.window.contentView.bounds.size;
	self.window.contentViewController = split;
	[self.window setContentSize:size];
	[split.splitView setPosition:275 ofDividerAtIndex:0];
	split.splitView.autosaveName = @"StrataSplitView";
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(resizeNotebookButton:) name:NSSplitViewDidResizeSubviewsNotification object:split.splitView];
}

- (void) resizeNotebookButton:(NSNotification *)notification
{
	NSSplitViewController* split = (id)self.window.contentViewController;
	CGFloat width = split.splitView.arrangedSubviews.firstObject.frame.size.width;
	// Leave room for the window controls so AppKit doesn't move the picker into overflow.
	self.notebookWidth.constant = MAX(86, MIN(240, width - 118));
}

- (void) setupList:(NSView *)sidebar
{
	_tableView = [[NSTableView alloc] init];
	_tableView.headerView = nil;
	_tableView.backgroundColor = NSColor.clearColor;
	_tableView.style = NSTableViewStyleSourceList;
	_tableView.rowHeight = 58;
	_tableView.intercellSpacing = NSMakeSize(0, 2);
	_tableView.allowsMultipleSelection = NO;
	_tableView.usesAutomaticRowHeights = NO;
	NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"Note"];
	column.resizingMask = NSTableColumnAutoresizingMask;
	[_tableView addTableColumn:column];
	_tableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
	_tableView.delegate = self;
	_tableView.dataSource = self;
	_tableView.target = self;
	_tableView.doubleAction = @selector(openRow:);
	NSScrollView* scroll = [[NSScrollView alloc] init];
	scroll.hasVerticalScroller = YES;
	scroll.drawsBackground = NO;
	scroll.documentView = _tableView;
	[_tableView sizeLastColumnToFit];

	self.statusLabel = [NSTextField labelWithString:@""];
	self.statusLabel.font = [NSFont systemFontOfSize:11];
	self.statusLabel.textColor = NSColor.secondaryLabelColor;
	self.statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
	self.spinner = [[NSProgressIndicator alloc] init];
	self.spinner.controlSize = NSControlSizeSmall;
	self.spinner.style = NSProgressIndicatorStyleSpinning;
	self.spinner.displayedWhenStopped = NO;

	for (NSView* view in @[scroll, self.statusLabel, self.spinner]) {
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[sidebar addSubview:view];
	}
	[NSLayoutConstraint activateConstraints:@[
		[scroll.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
		[scroll.topAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.topAnchor constant:8],
		[scroll.bottomAnchor constraintEqualToAnchor:self.statusLabel.topAnchor constant:-9],
		[self.statusLabel.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-11],
		[self.statusLabel.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:14],
		[self.statusLabel.trailingAnchor constraintEqualToAnchor:self.spinner.leadingAnchor constant:-6],
		[self.spinner.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-12],
		[self.spinner.centerYAnchor constraintEqualToAnchor:self.statusLabel.centerYAnchor],
		[self.spinner.widthAnchor constraintEqualToConstant:16], [self.spinner.heightAnchor constraintEqualToConstant:16]
	]];
}

- (NSArray *) toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
	return @[ @"Notebooks", NSToolbarSidebarTrackingSeparatorItemIdentifier, @"NewNote", NSToolbarFlexibleSpaceItemIdentifier, @"Account", @"Search" ];
}

- (NSArray *) toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
	return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (NSToolbarItem *) toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier willBeInsertedIntoToolbar:(BOOL)flag
{
	if ([identifier isEqual:@"Search"]) {
		NSSearchToolbarItem* search = [[NSSearchToolbarItem alloc] initWithItemIdentifier:identifier];
		search.label = @"Search Notes";
		search.preferredWidthForSearchField = 200;
		search.searchField.placeholderString = search.label;
		search.searchField.sendsSearchStringImmediately = YES;
		search.searchField.target = self;
		search.searchField.action = @selector(search:);
		self.searchItem = search;
		return search;
	}

	NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
	if ([identifier isEqual:@"Notebooks"]) {
		item.label = @"Notebooks";
		self.notebookButton = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
		self.notebookButton.target = self;
		self.notebookButton.action = @selector(notebookChanged:);
		self.notebookButton.bezelStyle = NSBezelStyleToolbar;
		self.notebookButton.cell.lineBreakMode = NSLineBreakByTruncatingTail;
		[self.notebookButton setAccessibilityLabel:@"Notebook"];
		[self.notebookButton setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
		self.notebookWidth = [self.notebookButton.widthAnchor constraintEqualToConstant:150];
		[self resizeNotebookButton:nil];
		self.notebookWidth.active = YES;
		[self updateNotebooks];
		item.view = self.notebookButton;
	}
	else if ([identifier isEqual:@"Account"] && !self.store.username.length) {
		item.label = @"Sign in to Micro.blog";
		NSButton* button = [NSButton buttonWithTitle:item.label target:NSApp.delegate action:@selector(signIn:)];
		button.bezelStyle = NSBezelStyleToolbar;
		[button sizeToFit];
		item.view = button;
	}
	else if ([identifier isEqual:@"Account"]) {
		item.label = @"Sync";
		item.image = [NSImage imageWithSystemSymbolName:@"arrow.triangle.2.circlepath" accessibilityDescription:@"Sync Notes"];
		item.action = @selector(syncNow:);
		item.target = NSApp.delegate;
		item.toolTip = [NSString stringWithFormat:@"Sync with @%@", self.store.username];
	}
	else if ([identifier isEqual:@"NewNote"]) {
		item.label = @"New Note";
		item.toolTip = @"New Note (⌘N)";
		item.image = [NSImage imageWithSystemSymbolName:@"square.and.pencil" accessibilityDescription:@"New Note"];
		item.target = self;
		item.action = @selector(newNote:);
	}
	else {
		return nil;
	}
	return item;
}

- (void) setSync:(MBNotesSync *)sync
{
	_sync = sync;
	__weak typeof(self) weak_self = self;
	sync.stateChanged = ^{
		[weak_self updateStatus];
	};
	NSToolbar* toolbar = self.window.toolbar;
	NSInteger index = [toolbar.items indexOfObjectPassingTest:^BOOL(NSToolbarItem* item, NSUInteger idx, BOOL* stop) {
		return [item.itemIdentifier isEqual:@"Account"];
	}];
	if (index != NSNotFound) {
		[toolbar removeItemAtIndex:index];
		[toolbar insertItemWithItemIdentifier:@"Account" atIndex:index];
	}
	[self updateStatus];
}

- (void) updateStatus
{
	NSString* status = self.store.username.length ? [@"@" stringByAppendingString:self.store.username] : @"On My Mac";
	if (self.sync.busy) {
		[self.spinner startAnimation:nil];
		status = @"Syncing…";
	}
	else {
		[self.spinner stopAnimation:nil];
	}
	NSError* error = self.store.saveError ?: self.sync.error;
	if (error) {
		status = self.store.saveError ? @"Unable to save" : @"Sync paused";
		status = [status stringByAppendingFormat:@" · %@", error.localizedDescription];
	}
	self.statusLabel.stringValue = [NSString stringWithFormat:@"%lu %@  ·  %@", (unsigned long)self.currentNotes.count, self.currentNotes.count == 1 ? @"note" : @"notes", status];
	self.statusLabel.toolTip = self.statusLabel.stringValue;
	[self.settings updateStatus];
}

- (void) updateNotebooks
{
	if (self.lastNotebooks == self.store.notebooks && self.notebookButton.numberOfItems) {
		return;
	}
	self.lastNotebooks = self.store.notebooks;
	[self.notebookButton removeAllItems];
	[self.notebookButton addItemWithTitle:@"All Notes"];
	for (NSDictionary* item in self.store.notebooks) {
		NSMenuItem* entry = [[NSMenuItem alloc] initWithTitle:item[@"title"] action:NULL keyEquivalent:@""];
		entry.representedObject = item[@"id"];
		entry.image = [MBNotebook notebookWithItem:item].swatch;
		[self.notebookButton.menu addItem:entry];
	}
	[self.notebookButton.menu addItem:NSMenuItem.separatorItem];
	[self.notebookButton.menu addItemWithTitle:@"Manage Notebooks…" action:NULL keyEquivalent:@""];
	[self restoreNotebookSelection];
}

- (void) restoreNotebookSelection
{
	NSInteger index = self.selectedNotebookID ? [self.notebookButton indexOfItemWithRepresentedObject:self.selectedNotebookID] : 0;
	[self.notebookButton selectItemAtIndex:index < 0 ? 0 : index];
	self.selectedNotebookID = self.notebookButton.selectedItem.representedObject;
	self.editor.selectedNotebookID = self.selectedNotebookID;
	self.notebookButton.toolTip = self.notebookButton.titleOfSelectedItem;
}

- (void) updateNotesList
{
	[self updateNotebooks];
	MBNote* selected = self.editor.note;
	NSString* search = self.searchItem.searchField.stringValue;
	NSNumber* notebook_id = self.selectedNotebookID;
	NSMutableArray* results = [NSMutableArray array];
	for (MBNote* note in self.store.notes) {
		if (!note.isDeleted && (!notebook_id || [notebook_id isEqual:note.notebookID]) &&
			(!search.length || [note.text localizedCaseInsensitiveContainsString:search])) {
			[results addObject:note];
		}
	}
	[results sortUsingComparator:^NSComparisonResult(MBNote* a, MBNote* b) {
		return [b.updatedAt compare:a.updatedAt];
	}];
	if (!selected && !self.currentNotes.count && results.count && !search.length) {
		selected = results.firstObject;
	}
	self.currentNotes = results;

	// Never let table reload notifications detach the editor during a sync.
	self.isUpdatingNotesList = YES;
	[self.tableView reloadData];
	NSUInteger row = [results indexOfObjectIdenticalTo:selected];
	if (row != NSNotFound) {
		[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
	}
	else {
		[self.tableView deselectAll:nil];
	}
	self.isUpdatingNotesList = NO;
	self.editor.note = row == NSNotFound ? nil : selected;
	[self updateStatus];
}

- (void) notesChanged:(NSNotification *)notification
{
	MBNote* note = notification.userInfo[@"note"];
	if (!note || note.isDeleted) {
		for (NSWindowController* controller in self.windows.allValues) {
			MBEditorController* editor = (MBEditorController *)controller.contentViewController;
			if (editor.note.isDeleted) {
				[controller close];
			}
			else {
				controller.window.title = editor.note.title;
			}
		}
	}
	if (note && !note.isDeleted) {
		NSWindowController* controller = self.windows[note.localID];
		controller.window.title = note.title;
		NSUInteger row = [self.currentNotes indexOfObjectIdenticalTo:note];
		if (row != NSNotFound) {
			MBNoteCell* cell = [self.tableView viewAtColumn:0 row:row makeIfNecessary:NO];
			[cell setupWithNote:note];
			return;
		}
	}
	[self updateNotesList];
}

- (void) saveFailed:(NSNotification *)notification
{
	[self updateStatus];
}

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return self.currentNotes.count;
}

- (NSView *) tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
	MBNoteCell* cell = [tableView makeViewWithIdentifier:@"NoteCell" owner:self];
	if (!cell) {
		cell = [[MBNoteCell alloc] initWithFrame:NSMakeRect(0, 0, column.width, 58)];
		cell.identifier = @"NoteCell";
	}
	[cell setupWithNote:self.currentNotes[row]];
	return cell;
}

- (void) tableViewSelectionDidChange:(NSNotification *)notification
{
	if (!self.isUpdatingNotesList) {
		NSInteger row = self.tableView.selectedRow;
		self.editor.note = (row >= 0 && row < self.currentNotes.count) ? self.currentNotes[row] : nil;
	}
}

- (void) notebookChanged:(id)sender
{
	if (self.notebookButton.selectedItem == self.notebookButton.lastItem) {
		[self restoreNotebookSelection];
		[self showSettings:nil];
		return;
	}
	[self selectNotebookID:self.notebookButton.selectedItem.representedObject];
}

- (void) selectNotebookID:(NSNumber *)notebookID
{
	self.selectedNotebookID = notebookID;
	[self restoreNotebookSelection];
	[self updateNotesList];
}

- (void) showSettings:(id)sender
{
	if (!self.settings) {
		self.settings = [[MBSettingsController alloc] initWithMainController:self];
	}
	[self.settings showWindow:sender];
}

- (void) search:(id)sender
{
	[self updateNotesList];
}

- (void) focusSearch:(id)sender
{
	[self showWindow:nil];
	[self.searchItem beginSearchInteraction];
}

- (void) newNote:(id)sender
{
	[self showWindow:nil];
	self.searchItem.searchField.stringValue = @"";
	MBNote* note = [self.store newNoteInNotebook:self.selectedNotebookID];
	self.editor.note = note;
	[self updateNotesList];
	[self.tableView scrollRowToVisible:self.tableView.selectedRow];
	[self.window makeFirstResponder:self.editor.textView];
}

- (void) openRow:(id)sender
{
	NSInteger row = sender == self.tableView ? self.tableView.clickedRow : -1;
	if (row < 0) {
		row = self.tableView.selectedRow;
	}
	if (row < 0 || row >= self.currentNotes.count) {
		return;
	}
	MBNote* note = self.currentNotes[row];
	NSWindowController* controller = self.windows[note.localID];
	if (!controller) {
		MBEditorController* editor = [[MBEditorController alloc] initWithStore:self.store];
		editor.note = note;
		NSWindow* window = [NSWindow windowWithContentViewController:editor];
		[window setContentSize:NSMakeSize(550, 510)];
		window.styleMask |= NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable;
		window.releasedWhenClosed = NO;
		window.delegate = self;
		window.title = note.title;
		window.contentMinSize = NSMakeSize(320, 220);
		[window center];
		controller = [[NSWindowController alloc] initWithWindow:window];
		controller.shouldCascadeWindows = YES;
		self.windows[note.localID] = controller;
	}
	[controller showWindow:nil];
	[controller.window makeFirstResponder:((MBEditorController *)controller.contentViewController).textView];
}

- (void) deleteNote:(id)sender
{
	NSWindow* window = NSApp.keyWindow ?: self.window;
	MBEditorController* editor = [window.contentViewController isKindOfClass:MBEditorController.class] ? (id)window.contentViewController : self.editor;
	MBNote* note = editor.note;
	if (!note) {
		return;
	}
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = [NSString stringWithFormat:@"Delete “%@”?", note.title];
	alert.informativeText = note.noteID || (self.store.username.length && note.needsSync) ? @"This also removes the note from Micro.blog when you sync." : @"This removes the note from this Mac.";
	[alert addButtonWithTitle:@"Delete"];
	[alert addButtonWithTitle:@"Cancel"];
	[alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
		if (result == NSAlertFirstButtonReturn) {
			[self.store deleteNote:note];
		}
	}];
}

- (void) windowWillClose:(NSNotification *)notification
{
	NSWindow* window = notification.object;
	if (window != self.window) {
		MBEditorController* editor = (id)window.contentViewController;
		[self.windows removeObjectForKey:editor.note.localID];
	}
	[self.store flush];
}

- (void) closeEditors
{
	[self.settings close];
	self.settings = nil;
	for (NSWindowController* editor in self.windows.allValues) {
		[editor close];
	}
}

@end
