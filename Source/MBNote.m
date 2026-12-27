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
	return [self titleStrippingMarkdown:NO];
}

- (NSString *) titleStrippingMarkdown:(BOOL)stripMarkdown
{
	NSString* line = [self.text substringToIndex:NSMaxRange([self.text lineRangeForRange:NSMakeRange(0, 0)])];
	line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (stripMarkdown && line.length) {
		// Parse before shortening the title so long link destinations stay intact.
		NSAttributedString* markdown = [[NSAttributedString alloc] initWithMarkdownString:line options:nil baseURL:nil error:NULL];
		line = markdown.string ?: line;
	}
	else if ([line hasPrefix:@"# "]) {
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

- (NSURL *) sharedLink
{
	if (!self.isShared || self.isDeleted || !self.sharedURL.length) {
		return nil;
	}
	NSURL* url = [NSURL URLWithString:self.sharedURL];
	NSString* scheme = url.scheme.lowercaseString;
	return url.host.length && ([scheme isEqual:@"https"] || [scheme isEqual:@"http"]) ? url : nil;
}

- (NSDictionary *) postProperties
{
	// Match Micro.blog for Mac's New Post command, including ATX headings.
	NSString* body = self.text;
	NSString* title = @"";
	NSUInteger lineEnd, contentsEnd;
	[body getLineStart:NULL end:&lineEnd contentsEnd:&contentsEnd forRange:NSMakeRange(0, 0)];
	NSRegularExpression* heading = [NSRegularExpression regularExpressionWithPattern:@"^#{1,6}[\\t ]+(.+?)(?:[\\t ]+#+)?[\\t ]*$" options:0 error:NULL];
	NSTextCheckingResult* match = [heading firstMatchInString:body options:0 range:NSMakeRange(0, contentsEnd)];
	if (match) {
		title = [[body substringWithRange:[match rangeAtIndex:1]] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		if (title.length) {
			body = [body substringFromIndex:lineEnd];
			NSRange start = [body rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet.invertedSet];
			body = start.location == NSNotFound ? @"" : [body substringFromIndex:start.location];
		}
	}
	return @{ @"name": title, @"content": body };
}

- (NSURL *) postURL
{
	NSDictionary* post = self.postProperties;
	NSCharacterSet* allowed = NSCharacterSet.alphanumericCharacterSet;
	return [NSURL URLWithString:[NSString stringWithFormat:@"microblog://post?text=%@&title=%@",
		[post[@"content"] stringByAddingPercentEncodingWithAllowedCharacters:allowed], [post[@"name"] stringByAddingPercentEncodingWithAllowedCharacters:allowed]]];
}

- (void) applyServerNote:(MBNote *)note
{
	self.noteID = note.noteID;
	// A refresh or an earlier save can arrive after the user moved the note.
	if (!self.hasPendingMove || [self.notebookID isEqual:note.notebookID]) {
		self.notebookID = note.notebookID;
		self.hasPendingMove = NO;
	}
	self.isEncrypted = note.isEncrypted;
	self.isShared = note.isShared;
	self.sharedURL = note.sharedURL;
	self.attachedBookISBN = note.attachedBookISBN;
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

+ (NSData *) encryptedDataFromText:(NSString *)text
{
	// Match the web app's atob for wrapped or unpadded Base64. Reject other junk.
	if (![text isKindOfClass:NSString.class] || !text.length) {
		return nil;
	}
	NSCharacterSet* spaces = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n\f"];
	NSString* s = text;
	if ([s rangeOfCharacterFromSet:spaces].location != NSNotFound) {
		s = [[s componentsSeparatedByCharactersInSet:spaces] componentsJoinedByString:@""];
	}
	if (s.length % 4 == 1) {
		return nil;
	}
	if (s.length % 4 && ![s containsString:@"="]) {
		s = [s stringByPaddingToLength:((s.length + 3) / 4) * 4 withString:@"=" startingAtIndex:0];
	}
	NSData* data = [[NSData alloc] initWithBase64EncodedString:s options:0];
	return data.length >= 28 ? data : nil;
}

+ (NSString *) decryptText:(NSString *)text withKey:(NSString *)key
{
	NSData* key_data = [self dataFromHexString:key];
	NSData* data = [self encryptedDataFromText:text];
	if (!key_data || !data) {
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
	note.sharedURL = note.isShared && [mb[@"shared_url"] isKindOfClass:NSString.class] ? mb[@"shared_url"] : nil;
	// A title can be returned for an empty ISBN. Only the ISBN indicates an attachment.
	NSString* isbn = mb[@"attached_book_isbn"];
	if ([isbn isKindOfClass:NSString.class]) {
		isbn = [isbn stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if (isbn.length) {
			note.attachedBookISBN = isbn;
			note.attachedBookTitle = [mb[@"attached_book_title"] isKindOfClass:NSString.class] ? mb[@"attached_book_title"] : nil;
		}
	}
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
