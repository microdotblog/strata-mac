#import "MBNote.h"
#import "Strata-Swift.h"
#import <CommonCrypto/CommonDigest.h>

@implementation MBNote

- (instancetype) init
{
	self = [super init];
	if (self) {
		self.localID = NSUUID.UUID.UUIDString;
		self.text = @"";
		self.isEncrypted = YES;
		self.createdAt = self.updatedAt = [NSDate date];
	}
	return self;
}

- (NSString *) title
{
	NSString* line = [self.text substringToIndex:NSMaxRange([self.text lineRangeForRange:NSMakeRange(0, 0)])];
	line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if ([line hasPrefix:@"# "]) {
		line = [line substringFromIndex:2];
	}
	return line.length ? [line substringWithRange:[line rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, MIN(line.length, 100))]] : @"New Note";
}

- (NSString *) preview
{
	NSUInteger start = NSMaxRange([self.text lineRangeForRange:NSMakeRange(0, 0)]);
	NSRange range = NSMakeRange(start, MIN(140, self.text.length - start));
	NSString* snippet = [self.text substringWithRange:[self.text rangeOfComposedCharacterSequencesForRange:range]];
	return [snippet stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (void) applyServerNote:(MBNote *)note
{
	self.noteID = note.noteID;
	self.notebookID = note.notebookID;
	self.isEncrypted = note.isEncrypted;
	self.isShared = note.isShared;
	self.sharedURL = note.sharedURL;
	self.attachedBookTitle = note.attachedBookTitle;
	self.createdAt = note.createdAt;
	self.serverDigest = note.serverDigest;
	self.pendingCreate = nil;
	if (!self.needsSync && !self.hasExternalEdit) {
		self.text = note.text;
		self.updatedAt = note.updatedAt;
	}
}

+ (NSData *) digestForText:(NSString *)text
{
	NSData* data = [text dataUsingEncoding:NSUTF8StringEncoding];
	unsigned char digest[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
	return [NSData dataWithBytes:digest length:sizeof(digest)];
}

+ (NSString *) cleanKey:(NSString *)key
{
	NSString* s = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if ([s hasPrefix:@"mkey"]) {
		s = [s substringFromIndex:4];
	}
	NSCharacterSet* invalid = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
	return (s.length == 64 && [s rangeOfCharacterFromSet:invalid].location == NSNotFound) ? s : nil;
}

+ (NSData *) dataFromHexString:(NSString *)hexString
{
	NSString* hex = [self cleanKey:hexString];
	if (!hex) {
		return nil;
	}
	NSMutableData* data = [NSMutableData dataWithCapacity:32];
	for (NSInteger i = 0; i < hex.length; i += 2) {
		NSString* pair = [hex substringWithRange:NSMakeRange(i, 2)];
		unsigned char byte = strtol(pair.UTF8String, NULL, 16);
		[data appendBytes:&byte length:1];
	}
	return data;
}

+ (NSString *) encryptText:(NSString *)text withKey:(NSString *)key
{
	NSData* key_data = [self dataFromHexString:key];
	if (!key_data || !text) {
		return nil;
	}
	MBNoteCrypto* crypto = [[MBNoteCrypto alloc] init];
	NSData* encrypted_data = [crypto encryptWithPlaintext:text key:key_data];
	return [encrypted_data base64EncodedStringWithOptions:0];
}

+ (NSString *) decryptText:(NSString *)text withKey:(NSString *)key
{
	NSData* key_data = [self dataFromHexString:key];
	NSString* s = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	NSData* data = [[NSData alloc] initWithBase64EncodedString:s options:0];
	if (!key_data || data.length < 28) {
		return nil;
	}
	NSData* iv = [data subdataWithRange:NSMakeRange(0, 12)];
	NSData* cipher = [data subdataWithRange:NSMakeRange(12, data.length - 28)];
	NSData* tag = [data subdataWithRange:NSMakeRange(data.length - 16, 16)];
	MBNoteCrypto* crypto = [[MBNoteCrypto alloc] init];
	return [crypto decryptWithEncryptedData:cipher iv:iv tag:tag key:key_data];
}

+ (NSDate *) dateFromString:(id)value
{
	if (![value isKindOfClass:NSString.class]) {
		return nil;
	}
	static NSISO8601DateFormatter* iso;
	static NSISO8601DateFormatter* fractional;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		iso = [[NSISO8601DateFormatter alloc] init];
		fractional = [[NSISO8601DateFormatter alloc] init];
		fractional.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
	});
	return [iso dateFromString:value] ?: [fractional dateFromString:value];
}

+ (MBNote *) noteWithDictionary:(NSDictionary *)dictionary notebookID:(NSNumber *)notebookID secretKey:(NSString *)secretKey
{
	if (![dictionary isKindOfClass:NSDictionary.class]) {
		return nil;
	}
	NSDictionary* mb = dictionary[@"_microblog"];
	NSString* text = dictionary[@"content_text"];
	NSNumber* note_id = dictionary[@"id"];
	if (![mb isKindOfClass:NSDictionary.class] || ![mb[@"is_encrypted"] isKindOfClass:NSNumber.class] ||
		![note_id isKindOfClass:NSNumber.class] || note_id.longLongValue <= 0 || ![text isKindOfClass:NSString.class]) {
		return nil;
	}

	MBNote* note = [[MBNote alloc] init];
	note.noteID = note_id;
	note.notebookID = notebookID;
	note.isEncrypted = [mb[@"is_encrypted"] boolValue];
	note.isShared = [mb[@"is_shared"] isEqual:@YES];
	note.sharedURL = [mb[@"shared_url"] isKindOfClass:NSString.class] ? mb[@"shared_url"] : nil;
	note.attachedBookTitle = [mb[@"attached_book_title"] isKindOfClass:NSString.class] ? mb[@"attached_book_title"] : nil;
	note.text = note.isEncrypted && text.length ? [self decryptText:text withKey:secretKey] : text;
	if (!note.text) {
		return nil;
	}
	note.serverDigest = [self digestForText:text];
	note.createdAt = [self dateFromString:dictionary[@"date_published"]] ?: [NSDate date];
	note.updatedAt = [self dateFromString:dictionary[@"date_modified"] ?: dictionary[@"date_updated"] ?: mb[@"updated_at"]] ?: note.createdAt;
	return note;
}

@end
