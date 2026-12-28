#import "MBLogsController.h"
#import "MBNote.h"

@interface MBLogsController () <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation MBLogsController {
	NSTableView* _table;
	NSArray<NSString*>* _lines;
	NSDateFormatter* _dateFormatter;
}

- (instancetype) init
{
	NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 720, 420)
		styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
		backing:NSBackingStoreBuffered defer:NO];
	self = [super initWithWindow:window];
	if (self) {
		window.title = @"Logs";
		window.releasedWhenClosed = NO;
		window.contentMinSize = NSMakeSize(360, 180);
		[window center];
		[window setFrameAutosaveName:@"StrataLogsWindow"];
		_dateFormatter = [NSDateFormatter new];
		_dateFormatter.locale = NSLocale.autoupdatingCurrentLocale;
		_dateFormatter.timeZone = NSTimeZone.localTimeZone;
		_dateFormatter.dateStyle = NSDateFormatterShortStyle;
		_dateFormatter.timeStyle = NSDateFormatterShortStyle;

		NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:window.contentView.bounds];
		scroll.hasVerticalScroller = YES;
		_table = [[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
		_table.autoresizingMask = NSViewWidthSizable;
		_table.style = NSTableViewStylePlain;
		_table.headerView = nil;
		_table.usesAlternatingRowBackgroundColors = YES;
		_table.intercellSpacing = NSZeroSize;
		_table.rowHeight = 35;
		_table.usesAutomaticRowHeights = YES;
		_table.allowsMultipleSelection = YES;
		_table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
		[_table setAccessibilityLabel:@"Sync log, newest first"];

		NSTableColumn* date = [[NSTableColumn alloc] initWithIdentifier:@"Date"];
		date.width = 140;
		date.resizingMask = NSTableColumnNoResizing;
		[_table addTableColumn:date];
		NSTableColumn* message = [[NSTableColumn alloc] initWithIdentifier:@"Message"];
		// Adding the date column can shrink the table to just that column's width.
		message.minWidth = 120;
		message.width = MAX(message.minWidth, scroll.contentSize.width - date.width);
		message.resizingMask = NSTableColumnAutoresizingMask;
		[_table addTableColumn:message];
		_table.delegate = self;
		_table.dataSource = self;
		scroll.documentView = _table;
		window.contentView = scroll;
		[_table sizeToFit];
		window.initialFirstResponder = _table;
	}
	return self;
}

- (void) setLog:(MBSyncLog *)log
{
	NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
	[center removeObserver:self name:MBSyncLogChanged object:_log];
	_log = log;
	[center addObserver:self selector:@selector(logChanged:) name:MBSyncLogChanged object:log];
	[self reload];
}

- (void) showWindow:(id)sender
{
	[self reload];
	[super showWindow:sender];
	if (_lines.count) {
		[_table scrollRowToVisible:0];
	}
}

- (void) logChanged:(NSNotification *)notification
{
	if (self.window.visible) {
		[self reload];
	}
}

- (void) reload
{
	_lines = self.log.displayLines;
	[_table reloadData];
}

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return _lines.count;
}

- (NSView *) tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
	BOOL isDate = [column.identifier isEqual:@"Date"];
	NSTableCellView* cell = [tableView makeViewWithIdentifier:column.identifier owner:self];
	if (!cell) {
		cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
		cell.identifier = column.identifier;
		NSTextField* label = isDate ? [NSTextField labelWithString:@""] : [NSTextField wrappingLabelWithString:@""];
		label.font = [NSFont systemFontOfSize:12];
		label.selectable = YES;
		label.translatesAutoresizingMaskIntoConstraints = NO;
		[cell addSubview:label];
		cell.textField = label;
		[NSLayoutConstraint activateConstraints:@[
			[label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:10],
			[label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-10],
			[label.topAnchor constraintEqualToAnchor:cell.topAnchor constant:10],
			[label.heightAnchor constraintGreaterThanOrEqualToConstant:15],
			[cell.bottomAnchor constraintGreaterThanOrEqualToAnchor:label.bottomAnchor constant:10]
		]];
	}

	// Split only at the timestamp delimiter. Keep undated warnings and older lines readable.
	NSString* line = _lines[row];
	NSRange separator = [line rangeOfString:@"  "];
	NSDate* date = separator.location == NSNotFound ? nil : [MBNote dateFromString:[line substringToIndex:separator.location]];
	if (isDate) {
		cell.textField.stringValue = date ? [_dateFormatter stringFromDate:date] : @"";
	}
	else {
		cell.textField.stringValue = date ? [line substringFromIndex:NSMaxRange(separator)] : line;
	}
	return cell;
}

- (void) copy:(id)sender
{
	NSArray* selected = [_lines objectsAtIndexes:_table.selectedRowIndexes];
	if (selected.count) {
		NSPasteboard* board = NSPasteboard.generalPasteboard;
		[board clearContents];
		[board setString:[selected componentsJoinedByString:@"\n"] forType:NSPasteboardTypeString];
	}
}

@end
