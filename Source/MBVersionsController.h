#import "MBNotesSync.h"

@interface MBVersionsController : NSWindowController <NSTableViewDataSource, NSTableViewDelegate>

@property (readonly) BOOL isCurrent;
- (instancetype) initWithNote:(MBNote *)note sync:(MBNotesSync *)sync;
- (void) loadVersions:(id)sender;
- (void) dismiss:(id)sender;

@end
