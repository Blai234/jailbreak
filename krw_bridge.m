//
//  krw_bridge.m
//  RecPlayJailbreak
//
//  Реальные вызовы в Terminus sources/krw/krw_api.m (публичный заголовок krw.h).
//  Никаких моков и фиксированных адресов: каждый вызов идёт в настоящий движок.
//

#import "krw_bridge.h"
#import "krw.h"
#import "krw_api_internal.h"

#import <mach-o/loader.h>
#import <string.h>
#import <sys/sysctl.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <stdio.h>
#import <stdlib.h>
#import <sys/stat.h>
#import <unistd.h>

int32_t RPJKrwStatusOKValue(void) {
    return (int32_t)KRWStatusOK;
}

int32_t RPJKrwInit(void (^ _Nullable logger)(NSString *line)) {
    return (int32_t)krw_init((krw_log_block_t)logger);
}

int32_t RPJKrwDeinit(void) {
    return (int32_t)krw_deinit();
}

int32_t RPJKrwKread(uint64_t address, void *output, size_t size) {
    return (int32_t)krw_kreadbuf(address, output, size);
}

int32_t RPJKrwKwrite(uint64_t address, const void *input, size_t size) {
    return (int32_t)krw_kwritebuf(address, input, size);
}

bool RPJKrwIsReady(void) {
    return krw_is_ready();
}

uint64_t RPJKrwKernelSlide(void) {
    return krw_info().kernelSlide;
}

uint64_t RPJKrwKernelBase(void) {
    return krw_info().kernelBase;
}

bool RPJKrwVerifyKernelMachO(void) {
    if (!krw_is_ready()) {
        return false;
    }
    KRWInfo info = krw_info();
    if (info.kernelBase == 0) {
        return false;
    }
    uint32_t magic = 0;
    int status = krw_kreadbuf(info.kernelBase, &magic, sizeof(magic));
    return (status == KRWStatusOK && magic == MH_MAGIC_64);
}

NSString *RPJKrwLastError(void) {
    return krw_last_error() ?: @"";
}

NSString *RPJSystemInfoValue(NSString *sysctlName) {
    const char *name = sysctlName.UTF8String;
    if (!name || name[0] == '\0') {
        return @"";
    }

    size_t size = 0;
    if (sysctlbyname(name, NULL, &size, NULL, 0) != 0 || size == 0 || size > 4096) {
        return @"";
    }

    NSMutableData *buffer = [NSMutableData dataWithLength:size];
    if (!buffer || sysctlbyname(name, buffer.mutableBytes, &size, NULL, 0) != 0) {
        return @"";
    }

    const char *bytes = (const char *)buffer.bytes;
    size_t length = strnlen(bytes, size);
    NSString *value = [[NSString alloc] initWithBytes:bytes
                                               length:length
                                             encoding:NSUTF8StringEncoding];
    return value ?: @"";
}

uint64_t RecPlayKernelPIDHashDescriptor(void) {
    NSRecursiveLock *lock = KRWAPILock();
    [lock lock];
    @try {
        KRWContext *context = KRWAPIContext();
        if (!context || !context.primitiveActive) {
            return 0;
        }
        uint64_t descriptor = context->_target.socketPIDHashDescriptor;
        uint64_t runtime = 0;
        if (descriptor == 0 ||
            __builtin_add_overflow(descriptor, context.slide, &runtime)) {
            return 0;
        }
        return runtime;
    } @finally {
        [lock unlock];
    }
}


// MARK: - Доступ к файловой системе вне sandbox (iOS 27, Terminus)
//
// Повторяет проверенную на iOS 27.0-27.2.1 схему: временно расширяет своё
// sandbox-расширение (обнуляет длину пути в kernel-записи), пока оно открыто
// выдаёт и потребляет токены для /private/var, затем при необходимости меняет
// режим/владельца через APFS fsnode (kernel R/W) и создаёт /var/jb.

typedef char *(*RPKSandboxIssueFn)(const char *cls, const char *path, uint32_t flags);
typedef int64_t (*RPKSandboxConsumeFn)(const char *token);
typedef int (*RPKSandboxReleaseFn)(int64_t handle);

static BOOL gRPKRootWriteActive = NO;
static uint64_t gRPKProc = 0;
static unsigned gRPKVABits = 39;
static NSMutableDictionary<NSString *, NSNumber *> *gRPKSavedModes = nil;
static NSMutableArray<NSNumber *> *gRPKHandles = nil;
static BOOL gRPKVarTokenHeld = NO;
static NSString *gRPKInfo = @"";

