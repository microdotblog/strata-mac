#import <Cocoa/Cocoa.h>

@interface MBAppDelegate : NSObject <NSApplicationDelegate, NSMenuItemValidation>
@property (readonly) NSString* pendingUsername;
- (NSError *) saveSecretKey:(NSString *)key forUsername:(NSString *)username;
- (void) signIn:(id)sender;
@end
