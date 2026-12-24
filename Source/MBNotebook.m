#import "MBNotebook.h"

@implementation MBNotebook

+ (NSArray<NSDictionary*> *) colorPresets
{
	// Keep light and dark paper colors paired as in Micro.blog's notebook_colors.json.
	return @[
		@{ @"name": @"Yellow", @"light": @"#fef9da", @"dark": @"#131825" },
		@{ @"name": @"Peach", @"light": @"#feebda", @"dark": @"#a24b5b" },
		@{ @"name": @"Green", @"light": @"#e6f4eb", @"dark": @"#3e7a70" },
		@{ @"name": @"Blue", @"light": @"#dae4f9", @"dark": @"#4e78c8" },
		@{ @"name": @"Purple", @"light": @"#f4dbfc", @"dark": @"#4b307c" }
	];
}

+ (NSColor *) colorFromHex:(NSString *)s
{
	if (![s isKindOfClass:NSString.class] || ![s hasPrefix:@"#"] || s.length != 7) {
		return nil;
	}
	unsigned int rgb;
	NSScanner* scanner = [NSScanner scannerWithString:[s substringFromIndex:1]];
	if (![scanner scanHexInt:&rgb] || !scanner.isAtEnd) {
		return nil;
	}
	return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
}

+ (NSImage *) swatchForColors:(NSDictionary *)colors
{
	return [self notebookWithItem:@{ @"_microblog": @{ @"colors": colors } }].swatch;
}

- (NSImage *) swatch
{
	NSColor* light = self.lightColor ?: [NSColor colorNamed:@"color_highlight_background"];
	NSColor* dark = self.darkColor ?: NSColor.secondaryLabelColor;
	return [NSImage imageWithSize:NSMakeSize(16, 16) flipped:NO drawingHandler:^BOOL(NSRect rect) {
		NSBezierPath* cover = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1.5, 0.5, 13, 15) xRadius:2 yRadius:2];
		[light setFill];
		[cover fill];
		[[dark colorWithAlphaComponent:0.65] setStroke];
		[cover stroke];
		[NSBezierPath strokeLineFromPoint:NSMakePoint(4.5, 1) toPoint:NSMakePoint(4.5, 15)];
		return YES;
	}];
}

+ (instancetype) notebookWithItem:(NSDictionary *)item
{
	MBNotebook* notebook = [[MBNotebook alloc] init];
	notebook.name = item[@"title"];
	notebook.notebookID = item[@"id"];
	NSDictionary* metadata = item[@"_microblog"];
	NSDictionary* colors = [metadata isKindOfClass:NSDictionary.class] ? metadata[@"colors"] : nil;
	if ([colors isKindOfClass:NSDictionary.class]) {
		notebook.lightColor = [self colorFromHex:colors[@"light"]];
		notebook.darkColor = [self colorFromHex:colors[@"dark"]];
	}
	return notebook;
}

- (NSColor *) paperColor
{
	NSColor* light = [self.lightColor blendedColorWithFraction:0.5 ofColor:NSColor.whiteColor];
	NSColor* dark = self.darkColor;
	return [NSColor colorWithName:nil dynamicProvider:^NSColor* (NSAppearance* appearance) {
		NSString* match = [appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
		NSColor* color = [match isEqual:NSAppearanceNameDarkAqua] ? dark : light;
		return color ?: [NSColor colorNamed:@"color_highlight_background"];
	}];
}

@end
