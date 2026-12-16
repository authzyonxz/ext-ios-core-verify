// Stub of the access layer for the macOS Core (apply/restore) tests.
// On a real device the real Access.mm returns a sandbox token; the tests run
// against a regular temp directory, so a no-op grant is sufficient.
#import <Foundation/Foundation.h>
#import "Access.h"

int64_t EXGrantPath(const char *path) {
    (void)path;
    return 1;
}

void EXReleaseHandle(int64_t handle) {
    (void)handle;
}
