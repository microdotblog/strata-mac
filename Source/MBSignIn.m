#import "MBSignIn.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

static NSString* const ClientID = @"https://strata.micro.blog/client.json";
static NSString* const RedirectURI = @"strata://auth/callback";

static NSString* Base64URL(NSData* data)
{
	NSString* value = [data base64EncodedStringWithOptions:0];
	value = [value stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
	value = [value stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
	return [value stringByReplacingOccurrencesOfString:@"=" withString:@""];
}

@implementation MBSignIn
{
	MBClient* _client;
	NSString* _state;
	NSString* _verifier;
	NSDate* _expires;
}

- (instancetype) initWithClient:(MBClient *)client
{
	self = [super init];
	if (self) {
		_client = client;
		_state = NSUUID.UUID.UUIDString;
		_expires = [NSDate dateWithTimeIntervalSinceNow:20 * 60];
		NSMutableData* random = [NSMutableData dataWithLength:32];
		if (SecRandomCopyBytes(kSecRandomDefault, random.length, random.mutableBytes) != errSecSuccess) {
			return nil;
		}
		_verifier = Base64URL(random);
		unsigned char digest[CC_SHA256_DIGEST_LENGTH];
		CC_SHA256(_verifier.UTF8String, (CC_LONG)_verifier.length, digest);
		NSString* challenge = Base64URL([NSData dataWithBytes:digest length:sizeof(digest)]);
		NSURLComponents* components = [NSURLComponents componentsWithString:@"https://micro.blog/indieauth/auth"];
		components.queryItems = @[
			[NSURLQueryItem queryItemWithName:@"client_id" value:ClientID],
			[NSURLQueryItem queryItemWithName:@"redirect_uri" value:RedirectURI],
			[NSURLQueryItem queryItemWithName:@"response_type" value:@"code"],
			[NSURLQueryItem queryItemWithName:@"scope" value:@"read write"],
			[NSURLQueryItem queryItemWithName:@"state" value:_state],
			[NSURLQueryItem queryItemWithName:@"code_challenge" value:challenge],
			[NSURLQueryItem queryItemWithName:@"code_challenge_method" value:@"S256"],
			[NSURLQueryItem queryItemWithName:@"app" value:@"1"]
		];
		_authorizationURL = components.URL;
	}
	return self;
}

- (NSDictionary *) callbackParameters:(NSURL *)url
{
	if (![url.absoluteString hasPrefix:[RedirectURI stringByAppendingString:@"?"]] || url.fragment != nil) {
		return nil;
	}
	NSMutableDictionary* values = [NSMutableDictionary dictionary];
	for (NSURLQueryItem* item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems) {
		if (values[item.name]) {
			return nil;
		}
		values[item.name] = item.value ?: @"";
	}
	NSString* issuer = values[@"iss"];
	if (issuer && ![issuer isEqual:@"https://micro.blog"] && ![issuer isEqual:@"https://micro.blog/"]) {
		return nil;
	}
	return [_state isEqual:values[@"state"]] ? values : nil;
}

- (void) finishWithURL:(NSURL *)url completion:(MBResponse)completion
{
	NSDictionary* values = [self callbackParameters:url];
	NSString* verifier = _verifier;
	_verifier = nil;
	_state = nil;
	if (!verifier || !values || _expires.timeIntervalSinceNow <= 0) {
		completion(nil, [MBClient errorWithMessage:@"Couldn’t verify this sign-in attempt. Please sign in again."]);
		return;
	}
	NSString* code = values[@"code"];
	if (values[@"error"] || !code.length) {
		completion(nil, [MBClient errorWithMessage:@"Micro.blog didn’t authorize Strata. Please sign in again."]);
		return;
	}
	NSDictionary* params = @{ @"client_id": ClientID, @"redirect_uri": RedirectURI, @"grant_type": @"authorization_code",
		@"code": code, @"code_verifier": verifier };
	[_client request:@"POST" path:@"/indieauth/token" parameters:params completion:^(NSDictionary* response, NSError* error) {
		NSString* token = response[@"access_token"];
		NSString* scope = response[@"scope"];
		if (error || ![token isKindOfClass:NSString.class] || !token.length) {
			completion(nil, error ?: [MBClient errorWithMessage:@"Micro.blog didn’t return an access token. Please sign in again."]);
			return;
		}
		if (scope && (![scope isKindOfClass:NSString.class] || ![[scope componentsSeparatedByString:@" "] containsObject:@"write"])) {
			completion(nil, [MBClient errorWithMessage:@"To sync your notes, sign in again and allow write access."]);
			return;
		}
		[self verifyToken:token completion:completion];
	}];
}

- (void) verifyToken:(NSString *)token completion:(MBResponse)completion
{
	[_client request:@"POST" path:@"/account/verify" parameters:@{ @"token": token } completion:^(NSDictionary* account, NSError* error) {
		// Verification may renew the token. Only store the verified credentials.
		NSString* username = account[@"username"];
		NSString* verified = account[@"token"];
		if (error || ![username isKindOfClass:NSString.class] || !username.length || ![verified isKindOfClass:NSString.class] || !verified.length) {
			completion(nil, error ?: [MBClient errorWithMessage:@"Micro.blog couldn’t verify your account. Please sign in again."]);
			return;
		}
		NSMutableDictionary* credentials = [@{ @"username": username, @"token": verified } mutableCopy];
		credentials[@"is_using_ai"] = @([account[@"is_using_ai"] isEqual:@YES]);
		if ([account[@"plan"] isKindOfClass:NSString.class]) {
			credentials[@"plan"] = account[@"plan"];
		}
		completion(credentials, nil);
	}];
}

@end
