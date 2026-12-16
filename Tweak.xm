#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>

#if defined(__has_include)
#if __has_include(<substrate.h>)
#import <substrate.h>
#endif
#endif

// ============================================================================
// 1. FALLBACK MSHookFunction KHI KÝ QUA ESIGN / THIẾU SYMBOL LÚC LINK
// ============================================================================
typedef void (*IpkMSHookFunctionFn)(void *symbol, void *replace, void **result);

static IpkMSHookFunctionFn IpkResolveMSHookFunction(void) {
    static IpkMSHookFunctionFn s_fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
#ifdef MSHookFunction
        s_fn = (IpkMSHookFunctionFn)&MSHookFunction;
#endif
        if (!s_fn) {
            s_fn = (IpkMSHookFunctionFn)dlsym(RTLD_DEFAULT, "MSHookFunction");
        }
        if (!s_fn) {
            int32_t count = (int32_t)_dyld_image_count();
            for (int32_t i = 0; i < count; i++) {
                const char *imgName = _dyld_get_image_name((uint32_t)i);
                if (!imgName) continue;
                if (strstr(imgName, "Substrate") ||
                    strstr(imgName, "ellekit") ||
                    strstr(imgName, "substitute") ||
                    strstr(imgName, "fishhook")) {
                    void *h = dlopen(imgName, RTLD_LAZY);
                    if (h) {
                        IpkMSHookFunctionFn found = (IpkMSHookFunctionFn)dlsym(h, "MSHookFunction");
                        if (found) {
                            s_fn = found;
                            break;
                        }
                    }
                }
            }
        }
    });
    return s_fn;
}

static BOOL IpkSafeHookFunction(void *symbol, void *replace, void **result) {
    if (!symbol || !replace) return NO;
    IpkMSHookFunctionFn fn = IpkResolveMSHookFunction();
    if (!fn) return NO;
    fn(symbol, replace, result);
    return YES;
}

// ============================================================================
// 2. CẤU HÌNH CHỨC NĂNG MOD & LƯU TRẠNG THÁI (NSUserDefaults)
// ============================================================================
typedef struct {
    BOOL espEnabled;
    BOOL aimAssistEnabled;
    BOOL spreadFixEnabled;
    BOOL fovModEnabled;
    BOOL enemyOnly;
    float customFov;
} IpkModConfig;

static IpkModConfig g_modCfg = {
    .espEnabled = NO,
    .aimAssistEnabled = NO,
    .spreadFixEnabled = NO,
    .fovModEnabled = NO,
    .enemyOnly = YES,
    .customFov = 75.0f
};

static NSString *const kIpkCfgKeyEsp       = @"IpkUrban_EspEnabled";
static NSString *const kIpkCfgKeyAim       = @"IpkUrban_AimEnabled";
static NSString *const kIpkCfgKeySpread    = @"IpkUrban_SpreadEnabled";
static NSString *const kIpkCfgKeyFov       = @"IpkUrban_FovEnabled";
static NSString *const kIpkCfgKeyEnemyOnly = @"IpkUrban_EnemyOnly";
static NSString *const kIpkCfgKeyCustomFov = @"IpkUrban_CustomFov";

static void IpkLoadModConfig(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:kIpkCfgKeyEsp] != nil)       g_modCfg.espEnabled = [ud boolForKey:kIpkCfgKeyEsp];
    if ([ud objectForKey:kIpkCfgKeyAim] != nil)       g_modCfg.aimAssistEnabled = [ud boolForKey:kIpkCfgKeyAim];
    if ([ud objectForKey:kIpkCfgKeySpread] != nil)    g_modCfg.spreadFixEnabled = [ud boolForKey:kIpkCfgKeySpread];
    if ([ud objectForKey:kIpkCfgKeyFov] != nil)       g_modCfg.fovModEnabled = [ud boolForKey:kIpkCfgKeyFov];
    if ([ud objectForKey:kIpkCfgKeyEnemyOnly] != nil) g_modCfg.enemyOnly = [ud boolForKey:kIpkCfgKeyEnemyOnly];
    float savedFov = [ud floatForKey:kIpkCfgKeyCustomFov];
    if (savedFov >= 50.0f && savedFov <= 120.0f) {
        g_modCfg.customFov = savedFov;
    }
}

