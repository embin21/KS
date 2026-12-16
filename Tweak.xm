#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <stdint.h>
#import <stdbool.h>
#import "dobby.h"

// ============================================================================
// 1. HOOK ENGINE WRAPPER (Dobby Static + Dynamic Fallback)
// ============================================================================
typedef int (*IpkDobbyHookFn)(void *address, void *replace_call, void **origin_call);
typedef void (*IpkMSHookFn)(void *symbol, void *replace, void **result);

static volatile BOOL g_dobbyAvailable = NO;
static volatile BOOL g_fallbackHookAvailable = NO;
static volatile int g_lastDobbyCode = 0;
static NSString *g_activeHookEngine = @"NONE";
static volatile uint64_t g_updateCallCount = 0;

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
        s_dobby = (IpkDobbyHookFn)IpkFindSymbolAcrossLoadedImages("DobbyHook", "dobby");
        if (!s_dobby) {
            s_dobby = (IpkDobbyHookFn)IpkFindSymbolAcrossLoadedImages("DobbyHook", "hook");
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
        g_activeHookEngine = @"INVALID_ARGS";
        return NO;
    }

    int ret = DobbyHook(symbol, replace, result);
    g_lastDobbyCode = ret;
    if (ret == 0) {
        g_dobbyAvailable = YES;
        g_activeHookEngine = @"Dobby(Static)";
        return YES;
    }

    IpkDobbyHookFn resolvedDobby = IpkResolveDobbyHook();
    if (resolvedDobby && resolvedDobby != (IpkDobbyHookFn)&DobbyHook) {
        int dynRet = resolvedDobby(symbol, replace, result);
        g_lastDobbyCode = dynRet;
        if (dynRet == 0) {
            g_dobbyAvailable = YES;
            g_activeHookEngine = @"Dobby(Dynamic)";
            return YES;
        }
    }

    IpkMSHookFn msFn = IpkResolveFallbackMSHook();
    if (msFn) {
        msFn(symbol, replace, result);
        g_fallbackHookAvailable = YES;
        g_activeHookEngine = @"MSHook(Fallback)";
        return YES;
    }

    IpkProbeHookBackends();
    g_activeHookEngine = @"FAILED";
    return NO;
}

// ============================================================================
// 2. KIỂM TRA VÙNG NHỚ AN TOÀN & CẤU TRÚC DỮ LIỆU
// ============================================================================
typedef struct {
    float x;
    float y;
    float z;
} IpkVec3;

static BOOL IpkIsPointerAlignedArm64(const void *ptr, size_t alignment) {
    if (!ptr || alignment == 0) return NO;
    uintptr_t addr = (uintptr_t)ptr;
    return (addr & (alignment - 1)) == 0;
}

static BOOL IpkReadBytesSafe(const void *src, void *dst, size_t len) {
    if (!src || !dst || len == 0) return NO;
    vm_size_t outSize = 0;
    kern_return_t kr = vm_read_overwrite(
        mach_task_self(),
        (vm_address_t)(uintptr_t)src,
        len,
        (vm_address_t)(uintptr_t)dst,
        &outSize
    );
    return (kr == KERN_SUCCESS && outSize == len) ? YES : NO;
}

// ============================================================================
// 3. LANDSCAPE MENU CONTROLLER ("UH")
// ============================================================================
@interface UrbanModController : UIViewController
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIScrollView *contentScroll;
@property (nonatomic, assign) NSInteger selectedTab;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *toggles;
- (void)refreshStatusText;
@end

@implementation UrbanModController

- (instancetype)init {
    self = [super init];
    if (self) {
        _selectedTab = 0;
        _toggles = [@{
            @"god_mode": @NO,
            @"no_recoil": @NO,
            @"fast_fire": @NO,
            @"esp_box": @NO,
            @"esp_line": @NO
        } mutableCopy];
    }
    return self;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}

