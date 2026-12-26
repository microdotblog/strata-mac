#import <Cocoa/Cocoa.h>

@interface MBNotesKeyPanel : NSPanel

@property (copy, readonly) NSString* secretKey;

- (instancetype) initWithUsername:(NSString *)username;
+ (NSSecureTextField *) secretKeyField;
+ (NSButton *) findKeyButton;
+ (void) openSettings:(id)sender;

@end