static void IpkSaveModConfig(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:g_modCfg.espEnabled forKey:kIpkCfgKeyEsp];
    [ud setBool:g_modCfg.aimAssistEnabled forKey:kIpkCfgKeyAim];
    [ud setBool:g_modCfg.spreadFixEnabled forKey:kIpkCfgKeySpread];
    [ud setBool:g_modCfg.fovModEnabled forKey:kIpkCfgKeyFov];
    [ud setBool:g_modCfg.enemyOnly forKey:kIpkCfgKeyEnemyOnly];
    [ud setFloat:g_modCfg.customFov forKey:kIpkCfgKeyCustomFov];
    [ud synchronize];
}

static void IpkResetModConfig(void) {
    g_modCfg.espEnabled = NO;
    g_modCfg.aimAssistEnabled = NO;
    g_modCfg.spreadFixEnabled = NO;
    g_modCfg.fovModEnabled = NO;
    g_modCfg.enemyOnly = YES;
    g_modCfg.customFov = 75.0f;
    IpkSaveModConfig();
}

// ============================================================================
// 3. TRẠNG THÁI HOOK UNITYFRAMEWORK & ĐỌC _viewModels (+0x48)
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
static volatile BOOL g_mshookAvailable = NO;
static volatile uint64_t g_updHits = 0;
static volatile uintptr_t g_livePlayerCollection = 0;
static NSString *g_hookStatusMsg = @"Đang chờ nạp UnityFramework... (Tab GAME tạm ẩn)";

// RVA & Offset tham chiếu từ dump.cs của Urban Heat
static const uintptr_t kRvaCharacterViewModelUpdate = 0x6BA05A4ULL;
static const uintptr_t kRvaSpreadInterpolate         = 0x24AEFD0ULL;
static const uintptr_t kRvaCameraSetFov              = 0x8472318ULL;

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
static float (*orig_Spread_Interpolate)(void *self, float a, float b, float t) = NULL;
static void (*orig_Camera_set_fieldOfView)(void *cam, float fov) = NULL;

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

static float hook_Spread_Interpolate(void *self, float a, float b, float t) {
    if (g_unityHookReady && g_modCfg.spreadFixEnabled) {
        return orig_Spread_Interpolate ? orig_Spread_Interpolate(self, 0.0f, 0.0f, 0.0f) : 0.0f;
    }
    return orig_Spread_Interpolate ? orig_Spread_Interpolate(self, a, b, t) : b;
}

static void hook_Camera_set_fieldOfView(void *cam, float fov) {
    float targetFov = (g_unityHookReady && g_modCfg.fovModEnabled) ? g_modCfg.customFov : fov;
    if (orig_Camera_set_fieldOfView) {
        orig_Camera_set_fieldOfView(cam, targetFov);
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

        BOOL isClient = (isClientByte != 0);
        BOOL isAlly = (isAllyByte != 0);
        if (g_modCfg.enemyOnly && (isClient || isAlly)) {
            continue;
        }

        IpkCharacterSnapshot snap;
        snap.ptr = vmPtr;
        snap.isClient = isClient;
        snap.isAlly = isAlly;
        snap.hp = hpVal;
        snap.eyePos = eye;
        snap.centerPos = center;
        outArr[validCount++] = snap;
    }

    return validCount;
}

// ============================================================================
// 4. GIAO DIỆN KHÔNG ÉP DỌC + ẨN TAB GAME CHƯA HOOK XONG + NÚT CHỨC NĂNG
// ============================================================================
@interface UrbanOrientationVC : UIViewController
@property (nonatomic, copy) void (^onSizeTransition)(CGSize newSize);
@end

@implementation UrbanOrientationVC
- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAllButUpsideDown;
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
@property (nonatomic, strong) UILabel *infoTextLabel;
@property (nonatomic, strong) UIView *gameControlsContainer;
@property (nonatomic, strong) UIButton *btnEsp;
@property (nonatomic, strong) UIButton *btnAim;
@property (nonatomic, strong) UIButton *btnSpread;
@property (nonatomic, strong) UIButton *btnFov;
@property (nonatomic, strong) UIButton *btnEnemyOnly;
@property (nonatomic, strong) UIButton *btnSaveCfg;
@property (nonatomic, strong) UIButton *btnResetCfg;
@property (nonatomic, strong) UILabel *gameSummaryLabel;
@property (nonatomic, strong) UIButton *tabInfoBtn;
@property (nonatomic, strong) UIButton *tabGameBtn;
@property (nonatomic, assign) NSInteger currentTab; // 0 = Info/VM, 1 = Game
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

