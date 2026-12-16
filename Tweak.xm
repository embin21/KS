#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>
#import <math.h>
#import "dobby.h"

// ============================================================================
// 1. CÔNG TẮC AN TOÀN (BẬT DẦN TỪNG MỤC KHI TEST TRONG TRẬN)
// ============================================================================
#define UH_HOOK_CVM_UPDATE        0   // 0x6BA05A4 CharacterViewModel.Update
#define UH_HOOK_PLAYERS_CTOR      0   // 0x6AE7070 PlayersView..ctor
#define UH_HOOK_CAM_CTOR          0   // 0x7154398 RenderCameraView..ctor
#define UH_ENABLE_ESP_DRAW        0   // Đổi sang 1 khi muốn bật khung vẽ ESP trên overlay

#define UH_ENABLE_RAM_WRITES      0
#define UH_ENABLE_COMPANION_LOADER 1

// ============================================================================
// 2. RVA & OFFSET TỪ DỮ LIỆU URBAN HEAT
// ============================================================================
#define UH_RVA_CVM_UPDATE         0x6BA05A4ULL
#define UH_RVA_PLAYERS_CTOR       0x6AE7070ULL
#define UH_RVA_CAM_CTOR           0x7154398ULL

#define UH_RVA_PC_GET_COUNT       0x6B9AE98ULL
#define UH_RVA_PC_GET_CLIENT      0x6B9AEE4ULL
#define UH_RVA_PC_FIND_VM         0x6B9B008ULL
#define UH_RVA_RW_GET_INSTANCE    0x71C0D90ULL
#define UH_RVA_CAM_W2S            0x8475248ULL

#define UH_OFF_PC_MAP             0x40ULL
#define UH_OFF_PC_VIEW_MODELS     0x48ULL
#define UH_OFF_PC_INPUT_MODEL     0x58ULL
#define UH_OFF_PC_CLIENT_VM       0x68ULL

#define UH_OFF_CVM_IS_CLIENT      0xC8ULL
#define UH_OFF_CVM_IS_ALLY        0xC9ULL
#define UH_OFF_CVM_HEALTH_COMP    0x154ULL
#define UH_OFF_CVM_EYE_POS        0x1ECULL
#define UH_OFF_CVM_CENTER_POS     0x1F8ULL

#define UH_OFF_HEALTH_CURRENT     0x0ULL
#define UH_OFF_HEALTH_MAX         0x4ULL

#define UH_OFF_RW_ENTITIES        0x20ULL
#define UH_OFF_RW_CAM_POS         0x30ULL

#define UH_OFF_LIST_ITEMS         0x10ULL
#define UH_OFF_LIST_SIZE          0x18ULL
#define UH_OFF_ARRAY_FIRST_ELEM   0x20ULL

// ============================================================================
// 3. KIỂU DỮ LIỆU & TRẠNG THÁI RUNTIME
// ============================================================================
typedef struct {
    float x;
    float y;
    float z;
} UHVec3;

typedef struct {
    uintptr_t vmPtr;
    BOOL isClient;
    BOOL isAlly;
    float hp;
    float maxHp;
    UHVec3 eyePos;
    UHVec3 centerPos;
} UHCharInfo;

typedef UHVec3 (*UHWorldToScreenFn)(void *cameraObj, UHVec3 worldPos);
typedef void* (*UHGetMainCameraFn)(void);

static uintptr_t g_unityBase = 0;
static uintptr_t g_textStart = 0;
static uintptr_t g_textEnd = 0;
static NSString *g_unityImageName = @"None";

static int g_activeHookCount = 0;
static volatile uint64_t g_cvmHits = 0;
static volatile uint64_t g_playerCtorHits = 0;
static volatile uint64_t g_camCtorHits = 0;

static volatile uintptr_t g_livePlayerCol = 0;
static volatile uintptr_t g_liveClientVM = 0;

static BOOL g_loaderRan = NO;
static NSString *g_loaderStatus = @"Loader: Chờ";
static NSString *g_probeReport = @"Chưa dò RVA chuẩn";
static NSString *g_lastDiagSummary = @"Chưa đọc snapshot";

