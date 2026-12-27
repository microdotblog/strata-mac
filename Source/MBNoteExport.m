#import "MBNoteExport.h"
#import "MBNotesStore.h"

@implementation MBNoteExport {
	NSDictionary<NSString*, NSString*>* _files;
}

static NSString* FileStem(NSString* title, NSString* fallback)
{
	NSMutableCharacterSet* invalid = [NSCharacterSet.controlCharacterSet mutableCopy];
	[invalid addCharactersInString:@"/:\\"];
	NSString* name = [[title componentsSeparatedByCharactersInSet:invalid] componentsJoinedByString:@"-"];
	NSMutableCharacterSet* trim = [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
	[trim addCharactersInString:@".-"];
	name = [name stringByTrimmingCharactersInSet:trim];
	// Leave room for the extension and duplicate suffix, including for emoji titles.
	while ([name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 200) {
		name = [name substringToIndex:[name rangeOfComposedCharacterSequenceAtIndex:name.length - 1].location];
	}
	return name.length ? name : fallback;
}

+ (NSString *) filenameStemForNote:(MBNote *)note
{
	NSString* title = [note titleStrippingMarkdown:YES];
	if ([title.pathExtension.lowercaseString isEqual:@"md"]) {
		title = title.stringByDeletingPathExtension;
	}
	return FileStem(title, @"Untitled");
}

- (instancetype) initWithNote:(MBNote *)note
{
	if (!note || note.isDeleted) {
		return nil;
	}
	self = [super init];
	if (self) {
		_name = [[MBNoteExport filenameStemForNote:note] stringByAppendingString:@".md"];
		_files = @{ _name: note.text };
	}
	return self;
}

- (instancetype) initWithNotebookID:(NSNumber *)notebookID store:(MBNotesStore *)store
{
	self = [super init];
	if (self) {
		_isNotebook = YES;
		NSNumber* defaultID = store.defaultNotebookID;
		notebookID = notebookID ?: defaultID;
		_name = @"Notebook";
		for (NSDictionary* book in store.notebooks) {
			if ([book[@"id"] isEqual:notebookID]) {
				_name = FileStem(book[@"title"], @"Notebook");
				break;
			}
		}
		NSMutableDictionary* files = [NSMutableDictionary dictionary];
		NSMutableSet* used = [NSMutableSet set];
		for (MBNote* note in store.notes) {
			NSNumber* book = note.notebookID ?: defaultID;
			if (note.isDeleted || (book != notebookID && ![book isEqual:notebookID])) {
				continue;
			}
			NSString* stem = [MBNoteExport filenameStemForNote:note];
			NSString* name = stem;
			for (NSUInteger i = 2; [used containsObject:name.lowercaseString]; i++) {
				name = [NSString stringWithFormat:@"%@ %lu", stem, (unsigned long)i];
			}
			[used addObject:name.lowercaseString];
			files[[name stringByAppendingString:@".md"]] = note.text;
		}
		_files = [files copy];
	}
	return self;
}

- (NSUInteger) count
{
	return _files.count;
}

- (NSURL *) writeToURL:(NSURL *)destination error:(NSError **)error
{
	if (!self.isNotebook) {
		return [_files[self.name] writeToURL:destination atomically:YES encoding:NSUTF8StringEncoding error:error] ? destination : nil;
	}
	// Publish the complete folder in one move. Never merge into an existing export.
	NSFileManager* files = NSFileManager.defaultManager;
	NSURL* staging = [destination URLByAppendingPathComponent:[@".Strata-" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
	if (![files createDirectoryAtURL:staging withIntermediateDirectories:NO attributes:nil error:error]) {
		return nil;
	}
	for (NSString* filename in _files) {
		NSData* data = [_files[filename] dataUsingEncoding:NSUTF8StringEncoding];
		if (![data writeToURL:[staging URLByAppendingPathComponent:filename] options:NSDataWritingWithoutOverwriting error:error]) {
			[files removeItemAtURL:staging error:NULL];
			return nil;
		}
	}
	for (NSUInteger i = 1; ; i++) {
		NSString* name = i == 1 ? self.name : [NSString stringWithFormat:@"%@ %lu", self.name, (unsigned long)i];
		NSURL* folder = [destination URLByAppendingPathComponent:name isDirectory:YES];
		NSError* failure = nil;
		if ([files moveItemAtURL:staging toURL:folder error:&failure]) {
			return folder;
		}
		if (![failure.domain isEqual:NSCocoaErrorDomain] || failure.code != NSFileWriteFileExistsError) {
			[files removeItemAtURL:staging error:NULL];
			if (error) {
				*error = failure;
			}
			return nil;
		}
	}
}

@end
