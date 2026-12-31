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