static BOOL UHPtrAligned(const void *p, size_t align) {
    if (!p || align == 0) return NO;
    uintptr_t v = (uintptr_t)p;
    if (v < 0x100000000ULL || v > 0x3FFFFFFFFFULL) return NO;
    return (v & (align - 1)) == 0;
}

static BOOL UHAddrReadable(uintptr_t addr, size_t len) {
    if (addr == 0 || len == 0) return NO;
    uintptr_t end = addr + len;
    if (end < addr) return NO;

    vm_address_t qAddr = (vm_address_t)addr;
    vm_size_t qSize = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    vm_region_basic_info_data_64_t info;
    mach_port_t objName = MACH_PORT_NULL;

    kern_return_t kr = vm_region_64(mach_task_self(), &qAddr, &qSize, VM_REGION_BASIC_INFO_COUNT_64,
                                   (vm_region_info_t)&info, &count, &objName);
    if (kr != KERN_SUCCESS) return NO;

    uintptr_t regStart = (uintptr_t)qAddr;
    uintptr_t regEnd = regStart + (uintptr_t)qSize;
    return (addr >= regStart && end <= regEnd && (info.protection & VM_PROT_READ) != 0);
}

static BOOL UHReadSafe(uintptr_t addr, void *outBuf, size_t len) {
    if (!outBuf || len == 0 || !UHAddrReadable(addr, len)) return NO;
    vm_size_t outSize = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(),
                                         (vm_address_t)addr,
                                         len,
                                         (vm_address_t)outBuf,
                                         &outSize);
    return (kr == KERN_SUCCESS && outSize == len);
}

// ============================================================================
// 4. DÒ RVA CHUẨN TRONG VÙNG __TEXT THỰC THI CỦA UNITYFRAMEWORK
// ============================================================================
static void UHDetectTextBounds(uintptr_t baseAddr) {
    g_textStart = 0;
    g_textEnd = 0;
    if (!baseAddr || !UHAddrReadable(baseAddr, sizeof(struct mach_header_64))) return;

    const struct mach_header_64 *hdr = (const struct mach_header_64 *)baseAddr;
    if (hdr->magic != MH_MAGIC_64) return;

    uint8_t *cmdPtr = (uint8_t *)(hdr + 1);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        struct load_command *lc = (struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            struct segment_command_64 *seg = (struct segment_command_64 *)cmdPtr;
            if (strcmp(seg->segname, "__TEXT") == 0) {
                g_textStart = baseAddr;
                g_textEnd = baseAddr + (uintptr_t)seg->vmsize;
                break;
            }
        }
        cmdPtr += lc->cmdsize;
    }
}

static BOOL UHIsValidExecRVA(uint64_t rva) {
    if (!g_unityBase || rva == 0 || (rva & 0x3ULL) != 0) return NO;
    uintptr_t addr = g_unityBase + (uintptr_t)rva;
    if (g_textStart > 0 && g_textEnd > g_textStart) {
        if (addr < g_textStart || (addr + 16) > g_textEnd) return NO;
    }

    vm_address_t qAddr = (vm_address_t)addr;
    vm_size_t qSize = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    vm_region_basic_info_data_64_t info;
    mach_port_t objName = MACH_PORT_NULL;

    kern_return_t kr = vm_region_64(mach_task_self(), &qAddr, &qSize, VM_REGION_BASIC_INFO_COUNT_64,
                                   (vm_region_info_t)&info, &count, &objName);
    if (kr != KERN_SUCCESS) return NO;
    if ((info.protection & (VM_PROT_READ | VM_PROT_EXECUTE)) != (VM_PROT_READ | VM_PROT_EXECUTE)) {
        return NO;
    }

    uint32_t insn = 0;
    if (!UHReadSafe(addr, &insn, sizeof(insn))) return NO;
    return (insn != 0x00000000U && insn != 0xFFFFFFFFU);
}

