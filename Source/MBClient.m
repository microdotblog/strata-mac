#import "MBClient.h"
#import <Security/Security.h>

@interface MBRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation MBRedirectDelegate
- (void) URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))handler
{
	handler(nil);
}
@end

@implementation MBClient
{
	NSString* _token;
}

- (instancetype) initWithCredentials:(NSDictionary *)credentials
{
	self = [super init];
	if (self) {
		_token = [credentials[@"token"] copy];
		_username = [credentials[@"username"] copy];
		_plan = [credentials[@"plan"] copy];
		_secretKey = [credentials[@"key"] copy];
	}
	return self;
}

+ (NSString *) codeFromURL:(NSURL *)url
{
	if (![url.scheme.lowercaseString isEqual:@"strata"] || ![url.host isEqual:@"signin"] ||
		url.user || url.password || url.port || url.query || url.fragment || url.pathComponents.count != 2) {
		return nil;
	}
	NSString* code = url.lastPathComponent;
	NSCharacterSet* invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEF"] invertedSet];
	return code.length == 32 && [code rangeOfCharacterFromSet:invalid].location == NSNotFound ? code : nil;
}

+ (NSError *) errorWithMessage:(NSString *)message
{
	return [NSError errorWithDomain:@"Strata" code:1 userInfo:@{ NSLocalizedDescriptionKey: message }];
}

+ (NSURLSession *) session
{
	static NSURLSession* session;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSURLSessionConfiguration* config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
		config.HTTPShouldSetCookies = NO;
		config.URLCache = nil;
		config.timeoutIntervalForRequest = 30;
		session = [NSURLSession sessionWithConfiguration:config delegate:[[MBRedirectDelegate alloc] init] delegateQueue:nil];
	});
	return session;
}

- (void) request:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters completion:(MBResponse)completion
{
	NSURL* url = [NSURL URLWithString:[@"https://micro.blog" stringByAppendingString:path]];
	NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url];
	request.HTTPMethod = method;
	[request setValue:@"Strata for Mac" forHTTPHeaderField:@"User-Agent"];
	[request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
	if (_token && [path hasPrefix:@"/notes"]) {
		[request setValue:[@"Bearer " stringByAppendingString:_token] forHTTPHeaderField:@"Authorization"];
	}
	if (parameters.count) {
		NSMutableArray* pairs = [NSMutableArray array];
		for (NSString* key in parameters) {
			NSString* encoded = [[parameters[key] description] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
			[pairs addObject:[NSString stringWithFormat:@"%@=%@", key, encoded]];
		}
		[request setValue:@"application/x-www-form-urlencoded; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
		request.HTTPBody = [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
	}

	[[[MBClient session] dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
		NSInteger code = [(NSHTTPURLResponse *)response statusCode];
		id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
		NSDictionary* result = [json isKindOfClass:NSDictionary.class] ? json : nil;
		if (!error && (code < 200 || code >= 300 || !result || result[@"error"])) {
			NSString* message = [result[@"error"] isKindOfClass:NSString.class] ? result[@"error"] : nil;
			if (code == 401) {
				message = @"Your session expired. Sign in again to continue syncing.";
			}
			message = message ?: [NSString stringWithFormat:@"Micro.blog returned an unexpected response (HTTP %ld).", (long)code];
			error = [NSError errorWithDomain:@"Micro.blog" code:code userInfo:@{ NSLocalizedDescriptionKey: message }];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			completion(error ? nil : result, error);
		});
	}] resume];
}

+ (NSDictionary *) keychainQuery
{
	return @{
		(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
		(__bridge id)kSecAttrService: @"blog.micro.strata.desktop",
		(__bridge id)kSecAttrAccount: @"Strata Sync"
	};
}

+ (NSDictionary *) savedCredentials
{
	NSMutableDictionary* query = [self.keychainQuery mutableCopy];
	query[(__bridge id)kSecReturnData] = @YES;
	CFTypeRef result = NULL;
	if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess) {
		return nil;
	}
	NSData* data = CFBridgingRelease(result);
	return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
}

- (BOOL) saveCredentials
{
	NSMutableDictionary* credentials = [@{ @"username": self.username, @"token": _token, @"key": self.secretKey } mutableCopy];
	credentials[@"plan"] = self.plan;
	NSData* data = [NSJSONSerialization dataWithJSONObject:credentials options:0 error:NULL];
	NSDictionary* values = @{ (__bridge id)kSecValueData: data };
	NSMutableDictionary* query = [[MBClient keychainQuery] mutableCopy];
	OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)values);
	if (status == errSecItemNotFound) {
		[query addEntriesFromDictionary:values];
		status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
	}
	return status == errSecSuccess;
}

+ (BOOL) removeCredentials
{
	OSStatus status = SecItemDelete((__bridge CFDictionaryRef)self.keychainQuery);
	return status == errSecSuccess || status == errSecItemNotFound;
}

@end
