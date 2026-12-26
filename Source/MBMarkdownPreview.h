#import <Cocoa/Cocoa.h>
@class MBEditorPreferences;

@interface MBMarkdownPreview : NSObject
+ (NSAttributedString *) render:(NSString *)text preferences:(MBEditorPreferences *)preferences;
@end