static void UHProbeCandidateRVAs(void) {
    if (!g_unityBase) {
        g_probeReport = @"RVA Probe: Chưa có base UnityFramework";
        return;
    }
    if (g_textEnd == 0) {
        UHDetectTextBounds(g_unityBase);
    }

       struct {
        const char *tag;
        uint64_t rva;
    } items[] = {
        { "CVM", UH_RVA_CVM_UPDATE },
        { "Ply", UH_RVA_PLAYERS_CTOR },
        { "Cam", UH_RVA_CAM_CTOR },
        { "W2S", UH_RVA_CAM_W2S },
        { "RW",  UH_RVA_RW_GET_INSTANCE }
    };

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (int i = 0; i < 5; i++) {
        BOOL ok = UHIsValidExecRVA(items[i].rva);
        [parts addObject:[NSString stringWithFormat:@"%s:%@", items[i].tag, ok ? @"OK" : @"BAD"]];
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (int i = 0; i < 5; i++) {
        BOOL ok = UHIsValidExecRVA(items[i].rva);
        [parts addObject:[NSString stringWithFormat:@"%@:%@", items[i].tag, ok ? @"OK" : @"BAD"]];
    }

    unsigned long long spanMB = (g_textEnd > g_textStart)
        ? (unsigned long long)((g_textEnd - g_textStart) / (1024ULL * 1024ULL))
        : 0ULL;
    g_probeReport = [NSString stringWithFormat:@"__TEXT ~%lluMB | %@",
                     spanMB, [parts componentsJoinedByString:@" "]];
}

// ============================================================================
// 5. ĐỌC SNAPSHOT THỰC THỂ & CHIẾU TỌA ĐỘ 3D -> 2D
// ============================================================================
static NSUInteger UHSnapshotViewModels(uintptr_t pcPtr, UHCharInfo *outArr, NSUInteger maxCount) {
    if (!outArr || maxCount == 0 || !UHPtrAligned((const void *)pcPtr, sizeof(void *))) return 0;

    uintptr_t cliPtr = 0;
    if (UHReadSafe(pcPtr + UH_OFF_PC_CLIENT_VM, &cliPtr, sizeof(cliPtr)) &&
        UHPtrAligned((const void *)cliPtr, sizeof(void *))) {
        g_liveClientVM = cliPtr;
    }

    uintptr_t listPtr = 0;
    if (!UHReadSafe(pcPtr + UH_OFF_PC_VIEW_MODELS, &listPtr, sizeof(listPtr)) ||
        !UHPtrAligned((const void *)listPtr, sizeof(void *))) {
        return 0;
    }

    uintptr_t itemsPtr = 0;
    int32_t listSize = 0;
    if (!UHReadSafe(listPtr + UH_OFF_LIST_ITEMS, &itemsPtr, sizeof(itemsPtr)) ||
        !UHReadSafe(listPtr + UH_OFF_LIST_SIZE, &listSize, sizeof(listSize))) {
        return 0;
    }

    if (!UHPtrAligned((const void *)itemsPtr, sizeof(void *)) || listSize <= 0 || listSize > 128) {
        return 0;
    }

    uintptr_t firstElem = itemsPtr + UH_OFF_ARRAY_FIRST_ELEM;
    NSUInteger toRead = MIN((NSUInteger)listSize, maxCount);
    if (!UHAddrReadable(firstElem, toRead * sizeof(uintptr_t))) return 0;

    NSUInteger found = 0;
    for (NSUInteger i = 0; i < toRead; i++) {
        uintptr_t vm = 0;
        if (!UHReadSafe(firstElem + i * sizeof(uintptr_t), &vm, sizeof(vm)) ||
            !UHPtrAligned((const void *)vm, sizeof(void *))) {
            continue;
        }

        uint8_t isCli = 0;
        uint8_t isAlly = 0;
        float hp = 0.0f;
        float maxHp = 0.0f;
        UHVec3 eye = {0};
        UHVec3 center = {0};

        UHReadSafe(vm + UH_OFF_CVM_IS_CLIENT, &isCli, sizeof(isCli));
        UHReadSafe(vm + UH_OFF_CVM_IS_ALLY, &isAlly, sizeof(isAlly));
        UHReadSafe(vm + UH_OFF_CVM_HEALTH_COMP + UH_OFF_HEALTH_CURRENT, &hp, sizeof(hp));
        UHReadSafe(vm + UH_OFF_CVM_HEALTH_COMP + UH_OFF_HEALTH_MAX, &maxHp, sizeof(maxHp));
        UHReadSafe(vm + UH_OFF_CVM_EYE_POS, &eye, sizeof(eye));
        UHReadSafe(vm + UH_OFF_CVM_CENTER_POS, &center, sizeof(center));

        UHCharInfo info;
        info.vmPtr = vm;
        info.isClient = (isCli != 0);
        info.isAlly = (isAlly != 0);
        info.hp = isfinite(hp) ? hp : 0.0f;
        info.maxHp = isfinite(maxHp) ? maxHp : 0.0f;
        info.eyePos = eye;
        info.centerPos = center;
        outArr[found++] = info;
    }
    return found;
}

static void UHRefreshEntityDiagnostics(void) {
    UHProbeCandidateRVAs();
    uintptr_t pc = g_livePlayerCol;
    if (!UHPtrAligned((const void *)pc, sizeof(void *))) {
        g_lastDiagSummary = @"Chưa bắt được PlayerCollectionModel sống";
        return;
    }

    UHCharInfo list[8];
    memset(list, 0, sizeof(list));
    NSUInteger n = UHSnapshotViewModels(pc, list, 8);
    g_lastDiagSummary = [NSString stringWithFormat:
                         @"PC: 0x%llx | CVM: %lu | CliVM: 0x%llx",
                         (unsigned long long)pc,
                         (unsigned long)n,
                         (unsigned long long)g_liveClientVM];
}

// ============================================================================
// 6. LOADER DYLIB PHỤ TRỢ AN TOÀN
// ============================================================================
static BOOL UHIsAlreadyLoadedPath(const char *candidatePath) {
    if (!candidatePath || candidatePath[0] == '\0') return NO;
    const char *baseName = strrchr(candidatePath, '/');
    baseName = baseName ? (baseName + 1) : candidatePath;

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *loaded = _dyld_get_image_name(i);
        if (!loaded) continue;
        if (strcmp(loaded, candidatePath) == 0) return YES;
        const char *loadedBase = strrchr(loaded, '/');
        loadedBase = loadedBase ? (loadedBase + 1) : loaded;
        if (strcasecmp(loadedBase, baseName) == 0) return YES;
    }
    return NO;
}

