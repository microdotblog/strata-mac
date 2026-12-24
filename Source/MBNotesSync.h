#import "MBNotesStore.h"
#import "MBClient.h"

@interface MBNotesSync : NSObject

@property (readonly) BOOL busy;
@property (readonly) BOOL ready;
@property (readonly) BOOL canCreateNotebook;
@property (readonly) NSError* error;
@property (copy) void (^stateChanged)(void);

- (instancetype) initWithStore:(MBNotesStore *)store client:(MBClient *)client;
- (void) start;
- (void) stop;
- (void) refresh;
- (void) pushChanges;
- (void) saveNotebookID:(NSNumber *)notebookID name:(NSString *)name colors:(NSDictionary *)colors completion:(MBResponse)completion;
- (void) deleteNotebookID:(NSNumber *)notebookID completion:(MBResponse)completion;

@end
