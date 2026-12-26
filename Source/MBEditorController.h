#import <Cocoa/Cocoa.h>
#import "MBNotesStore.h"
#import "MBNotesTextView.h"

@interface MBEditorController : NSViewController <NSTextViewDelegate>

@property (strong, nonatomic) MBNote* note;
@property (strong, nonatomic) NSNumber* selectedNotebookID;
@property (readonly) MBNotesTextView* textView;
@property (nonatomic, getter=isPreviewing) BOOL previewing;
- (void) focusContent;
- (instancetype) initWithStore:(MBNotesStore *)store;
+ (void) writeLinkForNote:(MBNote *)note toPasteboard:(NSPasteboard *)pasteboard;

@end
