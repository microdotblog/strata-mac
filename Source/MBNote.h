#import <Foundation/Foundation.h>

@interface MBNote : NSObject

// The filename and editor identity never change when Micro.blog assigns an ID.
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
@property (assign) BOOL hasExternalEdit;
@property (copy) NSData* serverDigest;
@property (copy) NSData* fileDigest;
@property (copy) NSString* pendingCreate;

- (NSString *) title;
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
