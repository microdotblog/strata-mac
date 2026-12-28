#import "MBClient.h"
#import <CloudKit/CloudKit.h>
#import <Security/Security.h>
#import <sys/utsname.h>

static NSString* const StatsPath = @"/account/stats";
static NSString* const StatsInstallID = @"StatsInstallID";
static NSString* const StatsLastSubmissionDate = @"StatsLastSubmissionDate";

@interface MBRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation MBRedirectDelegate
- (void) URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))handler
{
	handler(nil);
}
@end

// One lookup owns the account check, all result pages and a single timeout.
@interface MBCloudKeyLookup : NSObject
@property (copy) void (^completion)(NSArray* keys);
@property (strong) NSMutableSet* keys;
@property (weak) CKQueryOperation* currentQuery;
@end

@implementation MBCloudKeyLookup

- (void) finish:(NSArray *)keys
{
	void (^completion)(NSArray*) = self.completion;
	self.completion = nil;
	if (completion) {
		completion(keys);
	}
}

- (CKQueryOperation *) queryForCursor:(CKQueryCursor *)cursor
{
	if (cursor) {
		return [[CKQueryOperation alloc] initWithCursor:cursor];
	}
	CKQuery* query = [[CKQuery alloc] initWithRecordType:@"Setting" predicate:[NSPredicate predicateWithValue:YES]];
	return [[CKQueryOperation alloc] initWithQuery:query];
}

- (void) fetchPageAfterCursor:(CKQueryCursor *)cursor database:(CKDatabase *)database
{
	CKQueryOperation* operation = [self queryForCursor:cursor];
	self.currentQuery = operation;
	operation.desiredKeys = @[@"notesKey"];
	operation.qualityOfService = NSQualityOfServiceUserInitiated;
	__block BOOL incomplete = NO;
	operation.recordMatchedBlock = ^(CKRecordID* recordID, CKRecord* record, NSError* error) {
		if (error) {
			incomplete = YES;
		}
		else if ([record[@"notesKey"] isKindOfClass:NSString.class]) {
			[self.keys addObject:record[@"notesKey"]];
		}
	};
	operation.queryCompletionBlock = ^(CKQueryCursor* nextCursor, NSError* error) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (!self.completion) {
				return;
			}
			if (error || incomplete) {
				[self finish:nil];
			}
			else if (nextCursor) {
				// Other clients can save the same key in many Setting records.
				// Check every page before deciding whether the key is unambiguous.
				[self fetchPageAfterCursor:nextCursor database:database];
			}
			else {
				[self finish:self.keys.allObjects];
			}
		});
	};
	[database addOperation:operation];
}

- (void) startWithContainer:(CKContainer *)container completion:(void (^)(NSArray* keys))completion
{
	self.completion = completion;
	self.keys = [NSMutableSet set];
	[container accountStatusWithCompletionHandler:^(CKAccountStatus status, NSError* error) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (error || status != CKAccountStatusAvailable) {
				[self finish:nil];
			}
			else if (self.completion) {
				[self fetchPageAfterCursor:nil database:container.privateCloudDatabase];
			}
		});
	}];
	__weak typeof(self) weakSelf = self;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		MBCloudKeyLookup* lookup = weakSelf;
		if (lookup.completion) {
			[lookup.currentQuery cancel];
			[lookup finish:nil];
		}
	});
}

@end

@implementation MBClient
{
	NSString* _token;
	NSMutableArray* _dictationChecks;
}

