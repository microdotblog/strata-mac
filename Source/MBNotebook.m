#import "MBNotebook.h"

@implementation MBNotebook

+ (NSColor *) colorFromHex:(NSString *)s
{
	if (![s isKindOfClass:NSString.class] || ![s hasPrefix:@"#"] || s.length != 7) {
		return nil;
	}
	unsigned int rgb;
	if (![[NSScanner scannerWithString:[s substringFromIndex:1]] scanHexInt:&rgb]) {
		return nil;
	}
	return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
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