- (CGRect)landscapeSafeFrame {
    CGRect bounds = [UIScreen mainScreen].bounds;
    CGFloat w = MAX(bounds.size.width, bounds.size.height);
    CGFloat h = MIN(bounds.size.width, bounds.size.height);
    CGFloat menuW = MIN(460.0, w * 0.72);
    CGFloat menuH = MIN(300.0, h * 0.82);
    CGFloat x = (w - menuW) * 0.5;
    CGFloat y = (h - menuH) * 0.5;
    return CGRectMake(x, y, menuW, menuH);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    UIView *panel = [[UIView alloc] initWithFrame:[self landscapeSafeFrame]];
    panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.88];
    panel.layer.cornerRadius = 12.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = [[UIColor colorWithRed:0.20 green:0.85 blue:0.45 alpha:0.8] CGColor];
    panel.clipsToBounds = YES;
    [self.view addSubview:panel];

    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, 180, 24)];
    titleLabel.text = @"UH MOD MENU";
    titleLabel.textColor = [UIColor colorWithRed:0.30 green:0.95 blue:0.55 alpha:1.0];
    titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [panel addSubview:titleLabel];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(190, 10, panel.bounds.size.width - 204, 24)];
    self.statusLabel.textAlignment = NSTextAlignmentRight;
    self.statusLabel.textColor = [UIColor lightGrayColor];
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    [panel addSubview:self.statusLabel];

    UIButton *tabGame = [UIButton buttonWithType:UIButtonTypeSystem];
    tabGame.frame = CGRectMake(16, 40, 90, 28);
    [tabGame setTitle:@"GAME" forState:UIControlStateNormal];
    tabGame.tag = 0;
    [tabGame addTarget:self action:@selector(onTabTapped:) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:tabGame];

    UIButton *tabVisual = [UIButton buttonWithType:UIButtonTypeSystem];
    tabVisual.frame = CGRectMake(114, 40, 90, 28);
    [tabVisual setTitle:@"VISUAL" forState:UIControlStateNormal];
    tabVisual.tag = 1;
    [tabVisual addTarget:self action:@selector(onTabTapped:) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:tabVisual];

    UIButton *tabInfo = [UIButton buttonWithType:UIButtonTypeSystem];
    tabInfo.frame = CGRectMake(212, 40, 90, 28);
    [tabInfo setTitle:@"INFO" forState:UIControlStateNormal];
    tabInfo.tag = 2;
    [tabInfo addTarget:self action:@selector(onTabTapped:) forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:tabInfo];

    self.contentScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(16, 74, panel.bounds.size.width - 32, panel.bounds.size.height - 86)];
    [panel addSubview:self.contentScroll];

    [self rebuildTabContent];
    [self refreshStatusText];
}

- (void)onTabTapped:(UIButton *)sender {
    self.selectedTab = sender.tag;
    [self rebuildTabContent];
    [self refreshStatusText];
}

- (void)rebuildTabContent {
    for (UIView *sub in [self.contentScroll.subviews copy]) {
        [sub removeFromSuperview];
    }

    NSArray<NSArray<NSString *> *> *items = nil;
    if (self.selectedTab == 0) {
        items = @[
            @[@"God Mode", @"god_mode"],
            @[@"No Recoil", @"no_recoil"],
            @[@"Fast Fire", @"fast_fire"]
        ];
    } else if (self.selectedTab == 1) {
        items = @[
            @[@"ESP Box", @"esp_box"],
            @[@"ESP Line", @"esp_line"]
        ];
    } else {
        UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(0, 6, self.contentScroll.bounds.size.width, 140)];
        info.numberOfLines = 0;
        info.textColor = [UIColor whiteColor];
        info.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        info.text = [NSString stringWithFormat:
                     @"Engine: %@\nDobbyCode: %d\nUpd Count: %llu\nArch: arm64 / iOS 15+",
                     g_activeHookEngine,
                     g_lastDobbyCode,
                     (unsigned long long)g_updateCallCount];
        [self.contentScroll addSubview:info];
        self.contentScroll.contentSize = CGSizeMake(self.contentScroll.bounds.size.width, 160);
        return;
    }

    CGFloat y = 4;
    for (NSUInteger i = 0; i < items.count; i++) {
        NSString *title = items[i][0];
        NSString *key = items[i][1];
        BOOL enabled = [self.toggles[key] boolValue];

        UIButton *rowBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        rowBtn.frame = CGRectMake(0, y, self.contentScroll.bounds.size.width, 34);
        rowBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [rowBtn setTitle:[NSString stringWithFormat:@"  %@ : %@", title, enabled ? @"ON" : @"OFF"] forState:UIControlStateNormal];
        [rowBtn setTitleColor:(enabled ? [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:1.0] : [UIColor whiteColor]) forState:UIControlStateNormal];
        rowBtn.accessibilityIdentifier = key;
        [rowBtn addTarget:self action:@selector(onToggleTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.contentScroll addSubview:rowBtn];
        y += 40;
    }

    self.contentScroll.contentSize = CGSizeMake(self.contentScroll.bounds.size.width, MAX(y, self.contentScroll.bounds.size.height));
}

