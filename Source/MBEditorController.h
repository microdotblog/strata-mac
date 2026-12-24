#import <Cocoa/Cocoa.h>
#import "MBNotesStore.h"
#import "MBNotesTextView.h"

@interface MBEditorController : NSViewController <NSTextViewDelegate>

@property (strong, nonatomic) MBNote* note;
@property (readonly) MBNotesTextView* textView;
- (instancetype) initWithStore:(MBNotesStore *)store;

@end
