#import <Cocoa/Cocoa.h>

extern NSNotificationName const MBEditorPreferencesChanged;

enum {
	MBEditorMinimumFontSize = 12,
	MBEditorMaximumFontSize = 30
};

@interface MBEditorPreferences : NSObject

@property (copy) NSString* fontFamily;
@property (assign) NSInteger fontSize;
@property (assign) CGFloat lineHeight;
@property (assign) NSInteger editorWidth;
@property (readonly) NSFont* font;

+ (instancetype) current;
+ (NSArray<NSNumber*> *) lineHeights;
+ (NSFont *) fontForFamily:(NSString *)family size:(CGFloat)size;
- (void) save;

@end
