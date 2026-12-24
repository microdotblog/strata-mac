#import "MBNotesTextView.h"


@implementation MBNotesTextView

- (NSArray *) readablePasteboardTypes
{
	return @[ NSPasteboardTypeString ];
}

- (NSArray *) acceptableDragTypes
{
	return self.readablePasteboardTypes;
}

- (BOOL) acceptsTextFromPasteboard:(NSPasteboard *)pasteboard
{
	return [pasteboard.types containsObject:NSPasteboardTypeString]
		&& ![pasteboard.types containsObject:NSPasteboardTypeFileURL]
		&& [pasteboard availableTypeFromArray:[NSFilePromiseReceiver readableDraggedTypes]] == nil
		&& [pasteboard availableTypeFromArray:[NSImage imageTypes]] == nil;
}

- (void) paste:(id)sender
{
	NSPasteboard* pasteboard = [NSPasteboard generalPasteboard];
	if (self.isEditable && [self acceptsTextFromPasteboard:pasteboard]) {
		NSString* text = [pasteboard stringForType:NSPasteboardTypeString];
		if (text != nil) {
			[self insertText:text replacementRange:self.selectedRange];
		}
	}
}

- (BOOL) readSelectionFromPasteboard:(NSPasteboard *)pasteboard type:(NSPasteboardType)type
{
	if (![type isEqualToString:NSPasteboardTypeString] || ![self acceptsTextFromPasteboard:pasteboard]) {
		return NO;
	}
	return [super readSelectionFromPasteboard:pasteboard type:type];
}

- (NSDragOperation) dragOperationForDraggingInfo:(id<NSDraggingInfo>)dragInfo type:(NSPasteboardType)type
{
	if (![self acceptsTextFromPasteboard:dragInfo.draggingPasteboard]) {
		return NSDragOperationNone;
	}
	return [super dragOperationForDraggingInfo:dragInfo type:type];
}

- (void) surroundSelection:(NSString *)left suffix:(NSString *)right
{
	NSRange range = self.selectedRange;
	NSString* selected = [self.string substringWithRange:range];
	NSString* wrapped = [NSString stringWithFormat:@"%@%@%@", left, selected, right];
	[self insertText:wrapped replacementRange:range];
	self.selectedRange = NSMakeRange(range.location + left.length, range.length);
}

- (void) applyFormatBold:(id)sender
{
	[self surroundSelection:@"**" suffix:@"**"];
}

- (void) applyFormatItalic:(id)sender
{
	[self surroundSelection:@"_" suffix:@"_"];
}

- (void) applyFormatLink:(id)sender
{
	[self surroundSelection:@"[" suffix:@"]()"];
	if (self.selectedRange.length) {
		self.selectedRange = NSMakeRange(NSMaxRange(self.selectedRange) + 2, 0);
	}
}

@end
