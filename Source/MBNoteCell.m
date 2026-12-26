#import "MBNoteCell.h"
#import "MBNote.h"

@implementation MBNoteCell
{
	NSTextField* _preview;
	NSLayoutConstraint* _titleTrailing;
}

- (instancetype) initWithFrame:(NSRect)frame
{
	self = [super initWithFrame:frame];
	if (self) {
		NSTextField* title = [NSTextField labelWithString:@""];
		self.textField = title;
		self.textField.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
		_preview = [NSTextField labelWithString:@""];
		_preview.font = [NSFont systemFontOfSize:12];
		NSImageView* pin = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"pin.fill" accessibilityDescription:@"Pinned"]];
		pin.translatesAutoresizingMaskIntoConstraints = NO;
		pin.contentTintColor = NSColor.secondaryLabelColor;
		[self addSubview:pin];
		self.imageView = pin;
		for (NSTextField* field in @[ title, _preview ]) {
			field.translatesAutoresizingMaskIntoConstraints = NO;
			field.lineBreakMode = NSLineBreakByTruncatingTail;
			[field setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
			[self addSubview:field];
			[field.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10].active = YES;
		}
		[pin.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10].active = YES;
		[pin.centerYAnchor constraintEqualToAnchor:title.centerYAnchor].active = YES;
		[_preview.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10].active = YES;
		_titleTrailing = [title.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10];
		_titleTrailing.active = YES;
		[self.textField.topAnchor constraintEqualToAnchor:self.topAnchor constant:9].active = YES;
		[_preview.topAnchor constraintEqualToAnchor:self.textField.bottomAnchor constant:4].active = YES;
	}
	return self;
}

- (void) setBackgroundStyle:(NSBackgroundStyle)style
{
	[super setBackgroundStyle:style];
	_preview.textColor = style == NSBackgroundStyleEmphasized ? NSColor.alternateSelectedControlTextColor : NSColor.secondaryLabelColor;
}

- (void) setupWithNote:(MBNote *)note
{
	self.textField.stringValue = note.title;
	self.imageView.hidden = !note.isPinned;
	_titleTrailing.constant = note.isPinned ? -32 : -10;
	NSString* date = [NSDateFormatter localizedStringFromDate:note.updatedAt dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterNoStyle];
	NSString* preview = [note.preview stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
	_preview.stringValue = [NSString stringWithFormat:@"%@  %@%@", date, note.isShared ? @"Shared · " : @"", preview];
	self.toolTip = note.title;
}

@end