static BOOL RPKFailMessage(NSString * _Nullable * _Nullable error, NSString *message) {
    if (error) *error = message;
    return NO;
}

static BOOL RPKRequireKernelChanges(BOOL kernelChangesAllowed, NSString **error) {
    if (kernelChangesAllowed) return YES;
    return RPKFailMessage(error,
        @"kernel-changing operations are blocked for this unverified device/build");
}

static uint64_t RPKCanonicalize(uint64_t raw, unsigned bits) {
    if (bits != 39 && bits != 42) return 0;
    uint64_t mask = (UINT64_C(1) << bits) - 1;
    uint64_t value = raw & mask;
    if (value & (UINT64_C(1) << (bits - 1))) value |= ~mask;
    return value;
}

static uint64_t RPKPointerForAccess(uint64_t raw, unsigned bits) {
    uint64_t canonical = RPKCanonicalize(raw, bits);
    const uint64_t tagMask = UINT64_C(0x0f00000000000000);
    return bits == 42 ? (canonical & ~tagMask) | (raw & tagMask) : canonical;
}

static BOOL RPKIsKernelPointer(uint64_t value, unsigned bits) {
    uint64_t canonical = RPKCanonicalize(value, bits);
    if (canonical == 0) return NO;
    // Use the actual iOS 27 VA windows, not a broad canonical-looking band.
    // In particular, 0xffffffc000000000 is below the A-series window and
    // must never be passed to the socket carrier as a dereference candidate.
    if (bits == 39) {
        return canonical >= UINT64_C(0xffffffdc00000000) &&
            canonical <= UINT64_C(0xfffffffbffffffff);
    }
    return canonical >= UINT64_C(0xfffffe0000000000) &&
        canonical <= UINT64_C(0xfffffeffffffffff);
}

static BOOL RPKIsKernelRange(uint64_t address, size_t size, unsigned bits) {
    if (size == 0 || !RPKIsKernelPointer(address, bits)) return NO;
    uint64_t last = 0;
    if (__builtin_add_overflow(address, (uint64_t)size - 1, &last)) return NO;
    return RPKIsKernelPointer(last, bits);
}

static BOOL RPKReadRaw(uint64_t address, void *out, size_t size) {
    if (!address || !out || !size) return NO;
    return krw_kreadbuf(address, out, size) == KRWStatusOK;
}

static BOOL RPKReadRawChecked(uint64_t address, void *out, size_t size, unsigned bits) {
    if (!RPKIsKernelRange(address, size, bits)) return NO;
    return RPKReadRaw(address, out, size);
}

static BOOL RPKReadU64Checked(uint64_t address, unsigned bits, uint64_t *value) {
    return RPKReadRawChecked(address, value, sizeof(*value), bits);
}

static BOOL RPKReadU32Checked(uint64_t address, unsigned bits, uint32_t *value) {
    return RPKReadRawChecked(address, value, sizeof(*value), bits);
}

static BOOL RPKReadU16Checked(uint64_t address, unsigned bits, uint16_t *value) {
    return RPKReadRawChecked(address, value, sizeof(*value), bits);
}

static BOOL RPKWriteRaw(uint64_t address, const void *bytes, size_t size) {
    if (!address || !bytes || !size) return NO;
    return krw_kwritebuf(address, bytes, size) == KRWStatusOK;
}

static BOOL RPKWriteRawChecked(uint64_t address, const void *bytes, size_t size,
                               unsigned bits) {
    if (!RPKIsKernelRange(address, size, bits)) return NO;
    return RPKWriteRaw(address, bytes, size);
}

static BOOL RPKReadPointer(uint64_t address, unsigned bits, uint64_t *out) {
    uint64_t raw = 0;
    if (!RPKReadU64Checked(address, bits, &raw)) return NO;
    uint64_t value = RPKPointerForAccess(raw, bits);
    if (!RPKIsKernelPointer(value, bits)) return NO;
    *out = value;
    return YES;
}

static uint32_t RPKPIDHash(uint32_t pid) {
    pid ^= pid >> 16;
    pid *= UINT32_C(0x7feb352d);
    pid ^= pid >> 15;
    pid *= UINT32_C(0x846ca68b);
    pid ^= pid >> 16;
    return pid;
}

