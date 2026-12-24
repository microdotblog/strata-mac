#import <Foundation/Foundation.h>
@class MBNote;

@interface MBNotesFolder : NSObject

@property (readonly) NSURL* url;
- (instancetype) initWithRoot:(NSURL *)root changeHandler:(void (^)(NSSet* ids))handler error:(NSError **)error;
- (NSArray *) fileIDs;
- (NSString *) readFile:(NSString *)localID;
- (BOOL) writeNote:(MBNote *)note error:(NSError **)error;
- (BOOL) removeNote:(MBNote *)note error:(NSError **)error;

@end
