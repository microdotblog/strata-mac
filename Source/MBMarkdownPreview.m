#import "MBMarkdownPreview.h"
#import "MBEditorPreferences.h"

@implementation MBMarkdownPreview

+ (NSAttributedString *) render:(NSString *)text preferences:(MBEditorPreferences *)preferences
{
	NSFont* base = preferences.font;
	NSMutableParagraphStyle* baseStyle = [NSMutableParagraphStyle new];
	baseStyle.lineHeightMultiple = preferences.lineHeight;
	NSAttributedString* markdown = [[NSAttributedString alloc] initWithMarkdownString:text options:nil baseURL:nil error:NULL];
	if (!markdown) {
		return [[NSAttributedString alloc] initWithString:text attributes:@{ NSFontAttributeName: base,
			NSParagraphStyleAttributeName: baseStyle, NSForegroundColorAttributeName: NSColor.textColor }];
	}
	// Foundation supplies block semantics without separators. Build a display-only
	// string so list markers and paragraph breaks never enter the Markdown source.
	NSMutableAttributedString* output = [NSMutableAttributedString new];
	NSFontManager* fonts = NSFontManager.sharedFontManager;
	__block NSInteger lastListItem = -1;
	[markdown enumerateAttribute:NSPresentationIntentAttributeName inRange:NSMakeRange(0, markdown.length) options:0
		usingBlock:^(NSPresentationIntent* block, NSRange range, BOOL* stop) {
		NSPresentationIntent* listItem = nil;
		BOOL quote = NO;
		for (NSPresentationIntent* parent = block.parentIntent; parent; parent = parent.parentIntent) {
			if (!listItem && parent.intentKind == NSPresentationIntentKindListItem) {
				listItem = parent;
			}
			if (parent.intentKind == NSPresentationIntentKindBlockQuote) {
				quote = YES;
			}
		}
		BOOL header = block.intentKind == NSPresentationIntentKindHeader;
		BOOL codeBlock = block.intentKind == NSPresentationIntentKindCodeBlock;
		BOOL cell = block.intentKind == NSPresentationIntentKindTableCell;
		BOOL bold = header || (cell && block.parentIntent.intentKind == NSPresentationIntentKindTableHeaderRow);
		NSFont* body = base;
		NSMutableParagraphStyle* style = [baseStyle mutableCopy];
		if (header) {
			CGFloat scale = 1.08;
			switch (block.headerLevel) {
				case 1:
					scale = 1.5;
					style.paragraphSpacing = 10;
					break;
				case 2:
					scale = 1.25;
					style.paragraphSpacing = 8;
					break;
				case 3:
					style.paragraphSpacing = 6;
					break;
			}
			body = [fonts convertFont:base toSize:round(base.pointSize * scale)];
		}
		NSColor* color = quote ? NSColor.secondaryLabelColor : NSColor.textColor;
		style.paragraphSpacingBefore = !output.length ? 0 : (header ? 16 : (listItem || cell ? 4 : 10));
		CGFloat indent = (quote ? 18 : 0) + (listItem ? 24 * MIN(5, listItem.indentationLevel) : 0);
		style.firstLineHeadIndent = style.headIndent = indent;
		if (output.length) {
			NSString* separator = cell && block.column > 0 ? @"\t" : @"\n";
			NSDictionary* previous = [output attributesAtIndex:output.length - 1 effectiveRange:NULL];
			[output appendAttributedString:[[NSAttributedString alloc] initWithString:separator attributes:@{
				NSFontAttributeName: previous[NSFontAttributeName], NSParagraphStyleAttributeName: previous[NSParagraphStyleAttributeName]
			}]];
		}
		if (listItem && lastListItem != listItem.identity) {
			lastListItem = listItem.identity;
			BOOL ordered = listItem.parentIntent.intentKind == NSPresentationIntentKindOrderedList;
			NSString* marker = ordered ? [NSString stringWithFormat:@"%ld.  ", (long)listItem.ordinal] : @"•  ";
			style.firstLineHeadIndent -= 24;
			[output appendAttributedString:[[NSAttributedString alloc] initWithString:marker attributes:@{
				NSFontAttributeName: base, NSParagraphStyleAttributeName: style, NSForegroundColorAttributeName: color
			}]];
		}
		[markdown enumerateAttributesInRange:range options:0 usingBlock:^(NSDictionary* attributes, NSRange run, BOOL* stopRun) {
			NSInlinePresentationIntent intent = [attributes[NSInlinePresentationIntentAttributeName] unsignedIntegerValue];
			BOOL code = codeBlock || (intent & NSInlinePresentationIntentCode);
			NSFont* font = code ? [NSFont monospacedSystemFontOfSize:body.pointSize * 0.92 weight:NSFontWeightRegular] : body;
			if (bold || (intent & NSInlinePresentationIntentStronglyEmphasized)) {
				font = [fonts convertFont:font toHaveTrait:NSBoldFontMask];
			}
			if (intent & NSInlinePresentationIntentEmphasized) {
				font = [fonts convertFont:font toHaveTrait:NSItalicFontMask];
			}
			NSMutableDictionary* display = [@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color,
				NSParagraphStyleAttributeName: style } mutableCopy];
			if (code) {
				display[NSBackgroundColorAttributeName] = [NSColor.labelColor colorWithAlphaComponent:0.07];
			}
			if (intent & NSInlinePresentationIntentStrikethrough) {
				display[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
			}
			// Never fetch remote images or open local files from a note.
			NSURL* url = attributes[NSLinkAttributeName] ?: attributes[NSImageURLAttributeName];
			if ([url isKindOfClass:NSURL.class] && [@[@"https", @"http", @"mailto"] containsObject:url.scheme.lowercaseString]) {
				display[NSLinkAttributeName] = url;
			}
			NSString* part = [markdown.string substringWithRange:run];
			if (codeBlock && [part hasSuffix:@"\n"] && NSMaxRange(run) == NSMaxRange(range)) {
				part = [part substringToIndex:part.length - 1];
			}
			[output appendAttributedString:[[NSAttributedString alloc] initWithString:part attributes:display]];
		}];
	}];
	return output;
}

@end
