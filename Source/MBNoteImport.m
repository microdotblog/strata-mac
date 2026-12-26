#import "MBNoteImport.h"

@implementation MBNoteImport

+ (BOOL) supportsFile:(NSURL *)url
{
	return [@[@"md", @"txt", @"text"] containsObject:url.pathExtension.lowercaseString];
}

- (instancetype) initWithURL:(NSURL *)url error:(NSError **)error
{
	self = [super init];
	if (!self) {
		return nil;
	}
	BOOL scoped = [url startAccessingSecurityScopedResource];
	BOOL success = [self readURL:url error:error];
	if (scoped) {
		[url stopAccessingSecurityScopedResource];
	}
	return success ? self : nil;
}

- (BOOL) readURL:(NSURL *)url error:(NSError **)error
{
	NSArray* keys = @[NSURLIsDirectoryKey, NSURLIsRegularFileKey, NSURLIsSymbolicLinkKey, NSURLIsPackageKey];
	NSDictionary* info = [url resourceValuesForKeys:keys error:error];
	if (!info) {
		return NO;
	}
	NSArray* files = @[url];
	if ([info[NSURLIsDirectoryKey] boolValue] && ![info[NSURLIsPackageKey] boolValue] && ![info[NSURLIsSymbolicLinkKey] boolValue]) {
		_folderName = [url.lastPathComponent stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:url includingPropertiesForKeys:keys options:NSDirectoryEnumerationSkipsHiddenFiles error:error];
		if (!files) {
			return NO;
		}
		files = [files sortedArrayUsingComparator:^NSComparisonResult(NSURL* a, NSURL* b) {
			return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent];
		}];
	}
	NSMutableArray* texts = [NSMutableArray array];
	for (NSURL* file in files) {
		if (![MBNoteImport supportsFile:file]) {
			continue;
		}
		NSDictionary* attributes = [file resourceValuesForKeys:keys error:error];
		if (!attributes) {
			return NO;
		}
		if (![attributes[NSURLIsRegularFileKey] boolValue] || [attributes[NSURLIsSymbolicLinkKey] boolValue]) {
			continue;
		}
		NSString* text = [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:error];
		if (!text) {
			return NO;
		}
		[texts addObject:text];
	}
	if (!texts.count || (_folderName && !_folderName.length)) {
		if (error) {
			NSString* message = [NSString stringWithFormat:@"Choose a .md, .txt, or .text file, or a folder containing those files. No notes were imported from “%@”.", url.lastPathComponent];
			*error = [NSError errorWithDomain:@"Strata" code:1 userInfo:@{ NSLocalizedDescriptionKey: message }];
		}
		return NO;
	}
	_texts = [texts copy];
	return YES;
}

@end
