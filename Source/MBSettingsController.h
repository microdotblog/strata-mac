#import <Cocoa/Cocoa.h>
@class MBNotesController;

@interface MBSettingsController : NSWindowController <NSTableViewDataSource, NSTableViewDelegate>

- (instancetype) initWithMainController:(MBNotesController *)main;
- (void) updateStatus;

@end
