#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>

#if defined(__has_include)
#if __has_include(<dobby.h>)
#import <dobby.h>
#elif __has_include("dobby.h")
#import "dobby.h"
#endif
#endif

// ============================================================================
// 1. LỚP HOOK ĐA TẦNG: DOBBY TRƯỚC -> TỰ FALLBACK KHI DOBBY LỖI / KHÔNG CÓ
// ============================================================================
typedef int (*IpkDobbyHookFn)(void *address, void *replace_call, void **origin_call);
typedef void (*IpkMSHookFn)(void *symbol, void *replace, void **result);
typedef int (*IpkSubstrateHookFn)(void *symbol, void *replace, void **result, int *作);

#ifndef DOBBY_HAVE_DECL
#ifdef __cplusplus
extern "C" {
#endif
extern int DobbyHook(void *address, void *replace_call, void **origin_call) __attribute__((weak_import));
#ifdef __cplusplus
}
#endif
#endif

static volatile BOOL g_dobbyAvailable = NO;
static volatile BOOL g_fallbackHookAvailable = NO;
static volatile int g_lastDobbyCode = 0;
static NSString *g_activeHookEngine = @"NONE";

static void *IpkFindSymbolAcrossLoadedImages(const char *symName, const char *filterKeyword) {
    if (!symName || symName[0] == '\0') return NULL;

    void *sym = dlsym(RTLD_DEFAULT, symName);
    if (sym) return sym;

    int32_t count = (int32_t)_dyld_image_count();
    for (int32_t i = 0; i < count; i++) {
        const char *imgName = _dyld_get_image_name((uint32_t)i);
        if (!imgName) continue;
        if (filterKeyword && strcasestr(imgName, filterKeyword) == NULL) continue;

        void *handle = dlopen(imgName, RTLD_LAZY);
        if (!handle) continue;
        void *found = dlsym(handle, symName);
        if (found) return found;
    }
    return NULL;
}

static IpkDobbyHookFn IpkResolveDobbyHook(void) {
    static IpkDobbyHookFn s_dobby = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
#if defined(DobbyHook)
        s_dobby = (IpkDobbyHookFn)&DobbyHook;
#else
        if (DobbyHook != NULL) {
            s_dobby = &DobbyHook;
        }
#endif
        if (!s_dobby) {
            s_dobby = (IpkDobbyHookFn)IpkFindSymbolAcrossLoadedImages("DobbyHook", "dobby");
        }
        if (!s_dobby) {
            s_dobby = (IpkDobbyHookFn)IpkFindSymbolAcrossLoadedImages("DobbyHook", NULL);
        }
    });
    return s_dobby;
}

static IpkMSHookFn IpkResolveFallbackMSHook(void) {
    static IpkMSHookFn s_ms = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        s_ms = (IpkMSHookFn)IpkFindSymbolAcrossLoadedImages("MSHookFunction", "substrate");
        if (!s_ms) s_ms = (IpkMSHookFn)IpkFindSymbolAcrossLoadedImages("MSHookFunction", "ellekit");
        if (!s_ms) s_ms = (IpkMSHookFn)IpkFindSymbolAcrossLoadedImages("MSHookFunction", "substitute");
        if (!s_ms) s_ms = (IpkMSHookFn)IpkFindSymbolAcrossLoadedImages("MSHookFunction", NULL);
    });
    return s_ms;
}

static void IpkProbeHookBackends(void) {
    g_dobbyAvailable = (IpkResolveDobbyHook() != NULL) ? YES : NO;
    g_fallbackHookAvailable = (IpkResolveFallbackMSHook() != NULL) ? YES : NO;
}

static BOOL IpkSafeHookWithFallback(void *symbol, void *replace, void **result) {
    if (!symbol || !replace) {
        g_lastDobbyCode = -10;
        return NO;
    }

    IpkProbeHookBackends();
    IpkDobbyHookFn dobbyFn = IpkResolveDobbyHook();
    if (dobbyFn) {
        int ret = dobbyFn(symbol, replace, result);
        g_lastDobbyCode = ret;
        if (ret == 0) {
            g_activeHookEngine = @"DobbyHook";
            return YES;
        }
    } else {
        g_lastDobbyCode = -1;
    }

    // Nếu Dobby không có hoặc trả mã lỗi != 0 -> tự chuyển sang MSHookFunction dự phòng
    IpkMSHookFn msFn = IpkResolveFallbackMSHook();
    if (msFn) {
        msFn(symbol, replace, result);
        g_activeHookEngine = @"MSHook(Fallback)";
        return YES;
    }

    g_activeHookEngine = @"FAILED";
    return NO;
}