static BOOL RPKResolveProc(pid_t wanted, unsigned bits, uint64_t *procOut) {
    uint64_t descriptorAddress = RecPlayKernelPIDHashDescriptor();
    if (!descriptorAddress) return NO;
    uint64_t descriptor = 0;
    if (!RPKReadU64Checked(descriptorAddress, bits, &descriptor)) return NO;
    unsigned shift = (unsigned)((descriptor >> 48) & 0x3f);
    if (shift < 32 || shift > 63) return NO;
    uint64_t mask = UINT64_MAX >> shift;
    if (mask < 7 || mask > UINT32_MAX || (mask & (mask + 1)) != 0) return NO;
    uint64_t table = RPKPointerForAccess(descriptor, bits);
    if (!RPKIsKernelPointer(table, bits) || (table & 7) != 0) return NO;
    uint64_t index = RPKPIDHash((uint32_t)wanted) & (uint32_t)mask;
    uint64_t rawLink = 0;
    if (!RPKReadU64Checked(table + index * sizeof(uint64_t), bits, &rawLink)) return NO;
    for (unsigned chain = 0; chain < 24 && rawLink; ++chain) {
        uint64_t link = RPKPointerForAccess(rawLink, bits);
        if (!RPKIsKernelPointer(link, bits) || (link & 7) != 0 || link < 0xa0) return NO;
        uint64_t candidate = link - 0xa0;
        if (!RPKIsKernelRange(candidate, 0x68, bits) || (candidate & 7) != 0) return NO;
        uint32_t pid = UINT32_MAX;
        if (!RPKReadU32Checked(candidate + 0x60, bits, &pid)) return NO;
        if (pid == (uint32_t)wanted) {
            *procOut = candidate;
            return YES;
        }
        if (!RPKReadU64Checked(link, bits, &rawLink)) return NO;
    }
    return NO;
}

static BOOL RPKFindOwnCredential(uint64_t proc, unsigned bits,
                                 uint64_t *procROOut, uint64_t *ucredOut,
                                 uint64_t *labelOut, uint64_t *sandboxOut,
                                 uint64_t *setOut) {
    if ((proc & 7) != 0 || !RPKIsKernelRange(proc, 0x20, bits)) return NO;
    uint64_t procRO = 0;
    if (!RPKReadPointer(proc + 0x18, bits, &procRO) || (procRO & 7) != 0 ||
        !RPKIsKernelRange(procRO, 0x38, bits)) {
        return NO;
    }
    uint64_t backref = 0;
    if (!RPKReadPointer(procRO, bits, &backref) || (backref & 7) != 0 ||
        RPKCanonicalize(backref, bits) != RPKCanonicalize(proc, bits)) {
        return NO;
    }

    // iOS 27 proc_ro keeps p_ucred at +0x30. Do not scan neighboring
    // integers as pointers: doing so can panic the kernel before the real
    // credential is reached. SMR_POINTER is a volatile pointer wrapper here,
    // not the packed-array encoding used by kalloc_array_decode().
    uint64_t raw = 0;
    if (!RPKReadU64Checked(procRO + 0x30, bits, &raw) || raw == 0) return NO;
    uint64_t cred = RPKPointerForAccess(raw, bits);
    if (!RPKIsKernelRange(cred, 0x80, bits) || (cred & 7) != 0) return NO;

    uint32_t ownUID = (uint32_t)getuid();
    uint32_t uid = 0, ruid = 0;
    if (!RPKReadU32Checked(cred + 0x18, bits, &uid) ||
        !RPKReadU32Checked(cred + 0x1c, bits, &ruid) ||
        uid != ownUID || ruid != ownUID) {
        return NO;
    }

    uint64_t label = 0, sandbox = 0, set = 0;
    if (!RPKReadPointer(cred + 0x78, bits, &label) || (label & 7) != 0) {
        return NO;
    }
    if (!RPKReadPointer(label + 0x10, bits, &sandbox) || (sandbox & 7) != 0) {
        return NO;
    }
    if (!RPKReadPointer(sandbox + 0x10, bits, &set) || (set & 7) != 0 ||
        !RPKIsKernelRange(set, 9 * sizeof(uint64_t), bits)) {
        return NO;
    }
    if (procROOut) *procROOut = procRO;
    if (ucredOut) *ucredOut = cred;
    if (labelOut) *labelOut = label;
    if (sandboxOut) *sandboxOut = sandbox;
    if (setOut) *setOut = set;
    return YES;
}

