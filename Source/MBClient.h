#import <Foundation/Foundation.h>

typedef void (^MBResponse)(NSDictionary* response, NSError* error);

@interface MBClient : NSObject

@property (copy, readonly) NSString* username;
@property (copy, readonly) NSString* plan;
@property (copy, readonly) NSString* secretKey;
- (instancetype) initWithCredentials:(NSDictionary *)credentials;
- (void) request:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters completion:(MBResponse)completion;
+ (NSDictionary *) savedCredentials;
- (BOOL) saveCredentials;
+ (BOOL) removeCredentials;
+ (NSError *) errorWithMessage:(NSString *)message;
+ (NSString *) codeFromURL:(NSURL *)url;

@end