// ============================================================================
// 2. KIỂM TRA CON TRỎ / VÙNG NHỚ & ĐỌC _viewModels (+0x48)
// ============================================================================
typedef struct {
    float x;
    float y;
    float z;
} IpkVec3;

typedef struct {
    uintptr_t ptr;
    BOOL isClient;
    BOOL isAlly;
    float hp;
    IpkVec3 eyePos;
    IpkVec3 centerPos;
} IpkCharacterSnapshot;

static volatile uintptr_t g_unityBase = 0;
static volatile BOOL g_unityHookReady = NO;
static volatile uint64_t g_updHits = 0;
static volatile uintptr_t g_livePlayerCollection = 0;
static NSString *g_hookStatusMsg = @"Đang chờ nạp UnityFramework... (Tab GAME tạm ẩn)";

// RVA & Offset tham chiếu từ dump.cs của Urban Heat
static const uintptr_t kRvaCharacterViewModelUpdate = 0x6BA05A4ULL;
static const uintptr_t kOffPlayerColViewModels      = 0x48ULL;
static const uintptr_t kOffPlayerColClientVM        = 0x68ULL;
static const uintptr_t kOffCharIsClient             = 0xC8ULL;
static const uintptr_t kOffCharIsAlly               = 0xC9ULL;
static const uintptr_t kOffCharHealth               = 0x154ULL;
static const uintptr_t kOffCharEyePos               = 0x1ECULL;
static const uintptr_t kOffCharCenterPos            = 0x1F8ULL;
static const uintptr_t kOffIl2CppListItems          = 0x10ULL;
static const uintptr_t kOffIl2CppListSize           = 0x18ULL;

static void (*orig_CharacterViewModel_Update)(void *self,
                                            void *gameState,
                                            uint64_t entity,
                                            void *rawInputRef,
                                            void *playerCollectionModel) = NULL;

static BOOL IpkIsValidHeapPtr(uintptr_t p) {
    return (p >= 0x100000000ULL && p <= 0x2FFFFFFFFFULL && ((p & 0x7ULL) == 0));
}

static BOOL IpkIsAddrReadable(uintptr_t addr, size_t len) {
    if (addr == 0 || len == 0) return NO;
    vm_address_t qAddr = (vm_address_t)addr;
    vm_size_t qSize = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    vm_region_basic_info_data_64_t info;
    mach_port_t objName = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(),
                                    &qAddr,
                                    &qSize,
                                    VM_REGION_BASIC_INFO_COUNT_64,
                                    (vm_region_info_t)&info,
                                    &count,
                                    &objName);
    if (kr != KERN_SUCCESS) return NO;
    uintptr_t start = addr;
    uintptr_t end = addr + len;
    if (end < start) return NO;
    return (start >= (uintptr_t)qAddr &&
            end <= ((uintptr_t)qAddr + (uintptr_t)qSize) &&
            (info.protection & VM_PROT_READ) != 0);
}

static BOOL IpkReadBytes(uintptr_t addr, void *outBuf, size_t len) {
    if (!outBuf || len == 0 || !IpkIsAddrReadable(addr, len)) return NO;
    memcpy(outBuf, (const void *)addr, len);
    return YES;
}

static void hook_CharacterViewModel_Update(void *self,
                                           void *gameState,
                                           uint64_t entity,
                                           void *rawInputRef,
                                           void *playerCollectionModel) {
    if (IpkIsValidHeapPtr((uintptr_t)playerCollectionModel)) {
        g_livePlayerCollection = (uintptr_t)playerCollectionModel;
    }
    g_updHits++;
    if (orig_CharacterViewModel_Update) {
        orig_CharacterViewModel_Update(self, gameState, entity, rawInputRef, playerCollectionModel);
    }
}

