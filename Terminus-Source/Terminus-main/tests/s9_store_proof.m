// Checks the S9 write plan and runs its store proof against a simulated
// HOST_VM_INFO64 cache. No kernel or ANE hardware is accessed by this test.
#define host_statistics64 fake_host_statistics64
#import "krw.m"
#import "target.m"

int krw_kernel_layout_validate(const KRWKernelLayout *layout,
                               char *reason,
                               size_t reasonSize) {
    return 0;
}

@implementation KRWTransport // Never loads a model in this test.
@end

static uint8_t gCache[0x1a0];
static BOOL gLands;
static int gRefreshes;
static int gStores;
static const uint64_t kRelay = 0xfffffff00b842030ULL;

static void Refresh(void) {
    for (size_t index = 0; index < sizeof(gCache); index += 8) {
        uint64_t value = 0x1000 + index;
        memcpy(gCache + index, &value, sizeof(value));
    }
}

kern_return_t fake_host_statistics64(host_t host,
                                     host_flavor_t flavor,
                                     host_info64_t output,
                                     mach_msg_type_number_t *count) {
    if (*count != 0x68) return KERN_FAILURE;
    memcpy(output, gCache, sizeof(gCache));
    *count = 0x68;
    return KERN_SUCCESS;
}

@implementation KRWContext (S9StoreProofTest)
- (void)useTarget:(const KRWTarget *)target slide:(uint64_t)slide {
    _target = *target;
    self.slide = slide;
    self.ready = YES;
}
@end

@interface FakeS9 : KRWContext { @public BOOL outside; } @end
@implementation FakeS9
- (void)emit:(NSString *)line {}
- (BOOL)zero64AtAddress:(uint64_t)address error:(NSError **)error {
    abort(); // The maximum-store proof must not depend on the zero graph.
}
- (BOOL)write64MaxAtAddress:(uint64_t)address
                      value:(uint64_t)value
                      error:(NSError **)error {
    gStores++;
    if (address < kRelay || address + 8 > kRelay + sizeof(gCache)) {
        outside = YES;
        return YES;
    }
    if (gLands) memcpy(gCache + (address - kRelay), &value, sizeof(value));
    if (gRefreshes > 0) {
        --gRefreshes;
        Refresh();
    }
    return YES;
}
@end

static KRWTarget Plan(uint32_t subtype, BOOL redirect) {
    KRWKernelLayout layout = {0};
    layout.aneGeneration = subtype <= 6
        ? KRWANEGenerationH11 : KRWANEGenerationH16;
    layout.staticKernelBase = 0xfffffff007004000ULL;
    layout.readPostObjectLinkOffset = redirect ? 0x2710 : 0;
    layout.readSinkLowPlane = redirect ? 237 : 235;
    layout.readSinkHighPlane = redirect ? 238 : 236;
    layout.writeLowPlane = redirect ? 93 : 91;
    layout.writeHighPlane = redirect ? 94 : 92;
    layout.hostVMInfo64DataBase = kRelay;
    layout.hostVMInfo64Size = sizeof(gCache);
    KRWTarget target = {0};
    NSString *reason = nil;
    if (!KRWTargetConfigure(&layout, subtype, &target, &reason)) {
        fprintf(stderr, "no plan: %s\n", reason.UTF8String);
        exit(1);
    }
    return target;
}

static int Say(BOOL ok, const char *name) {
    printf("%s %s\n", ok ? "ok  " : "FAIL", name);
    return !ok;
}

static int Check(const char *name,
                 BOOL lands,
                 int refreshes,
                 BOOL expected,
                 int stores) {
    KRWTarget target = Plan(9, NO);
    gLands = lands;
    gRefreshes = refreshes;
    gStores = 0;
    Refresh();
    FakeS9 *context = [FakeS9 new];
    [context useTarget:&target slide:0];
    NSError *error = nil;
    BOOL ok = [context proveS9StoreWithError:&error];
    return Say(ok == expected && gStores == stores && !context->outside &&
               (expected || error != nil), name);
}

static BOOL Proves(KRWTarget target) {
    FakeS9 *context = [FakeS9 new];
    [context useTarget:&target slide:0];
    return [context needsS9StoreProof];
}

int main(void) {
    @autoreleasepool {
        KRWTarget redirect = Plan(9, YES);
        KRWTarget legacy = Plan(9, NO);
        KRWTarget subtype10 = Plan(10, NO);
        int bad = 0;
        bad += Say(legacy.zeroMapCount == 2 && legacy.transientZeroWrite &&
                   legacy.exactCallerProcedureLowPlane == 163 &&
                   !strcmp(legacy.zeroTemplate, "zero_h18_template") &&
                   !strcmp(legacy.readTemplate, "read_s9_template") &&
                   legacy.writeLowPlane == 91,
                   "legacy S9 uses two-map zero with its own planes");
        bad += Say(redirect.zeroMapCount == 2 && redirect.transientZeroWrite &&
                   redirect.exactCallerProcedureLowPlane == 163 &&
                   !strcmp(redirect.zeroTemplate, "zero_h18_template") &&
                   redirect.writeLowPlane == 93,
                   "redirect S9 keeps the two-map plan");
        bad += Say(subtype10.zeroMapCount == 1 &&
                   !subtype10.transientZeroWrite &&
                   !strcmp(subtype10.zeroTemplate, "zero_template"),
                   "subtype 10 legacy plan is unchanged");
        bad += Say(Proves(legacy) && !Proves(redirect) && !Proves(subtype10),
                   "only legacy S9 requires the store proof");
        bad += Check("the store lands", YES, 0, YES, 1);
        bad += Check("one store is lost to a cache refresh", YES, 1, YES, 2);
        bad += Check("the store never lands: stop before the zero graph",
                     NO, 0, NO, 4);
        if (bad == 0) puts("S9 STORE PROOF PASS");
        return bad;
    }
}
