#import "FMDB.h"
@class MBNote;

@interface MBNotesDatabase : FMDatabase

- (instancetype) initWithRoot:(NSURL *)root error:(NSError **)error;
- (BOOL) importNotes:(NSArray<MBNote*> *)notes notebooks:(NSArray *)books username:(NSString *)username;
- (BOOL) replaceLocalNotebookID:(NSNumber *)localID withID:(NSNumber *)serverID notebooks:(NSArray *)books username:(NSString *)username;
- (NSArray *) notesForUser:(NSString *)username;
- (NSArray *) fileMappings;
- (BOOL) saveNote:(MBNote *)note username:(NSString *)username;
- (BOOL) removeNote:(MBNote *)note;
- (BOOL) claimLocalNotesForUser:(NSString *)username;
- (BOOL) saveNotebooks:(NSArray *)items username:(NSString *)username;
- (NSArray *) notebooksForUser:(NSString *)username;
- (NSString *) syncCheckpointForUser:(NSString *)username;
- (BOOL) saveSyncCheckpoint:(NSString *)checkpoint username:(NSString *)username;
- (void) saveEditorSession:(NSDictionary *)session username:(NSString *)username;
- (NSDictionary *) editorSessionForUser:(NSString *)username;

@end
