#import <Cocoa/Cocoa.h>
#import "MBNotesSync.h"
#import "MBEditorController.h"

@interface MBNotesController : NSWindowController <NSTableViewDelegate, NSTableViewDataSource, NSToolbarDelegate, NSWindowDelegate>

@property (readonly) MBNotesStore* store;
@property (readonly) MBEditorController* editor;
@property (readonly) NSTableView* tableView;
@property (strong, nonatomic) MBNotesSync* sync;
@property (readonly) NSNumber* selectedNotebookID;
@property (readonly) NSMenu* viewMenu;

- (instancetype) initWithStore:(MBNotesStore *)store;
- (void) saveSession;
- (void) restoreSession;
- (void) configureNoteMenu:(NSMenu *)menu;
- (BOOL) importNotes:(MBNoteImport *)source notebookID:(NSNumber *)notebookID error:(NSError **)error;
- (void) newNote:(id)sender;
- (void) dictateNote:(id)sender;
- (void) focusSearch:(id)sender;
- (void) showSettings:(id)sender;
- (void) selectNotebookID:(NSNumber *)notebookID;
- (void) openRow:(id)sender;
- (void) copyHTML:(id)sender;
- (void) deleteNote:(id)sender;
- (void) duplicateNote:(NSMenuItem *)sender;
- (void) updateStatus;
- (void) closeEditors;

@end
