#import "MBSettingsController.h"
#import "MBNotesController.h"
#import "MBAppDelegate.h"

@interface MBSettingsController ()
@property (weak) MBNotesController* main;
@property (strong) NSTableView* table;
@property (strong) NSTextField* account;
@property (strong) NSTextField* status;
@property (strong) NSButton* addButton;
@property (strong) NSButton* editButton;
@property (strong) NSButton* deleteButton;
@property (strong) NSButton* retryButton;
@property (strong) NSStackView* signedOut;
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
		window.title = @"Settings";
		window.releasedWhenClosed = NO;
		[window center];
		[self setupNotebooks];
	}
	return self;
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
	self.retryButton = [NSButton buttonWithTitle:@"Sync Now" target:self action:@selector(retry:)];
	self.status = [NSTextField labelWithString:@""];
	self.status.font = [NSFont systemFontOfSize:12];
	self.status.textColor = NSColor.secondaryLabelColor;
	self.status.lineBreakMode = NSLineBreakByTruncatingTail;
	[self.status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSStackView* footer = [NSStackView stackViewWithViews:@[self.status, self.retryButton]];

	NSTextField* message = [NSTextField labelWithString:@"Sign in to manage your Micro.blog notebooks."];
	message.textColor = NSColor.secondaryLabelColor;
	NSButton* signIn = [NSButton buttonWithTitle:@"Sign in to Micro.blog…" target:self action:@selector(signIn:)];
	self.signedOut = [NSStackView stackViewWithViews:@[message, signIn]];
	self.signedOut.orientation = NSUserInterfaceLayoutOrientationVertical;
	self.signedOut.spacing = 12;

	NSView* content = self.window.contentView;
	for (NSView* view in @[title, self.account, scroll, self.signedOut, self.addButton, self.editButton, self.deleteButton, footer]) {
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[content addSubview:view];
	}
	[NSLayoutConstraint activateConstraints:@[
		[title.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
		[title.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
		[self.account.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
		[self.account.firstBaselineAnchor constraintEqualToAnchor:title.firstBaselineAnchor],
		[scroll.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12],
		[scroll.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:self.account.trailingAnchor],
		[scroll.heightAnchor constraintEqualToConstant:218],
		[self.signedOut.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
		[self.signedOut.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
		[self.addButton.topAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:12],
		[self.addButton.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
		[self.deleteButton.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
		[self.editButton.trailingAnchor constraintEqualToAnchor:self.deleteButton.leadingAnchor constant:-8],
		[self.editButton.centerYAnchor constraintEqualToAnchor:self.addButton.centerYAnchor],
		[self.deleteButton.centerYAnchor constraintEqualToAnchor:self.addButton.centerYAnchor],
		[footer.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
		[footer.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
		[footer.centerYAnchor constraintEqualToAnchor:content.bottomAnchor constant:-30]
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
	self.signedOut.hidden = sync != nil;
	self.account.stringValue = sync ? [@"@" stringByAppendingString:store.username] : @"On My Mac";
	self.retryButton.hidden = !sync.error;
	NSString* status = @"";
	if (sync.error) {
		status = sync.error.localizedDescription;
	}
	else if (sync.busy) {
		status = @"Syncing…";
	}
	else if (sync && !sync.canCreateNotebook) {
		status = @"Your current plan doesn’t include new notebooks.";
	}
	self.status.stringValue = status;
	self.status.toolTip = status;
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
	BOOL enabled = self.main.sync.ready && !self.main.sync.busy && self.selectedItem != nil;
	self.editButton.enabled = enabled;
	self.deleteButton.enabled = enabled && self.items.count > 1;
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
	[(MBAppDelegate *)NSApp.delegate signIn:sender];
}

- (void) retry:(id)sender
{
	[self.main.sync refresh];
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
		color.lastItem.image = [MBNotebook swatchForColors:preset];
		color.lastItem.representedObject = preset;
		if (current && [current.lightColor isEqual:[MBNotebook colorFromHex:preset[@"light"]]] &&
			[current.darkColor isEqual:[MBNotebook colorFromHex:preset[@"dark"]]]) {
			match = color.numberOfItems - 1;
		}
	}
	if (item && match < 0) {
		[color addItemWithTitle:@"Current Color"];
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