static NSUInteger IpkReadViewModels(uintptr_t playerColPtr,
                                    IpkCharacterSnapshot *outArr,
                                    NSUInteger maxCount,
                                    uintptr_t *outClientVM) {
    if (outClientVM) *outClientVM = 0;
    if (!IpkIsValidHeapPtr(playerColPtr) || !outArr || maxCount == 0) return 0;

    uintptr_t clientPtr = 0;
    if (IpkReadBytes(playerColPtr + kOffPlayerColClientVM, &clientPtr, sizeof(clientPtr)) &&
        IpkIsValidHeapPtr(clientPtr) && outClientVM) {
        *outClientVM = clientPtr;
    }

    uintptr_t listPtr = 0;
    if (!IpkReadBytes(playerColPtr + kOffPlayerColViewModels, &listPtr, sizeof(listPtr)) ||
        !IpkIsValidHeapPtr(listPtr)) {
        return 0;
    }

    uintptr_t itemsArrayPtr = 0;
    int32_t listSize = 0;
    if (!IpkReadBytes(listPtr + kOffIl2CppListItems, &itemsArrayPtr, sizeof(itemsArrayPtr)) ||
        !IpkReadBytes(listPtr + kOffIl2CppListSize, &listSize, sizeof(listSize))) {
        return 0;
    }

    if (!IpkIsValidHeapPtr(itemsArrayPtr) || listSize <= 0) return 0;

    uintptr_t firstElemAddr = itemsArrayPtr + 0x20ULL;
    NSUInteger countToRead = MIN((NSUInteger)listSize, maxCount);
    if (!IpkIsAddrReadable(firstElemAddr, countToRead * sizeof(uintptr_t))) {
        return 0;
    }

    NSUInteger validCount = 0;
    for (NSUInteger i = 0; i < countToRead; i++) {
        uintptr_t vmPtr = 0;
        if (!IpkReadBytes(firstElemAddr + i * sizeof(uintptr_t), &vmPtr, sizeof(vmPtr)) ||
            !IpkIsValidHeapPtr(vmPtr)) {
            continue;
        }

        uint8_t isClientByte = 0;
        uint8_t isAllyByte = 0;
        float hpVal = 0.0f;
        IpkVec3 eye = {0};
        IpkVec3 center = {0};

        IpkReadBytes(vmPtr + kOffCharIsClient, &isClientByte, sizeof(isClientByte));
        IpkReadBytes(vmPtr + kOffCharIsAlly, &isAllyByte, sizeof(isAllyByte));
        IpkReadBytes(vmPtr + kOffCharHealth, &hpVal, sizeof(hpVal));
        IpkReadBytes(vmPtr + kOffCharEyePos, &eye, sizeof(eye));
        IpkReadBytes(vmPtr + kOffCharCenterPos, &center, sizeof(center));

        IpkCharacterSnapshot snap;
        snap.ptr = vmPtr;
        snap.isClient = (isClientByte != 0);
        snap.isAlly = (isAllyByte != 0);
        snap.hp = hpVal;
        snap.eyePos = eye;
        snap.centerPos = center;

        outArr[validCount++] = snap;
    }

    return validCount;
}

// ============================================================================
// 3. GIAO DIỆN BÁM THEO MÀN HÌNH NGANG + ẨN TAB GAME CHƯA HOOK XONG
// ============================================================================
@interface UrbanOrientationVC : UIViewController
@property (nonatomic, copy) void (^onSizeTransition)(CGSize newSize);
@end

@implementation UrbanOrientationVC
- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape | UIInterfaceOrientationMaskPortrait;
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    void (^callback)(CGSize) = self.onSizeTransition;
    if (callback) {
        [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> _Nonnull context) {
            (void)context;
            callback(size);
        } completion:^(id<UIViewControllerTransitionCoordinatorContext> _Nonnull context) {
            (void)context;
            callback(size);
        }];
    }
}
@end

@interface UrbanModWindow : UIWindow
@end

@implementation UrbanModWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