- (instancetype) initWithCredentials:(NSDictionary *)credentials
{
	self = [super init];
	if (self) {
		_token = [credentials[@"token"] copy];
		_username = [credentials[@"username"] copy];
		_plan = [credentials[@"plan"] copy];
		_secretKey = [credentials[@"key"] copy];
		_usingAI = [credentials[@"is_using_ai"] isEqual:@YES];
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

- (NSMutableURLRequest *) requestWithMethod:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters
{
	NSURL* url = [NSURL URLWithString:[@"https://micro.blog" stringByAppendingString:path]];
	NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:url];
	request.HTTPMethod = method;
	[request setValue:@"Strata for Mac" forHTTPHeaderField:@"User-Agent"];
	[request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
	BOOL micropub = [url.path isEqual:@"/micropub"];
	BOOL authenticated = [path hasPrefix:@"/notes"] || micropub || [path isEqual:@"/pages/autosave"] || [path isEqual:StatsPath];
	if (_token && authenticated) {
		[request setValue:[@"Bearer " stringByAppendingString:_token] forHTTPHeaderField:@"Authorization"];
	}
	if ([path isEqual:StatsPath]) {
		[request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
		request.HTTPBody = [NSJSONSerialization dataWithJSONObject:parameters options:0 error:NULL];
	}
	else if ([path isEqual:@"/notes/audio"] && [method isEqual:@"POST"]) {
		NSString* boundary = NSUUID.UUID.UUIDString;
		NSString* header = [NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio-note.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n", boundary];
		NSMutableData* body = [[header dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
		[body appendData:parameters[@"file"]];
		[body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
		[request setValue:[@"multipart/form-data; boundary=" stringByAppendingString:boundary] forHTTPHeaderField:@"Content-Type"];
		request.HTTPBody = body;
		request.timeoutInterval = 120;
	}
	else if (parameters.count) {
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

	return request;
}

- (NSURLSessionDataTask *) request:(NSString *)method path:(NSString *)path parameters:(NSDictionary *)parameters completion:(MBResponse)completion
{
	NSURLRequest* request = [self requestWithMethod:method path:path parameters:parameters];
	BOOL authenticated = [request valueForHTTPHeaderField:@"Authorization"] != nil;
	BOOL micropub = [request.URL.path isEqual:@"/micropub"];
	NSURLSessionDataTask* task = [[MBClient session] dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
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
	}];
	[task resume];
	return task;
}

- (void) reportStats
{
	[self reportStatsWithDefaults:NSUserDefaults.standardUserDefaults];
}

- (void) reportStatsWithDefaults:(NSUserDefaults *)defaults
{
	if (!_token.length || !self.username.length) {
		return;
	}
	NSDate* now = NSDate.date;
	NSDate* last = [defaults objectForKey:StatsLastSubmissionDate];
	if ([last isKindOfClass:NSDate.class] && [now timeIntervalSinceDate:last] < 60 * 60) {
		return;
	}

	NSString* installID = [defaults stringForKey:StatsInstallID];
	if (!installID.length) {
		installID = NSUUID.UUID.UUIDString;
		[defaults setObject:installID forKey:StatsInstallID];
	}
	NSProcessInfo* process = NSProcessInfo.processInfo;
	NSOperatingSystemVersion os = process.operatingSystemVersion;
	NSString* version = [NSString stringWithFormat:@"%ld.%ld", os.majorVersion, os.minorVersion];
	if (os.patchVersion > 0) {
		version = [version stringByAppendingFormat:@".%ld", os.patchVersion];
	}
	struct utsname systemInfo;
	NSString* architecture = uname(&systemInfo) == 0 ? [NSString stringWithUTF8String:systemInfo.machine] : nil;
	NSDictionary* stats = @{
		@"app_name": @"Strata",
		@"platform": @"macos",
		@"app_version": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"",
		@"app_build": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
		@"os_version": version,
		@"macos_version": version,
		@"cpu_architecture": architecture ?: @"unknown",
		@"memory_bytes": @(process.physicalMemory),
		@"install_id": installID
	};
	// Rate-limit failed attempts too, so switching apps while offline doesn't retry.
	[defaults setObject:now forKey:StatsLastSubmissionDate];
	[self request:@"POST" path:StatsPath parameters:stats completion:^(NSDictionary* response, NSError* error) {
	}];
}

- (void) checkDictationAccess:(void (^)(NSError* error))completion
{
	// Activation, Refresh and the recording sheet can all request the same verification.
	if (_dictationChecks) {
		if (completion) {
			[_dictationChecks addObject:[completion copy]];
		}
		return;
	}
	_dictationChecks = [NSMutableArray array];
	if (completion) {
		[_dictationChecks addObject:[completion copy]];
	}
	[self verifyDictationAccess:^(NSError* error) {
		NSArray* checks = self->_dictationChecks;
		self->_dictationChecks = nil;
		for (void (^check)(NSError*) in checks) {
			check(error);
		}
	}];
}

- (void) verifyDictationAccess:(void (^)(NSError* error))completion
{
	// Check the current account preference before asking for microphone access.
	NSString* token = _token;
	if (!token.length) {
		completion([MBClient errorWithMessage:@"Sign in to Micro.blog to dictate notes."]);
		return;
	}
	[self request:@"POST" path:@"/account/verify" parameters:@{ @"token": token } completion:^(NSDictionary* account, NSError* error) {
		NSString* verified = account[@"token"];
		if (error || ![self.username isEqual:account[@"username"]] || ![verified isKindOfClass:NSString.class] || !verified.length) {
			completion(error ?: [MBClient errorWithMessage:@"Sign in to Micro.blog again to dictate notes."]);
			return;
		}
		if (![token isEqual:verified]) {
			// Verification may renew an expiring token. Never overwrite another sign-in.
			NSDictionary* saved = [self.class savedCredentials];
			if (![saved[@"token"] isEqual:token] || ![saved[@"username"] isEqual:self.username] || ![saved[@"key"] isEqual:self.secretKey]) {
				completion([MBClient errorWithMessage:@"Your account changed. Please try again."]);
				return;
			}
			self->_token = [verified copy];
			if (![self saveCredentials]) {
				completion([MBClient errorWithMessage:@"Couldn’t update the sign-in saved in the Keychain."]);
				return;
			}
		}
		BOOL enabled = [account[@"is_using_ai"] isEqual:@YES];
		if (self->_usingAI != enabled) {
			self->_usingAI = enabled;
			if (self.dictationAccessChanged) {
				self.dictationAccessChanged();
			}
		}
		completion(enabled ? nil : [MBClient errorWithMessage:@"Enable AI features in your Micro.blog account to transcribe audio."]);
	}];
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
	[[MBCloudKeyLookup new] startWithContainer:container completion:completion];
}

+ (NSDictionary *) keychainQuery
{
	return @{
		(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
		(__bridge id)kSecAttrService: NSBundle.mainBundle.bundleIdentifier,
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
	// Keep the verified preference for this session. Recheck it on the next launch.
	MBClient* client = [[[self class] alloc] initWithCredentials:[self credentialsWithSecretKey:key]];
	client->_usingAI = self.usingAI;
	return client;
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
