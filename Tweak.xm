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
// 1. CÔNG TẮC HOOK & TÍNH NĂNG (ĐÃ BẬT UH_HOOK_PLAYERS_CTOR = 0x6AE7070)
// ============================================================================
#define UH_HOOK_PLAYERS_CTOR       1   // 0x6AE7070 PlayersView..ctor (BẬT)
#define UH_HOOK_CVM_UPDATE         0   // 0x6BA05A4 CharacterViewModel.Update (TẮT - bật sau nếu cần)
#define UH_HOOK_CAM_CTOR           0   // 0x7154398 RenderCameraView..ctor (TẮT)
#define UH_ENABLE_ESP_DRAW         0   // Đổi sang 1 khi muốn bật khung vẽ ESP trên overlay
#define UH_ENABLE_COMPANION_LOADER 1

// ============================================================================
// 2. RVA & OFFSET TỪ DỮ LIỆU URBAN HEAT
// ============================================================================
#define UH_RVA_CVM_UPDATE          0x6BA05A4ULL
#define UH_RVA_PLAYERS_CTOR        0x6AE7070ULL
#define UH_RVA_CAM_CTOR            0x7154398ULL

#define UH_RVA_RW_GET_INSTANCE     0x71C0D90ULL
#define UH_RVA_CAM_W2S             0x8475248ULL

#define UH_OFF_PC_VIEW_MODELS      0x48ULL
#define UH_OFF_PC_CLIENT_VM        0x68ULL

#define UH_OFF_CVM_IS_CLIENT       0xC8ULL
#define UH_OFF_CVM_IS_ALLY         0xC9ULL
#define UH_OFF_CVM_HEALTH_COMP     0x154ULL
#define UH_OFF_CVM_EYE_POS         0x1ECULL
#define UH_OFF_CVM_CENTER_POS      0x1F8ULL

#define UH_OFF_HEALTH_CURRENT      0x0ULL
#define UH_OFF_HEALTH_MAX          0x4ULL

#define UH_OFF_LIST_ITEMS          0x10ULL
#define UH_OFF_LIST_SIZE           0x18ULL
#define UH_OFF_ARRAY_FIRST_ELEM    0x20ULL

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
static NSString *g_lastDiagSummary = @"Chưa bắt được PlayerCollectionModel sống";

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
// 4. DÒ RVA CHUẨN TRONG VÙNG __TEXT THỰC THI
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

    unsigned long long spanMB = (g_textEnd > g_textStart)
        ? (unsigned long long)((g_textEnd - g_textStart) / (1024ULL * 1024ULL))
        : 0ULL;
    g_probeReport = [NSString stringWithFormat:@"__TEXT ~%lluMB | %@",
                     spanMB, [parts componentsJoinedByString:@" "]];
}

