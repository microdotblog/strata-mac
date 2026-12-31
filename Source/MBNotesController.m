#import "MBAppDelegate.h"
#import "MBAudioNoteController.h"
#import "MBNotesController.h"
#import "MBNoteCell.h"
#import "MBSettingsController.h"
#import "MBVersionsController.h"
#import "MMMarkdown.h"
#import "NSMenuItem+RSCore.h"

@interface MBNotesTableView : NSTableView
@end

@implementation MBNotesTableView

- (void) keyDown:(NSEvent *)event
{
	NSEventModifierFlags modifiers = NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift;
	NSString* characters = event.charactersIgnoringModifiers;
	unichar key = characters.length == 1 ? [characters characterAtIndex:0] : 0;
	if (!(event.modifierFlags & modifiers) && (key == NSCarriageReturnCharacter || key == NSEnterCharacter)) {
		// Use the keyboard selection even if a different row was clicked last.
		[NSApp sendAction:self.doubleAction to:self.target from:nil];
		return;
	}
	[super keyDown:event];
}

@end

@interface MBNotesController () <NSMenuItemValidation, NSSearchFieldDelegate>
@property (strong) MBVersionsController* versions;
@property (strong) NSMutableSet<MBAudioNoteController*>* audioNotes;
@property (strong) NSSearchToolbarItem* searchItem;
@property (strong) NSPopUpButton* notebookButton;
@property (weak) NSMenu* noteMenu;
@property (strong) NSLayoutConstraint* notebookWidth;
@property (strong) NSNumber* selectedNotebookID;
@property (strong) MBSettingsController* settings;
@property (strong) NSProgressIndicator* spinner;
@property (strong) NSMutableDictionary* windows;
@property (strong) NSArray* currentNotes;
@property (strong) NSURL* dragFolder;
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
		_viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
		_windows = [NSMutableDictionary dictionary];
		_audioNotes = [NSMutableSet set];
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
		// Removing Sign In must not change another window's toolbar.
		NSToolbar* toolbar = [[NSToolbar alloc] initWithIdentifier:NSUUID.UUID.UUIDString];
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

- (void) saveSession
{
	NSMutableDictionary* session = [NSMutableDictionary dictionary];
	session[@"notebook"] = self.selectedNotebookID;
	MBNotesTextView* text = self.editor.textView;
	if (self.editor.note && !self.editor.note.isDeleted) {
		session[@"note"] = self.editor.note.localID;
		session[@"location"] = @(text.selectedRange.location);
		session[@"length"] = @(text.selectedRange.length);
		session[@"scroll"] = @(text.enclosingScrollView.contentView.bounds.origin.y);
		session[@"editing"] = @(self.window.firstResponder == text);
	}
	[self.store saveEditorSession:session];
}

