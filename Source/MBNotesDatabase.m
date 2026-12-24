#import "MBNotesDatabase.h"
#import "MBNote.h"

@implementation MBNotesDatabase

- (instancetype) initWithRoot:(NSURL *)root error:(NSError **)error
{
	NSURL* folder = [root URLByAppendingPathComponent:@"Databases" isDirectory:YES];
	if (![[NSFileManager defaultManager] createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:error]) {
		return nil;
	}
	self = [super initWithPath:[folder URLByAppendingPathComponent:@"Notes.db"].path];
	if (self && (![self open] || ![self createTables])) {
		if (error) {
			*error = self.lastError;
		}
		return nil;
	}
	return self;
}

- (BOOL) createTables
{
	return [self executeUpdate:@"CREATE TABLE IF NOT EXISTS notes ("
		"local_id TEXT PRIMARY KEY COLLATE NOCASE, username TEXT NOT NULL, id INTEGER, notebook_id INTEGER, "
		"text TEXT NOT NULL, created_at REAL, updated_at REAL, is_encrypted INTEGER, is_shared INTEGER, "
		"shared_url TEXT, attached_book_title TEXT, needs_sync INTEGER, deleted INTEGER, external INTEGER, "
		"server_digest BLOB, file_digest BLOB, pending_create TEXT, UNIQUE(username, id))"] &&
		[self executeUpdate:@"CREATE INDEX IF NOT EXISTS updated_at_index ON notes (username, updated_at DESC)"] &&
		[self executeUpdate:@"CREATE TABLE IF NOT EXISTS notebooks (username TEXT PRIMARY KEY, data BLOB)"];
}

- (BOOL) saveNote:(MBNote *)note username:(NSString *)username
{
	id null = NSNull.null;
	return [self executeUpdate:@"INSERT INTO notes "
		"(local_id, username, id, notebook_id, text, created_at, updated_at, is_encrypted, is_shared, shared_url, "
		"attached_book_title, needs_sync, deleted, external, server_digest, file_digest, pending_create) "
		"VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
		"ON CONFLICT(local_id) DO UPDATE SET id=excluded.id, notebook_id=excluded.notebook_id, text=excluded.text, "
		"created_at=excluded.created_at, updated_at=excluded.updated_at, is_encrypted=excluded.is_encrypted, "
		"is_shared=excluded.is_shared, shared_url=excluded.shared_url, attached_book_title=excluded.attached_book_title, "
		"needs_sync=excluded.needs_sync, deleted=excluded.deleted, external=excluded.external, "
		"server_digest=excluded.server_digest, file_digest=excluded.file_digest, pending_create=excluded.pending_create "
		"WHERE notes.username=excluded.username"
		withArgumentsInArray:@[ note.localID, username, note.noteID ?: null, note.notebookID ?: null,
			note.text, @(note.createdAt.timeIntervalSince1970), @(note.updatedAt.timeIntervalSince1970),
			@(note.isEncrypted), @(note.isShared), note.sharedURL ?: null, note.attachedBookTitle ?: null,
			@(note.needsSync), @(note.isDeleted), @(note.hasExternalEdit), note.serverDigest ?: null,
			note.fileDigest ?: null, note.pendingCreate ?: null ]] && self.changes == 1;
}

- (NSArray *) notesForUser:(NSString *)username
{
	FMResultSet* rows = [self executeQuery:@"SELECT * FROM notes WHERE username = ? ORDER BY updated_at DESC", username];
	if (!rows) {
		return nil;
	}
	NSMutableArray* notes = [NSMutableArray array];
	while ([rows next]) {
		MBNote* note = [[MBNote alloc] init];
		note.localID = [rows stringForColumn:@"local_id"];
		note.noteID = [rows columnIsNull:@"id"] ? nil : @([rows longLongIntForColumn:@"id"]);
		note.notebookID = [rows columnIsNull:@"notebook_id"] ? nil : @([rows longLongIntForColumn:@"notebook_id"]);
		note.text = [rows stringForColumn:@"text"];
		note.createdAt = [NSDate dateWithTimeIntervalSince1970:[rows doubleForColumn:@"created_at"]];
		note.updatedAt = [NSDate dateWithTimeIntervalSince1970:[rows doubleForColumn:@"updated_at"]];
		note.isEncrypted = [rows boolForColumn:@"is_encrypted"];
		note.isShared = [rows boolForColumn:@"is_shared"];
		note.sharedURL = [rows stringForColumn:@"shared_url"];
		note.attachedBookTitle = [rows stringForColumn:@"attached_book_title"];
		note.needsSync = [rows boolForColumn:@"needs_sync"];
		note.isDeleted = [rows boolForColumn:@"deleted"];
		note.hasExternalEdit = [rows boolForColumn:@"external"];
		note.serverDigest = [rows dataForColumn:@"server_digest"];
		note.fileDigest = [rows dataForColumn:@"file_digest"];
		note.pendingCreate = [rows stringForColumn:@"pending_create"];
		[notes addObject:note];
	}
	[rows close];
	return notes;
}

- (BOOL) containsFile:(NSString *)localID
{
	return [self boolForQuery:@"SELECT EXISTS(SELECT 1 FROM notes WHERE local_id = ?)", localID];
}

- (BOOL) removeNote:(MBNote *)note
{
	return [self executeUpdate:@"DELETE FROM notes WHERE local_id = ?", note.localID];
}

- (BOOL) claimLocalNotesForUser:(NSString *)username
{
	return [self executeUpdate:@"UPDATE notes SET username = ?, needs_sync = 1 WHERE username = ''", username];
}

- (BOOL) saveNotebooks:(NSArray *)items username:(NSString *)username
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:items options:0 error:NULL];
	return data && [self executeUpdate:@"INSERT OR REPLACE INTO notebooks VALUES (?, ?)", username, data];
}

- (NSArray *) notebooksForUser:(NSString *)username
{
	NSData* data = [self dataForQuery:@"SELECT data FROM notebooks WHERE username = ?", username];
	return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : @[];
}

@end
