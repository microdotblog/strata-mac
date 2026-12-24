#import <Cocoa/Cocoa.h>
#import "MBNote.h"
#import "MBNotebook.h"
#import "MBNotesFolder.h"

extern NSNotificationName const MBNotesChanged;
extern NSNotificationName const MBNotesEdited;
extern NSNotificationName const MBNotesSaveFailed;

@interface MBNotesStore : NSObject

@property (readonly) NSString* username;
@property (readonly) NSArray* notes;
@property (readonly) NSArray* notebooks;
@property (readonly) MBNotesFolder* folder;
@property (readonly) NSError* saveError;

- (instancetype) initWithRoot:(NSURL *)root username:(NSString *)username error:(NSError **)error;
- (BOOL) connectAccount:(NSString *)username;
- (MBNote *) newNoteInNotebook:(NSNumber *)notebookID;
- (void) editNote:(MBNote *)note text:(NSString *)text;
- (void) deleteNote:(MBNote *)note;
- (void) forgetNote:(MBNote *)note;
- (BOOL) saveNote:(MBNote *)note;
- (BOOL) flush;
- (void) importFiles:(NSSet *)ids;
- (BOOL) mergeNotes:(NSArray *)remote notebooks:(NSArray *)notebooks;
- (void) notifyChange:(MBNote *)note;

@end
