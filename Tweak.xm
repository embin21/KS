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
// 1. CÔNG TẮC AN TOÀN (MẶC ĐỊNH TẮT HOOK RVA TRẢ VỀ -1 & TẮT GHI RAM)
// ============================================================================
#define UH_HOOK_CVM_UPDATE        0   // 0x6BA05A4 CharacterViewModel.Update
#define UH_HOOK_PLAYERS_CTOR      0   // 0x6AE7070 PlayersView..ctor
#define UH_HOOK_CAM_CTOR          0   // 0x7154398 RenderCameraView..ctor
#define UH_HOOK_AUTO_AIM          0   // 0x6EEE154 ApplyAutoAimIfNeeded
#define UH_HOOK_SPREAD_INTERP     0   // 0x24AEFD0 WeaponSpread.Interpolate

#define UH_ENABLE_RAM_WRITES      0   // Chỉ bật 1 khi đã có instance hợp lệ & test riêng từng mục
#define UH_ENABLE_COMPANION_LOADER 1

// ============================================================================
// 2. RVA & OFFSET ĐÃ GHÉP TỪ DỮ LIỆU URBAN HEAT
// ============================================================================
#define UH_RVA_CVM_UPDATE         0x6BA05A4ULL
#define UH_RVA_PLAYERS_CTOR       0x6AE7070ULL
#define UH_RVA_CAM_CTOR           0x7154398ULL
#define UH_RVA_AUTO_AIM           0x6EEE154ULL
#define UH_RVA_SPREAD_INTERP      0x24AEFD0ULL

#define UH_RVA_PC_GET_COUNT       0x6B9AE98ULL
#define UH_RVA_PC_GET_CLIENT      0x6B9AEE4ULL
#define UH_RVA_PC_FIND_VM         0x6B9B008ULL
#define UH_RVA_RW_GET_INSTANCE    0x71C0D90ULL
#define UH_RVA_CAM_W2S            0x8475248ULL
#define UH_RVA_AA_CORRECTION      0x6EEDE08ULL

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

#define UH_OFF_INPUT_RAW_NO_AA    0x194ULL
#define UH_OFF_INPUT_ACCUM_ROT    0x1D8ULL

#define UH_OFF_RW_ENTITIES        0x20ULL
#define UH_OFF_RW_CAM_POS         0x30ULL
#define UH_OFF_RW_RENDER_ENTS     0x48ULL

// Offset chuẩn IL2CPP List<T> & Array
#define UH_OFF_LIST_ITEMS         0x10ULL
#define UH_OFF_LIST_SIZE          0x18ULL
#define UH_OFF_ARRAY_FIRST_ELEM   0x20ULL

// ============================================================================
// 3. TRẠNG THÁI RUNTIME, LOADER & ĐỌC/GHI AN TOÀN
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

static uintptr_t g_unityBase = 0;
static NSString *g_unityImageName = @"None";

static int g_retCVM = -999;
static int g_retPlayers = -999;
static int g_retCam = -999;
static int g_retAutoAim = -999;
static int g_retSpread = -999;
static int g_activeHookCount = 0;

static volatile uint64_t g_cvmHits = 0;
static volatile uint64_t g_playerCtorHits = 0;
static volatile uint64_t g_camCtorHits = 0;
static volatile uint64_t g_autoAimHits = 0;
static volatile uint64_t g_spreadHits = 0;

static volatile uintptr_t g_livePlayerCol = 0;
static volatile uintptr_t g_liveClientVM = 0;
static volatile uintptr_t g_liveInputModel = 0;

static BOOL g_loaderRan = NO;
static NSString *g_loaderStatus = @"Loader: Chờ";
static NSString *g_lastDiagSummary = @"Chưa đọc snapshot thực thể";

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