- (CGSize)currentBoundsSize {
    UIWindowScene *ws = [self activeWindowScene];
    if (ws && !CGRectIsEmpty(ws.coordinateSpace.bounds)) {
        return ws.coordinateSpace.bounds.size;
    }
    return [UIScreen mainScreen].bounds.size;
}

- (UIButton *)makeToggleButtonWithTitle:(NSString *)title frame:(CGRect)frame action:(SEL)sel {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.frame = frame;
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:10];
    btn.layer.cornerRadius = 6;
    btn.layer.borderWidth = 1.0;
    btn.layer.borderColor = [UIColor colorWithRed:0.55 green:0.35 blue:0.85 alpha:0.9].CGColor;
    [btn addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)setupIfNeeded {
    if (self.win) {
        [self layoutForSize:[self currentBoundsSize]];
        [self refreshUI];
        return;
    }

    CGSize sz = [self currentBoundsSize];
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
    self.fabBtn.frame = CGRectMake(20, 90, 44, 44);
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

    self.panelView = [[UIView alloc] initWithFrame:CGRectMake(74, 38, 480, 270)];
    self.panelView.backgroundColor = [UIColor colorWithRed:0.09 green:0.09 blue:0.12 alpha:0.96];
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
    leftLbl.text = @"URBAN HEAT\n• Gate dyld\n• ViewModels\n• Config Save";
    leftLbl.textColor = [UIColor whiteColor];
    leftLbl.font = [UIFont systemFontOfSize:11];
    leftLbl.numberOfLines = 0;
    leftLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.leftCol addSubview:leftLbl];

    self.rightCol = [[UIView alloc] init];
    self.rightCol.backgroundColor = [UIColor colorWithRed:0.13 green:0.13 blue:0.17 alpha:0.92];
    self.rightCol.layer.cornerRadius = 8;
    [self.panelView addSubview:self.rightCol];

    self.infoTextLabel = [[UILabel alloc] init];
    self.infoTextLabel.textColor = [UIColor whiteColor];
    self.infoTextLabel.font = [UIFont systemFontOfSize:11];
    self.infoTextLabel.numberOfLines = 0;
    [self.rightCol addSubview:self.infoTextLabel];

    self.gameControlsContainer = [[UIView alloc] init];
    self.gameControlsContainer.backgroundColor = [UIColor clearColor];
    self.gameControlsContainer.hidden = YES;
    [self.rightCol addSubview:self.gameControlsContainer];

    self.btnEsp       = [self makeToggleButtonWithTitle:@"ESP" frame:CGRectZero action:@selector(toggleEsp)];
    self.btnAim       = [self makeToggleButtonWithTitle:@"AIM ASSIST" frame:CGRectZero action:@selector(toggleAim)];
    self.btnSpread    = [self makeToggleButtonWithTitle:@"NO SPREAD" frame:CGRectZero action:@selector(toggleSpread)];
    self.btnFov       = [self makeToggleButtonWithTitle:@"CAM FOV" frame:CGRectZero action:@selector(toggleFov)];
    self.btnEnemyOnly = [self makeToggleButtonWithTitle:@"ENEMY ONLY" frame:CGRectZero action:@selector(toggleEnemyOnly)];
    self.btnSaveCfg   = [self makeToggleButtonWithTitle:@"LƯU CẤU HÌNH" frame:CGRectZero action:@selector(saveConfigTapped)];
    self.btnResetCfg  = [self makeToggleButtonWithTitle:@"RESET CFG" frame:CGRectZero action:@selector(resetConfigTapped)];

    [self.gameControlsContainer addSubview:self.btnEsp];
    [self.gameControlsContainer addSubview:self.btnAim];
    [self.gameControlsContainer addSubview:self.btnSpread];
    [self.gameControlsContainer addSubview:self.btnFov];
    [self.gameControlsContainer addSubview:self.btnEnemyOnly];
    [self.gameControlsContainer addSubview:self.btnSaveCfg];
    [self.gameControlsContainer addSubview:self.btnResetCfg];

    self.gameSummaryLabel = [[UILabel alloc] init];
    self.gameSummaryLabel.textColor = [UIColor colorWithRed:0.80 green:0.92 blue:1.0 alpha:1.0];
    self.gameSummaryLabel.font = [UIFont systemFontOfSize:10];
    self.gameSummaryLabel.numberOfLines = 0;
    [self.gameControlsContainer addSubview:self.gameSummaryLabel];

    self.tabInfoBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.tabInfoBtn setTitle:@"INFO / VM" forState:UIControlStateNormal];
    self.tabInfoBtn.backgroundColor = [UIColor colorWithRed:0.24 green:0.20 blue:0.38 alpha:1.0];
    [self.tabInfoBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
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
        sz = [self currentBoundsSize];
    }

    CGRect b = CGRectMake(0, 0, sz.width, sz.height);
    self.win.frame = b;
    if (self.win.rootViewController) {
        self.win.rootViewController.view.frame = b;
    }

    CGFloat fx = MIN(MAX(12.0, self.fabBtn.frame.origin.x), MAX(12.0, sz.width - 56.0));
    CGFloat fy = MIN(MAX(20.0, self.fabBtn.frame.origin.y), MAX(20.0, sz.height - 56.0));
    self.fabBtn.frame = CGRectMake(fx, fy, 44, 44);

    CGFloat pad = 12.0;
    BOOL isLandscape = (sz.width > sz.height);
    CGFloat pw = isLandscape ? MIN(520.0, MAX(280.0, sz.width - 84.0))
                             : MIN(360.0, MAX(250.0, sz.width - pad * 2.0));
    CGFloat ph = isLandscape ? MIN(285.0, MAX(180.0, sz.height - 32.0))
                             : MIN(310.0, MAX(190.0, sz.height - 140.0));

    CGFloat px = isLandscape ? MIN(MAX(72.0, CGRectGetMaxX(self.fabBtn.frame) + 10.0), MAX(pad, sz.width - pw - pad))
                             : (sz.width - pw) * 0.5;
    CGFloat py = isLandscape ? MIN(MAX(16.0, self.fabBtn.frame.origin.y - 12.0), MAX(16.0, sz.height - ph - 16.0))
                             : MIN(MAX(110.0, CGRectGetMaxY(self.fabBtn.frame) + 10.0), MAX(16.0, sz.height - ph - 16.0));

    self.panelView.frame = CGRectMake(px, py, pw, ph);
    self.statusBanner.frame = CGRectMake(10, 8, pw - 20, 26);

    CGFloat topY = 40;
    CGFloat tabH = 36;
    CGFloat bodyH = ph - topY - tabH - 10;
    CGFloat leftW = (pw - 28) * 0.30;
    CGFloat rightW = (pw - 28) - leftW;

    self.leftCol.frame = CGRectMake(10, topY, leftW, bodyH);
    self.rightCol.frame = CGRectMake(18 + leftW, topY, rightW, bodyH);
    self.infoTextLabel.frame = CGRectMake(10, 6, rightW - 20, bodyH - 12);

    self.gameControlsContainer.frame = CGRectMake(8, 6, rightW - 16, bodyH - 12);
    CGFloat cw = self.gameControlsContainer.bounds.size.width;
    CGFloat colGap = 8.0;
    CGFloat btnW = (cw - colGap) * 0.5;
    CGFloat btnH = 26.0;

    self.btnEsp.frame       = CGRectMake(0, 0, btnW, btnH);
    self.btnAim.frame       = CGRectMake(btnW + colGap, 0, btnW, btnH);
    self.btnSpread.frame    = CGRectMake(0, 32, btnW, btnH);
    self.btnFov.frame       = CGRectMake(btnW + colGap, 32, btnW, btnH);
    self.btnEnemyOnly.frame = CGRectMake(0, 64, cw, btnH);
    self.btnSaveCfg.frame   = CGRectMake(0, 96, btnW, btnH);
    self.btnResetCfg.frame  = CGRectMake(btnW + colGap, 96, btnW, btnH);
    self.gameSummaryLabel.frame = CGRectMake(0, 128, cw, MAX(24.0, self.gameControlsContainer.bounds.size.height - 128));

    CGFloat tabY = ph - tabH - 4;
    CGFloat halfW = (pw - 24) * 0.5;
    self.tabInfoBtn.frame = CGRectMake(10, tabY, halfW, tabH - 4);
    self.tabGameBtn.frame = CGRectMake(14 + halfW, tabY, halfW, tabH - 4);
}