static BOOL RPKFindSandboxRecord(uint64_t set, unsigned bits, const char *path,
                                 uint64_t *recordOut) {
    const uint64_t wanted = strlen(path);
    if (wanted == 0 || wanted >= PATH_MAX ||
        !RPKIsKernelRange(set, 9 * sizeof(uint64_t), bits)) return NO;
    for (unsigned bucket = 0; bucket < 9; ++bucket) {
        uint64_t rawNode = 0;
        if (!RPKReadU64Checked(set + bucket * sizeof(uint64_t), bits, &rawNode)) return NO;
        uint64_t node = RPKPointerForAccess(rawNode, bits);
        for (unsigned n = 0; node && n < 4096; ++n) {
            if (!RPKIsKernelRange(node, 0x10, bits) || (node & 7) != 0) break;
            uint64_t rawRecord = 0;
            if (!RPKReadU64Checked(node + 8, bits, &rawRecord)) return NO;
            uint64_t record = RPKPointerForAccess(rawRecord, bits);
            for (unsigned e = 0; record && e < 4096; ++e) {
                if (!RPKIsKernelRange(record, 0x50, bits) || (record & 7) != 0) break;
                uint8_t type = 0xff;
                uint64_t rawPath = 0, length = 0;
                if (!RPKReadRawChecked(record + 0x36, &type, sizeof(type), bits) ||
                    !RPKReadU64Checked(record + 0x40, bits, &rawPath) ||
                    !RPKReadU64Checked(record + 0x48, bits, &length)) return NO;
                if (type == 0 && length == wanted) {
                    uint64_t pathAddress = RPKPointerForAccess(rawPath, bits);
                    char stored[PATH_MAX] = {0};
                    if (RPKReadRawChecked(pathAddress, stored, (size_t)wanted, bits) &&
                        memcmp(stored, path, (size_t)wanted) == 0) {
                        *recordOut = record;
                        return YES;
                    }
                }
                uint64_t rawNext = 0;
                if (!RPKReadU64Checked(record, bits, &rawNext)) return NO;
                record = RPKPointerForAccess(rawNext, bits);
            }
            uint64_t rawNextNode = 0;
            if (!RPKReadU64Checked(node, bits, &rawNextNode)) return NO;
            node = RPKPointerForAccess(rawNextNode, bits);
        }
    }
    return NO;
}

static void *RPKSandboxSymbol(const char *name) {
    void *symbol = dlsym(RTLD_DEFAULT, name);
    if (symbol) return symbol;
    static void *handle = NULL;
    if (!handle) {
        handle = dlopen("/usr/lib/system/libsystem_sandbox.dylib", RTLD_NOW | RTLD_LOCAL);
        if (!handle) handle = dlopen("/usr/lib/libsandbox.1.dylib", RTLD_NOW | RTLD_LOCAL);
    }
    return handle ? dlsym(handle, name) : NULL;
}

static void RPKStandardPath(NSString *input, char *out, size_t outSize) {
    const char *raw = input.fileSystemRepresentation;
    char resolved[PATH_MAX];
    const char *use = realpath(raw, resolved) ? resolved : raw;
    if (!use) use = "";
    snprintf(out, outSize, "%s", use);
    size_t length = strlen(out);
    while (length > 1 && out[length - 1] == '/') out[--length] = '\0';
}

static BOOL RPKClearSandboxRecordLength(uint64_t record, unsigned bits, NSString **error) {
    if (!RPKIsKernelRange(record, 0x50, bits) || (record & 7) != 0) {
        return RPKFailMessage(error, @"некорректный адрес sandbox-записи");
    }
    const uint64_t zero = 0;
    for (int attempt = 0; attempt < 6; ++attempt) {
        if (RPKWriteRawChecked(record + 0x48, &zero, sizeof(zero), bits)) {
            uint64_t check = UINT64_MAX;
            if (RPKReadU64Checked(record + 0x48, bits, &check) && check == 0) return YES;
        }
        usleep(150 * 1000);
    }
    return RPKFailMessage(error, @"не удалось обнулить длину sandbox-записи");
}

