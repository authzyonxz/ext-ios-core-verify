#import "Core.h"
#import "Access.h"
#import <CommonCrypto/CommonDigest.h>
#include <cerrno>
#include <cstdint>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/param.h>
#include <unistd.h>
#include <limits.h>
#include <stdio.h>

namespace {
constexpr NSUInteger Limit = 64 * 1024 * 1024;
struct FD {
    int n;
    explicit FD(int value) : n(value) {}
    ~FD() { if (n >= 0) close(n); }
    FD(const FD&) = delete;
    FD& operator=(const FD&) = delete;
};

BOOL fail(NSError **out, NSInteger code, NSString *pt, NSString *en, NSString *es) {
    if (out) {
        NSString *lang = NSLocale.preferredLanguages.firstObject.lowercaseString;
        NSString *message = [lang hasPrefix:@"pt"] ? pt : ([lang hasPrefix:@"es"] ? es : en);
        *out = [NSError errorWithDomain:@"ExternalIOS.File" code:code
                              userInfo:@{NSLocalizedDescriptionKey:message}];
    }
    return NO;
}

BOOL io(NSError **out, int number) {
    if (!out) return NO;
    NSString *pt = nil, *en = nil, *es = nil;
    switch (number) {
        case EACCES:
        case EPERM:
            pt = @"Sem permissão para acessar o arquivo do jogo. Verifique se o acesso está ativo (Conta → Acesso).";
            en = @"No permission to access the game file. Check that access is active (Account → Access).";
            es = @"Sin permiso para acceder al archivo del juego. Verifica que el acceso esté activo (Cuenta → Acceso).";
            break;
        case ENOENT:
            pt = @"Arquivo ou pasta não encontrado no container do jogo.";
            en = @"File or folder not found in the game container.";
            es = @"Archivo o carpeta no encontrado en el contenedor del juego.";
            break;
        case EROFS:
            pt = @"O sistema de arquivos está somente leitura.";
            en = @"The filesystem is read-only.";
            es = @"El sistema de archivos es de solo lectura.";
            break;
        case ENOSPC:
            pt = @"Sem espaço disponível no dispositivo.";
            en = @"No space left on the device.";
            es = @"No queda espacio en el dispositivo.";
            break;
        case E2BIG:
            pt = @"A pasta do jogo tem arquivos demais para a busca por nome.";
            en = @"The game folder has too many files for a name search.";
            es = @"La carpeta del juego tiene demasiados archivos para la búsqueda por nombre.";
            break;
        case ELOOP:
            pt = @"A estrutura de pastas do jogo é profunda demais.";
            en = @"The game folder structure is too deep.";
            es = @"La estructura de carpetas del juego es demasiado profunda.";
            break;
        case EINVAL:
            pt = @"Caminho ou arquivo inválido.";
            en = @"Invalid path or file.";
            es = @"Ruta o archivo inválido.";
            break;
        case EIO:
            pt = @"Erro de leitura/escrita no armazenamento.";
            en = @"Storage read/write error.";
            es = @"Error de lectura/escritura en el almacenamiento.";
            break;
        default: {
            const char *message = strerror(number);
            pt = en = es = message ? [NSString stringWithUTF8String:message] : @"Erro de arquivo.";
            break;
        }
    }
    NSString *lang = NSLocale.preferredLanguages.firstObject.lowercaseString;
    NSString *message = [lang hasPrefix:@"pt"] ? pt : ([lang hasPrefix:@"es"] ? es : en);
    *out = [NSError errorWithDomain:NSPOSIXErrorDomain code:number
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"File error."}];
    return NO;
}

// Best-effort durability: NSDataWritingAtomic does not fsync the file itself.
void syncPath(NSString *path) {
    if (!path.length) return;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        fsync(fd);
        close(fd);
    }
}

void syncDirectoryPath(NSString *path) {
    if (!path.length) return;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd >= 0) {
        fsync(fd);
        close(fd);
    }
}

