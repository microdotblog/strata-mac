#import "MBNotesStore.h"
#import "MBClient.h"

@interface MBNotesSync : NSObject

@property (readonly) BOOL busy;
@property (readonly) NSError* error;
@property (copy) void (^stateChanged)(void);

- (instancetype) initWithStore:(MBNotesStore *)store client:(MBClient *)client;
- (void) start;
- (void) stop;
- (void) refresh;
- (void) pushChanges;

@end
