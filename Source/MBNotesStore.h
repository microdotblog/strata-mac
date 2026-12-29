#import <Cocoa/Cocoa.h>
#import "MBNote.h"
#import "MBNotebook.h"
#import "MBNotesFolder.h"
#import "MBNoteImport.h"
#import "MBSyncLog.h"

extern NSNotificationName const MBNotesChanged;
extern NSNotificationName const MBNotesEdited;
extern NSNotificationName const MBNotesSaveFailed;

@interface MBNotesStore : NSObject

@property (readonly) NSString* username;
@property (readonly) NSArray* notes;
@property (readonly) NSArray* notebooks;
@property (readonly) NSNumber* defaultNotebookID;
@property (readonly) MBNotesFolder* folder;
@property (readonly) MBSyncLog* log;
@property (readonly) NSError* saveError;

- (instancetype) initWithRoot:(NSURL *)root username:(NSString *)username error:(NSError **)error;
- (BOOL) connectAccount:(NSString *)username;
- (MBNote *) newNoteInNotebook:(NSNumber *)notebookID;
- (MBNote *) newNoteInNotebook:(NSNumber *)notebookID text:(NSString *)text;
- (MBNote *) importNotes:(MBNoteImport *)source notebookID:(NSNumber *)notebookID error:(NSError **)error;
- (BOOL) replaceLocalNotebookID:(NSNumber *)localID withID:(NSNumber *)serverID;
- (void) editNote:(MBNote *)note text:(NSString *)text;
- (void) moveNote:(MBNote *)note toNotebookID:(NSNumber *)notebookID;
- (void) setPinned:(BOOL)pinned forNote:(MBNote *)note;
- (void) deleteNote:(MBNote *)note;
- (void) forgetNote:(MBNote *)note;
- (BOOL) saveNote:(MBNote *)note;
- (BOOL) flush;
- (void) saveEditorSession:(NSDictionary *)session;
- (NSDictionary *) editorSession;
- (NSString *) syncCheckpoint;
- (void) saveSyncCheckpoint:(NSString *)checkpoint;
- (void) importFiles:(NSSet *)names;
- (void) scanForExternalEdits;
- (NSArray *) initialDownloadIDsForNotebooks:(NSArray *)notebooks;
- (BOOL) showInitialPage:(NSArray *)notes notebooks:(NSArray *)notebooks;
- (void) discardInitialPage;
- (BOOL) mergeNotes:(NSArray *)remote notebooks:(NSArray *)notebooks;
- (BOOL) mergeNotes:(NSArray *)remote notebooks:(NSArray *)notebooks preservingNoteIDs:(NSSet *)preservedIDs;
- (void) notifyChange:(MBNote *)note;

@end
