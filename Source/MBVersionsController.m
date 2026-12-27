#import "MBVersionsController.h"
#import "MBMarkdownTextView.h"

@interface MBVersionsController ()
@property (strong) MBNote* note;
@property (strong) NSNumber* noteID;
@property (strong) MBNotesSync* sync;
@property (copy) NSArray* items;
@property (strong) NSTableView* table;
@property (strong) MBMarkdownTextView* preview;
@property (strong) NSTextField* message;
@property (strong) NSTextField* count;
@property (strong) NSButton* retryButton;
@property (strong) NSButton* versionCopyButton;
@property (strong) NSButton* restoreButton;
@property (strong) NSPopUpButton* comparison;
@property (copy) NSString* versionText;
@end

@implementation MBVersionsController

- (instancetype) initWithNote:(MBNote *)note sync:(MBNotesSync *)sync
{
	NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 700, 460)
		styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
	self = [super initWithWindow:window];
	if (self) {
		_note = note;
		_noteID = note.noteID;
		_sync = sync;
		window.releasedWhenClosed = NO;
		window.contentMinSize = NSMakeSize(580, 300);
		[self setupViews];
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(noteChanged:) name:MBNotesChanged object:sync.store];
	}
	return self;
}

- (BOOL) isCurrent
{
	return !self.note.isDeleted && [self.noteID isEqual:self.note.noteID];
}