static BOOL RPKFSNodeForDescriptor(int fd, const struct stat *expected,
                                   uint64_t *fsnodeOut, NSString **error) {
    if (!RPKIsKernelRange(gRPKProc, 0x100, gRPKVABits)) {
        return RPKFailMessage(error, @"некорректный адрес proc для смены прав");
    }
    uint32_t count = 0;
    if (!RPKReadU32Checked(gRPKProc + 0xe4, gRPKVABits, &count) ||
        (int32_t)count <= fd || count > 0x400000) {
        return RPKFailMessage(error, @"таблица fd процесса недоступна для смены прав");
    }
    uint64_t rawTable = 0, rawFile = 0, rawGlob = 0, rawVnode = 0, rawFS = 0;
    if (!RPKReadU64Checked(gRPKProc + 0xf8, gRPKVABits, &rawTable)) {
        return RPKFailMessage(error, @"fd_ofiles не прочитан");
    }
    uint64_t table = RPKPointerForAccess(rawTable, gRPKVABits);
    if (!RPKIsKernelRange(table, sizeof(uint64_t), gRPKVABits) || (table & 7) != 0) {
        return RPKFailMessage(error, @"fd_ofiles не указатель ядра");
    }
    if (!RPKReadU64Checked(table + (uint64_t)fd * sizeof(uint64_t), gRPKVABits, &rawFile)) {
        return RPKFailMessage(error, @"fileproc не прочитан");
    }
    uint64_t fileproc = RPKPointerForAccess(rawFile, gRPKVABits);
    if (!RPKIsKernelRange(fileproc, 0x18, gRPKVABits) || (fileproc & 7) != 0) {
        return RPKFailMessage(error, @"fileproc не указатель ядра");
    }
    if (!RPKReadU64Checked(fileproc + 0x10, gRPKVABits, &rawGlob)) {
        return RPKFailMessage(error, @"fp_glob не прочитан");
    }
    uint64_t glob = RPKPointerForAccess(rawGlob, gRPKVABits);
    if (!RPKIsKernelRange(glob, 0x40, gRPKVABits) || (glob & 7) != 0) {
        return RPKFailMessage(error, @"fp_glob не указатель ядра");
    }
    if (!RPKReadU64Checked(glob + 0x38, gRPKVABits, &rawVnode)) {
        return RPKFailMessage(error, @"vnode не прочитан");
    }
    uint64_t vnode = RPKPointerForAccess(rawVnode, gRPKVABits);
    if (!RPKIsKernelRange(vnode, 0xe8, gRPKVABits) || (vnode & 7) != 0) {
        return RPKFailMessage(error, @"vnode не указатель ядра");
    }
    if (!RPKReadU64Checked(vnode + 0xe0, gRPKVABits, &rawFS)) {
        return RPKFailMessage(error, @"APFS fsnode не прочитан");
    }
    uint64_t fsnode = RPKPointerForAccess(rawFS, gRPKVABits);
    if (!RPKIsKernelRange(fsnode, 0x90, gRPKVABits) || (fsnode & 7) != 0) {
        return RPKFailMessage(error, @"APFS fsnode не указатель ядра");
    }
    uint64_t ino = 0, owner = 0;
    uint16_t mode = 0;
    if (!RPKReadU64Checked(fsnode + 0x08, gRPKVABits, &ino) ||
        !RPKReadU64Checked(fsnode + 0x80, gRPKVABits, &owner) ||
        !RPKReadU16Checked(fsnode + 0x88, gRPKVABits, &mode)) {
        return RPKFailMessage(error, @"APFS fsnode не читается");
    }
    uint32_t uid = (uint32_t)owner;
    uint32_t gid = (uint32_t)(owner >> 32);
    if (ino != (uint64_t)expected->st_ino || uid != (uint32_t)expected->st_uid ||
        gid != (uint32_t)expected->st_gid || mode != (uint16_t)expected->st_mode) {
        return RPKFailMessage(error, [NSString stringWithFormat:
            @"раскладка APFS fsnode не подтверждена (ino %llu/%llu uid %u/%u gid %u/%u mode %o/%o)",
            (unsigned long long)ino, (unsigned long long)expected->st_ino,
            uid, (unsigned)expected->st_uid, gid, (unsigned)expected->st_gid,
            (unsigned)mode, (unsigned)(expected->st_mode & 0xffff)]);
    }
    *fsnodeOut = fsnode;
    return YES;
}

