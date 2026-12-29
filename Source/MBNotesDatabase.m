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
		"shared_url TEXT, attached_book_isbn TEXT, attached_book_title TEXT, needs_sync INTEGER, deleted INTEGER, external INTEGER, "
		"server_digest BLOB, file_digest BLOB, pending_create TEXT, pinned INTEGER NOT NULL DEFAULT 0, "
		"filename TEXT, file_id INTEGER, generated_stem TEXT, "
		"pending_move INTEGER NOT NULL DEFAULT 0, draft_edit_url TEXT, draft_url TEXT, UNIQUE(username, id))"] &&
		([self columnExists:@"attached_book_isbn" inTableWithName:@"notes"] ||
			[self executeUpdate:@"ALTER TABLE notes ADD COLUMN attached_book_isbn TEXT"]) &&
		([self columnExists:@"pinned" inTableWithName:@"notes"] ||
			[self executeUpdate:@"ALTER TABLE notes ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0"]) &&
		([self columnExists:@"pending_move" inTableWithName:@"notes"] ||
			[self executeUpdate:@"ALTER TABLE notes ADD COLUMN pending_move INTEGER NOT NULL DEFAULT 0"]) &&
		([self columnExists:@"draft_edit_url" inTableWithName:@"notes"] ||
			[self executeUpdate:@"ALTER TABLE notes ADD COLUMN draft_edit_url TEXT"]) &&
		([self columnExists:@"draft_url" inTableWithName:@"notes"] ||
			[self executeUpdate:@"ALTER TABLE notes ADD COLUMN draft_url TEXT"]) &&
		[self migrateFilenames] &&
		[self executeUpdate:@"CREATE INDEX IF NOT EXISTS updated_at_index ON notes (username, updated_at DESC)"] &&
		[self executeUpdate:@"CREATE TABLE IF NOT EXISTS notebooks (username TEXT PRIMARY KEY, data BLOB)"] &&
		[self executeUpdate:@"CREATE TABLE IF NOT EXISTS sync_checkpoints (username TEXT PRIMARY KEY, checkpoint TEXT)"] &&
		[self executeUpdate:@"CREATE TABLE IF NOT EXISTS editor_sessions (username TEXT PRIMARY KEY, data BLOB)"];
}

- (BOOL) migrateFilenames
{
	if ([self columnExists:@"generated_stem" inTableWithName:@"notes"]) {
		return YES;
	}
	// Build 2 wrote <local_id>.md. Reserve names for all accounts before
	// scanning, even if a write was interrupted before recording its digest.
	if (![self beginTransaction]) {
		return NO;
	}
	if ((![self columnExists:@"filename" inTableWithName:@"notes"] &&
			![self executeUpdate:@"ALTER TABLE notes ADD COLUMN filename TEXT"]) ||
		(![self columnExists:@"file_id" inTableWithName:@"notes"] &&
			![self executeUpdate:@"ALTER TABLE notes ADD COLUMN file_id INTEGER"]) ||
		![self executeUpdate:@"ALTER TABLE notes ADD COLUMN generated_stem TEXT"] ||
		![self executeUpdate:@"UPDATE notes SET filename = local_id || '.md', "
			"generated_stem = CASE WHEN local_id GLOB '????????-????-????-????-????????????' THEN '' END "
			"WHERE filename IS NULL"] || ![self commit]) {
		[self rollback];
		return NO;
	}
	return YES;
}

- (NSString *) syncCheckpointForUser:(NSString *)username
{
	return [self stringForQuery:@"SELECT checkpoint FROM sync_checkpoints WHERE username = ?", username];
}

- (BOOL) saveSyncCheckpoint:(NSString *)checkpoint username:(NSString *)username
{
	if (!checkpoint) {
		return [self executeUpdate:@"DELETE FROM sync_checkpoints WHERE username = ?", username];
	}
	return [self executeUpdate:@"INSERT OR REPLACE INTO sync_checkpoints (username, checkpoint) VALUES (?, ?)", username, checkpoint];
}

- (void) saveEditorSession:(NSDictionary *)session username:(NSString *)username
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:session options:0 error:NULL];
	if (data) {
		[self executeUpdate:@"INSERT OR REPLACE INTO editor_sessions (username, data) VALUES (?, ?)", username, data];
	}
}