NSString *pathForDirectoryFD(int fd) {
    char buffer[PATH_MAX] = {0};
    if (fd >= 0 && fcntl(fd, F_GETPATH, buffer) == 0 && buffer[0]) {
        return [NSString stringWithUTF8String:buffer];
    }
    return nil;
}

BOOL validName(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length ||
        [name isEqual:@"."] || [name isEqual:@".."] || [name containsString:@"/"]) return NO;
    NSData *bytes = [name dataUsingEncoding:NSUTF8StringEncoding];
    return bytes.length && bytes.length <= NAME_MAX && !memchr(bytes.bytes, 0, bytes.length);
}

BOOL validDigest(NSString *value) {
    if (![value isKindOfClass:NSString.class] || value.length != 64) return NO;
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
    return [value rangeOfCharacterFromSet:hex.invertedSet].location == NSNotFound;
}

NSArray *keys() {
    return @[@"ff.high", @"ff.neck", @"ff.chest", @"ff.magic", @"ffmax.high", @"ffmax.neck", @"ffmax.chest", @"ffmax.magic"];
}

NSString *digest(NSData *data) {
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, hash);
    char hex[2 * sizeof(hash) + 1] = {};
    const char *digits = "0123456789abcdef";
    for (size_t i = 0; i < sizeof(hash); ++i) {
        hex[2*i] = digits[hash[i] >> 4];
        hex[2*i+1] = digits[hash[i] & 15];
    }
    return [NSString stringWithUTF8String:hex];
}

NSURL *store(NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *support = [fm URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                        appropriateForURL:nil create:YES error:error];
    if (!support) return nil;
    NSURL *path = [support URLByAppendingPathComponent:@"ExternalFileBackups" isDirectory:YES];
    return [fm createDirectoryAtURL:path withIntermediateDirectories:YES attributes:nil error:error] ? path : nil;
}

NSURL *record(NSURL *base, NSString *key) {
    return [base URLByAppendingPathComponent:[key stringByAppendingString:@".plist"]];
}

// Read every journal including those for other features, so a damaged entry never
// silently releases the ownership of its target.
NSDictionary *journals(NSURL *base, NSError **error) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *key in keys()) {
        NSURL *url = record(base, key);
        NSError *readError = nil;
        NSData *bytes = [NSData dataWithContentsOfURL:url options:0 error:&readError];
        if (!bytes && [readError.domain isEqual:NSCocoaErrorDomain] &&
            (readError.code == NSFileReadNoSuchFileError || readError.code == NSFileNoSuchFileError)) continue;
        if (!bytes) { if (error) *error = readError; return nil; }
        NSDictionary *j = [NSPropertyListSerialization propertyListWithData:bytes options:NSPropertyListImmutable format:nullptr error:error];
        if (![j isKindOfClass:NSDictionary.class] ||
            ![j[@"parts"] isKindOfClass:NSArray.class] || ![j[@"parts"] count] ||
            ![j[@"root"] isKindOfClass:NSString.class] || ![j[@"parent"] isKindOfClass:NSString.class] ||
            ![j[@"sha"] isKindOfClass:NSString.class] || ![j[@"before"] isKindOfClass:NSString.class] ||
            !validDigest(j[@"sha"]) || !validDigest(j[@"before"])) {
            fail(error, 1, @"Registro de backup danificado.", @"Damaged backup record.", @"Registro de copia dañado."); return nil;
        }
        for (NSString *part in j[@"parts"]) if (!validName(part)) {
            fail(error, 1, @"Caminho de backup inválido.", @"Invalid backup path.", @"Ruta de copia inválida."); return nil;
        }
        all[key] = j;
    }
    return all;
}

NSString *identity(int fd, NSError **error) {
    struct stat s;
    if (fstat(fd, &s)) { io(error, errno); return nil; }
    return [NSString stringWithFormat:@"%llu-%llu", (unsigned long long)s.st_dev, (unsigned long long)s.st_ino];
}

