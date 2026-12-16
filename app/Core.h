#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

// Use the file URL returned by the iOS folder picker or its resolved bookmark.
// A YES state includes an interrupted installation with a restorable journal.
BOOL EXActive(NSURL *folder, NSString *key);
// Independent of folder access. A store error is treated as a pending backup.
BOOL EXHasBackup(NSString *key);
BOOL EXApply(NSURL *folder, NSString *key, NSString *filename, NSData *data,
             NSString *sha256, NSError **error);
BOOL EXRestore(NSURL *folder, NSString *key, NSError **error);

#ifdef __cplusplus
}
#endif
