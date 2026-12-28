#import "MBEditorPreferences.h"

NSNotificationName const MBEditorPreferencesChanged = @"MBEditorPreferencesChanged";
static NSString* const EditorDefaults = @"EditorPreferences";

@implementation MBEditorPreferences

- (instancetype) init
{
	self = [super init];
	if (self) {
		_fontSize = 15;
		_lineHeight = 1.2;
		_editorWidth = 840;
	}
	return self;
}

+ (NSArray<NSNumber*> *) lineHeights
{
	return @[@1.0, @1.2, @1.4, @1.6];
}

+ (instancetype) current
{
	NSDictionary* values = [NSUserDefaults.standardUserDefaults dictionaryForKey:EditorDefaults];
	MBEditorPreferences* preferences = [[self alloc] init];
	preferences.fontFamily = values[@"family"];
	NSInteger size = [values[@"size"] integerValue];
	if (size > 0) {
		preferences.fontSize = MIN(MBEditorMaximumFontSize, MAX(MBEditorMinimumFontSize, size));
	}
	CGFloat height = values[@"lineHeight"] ? [values[@"lineHeight"] doubleValue] : preferences.lineHeight;
	if (!values[@"lineHeight"] && [values[@"spacing"] doubleValue] > 0) {
		// Convert the old extra points to a multiple of the saved font's natural line height.
		CGFloat natural = [[NSLayoutManager new] defaultLineHeightForFont:preferences.font];
		height = 1.0 + [values[@"spacing"] doubleValue] / natural;
	}
	for (NSNumber* option in self.lineHeights) {
		if (fabs(option.doubleValue - height) < fabs(preferences.lineHeight - height)) {
			preferences.lineHeight = option.doubleValue;
		}
	}
	// A missing value or the former Full Width setting (0) uses Wide.
	NSInteger width = [values[@"width"] integerValue];
	if (width > 0) {
		preferences.editorWidth = width;
	}
	return preferences;
}

- (NSFont *) font
{
	return [MBEditorPreferences fontForFamily:self.fontFamily size:self.fontSize];
}

+ (NSFont *) fontForFamily:(NSString *)family size:(CGFloat)size
{
	if (family.length) {
		NSFont* font = [NSFontManager.sharedFontManager fontWithFamily:family traits:0 weight:5 size:size];
		if (font) {
			return font;
		}
	}
	return [NSFont systemFontOfSize:size];
}

- (void) save
{
	NSMutableDictionary* values = [@{ @"size": @(self.fontSize), @"lineHeight": @(self.lineHeight), @"width": @(self.editorWidth) } mutableCopy];
	values[@"family"] = self.fontFamily;
	[NSUserDefaults.standardUserDefaults setObject:values forKey:EditorDefaults];
	[NSNotificationCenter.defaultCenter postNotificationName:MBEditorPreferencesChanged object:self];
}

@end