BOOL scan(int directory, NSArray *prefix, NSString *filename, NSMutableArray *hits,
          NSUInteger &remaining, BOOL caseInsensitive, NSError **error) {
    if (prefix.count >= 128) return io(error, ELOOP);
    int copy = dup(directory);
    if (copy < 0) return io(error, errno);
    DIR *entries = fdopendir(copy);
    if (!entries) { int e = errno; close(copy); return io(error, e); }
    BOOL ok = YES;
    int scanError = 0;
    while (ok && hits.count < 2) {
        errno = 0;
        dirent *entry = readdir(entries);
        if (!entry) { scanError = errno; break; }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        if (!remaining) { ok = io(error, E2BIG); break; }
        --remaining;
        NSString *name = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:entry->d_name length:strlen(entry->d_name)];
        if (!validName(name)) { ok = io(error, EINVAL); break; }
        struct stat s;
        if (fstatat(directory, entry->d_name, &s, AT_SYMLINK_NOFOLLOW)) { ok = io(error, errno); break; }
        if (S_ISDIR(s.st_mode)) {
            FD child(openat(directory, entry->d_name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY));
            if (child.n < 0) { ok = io(error, errno); break; }
            ok = scan(child.n, [prefix arrayByAddingObject:name], filename, hits, remaining,
                      caseInsensitive, error);
        } else if (S_ISREG(s.st_mode) &&
                   (caseInsensitive ? [name caseInsensitiveCompare:filename] == NSOrderedSame
                                    : [name isEqualToString:filename])) {
            [hits addObject:[prefix arrayByAddingObject:name]];
        }
    }
    closedir(entries);
    return scanError ? io(error, scanError) : ok;
}

int openParent(int root, NSArray *parts, NSError **error) {
    int current = dup(root);
    for (NSUInteger i = 0; current >= 0 && i + 1 < parts.count; ++i) {
        int next = openat(current, [parts[i] fileSystemRepresentation], O_DIRECTORY | O_NOFOLLOW | O_RDONLY);
        int e = errno;
        close(current);
        current = next;
        errno = e;
    }
    if (current < 0) io(error, errno);
    return current;
}

NSData *snapshot(int dir, NSString *name, struct stat &initial, NSError **error) {
    FD file(openat(dir, name.fileSystemRepresentation, O_NOFOLLOW | O_NONBLOCK | O_RDONLY));
    if (file.n < 0 || fstat(file.n, &initial)) { io(error, errno); return nil; }
    if (!S_ISREG(initial.st_mode) || initial.st_nlink != 1) { io(error, EINVAL); return nil; }
    if (initial.st_size < 0 || (uint64_t)initial.st_size > Limit) { io(error, EFBIG); return nil; }
    NSMutableData *result = [NSMutableData dataWithLength:(NSUInteger)initial.st_size];
    size_t offset = 0;
    while (offset < result.length) {
        ssize_t n = read(file.n, (char *)result.mutableBytes + offset, result.length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { io(error, n == 0 ? EIO : errno); return nil; }
        offset += (size_t)n;
    }
    return result;
}

BOOL changed(NSError **error) {
    return fail(error, 2, @"O arquivo mudou. O backup foi preservado.",
                @"The file changed. The backup was kept.", @"El archivo cambió. Se conservó la copia.");
}

BOOL replace(int dir, NSString *name, NSData *bytes, const struct stat &expected, NSError **error) {
    NSString *tmp = [@".external-ios-" stringByAppendingString:NSUUID.UUID.UUIDString];
    NSString *parentPath = pathForDirectoryFD(dir);
    NSString *tmpPath = parentPath ? [parentPath stringByAppendingPathComponent:tmp] : nil;
    NSString *targetPath = parentPath ? [parentPath stringByAppendingPathComponent:name] : nil;
    // 3106 preserves both POSIX permissions and the data-protection class.
    // A newly created staging file otherwise gets the default class.
    id protection = nil;
    if (targetPath) {
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:targetPath error:nil];
        protection = attributes[NSFileProtectionKey];
    }

    FD out(openat(dir, tmp.UTF8String, O_EXCL | O_CREAT | O_WRONLY | O_NOFOLLOW, 0600));
    if (out.n < 0) return io(error, errno);
    BOOL ok = YES;
    size_t offset = 0;
    while (offset < bytes.length) {
        ssize_t n = write(out.n, (const char *)bytes.bytes + offset, bytes.length-offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = io(error, n ? errno : EIO); break; }
        offset += (size_t)n;
    }
    if (ok && (fchmod(out.n, expected.st_mode & 0777) || fsync(out.n))) ok = io(error, errno);
    if (ok && protection && tmpPath) {
        [NSFileManager.defaultManager setAttributes:@{NSFileProtectionKey: protection}
                                      ofItemAtPath:tmpPath error:nil];
    }
    struct stat now;
    if (ok && fstatat(dir, name.fileSystemRepresentation, &now, AT_SYMLINK_NOFOLLOW)) ok = io(error, errno);
    if (ok && (now.st_ino != expected.st_ino || now.st_dev != expected.st_dev ||
        now.st_size != expected.st_size || now.st_nlink != 1 ||
        now.st_ctimespec.tv_sec != expected.st_ctimespec.tv_sec ||
        now.st_ctimespec.tv_nsec != expected.st_ctimespec.tv_nsec)) ok = changed(error);
    if (ok) {
        if (renameat(dir, tmp.UTF8String, dir, name.fileSystemRepresentation) != 0) {
            ok = io(error, errno);
        } else {
            // Best effort: persist the directory entry. A failure here does
            // not undo a completed rename, so it must not be reported as a
            // failed replacement.
            fsync(dir);
        }
    }
    if (!ok) unlinkat(dir, tmp.UTF8String, 0);
    return ok;
}

