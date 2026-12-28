#import <Cocoa/Cocoa.h>

@interface MBNotesKeyPanel : NSPanel

@property (copy, readonly) NSString* secretKey;

- (instancetype) initWithUsername:(NSString *)username;
+ (NSSecureTextField *) secretKeyField;
+ (NSURL *) settingsURL;
+ (void) openSettings:(id)sender;

@end