// ============================================================================
// 5. ĐỌC SNAPSHOT THỰC THỂ & CẬP NHẬT TRẠNG THÁI CHẨN ĐOÁN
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
        g_lastDiagSummary = [NSString stringWithFormat:
                             @"Chưa bắt được PlayerCollectionModel sống (PlyHits:%llu)",
                             (unsigned long long)g_playerCtorHits];
        return;
    }

    UHCharInfo list[8];
    memset(list, 0, sizeof(list));
    NSUInteger n = UHSnapshotViewModels(pc, list, 8);
    g_lastDiagSummary = [NSString stringWithFormat:
                         @"PC: 0x%llx | PlyHits:%llu | CVM:%lu",
                         (unsigned long long)pc,
                         (unsigned long long)g_playerCtorHits,
                         (unsigned long)n];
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
// 7. HOOK CÓ KIỂM SOÁT (0x6AE7070 PLAYERS_CTOR ĐƯỢC BẬT)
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
    void *cands[] = { a1, a2, a3, a4, a0 };
    for (int i = 0; i < 5; i++) {
        if (UHPtrAligned(cands[i], sizeof(void *))) {
            uintptr_t candAddr = (uintptr_t)cands[i];
            uintptr_t listPtr = 0;
            if (UHReadSafe(candAddr + UH_OFF_PC_VIEW_MODELS, &listPtr, sizeof(listPtr)) &&
                UHPtrAligned((const void *)listPtr, sizeof(void *))) {
                g_livePlayerCol = candAddr;
                break;
            }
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

    UHInstallHookIfValid(UH_HOOK_PLAYERS_CTOR, UH_RVA_PLAYERS_CTOR, (void *)&hooked_Players_Ctor, (void **)&orig_Players_Ctor);
    UHInstallHookIfValid(UH_HOOK_CVM_UPDATE, UH_RVA_CVM_UPDATE, (void *)&hooked_CVM_Update, (void **)&orig_CVM_Update);
    UHInstallHookIfValid(UH_HOOK_CAM_CTOR, UH_RVA_CAM_CTOR, (void *)&hooked_Cam_Ctor, (void **)&orig_Cam_Ctor);
    UHRefreshEntityDiagnostics();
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
// 8. GIAO DIỆN NỔI XUYÊN CHẠM (LAYOUT 2 CỘT + TAB DƯỚI + THÔNG BÁO CHẨN ĐOÁN)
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
@property (nonatomic, strong) UIView *leftCol;
@property (nonatomic, strong) UIView *rightCol;
@property (nonatomic, strong) UIView *bottomBar;
@property (nonatomic, strong) UITextView *diagBox;
@property (nonatomic, strong) NSTimer *espTimer;
@property (nonatomic, assign) NSInteger activeTab;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *switches;
+ (instancetype)shared;
- (void)installIfNeeded;
- (void)togglePanel;
- (void)refreshDiagnostics;
- (void)redrawESP;
- (void)handlePan:(UIPanGestureRecognizer *)pan;
@end

@implementation UHMenuController

+ (instancetype)shared {
    static UHMenuController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[UHMenuController alloc] init];
        inst.activeTab = 0;
        inst.switches = [@{
            @"esp_box": @NO,
            @"esp_line": @NO,
            @"esp_hp": @YES,
            @"esp_dist": @YES,
            @"aim_assist": @NO,
            @"no_spread": @NO
        } mutableCopy];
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

- (UIView *)makeCardRow:(NSString *)title subtitle:(NSString *)sub frame:(CGRect)frame {
    UIView *card = [[UIView alloc] initWithFrame:frame];
    card.backgroundColor = [UIColor colorWithRed:0.12 green:0.10 blue:0.19 alpha:0.90];
    card.layer.cornerRadius = 8.0;
    card.layer.borderWidth = 0.8;
    card.layer.borderColor = [[UIColor colorWithRed:0.55 green:0.32 blue:0.88 alpha:0.45] CGColor];

    UILabel *tLbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 4, frame.size.width - 20, 16)];
    tLbl.text = title;
    tLbl.textColor = [UIColor whiteColor];
    tLbl.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [card addSubview:tLbl];

    UILabel *sLbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 20, frame.size.width - 20, 14)];
    sLbl.text = sub;
    sLbl.textColor = [UIColor colorWithRed:0.75 green:0.70 blue:0.88 alpha:1.0];
    sLbl.font = [UIFont systemFontOfSize:10];
    [card addSubview:sLbl];
    return card;
}