static void UHRunTweakLoader(void) {
#if !UH_ENABLE_COMPANION_LOADER
    g_loaderStatus = @"Loader: Tắt";
    return;
#else
    if (g_loaderRan) return;
    g_loaderRan = YES;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    NSString *frameworksPath = [[NSBundle mainBundle] privateFrameworksPath];

    NSString *ksDir = nil;
    uint32_t imgCount = _dyld_image_count();
    for (uint32_t i = 0; i < imgCount; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (nm && strcasestr(nm, "KS.dylib") != NULL) {
            NSString *full = [NSString stringWithUTF8String:nm];
            ksDir = [full stringByDeletingLastPathComponent];
            break;
        }
    }

    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    if (ksDir.length > 0) [dirs addObject:ksDir];
    if (bundlePath.length > 0) [dirs addObject:bundlePath];
    if (frameworksPath.length > 0) [dirs addObject:frameworksPath];

    NSArray<NSString *> *names = @[
        @"libdobby.dylib",
        @"ellekit.dylib",
        @"CydiaSubstrate.dylib",
        @"Substitute.dylib",
        @"KSAddon.dylib"
    ];

    int loadedNow = 0;
    NSMutableArray<NSString *> *loadedList = [NSMutableArray array];
    for (NSString *dir in dirs) {
        for (NSString *n in names) {
            NSString *fullPath = [dir stringByAppendingPathComponent:n];
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:fullPath isDirectory:&isDir] || isDir) continue;
            const char *cPath = [fullPath fileSystemRepresentation];
            if (!cPath || UHIsAlreadyLoadedPath(cPath)) continue;
            if (dlopen(cPath, RTLD_NOW | RTLD_GLOBAL) != NULL) {
                loadedNow++;
                [loadedList addObject:n];
            }
        }
    }

    if (loadedNow > 0) {
        g_loaderStatus = [NSString stringWithFormat:@"Loader: +%d (%@)",
                          loadedNow, [loadedList componentsJoinedByString:@","]];
    } else {
        g_loaderStatus = [NSString stringWithFormat:@"Loader: OK (Imgs:%u)", _dyld_image_count()];
    }
