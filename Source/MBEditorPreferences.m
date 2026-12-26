#import "MBEditorPreferences.h"

NSNotificationName const MBEditorPreferencesChanged = @"MBEditorPreferencesChanged";
static NSString* const EditorDefaults = @"EditorPreferences";

@implementation MBEditorPreferences

- (instancetype) init
{
	self = [super init];
	if (self) {
		_fontSize = 15;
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
	preferences.editorWidth = [values[@"width"] integerValue];
	return preferences;
}

- (NSFont *) font
{
	if (self.fontFamily.length) {
		NSFont* font = [NSFontManager.sharedFontManager fontWithFamily:self.fontFamily traits:0 weight:5 size:self.fontSize];
		if (font) {
			return font;
		}
	}
	return [NSFont systemFontOfSize:self.fontSize];
}

- (void) save
{
	NSMutableDictionary* values = [@{ @"size": @(self.fontSize), @"spacing": @(self.lineSpacing), @"width": @(self.editorWidth) } mutableCopy];
	values[@"family"] = self.fontFamily;
	[NSUserDefaults.standardUserDefaults setObject:values forKey:EditorDefaults];
	[NSNotificationCenter.defaultCenter postNotificationName:MBEditorPreferencesChanged object:self];
}

@end