@interface UrbanModController : NSObject
@property (nonatomic, strong) UrbanModWindow *win;
@property (nonatomic, strong) UIButton *fabBtn;
@property (nonatomic, strong) UIView *panelView;
@property (nonatomic, strong) UILabel *statusBanner;
@property (nonatomic, strong) UIView *leftCol;
@property (nonatomic, strong) UIView *rightCol;
@property (nonatomic, strong) UILabel *rightText;
@property (nonatomic, strong) UIButton *tabInfoBtn;
@property (nonatomic, strong) UIButton *tabGameBtn;
@property (nonatomic, assign) NSInteger currentTab;
+ (instancetype)shared;
- (void)setupIfNeeded;
- (void)layoutForSize:(CGSize)size;
- (void)refreshUI;
@end

@implementation UrbanModController

+ (instancetype)shared {
    static UrbanModController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[UrbanModController alloc] init];
        inst.currentTab = 0;
    });
    return inst;
}

- (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState == UISceneActivationStateForegroundActive ||
                ws.activationState == UISceneActivationStateForegroundInactive) {
                return ws;
            }
        }
    }
    return nil;
}

- (CGSize)currentGameBoundsSize {
    UIWindowScene *ws = [self activeWindowScene];
    CGSize sz = CGSizeZero;
    if (ws && !CGRectIsEmpty(ws.coordinateSpace.bounds)) {
        sz = ws.coordinateSpace.bounds.size;
    } else {
        sz = [UIScreen mainScreen].bounds.size;
    }

    BOOL sceneLandscape = NO;
    if (ws) {
        UIInterfaceOrientation ori = ws.interfaceOrientation;
        sceneLandscape = (ori == UIInterfaceOrientationLandscapeLeft || ori == UIInterfaceOrientationLandscapeRight);
    }
    if (sceneLandscape && sz.width < sz.height) {
        CGFloat tmp = sz.width;
        sz.width = sz.height;
        sz.height = tmp;
    }
    return sz;
}

- (void)setupIfNeeded {
    if (self.win) {
        [self layoutForSize:[self currentGameBoundsSize]];
        [self refreshUI];
        return;
    }

    CGSize sz = [self currentGameBoundsSize];
    CGRect b = CGRectMake(0, 0, sz.width, sz.height);
    UIWindowScene *scene = [self activeWindowScene];
    if (scene) {
        self.win = [[UrbanModWindow alloc] initWithWindowScene:scene];
    } else {
        self.win = [[UrbanModWindow alloc] initWithFrame:b];
    }

    self.win.frame = b;
    self.win.windowLevel = UIWindowLevelAlert + 50;
    self.win.backgroundColor = [UIColor clearColor];

    UrbanOrientationVC *vc = [[UrbanOrientationVC alloc] init];
    vc.view.frame = b;
    vc.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) weakSelf = self;
    vc.onSizeTransition = ^(CGSize newSize) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf layoutForSize:newSize];
        [strongSelf refreshUI];
    };
    self.win.rootViewController = vc;

    self.fabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fabBtn.frame = CGRectMake(24, 56, 44, 44);
    self.fabBtn.layer.cornerRadius = 22;
    self.fabBtn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.85];
    self.fabBtn.layer.borderWidth = 1.5;
    self.fabBtn.layer.borderColor = [UIColor systemPurpleColor].CGColor;
    [self.fabBtn setTitle:@"UH" forState:UIControlStateNormal];
    [self.fabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.fabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [self.fabBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.fabBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panFab:)]];
    [vc.view addSubview:self.fabBtn];

    self.panelView = [[UIView alloc] initWithFrame:CGRectMake(80, 36, 480, 260)];
    self.panelView.backgroundColor = [UIColor colorWithRed:0.09 green:0.09 blue:0.12 alpha:0.95];
    self.panelView.layer.cornerRadius = 12;
    self.panelView.layer.borderWidth = 1.0;
    self.panelView.layer.borderColor = [UIColor darkGrayColor].CGColor;
    self.panelView.hidden = YES;
    [vc.view addSubview:self.panelView];

    self.statusBanner = [[UILabel alloc] init];
    self.statusBanner.font = [UIFont boldSystemFontOfSize:11];
    self.statusBanner.textAlignment = NSTextAlignmentCenter;
    self.statusBanner.layer.cornerRadius = 6;
    self.statusBanner.layer.masksToBounds = YES;
    [self.panelView addSubview:self.statusBanner];

    self.leftCol = [[UIView alloc] init];
    self.leftCol.backgroundColor = [UIColor colorWithRed:0.13 green:0.13 blue:0.17 alpha:0.92];
    self.leftCol.layer.cornerRadius = 8;
    [self.panelView addSubview:self.leftCol];

    UILabel *leftLbl = [[UILabel alloc] initWithFrame:CGRectMake(8, 8, 120, 140)];
    leftLbl.text = @"URBAN HEAT\n• Dobby + Fallback\n• ViewModels\n• Landscape UI";
    leftLbl.textColor = [UIColor whiteColor];
    leftLbl.font = [UIFont systemFontOfSize:11];
    leftLbl.numberOfLines = 0;
    leftLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.leftCol addSubview:leftLbl];

    self.rightCol = [[UIView alloc] init];
    self.rightCol.backgroundColor = [UIColor colorWithRed:0.13 green:0.13 blue:0.17 alpha:0.92];
    self.rightCol.layer.cornerRadius = 8;
    [self.panelView addSubview:self.rightCol];

    self.rightText = [[UILabel alloc] init];
    self.rightText.textColor = [UIColor whiteColor];
    self.rightText.font = [UIFont systemFontOfSize:11];
    self.rightText.numberOfLines = 0;
    [self.rightCol addSubview:self.rightText];

    self.tabInfoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.tabInfoBtn setTitle:@"INFO / VM" forState:UIControlStateNormal];
    self.tabInfoBtn.backgroundColor = [UIColor colorWithRed:0.24 green:0.20 blue:0.38 alpha:1.0];
    self.tabInfoBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    self.tabInfoBtn.layer.cornerRadius = 7;
    [self.tabInfoBtn addTarget:self action:@selector(onTapInfo) forControlEvents:UIControlEventTouchUpInside];
    [self.panelView addSubview:self.tabInfoBtn];

    self.tabGameBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.tabGameBtn setTitle:@"GAME" forState:UIControlStateNormal];
    self.tabGameBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.38 blue:0.24 alpha:1.0];
    [self.tabGameBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.tabGameBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    self.tabGameBtn.layer.cornerRadius = 7;
    [self.tabGameBtn addTarget:self action:@selector(onTapGame) forControlEvents:UIControlEventTouchUpInside];
    [self.panelView addSubview:self.tabGameBtn];

    [self layoutForSize:sz];
    self.win.hidden = NO;
    [self refreshUI];
}

