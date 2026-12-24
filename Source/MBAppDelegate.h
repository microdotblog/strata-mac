#import <Cocoa/Cocoa.h>

@interface MBAppDelegate : NSObject <NSApplicationDelegate, NSMenuItemValidation>
- (void) signIn:(id)sender;
- (void) syncNow:(id)sender;
@end
