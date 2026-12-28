#import <Foundation/Foundation.h>
@class MBNote;

@interface MBNotesFolder : NSObject

@property (readonly) NSURL* url;
@property (readonly) BOOL watching;
- (instancetype) initWithRoot:(NSURL *)root mappings:(NSArray *)mappings changeHandler:(void (^)(NSSet* names))handler error:(NSError **)error;
- (NSArray *) filenames;
- (NSString *) readFile:(NSString *)filename;
// Maps each regular file to its note UUID, or NSNull for a new file.
- (NSDictionary *) ownersForFilenames:(NSSet *)names;
- (BOOL) trackFile:(NSString *)filename forNote:(MBNote *)note;
- (void) checkForRenames:(NSArray<MBNote*> *)notes;
- (BOOL) needsRename:(MBNote *)note;
- (BOOL) writeNote:(MBNote *)note error:(NSError **)error;
- (BOOL) removeNote:(MBNote *)note error:(NSError **)error;

@end