typedef BOOL (^Operation)(int, NSString *, NSURL *, NSDictionary *, NSError **);
BOOL coordinate(NSURL *folder, NSString *key, NSError **error, Operation action) {
    if (![keys() containsObject:key ?: @""] || !folder.isFileURL) return io(error, EINVAL);
    @synchronized ([NSFileCoordinator class]) {
        BOOL access = [folder startAccessingSecurityScopedResource];
        int64_t grant = EXGrantPath(folder.fileSystemRepresentation); // camada 3106
        __block NSError *failure = nil;
        NSError *coordError = nil;
        __block BOOL result = NO;
        @try {
            NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
            [coordinator coordinateWritingItemAtURL:folder options:NSFileCoordinatorWritingForMerging error:&coordError
                byAccessor:^(NSURL *url) {
                    FD root(open(url.fileSystemRepresentation, O_DIRECTORY | O_NOFOLLOW | O_RDONLY));
                    if (root.n < 0) { io(&failure, errno); return; }
                    NSString *rid = identity(root.n, &failure);
                    NSURL *base = store(&failure);
                    NSDictionary *all = base ? journals(base, &failure) : nil;
                    if (rid && all) result = action(root.n, rid, base, all, &failure);
                }];
        } @finally {
            EXReleaseHandle(grant);
            if (access) [folder stopAccessingSecurityScopedResource];
        }
        if (!result && error) *error = failure ?: coordError;
        return result;
    }
}
}

BOOL EXHasBackup(NSString *key) {
    if (![keys() containsObject:key ?: @""]) return NO;
    @synchronized ([NSFileCoordinator class]) {
        NSURL *base = store(nullptr);
        if (!base) return YES;
        struct stat info;
        // lstat also recognizes damaged records such as dangling symlinks.
        if (lstat(record(base, key).fileSystemRepresentation, &info) == 0) return YES;
        return errno != ENOENT;
    }
}

BOOL EXActive(NSURL *folder, NSString *key) {
    // Keep UI reads light and avoid rescanning the user's directory.
    if (!folder.isFileURL || ![keys() containsObject:key ?: @""]) return NO;
    @synchronized ([NSFileCoordinator class]) {
        BOOL access = [folder startAccessingSecurityScopedResource];
        int64_t grant = EXGrantPath(folder.fileSystemRepresentation);
        @try {
            FD root(open(folder.fileSystemRepresentation, O_DIRECTORY | O_NOFOLLOW | O_RDONLY));
            NSURL *base = store(nullptr);
            if (!base || root.n < 0) return NO;
            NSURL *url = record(base, key);
            NSData *metadata = [NSData dataWithContentsOfURL:url];
            NSDictionary *j = metadata ? [NSPropertyListSerialization propertyListWithData:metadata options:0 format:nullptr error:nullptr] : nil;
            if (![j isKindOfClass:NSDictionary.class]) return NO;
            return [j[@"root"] isEqual:identity(root.n, nullptr)];
        } @finally {
            EXReleaseHandle(grant);
            if (access) [folder stopAccessingSecurityScopedResource];
        }
    }
}

