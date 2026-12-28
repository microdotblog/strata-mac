#import <Foundation/Foundation.h>

typedef void (^MBResponse)(NSDictionary* response, NSError* error);

@interface MBClient : NSObject

@property (copy, readonly) NSString* username;
@property (copy, readonly) NSString* plan;
@property (copy, readonly) NSString* secretKey;
@property (readonly) BOOL usingAI;
@property (copy) void (^dictationAccessChanged)(void);
- (instancetype) initWithCredentials:(NSDictionary *)credentials;
- (instancetype) clientWithSecretKey:(NSString *)key;
- (void) reportStats;
- (void) checkDictationAccess:(void (^)(NSError* error))completion;
- (void) fetchCloudKeysWithCompletion:(void (^)(NSArray* keys))completion;
- (NSURLSessionDataTask *) request:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters completion:(MBResponse)completion;
+ (NSDictionary *) savedCredentials;
- (BOOL) saveCredentials;
+ (BOOL) removeCredentials;
+ (NSError *) errorWithMessage:(NSString *)message;

@end