- (UIView *)makeToggleRow:(NSString *)title key:(NSString *)key yPos:(CGFloat)y width:(CGFloat)w {
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, y, w, 32)];
    BOOL isOn = [self.switches[key] boolValue];

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(2, 4, w - 58, 24)];
    lbl.text = title;
    lbl.textColor = [UIColor colorWithRed:0.92 green:0.90 blue:0.98 alpha:1.0];
    lbl.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    [row addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.transform = CGAffineTransformMakeScale(0.75, 0.75);
    sw.frame = CGRectMake(w - 46, 2, 44, 26);
    sw.on = isOn;
    sw.onTintColor = [UIColor colorWithRed:0.62 green:0.30 blue:0.96 alpha:1.0];
    sw.accessibilityIdentifier = key;
    [sw addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [row addSubview:sw];
    return row;
}

- (void)onSwitchChanged:(UISwitch *)sender {
    if (!sender.accessibilityIdentifier) return;
    self.switches[sender.accessibilityIdentifier] = @(sender.isOn);
    if ([sender.accessibilityIdentifier isEqualToString:@"esp_box"] ||
        [sender.accessibilityIdentifier isEqualToString:@"esp_line"]) {
        BOOL anyEsp = [self.switches[@"esp_box"] boolValue] || [self.switches[@"esp_line"] boolValue];
        if (!anyEsp) {
            for (UIView *v in self.espCanvas.subviews) [v removeFromSuperview];
            if (self.espCanvas.layer.sublayers) {
                for (CALayer *l in [self.espCanvas.layer.sublayers copy]) [l removeFromSuperlayer];
            }
        }
    }
}

- (void)installIfNeeded {
    if (self.win) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;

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

    UIColor *purpleBorder = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:0.95];
    UIColor *darkPanelBg = [UIColor colorWithRed:0.06 green:0.05 blue:0.10 alpha:0.95];

    self.toggleBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.toggleBtn.frame = CGRectMake(22, 62, 48, 48);
    self.toggleBtn.backgroundColor = darkPanelBg;
    self.toggleBtn.layer.cornerRadius = 24.0;
    self.toggleBtn.layer.borderWidth = 1.8;
    self.toggleBtn.layer.borderColor = purpleBorder.CGColor;
    [self.toggleBtn setTitle:@"✦" forState:UIControlStateNormal];
    [self.toggleBtn setTitleColor:[UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
    self.toggleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    [self.toggleBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.toggleBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)]];
    [vc.view addSubview:self.toggleBtn];

    CGFloat pw = MIN(560.0, bounds.size.width - 96.0);
    CGFloat ph = MIN(310.0, bounds.size.height - 44.0);
    CGFloat px = (bounds.size.width - pw) * 0.5 + 18.0;
    CGFloat py = (bounds.size.height - ph) * 0.5;

    self.panel = [[UIView alloc] initWithFrame:CGRectMake(px, py, pw, ph)];
    self.panel.backgroundColor = darkPanelBg;
    self.panel.layer.cornerRadius = 14.0;
    self.panel.layer.borderWidth = 1.4;
    self.panel.layer.borderColor = purpleBorder.CGColor;
    self.panel.clipsToBounds = YES;
    self.panel.hidden = YES;
    [vc.view addSubview:self.panel];

    UILabel *topBarLbl = [[UILabel alloc] initWithFrame:CGRectMake(16, 8, pw - 90, 22)];
    topBarLbl.text = @"| URBAN HEAT  ·  0x6AE7070  ·  VN";
    topBarLbl.textColor = [UIColor colorWithRed:0.86 green:0.74 blue:1.0 alpha:1.0];
    topBarLbl.font = [UIFont boldSystemFontOfSize:12];
    [self.panel addSubview:topBarLbl];

    UIButton *probeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    probeBtn.frame = CGRectMake(pw - 114, 7, 74, 24);
    [probeBtn setTitle:@"Dò RVA" forState:UIControlStateNormal];
    [probeBtn setTitleColor:[UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
    probeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [probeBtn addTarget:self action:@selector(refreshDiagnostics) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:probeBtn];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(pw - 36, 7, 26, 24);
    [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor lightGrayColor] forState:UIControlStateNormal];
    [closeBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:closeBtn];

    CGFloat bodyTop = 34.0;
    CGFloat barH = 38.0;
    CGFloat colW = (pw - 42.0) * 0.5;
    CGFloat colH = ph - bodyTop - barH - 8.0;

    self.leftCol = [[UIView alloc] initWithFrame:CGRectMake(14, bodyTop, colW, colH)];
    [self.panel addSubview:self.leftCol];

    self.rightCol = [[UIView alloc] initWithFrame:CGRectMake(28 + colW, bodyTop, colW, colH)];
    [self.panel addSubview:self.rightCol];

    self.bottomBar = [[UIView alloc] initWithFrame:CGRectMake(12, ph - barH - 4, pw - 24, barH)];
    self.bottomBar.backgroundColor = [UIColor colorWithRed:0.11 green:0.09 blue:0.17 alpha:0.95];
    self.bottomBar.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.bottomBar];

    NSArray<NSString *> *tabs = @[ @"ESP", @"Vật Phẩm", @"AIM", @"Mod Skin", @"Bộ Nhớ", @"Tuỳ Chỉnh" ];
    CGFloat tabW = self.bottomBar.bounds.size.width / tabs.count;
    for (NSUInteger i = 0; i < tabs.count; i++) {
        UIButton *tBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        tBtn.frame = CGRectMake(i * tabW, 2, tabW, barH - 4);
        [tBtn setTitle:tabs[i] forState:UIControlStateNormal];
        tBtn.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        tBtn.tag = (NSInteger)i;
        [tBtn addTarget:self action:@selector(onSelectTab:) forControlEvents:UIControlEventTouchUpInside];
        [self.bottomBar addSubview:tBtn];
    }

    [self rebuildColumns];
    self.win.hidden = NO;

    if (!self.espTimer) {
        self.espTimer = [NSTimer scheduledTimerWithTimeInterval:0.03 repeats:YES block:^(NSTimer * _Nonnull t) {
            (void)t;
            [[UHMenuController shared] redrawESP];
        }];
    }
}

- (void)onSelectTab:(UIButton *)sender {
    self.activeTab = sender.tag;
    [self rebuildColumns];
}

