#import "MBNotesFolder.h"
#import "MBNote.h"
#import "MBNoteExport.h"
#import <CoreServices/CoreServices.h>
#import <sys/stat.h>
#import <sys/xattr.h>

static const char* LocalIDAttribute = "blog.micro.strata.local-id";

@implementation MBNotesFolder
{
	FSEventStreamRef _stream;
	NSMutableDictionary<NSString*, NSString*>* _namesByOwner;
	NSMutableDictionary<NSString*, NSString*>* _ownersByName;
	NSMutableDictionary<NSNumber*, NSString*>* _ownersByFileID;
}

static BOOL IsMarkdown(NSString* filename)
{
	return [filename isEqual:filename.lastPathComponent] && ![filename hasPrefix:@"."] && [filename.pathExtension.lowercaseString isEqual:@"md"];
}

static void NotesFolderChanged(ConstFSEventStreamRef stream, void* context, size_t count, void* paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId eventIDs[])
{
	void (^handler)(NSArray*) = (__bridge id)context;
	for (size_t i = 0; i < count; i++) {
		if (flags[i] & kFSEventStreamEventFlagMustScanSubDirs) {
			handler(nil);
			return;
		}
	}
	handler((__bridge NSArray*)paths);
}

- (instancetype) initWithRoot:(NSURL *)root mappings:(NSArray *)mappings changeHandler:(void (^)(NSSet* names))handler error:(NSError **)error
{
	self = [super init];
	if (self) {
		_namesByOwner = [NSMutableDictionary dictionary];
		_ownersByName = [NSMutableDictionary dictionary];
		_ownersByFileID = [NSMutableDictionary dictionary];
		for (NSDictionary* row in mappings) {
			NSString* owner = row[@"local_id"];
			NSString* name = row[@"filename"];
			_namesByOwner[owner] = name;
			_ownersByName[name.lowercaseString] = owner;
			if ([row[@"file_id"] isKindOfClass:NSNumber.class]) {
				_ownersByFileID[row[@"file_id"]] = owner;
			}
		}
		_url = [root URLByAppendingPathComponent:@"Notes" isDirectory:YES];
		if (![[NSFileManager defaultManager] createDirectoryAtURL:_url withIntermediateDirectories:YES attributes:nil error:error]) {
			return nil;
		}
		NSString* folder = _url.path.stringByResolvingSymlinksInPath;

		// Watch the directory so atomic replacements and in-place writes both work.
		void (^changes)(NSArray*) = ^(NSArray* paths) {
			if (!paths) {
				dispatch_async(dispatch_get_main_queue(), ^{ handler(nil); });
				return;
			}
			NSMutableSet* changedNames = [NSMutableSet set];
			for (NSString* path in paths) {
				if (![path.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath isEqualToString:folder]) {
					continue;
				}
				NSString* filename = path.lastPathComponent;
				if (IsMarkdown(filename)) {
					[changedNames addObject:filename];
				}
			}
			if (changedNames.count) {
				dispatch_async(dispatch_get_main_queue(), ^{ handler(changedNames); });
			}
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

- (BOOL) watching
{
	return _stream != NULL;
}

- (NSArray *) filenames
{
	NSMutableArray* names = [NSMutableArray array];
	for (NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:self.url.path error:NULL]) {
		if (IsMarkdown(name)) {
			[names addObject:name];
		}
	}
	return names;
}

// Only regular files directly in Notes can be read, tagged, moved or deleted.
- (NSNumber *) fileIDForName:(NSString *)name
{
	if (!IsMarkdown(name)) {
		return nil;
	}
	struct stat info;
	NSURL* url = [self.url URLByAppendingPathComponent:name];
	if (lstat(url.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode) || info.st_nlink != 1) {
		return nil;
	}
	return @(info.st_ino);
}

- (NSString *) readFile:(NSString *)filename
{
	if (![self fileIDForName:filename]) {
		return nil;
	}
	return [NSString stringWithContentsOfURL:[self.url URLByAppendingPathComponent:filename] encoding:NSUTF8StringEncoding error:NULL];
}

- (NSString *) tagForName:(NSString *)name
{
	NSURL* url = [self.url URLByAppendingPathComponent:name];
	char value[36];
	ssize_t length = getxattr(url.fileSystemRepresentation, LocalIDAttribute, value, sizeof(value), 0, XATTR_NOFOLLOW);
	return length == sizeof(value) ? [[NSString alloc] initWithBytes:value length:length encoding:NSUTF8StringEncoding] : nil;
}

- (NSDictionary *) ownersForFilenames:(NSSet *)names
{
	// Resolve the whole batch before updating the index. A copy can arrive
	// before the original, and a rename can free a name for another file.
	NSMutableDictionary* owners = [NSMutableDictionary dictionary];
	NSMutableSet* matched = [NSMutableSet set];
	NSMutableArray* unmatched = [NSMutableArray array];
	for (NSString* name in names) {
		NSNumber* number = [self fileIDForName:name];
		if (!number) {
			continue;
		}
		NSString* owner = _ownersByFileID[number];
		if (owner) {
			owners[name] = owner;
			[matched addObject:owner];
		}
		else {
			[unmatched addObject:name];
		}
	}

	// An editor's atomic save can replace both the inode and the attribute.
	// A copied attribute alone must never take a file away from its owner.
	NSMutableDictionary* tagged = [NSMutableDictionary dictionary];
	for (NSString* name in unmatched) {
		NSString* owner = _ownersByName[name.lowercaseString];
		if (owner && ![matched containsObject:owner]) {
			owners[name] = owner;
			[matched addObject:owner];
			continue;
		}
		owners[name] = NSNull.null;
		NSString* tag = [self tagForName:name];
		if (tag && _namesByOwner[tag]) {
			tagged[tag] = tagged[tag] ? NSNull.null : name;
		}
	}
	for (NSString* tag in tagged) {
		if (![matched containsObject:tag] && ![self fileIDForName:_namesByOwner[tag]] && tagged[tag] != NSNull.null) {
			owners[tagged[tag]] = tag;
		}
	}
	return owners;
}

- (void) untrackNote:(MBNote *)note
{
	if (!note.filename) {
		return;
	}
	[_namesByOwner removeObjectForKey:note.localID];
	if ([_ownersByName[note.filename.lowercaseString] isEqual:note.localID]) {
		[_ownersByName removeObjectForKey:note.filename.lowercaseString];
	}
	if (note.fileID && [_ownersByFileID[note.fileID] isEqual:note.localID]) {
		[_ownersByFileID removeObjectForKey:note.fileID];
	}
}

- (BOOL) trackFile:(NSString *)filename forNote:(MBNote *)note
{
	NSNumber* number = [self fileIDForName:filename];
	if (!number) {
		return NO;
	}
	[self untrackNote:note];
	note.filename = filename;
	note.fileID = number;
	_namesByOwner[note.localID] = filename;
	_ownersByName[filename.lowercaseString] = note.localID;
	_ownersByFileID[number] = note.localID;
	// Reapply after atomic saves. Indexing by name and file ID still works
	// on volumes where extended attributes are unavailable.
	if (![[self tagForName:filename] isEqual:note.localID]) {
		NSURL* url = [self.url URLByAppendingPathComponent:filename];
		setxattr(url.fileSystemRepresentation, LocalIDAttribute, note.localID.UTF8String, strlen(note.localID.UTF8String), 0, XATTR_NOFOLLOW);
	}
	return YES;
}

// A pending edit or deletion can beat the Finder event to the main queue.
- (void) checkForRenames:(NSArray<MBNote*> *)notes
{
	NSDictionary* locations = nil;
	for (MBNote* note in notes) {
		if (!note.filename || [[self fileIDForName:note.filename] isEqual:note.fileID]) {
			continue;
		}
		// Scan at most once per flush, even if the entire folder was cleared.
		if (!locations) {
			NSDictionary* owners = [self ownersForFilenames:[NSSet setWithArray:self.filenames]];
			NSMutableDictionary* found = [NSMutableDictionary dictionary];
			for (NSString* name in owners) {
				if (owners[name] != NSNull.null) {
					found[owners[name]] = name;
				}
			}
			locations = found;
		}
		NSString* name = locations[note.localID];
		if (name && ![name isEqual:note.filename] && [self trackFile:name forNote:note]) {
			note.generatedStem = nil;
		}
	}
}

- (BOOL) needsRename:(MBNote *)note
{
	return note.generatedStem && ![note.generatedStem isEqual:[MBNoteExport filenameStemForNote:note]];
}

- (NSString *) availableNameForStem:(NSString *)stem note:(MBNote *)note
{
	for (NSUInteger i = 1; ; i++) {
		NSString* name = i == 1 ? [stem stringByAppendingString:@".md"] : [NSString stringWithFormat:@"%@ %lu.md", stem, (unsigned long)i];
		NSString* owner = _ownersByName[name.lowercaseString];
		if (owner && ![owner isEqual:note.localID]) {
			continue;
		}
		NSURL* url = [self.url URLByAppendingPathComponent:name];
		struct stat info;
		if ([name isEqual:note.filename] || lstat(url.fileSystemRepresentation, &info) != 0) {
			return name;
		}
		if (note.fileID && [note.fileID isEqual:@(info.st_ino)]) {
			return name;
		}
	}
}

- (NSURL *) conflictURLForNote:(MBNote *)note error:(NSError **)error
{
	NSURL* folder = [self.url URLByAppendingPathComponent:@"Conflicts" isDirectory:YES];
	if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:error]) {
		return nil;
	}
	NSString* backup = [NSString stringWithFormat:@"%@-%@.md", note.localID, NSUUID.UUID.UUIDString];
	return [folder URLByAppendingPathComponent:backup];
}

