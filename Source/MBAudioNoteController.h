#import <Cocoa/Cocoa.h>
@class MBClient;

@interface MBAudioNoteController : NSWindowController

@property (readonly) BOOL isProcessing;
@property (copy) void (^processingStartedHandler)(void);

- (instancetype) initWithClient:(MBClient *)client completion:(void (^)(NSString* transcript, NSError* error))handler;
- (void) beginSheetForWindow:(NSWindow *)window;
- (void) cancel:(id)sender;

@end