- (NSDictionary *) editorSessionForUser:(NSString *)username
{
	NSData* data = [self dataForQuery:@"SELECT data FROM editor_sessions WHERE username = ?", username];
	return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

- (BOOL) saveNote:(MBNote *)note username:(NSString *)username
{
	id null = NSNull.null;
	return [self executeUpdate:@"INSERT INTO notes "
		"(local_id, username, id, notebook_id, text, created_at, updated_at, is_encrypted, is_shared, shared_url, "
		"attached_book_isbn, attached_book_title, needs_sync, deleted, external, server_digest, file_digest, pending_create, pinned, pending_move, draft_edit_url, draft_url, filename, file_id, generated_stem) "
		"VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
		"ON CONFLICT(local_id) DO UPDATE SET id=excluded.id, notebook_id=excluded.notebook_id, text=excluded.text, "
		"created_at=excluded.created_at, updated_at=excluded.updated_at, is_encrypted=excluded.is_encrypted, "
		"is_shared=excluded.is_shared, shared_url=excluded.shared_url, attached_book_isbn=excluded.attached_book_isbn, attached_book_title=excluded.attached_book_title, "
		"needs_sync=excluded.needs_sync, deleted=excluded.deleted, external=excluded.external, "
		"server_digest=excluded.server_digest, file_digest=excluded.file_digest, pending_create=excluded.pending_create, "
		"pinned=excluded.pinned, pending_move=excluded.pending_move, draft_edit_url=excluded.draft_edit_url, draft_url=excluded.draft_url, "
		"filename=excluded.filename, file_id=excluded.file_id, generated_stem=excluded.generated_stem "
		"WHERE notes.username=excluded.username"
		withArgumentsInArray:@[ note.localID, username, note.noteID ?: null, note.notebookID ?: null,
			note.text, @(note.createdAt.timeIntervalSince1970), @(note.updatedAt.timeIntervalSince1970),
			@(note.isEncrypted), @(note.isShared), note.sharedURL ?: null, note.attachedBookISBN ?: null, note.attachedBookTitle ?: null,
			@(note.needsSync), @(note.isDeleted), @(note.hasExternalEdit), note.serverDigest ?: null,
			note.fileDigest ?: null, note.pendingCreate ?: null, @(note.isPinned), @(note.hasPendingMove),
			note.draftEditURL ?: null, note.draftURL ?: null, note.filename ?: null, note.fileID ?: null, note.generatedStem ?: null ]] && self.changes == 1;
}

- (BOOL) importNotes:(NSArray<MBNote*> *)notes notebooks:(NSArray *)books username:(NSString *)username
{
	if (![self beginTransaction]) {
		return NO;
	}
	for (MBNote* note in notes) {
		if (![self saveNote:note username:username]) {
			[self rollback];
			return NO;
		}
	}
	if ((books && ![self saveNotebooks:books username:username]) || ![self commit]) {
		[self rollback];
		return NO;
	}
	return YES;
}

- (BOOL) replaceLocalNotebookID:(NSNumber *)localID withID:(NSNumber *)serverID notebooks:(NSArray *)books username:(NSString *)username
{
	if (![self beginTransaction]) {
		return NO;
	}
	if ([self executeUpdate:@"UPDATE notes SET notebook_id = ? WHERE username = ? AND notebook_id = ?", serverID, username, localID] &&
		[self saveNotebooks:books username:username] && [self commit]) {
		return YES;
	}
	[self rollback];
	return NO;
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
		note.isPinned = [rows boolForColumn:@"pinned"];
		note.hasPendingMove = [rows boolForColumn:@"pending_move"];
		note.sharedURL = [rows stringForColumn:@"shared_url"];
		note.draftEditURL = [rows stringForColumn:@"draft_edit_url"];
		note.draftURL = [rows stringForColumn:@"draft_url"];
		note.attachedBookISBN = [rows stringForColumn:@"attached_book_isbn"];
		note.attachedBookTitle = note.attachedBookISBN.length ? [rows stringForColumn:@"attached_book_title"] : nil;
		note.needsSync = [rows boolForColumn:@"needs_sync"];
		note.isDeleted = [rows boolForColumn:@"deleted"];
		note.hasExternalEdit = [rows boolForColumn:@"external"];
		note.serverDigest = [rows dataForColumn:@"server_digest"];
		note.filename = [rows stringForColumn:@"filename"];
		note.fileID = [rows columnIsNull:@"file_id"] ? nil : @([rows longLongIntForColumn:@"file_id"]);
		note.generatedStem = [rows stringForColumn:@"generated_stem"];
		note.fileDigest = [rows dataForColumn:@"file_digest"];
		note.pendingCreate = [rows stringForColumn:@"pending_create"];
		[notes addObject:note];
	}
	[rows close];
	return notes;
}

- (NSArray *) fileMappings
{
	// All accounts share the same folder. Never import another account's files.
	FMResultSet* rows = [self executeQuery:@"SELECT local_id, filename, file_id FROM notes WHERE filename IS NOT NULL"];
	if (!rows) {
		return nil;
	}
	NSMutableArray* mappings = [NSMutableArray array];
	while ([rows next]) {
		[mappings addObject:rows.resultDictionary];
	}
	[rows close];
	return mappings;
}

- (BOOL) removeNote:(MBNote *)note
{
	return [self executeUpdate:@"DELETE FROM notes WHERE local_id = ?", note.localID];
}

- (BOOL) claimLocalNotesForUser:(NSString *)username
{
	NSArray* local = [self notebooksForUser:@""];
	NSArray* combined = [[self notebooksForUser:username] arrayByAddingObjectsFromArray:local];
	if (![self beginTransaction]) {
		return NO;
	}
	if ([self executeUpdate:@"UPDATE notes SET username = ?, needs_sync = 1 WHERE username = ''", username] &&
		(!local.count || ([self saveNotebooks:combined username:username] && [self executeUpdate:@"DELETE FROM notebooks WHERE username = ''"])) &&
		[self commit]) {
		return YES;
	}
	[self rollback];
	return NO;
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