- (BOOL) writeNote:(MBNote *)note error:(NSError **)error
{
	NSString* name = note.filename;
	BOOL exists = name && [self fileIDForName:name] != nil;
	NSString* stem = (!name || note.generatedStem) ? [MBNoteExport filenameStemForNote:note] : nil;
	if (stem && ![stem isEqual:note.generatedStem]) {
		name = [self availableNameForStem:stem note:note];
	}
	if (!IsMarkdown(name)) {
		return NO;
	}
	NSURL* url = [self.url URLByAppendingPathComponent:name];
	if (exists) {
		NSURL* old = [self.url URLByAppendingPathComponent:note.filename];
		NSString* text = [NSString stringWithContentsOfURL:old encoding:NSUTF8StringEncoding error:error];
		if (!text) {
			return NO;
		}
		BOOL changed = ![text isEqual:note.text];
		if (changed && ![note.fileDigest isEqual:[MBNote digestForText:text]]) {
			// An external writer beat the file event. Preserve both versions.
			NSURL* backup = [self conflictURLForNote:note error:error];
			if (!backup || ![NSFileManager.defaultManager copyItemAtURL:old toURL:backup error:error]) {
				return NO;
			}
		}
		if (changed && ![note.text writeToURL:old atomically:YES encoding:NSUTF8StringEncoding error:error]) {
			return NO;
		}
		if (![name isEqual:note.filename] && ![NSFileManager.defaultManager moveItemAtURL:old toURL:url error:error]) {
			[self trackFile:note.filename forNote:note];
			return NO;
		}
	}
	else if (![[note.text dataUsingEncoding:NSUTF8StringEncoding] writeToURL:url options:NSDataWritingWithoutOverwriting error:error]) {
		return NO;
	}
	note.generatedStem = stem;
	return [self trackFile:name forNote:note];
}

- (BOOL) removeNote:(MBNote *)note error:(NSError **)error
{
	if (note.filename && [self fileIDForName:note.filename]) {
		// An editor can save between the last file event and a remote deletion.
		NSURL* file = [self.url URLByAppendingPathComponent:note.filename];
		NSString* text = [self readFile:note.filename];
		if (!text || (![text isEqual:note.text] && ![note.fileDigest isEqual:[MBNote digestForText:text]])) {
			NSURL* backup = [self conflictURLForNote:note error:error];
			if (!backup || ![NSFileManager.defaultManager moveItemAtURL:file toURL:backup error:error]) {
				return NO;
			}
		}
		else if (![NSFileManager.defaultManager removeItemAtURL:file error:error]) {
			return NO;
		}
	}
	[self untrackNote:note];
	note.filename = nil;
	note.fileID = nil;
	note.generatedStem = nil;
	return YES;
}

@end