BOOL EXApply(NSURL *folder, NSString *key, NSString *filename, NSData *data, NSString *sha256, NSError **error) {
    if (!validName(filename) || ![data isKindOfClass:NSData.class] ||
        !data.length || data.length > Limit)
        return fail(error, 3, @"Nome ou tamanho de arquivo inválido.", @"Invalid filename or size.", @"Nombre o tamaño de archivo inválido.");
    NSString *sha = digest(data);
    if (![sha isEqualToString:sha256.lowercaseString]) return fail(error, 4, @"SHA-256 do download incorreto.", @"Download SHA-256 mismatch.", @"SHA-256 de descarga incorrecto.");
    return coordinate(folder, key, error, ^BOOL(int root, NSString *rid, NSURL *base, NSDictionary *all, NSError **e) {
        NSMutableDictionary *currentJournals = [all mutableCopy];

        // Localiza o alvo primeiro: se houver um journal antigo, precisamos do
        // conteúdo atual do arquivo para reconciliar uma aplicação interrompida
        // sem perder o backup original nem sobrescrever dados desconhecidos.
        NSMutableArray *hits = [NSMutableArray array];
        NSUInteger remaining = 1000000;
        if (!scan(root, @[], filename, hits, remaining, NO, e)) return NO;
        if (!hits.count) {
            // O nome publicado pode ter vindo de um host com caixa diferente;
            // só aceitamos esse fallback quando existe UM único candidato.
            remaining = 1000000;
            if (!scan(root, @[], filename, hits, remaining, YES, e)) return NO;
        }
        if (!hits.count) return fail(e, 6, @"Arquivo não encontrado na pasta escolhida.", @"File missing in the selected folder.", @"Archivo ausente en la carpeta elegida.");
        if (hits.count != 1) return fail(e, 7, @"Há vários arquivos com esse nome.", @"Multiple files have this name.", @"Varios archivos tienen ese nombre.");
        NSArray *parts = hits.firstObject;
        NSString *targetName = parts.lastObject;
        FD dir(openParent(root, parts, e));
        if (dir.n < 0) return NO;
        NSString *parent = identity(dir.n, e);
        if (!parent) return NO;
        struct stat original;
        NSData *bytes = snapshot(dir.n, targetName, original, e);
        if (!bytes) return NO;
        NSString *before = digest(bytes);

        NSDictionary *existing = currentJournals[key];
        if (existing) {
            if (![existing[@"root"] isEqual:rid])
                return fail(e, 5, @"Já existe um backup para outro container. Desative na pasta original.", @"A backup exists for another container. Deactivate in the original folder.", @"Ya existe una copia para otro contenedor. Desactive en la carpeta original.");
            if (![existing[@"parent"] isEqual:parent] || ![[existing[@"parts"] lastObject] isEqual:targetName])
                return fail(e, 5, @"Já existe um backup para outro arquivo. Desative na pasta original.", @"A backup exists for another file. Deactivate in the original folder.", @"Ya existe una copia para otro archivo. Desactive en la carpeta original.");
            if ([before isEqual:existing[@"before"]]) {
                // O app foi encerrado depois de gravar o journal e antes do
                // rename: o arquivo do jogo ainda é o original. O journal é
                // obsoleto e pode ser descartado com segurança.
                NSURL *oldRecord = record(base, key);
                NSURL *oldBackup = [base URLByAppendingPathComponent:[key stringByAppendingString:@".backup"]];
                if (![NSFileManager.defaultManager removeItemAtURL:oldRecord error:e]) return NO;
                [NSFileManager.defaultManager removeItemAtURL:oldBackup error:nil];
                [currentJournals removeObjectForKey:key];
            } else if ([before isEqual:existing[@"sha"]]) {
                return fail(e, 5, @"A função já está aplicada. Desative antes de reaplicar.", @"The feature is already applied. Deactivate it before applying again.", @"La función ya está aplicada. Desactívala antes de volver a aplicar.");
            } else {
                return changed(e);
            }
        }

        for (NSDictionary *j in currentJournals.allValues) {
            if ([j[@"parent"] isEqual:parent] && [[j[@"parts"] lastObject] isEqual:targetName])
                return fail(e, 8, @"Outra função usa este arquivo.", @"Another feature owns this file.", @"Otra función usa este archivo.");
        }
        NSDictionary *journal = @{@"root":rid, @"parent":parent, @"parts":parts, @"sha":sha,
                                  @"before":before};
        NSData *encoded = [NSPropertyListSerialization dataWithPropertyList:journal format:NSPropertyListBinaryFormat_v1_0 options:0 error:e];
        NSURL *backup = [base URLByAppendingPathComponent:[key stringByAppendingString:@".backup"]];
        NSURL *recordURL = record(base, key);
        if (!encoded || ![bytes writeToURL:backup options:NSDataWritingAtomic error:e]) return NO;
        syncPath(backup.path);
        if (![encoded writeToURL:recordURL options:NSDataWritingAtomic error:e]) return NO;
        syncPath(recordURL.path);
        // O backup e o journal precisam estar duráveis antes do rename que
        // troca o arquivo do jogo.
        syncDirectoryPath(base.path);
        return replace(dir.n, targetName, data, original, e);
    });
}