- (void)layoutForSize:(CGSize)sz {
    if (!self.win || !self.panelView || !self.fabBtn) return;
    if (sz.width <= 0 || sz.height <= 0) {
        sz = [self currentGameBoundsSize];
    }

    UIWindowScene *ws = [self activeWindowScene];
    if (ws && (ws.interfaceOrientation == UIInterfaceOrientationLandscapeLeft ||
               ws.interfaceOrientation == UIInterfaceOrientationLandscapeRight) &&
        sz.width < sz.height) {
        CGFloat tmp = sz.width;
        sz.width = sz.height;
        sz.height = tmp;
    }

    CGRect b = CGRectMake(0, 0, sz.width, sz.height);
    self.win.frame = b;
    if (self.win.rootViewController) {
        self.win.rootViewController.view.frame = b;
    }

    CGFloat fx = MIN(MAX(16.0, self.fabBtn.frame.origin.x), MAX(16.0, sz.width - 60.0));
    CGFloat fy = MIN(MAX(24.0, self.fabBtn.frame.origin.y), MAX(24.0, sz.height - 60.0));
    self.fabBtn.frame = CGRectMake(fx, fy, 44, 44);

    CGFloat pad = 16.0;
    BOOL isLandscape = (sz.width > sz.height);
    CGFloat pw = isLandscape ? MIN(520.0, MAX(300.0, sz.width - 104.0))
                             : MIN(360.0, MAX(250.0, sz.width - pad * 2.0));
    CGFloat ph = isLandscape ? MIN(270.0, MAX(180.0, sz.height - 36.0))
                             : MIN(300.0, MAX(190.0, sz.height - 140.0));

    CGFloat px = isLandscape ? MIN(MAX(78.0, CGRectGetMaxX(self.fabBtn.frame) + 12.0), MAX(pad, sz.width - pw - pad))
                             : (sz.width - pw) * 0.5;
    CGFloat py = isLandscape ? MIN(MAX(18.0, self.fabBtn.frame.origin.y - 10.0), MAX(18.0, sz.height - ph - 18.0))
                             : MIN(MAX(110.0, CGRectGetMaxY(self.fabBtn.frame) + 10.0), MAX(16.0, sz.height - ph - 16.0));

    self.panelView.frame = CGRectMake(px, py, pw, ph);
    self.statusBanner.frame = CGRectMake(10, 8, pw - 20, 26);

    CGFloat topY = 40;
    CGFloat tabH = 36;
    CGFloat bodyH = ph - topY - tabH - 10;
    CGFloat leftW = (pw - 28) * 0.34;
    CGFloat rightW = (pw - 28) - leftW;

    self.leftCol.frame = CGRectMake(10, topY, leftW, bodyH);
    self.rightCol.frame = CGRectMake(18 + leftW, topY, rightW, bodyH);
    self.rightText.frame = CGRectMake(10, 6, rightW - 20, bodyH - 12);

    CGFloat tabY = ph - tabH - 4;
    CGFloat halfW = (pw - 24) * 0.5;
    self.tabInfoBtn.frame = CGRectMake(10, tabY, halfW, tabH - 4);
    self.tabGameBtn.frame = CGRectMake(14 + halfW, tabY, halfW, tabH - 4);
}

