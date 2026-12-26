#import "MBClient.h"

// One browser authorization and its single-use PKCE verifier.
@interface MBSignIn : NSObject

@property (readonly) NSURL* authorizationURL;
- (instancetype) initWithClient:(MBClient *)client;
- (void) finishWithURL:(NSURL *)url completion:(MBResponse)completion;

@end
