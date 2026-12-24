#import <Cocoa/Cocoa.h>
#import "MBNotesSync.h"
#import "MBEditorController.h"

@interface MBNotesController : NSWindowController <NSTableViewDelegate, NSTableViewDataSource, NSToolbarDelegate, NSWindowDelegate>

@property (readonly) MBNotesStore* store;
@property (readonly) MBEditorController* editor;
@property (readonly) NSTableView* tableView;
@property (strong, nonatomic) MBNotesSync* sync;
@property (readonly) NSNumber* selectedNotebookID;

- (instancetype) initWithStore:(MBNotesStore *)store;
- (void) newNote:(id)sender;
- (void) focusSearch:(id)sender;
- (void) showSettings:(id)sender;
- (void) selectNotebookID:(NSNumber *)notebookID;
- (void) openRow:(id)sender;
- (void) deleteNote:(id)sender;
- (void) updateStatus;
- (void) closeEditors;

@end
