#import <Cocoa/Cocoa.h>
@class MBNotesController;

@interface MBSettingsController : NSWindowController <NSTableViewDataSource, NSTableViewDelegate>

- (instancetype) initWithMainController:(MBNotesController *)main;
- (void) showNotebooks:(id)sender;
- (void) showSecretKey:(id)sender;
- (void) updateStatus;

@end
