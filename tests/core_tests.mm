// Core apply/restore tests. Run on macOS:
//   clang++ -std=c++20 -fobjc-arc -fblocks -I app \
//     app/Core.mm tests/core_tests.mm tests/stub/Access.mm \
//     -framework Foundation -o core_tests && ./core_tests
// Core uses NSApplicationSupportDirectory for backups; run with HOME pointing
// at a temporary directory to keep the test runner isolated.

#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
#include <unistd.h>
#include "Core.h"

static int failures = 0;
static int checks = 0;

#define CHECK(cond) do { \
    checks++; \
    if (!(cond)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #cond); \
        failures++; \
    } \
} while (0)

static NSString *sha256Hex(NSData *data) {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", hash[i]];
    return hex;
}

static NSData *bytes(const char *text) {
    return [NSData dataWithBytes:text length:strlen(text)];
}

static NSString *backupRoot(void) {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [support stringByAppendingPathComponent:@"ExternalFileBackups"];
}

static void resetState(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtPath:backupRoot() error:nil];
}

static NSString *makeContainer(void) {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"ext-core-%@", NSUUID.UUID.UUIDString]];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"Documents/Sub"]
  withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"Library/Caches"]
  withIntermediateDirectories:YES attributes:nil error:nil];
    return root;
}

static void cleanupContainer(NSString *root) {
    [NSFileManager.defaultManager removeItemAtPath:root error:nil];
}

static NSString *writeFile(NSString *root, NSString *relative, NSData *data, mode_t mode) {
    NSString *path = [root stringByAppendingPathComponent:relative];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent
  withIntermediateDirectories:YES attributes:nil error:nil];
    [data writeToFile:path atomically:YES];
    chmod(path.fileSystemRepresentation, mode);
    return path;
}

static NSData *readFile(NSString *path) {
    return [NSData dataWithContentsOfFile:path];
}

static mode_t fileMode(NSString *path) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) return 0;
    return st.st_mode & 0777;
}

static NSString *recordPath(NSString *key) {
    return [backupRoot() stringByAppendingPathComponent:[key stringByAppendingString:@".plist"]];
}

static NSString *backupPath(NSString *key) {
    return [backupRoot() stringByAppendingPathComponent:[key stringByAppendingString:@".backup"]];
}

static void testApplyRestore(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *target = writeFile(root, @"Documents/Sub/target.bin", bytes("ORIGINAL-1"), 0640);

    CHECK(!EXHasBackup(@"ff.high"));
    CHECK(!EXActive(folder, @"ff.high"));

    NSError *error = nil;
    NSData *patch = bytes("PATCHED-1");
    BOOL ok = EXApply(folder, @"ff.high", @"target.bin", patch, sha256Hex(patch), &error);
    CHECK(ok);
    CHECK(error == nil);
    CHECK([readFile(target) isEqualToData:patch]);
    CHECK(fileMode(target) == 0640);
    CHECK(EXHasBackup(@"ff.high"));
    CHECK(EXActive(folder, @"ff.high"));

    NSError *restoreError = nil;
    ok = EXRestore(folder, @"ff.high", &restoreError);
    CHECK(ok);
    CHECK(restoreError == nil);
    CHECK([readFile(target) isEqualToData:bytes("ORIGINAL-1")]);
    CHECK(fileMode(target) == 0640);
    CHECK(!EXHasBackup(@"ff.high"));
    CHECK(!EXActive(folder, @"ff.high"));
    cleanupContainer(root);
}

static void testValidation(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *target = writeFile(root, @"Documents/ok.bin", bytes("ORIGINAL"), 0600);

    NSError *error = nil;
    NSData *patch = bytes("PATCHED");
    CHECK(!EXApply(folder, @"ff.high", @"ok.bin", patch, sha256Hex(bytes("other")), &error));
    CHECK(error.code == 4);
    CHECK([readFile(target) isEqualToData:bytes("ORIGINAL")]);
    CHECK(!EXHasBackup(@"ff.high"));

    error = nil;
    CHECK(!EXApply(folder, @"ff.high", @"missing.bin", patch, sha256Hex(patch), &error));
    CHECK(error.code == 6);
    CHECK(!EXHasBackup(@"ff.high"));

    error = nil;
    CHECK(!EXApply(folder, @"ff.high", @"../ok.bin", patch, sha256Hex(patch), &error));
    CHECK(error.code == 3);

    error = nil;
    CHECK(!EXApply(folder, @"ff.high", @"ok.bin", [NSData data], sha256Hex([NSData data]), &error));
    CHECK(error.code == 3);

    error = nil;
    CHECK(!EXRestore(folder, @"ff.high", &error));
    CHECK(error.code == 9);

    cleanupContainer(root);
}

