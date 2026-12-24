#import "MBNotesFolder.h"
#import "MBNote.h"
#import <CoreServices/CoreServices.h>
#import <sys/stat.h>

@implementation MBNotesFolder
{
	FSEventStreamRef _stream;
}

static BOOL IsMarkdown(NSString* filename)
{
	return ![filename hasPrefix:@"."] && [filename.pathExtension isEqualToString:@"md"];
}

static void NotesFolderChanged(ConstFSEventStreamRef stream, void* context, size_t count, void* paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId eventIDs[])
{
	void (^handler)(NSArray*) = (__bridge id)context;
	handler((__bridge NSArray*)paths);
}

- (instancetype) initWithRoot:(NSURL *)root changeHandler:(void (^)(NSSet* ids))handler error:(NSError **)error
{
	self = [super init];
	if (self) {
		_url = [root URLByAppendingPathComponent:@"Notes" isDirectory:YES];
		if (![[NSFileManager defaultManager] createDirectoryAtURL:_url withIntermediateDirectories:YES attributes:nil error:error]) {
			return nil;
		}
		NSString* folder = _url.path.stringByResolvingSymlinksInPath;

		// Watch the directory so atomic replacements and in-place writes both work.
		void (^changes)(NSArray*) = ^(NSArray* paths) {
			NSMutableSet* changed_ids = [NSMutableSet set];
			for (NSString* path in paths) {
				if (![path.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath isEqualToString:folder]) {
					continue;
				}
				NSString* filename = path.lastPathComponent;
				if (IsMarkdown(filename)) {
					[changed_ids addObject:filename.stringByDeletingPathExtension];
				}
			}
			dispatch_async(dispatch_get_main_queue(), ^{ handler(changed_ids); });
		};

		FSEventStreamContext context = { 0, (__bridge void*)changes, CFRetain, CFRelease, NULL };
		FSEventStreamCreateFlags flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf;
		_stream = FSEventStreamCreate(NULL, NotesFolderChanged, &context, (__bridge CFArrayRef)@[folder], kFSEventStreamEventIdSinceNow, 0.3, flags);
		if (_stream) {
			FSEventStreamSetDispatchQueue(_stream, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
			if (!FSEventStreamStart(_stream)) {
				FSEventStreamInvalidate(_stream);
				FSEventStreamRelease(_stream);
				_stream = NULL;
			}
		}
		if (!_stream) {
			NSLog(@"Could not watch the Notes folder. Checking for edits on refresh only.");
		}
	}
	return self;
}

- (void) dealloc
{
	if (_stream) {
		FSEventStreamStop(_stream);
		FSEventStreamInvalidate(_stream);
		FSEventStreamRelease(_stream);
	}
}

- (NSArray *) fileIDs
{
	NSMutableArray* ids = [NSMutableArray array];
	for (NSString* name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.url.path error:NULL]) {
		if (IsMarkdown(name)) {
			[ids addObject:name.stringByDeletingPathExtension];
		}
	}
	return ids;
}

- (NSURL *) fileForID:(NSString *)localID
{
	if (localID.length == 0 || ![localID.lastPathComponent isEqual:localID] || [localID hasPrefix:@"."]) {
		return nil;
	}
	NSURL* url = [self.url URLByAppendingPathComponent:[localID stringByAppendingPathExtension:@"md"]];
	struct stat info;
	if (lstat(url.fileSystemRepresentation, &info) == 0 && (!S_ISREG(info.st_mode) || info.st_nlink != 1)) {
		return nil;
	}
	return url;
}

- (NSString *) readFile:(NSString *)localID
{
	NSURL* url = [self fileForID:localID];
	return url ? [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:NULL] : nil;
}

- (BOOL) writeNote:(MBNote *)note error:(NSError **)error
{
	NSURL* url = [self fileForID:note.localID];
	if (!url) {
		return NO;
	}
	if ([[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
		NSString* text = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:error];
		if (!text) {
			return NO;
		}
		if ([text isEqual:note.text]) {
			return YES;
		}
		if (![note.fileDigest isEqual:[MBNote digestForText:text]]) {
			// An external writer beat the file event. Preserve both versions.
			NSURL* folder = [self.url URLByAppendingPathComponent:@"Conflicts" isDirectory:YES];
			if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:error]) {
				return NO;
			}
			NSString* backup = [NSString stringWithFormat:@"%@-%@.md", note.localID, NSUUID.UUID.UUIDString];
			if (![[NSFileManager defaultManager] copyItemAtURL:url toURL:[folder URLByAppendingPathComponent:backup] error:error]) {
				return NO;
			}
		}
	}
	return [note.text writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:error];
}

- (BOOL) removeNote:(MBNote *)note error:(NSError **)error
{
	NSURL* url = [self fileForID:note.localID];
	return url && (![[NSFileManager defaultManager] fileExistsAtPath:url.path] || [[NSFileManager defaultManager] removeItemAtURL:url error:error]);
}

@end
