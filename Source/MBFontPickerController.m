#import "MBFontPickerController.h"
#import "MBEditorPreferences.h"

@interface MBFontTableView : NSTableView
@end

@implementation MBFontTableView

- (void) keyDown:(NSEvent *)event
{
	// Return also works after tabbing from the search field into the table.
	if (event.keyCode == 36 || event.keyCode == 76) {
		[self sendAction:self.action to:self.target];
		return;
	}
	[super keyDown:event];
}

@end

@interface MBFontPickerController () <NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property (strong) NSSearchField* search;
@property (strong) NSTableView* table;
@property (strong) NSTextField* noResults;
@property (copy) NSArray<NSString*>* families;
@property (copy) NSArray<NSString*>* matches;
@property (copy) NSString* currentFamily;
@property (copy) void (^selection)(NSString* family);
@end

@implementation MBFontPickerController

- (instancetype) initWithFamily:(NSString *)family selection:(void (^)(NSString* family))selection
{
	self = [super initWithNibName:nil bundle:nil];
	if (self) {
		_currentFamily = [family copy] ?: @"";
		_selection = [selection copy];
		NSArray* installed = [NSFontManager.sharedFontManager.availableFontFamilies sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
		// An empty family represents the system font, independent of its display name.
		_families = [@[@""] arrayByAddingObjectsFromArray:installed];
	}
	return self;
}

- (void) loadView
{
	self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 380)];
	self.search = [[NSSearchField alloc] init];
	self.search.placeholderString = @"Search Fonts";
	[self.search setAccessibilityLabel:@"Search Fonts"];
	self.search.delegate = self;

	self.table = [[MBFontTableView alloc] init];
	self.table.headerView = nil;
	self.table.style = NSTableViewStyleInset;
	self.table.rowHeight = 32;
	self.table.backgroundColor = NSColor.clearColor;
	self.table.intercellSpacing = NSZeroSize;
	self.table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
	NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:@"Font"];
	column.resizingMask = NSTableColumnAutoresizingMask;
	[self.table addTableColumn:column];
	self.table.dataSource = self;
	self.table.delegate = self;
	self.table.target = self;
	self.table.action = @selector(chooseFont:);
	[self.table setAccessibilityLabel:@"Fonts"];

	NSScrollView* scroll = [[NSScrollView alloc] init];
	scroll.hasVerticalScroller = YES;
	scroll.drawsBackground = NO;
	scroll.documentView = self.table;
	self.noResults = [NSTextField labelWithString:@"No Fonts Found"];
	self.noResults.textColor = NSColor.secondaryLabelColor;
	for (NSView* view in @[self.search, scroll, self.noResults]) {
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[self.view addSubview:view];
	}
	[NSLayoutConstraint activateConstraints:@[
		[self.search.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:12],
		[self.search.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
		[self.search.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
		[scroll.topAnchor constraintEqualToAnchor:self.search.bottomAnchor constant:8],
		[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-6],
		[self.noResults.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
		[self.noResults.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor]
	]];
	[self filterFonts];
}

- (void) viewDidAppear
{
	[super viewDidAppear];
	[self.view.window makeFirstResponder:self.search];
	if (self.table.selectedRow >= 0) {
		[self.table scrollRowToVisible:self.table.selectedRow];
	}
}

- (void) controlTextDidChange:(NSNotification *)notification
{
	[self filterFonts];
}

- (void) filterFonts
{
	NSString* query = [self.search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	self.matches = self.families;
	if (query.length) {
		NSPredicate* filter = [NSPredicate predicateWithBlock:^BOOL(NSString* family, NSDictionary* bindings) {
			NSString* title = family.length ? family : @"System Font";
			return [title localizedStandardContainsString:query];
		}];
		self.matches = [self.families filteredArrayUsingPredicate:filter];
	}
	self.noResults.hidden = self.matches.count != 0;
	[self.table reloadData];
	if (self.matches.count) {
		NSInteger row = query.length ? 0 : [self.matches indexOfObject:self.currentFamily];
		if (row == NSNotFound) {
			row = 0;
		}
		[self selectRow:row >= self.separatorRow ? row + 1 : row];
	}
}

- (NSInteger) separatorRow
{
	return self.matches.count > 1 && !self.matches.firstObject.length ? 1 : NSNotFound;
}

- (NSString *) familyAtRow:(NSInteger)row
{
	return self.matches[row > self.separatorRow ? row - 1 : row];
}

- (void) selectRow:(NSInteger)row
{
	[self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
	if (self.table.window) {
		[self.table scrollRowToVisible:row];
	}
}

- (BOOL) control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
	if (command == @selector(moveUp:) || command == @selector(moveDown:)) {
		NSInteger step = command == @selector(moveUp:) ? -1 : 1;
		NSInteger row = self.table.selectedRow + step;
		if (row == self.separatorRow) {
			row += step;
		}
		if (row >= 0 && row < self.table.numberOfRows) {
			[self selectRow:row];
		}
		return YES;
	}
	if (command == @selector(insertNewline:)) {
		[self chooseFont:control];
		return YES;
	}
	return NO;
}

- (void) chooseFont:(id)sender
{
	if (sender == self.table && self.table.clickedRow == self.separatorRow) {
		return;
	}
	NSInteger row = self.table.selectedRow;
	if (row >= 0 && row < self.table.numberOfRows && row != self.separatorRow) {
		NSString* family = [self familyAtRow:row];
		self.selection(family.length ? family : nil);
	}
}

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return self.matches.count + (self.separatorRow != NSNotFound);
}

- (BOOL) tableView:(NSTableView *)tableView shouldSelectRow:(NSInteger)row
{
	return row != self.separatorRow;
}

- (CGFloat) tableView:(NSTableView *)tableView heightOfRow:(NSInteger)row
{
	return row == self.separatorRow ? 9 : tableView.rowHeight;
}

- (NSImage *) previewForFamily:(NSString *)family
{
	NSFont* font = [MBEditorPreferences fontForFamily:family size:14];
	NSCharacterSet* characters = font.coveredCharacterSet;
	NSString* sample = @"Aa";
	if (![characters characterIsMember:'A'] || ![characters characterIsMember:'a']) {
		NSString* examples = @"عאあ字한कก⠋★☺αЯԱაঅகకಕമගខမກཀሀᎠᐊᚠ😀✦✈✓♣∑∞➜01";
		NSRange match = [examples rangeOfCharacterFromSet:characters];
		if (match.location != NSNotFound) {
			sample = [examples substringWithRange:match];
		}
	}
	return [NSImage imageWithSize:NSMakeSize(26, 26) flipped:NO drawingHandler:^BOOL(NSRect rect) {
		[NSColor.whiteColor setFill];
		[[NSBezierPath bezierPathWithRoundedRect:rect xRadius:5 yRadius:5] fill];
		NSDictionary* attributes = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.blackColor};
		NSSize size = [sample sizeWithAttributes:attributes];
		[sample drawAtPoint:NSMakePoint(round(NSMidX(rect) - size.width / 2), round(NSMidY(rect) - size.height / 2)) withAttributes:attributes];
		return YES;
	}];
}

- (NSView *) tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
	if (row == self.separatorRow) {
		NSView* spacer = [[NSView alloc] init];
		NSBox* divider = [[NSBox alloc] init];
		divider.boxType = NSBoxSeparator;
		divider.translatesAutoresizingMaskIntoConstraints = NO;
		[spacer addSubview:divider];
		[NSLayoutConstraint activateConstraints:@[
			[divider.leadingAnchor constraintEqualToAnchor:spacer.leadingAnchor constant:5],
			[divider.trailingAnchor constraintEqualToAnchor:spacer.trailingAnchor constant:-5],
			[divider.centerYAnchor constraintEqualToAnchor:spacer.centerYAnchor],
			[divider.heightAnchor constraintEqualToConstant:1]
		]];
		return spacer;
	}
	NSString* family = [self familyAtRow:row];
	NSTableCellView* cell = [tableView makeViewWithIdentifier:column.identifier owner:self];
	if (!cell) {
		cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
		cell.identifier = column.identifier;
		NSImageView* preview = [[NSImageView alloc] init];
		preview.translatesAutoresizingMaskIntoConstraints = NO;
		[preview setAccessibilityElement:NO];
		[cell addSubview:preview];
		cell.imageView = preview;
		NSTextField* name = [NSTextField labelWithString:@""];
		name.font = [NSFont systemFontOfSize:13];
		name.lineBreakMode = NSLineBreakByTruncatingTail;
		name.translatesAutoresizingMaskIntoConstraints = NO;
		[name setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
		[cell addSubview:name];
		cell.textField = name;
		[NSLayoutConstraint activateConstraints:@[
			[preview.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:5],
			[preview.topAnchor constraintEqualToAnchor:cell.topAnchor constant:3],
			[preview.widthAnchor constraintEqualToConstant:26],
			[preview.heightAnchor constraintEqualToConstant:26],
			[name.leadingAnchor constraintEqualToAnchor:preview.trailingAnchor constant:6],
			[name.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-5],
			[name.centerYAnchor constraintEqualToAnchor:preview.centerYAnchor]
		]];
	}
	cell.imageView.image = [self previewForFamily:family];
	cell.textField.stringValue = family.length ? family : @"System Font";
	cell.toolTip = cell.textField.stringValue;
	return cell;
}

@end
