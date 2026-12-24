#import "FMDB.h"
@class MBNote;

@interface MBNotesDatabase : FMDatabase

- (instancetype) initWithRoot:(NSURL *)root error:(NSError **)error;
- (NSArray *) notesForUser:(NSString *)username;
- (BOOL) containsFile:(NSString *)localID;
- (BOOL) saveNote:(MBNote *)note username:(NSString *)username;
- (BOOL) removeNote:(MBNote *)note;
- (BOOL) claimLocalNotesForUser:(NSString *)username;
- (BOOL) saveNotebooks:(NSArray *)items username:(NSString *)username;
- (NSArray *) notebooksForUser:(NSString *)username;

@end
