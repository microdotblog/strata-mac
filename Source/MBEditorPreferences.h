#import <Cocoa/Cocoa.h>

extern NSNotificationName const MBEditorPreferencesChanged;

@interface MBEditorPreferences : NSObject

@property (copy) NSString* fontFamily;
@property (assign) NSInteger fontSize;
@property (assign) NSInteger lineSpacing;
@property (assign) NSInteger editorWidth;
@property (readonly) NSFont* font;

+ (instancetype) current;
+ (NSFont *) fontForFamily:(NSString *)family size:(CGFloat)size;
- (void) save;

@end
