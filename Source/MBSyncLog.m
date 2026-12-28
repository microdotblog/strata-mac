#import "MBSyncLog.h"

NSNotificationName const MBSyncLogChanged = @"StrataSyncLogChanged";
static const NSUInteger MaxLines = 1000;

@implementation MBSyncLog {
	NSMutableArray<NSString*>* _lines;
	NSISO8601DateFormatter* _timestamp;
	BOOL _needsRewrite;
}

- (instancetype) initWithRoot:(NSURL *)root
{
	self = [super init];
	if (self) {
		_fileURL = [root URLByAppendingPathComponent:@"Syncing.log"];
		_timestamp = [NSISO8601DateFormatter new];
		_timestamp.timeZone = NSTimeZone.localTimeZone;
		NSString* text = [NSString stringWithContentsOfURL:_fileURL encoding:NSUTF8StringEncoding error:NULL];
		_lines = [NSMutableArray array];
		for (NSString* line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
			if (line.length) {
				[_lines addObject:line];
			}
		}
		if (_lines.count > MaxLines || (text.length && ![text hasSuffix:@"\n"])) {
			[self rewrite];
		}
	}
	return self;
}

- (NSArray<NSString*> *) displayLines
{
	NSArray* lines = _lines.reverseObjectEnumerator.allObjects;
	return _needsRewrite && lines.count ? [@[@"Unable to write Syncing.log"] arrayByAddingObjectsFromArray:lines] : lines;
}

- (void) rewrite
{
	if (_lines.count > MaxLines) {
		[_lines removeObjectsInRange:NSMakeRange(0, _lines.count - MaxLines)];
	}
	NSString* text = [[_lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
	_needsRewrite = ![text writeToURL:self.fileURL atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

- (void) record:(NSString *)event
{
	NSString* message = [[event componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
	NSString* line = [NSString stringWithFormat:@"%@  %@", [_timestamp stringFromDate:NSDate.date], message];
	[_lines addObject:line];
	if (!_needsRewrite && _lines.count <= MaxLines) {
		NSFileHandle* file = [NSFileHandle fileHandleForWritingToURL:self.fileURL error:NULL];
		NSData* data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
		_needsRewrite = ![file seekToEndReturningOffset:NULL error:NULL] || ![file writeData:data error:NULL];
		[file closeAndReturnError:NULL];
	}
	if (_needsRewrite || _lines.count > MaxLines) {
		[self rewrite];
	}
	[[NSNotificationCenter defaultCenter] postNotificationName:MBSyncLogChanged object:self];
}

- (void) recordError:(NSError *)error operation:(NSString *)operation
{
	// Error descriptions and userInfo may contain URLs, filenames or server data.
	NSString* source = error.domain;
	if ([source isEqual:@"Micro.blog"]) {
		source = @"HTTP";
	}
	else if ([source isEqual:NSURLErrorDomain]) {
		source = @"Network";
	}
	[self record:[NSString stringWithFormat:@"Error — %@ (%@ %ld)", operation, source ?: @"Unknown", (long)error.code]];
}

@end