#endif
}

// ============================================================================
// 7. HOOK CÓ KIỂM SOÁT
// ============================================================================
static void (*orig_CVM_Update)(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCol) = NULL;
static void hooked_CVM_Update(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCol) {
    g_cvmHits++;
    if (UHPtrAligned(playerCol, sizeof(void *))) {
        g_livePlayerCol = (uintptr_t)playerCol;
    }
    if (orig_CVM_Update) orig_CVM_Update(self, gameState, entity, rawInputRef, playerCol);
}

static void (*orig_Players_Ctor)(void *a0, void *a1, void *a2, void *a3, void *a4) = NULL;
static void hooked_Players_Ctor(void *a0, void *a1, void *a2, void *a3, void *a4) {
    g_playerCtorHits++;
    void *cands[] = { a1, a2, a3, a4 };
    for (int i = 0; i < 4; i++) {
        if (UHPtrAligned(cands[i], sizeof(void *))) {
            g_livePlayerCol = (uintptr_t)cands[i];
            break;
        }
    }
    if (orig_Players_Ctor) orig_Players_Ctor(a0, a1, a2, a3, a4);
}

static void (*orig_Cam_Ctor)(void *a0, void *a1, void *a2, void *a3, void *a4) = NULL;
static void hooked_Cam_Ctor(void *a0, void *a1, void *a2, void *a3, void *a4) {
    g_camCtorHits++;
    if (orig_Cam_Ctor) orig_Cam_Ctor(a0, a1, a2, a3, a4);
}

static void UHInstallHookIfValid(BOOL enabled, uint64_t rva, void *hookFn, void **origOut) {
    if (!enabled || !g_unityBase || !rva || !hookFn) return;
    if (!UHIsValidExecRVA(rva)) return;
    void *origTmp = NULL;
    int st = DobbyHook((void *)(g_unityBase + (uintptr_t)rva), hookFn, &origTmp);
    if (st == 0 && origTmp != NULL) {
        if (origOut) *origOut = origTmp;
        g_activeHookCount++;
    } else if (origOut) {
        *origOut = NULL;
    }
}

static void UHInstallConfiguredHooks(uintptr_t base, const char *path) {
    if (!base || g_unityBase != 0) return;
    g_unityBase = base;
    UHDetectTextBounds(base);
    UHProbeCandidateRVAs();

    if (path) {
        const char *slash = strrchr(path, '/');
        NSString *nm = [NSString stringWithUTF8String:(slash ? slash + 1 : path)];
        if (nm.length > 0) g_unityImageName = nm;
    }

    UHInstallHookIfValid(UH_HOOK_CVM_UPDATE, UH_RVA_CVM_UPDATE, (void *)&hooked_CVM_Update, (void **)&orig_CVM_Update);
    UHInstallHookIfValid(UH_HOOK_PLAYERS_CTOR, UH_RVA_PLAYERS_CTOR, (void *)&hooked_Players_Ctor, (void **)&orig_Players_Ctor);
    UHInstallHookIfValid(UH_HOOK_CAM_CTOR, UH_RVA_CAM_CTOR, (void *)&hooked_Cam_Ctor, (void **)&orig_Cam_Ctor);
}