BOOL EXRestore(NSURL *folder, NSString *key, NSError **error) {
    return coordinate(folder, key, error, ^BOOL(int root, NSString *rid, NSURL *base, NSDictionary *all, NSError **e) {
        NSDictionary *j = all[key];
        if (![j[@"root"] isEqual:rid]) return fail(e, 9, @"Backup ausente para esta pasta.", @"No backup for this folder.", @"No hay copia para esta carpeta.");
        NSArray *parts = j[@"parts"];
        NSString *name = parts.lastObject;
        FD dir(openParent(root, parts, e));
        if (dir.n < 0) return NO;
        if (![j[@"parent"] isEqual:identity(dir.n, e)]) return changed(e);
        NSURL *backup = [base URLByAppendingPathComponent:[key stringByAppendingString:@".backup"]];
        NSData *original = [NSData dataWithContentsOfURL:backup options:NSDataReadingMappedIfSafe error:nullptr];
        struct stat existing;
        NSData *bytes = snapshot(dir.n, name, existing, e);
        if (!bytes) return NO;
        NSString *current = digest(bytes);

        if (!original) {
            // Sem backup, só é seguro encerrar o journal se o alvo já voltou
            // ao original (ex.: backup removido depois de uma restauração).
            if ([current isEqual:j[@"before"]]) {
                if (![NSFileManager.defaultManager removeItemAtURL:record(base, key) error:e]) return NO;
                [NSFileManager.defaultManager removeItemAtURL:backup error:nil];
                syncDirectoryPath(base.path);
                return YES;
            }
            return fail(e, 10, @"Backup ausente ou ilegível.", @"Backup missing or unreadable.", @"Copia ausente o ilegible.");
        }
        if (![digest(original) isEqual:j[@"before"]]) return fail(e, 10, @"Falha de integridade no backup.", @"Backup integrity check failed.", @"Falló la integridad de la copia.");
        if (![current isEqual:j[@"before"]]) {
            if (![current isEqual:j[@"sha"]]) return changed(e);
            if (!replace(dir.n, name, original, existing, e)) return NO;
        }
        if (![NSFileManager.defaultManager removeItemAtURL:record(base, key) error:e]) return NO;
        [NSFileManager.defaultManager removeItemAtURL:backup error:nil];
        syncDirectoryPath(base.path);
        return YES;
    });
}