- (void)styleToggle:(UIButton *)btn baseTitle:(NSString *)title active:(BOOL)on {
    [btn setTitle:[NSString stringWithFormat:@"%@: %@", title, on ? @"ON" : @"OFF"] forState:UIControlStateNormal];
    btn.backgroundColor = on ? [UIColor colorWithRed:0.15 green:0.42 blue:0.24 alpha:0.95]
                             : [UIColor colorWithRed:0.20 green:0.20 blue:0.26 alpha:0.95];
    [btn setTitleColor:(on ? [UIColor colorWithRed:0.70 green:1.0 blue:0.75 alpha:1.0] : [UIColor whiteColor])
              forState:UIControlStateNormal];
}

- (void)togglePanel {
    self.panelView.hidden = !self.panelView.hidden;
    if (!self.panelView.hidden) {
        [self layoutForSize:[self currentBoundsSize]];
        [self refreshUI];
    }
}

- (void)panFab:(UIPanGestureRecognizer *)pan {
    if (!self.win || !self.fabBtn) return;
    CGSize sz = [self currentBoundsSize];
    CGPoint d = [pan translationInView:self.win];
    CGFloat nx = MIN(MAX(12.0, self.fabBtn.frame.origin.x + d.x), MAX(12.0, sz.width - 56.0));
    CGFloat ny = MIN(MAX(20.0, self.fabBtn.frame.origin.y + d.y), MAX(20.0, sz.height - 56.0));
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

- (void)toggleEsp {
    if (!g_unityHookReady) return;
    g_modCfg.espEnabled = !g_modCfg.espEnabled;
    [self refreshUI];
}

- (void)toggleAim {
    if (!g_unityHookReady) return;
    g_modCfg.aimAssistEnabled = !g_modCfg.aimAssistEnabled;
    [self refreshUI];
}

- (void)toggleSpread {
    if (!g_unityHookReady) return;
    g_modCfg.spreadFixEnabled = !g_modCfg.spreadFixEnabled;
    [self refreshUI];
}

- (void)toggleFov {
    if (!g_unityHookReady) return;
    g_modCfg.fovModEnabled = !g_modCfg.fovModEnabled;
    [self refreshUI];
}

- (void)toggleEnemyOnly {
    if (!g_unityHookReady) return;
    g_modCfg.enemyOnly = !g_modCfg.enemyOnly;
    [self refreshUI];
}

- (void)saveConfigTapped {
    if (!g_unityHookReady) return;
    IpkSaveModConfig();
    self.statusBanner.text = @"Đã lưu cấu hình vào NSUserDefaults";
}

- (void)resetConfigTapped {
    if (!g_unityHookReady) return;
    IpkResetModConfig();
    [self refreshUI];
    self.statusBanner.text = @"Đã đặt lại cấu hình mặc định";
}

- (void)refreshUI {
    BOOL ready = g_unityHookReady;

    // Ẩn tab GAME khi UnityFramework chưa hook xong
    self.tabGameBtn.hidden = !ready;
    self.tabGameBtn.enabled = ready;
    self.tabGameBtn.alpha = ready ? 1.0 : 0.0;

    if (!ready && self.currentTab == 1) {
        self.currentTab = 0;
    }

    if (ready) {
        self.statusBanner.backgroundColor = [UIColor colorWithRed:0.12 green:0.32 blue:0.18 alpha:0.95];
        self.statusBanner.textColor = [UIColor colorWithRed:0.65 green:1.0 blue:0.72 alpha:1.0];
        self.statusBanner.text = [NSString stringWithFormat:@"UnityFramework OK (0x%llx) • Tab GAME đã mở", (uint64_t)g_unityBase];
    } else {
        self.statusBanner.backgroundColor = [UIColor colorWithRed:0.42 green:0.14 blue:0.14 alpha:0.95];
        self.statusBanner.textColor = [UIColor colorWithRed:1.0 green:0.75 blue:0.75 alpha:1.0];
        self.statusBanner.text = g_hookStatusMsg;
    }

    IpkCharacterSnapshot snaps[8];
    uintptr_t clientVM = 0;
    NSUInteger vmCount = IpkReadViewModels(g_livePlayerCollection, snaps, 8, &clientVM);

    if (self.currentTab == 0 || !ready) {
        self.infoTextLabel.hidden = NO;
        self.gameControlsContainer.hidden = YES;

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

        self.infoTextLabel.text = [NSString stringWithFormat:
            @"Hook: %@ | MSHook: %@\n"
            @"Base: 0x%llx | Upd: %llu\n"
            @"Col: 0x%llx | ClientVM: 0x%llx\n"
            @"VMs đọc được: %lu\n%@",
            ready ? @"READY" : @"WAITING",
            g_mshookAvailable ? @"OK" : @"MISSING",
            (uint64_t)g_unityBase,
            g_updHits,
            (uint64_t)g_livePlayerCollection,
            (uint64_t)clientVM,
            (unsigned long)vmCount,
            vmLines];
    } else {
        self.infoTextLabel.hidden = YES;
        self.gameControlsContainer.hidden = NO;

        [self styleToggle:self.btnEsp baseTitle:@"ESP" active:g_modCfg.espEnabled];
        [self styleToggle:self.btnAim baseTitle:@"AIM ASSIST" active:g_modCfg.aimAssistEnabled];
        [self styleToggle:self.btnSpread baseTitle:@"NO SPREAD" active:g_modCfg.spreadFixEnabled];
        [self styleToggle:self.btnFov baseTitle:@"CAM FOV" active:g_modCfg.fovModEnabled];
        [self styleToggle:self.btnEnemyOnly baseTitle:@"ENEMY ONLY" active:g_modCfg.enemyOnly];

        self.gameSummaryLabel.text = [NSString stringWithFormat:
            @"Col: 0x%llx | VM: %lu | FOV: %.0f",
            (uint64_t)g_livePlayerCollection,
            (unsigned long)vmCount,
            g_modCfg.customFov];
    }
}

@end

// ============================================================================
// 5. ĐỢI UNITYFRAMEWORK NẠP XONG RỒI MỚI HOOK
// ============================================================================
static void InstallUnityHooksOnce(uintptr_t baseAddr) {
    static dispatch_once_t hookOnce;
    dispatch_once(&hookOnce, ^{
        g_unityBase = baseAddr;
        g_mshookAvailable = (IpkResolveMSHookFunction() != NULL) ? YES : NO;

        if (!g_mshookAvailable) {
            g_unityHookReady = NO;
            g_hookStatusMsg = @"Thiếu MSHookFunction khi nạp/ký ESign (Tab GAME tạm ẩn)";
            dispatch_async(dispatch_get_main_queue(), ^{
                [[UrbanModController shared] refreshUI];
            });
            return;
        }

        uintptr_t updAddr = baseAddr + kRvaCharacterViewModelUpdate;
        if (!IpkIsAddrReadable(updAddr, 16)) {
            g_unityHookReady = NO;
            g_hookStatusMsg = @"UnityFramework đã nạp nhưng vùng hook chưa đọc được (Tab GAME ẩn)";
            dispatch_async(dispatch_get_main_queue(), ^{
                [[UrbanModController shared] refreshUI];
            });
            return;
        }

        BOOL hookedMain = IpkSafeHookFunction((void *)updAddr,
                                              (void *)hook_CharacterViewModel_Update,
                                              (void **)&orig_CharacterViewModel_Update);

        uintptr_t spreadAddr = baseAddr + kRvaSpreadInterpolate;
        if (IpkIsAddrReadable(spreadAddr, 16)) {
            IpkSafeHookFunction((void *)spreadAddr,
                                (void *)hook_Spread_Interpolate,
                                (void **)&orig_Spread_Interpolate);
        }

        uintptr_t fovAddr = baseAddr + kRvaCameraSetFov;
        if (IpkIsAddrReadable(fovAddr, 16)) {
            IpkSafeHookFunction((void *)fovAddr,
                                (void *)hook_Camera_set_fieldOfView,
                                (void **)&orig_Camera_set_fieldOfView);
        }

        g_unityHookReady = hookedMain ? YES : NO;
        g_hookStatusMsg = hookedMain ? @"UnityFramework đã hook xong" : @"Hook thất bại (Tab GAME tạm ẩn)";

        dispatch_async(dispatch_get_main_queue(), ^{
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
        IpkLoadModConfig();
        g_mshookAvailable = (IpkResolveMSHookFunction() != NULL) ? YES : NO;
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
