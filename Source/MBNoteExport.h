#import <Foundation/Foundation.h>
@class MBNote, MBNotesStore;

// Immutable Markdown snapshots can be written off the main thread.
@interface MBNoteExport : NSObject

@property (readonly) NSString* name;
@property (readonly) NSUInteger count;
@property (readonly) BOOL isNotebook;
+ (NSString *) filenameStemForNote:(MBNote *)note;
- (instancetype) initWithNote:(MBNote *)note;
- (instancetype) initWithNotebookID:(NSNumber *)notebookID store:(MBNotesStore *)store;
// For a notebook, destination is the parent of the new folder.
- (NSURL *) writeToURL:(NSURL *)destination error:(NSError **)error;

@end