- (void)togglePanel {
    self.panelView.hidden = !self.panelView.hidden;
    if (!self.panelView.hidden) {
        [self layoutForSize:[self currentGameBoundsSize]];
        [self refreshUI];
    }
}

- (void)panFab:(UIPanGestureRecognizer *)pan {
    if (!self.win || !self.fabBtn) return;
    CGSize sz = [self currentGameBoundsSize];
    CGPoint d = [pan translationInView:self.win];
    CGFloat nx = MIN(MAX(16.0, self.fabBtn.frame.origin.x + d.x), MAX(16.0, sz.width - 60.0));
    CGFloat ny = MIN(MAX(24.0, self.fabBtn.frame.origin.y + d.y), MAX(24.0, sz.height - 60.0));
    self.fabBtn.frame = CGRectMake(nx, ny, 44, 44);
    [pan setTranslation:CGPointZero inView:self.win];
    if (!self.panelView.hidden) {
        [self layoutForSize:sz];
    }
}

- (void)onTapInfo {
    self.currentTab = 0;
    [self refreshUI];
}

- (void)onTapGame {
    if (!g_unityHookReady) {
        self.currentTab = 0;
        [self refreshUI];
        return;
    }
    self.currentTab = 1;
    [self refreshUI];
}

- (void)refreshUI {
    BOOL ready = g_unityHookReady;

    // Ẩn tab GAME khi UnityFramework chưa hook xong hoặc hook lỗi
    self.tabGameBtn.hidden = !ready;
    self.tabGameBtn.enabled = ready;
    self.tabGameBtn.alpha = ready ? 1.0 : 0.0;

    if (!ready && self.currentTab == 1) {
        self.currentTab = 0;
    }

    if (ready) {
        self.statusBanner.backgroundColor = [UIColor colorWithRed:0.12 green:0.32 blue:0.18 alpha:0.95];
        self.statusBanner.textColor = [UIColor colorWithRed:0.65 green:1.0 blue:0.72 alpha:1.0];
        self.statusBanner.text = [NSString stringWithFormat:@"%@ OK (0x%llx) • Tab GAME mở",
                                  g_activeHookEngine, (uint64_t)g_unityBase];
    } else {
        self.statusBanner.backgroundColor = [UIColor colorWithRed:0.42 green:0.14 blue:0.14 alpha:0.95];
        self.statusBanner.textColor = [UIColor colorWithRed:1.0 green:0.75 blue:0.75 alpha:1.0];
        self.statusBanner.text = g_hookStatusMsg;
    }

    IpkCharacterSnapshot snaps[8];
    uintptr_t clientVM = 0;
    NSUInteger vmCount = IpkReadViewModels(g_livePlayerCollection, snaps, 8, &clientVM);

    if (self.currentTab == 0) {
        NSMutableString *vmLines = [NSMutableString string];
        for (NSUInteger i = 0; i < MIN(vmCount, (NSUInteger)3); i++) {
            [vmLines appendFormat:@"VM[%lu]: 0x%llx HP:%.0f %s\n",
             (unsigned long)i,
             (uint64_t)snaps[i].ptr,
             snaps[i].hp,
             snaps[i].isClient ? "(Client)" : (snaps[i].isAlly ? "(Ally)" : "(Enemy)")];
        }
        if (vmCount == 0) {
            [vmLines appendString:@"Chưa có danh sách _viewModels (+0x48)\n"];
        }

        self.rightText.text = [NSString stringWithFormat:
            @"Hook: %@ (%@ | code:%d)\n"
            @"Dobby:%@ | FB:%@\n"
            @"Base: 0x%llx | Upd: %llu\n"
            @"Col: 0x%llx | VMs: %lu\n%@",
            ready ? @"READY" : @"WAITING",
            g_activeHookEngine,
            g_lastDobbyCode,
            g_dobbyAvailable ? @"OK" : @"NO",
            g_fallbackHookAvailable ? @"OK" : @"NO",
            (uint64_t)g_unityBase,
            g_updHits,
            (uint64_t)g_livePlayerCollection,
            (unsigned long)vmCount,
            vmLines];
    } else {
        self.rightText.text = [NSString stringWithFormat:
            @"TAB GAME SẴN SÀNG (%@)\n"
            @"UnityBase: 0x%llx\n"
            @"PlayerCollection: 0x%llx\n"
            @"ClientViewModel: 0x%llx\n"
            @"Số ViewModel đọc được: %lu",
            g_activeHookEngine,
            (uint64_t)g_unityBase,
            (uint64_t)g_livePlayerCollection,
            (uint64_t)clientVM,
            (unsigned long)vmCount];
    }
}

