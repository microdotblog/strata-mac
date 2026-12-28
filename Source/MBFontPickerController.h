#import <Cocoa/Cocoa.h>

@interface MBFontPickerController : NSViewController

- (instancetype) initWithFamily:(NSString *)family selection:(void (^)(NSString* family))selection;

@end