static void UHOnDyldImage(const struct mach_header *mh, intptr_t slide) {
    (void)slide;
    if (!mh || g_unityBase != 0) return;
    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt; i++) {
        if (_dyld_get_image_header(i) == mh) {
            const char *nm = _dyld_get_image_name(i);
            if (nm && strcasestr(nm, "UnityFramework") != NULL) {
                UHInstallConfiguredHooks((uintptr_t)mh, nm);
                return;
            }
        }
    }
}

// ============================================================================
// 8. GIAO DIỆN NỔI XUYÊN CHẠM & KHUNG VẼ ESP
// ============================================================================
@interface UHPassThroughWindow : UIWindow @end
@implementation UHPassThroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}
@end

@interface UHRootVC : UIViewController @end
@implementation UHRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
@end

@interface UHMenuController : NSObject
@property (nonatomic, strong) UHPassThroughWindow *win;
@property (nonatomic, strong) UIView *espCanvas;
@property (nonatomic, strong) UIButton *toggleBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UITextView *infoView;
@property (nonatomic, strong) NSTimer *espTimer;
@property (nonatomic, assign) BOOL espEnabled;
+ (instancetype)shared;
- (void)installIfNeeded;
- (void)togglePanel;
- (void)toggleESP;
- (void)refreshInfo;
- (void)redrawESP;
- (void)handlePan:(UIPanGestureRecognizer *)pan;
@end

@implementation UHMenuController

+ (instancetype)shared {
    static UHMenuController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[UHMenuController alloc] init];
    });
    return inst;
}

- (CGRect)landscapeBounds {
    CGRect b = [UIScreen mainScreen].bounds;
    CGFloat w = MAX(b.size.width, b.size.height);
    CGFloat h = MIN(b.size.width, b.size.height);
    return CGRectMake(0, 0, w, h);
}

- (UIWindowScene *)activeScene {
    if (@available(iOS 13.0, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if ([sc isKindOfClass:[UIWindowScene class]] &&
                sc.activationState == UISceneActivationStateForegroundActive) {
                return (UIWindowScene *)sc;
            }
        }
    }
    return nil;
}

- (void)installIfNeeded {
    if (self.win) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;

    self.espEnabled = (UH_ENABLE_ESP_DRAW != 0);
    CGRect bounds = [self landscapeBounds];
    UIWindowScene *scene = [self activeScene];
    self.win = scene ? [[UHPassThroughWindow alloc] initWithWindowScene:scene]
                     : [[UHPassThroughWindow alloc] initWithFrame:bounds];

    self.win.frame = bounds;
    self.win.windowLevel = UIWindowLevelNormal + 40;
    self.win.backgroundColor = [UIColor clearColor];
    self.win.userInteractionEnabled = YES;

    UHRootVC *vc = [[UHRootVC alloc] init];
    vc.view.frame = bounds;
    vc.view.backgroundColor = [UIColor clearColor];
    self.win.rootViewController = vc;

    self.espCanvas = [[UIView alloc] initWithFrame:bounds];
    self.espCanvas.backgroundColor = [UIColor clearColor];
    self.espCanvas.userInteractionEnabled = NO;
    [vc.view addSubview:self.espCanvas];

    self.toggleBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.toggleBtn.frame = CGRectMake(20, 64, 46, 46);
    self.toggleBtn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.85];
    self.toggleBtn.layer.cornerRadius = 23.0;
    self.toggleBtn.layer.borderWidth = 1.5;
    self.toggleBtn.layer.borderColor = [[UIColor colorWithRed:0.25 green:0.90 blue:0.55 alpha:0.9] CGColor];
    [self.toggleBtn setTitle:@"KS" forState:UIControlStateNormal];
    [self.toggleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.toggleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [self.toggleBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.toggleBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)]];
    [vc.view addSubview:self.toggleBtn];

    self.panel = [[UIView alloc] initWithFrame:CGRectMake(76, 44, 370, 240)];
    self.panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.90];
    self.panel.layer.cornerRadius = 10.0;
    self.panel.layer.borderWidth = 1.0;
    self.panel.layer.borderColor = [[UIColor darkGrayColor] CGColor];
    self.panel.hidden = YES;
    [vc.view addSubview:self.panel];

    UIButton *probeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    probeBtn.frame = CGRectMake(12, 10, 125, 30);
    [probeBtn setTitle:@"Dò RVA & CVM" forState:UIControlStateNormal];
    [probeBtn addTarget:self action:@selector(onProbeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:probeBtn];

    UIButton *espBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    espBtn.frame = CGRectMake(144, 10, 125, 30);
    [espBtn setTitle:(self.espEnabled ? @"ESP: BẬT" : @"ESP: TẮT") forState:UIControlStateNormal];
    espBtn.tag = 701;
    [espBtn addTarget:self action:@selector(toggleESP) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:espBtn];

    UIButton *hideBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    hideBtn.frame = CGRectMake(288, 10, 70, 30);
    [hideBtn setTitle:@"Ẩn" forState:UIControlStateNormal];
    [hideBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:hideBtn];

    self.infoView = [[UITextView alloc] initWithFrame:CGRectMake(12, 46, 346, 182)];
    self.infoView.editable = NO;
    self.infoView.selectable = NO;
    self.infoView.backgroundColor = [UIColor clearColor];
    self.infoView.textColor = [UIColor colorWithRed:0.85 green:0.95 blue:0.88 alpha:1.0];
    self.infoView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    [self.panel addSubview:self.infoView];

    self.win.hidden = NO;
    [self refreshInfo];

    if (!self.espTimer) {
        self.espTimer = [NSTimer scheduledTimerWithTimeInterval:0.03 repeats:YES block:^(NSTimer * _Nonnull t) {
            (void)t;
            [[UHMenuController shared] redrawESP];
        }];
    }
}

