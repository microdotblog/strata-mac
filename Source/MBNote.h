#import <Foundation/Foundation.h>

@interface MBNote : NSObject

// Editor identity is independent of the filename and the server ID.
@property (copy) NSString* localID;
@property (strong) NSNumber* noteID;
@property (strong) NSNumber* notebookID;
@property (copy) NSString* text;
@property (copy) NSString* sharedURL;
// Local only. The edit URL identifies the blog and post even if the permalink changes.
@property (copy) NSString* draftEditURL;
@property (copy) NSString* draftURL;
@property (copy) NSString* attachedBookISBN;
@property (copy) NSString* attachedBookTitle;
@property (assign) BOOL isEncrypted;
@property (assign) BOOL isShared;
@property (assign) BOOL isPinned;
@property (strong) NSDate* createdAt;
@property (strong) NSDate* updatedAt;
@property (assign) BOOL needsSync;
@property (assign) BOOL hasPendingMove;
@property (assign) BOOL isDeleted;
// Older builds kept external changes local until the next edit.
@property (assign) BOOL hasExternalEdit;
@property (copy) NSData* serverDigest;
@property (copy) NSData* fileDigest;
@property (copy) NSString* filename;
@property (strong) NSNumber* fileID;
// Nil for files named by the user. Excludes the collision suffix and extension.
@property (copy) NSString* generatedStem;
@property (copy) NSString* pendingCreate;

- (NSString *) title;
- (NSString *) titleStrippingMarkdown:(BOOL)stripMarkdown;
- (NSString *) preview;
- (NSURL *) sharedLink;
- (NSURL *) postURL;
- (NSDictionary *) postProperties;
- (void) applyServerNote:(MBNote *)note;
+ (NSData *) digestForText:(NSString *)text;
+ (NSString *) cleanKey:(NSString *)key;
+ (NSString *) encryptText:(NSString *)text withKey:(NSString *)key;
+ (NSData *) encryptedDataFromText:(NSString *)text;
+ (NSString *) decryptText:(NSString *)text withKey:(NSString *)key;
+ (NSDate *) dateFromString:(id)value;
+ (MBNote *) noteWithDictionary:(NSDictionary *)dictionary notebookID:(NSNumber *)notebookID secretKey:(NSString *)secretKey;

@end
