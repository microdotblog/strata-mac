#import <Cocoa/Cocoa.h>
#import "MBNotesStore.h"
#import "MBNotesTextView.h"

@interface MBEditorController : NSViewController <NSTextViewDelegate>

@property (strong, nonatomic) MBNote* note;
@property (strong, nonatomic) NSNumber* selectedNotebookID;
@property (copy, nonatomic) NSString* searchText;
@property (readonly) BOOL hasSearchMatches;
@property (readonly) MBNotesTextView* textView;
@property (nonatomic, getter=isPreviewing) BOOL previewing;
- (void) focusContent;
- (void) showFirstSearchMatch;
- (void) findMatchBackwards:(BOOL)backwards;
- (instancetype) initWithStore:(MBNotesStore *)store;
+ (BOOL) writeLinkForNote:(MBNote *)note toPasteboard:(NSPasteboard *)pasteboard;

@end