- (void) setupViews
{
	NSTextField* title = [NSTextField labelWithString:[NSString stringWithFormat:@"Versions of “%@”", self.note.title]];
	title.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
	title.lineBreakMode = NSLineBreakByTruncatingTail;
	[title setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSTextField* compareLabel = [NSTextField labelWithString:@"Compare with"];
	compareLabel.textColor = NSColor.secondaryLabelColor;
	[compareLabel setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	self.comparison = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	[self.comparison addItemsWithTitles:@[@"None", @"Current Note"]];
	self.comparison.target = self;
	self.comparison.action = @selector(compareVersion:);
	self.comparison.enabled = NO;
	self.comparison.cell.lineBreakMode = NSLineBreakByTruncatingTail;
	[self.comparison setAccessibilityLabel:compareLabel.stringValue];
	self.comparison.toolTip = @"Removed lines (−) are in the comparison. Added lines (+) are in the selected version.";

	self.table = [[NSTableView alloc] init];
	self.table.style = NSTableViewStyleInset;
	self.table.headerView = nil;
	self.table.rowHeight = 48;
	self.table.allowsEmptySelection = NO;
	self.table.dataSource = self;
	self.table.delegate = self;
	[self.table setAccessibilityLabel:@"Saved versions"];
	NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"Version"];
	column.resizingMask = NSTableColumnAutoresizingMask;
	[self.table addTableColumn:column];
	self.table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
	NSScrollView* list = [[NSScrollView alloc] init];
	list.hasVerticalScroller = YES;
	list.documentView = self.table;

	NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 460, 340)];
	scroll.hasVerticalScroller = YES;
	self.preview = [[MBMarkdownTextView alloc] initWithFrame:scroll.contentView.bounds];
	self.preview.verticallyResizable = YES;
	self.preview.horizontallyResizable = NO;
	self.preview.autoresizingMask = NSViewWidthSizable;
	self.preview.textContainer.widthTracksTextView = YES;
	self.preview.textContainerInset = NSMakeSize(14, 14);
	[self.preview setupMarkdownWithFontSize:14];
	self.preview.editable = NO;
	self.preview.selectable = YES;
	[self.preview setAccessibilityLabel:@"Version text"];
	scroll.documentView = self.preview;

	self.message = [NSTextField wrappingLabelWithString:@""];
	self.message.alignment = NSTextAlignmentCenter;
	self.message.textColor = NSColor.secondaryLabelColor;
	self.retryButton = [NSButton buttonWithTitle:@"Try Again" target:self action:@selector(loadVersions:)];
	NSStackView* status = [NSStackView stackViewWithViews:@[self.message, self.retryButton]];
	status.orientation = NSUserInterfaceLayoutOrientationVertical;
	status.alignment = NSLayoutAttributeCenterX;
	self.count = [NSTextField labelWithString:@""];
	self.count.textColor = NSColor.secondaryLabelColor;
	self.count.lineBreakMode = NSLineBreakByTruncatingTail;
	[self.count setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
	self.versionCopyButton = [NSButton buttonWithTitle:@"Copy Version" target:self action:@selector(copyVersion:)];
	self.versionCopyButton.enabled = NO;
	self.restoreButton = [NSButton buttonWithTitle:@"Restore Version…" target:self action:@selector(restoreVersion:)];
	self.restoreButton.enabled = NO;
	NSButton* done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(dismiss:)];
	done.keyEquivalent = @"\r";

	NSView* content = self.window.contentView;
	for (NSView* view in @[ title, compareLabel, self.comparison, list, scroll, status, self.count, self.versionCopyButton, self.restoreButton, done ]) {
		[content addSubview:view];
		view.translatesAutoresizingMaskIntoConstraints = NO;
	}
	[NSLayoutConstraint activateConstraints:@[
		[title.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
		[title.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
		[title.trailingAnchor constraintEqualToAnchor:compareLabel.leadingAnchor constant:-14],
		[compareLabel.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
		[compareLabel.trailingAnchor constraintEqualToAnchor:self.comparison.leadingAnchor constant:-6],
		[self.comparison.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
		[self.comparison.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-18],
		[self.comparison.widthAnchor constraintEqualToConstant:200],
		[list.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:14],
		[list.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
		[list.widthAnchor constraintEqualToConstant:168],
		[list.bottomAnchor constraintEqualToAnchor:done.topAnchor constant:-16],
		[scroll.topAnchor constraintEqualToAnchor:list.topAnchor],
		[scroll.leadingAnchor constraintEqualToAnchor:list.trailingAnchor constant:1],
		[scroll.trailingAnchor constraintEqualToAnchor:self.comparison.trailingAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:list.bottomAnchor],
		[status.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
		[status.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
		[self.message.widthAnchor constraintEqualToAnchor:scroll.widthAnchor constant:-40],
		[done.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
		[done.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
		[done.widthAnchor constraintGreaterThanOrEqualToConstant:76],
		[self.restoreButton.trailingAnchor constraintEqualToAnchor:done.leadingAnchor constant:-10],
		[self.restoreButton.centerYAnchor constraintEqualToAnchor:done.centerYAnchor],
		[self.versionCopyButton.trailingAnchor constraintEqualToAnchor:self.restoreButton.leadingAnchor constant:-10],
		[self.versionCopyButton.centerYAnchor constraintEqualToAnchor:done.centerYAnchor],
		[self.count.leadingAnchor constraintEqualToAnchor:list.leadingAnchor],
		[self.count.trailingAnchor constraintLessThanOrEqualToAnchor:self.versionCopyButton.leadingAnchor constant:-10],
		[self.count.centerYAnchor constraintEqualToAnchor:done.centerYAnchor]
	]];
	self.window.initialFirstResponder = self.table;
}

- (void) loadVersions:(id)sender
{
	self.message.hidden = NO;
	self.message.stringValue = @"Loading versions…";
	self.retryButton.hidden = YES;
	__weak typeof(self) weak_self = self;
	[self.sync fetchVersionsForNote:self.note completion:^(NSArray* items, NSError* error) {
		MBVersionsController* controller = weak_self;
		if (!controller.isCurrent) {
			return;
		}
		if (!items.count) {
			controller.message.stringValue = error.localizedDescription ?: @"No saved versions yet.";
			controller.retryButton.hidden = error == nil;
			return;
		}
		controller.items = items;
		[controller.comparison.menu addItem:NSMenuItem.separatorItem];
		for (NSDictionary* item in items) {
			NSDate* date = [MBNote dateFromString:item[@"date_published"]];
			NSString* stamp = date ? [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle] : @"Unknown date";
			// Distinct menu items even when two versions have identical timestamps.
			[controller.comparison.menu addItemWithTitle:stamp action:NULL keyEquivalent:@""].representedObject = item;
		}
		controller.comparison.enabled = YES;
		[controller.table reloadData];
		if (controller.table.selectedRow == 0) {
			[controller displayVersion];
		}
		else {
			[controller.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
		}
	}];
}

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return self.items.count;
}

- (NSView *) tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
	NSDate* date = [MBNote dateFromString:self.items[row][@"date_published"]];
	NSString* day = date ? [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterNoStyle] : @"Unknown date";
	NSString* time = date ? [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle] : @"";
	NSTextField* label = [NSTextField labelWithString:day];
	label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
	NSTextField* detail = [NSTextField labelWithString:time];
	detail.font = [NSFont systemFontOfSize:12];
	detail.textColor = NSColor.secondaryLabelColor;
	NSStackView* cell = [NSStackView stackViewWithViews:@[label, detail]];
	cell.orientation = NSUserInterfaceLayoutOrientationVertical;
	cell.alignment = NSLayoutAttributeLeading;
	cell.edgeInsets = NSEdgeInsetsMake(6, 8, 6, 8);
	cell.spacing = 2;
	return cell;
}

- (void) tableViewSelectionDidChange:(NSNotification *)notification
{
	[self displayVersion];
}

- (void) displayVersion
{
	NSInteger row = self.table.selectedRow;
	if (row < 0 || row >= self.items.count) {
		return;
	}
	self.versionText = [self.sync textForVersion:self.items[row]];
	self.versionCopyButton.title = @"Copy Version";
	[self compareVersion:nil];
}

- (void) noteChanged:(NSNotification *)notification
{
	MBNote* changed = notification.userInfo[@"note"];
	if (self.isCurrent && self.versionText && (!changed || changed == self.note)) {
		[self compareVersion:nil];
	}
}

- (void) compareVersion:(id)sender
{
	NSString* text = self.versionText;
	NSInteger index = self.comparison.indexOfSelectedItem;
	NSString* base = nil;
	if (index == 1) {
		base = self.note.text;
	}
	else if (self.comparison.selectedItem.representedObject) {
		base = [self.sync textForVersion:self.comparison.selectedItem.representedObject];
	}
	[self.preview.layoutManager removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:NSMakeRange(0, self.preview.string.length)];
	self.count.stringValue = [NSString stringWithFormat:@"%lu %@", (unsigned long)self.items.count, self.items.count == 1 ? @"version" : @"versions"];
	if (!text || (index > 0 && !base)) {
		self.preview.string = @"";
		self.message.stringValue = text ? @"Couldn’t decrypt the comparison version." : @"Couldn’t decrypt this version with your Notes key.";
	}
	else if (base && ![base isEqual:text]) {
		[self showChangesFrom:base to:text];
	}
	else {
		self.preview.string = text;
		self.message.stringValue = @"Empty version";
		if (base) {
			self.count.stringValue = @"No differences";
		}
	}
	[self.preview setSelectedRange:NSMakeRange(0, 0)];
	[self.preview scrollRangeToVisible:NSMakeRange(0, 0)];
	self.message.hidden = self.preview.string.length > 0;
	self.versionCopyButton.enabled = text.length > 0;
	self.restoreButton.enabled = text && (index == 0 || base) && ![text isEqual:self.note.text] && ![self.sync isNoteUnreadable:self.note];
}

- (void) showChangesFrom:(NSString *)before to:(NSString *)after
{
	NSArray* old = before.length ? [before componentsSeparatedByString:@"\n"] : @[];
	NSArray* new = after.length ? [after componentsSeparatedByString:@"\n"] : @[];
	NSOrderedCollectionDifference* diff = [new differenceFromArray:old];
	NSMutableIndexSet* removed = [NSMutableIndexSet indexSet];
	NSMutableIndexSet* added = [NSMutableIndexSet indexSet];
	for (NSOrderedCollectionChange* change in diff.removals) {
		[removed addIndex:change.index];
	}
	for (NSOrderedCollectionChange* change in diff.insertions) {
		[added addIndex:change.index];
	}
	self.count.stringValue = [NSString stringWithFormat:@"%lu removed  ·  %lu added", (unsigned long)removed.count, (unsigned long)added.count];
	NSMutableString* output = [NSMutableString string];
	NSMutableIndexSet* red = [NSMutableIndexSet indexSet];
	NSMutableIndexSet* green = [NSMutableIndexSet indexSet];
	NSUInteger i = 0, j = 0;
	while (i < old.count || j < new.count) {
		NSUInteger start = output.length;
		if ([removed containsIndex:i]) {
			[output appendFormat:@"−\t%@\n", old[i++]];
			[red addIndexesInRange:NSMakeRange(start, output.length - start)];
		}
		else if ([added containsIndex:j]) {
			[output appendFormat:@"+\t%@\n", new[j++]];
			[green addIndexesInRange:NSMakeRange(start, output.length - start)];
		}
		else {
			[output appendFormat:@"\t%@\n", old[i++]];
			j++;
		}
	}
	self.preview.string = output;
	[red enumerateRangesUsingBlock:^(NSRange range, BOOL* stop) {
		[self.preview.layoutManager addTemporaryAttribute:NSBackgroundColorAttributeName value:[NSColor.systemRedColor colorWithAlphaComponent:0.16] forCharacterRange:range];
	}];
	[green enumerateRangesUsingBlock:^(NSRange range, BOOL* stop) {
		[self.preview.layoutManager addTemporaryAttribute:NSBackgroundColorAttributeName value:[NSColor.systemGreenColor colorWithAlphaComponent:0.18] forCharacterRange:range];
	}];
}

- (void) copyVersion:(id)sender
{
	[self copyVersionToPasteboard:NSPasteboard.generalPasteboard];
}

- (void) copyVersionToPasteboard:(NSPasteboard *)pasteboard
{
	[pasteboard clearContents];
	if ([pasteboard setString:self.versionText forType:NSPasteboardTypeString]) {
		self.versionCopyButton.title = @"✓ Copied";
	}
}

- (void) restoreVersion:(id)sender
{
	if (!self.isCurrent || !self.restoreButton.enabled || self.window.attachedSheet) {
		return;
	}
	NSString* original = self.note.text;
	NSString* restored = self.versionText;
	BOOL shared = self.note.isShared;
	NSAlert* alert = [[NSAlert alloc] init];
	alert.messageText = [NSString stringWithFormat:@"Restore this version of “%@”?", self.note.title];
	alert.informativeText = shared ? @"This replaces the current text, including unsynced edits. Anyone with the shared link will see the restored version after sync."
		: @"This replaces the current text, including unsynced edits, and syncs the restored version to your other devices.";
	NSButton* confirm = [alert addButtonWithTitle:@"Restore Version"];
	confirm.hasDestructiveAction = YES;
	confirm.keyEquivalent = @"";
	[alert addButtonWithTitle:@"Cancel"].keyEquivalent = @"\r";
	[alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
		if (result != NSAlertFirstButtonReturn || !self.isCurrent || !self.window.sheetParent) {
			return;
		}
		if (![original isEqual:self.note.text] || self.note.isShared != shared || [self.sync isNoteUnreadable:self.note]) {
			self.count.stringValue = @"Note changed. Review again.";
			return;
		}
		[self.sync.store editNote:self.note text:restored];
		[self dismiss:nil];
	}];
}

- (void) cancelOperation:(id)sender
{
	[self dismiss:sender];
}

- (void) dismiss:(id)sender
{
	if (self.window.attachedSheet) {
		[self.window endSheet:self.window.attachedSheet returnCode:NSAlertSecondButtonReturn];
	}
	[self.window.sheetParent endSheet:self.window];
}

@end