- (void)toggleESP {
    self.espEnabled = !self.espEnabled;
    UIButton *btn = [self.panel viewWithTag:701];
    if ([btn isKindOfClass:[UIButton class]]) {
        [btn setTitle:(self.espEnabled ? @"ESP: BẬT" : @"ESP: TẮT") forState:UIControlStateNormal];
    }
    if (!self.espEnabled) {
        for (UIView *v in self.espCanvas.subviews) [v removeFromSuperview];
        if (self.espCanvas.layer.sublayers) {
            for (CALayer *l in [self.espCanvas.layer.sublayers copy]) [l removeFromSuperlayer];
        }
    }
}

- (void)redrawESP {
    if (!self.espCanvas) return;

    for (UIView *v in self.espCanvas.subviews) [v removeFromSuperview];
    if (self.espCanvas.layer.sublayers) {
        for (CALayer *l in [self.espCanvas.layer.sublayers copy]) [l removeFromSuperlayer];
    }

    if (!self.espEnabled || !g_unityBase || !UHIsValidExecRVA(UH_RVA_CAM_W2S)) return;

    uintptr_t pc = g_livePlayerCol;
    if (!UHPtrAligned((const void *)pc, sizeof(void *))) return;

    UHCharInfo chars[16];
    memset(chars, 0, sizeof(chars));
    NSUInteger count = UHSnapshotViewModels(pc, chars, 16);
    if (count == 0) return;

    UHGetMainCameraFn fnGetCam = (UHGetMainCameraFn)dlsym(RTLD_DEFAULT, "UnityEngine_Camera__get_main_Injected");
    void *camObj = fnGetCam ? fnGetCam() : NULL;
    if (!UHPtrAligned(camObj, sizeof(void *))) return;

    UHWorldToScreenFn fnW2S = (UHWorldToScreenFn)(g_unityBase + (uintptr_t)UH_RVA_CAM_W2S);
    CGFloat w = self.espCanvas.bounds.size.width;
    CGFloat h = self.espCanvas.bounds.size.height;

    for (NSUInteger i = 0; i < count; i++) {
        if (chars[i].isClient || chars[i].isAlly) continue;
        if (chars[i].hp <= 0.0f && chars[i].maxHp > 0.0f) continue;

        UHVec3 footW = { chars[i].centerPos.x, chars[i].centerPos.y - 0.85f, chars[i].centerPos.z };
        UHVec3 headW = chars[i].eyePos;
        if (!isfinite(headW.x) || !isfinite(headW.y) || !isfinite(headW.z) ||
            (fabsf(headW.x) < 0.001f && fabsf(headW.y) < 0.001f && fabsf(headW.z) < 0.001f)) {
            headW = (UHVec3){ chars[i].centerPos.x, chars[i].centerPos.y + 0.85f, chars[i].centerPos.z };
        }

        UHVec3 footS = fnW2S(camObj, footW);
        UHVec3 headS = fnW2S(camObj, headW);
        if (footS.z <= 0.1f || headS.z <= 0.1f) continue;

        CGFloat footX = footS.x;
        CGFloat headX = headS.x;
        CGFloat footY = h - footS.y;
        CGFloat headY = h - headS.y;
        if (!isfinite(footX) || !isfinite(headX) || !isfinite(footY) || !isfinite(headY)) continue;
        if (headY >= footY) continue;

        CGFloat boxH = MAX(14.0, MIN(h * 0.8, footY - headY));
        CGFloat boxW = MAX(8.0, boxH * 0.48);
        CGFloat cx = (headX + footX) * 0.5;
        CGFloat topY = headY;
        if (cx < 0.0 || cx > w || topY < 0.0 || topY > h) continue;

        UIView *box = [[UIView alloc] initWithFrame:CGRectMake(cx - boxW * 0.5, topY, boxW, boxH)];
        box.layer.borderColor = [UIColor redColor].CGColor;
        box.layer.borderWidth = 1.5;
        [self.espCanvas addSubview:box];

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(0, -14, MAX(68.0, boxW + 26.0), 14)];
        lbl.text = [NSString stringWithFormat:@"#%lu HP:%.0f", (unsigned long)i, chars[i].hp];
        lbl.textColor = [UIColor yellowColor];
        lbl.font = [UIFont systemFontOfSize:9 weight:UIFontWeightBold];
        [box addSubview:lbl];

        CAShapeLayer *line = [CAShapeLayer layer];
        UIBezierPath *path = [UIBezierPath bezierPath];
        [path moveToPoint:CGPointMake(w * 0.5, 0.0)];
        [path addLineToPoint:CGPointMake(cx, topY)];
        line.path = path.CGPath;
        line.strokeColor = [UIColor redColor].CGColor;
        line.lineWidth = 1.0;
        [self.espCanvas.layer addSublayer:line];
    }
}