static BOOL UHWriteSafe(uintptr_t addr, const void *inBuf, size_t len) {
#if !UH_ENABLE_RAM_WRITES
    (void)addr; (void)inBuf; (void)len;
    return NO;
#else
    if (!inBuf || len == 0 || !UHAddrReadable(addr, len)) return NO;
    kern_return_t protKr = vm_protect(mach_task_self(),
                                     (vm_address_t)addr,
                                     len,
                                     FALSE,
                                     VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (protKr != KERN_SUCCESS) return NO;

    kern_return_t writeKr = vm_write(mach_task_self(),
                                     (vm_address_t)addr,
                                     (vm_offset_t)inBuf,
                                     (mach_msg_type_number_t)len);
    return (writeKr == KERN_SUCCESS);
#endif
}

// ============================================================================
// 4. ĐỌC AN TOÀN DANH SÁCH _viewModels (+0x48) & THÔNG TIN CHARACTERVIEWMODEL
// ============================================================================
static NSUInteger UHSnapshotViewModels(uintptr_t pcPtr, UHCharInfo *outArr, NSUInteger maxCount) {
    if (!outArr || maxCount == 0 || !UHPtrAligned((const void *)pcPtr, sizeof(void *))) return 0;

    uintptr_t cliPtr = 0;
    if (UHReadSafe(pcPtr + UH_OFF_PC_CLIENT_VM, &cliPtr, sizeof(cliPtr)) &&
        UHPtrAligned((const void *)cliPtr, sizeof(void *))) {
        g_liveClientVM = cliPtr;
    }

    uintptr_t inpPtr = 0;
    if (UHReadSafe(pcPtr + UH_OFF_PC_INPUT_MODEL, &inpPtr, sizeof(inpPtr)) &&
        UHPtrAligned((const void *)inpPtr, sizeof(void *))) {
        g_liveInputModel = inpPtr;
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
    uintptr_t pc = g_livePlayerCol;
    if (!UHPtrAligned((const void *)pc, sizeof(void *))) {
        g_lastDiagSummary = @"Chưa bắt được PlayerCollectionModel sống trong trận";
        return;
    }

    UHCharInfo list[8];
    memset(list, 0, sizeof(list));
    NSUInteger n = UHSnapshotViewModels(pc, list, 8);

    NSMutableString *sb = [NSMutableString stringWithFormat:
                         @"PC: 0x%llx | CVM count: %lu\nCliVM: 0x%llx | Inp: 0x%llx\n",
                         (unsigned long long)pc,
                         (unsigned long)n,
                         (unsigned long long)g_liveClientVM,
                         (unsigned long long)g_liveInputModel];

    for (NSUInteger i = 0; i < MIN(n, (NSUInteger)4); i++) {
        [sb appendFormat:@"#%lu %@%@ HP:%.0f/%.0f (%.1f,%.1f,%.1f)\n",
         (unsigned long)i,
         list[i].isClient ? @"[YOU]" : @"",
         list[i].isAlly ? @"[ALLY]" : @"[FOE]",
         list[i].hp,
         list[i].maxHp,
         list[i].centerPos.x,
         list[i].centerPos.y,
         list[i].centerPos.z];
    }

    g_lastDiagSummary = [sb copy];
}

// ============================================================================
// 5. LOADER DYLIB PHỤ TRỢ AN TOÀN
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
// 6. HOOK CÓ KIỂM SOÁT CHO CÁC RVA ĐÃ GHÉP
// ============================================================================
static void (*orig_CVM_Update)(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCol) = NULL;
static void hooked_CVM_Update(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCol) {
    g_cvmHits++;
    if (UHPtrAligned(playerCol, sizeof(void *))) {
        g_livePlayerCol = (uintptr_t)playerCol;
    }
    if (orig_CVM_Update) {
        orig_CVM_Update(self, gameState, entity, rawInputRef, playerCol);
    }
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

static void (*orig_AutoAim)(void *a0, void *a1, void *a2, void *a3, void *a4) = NULL;
static void hooked_AutoAim(void *a0, void *a1, void *a2, void *a3, void *a4) {
    g_autoAimHits++;
    if (orig_AutoAim) orig_AutoAim(a0, a1, a2, a3, a4);
}

static void (*orig_Spread_Interp)(void *a0, void *a1, float a2, void *a3, void *a4) = NULL;
static void hooked_Spread_Interp(void *a0, void *a1, float a2, void *a3, void *a4) {
    g_spreadHits++;
    if (orig_Spread_Interp) orig_Spread_Interp(a0, a1, a2, a3, a4);
}

static void UHInstallOneHook(BOOL enabled, uint64_t rva, void *hookFn, void **origOut, int *retOut) {
    if (!enabled || !g_unityBase || !rva || !hookFn) return;
    void *origTmp = NULL;
    int st = DobbyHook((void *)(g_unityBase + (uintptr_t)rva), hookFn, &origTmp);
    if (retOut) *retOut = st;
    if (st == 0 && origTmp != NULL) {
        if (origOut) *origOut = origTmp;
        g_activeHookCount++;
    } else {
        if (origOut) *origOut = NULL;
    }
}

static void UHInstallConfiguredHooks(uintptr_t base, const char *path) {
    if (!base || g_unityBase != 0) return;
    g_unityBase = base;
    if (path) {
        const char *slash = strrchr(path, '/');
        NSString *nm = [NSString stringWithUTF8String:(slash ? slash + 1 : path)];
        if (nm.length > 0) g_unityImageName = nm;
    }

    UHInstallOneHook(UH_HOOK_CVM_UPDATE, UH_RVA_CVM_UPDATE, (void *)&hooked_CVM_Update, (void **)&orig_CVM_Update, &g_retCVM);
    UHInstallOneHook(UH_HOOK_PLAYERS_CTOR, UH_RVA_PLAYERS_CTOR, (void *)&hooked_Players_Ctor, (void **)&orig_Players_Ctor, &g_retPlayers);
    UHInstallOneHook(UH_HOOK_CAM_CTOR, UH_RVA_CAM_CTOR, (void *)&hooked_Cam_Ctor, (void **)&orig_Cam_Ctor, &g_retCam);
    UHInstallOneHook(UH_HOOK_AUTO_AIM, UH_RVA_AUTO_AIM, (void *)&hooked_AutoAim, (void **)&orig_AutoAim, &g_retAutoAim);
    UHInstallOneHook(UH_HOOK_SPREAD_INTERP, UH_RVA_SPREAD_INTERP, (void *)&hooked_Spread_Interp, (void **)&orig_Spread_Interp, &g_retSpread);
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
// 7. GIAO DIỆN NỔI XUYÊN CHẠM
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
@property (nonatomic, strong) UIButton *toggleBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UITextView *infoView;
+ (instancetype)shared;
- (void)installIfNeeded;
- (void)togglePanel;
- (void)refreshInfo;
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

    self.panel = [[UIView alloc] initWithFrame:CGRectMake(76, 44, 360, 232)];
    self.panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.90];
    self.panel.layer.cornerRadius = 10.0;
    self.panel.layer.borderWidth = 1.0;
    self.panel.layer.borderColor = [[UIColor darkGrayColor] CGColor];
    self.panel.hidden = YES;
    [vc.view addSubview:self.panel];

    UIButton *readBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    readBtn.frame = CGRectMake(12, 10, 160, 30);
    [readBtn setTitle:@"Đọc Snapshot CVM" forState:UIControlStateNormal];
    [readBtn addTarget:self action:@selector(onReadTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:readBtn];

    UIButton *hideBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    hideBtn.frame = CGRectMake(280, 10, 68, 30);
    [hideBtn setTitle:@"Ẩn" forState:UIControlStateNormal];
    [hideBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:hideBtn];

    self.infoView = [[UITextView alloc] initWithFrame:CGRectMake(12, 46, 336, 174)];
    self.infoView.editable = NO;
    self.infoView.selectable = NO;
    self.infoView.backgroundColor = [UIColor clearColor];
    self.infoView.textColor = [UIColor colorWithRed:0.85 green:0.95 blue:0.88 alpha:1.0];
    self.infoView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    [self.panel addSubview:self.infoView];

    self.win.hidden = NO;
    [self refreshInfo];
}

- (void)onReadTapped {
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
                          @"Img: %@ @ 0x%llx | Hooks:%d\n%@\nHits CVM:%llu Ply:%llu Cam:%llu Aim:%llu Spr:%llu\n%@",
                          g_unityImageName,
                          (unsigned long long)g_unityBase,
                          g_activeHookCount,
                          g_loaderStatus,
                          (unsigned long long)g_cvmHits,
                          (unsigned long long)g_playerCtorHits,
                          (unsigned long long)g_camCtorHits,
                          (unsigned long long)g_autoAimHits,
                          (unsigned long long)g_spreadHits,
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
