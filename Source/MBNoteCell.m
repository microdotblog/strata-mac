#import "MBNoteCell.h"
#import "MBNote.h"

@implementation MBNoteCell
{
	NSTextField* _preview;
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
		for (NSTextField* field in @[ title, _preview ]) {
			field.translatesAutoresizingMaskIntoConstraints = NO;
			field.lineBreakMode = NSLineBreakByTruncatingTail;
			[field setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
			[self addSubview:field];
			[NSLayoutConstraint activateConstraints:@[
				[field.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:10],
				[field.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10]
			]];
		}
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
	NSString* date = [NSDateFormatter localizedStringFromDate:note.updatedAt dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterNoStyle];
	NSString* preview = [note.preview stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
	_preview.stringValue = [NSString stringWithFormat:@"%@  %@%@", date, note.isShared ? @"Shared · " : @"", preview];
	self.toolTip = note.title;
}

@end