- (void)onProbeTapped {
    UHRefreshEntityDiagnostics();
    [self refreshInfo];
}

- (void)togglePanel {
    if (!self.panel) return;
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self refreshInfo];
    }
}

- (void)refreshInfo {
    if (!self.infoView) return;
    self.infoView.text = [NSString stringWithFormat:
                          @"Img: %@ @ 0x%llx | Hooks:%d\n%@\n%@\n%@",
                          g_unityImageName,
                          (unsigned long long)g_unityBase,
                          g_activeHookCount,
                          g_loaderStatus,
                          g_probeReport,
                          g_lastDiagSummary];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (!self.win || !self.toggleBtn) return;
    CGPoint d = [pan translationInView:self.win];
    self.toggleBtn.center = CGPointMake(self.toggleBtn.center.x + d.x, self.toggleBtn.center.y + d.y);
    [pan setTranslation:CGPointZero inView:self.win];
}

@end

%ctor {
    @autoreleasepool {
        _dyld_register_func_for_add_image(&UHOnDyldImage);

        if (g_unityBase == 0) {
            uint32_t cnt = _dyld_image_count();
            for (uint32_t i = 0; i < cnt; i++) {
                const char *nm = _dyld_get_image_name(i);
                const struct mach_header *hdr = _dyld_get_image_header(i);
                if (nm && hdr && strcasestr(nm, "UnityFramework") != NULL) {
                    UHInstallConfiguredHooks((uintptr_t)hdr, nm);
                    break;
                }
            }
        }

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UHRunTweakLoader();
                [[UHMenuController shared] installIfNeeded];
            });
        }];
    }
}