static int RPKOpenPathForFSNode(NSString *path, struct stat *st,
                                uint64_t *fsnode, NSString **error) {
    const char *fsPath = path.fileSystemRepresentation;
    if (lstat(fsPath, st) != 0) {
        RPKFailMessage(error, [NSString stringWithFormat:@"lstat %@: %s", path, strerror(errno)]);
        return -1;
    }
    if (S_ISLNK(st->st_mode)) return -2;
    int flags = O_RDONLY | O_NOFOLLOW;
    if (S_ISDIR(st->st_mode)) flags |= O_DIRECTORY;
    int fd = open(fsPath, flags);
    if (fd < 0) {
        RPKFailMessage(error, [NSString stringWithFormat:@"open %@: %s", path, strerror(errno)]);
        return -1;
    }
    if (!RPKFSNodeForDescriptor(fd, st, fsnode, error)) {
        close(fd);
        return -1;
    }
    return fd;
}

static BOOL RPKSetFSNodeMode(NSString *path, uint16_t newMode, NSString **error) {
    struct stat before;
    uint64_t fsnode = 0;
    int fd = RPKOpenPathForFSNode(path, &before, &fsnode, error);
    if (fd == -2) return RPKFailMessage(error, [NSString stringWithFormat:@"%@ — символическая ссылка", path]);
    if (fd < 0) return NO;
    close(fd);
    uint16_t mode = newMode;
    if (!RPKWriteRawChecked(fsnode + 0x88, &mode, sizeof(mode), gRPKVABits)) {
        return RPKFailMessage(error, [NSString stringWithFormat:@"kwrite(mode %@): %@", path, krw_last_error()]);
    }
    struct stat after;
    if (lstat(path.fileSystemRepresentation, &after) != 0 || (uint16_t)after.st_mode != newMode) {
        return RPKFailMessage(error, [NSString stringWithFormat:@"режим %@ не изменился", path]);
    }
    return YES;
}

static void RPKSaveMode(NSString *path, uint16_t mode) {
    if (!gRPKSavedModes) gRPKSavedModes = [NSMutableDictionary dictionary];
    gRPKSavedModes[path] = @(mode);
}

static void RPKRestoreSavedModes(void) {
    if (!gRPKSavedModes) return;
    NSDictionary<NSString *, NSNumber *> *saved = [gRPKSavedModes copy];
    gRPKSavedModes = nil;
    for (NSString *path in saved) {
        uint16_t mode = (uint16_t)[saved[path] unsignedShortValue];
        RPKSetFSNodeMode(path, mode, NULL);
    }
}

static void RPKReleaseSandboxHandles(void) {
    if (gRPKHandles) {
        RPKSandboxReleaseFn releaseFn = (RPKSandboxReleaseFn)RPKSandboxSymbol("sandbox_extension_release");
        if (releaseFn) {
            for (NSNumber *number in gRPKHandles) {
                releaseFn(number.longLongValue);
            }
        }
    }
    gRPKHandles = nil;
    gRPKVarTokenHeld = NO;
}

static void RPKCleanupRootWriteState(void) {
    RPKRestoreSavedModes();
    RPKReleaseSandboxHandles();
    gRPKRootWriteActive = NO;
}

static BOOL RPKEnsureVarJB(BOOL kernelChangesAllowed, NSString **error) {
    if (!RPKRequireKernelChanges(kernelChangesAllowed, error)) return NO;
    NSString *jbPath = @"/private/var/jb";
    struct stat st;
    if (lstat(jbPath.fileSystemRepresentation, &st) == 0) {
        if (!S_ISDIR(st.st_mode)) {
            return RPKFailMessage(error, @"/var/jb существует, но это не каталог");
        }
        if (access(jbPath.fileSystemRepresentation, W_OK) == 0) return YES;
        uint16_t oldMode = (uint16_t)st.st_mode;
        uint16_t newMode = oldMode | 0002;
        if (!RPKSetFSNodeMode(jbPath, newMode, error)) return NO;
        if (access(jbPath.fileSystemRepresentation, W_OK) != 0) {
            RPKSetFSNodeMode(jbPath, oldMode, NULL);
            return RPKFailMessage(error, @"/var/jb остался недоступен для записи");
        }
        RPKSaveMode(jbPath, oldMode);
        return YES;
    }
    NSString *varPath = @"/private/var";
    struct stat varStat;
    uint64_t fsnode = 0;
    int fd = RPKOpenPathForFSNode(varPath, &varStat, &fsnode, error);
    if (fd < 0) return NO;
    close(fd);
    uint16_t oldMode = (uint16_t)varStat.st_mode;
    uint16_t newMode = oldMode | 0002;
    RPKSaveMode(varPath, oldMode);
    if (!RPKSetFSNodeMode(varPath, newMode, error)) return NO;
    int rc = mkdir(jbPath.fileSystemRepresentation, 0755);
    int mkErrno = errno;
    BOOL restored = RPKSetFSNodeMode(varPath, oldMode, NULL);
    if (restored && gRPKSavedModes) {
        [gRPKSavedModes removeObjectForKey:varPath];
    }
    if (rc != 0) {
        return RPKFailMessage(error, [NSString stringWithFormat:@"mkdir /var/jb: %s", strerror(mkErrno)]);
    }
    if (!restored) {
        return RPKFailMessage(error, @"не удалось вернуть исходный режим /private/var");
    }
    return YES;
}

