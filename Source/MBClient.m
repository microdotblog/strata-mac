#import "MBClient.h"
#import <CloudKit/CloudKit.h>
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
	BOOL micropub = [url.path isEqual:@"/micropub"];
	BOOL authenticated = [path hasPrefix:@"/notes"] || micropub || [path isEqual:@"/pages/autosave"];
	if (_token && authenticated) {
		[request setValue:[@"Bearer " stringByAppendingString:_token] forHTTPHeaderField:@"Authorization"];
	}
	if (parameters.count) {
		NSMutableArray* pairs = [NSMutableArray array];
		for (NSString* key in parameters) {
			NSArray* values = [parameters[key] isKindOfClass:NSArray.class] ? parameters[key] : @[parameters[key]];
			for (id value in values) {
				NSString* encoded = [[value description] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
				[pairs addObject:[NSString stringWithFormat:@"%@=%@", key, encoded]];
			}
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
			if ([result[@"error_description"] isKindOfClass:NSString.class] && ([path isEqual:@"/indieauth/token"] || micropub)) {
				message = result[@"error_description"];
			}
			if (code == 401 && authenticated) {
				message = @"Your session expired. Sign in again to continue.";
			}
			message = message ?: [NSString stringWithFormat:@"Micro.blog returned an unexpected response (HTTP %ld).", (long)code];
			error = [NSError errorWithDomain:@"Micro.blog" code:code userInfo:@{ NSLocalizedDescriptionKey: message }];
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			completion(error ? nil : result, error);
		});
	}] resume];
}

- (void) fetchCloudKeysWithCompletion:(void (^)(NSArray* keys))completion
{
	NSString* identifier = @"iCloud.blog.micro.shared";
	// Builds signed without the shared container can still use manual key entry.
	SecTaskRef task = SecTaskCreateFromSelf(NULL);
	NSArray* containers = task ? CFBridgingRelease(SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.developer.icloud-container-identifiers"), NULL)) : nil;
	if (task) {
		CFRelease(task);
	}
	if (![containers containsObject:identifier]) {
		completion(nil);
		return;
	}

	CKContainer* container = [CKContainer containerWithIdentifier:identifier];
	CKQuery* query = [[CKQuery alloc] initWithRecordType:@"Setting" predicate:[NSPredicate predicateWithValue:YES]];
	CKQueryOperation* operation = [[CKQueryOperation alloc] initWithQuery:query];
	operation.desiredKeys = @[@"notesKey"];
	operation.qualityOfService = NSQualityOfServiceUserInitiated;
	NSMutableArray* keys = [NSMutableArray array];
	__block BOOL incomplete = NO;
	operation.recordMatchedBlock = ^(CKRecordID* recordID, CKRecord* record, NSError* error) {
		if (error) {
			incomplete = YES;
		}
		else if ([record[@"notesKey"] isKindOfClass:NSString.class]) {
			[keys addObject:record[@"notesKey"]];
		}
	};
	// Bound the wait for iCloud, including the account check. Only the first result wins.
	__block void (^pending)(NSArray*) = completion;
	void (^finish)(NSArray*) = ^(NSArray* result) {
		if (pending) {
			void (^callback)(NSArray*) = pending;
			pending = nil;
			callback(result);
		}
	};
	operation.queryCompletionBlock = ^(CKQueryCursor* cursor, NSError* error) {
		dispatch_async(dispatch_get_main_queue(), ^{
			finish(error || incomplete || cursor ? nil : keys);
		});
	};
	[container accountStatusWithCompletionHandler:^(CKAccountStatus status, NSError* error) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (error || status != CKAccountStatusAvailable) {
				finish(nil);
			}
			else if (pending) {
				[container.privateCloudDatabase addOperation:operation];
			}
		});
	}];
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		if (pending) {
			[operation cancel];
			finish(nil);
		}
	});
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

- (NSDictionary *) credentialsWithSecretKey:(NSString *)key
{
	NSMutableDictionary* credentials = [@{ @"username": self.username, @"token": _token, @"key": key } mutableCopy];
	credentials[@"plan"] = self.plan;
	return credentials;
}

- (instancetype) clientWithSecretKey:(NSString *)key
{
	return [[[self class] alloc] initWithCredentials:[self credentialsWithSecretKey:key]];
}

- (BOOL) saveCredentials
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:[self credentialsWithSecretKey:self.secretKey] options:0 error:NULL];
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
