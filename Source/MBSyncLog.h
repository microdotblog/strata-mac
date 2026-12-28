#import <Foundation/Foundation.h>

extern NSNotificationName const MBSyncLogChanged;

// Main-thread log shared by the store, its sync queue and the Logs window.
@interface MBSyncLog : NSObject
@property (readonly) NSURL* fileURL;
@property (readonly) NSArray<NSString*>* displayLines;
- (instancetype) initWithRoot:(NSURL *)root;
- (void) record:(NSString *)event;
- (void) recordError:(NSError *)error operation:(NSString *)operation;
@end