- (void)rebuildColumns {
    for (UIView *v in [self.leftCol.subviews copy]) [v removeFromSuperview];
    for (UIView *v in [self.rightCol.subviews copy]) [v removeFromSuperview];

    UILabel *lHdr = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, self.leftCol.bounds.size.width, 18)];
    lHdr.text = @"I. CÀI ĐẶT CHUNG & THÔNG BÁO";
    lHdr.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    lHdr.font = [UIFont boldSystemFontOfSize:11];
    [self.leftCol addSubview:lHdr];

    UIView *modeCard = [self makeCardRow:@"Hook Nguồn: 0x6AE7070 (PlayersView)"
                                subtitle:@"Trạng thái: Đang bật kiểm tra con trỏ"
                                   frame:CGRectMake(0, 22, self.leftCol.bounds.size.width, 38)];
    [self.leftCol addSubview:modeCard];

    // Khung thông báo theo phong cách ảnh 2 ngay trong cột trái
    self.diagBox = [[UITextView alloc] initWithFrame:CGRectMake(0, 66, self.leftCol.bounds.size.width, self.leftCol.bounds.size.height - 68)];
    self.diagBox.editable = NO;
    self.diagBox.selectable = NO;
    self.diagBox.backgroundColor = [UIColor colorWithRed:0.03 green:0.03 blue:0.05 alpha:0.95];
    self.diagBox.layer.cornerRadius = 8.0;
    self.diagBox.layer.borderWidth = 0.8;
    self.diagBox.layer.borderColor = [[UIColor darkGrayColor] CGColor];
    self.diagBox.textColor = [UIColor colorWithRed:0.85 green:0.95 blue:0.88 alpha:1.0];
    self.diagBox.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    [self.leftCol addSubview:self.diagBox];

    UILabel *rHdr = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, self.rightCol.bounds.size.width, 18)];
    rHdr.text = (self.activeTab == 2) ? @"II. AIM & ĐỘ TẢN ĐẠN" : @"II. HIỂN THỊ ESP ĐỊCH";
    rHdr.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    rHdr.font = [UIFont boldSystemFontOfSize:11];
    [self.rightCol addSubview:rHdr];

    NSArray<NSArray<NSString *> *> *rows = (self.activeTab == 2)
        ? @[
            @[ @"Aim Assist", @"aim_assist" ],
            @[ @"Giảm Tản Đạn", @"no_spread" ]
          ]
        : @[
            @[ @"Kẻ Đường (Line)", @"esp_line" ],
            @[ @"Thanh Máu (HP)", @"esp_hp" ],
            @[ @"Khoảng Cách", @"esp_dist" ],
            @[ @"Khung Hộp (Box)", @"esp_box" ]
          ];

    CGFloat ry = 22.0;
    for (NSArray<NSString *> *item in rows) {
        [self.rightCol addSubview:[self makeToggleRow:item[0] key:item[1] yPos:ry width:self.rightCol.bounds.size.width]];
        ry += 35.0;
    }

    [self updateDiagText];
}

- (void)updateDiagText {
    if (!self.diagBox) return;
    self.diagBox.text = [NSString stringWithFormat:
                         @"Img: %@ @ 0x%llx | Hooks:%d\n%@\n%@\n%@",
                         g_unityImageName,
                         (unsigned long long)g_unityBase,
                         g_activeHookCount,
                         g_loaderStatus,
                         g_probeReport,
                         g_lastDiagSummary];
}

- (void)refreshDiagnostics {
    UHRefreshEntityDiagnostics();
    [self updateDiagText];
}

- (void)redrawESP {
    if (!self.espCanvas) return;

    BOOL drawBox = [self.switches[@"esp_box"] boolValue];
    BOOL drawLine = [self.switches[@"esp_line"] boolValue];
    BOOL showHp = [self.switches[@"esp_hp"] boolValue];

    for (UIView *v in self.espCanvas.subviews) [v removeFromSuperview];
    if (self.espCanvas.layer.sublayers) {
        for (CALayer *l in [self.espCanvas.layer.sublayers copy]) [l removeFromSuperlayer];
    }

#if !UH_ENABLE_ESP_DRAW
    return;
#endif
    if ((!drawBox && !drawLine) || !g_unityBase || !UHIsValidExecRVA(UH_RVA_CAM_W2S)) return;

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

        if (drawBox) {
            UIView *box = [[UIView alloc] initWithFrame:CGRectMake(cx - boxW * 0.5, topY, boxW, boxH)];
            box.layer.borderColor = [UIColor redColor].CGColor;
            box.layer.borderWidth = 1.5;
            [self.espCanvas addSubview:box];

            if (showHp) {
                UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(0, -14, MAX(68.0, boxW + 26.0), 14)];
                lbl.text = [NSString stringWithFormat:@"#%lu HP:%.0f", (unsigned long)i, chars[i].hp];
                lbl.textColor = [UIColor yellowColor];
                lbl.font = [UIFont systemFontOfSize:9 weight:UIFontWeightBold];
                [box addSubview:lbl];
            }
        }

        if (drawLine) {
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
}

- (void)togglePanel {
    if (!self.panel) return;
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self refreshDiagnostics];
    }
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