BOOL RPKBeginRootFileWrite(NSString * _Nullable * _Nullable errorMessage) {
    return RPKBeginRootFileWriteAuthorized(NO, errorMessage);
}

BOOL RPKBeginRootFileWriteAuthorized(BOOL kernelChangesAllowed,
                                     NSString * _Nullable * _Nullable errorMessage) {
    if (!RPKRequireKernelChanges(kernelChangesAllowed, errorMessage)) return NO;
    NSString *error = nil;
    if (gRPKRootWriteActive) return YES;
    gRPKInfo = @"";
    if (!krw_is_ready()) {
        return RPKFailMessage(errorMessage, @"сессия Terminus не активна");
    }
    KRWInfo kernelInfo = krw_info();
    if (kernelInfo.kernelBase == 0) {
        return RPKFailMessage(errorMessage, @"неизвестен адрес ядра");
    }
    unsigned bits = (kernelInfo.kernelBase >> 40) == 0xffffff ? 39 : 42;
    uint64_t selfProc = 0;
    if (!RPKResolveProc(getpid(), bits, &selfProc)) {
        return RPKFailMessage(errorMessage, @"не найден proc текущего процесса по PID-hash");
    }
    gRPKProc = selfProc;
    gRPKVABits = bits;
    if (gRPKVarTokenHeld) {
        if (!RPKEnsureVarJB(kernelChangesAllowed, &error)) {
            RPKRestoreSavedModes();
            gRPKProc = 0;
            return RPKFailMessage(errorMessage, error ?: @"не удалось подготовить /var/jb");
        }
        gRPKRootWriteActive = YES;
        gRPKInfo = [NSString stringWithFormat:@"proc=0x%llx (sandbox-токены уже удерживаются)",
                    (unsigned long long)selfProc];
        return YES;
    }
    uint64_t procRO = 0, ucred = 0, label = 0, sandbox = 0, set = 0;
    if (!RPKFindOwnCredential(selfProc, bits, &procRO, &ucred, &label, &sandbox, &set)) {
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, @"не удалось подтвердить ucred/метку sandbox текущего процесса");
    }
    RPKSandboxIssueFn issueFn = (RPKSandboxIssueFn)RPKSandboxSymbol("sandbox_extension_issue_file");
    RPKSandboxConsumeFn consumeFn = (RPKSandboxConsumeFn)RPKSandboxSymbol("sandbox_extension_consume");
    RPKSandboxReleaseFn releaseFn = (RPKSandboxReleaseFn)RPKSandboxSymbol("sandbox_extension_release");
    if (!issueFn || !consumeFn || !releaseFn) {
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, @"символы sandbox_extension_* недоступны в процессе");
    }
    char ownPath[PATH_MAX] = {0};
    RPKStandardPath(NSTemporaryDirectory(), ownPath, sizeof(ownPath));
    if (ownPath[0] != '/') {
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, @"некорректный путь каталога приложения");
    }
    errno = 0;
    char *ownToken = issueFn("com.apple.app-sandbox.read-write", ownPath, 0);
    if (!ownToken) {
        int issueErrno = errno;
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, [NSString stringWithFormat:
            @"sandbox_extension_issue_file не выдал токен (errno %d)", issueErrno]);
    }
    errno = 0;
    int64_t ownHandle = consumeFn(ownToken);
    int consumeErrno = errno;
    free(ownToken);
    if (ownHandle < 0) {
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, [NSString stringWithFormat:
            @"sandbox_extension_consume не принял токен (errno %d)", consumeErrno]);
    }
    uint64_t record = 0;
    if (!RPKFindSandboxRecord(set, bits, ownPath, &record)) {
        releaseFn(ownHandle);
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, @"своё sandbox-расширение не найдено в kernel-таблице");
    }
    if (!RPKClearSandboxRecordLength(record, bits, &error)) {
        releaseFn(ownHandle);
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, error ?: @"не удалось открыть sandbox");
    }
    gRPKHandles = [NSMutableArray array];
    NSString *varPath = @"/private/var";
    BOOL varGranted = NO;
    for (NSString *grantPath in @[@"/", @"/private/var"]) {
        errno = 0;
        char *grantToken = issueFn("com.apple.app-sandbox.read-write", grantPath.fileSystemRepresentation, 0);
        if (!grantToken) continue;
        errno = 0;
        int64_t handle = consumeFn(grantToken);
        free(grantToken);
        if (handle >= 0) {
            [gRPKHandles addObject:@(handle)];
            if ([grantPath isEqualToString:varPath]) varGranted = YES;
        }
    }
    releaseFn(ownHandle);
    if (!varGranted) {
        RPKCleanupRootWriteState();
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, @"токен sandbox для /private/var не получен");
    }
    int probe = open("/private/var/mobile/.recplay_sbx_probe", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (probe < 0) {
        int probeErrno = errno;
        RPKCleanupRootWriteState();
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, [NSString stringWithFormat:
            @"sandbox не открылся для записи в /var (errno %d: %s)", probeErrno, strerror(probeErrno)]);
    }
    close(probe);
    unlink("/private/var/mobile/.recplay_sbx_probe");
    if (!RPKEnsureVarJB(kernelChangesAllowed, &error)) {
        RPKCleanupRootWriteState();
        gRPKProc = 0;
        return RPKFailMessage(errorMessage, error ?: @"не удалось подготовить /var/jb");
    }
    gRPKVarTokenHeld = YES;
    gRPKRootWriteActive = YES;
    gRPKInfo = [NSString stringWithFormat:
        @"proc=0x%llx proc_ro=0x%llx ucred=0x%llx label=0x%llx sandbox=0x%llx set=0x%llx record=0x%llx handles=%lu",
        (unsigned long long)selfProc, (unsigned long long)procRO,
        (unsigned long long)ucred, (unsigned long long)label,
        (unsigned long long)sandbox, (unsigned long long)set,
        (unsigned long long)record, (unsigned long)gRPKHandles.count];
    return YES;
}

