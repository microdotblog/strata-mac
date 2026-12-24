#import <Foundation/Foundation.h>

@interface MBNote : NSObject

// The filename and editor identity never change when Micro.blog assigns an ID.
@property (copy) NSString* localID;
@property (strong) NSNumber* noteID;
@property (strong) NSNumber* notebookID;
@property (copy) NSString* text;
@property (copy) NSString* sharedURL;
@property (copy) NSString* attachedBookTitle;
@property (assign) BOOL isEncrypted;
@property (assign) BOOL isShared;
@property (strong) NSDate* createdAt;
@property (strong) NSDate* updatedAt;
@property (assign) BOOL needsSync;
@property (assign) BOOL isDeleted;
@property (assign) BOOL hasExternalEdit;
@property (copy) NSData* serverDigest;
@property (copy) NSData* fileDigest;
@property (copy) NSString* pendingCreate;

- (NSString *) title;
- (NSString *) preview;
- (void) applyServerNote:(MBNote *)note;
+ (NSData *) digestForText:(NSString *)text;
+ (NSString *) cleanKey:(NSString *)key;
+ (NSString *) encryptText:(NSString *)text withKey:(NSString *)key;
+ (NSString *) decryptText:(NSString *)text withKey:(NSString *)key;
+ (MBNote *) noteWithDictionary:(NSDictionary *)dictionary notebookID:(NSNumber *)notebookID secretKey:(NSString *)secretKey;

@end
