#import "MBNotesStore.h"
#import "MBClient.h"

@interface MBNotesSync : NSObject

@property (readonly) MBNotesStore* store;
@property (readonly) MBClient* client;
@property (readonly) NSString* secretKeyPreview;
@property (readonly) BOOL busy;
@property (readonly) BOOL ready;
@property (readonly) BOOL savingDraft;
@property (readonly) BOOL canCreateNotebook;
@property (readonly) BOOL canDeleteNotebook;
@property (readonly) NSError* error;
@property (readonly) NSString* warning;
@property (copy) void (^stateChanged)(void);

- (instancetype) initWithStore:(MBNotesStore *)store client:(MBClient *)client;
- (void) start;
- (void) stop;
- (void) refresh;
- (void) refreshAutomatically;
- (void) pushChanges;
// Returns YES if writes are still in flight. In that case completion runs once when sync settles.
- (BOOL) pushPendingChangesWithCompletion:(void (^)(void))completion;
- (BOOL) isNoteUnreadable:(MBNote *)note;
- (void) saveDraftPostForNote:(MBNote *)note completion:(void (^)(NSError* error))completion;
- (void) setShared:(BOOL)shared forNote:(MBNote *)note completion:(void (^)(NSError* error))completion;
- (void) fetchVersionsForNote:(MBNote *)note completion:(void (^)(NSArray* items, NSError* error))completion;
- (NSString *) textForVersion:(NSDictionary *)item;
- (void) saveNotebookID:(NSNumber *)notebookID name:(NSString *)name colors:(NSDictionary *)colors completion:(MBResponse)completion;
- (void) deleteNotebookID:(NSNumber *)notebookID completion:(MBResponse)completion;

@end
