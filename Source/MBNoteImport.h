#import <Foundation/Foundation.h>

@interface MBNoteImport : NSObject

@property (readonly) NSString* folderName;
@property (readonly) NSArray<NSString*>* texts;
+ (BOOL) supportsFile:(NSURL *)url;
- (instancetype) initWithURL:(NSURL *)url error:(NSError **)error;

@end