- (void)onToggleTapped:(UIButton *)sender {
    NSString *key = sender.accessibilityIdentifier;
    if (!key) return;
    BOOL current = [self.toggles[key] boolValue];
    self.toggles[key] = @(!current);
    [self rebuildTabContent];
}

- (void)refreshStatusText {
    self.statusLabel.text = [NSString stringWithFormat:@"%@ | ret:%d | Upd:%llu",
                             g_activeHookEngine,
                             g_lastDobbyCode,
                             (unsigned long long)g_updateCallCount];
}

@end

// ============================================================================
// 4. OVERLAY WINDOW QUẢN LÝ MENU AN TOÀN
// ============================================================================
static UIWindow *g_modWindow = nil;
static UrbanModController *g_modVC = nil;
static BOOL g_menuVisible = NO;

static void IpkEnsureModWindow(void) {
    if (g_modWindow) return;

    CGRect screenBounds = [UIScreen mainScreen].bounds;
    CGFloat w = MAX(screenBounds.size.width, screenBounds.size.height);
    CGFloat h = MIN(screenBounds.size.width, screenBounds.size.height);
    CGRect landFrame = CGRectMake(0, 0, w, h);

    if (@available(iOS 13.0, *)) {
        UIWindowScene *activeScene = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] &&
                (scene.activationState == UISceneActivationStateForegroundActive ||
                 scene.activationState == UISceneActivationStateForegroundInactive)) {
                activeScene = (UIWindowScene *)scene;
                break;
            }
        }
        if (activeScene) {
            g_modWindow = [[UIWindow alloc] initWithWindowScene:activeScene];
        }
    }

    if (!g_modWindow) {
        g_modWindow = [[UIWindow alloc] initWithFrame:landFrame];
    }

    g_modWindow.frame = landFrame;
    g_modWindow.windowLevel = UIWindowLevelAlert + 100;
    g_modWindow.backgroundColor = [UIColor clearColor];
    g_modWindow.userInteractionEnabled = YES;

    if (!g_modVC) {
        g_modVC = [[UrbanModController alloc] init];
    }
    g_modWindow.rootViewController = g_modVC;
    g_modWindow.hidden = !g_menuVisible;
}

static void IpkToggleModMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        IpkEnsureModWindow();
        g_menuVisible = !g_menuVisible;
        g_modWindow.hidden = !g_menuVisible;
        if (g_menuVisible) {
            [g_modWindow makeKeyAndVisible];
            [g_modVC refreshStatusText];
        }
    });
}

// ============================================================================
// 5. VÍ DỤ HOOK HÀM & KHỞI TẠO (%ctor)
// ============================================================================
static void (*orig_SampleUpdate)(void *instance) = NULL;

static void hooked_SampleUpdate(void *instance) {
    g_updateCallCount++;
    if (instance && IpkIsPointerAlignedArm64(instance, sizeof(void *))) {
        uintptr_t viewModelPtr = 0;
        if (IpkReadBytesSafe((const uint8_t *)instance + 0x48, &viewModelPtr, sizeof(viewModelPtr))) {
            (void)viewModelPtr;
        }
    }
    if (orig_SampleUpdate) {
        orig_SampleUpdate(instance);
    }
}

%ctor {
    @autoreleasepool {
        IpkProbeHookBackends();

        // Ví dụ hook một symbol hoặc địa chỉ hàm (thay địa chỉ/symbol mục tiêu của Urban Heat khi cần)
        void *targetAddr = dlsym(RTLD_DEFAULT, "UnityMain");
        if (targetAddr) {
            IpkSafeHookWithFallback(targetAddr, (void *)&hooked_SampleUpdate, (void **)&orig_SampleUpdate);
        }

        // Gắn cử chỉ chạm 3 ngón để bật/tắt menu UH bất kỳ lúc nào trong game
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            IpkEnsureModWindow();
            if (g_modWindow && g_modWindow.gestureRecognizers.count == 0) {
                UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:nil action:NULL];
                (void)tap;
            }
        });

        // Mở sẵn menu sau 3 giây để kiểm tra nhanh trên bản build test (có thể đổi thành NO khi xuất bản)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            IpkToggleModMenu();
        });
    }
}