static void testDuplicateAndCaseFallback(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    writeFile(root, @"Documents/a/dup.bin", bytes("A"), 0600);
    writeFile(root, @"Documents/b/dup.bin", bytes("B"), 0600);

    NSError *error = nil;
    NSData *patch = bytes("PATCHED");
    CHECK(!EXApply(folder, @"ff.high", @"dup.bin", patch, sha256Hex(patch), &error));
    CHECK(error.code == 7);
    CHECK(!EXHasBackup(@"ff.high"));

    NSString *cased = writeFile(root, @"Documents/Case/GameData.BIN", bytes("CASE-ORIGINAL"), 0644);
    error = nil;
    CHECK(EXApply(folder, @"ff.neck", @"gamedata.bin", patch, sha256Hex(patch), &error));
    CHECK([readFile(cased) isEqualToData:patch]);
    CHECK(EXHasBackup(@"ff.neck"));
    error = nil;
    CHECK(EXRestore(folder, @"ff.neck", &error));
    CHECK([readFile(cased) isEqualToData:bytes("CASE-ORIGINAL")]);
    CHECK(!EXHasBackup(@"ff.neck"));
    cleanupContainer(root);
}

static void testOwnershipConflict(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *target = writeFile(root, @"Documents/shared.bin", bytes("ORIGINAL"), 0600);
    NSData *patchA = bytes("PATCH-A"), *patchB = bytes("PATCH-B");
    NSError *error = nil;
    CHECK(EXApply(folder, @"ff.high", @"shared.bin", patchA, sha256Hex(patchA), &error));
    error = nil;
    CHECK(!EXApply(folder, @"ff.chest", @"shared.bin", patchB, sha256Hex(patchB), &error));
    CHECK(error.code == 8);
    CHECK([readFile(target) isEqualToData:patchA]);
    CHECK(EXHasBackup(@"ff.high"));
    CHECK(!EXHasBackup(@"ff.chest"));
    error = nil;
    CHECK(EXRestore(folder, @"ff.high", &error));
    CHECK([readFile(target) isEqualToData:bytes("ORIGINAL")]);
    cleanupContainer(root);
}

static void testExternalChangeAndCorruptBackup(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *target = writeFile(root, @"Documents/change.bin", bytes("ORIGINAL"), 0600);
    NSData *patch = bytes("PATCHED");
    NSError *error = nil;
    CHECK(EXApply(folder, @"ff.high", @"change.bin", patch, sha256Hex(patch), &error));

    [bytes("USER-CHANGE") writeToFile:target atomically:YES];
    error = nil;
    CHECK(!EXRestore(folder, @"ff.high", &error));
    CHECK(error.code == 2);
    CHECK([readFile(target) isEqualToData:bytes("USER-CHANGE")]);
    CHECK(EXHasBackup(@"ff.high"));

    [patch writeToFile:target atomically:YES];
    error = nil;
    CHECK(EXRestore(folder, @"ff.high", &error));
    CHECK([readFile(target) isEqualToData:bytes("ORIGINAL")]);

    // Backup corruption is detected before touching the target.
    error = nil;
    CHECK(EXApply(folder, @"ff.magic", @"change.bin", patch, sha256Hex(patch), &error));
    NSString *backup = backupPath(@"ff.magic");
    [bytes("CORRUPT") writeToFile:backup atomically:YES];
    error = nil;
    CHECK(!EXRestore(folder, @"ff.magic", &error));
    CHECK(error.code == 10);
    CHECK([readFile(target) isEqualToData:patch]);
    CHECK(EXHasBackup(@"ff.magic"));
    cleanupContainer(root);
}

static void testInterruptedApplyRecovery(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *target = writeFile(root, @"Documents/recover.bin", bytes("ORIGINAL"), 0600);
    NSData *first = bytes("PATCH-FIRST"), *second = bytes("PATCH-SECOND");
    NSError *error = nil;
    CHECK(EXApply(folder, @"ff.high", @"recover.bin", first, sha256Hex(first), &error));

    // Simulate a crash after the journal was written but before rename: the
    // journal exists, yet the game file is still the original. A new apply
    // must discard the stale journal/backup and proceed.
    [bytes("ORIGINAL") writeToFile:target atomically:YES];
    CHECK(EXHasBackup(@"ff.high"));
    error = nil;
    CHECK(EXApply(folder, @"ff.high", @"recover.bin", second, sha256Hex(second), &error));
    CHECK([readFile(target) isEqualToData:second]);
    CHECK(EXHasBackup(@"ff.high"));
    error = nil;
    CHECK(EXRestore(folder, @"ff.high", &error));
    CHECK([readFile(target) isEqualToData:bytes("ORIGINAL")]);
    CHECK(!EXHasBackup(@"ff.high"));
    cleanupContainer(root);
}

