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
	if (![s isKindOfClass:NSString.class] || ![s hasPrefix:@"#"] || (s.length != 4 && s.length != 7 && s.length != 9)) {
		return nil;
	}
	unsigned int rgb;
	NSScanner* scanner = [NSScanner scannerWithString:[s substringFromIndex:1]];
	scanner.charactersToBeSkipped = nil;
	if (![scanner scanHexInt:&rgb] || !scanner.isAtEnd) {
		return nil;
	}
	// Micro.blog accepts CSS #RGB, #RRGGBB and #RRGGBBAA notebook colors.
	if (s.length == 4) {
		return [NSColor colorWithSRGBRed:(rgb >> 8) / 15.0 green:((rgb >> 4) & 15) / 15.0 blue:(rgb & 15) / 15.0 alpha:1];
	}
	CGFloat alpha = 1;
	if (s.length == 9) {
		alpha = (rgb & 255) / 255.0;
		rgb >>= 8;
	}
	return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:alpha];
}

+ (NSImage *) swatchForColors:(NSDictionary *)colors
{
	return [self notebookWithItem:@{ @"_microblog": @{ @"colors": colors } }].swatch;
}

- (NSImage *) swatch
{
	NSColor* light = self.lightColor ?: self.darkColor ?: [NSColor colorNamed:@"color_highlight_background"];
	NSColor* dark = self.darkColor ?: light;
	return [NSImage imageWithSize:NSMakeSize(16, 16) flipped:NO drawingHandler:^BOOL(NSRect rect) {
		NSString* match = [NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
		NSBezierPath* square = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 1.5, 1.5) xRadius:2 yRadius:2];
		[([match isEqual:NSAppearanceNameDarkAqua] ? dark : light) setFill];
		[square fill];
		[[NSColor.labelColor colorWithAlphaComponent:0.22] setStroke];
		[square stroke];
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