void RPKEndRootFileWrite(void) {
    if (!gRPKRootWriteActive && !gRPKSavedModes) return;
    // Токены /private/var остаются потреблёнными до конца жизни процесса:
    // они нужны для регистрации Sileo в LaunchServices после установки.
    RPKRestoreSavedModes();
    gRPKRootWriteActive = NO;
    gRPKProc = 0;
    gRPKInfo = @"";
}

NSString *RPKRootFileWriteInfo(void) {
    return gRPKInfo ?: @"";
}

BOOL RPKSetFileOwner(NSString *path, uint32_t uid, uint32_t gid,
                     NSString * _Nullable * _Nullable errorMessage) {
    return RPKSetFileOwnerAuthorized(path, uid, gid, NO, errorMessage);
}

BOOL RPKSetFileOwnerAuthorized(NSString *path, uint32_t uid, uint32_t gid,
                               BOOL kernelChangesAllowed,
                               NSString * _Nullable * _Nullable errorMessage) {
    if (!RPKRequireKernelChanges(kernelChangesAllowed, errorMessage)) return NO;
    if (!gRPKProc) {
        return RPKFailMessage(errorMessage, @"доступ к /var/jb не открыт");
    }
    struct stat before;
    uint64_t fsnode = 0;
    int fd = RPKOpenPathForFSNode(path, &before, &fsnode, errorMessage);
    if (fd == -2) return YES;
    if (fd < 0) return NO;
    close(fd);
    uint64_t owner = (uint64_t)uid | ((uint64_t)gid << 32);
    if (!RPKWriteRawChecked(fsnode + 0x80, &owner, sizeof(owner), gRPKVABits)) {
        return RPKFailMessage(errorMessage, [NSString stringWithFormat:
            @"kwrite(owner %@): %@", path, krw_last_error()]);
    }
    struct stat after;
    if (lstat(path.fileSystemRepresentation, &after) != 0 ||
        after.st_uid != (uid_t)uid || after.st_gid != (gid_t)gid) {
        return RPKFailMessage(errorMessage, [NSString stringWithFormat:
            @"владелец %@ не изменился", path]);
    }
    return YES;
}
