#import <Cocoa/Cocoa.h>
@class MBNote;

@interface MBNoteCell : NSTableCellView
- (void) setupWithNote:(MBNote *)note;
@end
