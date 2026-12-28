#import "MBEditorPreferences.h"

NSNotificationName const MBEditorPreferencesChanged = @"MBEditorPreferencesChanged";
static NSString* const EditorDefaults = @"EditorPreferences";

@implementation MBEditorPreferences

- (instancetype) init
{
	self = [super init];
	if (self) {
		_fontSize = 15;
		_editorWidth = 840;
	}
	return self;
}

+ (instancetype) current
{
	NSDictionary* values = [NSUserDefaults.standardUserDefaults dictionaryForKey:EditorDefaults];
	MBEditorPreferences* preferences = [[self alloc] init];
	preferences.fontFamily = values[@"family"];
	NSInteger size = [values[@"size"] integerValue];
	if (size >= 10 && size <= 36) {
		preferences.fontSize = size;
	}
	preferences.lineSpacing = [values[@"spacing"] integerValue];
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
	NSMutableDictionary* values = [@{ @"size": @(self.fontSize), @"spacing": @(self.lineSpacing), @"width": @(self.editorWidth) } mutableCopy];
	values[@"family"] = self.fontFamily;
	[NSUserDefaults.standardUserDefaults setObject:values forKey:EditorDefaults];
	[NSNotificationCenter.defaultCenter postNotificationName:MBEditorPreferencesChanged object:self];
}

@end