- (void) restoreSession
{
	NSDictionary* session = self.store.editorSession;
	if (!session.count) {
		return;
	}
	// The local ID survives a first upload, a notebook move, and a server ID change.
	MBNote* saved = nil;
	for (MBNote* note in self.store.notes) {
		if (!note.isDeleted && [note.localID isEqual:session[@"note"]]) {
			saved = note;
			break;
		}
	}
	[self selectNotebookID:saved ? saved.notebookID : session[@"notebook"]];
	NSUInteger row = saved ? [self.currentNotes indexOfObjectIdenticalTo:saved] : NSNotFound;
	if (row == NSNotFound) {
		return;
	}
	[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
	[self.tableView scrollRowToVisible:row];
	[self.window layoutIfNeeded];
	MBNotesTextView* text = self.editor.textView;
	if ([session[@"editing"] boolValue]) {
		[self.window makeFirstResponder:text];
	}
	NSUInteger start = MIN([session[@"location"] unsignedIntegerValue], text.string.length);
	NSUInteger length = MIN([session[@"length"] unsignedIntegerValue], text.string.length - start);
	text.selectedRange = NSMakeRange(start, length);
	[text.layoutManager ensureLayoutForTextContainer:text.textContainer];
	NSScrollView* scroll = text.enclosingScrollView;
	NSClipView* clip = scroll.contentView;
	NSRect bounds = clip.bounds;
	bounds.origin.y = [session[@"scroll"] doubleValue];
	[clip scrollToPoint:[clip constrainBoundsRect:bounds].origin];
	[scroll reflectScrolledClipView:clip];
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
	// Leave room for the window controls, the spinner and the sidebar margins.
	self.notebookWidth.constant = MAX(74, width - 140);
}

- (void) setupList:(NSView *)sidebar
{
	_tableView = [[MBNotesTableView alloc] init];
	_tableView.headerView = nil;
	_tableView.backgroundColor = NSColor.clearColor;
	_tableView.style = NSTableViewStyleSourceList;
	_tableView.rowHeight = 58;
	_tableView.intercellSpacing = NSMakeSize(0, 2);
	_tableView.allowsMultipleSelection = NO;
	[_tableView setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
	[_tableView setDraggingSourceOperationMask:NSDragOperationNone forLocal:YES];
	_tableView.usesAutomaticRowHeights = NO;
	NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"Note"];
	column.resizingMask = NSTableColumnAutoresizingMask;
	[_tableView addTableColumn:column];
	_tableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
	_tableView.delegate = self;
	_tableView.dataSource = self;
	_tableView.target = self;
	_tableView.doubleAction = @selector(openRow:);
	_tableView.menu = [[NSMenu alloc] initWithTitle:@"Note"];
	[self configureNoteMenu:_tableView.menu];
	NSScrollView* scroll = [[NSScrollView alloc] init];
	scroll.hasVerticalScroller = YES;
	scroll.drawsBackground = NO;
	scroll.documentView = _tableView;
	[_tableView sizeLastColumnToFit];

	scroll.translatesAutoresizingMaskIntoConstraints = NO;
	[sidebar addSubview:scroll];
	[NSLayoutConstraint activateConstraints:@[
		[scroll.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
		[scroll.topAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.topAnchor constant:8],
		[scroll.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor]
	]];
}

- (NSArray *) toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
	NSMutableArray* items = [@[ @"Notebooks", NSToolbarSidebarTrackingSeparatorItemIdentifier, @"NewNote" ] mutableCopy];
	if (self.sync.client.usingAI) {
		[items addObject:@"DictateNote"];
	}
	[items addObject:NSToolbarFlexibleSpaceItemIdentifier];
	if (!self.store.username.length) {
		[items addObject:@"Account"];
	}
	[items addObject:@"Search"];
	return items;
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
		search.searchField.placeholderString = @"Search";
		search.searchField.sendsSearchStringImmediately = YES;
		search.searchField.delegate = self;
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
		self.notebookButton.imagePosition = NSImageLeft;
		self.notebookButton.cell.lineBreakMode = NSLineBreakByTruncatingTail;
		[self.notebookButton setAccessibilityLabel:@"Notebook"];
		[self.notebookButton setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
		self.notebookWidth = [self.notebookButton.widthAnchor constraintEqualToConstant:150];
		[self resizeNotebookButton:nil];
		self.spinner = [[NSProgressIndicator alloc] init];
		self.spinner.controlSize = NSControlSizeSmall;
		self.spinner.style = NSProgressIndicatorStyleSpinning;
		self.spinner.displayedWhenStopped = NO;
		NSView* controls = [[NSView alloc] init];
		self.notebookButton.translatesAutoresizingMaskIntoConstraints = NO;
		self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
		[controls addSubview:self.notebookButton];
		[controls addSubview:self.spinner];
		[NSLayoutConstraint activateConstraints:@[
			self.notebookWidth,
			[self.notebookButton.leadingAnchor constraintEqualToAnchor:controls.leadingAnchor],
			[self.notebookButton.topAnchor constraintEqualToAnchor:controls.topAnchor],
			[self.notebookButton.bottomAnchor constraintEqualToAnchor:controls.bottomAnchor],
			[self.spinner.leadingAnchor constraintEqualToAnchor:self.notebookButton.trailingAnchor constant:12],
			[self.spinner.trailingAnchor constraintEqualToAnchor:controls.trailingAnchor],
			[self.spinner.centerYAnchor constraintEqualToAnchor:controls.centerYAnchor],
			[self.spinner.widthAnchor constraintEqualToConstant:16],
			[self.spinner.heightAnchor constraintEqualToConstant:16]
		]];
		[self updateNotebooks];
		item.view = controls;
	}
	else if ([identifier isEqual:@"Account"] && !self.store.username.length) {
		item.label = @"Sign in to Micro.blog";
		NSButton* button = [NSButton buttonWithTitle:item.label target:NSApp.delegate action:@selector(signIn:)];
		button.bezelStyle = NSBezelStyleToolbar;
		NSImage* logo = [[NSImage imageNamed:@"Microblog"] copy];
		logo.size = NSMakeSize(18, 18);
		button.image = logo;
		button.imagePosition = NSImageLeft;
		[button sizeToFit];
		item.view = button;
	}
	else if ([identifier isEqual:@"NewNote"]) {
		item.label = @"New Note";
		item.toolTip = @"New Note (⌘N)";
		item.image = [NSImage imageWithSystemSymbolName:@"square.and.pencil" accessibilityDescription:@"New Note"];
		item.target = self;
		item.action = @selector(newNote:);
	}
	else if ([identifier isEqual:@"DictateNote"]) {
		item.label = @"Dictate Note";
		item.toolTip = item.label;
		item.image = [NSImage imageWithSystemSymbolName:@"microphone" accessibilityDescription:item.label]
			?: [NSImage imageWithSystemSymbolName:@"mic" accessibilityDescription:item.label];
		item.target = self;
		item.action = @selector(dictateNote:);
	}
	else {
		return nil;
	}
	return item;
}

- (void) setSync:(MBNotesSync *)sync
{
	[self cancelAudioNotes];
	[self.versions dismiss:nil];
	_sync.client.dictationAccessChanged = nil;
	_sync = sync;
	__weak typeof(self) weak_self = self;
	sync.client.dictationAccessChanged = ^{
		[weak_self updateDictationButton];
	};
	[self updateDictationButton];
	sync.stateChanged = ^{
		[weak_self updateStatus];
	};
	if (self.store.username.length) {
		NSToolbar* toolbar = self.window.toolbar;
		NSUInteger index = [[toolbar.items valueForKey:@"itemIdentifier"] indexOfObject:@"Account"];
		if (index != NSNotFound) {
			[toolbar removeItemAtIndex:index];
		}
	}
	[self updateStatus];
}

- (void) updateDictationButton
{
	NSToolbar* toolbar = self.window.toolbar;
	NSArray* identifiers = [toolbar.items valueForKey:@"itemIdentifier"];
	NSUInteger index = [identifiers indexOfObject:@"DictateNote"];
	if (!self.sync.client.usingAI) {
		if (index != NSNotFound) {
			[toolbar removeItemAtIndex:index];
		}
	}
	else if (index == NSNotFound) {
		NSUInteger newNote = [identifiers indexOfObject:@"NewNote"];
		if (newNote != NSNotFound) {
			[toolbar insertItemWithItemIdentifier:@"DictateNote" atIndex:newNote + 1];
		}
	}
}

- (void) updateStatus
{
	BOOL transcribing = NO;
	for (MBAudioNoteController* audio in self.audioNotes) {
		transcribing |= audio.isProcessing;
	}
	if (self.sync.busy || self.sync.savingDraft || transcribing) {
		self.spinner.toolTip = transcribing ? @"Transcribing audio…" : (self.sync.savingDraft ? @"Saving draft…" : @"Syncing…");
		[self.spinner setAccessibilityLabel:self.spinner.toolTip];
		[self.spinner startAnimation:nil];
	}
	else {
		[self.spinner stopAnimation:nil];
		self.spinner.toolTip = nil;
	}
	[self.settings updateStatus];
}

- (void) updateNotebooks
{
	if (self.lastNotebooks == self.store.notebooks && self.notebookButton.numberOfItems) {
		return;
	}
	self.lastNotebooks = self.store.notebooks;
	[self.notebookButton removeAllItems];
	NSArray* books = self.store.notebooks;
	if (!self.store.defaultNotebookID) {
		// Keep local notes separate from imported folders until the first sync.
		books = [@[ @{ @"title": @"Notebook" } ] arrayByAddingObjectsFromArray:books];
	}
	for (NSDictionary* item in books) {
		NSMenuItem* entry = [[NSMenuItem alloc] initWithTitle:item[@"title"] action:NULL keyEquivalent:@""];
		entry.representedObject = item[@"id"];
		entry.rs_shouldShowImage = YES;
		entry.image = [MBNotebook notebookWithItem:item].swatch;
		[self.notebookButton.menu addItem:entry];
	}
	[self.notebookButton.menu addItem:NSMenuItem.separatorItem];
	[self.notebookButton.menu addItemWithTitle:@"Manage Notebooks…" action:NULL keyEquivalent:@""];

	// Keep shortcuts registered even before the View menu is opened.
	[self.viewMenu removeAllItems];
	for (NSInteger i = 0; i < books.count; i++) {
		NSMenuItem* source = [self.notebookButton itemAtIndex:i];
		NSString* key = i < 9 ? @(i + 1).stringValue : @"";
		NSMenuItem* item = [self.viewMenu addItemWithTitle:source.title action:@selector(chooseNotebook:) keyEquivalent:key];
		item.target = self;
		item.representedObject = source.representedObject;
		item.rs_shouldShowImage = YES;
		item.image = source.image;
	}
	[self.viewMenu addItem:NSMenuItem.separatorItem];
	[self.viewMenu addItemWithTitle:@"Preview" action:@selector(togglePreview:) keyEquivalent:@"P"].target = self;
	[self updateMoveMenu:self.tableView.menu];
	[self updateMoveMenu:self.noteMenu];
	[self restoreNotebookSelection];
}

- (void) restoreNotebookSelection
{
	NSInteger index = self.selectedNotebookID ? [self.notebookButton indexOfItemWithRepresentedObject:self.selectedNotebookID] : -1;
	if (index < 0) {
		NSNumber* defaultID = self.store.defaultNotebookID;
		index = defaultID ? [self.notebookButton indexOfItemWithRepresentedObject:defaultID] : 0;
	}
	[self.notebookButton selectItemAtIndex:index];
	self.selectedNotebookID = self.notebookButton.selectedItem.representedObject;
	self.editor.selectedNotebookID = self.selectedNotebookID;
	self.notebookButton.toolTip = self.notebookButton.titleOfSelectedItem;
	NSMenuItem* selected = [self.viewMenu itemAtIndex:index];
	for (NSMenuItem* item in self.viewMenu.itemArray) {
		if (item.action == @selector(chooseNotebook:)) {
			item.state = item == selected ? NSControlStateValueOn : NSControlStateValueOff;
		}
	}
}

static NSComparisonResult CompareNotes(MBNote* a, MBNote* b)
{
	if (a.isPinned != b.isPinned) {
		return a.isPinned ? NSOrderedAscending : NSOrderedDescending;
	}
	return [b.updatedAt compare:a.updatedAt];
}

- (void) updateNotesList
{
	[self updateNotebooks];
	NSString* search = self.searchItem.searchField.stringValue;
	NSNumber* defaultID = self.store.defaultNotebookID;
	NSMutableArray* results = [NSMutableArray array];
	for (MBNote* note in self.store.notes) {
		NSNumber* notebookID = note.notebookID ?: defaultID;
		if (!note.isDeleted && (notebookID == self.selectedNotebookID || [notebookID isEqual:self.selectedNotebookID]) &&
			(!search.length || [note.text localizedCaseInsensitiveContainsString:search])) {
			[results addObject:note];
		}
	}
	[self sortAndDisplayNotes:results];
}

- (void) sortAndDisplayNotes:(NSMutableArray *)results
{
	MBNote* selected = self.editor.note;
	NSString* search = self.searchItem.searchField.stringValue;
	[results sortUsingComparator:^NSComparisonResult(MBNote* a, MBNote* b) {
		return CompareNotes(a, b);
	}];
	NSUInteger row = [results indexOfObjectIdenticalTo:selected];
	if (row == NSNotFound && results.count && !search.length && (selected || !self.currentNotes.count)) {
		selected = results.firstObject;
		row = 0;
	}
	self.currentNotes = results;

	// Never let table reload notifications detach the editor during a sync.
	self.isUpdatingNotesList = YES;
	[self.tableView reloadData];
	if (row != NSNotFound) {
		[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
	}
	else {
		[self.tableView deselectAll:nil];
	}
	self.isUpdatingNotesList = NO;
	self.editor.note = row == NSNotFound ? nil : selected;
	self.editor.searchText = search;
	for (NSWindowController* window in self.windows.allValues) {
		MBEditorController* editor = (id)window.contentViewController;
		editor.searchText = search.length && [results containsObject:editor.note] ? search : nil;
	}
	[self updateStatus];
}

- (void) notesChanged:(NSNotification *)notification
{
	if ([self.selectedNotebookID isEqual:notification.userInfo[@"localNotebook"]]) {
		self.selectedNotebookID = notification.userInfo[@"serverNotebook"];
	}
	if (self.versions && !self.versions.isCurrent) {
		[self.versions dismiss:nil];
	}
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
			// Only resort when the edited row actually moves. Avoid reloading on every keystroke.
			if ((row > 0 && CompareNotes(note, self.currentNotes[row - 1]) == NSOrderedAscending) ||
				(row + 1 < self.currentNotes.count && CompareNotes(note, self.currentNotes[row + 1]) == NSOrderedDescending)) {
				BOOL selected = self.editor.note == note;
				// Keep the editor attached even if this keystroke erased the search match.
				[self sortAndDisplayNotes:[self.currentNotes mutableCopy]];
				if (selected && self.tableView.selectedRow >= 0) {
					[self.tableView scrollRowToVisible:self.tableView.selectedRow];
				}
				return;
			}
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

- (id<NSPasteboardWriting>) tableView:(NSTableView *)tableView pasteboardWriterForRow:(NSInteger)row
{
	if (row < 0 || row >= self.currentNotes.count) {
		return nil;
	}
	MBNote* note = self.currentNotes[row];
	if (note.isDeleted || !note.text.length) {
		return nil;
	}
	// The Dock needs a file URL. Give it a snapshot, never the managed note.
	NSFileManager* files = NSFileManager.defaultManager;
	NSURL* folder = [files URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask appropriateForURL:files.temporaryDirectory create:YES error:NULL];
	if (!folder) {
		return nil;
	}
	NSURL* url = [folder URLByAppendingPathComponent:@"Note.md"];
	if (![note.text writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
		[files removeItemAtURL:folder error:NULL];
		return nil;
	}
	self.dragFolder = folder;
	return url;
}

- (void) tableView:(NSTableView *)tableView draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation
{
	NSURL* folder = self.dragFolder;
	self.dragFolder = nil;
	if (!folder) {
		return;
	}
	if (operation == NSDragOperationNone) {
		[NSFileManager.defaultManager removeItemAtURL:folder error:NULL];
		return;
	}
	// Allow time for a receiving app to launch and open the file.
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		[NSFileManager.defaultManager removeItemAtURL:folder error:NULL];
	});
}

- (void) tableViewSelectionDidChange:(NSNotification *)notification
{
	if (!self.isUpdatingNotesList) {
		NSInteger row = self.tableView.selectedRow;
		self.editor.note = (row >= 0 && row < self.currentNotes.count) ? self.currentNotes[row] : nil;
	}
}

- (MBNote *) focusedListNote
{
	NSInteger row = self.tableView.selectedRow;
	if (self.activeNoteWindow != self.window || self.window.firstResponder != self.tableView || self.window.attachedSheet ||
		row < 0 || row >= self.currentNotes.count) {
		return nil;
	}
	MBNote* note = self.currentNotes[row];
	return note.isDeleted ? nil : note;
}

- (void) copySelectedNoteToPasteboard:(NSPasteboard *)pasteboard asHTML:(BOOL)html
{
	NSString* text = self.focusedListNote.text;
	if (!text) {
		return;
	}
	if (html) {
		MMMarkdownExtensions extensions = MMMarkdownExtensionsFencedCodeBlocks | MMMarkdownExtensionsTables | MMMarkdownExtensionsStrikethroughs;
		text = [MMMarkdown HTMLStringWithMarkdown:text extensions:extensions error:NULL];
		if (!text) {
			NSBeep();
			return;
		}
	}
	[pasteboard clearContents];
	[pasteboard setString:text forType:NSPasteboardTypeString];
}

- (void) copy:(id)sender
{
	[self copySelectedNoteToPasteboard:NSPasteboard.generalPasteboard asHTML:NO];
}

- (void) copyHTML:(id)sender
{
	[self copySelectedNoteToPasteboard:NSPasteboard.generalPasteboard asHTML:YES];
}

- (void) updateMoveMenu:(NSMenu *)menu
{
	NSMenu* destinations = [menu itemWithTitle:@"Move to Notebook"].submenu;
	if (!destinations) {
		return;
	}
	[destinations removeAllItems];
	for (NSMenuItem* source in self.viewMenu.itemArray) {
		if (source.action != @selector(chooseNotebook:)) {
			continue;
		}
		NSMenuItem* item = [destinations addItemWithTitle:source.title action:@selector(moveToNotebook:) keyEquivalent:@""];
		item.target = self;
		item.rs_shouldShowImage = YES;
		item.image = source.image;
		// Zero denotes the local default notebook before first sync.
		item.tag = [source.representedObject integerValue];
	}
}

- (void) configureNoteMenu:(NSMenu *)menu
{
	if (menu != self.tableView.menu) {
		self.noteMenu = menu;
	}
	[menu removeAllItems];
	[menu addItemWithTitle:@"Pin to Top" action:@selector(togglePin:) keyEquivalent:@""];
	[menu addItemWithTitle:@"Versions…" action:@selector(viewVersions:) keyEquivalent:@""].image = [NSImage imageWithSystemSymbolName:@"clock.arrow.circlepath" accessibilityDescription:nil];
	NSMenuItem* move = [menu addItemWithTitle:@"Move to Notebook" action:NULL keyEquivalent:@""];
	move.image = [NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil];
	move.submenu = [[NSMenu alloc] initWithTitle:move.title];
	[self updateMoveMenu:menu];
	if (menu == self.tableView.menu) {
		[menu addItemWithTitle:@"Preview" action:@selector(togglePreview:) keyEquivalent:@"P"];
	}
	[menu addItem:NSMenuItem.separatorItem];
	[menu addItemWithTitle:@"New Post…" action:@selector(startNewPost:) keyEquivalent:@""].image = [NSImage imageWithSystemSymbolName:@"square.and.pencil" accessibilityDescription:nil];
	[menu addItemWithTitle:@"Save as Draft Post" action:@selector(saveDraftPost:) keyEquivalent:@""].image = [NSImage imageWithSystemSymbolName:@"doc.badge.plus" accessibilityDescription:nil];
	[menu addItem:NSMenuItem.separatorItem];
	[menu addItemWithTitle:@"Share…" action:@selector(changeSharing:) keyEquivalent:@""];
	NSURL* browser = [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:@"https://micro.blog/"]];
	NSString* name = browser.lastPathComponent.stringByDeletingPathExtension;
	NSString* open = name.length ? [@"Open in " stringByAppendingString:name] : @"Open in Browser";
	[menu addItemWithTitle:open action:@selector(openInBrowser:) keyEquivalent:@""].image = [NSImage imageWithSystemSymbolName:@"safari" accessibilityDescription:nil];
	[menu addItemWithTitle:@"Copy Link" action:@selector(copyLink:) keyEquivalent:@""].image = [NSImage imageWithSystemSymbolName:@"link" accessibilityDescription:nil];
	if (menu == self.tableView.menu) {
		[menu addItem:NSMenuItem.separatorItem];
		[menu addItemWithTitle:@"Duplicate Note" action:@selector(duplicateNote:) keyEquivalent:@"d"];
		[menu addItemWithTitle:@"Delete Note" action:@selector(deleteNote:) keyEquivalent:@""].image = [NSImage imageWithSystemSymbolName:@"trash" accessibilityDescription:nil];
	}
	for (NSMenuItem* item in menu.itemArray) {
		if (!item.isSeparatorItem) {
			item.target = self;
		}
	}
	[menu update];
}

- (NSWindow *) activeNoteWindow
{
	return NSApp.keyWindow ?: (self.window.isVisible ? self.window : nil);
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(copy:) || item.action == @selector(copyHTML:)) {
		return self.focusedListNote != nil;
	}
	if (item.action == @selector(chooseNotebook:) || item.menu == self.notebookButton.menu) {
		return !self.window.attachedSheet;
	}
	NSWindow* window = self.activeNoteWindow;
	MBNote* note = nil;
	BOOL moving = item.action == @selector(moveToNotebook:);
	BOOL contextual = (moving ? item.menu.supermenu : item.menu) == self.tableView.menu;
	if (contextual) {
		NSInteger row = self.tableView.clickedRow;
		if (row >= 0 && row < self.currentNotes.count) {
			note = self.currentNotes[row];
		}
	}
	else if (window == self.window) {
		note = self.editor.note;
	}
	else if ([window.contentViewController isKindOfClass:MBEditorController.class]) {
		note = [(MBEditorController *)window.contentViewController note];
	}
	// Bind the action to this note rather than looking up its row after a refresh.
	item.representedObject = note;
	BOOL available = note && !note.isDeleted;
	if (item.action == @selector(togglePreview:)) {
		MBEditorController* editor = contextual || window == self.window ? self.editor : (id)window.contentViewController;
		item.state = available && editor.note == note && editor.previewing ? NSControlStateValueOn : NSControlStateValueOff;
		return available && !(contextual ? self.window : window).attachedSheet;
	}
	if (item.action == @selector(deleteNote:) || item.action == @selector(duplicateNote:)) {
		return available && !(contextual ? self.window : window).attachedSheet;
	}
	if (moving) {
		NSNumber* current = note.notebookID ?: self.store.defaultNotebookID;
		item.state = available && current.integerValue == item.tag ? NSControlStateValueOn : NSControlStateValueOff;
		// A server note needs a real destination before it can change notebooks.
		BOOL waiting = item.tag < 0 && (note.noteID || note.pendingCreate);
		item.toolTip = waiting ? @"This notebook needs to sync with Micro.blog first." : nil;
		return available && !waiting && item.state == NSControlStateValueOff;
	}
	if (item.action == @selector(togglePin:)) {
		item.title = note.isPinned ? @"Unpin Note" : @"Pin to Top";
		item.image = [NSImage imageWithSystemSymbolName:note.isPinned ? @"pin.slash" : @"pin" accessibilityDescription:nil];
		return available;
	}
	if (item.action == @selector(viewVersions:)) {
		item.toolTip = note && !note.noteID ? @"Versions are available after the note syncs with Micro.blog." : nil;
		return available && note.noteID && self.sync && !self.versions;
	}
	if (item.action == @selector(startNewPost:)) {
		return available && note.text.length;
	}
	if (item.action == @selector(saveDraftPost:)) {
		item.toolTip = note.draftEditURL ? @"Update the linked Micro.blog draft with this note." : @"Save an unencrypted copy in Drafts on your default blog.";
		if (!self.sync) {
			item.toolTip = @"Sign in to Micro.blog to save a draft.";
		}
		return available && self.sync && !self.sync.savingDraft && [note.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length;
	}
	if (item.action == @selector(changeSharing:)) {
		item.title = note.isShared ? @"Unshare" : @"Share…";
		item.tag = !note.isShared;
		item.image = [NSImage imageWithSystemSymbolName:note.isShared ? @"link.badge.minus" : @"square.and.arrow.up" accessibilityDescription:nil];
		BOOL enabled = available && note.noteID && (note.isShared || note.text.length) && self.sync.ready && !self.sync.busy && ![self.sync isNoteUnreadable:note];
		item.toolTip = enabled ? nil : @"Sync your note with Micro.blog before changing sharing.";
		return enabled;
	}
	return note.sharedLink != nil;
}

- (void) duplicateNote:(NSMenuItem *)sender
{
	MBNote* note = sender.representedObject;
	if (!note || note.isDeleted || ![self.store.notes containsObject:note]) {
		return;
	}
	[self showWindow:nil];
	[self openCreatedNote:[self.store newNoteInNotebook:note.notebookID text:note.text]];
}

- (void) togglePreview:(NSMenuItem *)sender
{
	MBNote* note = sender.representedObject;
	if (!note || note.isDeleted) {
		return;
	}
	MBEditorController* editor = self.editor;
	if (sender.menu == self.tableView.menu) {
		NSUInteger row = [self.currentNotes indexOfObjectIdenticalTo:note];
		if (row == NSNotFound) {
			return;
		}
		[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
	}
	else if ([self.activeNoteWindow.contentViewController isKindOfClass:MBEditorController.class]) {
		editor = (id)self.activeNoteWindow.contentViewController;
	}
	if (editor.note == note) {
		editor.previewing = !editor.previewing;
	}
}

- (void) moveToNotebook:(NSMenuItem *)sender
{
	[self.store moveNote:sender.representedObject toNotebookID:sender.tag ? @(sender.tag) : nil];
}

- (void) togglePin:(NSMenuItem *)sender
{
	MBNote* note = sender.representedObject;
	[self.store setPinned:!note.isPinned forNote:note];
	NSUInteger row = [self.currentNotes indexOfObjectIdenticalTo:note];
	if (row != NSNotFound) {
		[self.tableView scrollRowToVisible:row];
	}
}

- (void) viewVersions:(NSMenuItem *)sender
{
	MBNote* note = sender.representedObject;
	NSWindow* parent = sender.menu == self.tableView.menu ? self.window : self.activeNoteWindow;
	if (!parent || parent.attachedSheet || self.versions || !note.noteID || note.isDeleted || !self.sync) {
		return;
	}
	self.versions = [[MBVersionsController alloc] initWithNote:note sync:self.sync];
	__weak typeof(self) weak_self = self;
	[parent beginSheet:self.versions.window completionHandler:^(NSModalResponse result) {
		weak_self.versions = nil;
	}];
	[self.versions loadVersions:nil];
}

- (void) changeSharing:(NSMenuItem *)sender
{
	MBNote* note = sender.representedObject;
	NSWindow* parent = sender.menu == self.tableView.menu ? self.window : self.activeNoteWindow;
	BOOL share = sender.tag != 0;
	if (!parent || parent.attachedSheet || !note.noteID || note.isDeleted || note.isShared == share) {
		return;
	}
	MBNotesSync* sync = self.sync;
	void (^finished)(NSError*) = ^(NSError* error) {
		if (error && parent.isVisible) {
			[parent presentError:error];
		}
	};
	if (!share) {
		[sync setShared:NO forNote:note completion:finished];
		return;
	}
	NSString* text = note.text;
	NSNumber* noteID = note.noteID;
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = [NSString stringWithFormat:@"Share “%@”?", note.title];
	alert.informativeText = @"Micro.blog will publish this note without encryption. Anyone with the link can read it, including future edits until you unshare it.";
	[alert addButtonWithTitle:@"Share"];
	[alert addButtonWithTitle:@"Cancel"];
	[alert beginSheetModalForWindow:parent completionHandler:^(NSModalResponse result) {
		if (result != NSAlertFirstButtonReturn || self.sync != sync) {
			return;
		}
		if (![note.noteID isEqual:noteID] || ![note.text isEqual:text]) {
			finished([MBClient errorWithMessage:@"The note changed. Review it before sharing."]);
			return;
		}
		[sync setShared:YES forNote:note completion:finished];
	}];
}

- (void) openInBrowser:(NSMenuItem *)sender
{
	NSURL* url = [sender.representedObject sharedLink];
	if (url) {
		[NSWorkspace.sharedWorkspace openURL:url];
	}
}

- (void) copyLink:(NSMenuItem *)sender
{
	[MBEditorController writeLinkForNote:sender.representedObject toPasteboard:NSPasteboard.generalPasteboard];
}

- (void) startNewPost:(NSMenuItem *)sender
{
	MBNote* note = sender.representedObject;
	NSWindow* parent = sender.menu == self.tableView.menu ? self.window : self.activeNoteWindow;
	if (!note.text.length || note.isDeleted) {
		return;
	}
	// Send private text specifically to Micro.blog for Mac.
	NSWorkspace* workspace = NSWorkspace.sharedWorkspace;
	NSURL* app = [workspace URLForApplicationWithBundleIdentifier:@"blog.micro.mac"];
	if (!app) {
		[parent presentError:[MBClient errorWithMessage:@"Install Micro.blog for Mac to start a post from a note."]];
		return;
	}
	[workspace openURLs:@[note.postURL] withApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration
		completionHandler:^(NSRunningApplication* application, NSError* error) {
			if (error) {
				dispatch_async(dispatch_get_main_queue(), ^{
					[parent presentError:[MBClient errorWithMessage:@"Couldn’t open a new post in Micro.blog for Mac."]];
				});
			}
		}];
}

- (void) saveDraftPost:(NSMenuItem *)sender
{
	NSWindow* parent = sender.menu == self.tableView.menu ? self.window : self.activeNoteWindow;
	if (!parent || parent.attachedSheet || self.sync.savingDraft) {
		return;
	}
	[self.sync saveDraftPostForNote:sender.representedObject completion:^(NSError* error) {
		[self updateStatus];
		NSWindow* window = parent.isVisible ? parent : self.window;
		if (error) {
			[window presentError:error];
			return;
		}
		NSAlert* alert = [[NSAlert alloc] init];
		alert.messageText = @"Draft Saved";
		alert.informativeText = @"Choose Save as Draft Post again to update this draft.";
		[alert beginSheetModalForWindow:window completionHandler:nil];
	}];
	[self updateStatus];
}

- (void) chooseNotebook:(NSMenuItem *)sender
{
	[self showWindow:sender];
	[self selectNotebookID:sender.representedObject];
}

- (void) notebookChanged:(id)sender
{
	if (self.notebookButton.selectedItem == self.notebookButton.lastItem) {
		[self restoreNotebookSelection];
		[self manageNotebooks:sender];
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

- (MBSettingsController *) settingsController
{
	if (!self.settings) {
		self.settings = [[MBSettingsController alloc] initWithMainController:self];
	}
	return self.settings;
}

- (void) showSettings:(id)sender
{
	[self.settingsController showWindow:sender];
}

- (void) manageNotebooks:(id)sender
{
	[self.settingsController showNotebooks:sender];
}

- (void) search:(id)sender
{
	[self updateNotesList];
}

- (BOOL) control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
	if (control != self.searchItem.searchField || command != @selector(insertNewline:)) {
		return NO;
	}
	if (self.tableView.numberOfRows > 0) {
		[self.window makeFirstResponder:self.tableView];
		[self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
		[self.tableView scrollRowToVisible:0];
	}
	return YES;
}

- (void) focusSearch:(id)sender
{
	[self showWindow:nil];
	[self.searchItem beginSearchInteraction];
}

- (void) dictateNote:(id)sender
{
	if (!self.sync.client.usingAI) {
		return;
	}
	[self showWindow:nil];
	if (self.window.attachedSheet) {
		return;
	}
	NSNumber* notebookID = self.selectedNotebookID;
	MBClient* client = self.sync.client;
	if (!client.secretKey.length || notebookID.longLongValue <= 0) {
		NSAlert* alert = [[NSAlert alloc] init];
		alert.messageText = @"Notes Not Ready";
		alert.informativeText = client ? @"Wait for this notebook to sync with Micro.blog before recording." :
			@"Sign in to Micro.blog and set up your Notes secret key before recording.";
		[alert beginSheetModalForWindow:self.window completionHandler:nil];
		return;
	}

	__weak typeof(self) weakSelf = self;
	__block __weak MBAudioNoteController* weakAudio;
	MBAudioNoteController* audio = [[MBAudioNoteController alloc] initWithClient:client completion:^(NSString* text, NSError* error) {
		MBNotesController* controller = weakSelf;
		[controller.audioNotes removeObject:weakAudio];
		[controller updateStatus];
		if (controller.sync.client == client && (text || error)) {
			[controller finishDictation:text notebookID:notebookID error:error];
		}
	}];
	weakAudio = audio;
	audio.processingStartedHandler = ^{
		[weakSelf updateStatus];
	};
	[self.audioNotes addObject:audio];
	[audio beginSheetForWindow:self.window];
}

- (void) finishDictation:(NSString *)text notebookID:(NSNumber *)notebookID error:(NSError *)error
{
	if (text.length) {
		if ([[self.store.notebooks valueForKey:@"id"] containsObject:notebookID]) {
			// Keep the active editor and search intact while the transcript arrives.
			[self.store newNoteInNotebook:notebookID text:text];
			if ([self.store flush]) {
				return;
			}
			error = self.store.saveError;
		}
		else {
			error = [MBClient errorWithMessage:@"The notebook you recorded in is no longer available."];
		}
	}
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = @"Error Creating Audio Note";
	[self.store.log recordError:error operation:@"Creating an audio note"];
	alert.informativeText = error.localizedDescription;
	[alert addButtonWithTitle:@"OK"];
	if (text.length) {
		[alert addButtonWithTitle:@"Copy Transcript"];
	}
	[alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
		if (result == NSAlertSecondButtonReturn) {
			[NSPasteboard.generalPasteboard clearContents];
			[NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
		}
	}];
}

- (void) cancelAudioNotes
{
	for (MBAudioNoteController* audio in self.audioNotes.allObjects) {
		[audio cancel:nil];
	}
}

- (void) openCreatedNote:(MBNote *)note
{
	self.searchItem.searchField.stringValue = @"";
	self.editor.note = note;
	[self selectNotebookID:note.notebookID];
	[self.tableView scrollRowToVisible:self.tableView.selectedRow];
	[self.window makeFirstResponder:self.editor.textView];
}

- (BOOL) importNotes:(MBNoteImport *)source notebookID:(NSNumber *)notebookID error:(NSError **)error
{
	MBNote* note = [self.store importNotes:source notebookID:notebookID error:error];
	if (!note) {
		return NO;
	}
	[self openCreatedNote:note];
	return YES;
}

- (void) newNote:(id)sender
{
	[self showWindow:nil];
	[self openCreatedNote:[self.store newNoteInNotebook:self.selectedNotebookID]];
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
		editor.searchText = self.editor.searchText;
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
	MBEditorController* editor = (id)controller.contentViewController;
	[editor focusContent];
	[editor showFirstSearchMatch];
}

- (void) deleteNote:(id)sender
{
	NSMenuItem* item = [sender isKindOfClass:NSMenuItem.class] ? sender : nil;
	BOOL contextual = item.menu == self.tableView.menu;
	NSWindow* window = contextual ? self.window : (NSApp.keyWindow ?: self.window);
	MBEditorController* editor = [window.contentViewController isKindOfClass:MBEditorController.class] ? (id)window.contentViewController : self.editor;
	MBNote* note = contextual ? item.representedObject : editor.note;
	if (!note || note.isDeleted || window.attachedSheet) {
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
	if (window == self.window) {
		[self saveSession];
	}
	else {
		MBEditorController* editor = (id)window.contentViewController;
		[self.windows removeObjectForKey:editor.note.localID];
	}
	[self.store flush];
}

- (void) closeEditors
{
	[self cancelAudioNotes];
	[self.versions dismiss:nil];
	[self.settings close];
	self.settings = nil;
	for (NSWindowController* editor in self.windows.allValues) {
		[editor close];
	}
}

@end