@end

// ============================================================================
// 4. ĐỢI UNITYFRAMEWORK NẠP XONG RỒI MỚI HOOK
// ============================================================================
static void InstallUnityHooksOnce(uintptr_t baseAddr) {
    static dispatch_once_t hookOnce;
    dispatch_once(&hookOnce, ^{
        g_unityBase = baseAddr;
        IpkProbeHookBackends();

        uintptr_t targetAddr = baseAddr + kRvaCharacterViewModelUpdate;
        if (!IpkIsAddrReadable(targetAddr, 16)) {
            g_unityHookReady = NO;
            g_hookStatusMsg = @"UnityFramework đã nạp nhưng vùng hook chưa đọc được (Tab GAME ẩn)";
            dispatch_async(dispatch_get_main_queue(), ^{
                [[UrbanModController shared] layoutForSize:[[UrbanModController shared] currentGameBoundsSize]];
                [[UrbanModController shared] refreshUI];
            });
            return;
        }

        BOOL hooked = IpkSafeHookWithFallback((void *)targetAddr,
                                              (void *)hook_CharacterViewModel_Update,
                                              (void **)&orig_CharacterViewModel_Update);
        g_unityHookReady = hooked ? YES : NO;
        if (hooked) {
            g_hookStatusMsg = [NSString stringWithFormat:@"Hook thành công qua %@", g_activeHookEngine];
        } else {
            g_hookStatusMsg = [NSString stringWithFormat:@"Dobby lỗi (%d) & thiếu hook dự phòng", g_lastDobbyCode];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [[UrbanModController shared] layoutForSize:[[UrbanModController shared] currentGameBoundsSize]];
            [[UrbanModController shared] refreshUI];
        });
    });
}

static void OnImageAdded(const struct mach_header *mh, intptr_t slide) {
    (void)slide;
    int32_t count = (int32_t)_dyld_image_count();
    for (int32_t i = 0; i < count; i++) {
        const struct mach_header *hdr = _dyld_get_image_header((uint32_t)i);
        if (hdr == mh) {
            const char *name = _dyld_get_image_name((uint32_t)i);
            if (name && strstr(name, "UnityFramework") != NULL) {
                InstallUnityHooksOnce((uintptr_t)mh);
            }
            break;
        }
    }
}

%ctor {
    @autoreleasepool {
        IpkProbeHookBackends();
        _dyld_register_func_for_add_image(OnImageAdded);

        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [[UrbanModController shared] setupIfNeeded];
            });
        });

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            (void)note;
            [[UrbanModController shared] setupIfNeeded];
        }];
    }
}