static void testAlreadyAppliedAndMissingBackup(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *target = writeFile(root, @"Documents/active.bin", bytes("ORIGINAL"), 0600);
    NSData *first = bytes("PATCH-1"), *second = bytes("PATCH-2");
    NSError *error = nil;
    CHECK(EXApply(folder, @"ff.high", @"active.bin", first, sha256Hex(first), &error));
    error = nil;
    CHECK(!EXApply(folder, @"ff.high", @"active.bin", second, sha256Hex(second), &error));
    CHECK(error.code == 5);
    CHECK([readFile(target) isEqualToData:first]);

    // If the backup vanished but the file already is the original, restore
    // can safely close the journal.
    [NSFileManager.defaultManager removeItemAtPath:backupPath(@"ff.high") error:nil];
    [bytes("ORIGINAL") writeToFile:target atomically:YES];
    error = nil;
    CHECK(EXRestore(folder, @"ff.high", &error));
    CHECK([readFile(target) isEqualToData:bytes("ORIGINAL")]);
    CHECK(!EXHasBackup(@"ff.high"));
    cleanupContainer(root);
}

static void testJournalCorruption(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *target = writeFile(root, @"Documents/journal.bin", bytes("ORIGINAL"), 0600);
    NSData *patch = bytes("PATCHED");
    NSError *error = nil;
    CHECK(EXApply(folder, @"ff.high", @"journal.bin", patch, sha256Hex(patch), &error));
    [bytes("not a plist") writeToFile:recordPath(@"ff.high") atomically:YES];
    error = nil;
    CHECK(!EXApply(folder, @"ff.neck", @"journal.bin", patch, sha256Hex(patch), &error));
    CHECK(error.code == 1);
    error = nil;
    CHECK(!EXRestore(folder, @"ff.high", &error));
    CHECK(error.code == 1);
    CHECK([readFile(target) isEqualToData:patch]);
    cleanupContainer(root);
}

static void testUnicodeAndLarge(void) {
    resetState();
    NSString *root = makeContainer();
    NSURL *folder = [NSURL fileURLWithPath:root isDirectory:YES];
    NSString *name = @"arquivo ç 日本.bin";
    NSString *target = writeFile(root, [@"Documents" stringByAppendingPathComponent:name], bytes("UNICODE-ORIGINAL"), 0644);
    NSData *patch = bytes("UNICODE-PATCHED");
    NSError *error = nil;
    CHECK(EXApply(folder, @"ff.high", name, patch, sha256Hex(patch), &error));
    CHECK([readFile(target) isEqualToData:patch]);
    CHECK(EXRestore(folder, @"ff.high", &error));
    CHECK([readFile(target) isEqualToData:bytes("UNICODE-ORIGINAL")]);

    NSMutableData *big = [NSMutableData dataWithLength:6 * 1024 * 1024];
    uint8_t *p = (uint8_t *)big.mutableBytes;
    for (NSUInteger i = 0; i < big.length; i++) p[i] = (uint8_t)(i * 131 + 17);
    NSString *bigTarget = writeFile(root, @"Documents/big.bin", bytes("BIG-ORIGINAL"), 0600);
    error = nil;
    CHECK(EXApply(folder, @"ff.magic", @"big.bin", big, sha256Hex(big), &error));
    CHECK([readFile(bigTarget) isEqualToData:big]);
    error = nil;
    CHECK(EXRestore(folder, @"ff.magic", &error));
    CHECK([readFile(bigTarget) isEqualToData:bytes("BIG-ORIGINAL")]);
    cleanupContainer(root);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        fprintf(stderr, "HOME=%s\n", NSHomeDirectory().UTF8String);
        testApplyRestore();
        testValidation();
        testDuplicateAndCaseFallback();
        testOwnershipConflict();
        testExternalChangeAndCorruptBackup();
        testInterruptedApplyRecovery();
        testAlreadyAppliedAndMissingBackup();
        testJournalCorruption();
        testUnicodeAndLarge();
        fprintf(stderr, "%d checks, %d failures\n", checks, failures);
        return failures ? 1 : 0;
    }
}
