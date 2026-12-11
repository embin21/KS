#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <substrate.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <sys/utsname.h>

// ============================================================================
// 1. CẤU HÌNH RVA & BẬT HOOK RUNTIME
// ============================================================================
#define ENABLE_SAFE_HOOKS 1 // Đã bật hook theo RVA để kiểm tra runtime & Hits

static uintptr_t g_base = 0;
static int32_t g_baseImageIndex = -1;
static NSString *g_baseNameStr = @"Chưa quét base";

#define RVA_C1_UPDATE_DAMAGE     0x173F3B4
#define RVA_C1_ATK_IN_RANGE      0x1741D68
#define RVA_C2_DO_INJURE_0       0x16AB540
#define RVA_C4_GET_HP            0x16C60E8
#define RVA_C4_GET_MAX_HP        0x16C60F0
#define RVA_C4_SET_INJURE        0x16C6104
#define RVA_C3_UPDATE            0x160BAA4
#define RVA_C3_TICK              0x160C610

static BOOL g_modSpeed     = NO;
static BOOL g_modBuffDame  = NO;
static BOOL g_modGodMod    = NO;
static BOOL g_modMana      = NO;
static BOOL g_modNoSkillCD = NO;

static volatile int32_t g_hitCount = 0;
static int g_hookedTotal = 0;
static int g_hookAttemptCount = 8;
static NSString *g_runtimeReportStr = @"Đang chờ quét base & hook...";
static NSString *g_rvaLogStr = @"RVA Log: Đang khởi tạo hook...";

typedef void (*fn_void_self_t)(void *);
typedef void (*fn_void_self_i32_t)(void *, int32_t);
typedef int32_t (*fn_i32_self_t)(void *);

#if ENABLE_SAFE_HOOKS
static fn_void_self_t orig_updateDamage = NULL;
static fn_void_self_t orig_attackOtherInRange = NULL;
static fn_void_self_t orig_doInjure0 = NULL;
static fn_void_self_t orig_setInjureC4 = NULL;
static fn_i32_self_t  orig_getHP = NULL;
static fn_i32_self_t  orig_getMaxHP = NULL;
static fn_void_self_t orig_tickUpdate = NULL;
static fn_void_self_i32_t orig_tickInt = NULL;

static void hook_updateDamage(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (orig_updateDamage) orig_updateDamage(self);
}

static void hook_attackOtherInRange(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (orig_attackOtherInRange) orig_attackOtherInRange(self);
}

static void hook_doInjure0(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modGodMod) return;
    if (orig_doInjure0) orig_doInjure0(self);
}

static void hook_setInjureC4(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modGodMod) return;
    if (orig_setInjureC4) orig_setInjureC4(self);
}

static int32_t hook_getHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    int32_t hp = orig_getHP ? orig_getHP(self) : 100;
    if (g_modGodMod && hp <= 0) return 100;
    return hp;
}

static int32_t hook_getMaxHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    return orig_getMaxHP ? orig_getMaxHP(self) : 100;
}

static void hook_tickUpdate(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (orig_tickUpdate) orig_tickUpdate(self);
}

static void hook_tickInt(void *self, int32_t dt) {
    __sync_fetch_and_add(&g_hitCount, 1);
    int32_t outDt = dt;
    if (g_modNoSkillCD) outDt = dt * 2;
    else if (g_modSpeed) outDt = dt + (dt / 2);
    if (orig_tickInt) orig_tickInt(self, outDt);
}

typedef struct {
    NSString *label;
    uintptr_t rva;
    void *hookFn;
    void **origFn;
    BOOL ok;
} EmptyModHookItem;
#endif

static NSString *ShortModuleNameFromPath(const char *path, NSString *fallback) {
    if (!path) return fallback;
    const char *slash = strrchr(path, '/');
    const char *base = slash ? (slash + 1) : path;
    NSString *s = [NSString stringWithUTF8String:base];
    return (s.length > 0) ? s : fallback;
}

static uintptr_t ComputeEffectiveBase(uint32_t imageIndex) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
    if (!header) return 0;

    uint64_t textVmAddr = 0;
    const uint8_t *cmdPtr = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__TEXT", 6) == 0) {
                textVmAddr = seg->vmaddr;
                break;
            }
        }
        cmdPtr += lc->cmdsize;
    }

    if (textVmAddr != 0) {
        return (uintptr_t)((intptr_t)textVmAddr + slide);
    }
    return (uintptr_t)header;
}

static uintptr_t DetectGameBase(void) {
    uint32_t count = _dyld_image_count();
    int32_t chosenIdx = 0;

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "UnityFramework")) {
            chosenIdx = (int32_t)i;
            break;
        }
    }

    const char *chosenName = _dyld_get_image_name((uint32_t)chosenIdx);
    g_baseNameStr = ShortModuleNameFromPath(chosenName, @"MainBinary");
    g_baseImageIndex = chosenIdx;
    return ComputeEffectiveBase((uint32_t)chosenIdx);
}

static void RunAutoFindAndHook(void) {
#if !ENABLE_SAFE_HOOKS
    if (g_base == 0) g_base = DetectGameBase();
    g_hookedTotal = 0;
    g_hookAttemptCount = 8;
    g_runtimeReportStr = [NSString stringWithFormat:@"UI Mode (Base: %@ 0x%lx)",
                          g_baseNameStr, (unsigned long)g_base];
    g_rvaLogStr = @"ENABLE_SAFE_HOOKS = 0\nChưa gắn hook.";
#else
    if (g_base == 0) {
        g_base = DetectGameBase();
    }
    if (g_base == 0) {
        g_runtimeReportStr = @"Base = 0x0 (chưa sẵn sàng)";
        g_rvaLogStr = @"RVA Log: Không tìm thấy base.";
        return;
    }

    EmptyModHookItem targets[] = {
        { @"updDmg",   RVA_C1_UPDATE_DAMAGE, (void *)hook_updateDamage,       (void **)&orig_updateDamage,       NO },
        { @"atkRange", RVA_C1_ATK_IN_RANGE,  (void *)hook_attackOtherInRange, (void **)&orig_attackOtherInRange, NO },
        { @"inj0",     RVA_C2_DO_INJURE_0,   (void *)hook_doInjure0,          (void **)&orig_doInjure0,          NO },
        { @"setInj4",  RVA_C4_SET_INJURE,    (void *)hook_setInjureC4,        (void **)&orig_setInjureC4,        NO },
        { @"getHP",    RVA_C4_GET_HP,        (void *)hook_getHP,              (void **)&orig_getHP,              NO },
        { @"getMaxHP", RVA_C4_GET_MAX_HP,    (void *)hook_getMaxHP,           (void **)&orig_getMaxHP,           NO },
        { @"tickUpd",  RVA_C3_UPDATE,        (void *)hook_tickUpdate,         (void **)&orig_tickUpdate,         NO },
        { @"tickInt",  RVA_C3_TICK,          (void *)hook_tickInt,            (void **)&orig_tickInt,            NO },
    };

    size_t count = sizeof(targets) / sizeof(targets[0]);
    g_hookAttemptCount = (int)count;
    int hookedNow = 0;

    NSMutableString *logBuilder = [NSMutableString string];
    [logBuilder appendFormat:@"Mod: %@ (#%d) | Base: 0x%lx\n",
     g_baseNameStr, g_baseImageIndex, (unsigned long)g_base];

    for (size_t i = 0; i < count; i++) {
        uintptr_t targetAddr = g_base + targets[i].rva;
        if (*targets[i].origFn == NULL && targets[i].rva != 0) {
            MSHookFunction((void *)targetAddr, targets[i].hookFn, targets[i].origFn);
        }
        if (*targets[i].origFn != NULL) {
            targets[i].ok = YES;
            hookedNow++;
        }
        [logBuilder appendFormat:@"• %@ (0x%lx): %@\n",
         targets[i].label,
         (unsigned long)targets[i].rva,
         targets[i].ok ? @"OK" : @"FAIL/0"];
    }

    g_hookedTotal = hookedNow;
    g_rvaLogStr = [logBuilder copy];
    g_runtimeReportStr = [NSString stringWithFormat:@"Base: %@ (0x%lx) | Hook OK: %d/%d",
                          g_baseNameStr, (unsigned long)g_base, g_hookedTotal, g_hookAttemptCount];
#endif
}

// ============================================================================
// 2. THÔNG TIN THIẾT BỊ, BUNDLE & PHIÊN BẢN GAME
// ============================================================================
static NSString *CurrentDeviceModel(void) {
    struct utsname systemInfo;
    uname(&systemInfo);
    NSString *machine = [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS";
    NSString *osVer = [[UIDevice currentDevice] systemVersion] ?: @"";
    return [NSString stringWithFormat:@"%@ (iOS %@)", machine, osVer];
}

static NSString *CurrentBundleInfo(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown.bundle";
    NSString *appName = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"Game");
    return [NSString stringWithFormat:@"%@\n%@", appName, bundleId];
}

static NSString *CurrentGameVersion(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *ver = info[@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *build = info[@"CFBundleVersion"] ?: @"1";
    return [NSString stringWithFormat:@"v%@ (Build %@)", ver, build];
}

static NSString *CurrentGameTitle(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *title = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"GAME");
    return [title uppercaseString];
}

static UIImage *HomeTabPngIcon(void) {
    NSString *path = [[NSBundle mainBundle] pathForResource:@"home_icon" ofType:@"png"];
    if (path && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
        UIImage *img = [UIImage imageWithContentsOfFile:path];
        if (img) return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }

    CGSize size = CGSizeMake(24, 24);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *roof = [UIBezierPath bezierPath];
    [roof moveToPoint:CGPointMake(12, 3)];
    [roof addLineToPoint:CGPointMake(22, 11.5)];
    [roof addLineToPoint:CGPointMake(2, 11.5)];
    [roof closePath];

    UIBezierPath *wall = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(5.5, 11.5, 13, 9.5) cornerRadius:1.5];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.68 green:0.38 blue:0.98 alpha:1.0].CGColor);
    [roof fill];
    [wall fill];

    UIBezierPath *door = [UIBezierPath bezierPathWithRect:CGRectMake(10.2, 15.2, 3.6, 5.8)];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.06 green:0.04 blue:0.10 alpha:1.0].CGColor);
    [door fill];

    UIImage *pngImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [pngImg imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// ============================================================================
// 3. GIAO DIỆN EMPTY MOD (ĐEN PHỐI TÍM, NÚT M ĐEN CHỮ TRẮNG, CÓ NÚT X TẮT)
// ============================================================================
@interface EmptyModRootVC : UIViewController @end
@implementation EmptyModRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }
@end

@interface EmptyModPassthroughWin : UIWindow @end
@implementation EmptyModPassthroughWin
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

@interface EmptyModUI : NSObject
@property (nonatomic, strong) EmptyModPassthroughWin *win;
@property (nonatomic, strong) UIButton *menuBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIButton *homeTabBtn;
@property (nonatomic, strong) UIButton *modTabBtn;
@property (nonatomic, strong) UIView *homeInfoColumn;
@property (nonatomic, strong) UIView *modControlsColumn;
@property (nonatomic, strong) UIView *modRvaLogColumn;
@property (nonatomic, strong) UILabel *homeStatusLabel;
@property (nonatomic, strong) UILabel *rvaLogLabel;
@property (nonatomic, strong) NSTimer *refreshTimer;
@property (nonatomic, assign) CGPoint panelOffsetFromIcon;
+ (instancetype)shared;
- (void)setup;
@end

@implementation EmptyModUI

+ (instancetype)shared {
    static EmptyModUI *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[EmptyModUI alloc] init];
    });
    return instance;
}

- (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (CGRect)landscapeScreenBounds {
    CGRect b = [UIScreen mainScreen].bounds;
    if (b.size.width < b.size.height) {
        CGFloat tmp = b.size.width;
        b.size.width = b.size.height;
        b.size.height = tmp;
    }
    return b;
}

- (void)syncPanelPositionWithIcon {
    if (!self.menuBtn || !self.panel) return;
    CGFloat x = self.menuBtn.frame.origin.x + self.panelOffsetFromIcon.x;
    CGFloat y = self.menuBtn.frame.origin.y + self.panelOffsetFromIcon.y;

    CGRect bounds = self.win ? self.win.bounds : [self landscapeScreenBounds];
    CGFloat maxX = MAX(8.0, bounds.size.width - self.panel.frame.size.width - 8.0);
    CGFloat maxY = MAX(8.0, bounds.size.height - self.panel.frame.size.height - 8.0);
    x = MIN(MAX(8.0, x), maxX);
    y = MIN(MAX(8.0, y), maxY);

    self.panel.frame = CGRectMake(x, y, self.panel.frame.size.width, self.panel.frame.size.height);
}

- (void)setup {
    if (self.win) return;

    CGRect bounds = [self landscapeScreenBounds];
    UIWindowScene *scene = [self activeWindowScene];
    if (scene) {
        self.win = [[EmptyModPassthroughWin alloc] initWithWindowScene:scene];
    } else {
        self.win = [[EmptyModPassthroughWin alloc] initWithFrame:bounds];
    }
    self.win.windowLevel = UIWindowLevelNormal + 50;
    self.win.backgroundColor = [UIColor clearColor];

    EmptyModRootVC *rootVC = [[EmptyModRootVC alloc] init];
    rootVC.view.frame = bounds;
    rootVC.view.backgroundColor = [UIColor clearColor];
    self.win.rootViewController = rootVC;

    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    UIColor *blackPanelBg = [UIColor colorWithRed:0.05 green:0.04 blue:0.08 alpha:0.96];
    UIColor *blackCardBg  = [UIColor colorWithRed:0.10 green:0.07 blue:0.16 alpha:0.75];

    // Nút mở menu: nền đen, chữ trắng, viền tím
    self.menuBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.menuBtn.frame = CGRectMake(24, 68, 52, 52);
    self.menuBtn.backgroundColor = [UIColor colorWithRed:0.04 green:0.04 blue:0.05 alpha:0.96];
    self.menuBtn.layer.cornerRadius = 26.0;
    self.menuBtn.layer.borderWidth = 2.0;
    self.menuBtn.layer.borderColor = purpleAccent.CGColor;
    self.menuBtn.clipsToBounds = NO;
    [self.menuBtn setTitle:@"M" forState:UIControlStateNormal];
    [self.menuBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.menuBtn.titleLabel.font = [UIFont boldSystemFontOfSize:22];
    [self.menuBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanMenu:)];
    [self.menuBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.menuBtn];

    // Khung panel chính tông đen phối tím
    CGFloat panelW = MIN(520.0, bounds.size.width - 96.0);
    CGFloat panelH = MIN(272.0, bounds.size.height - 24.0);
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(84, 34, panelW, panelH)];
    self.panel.backgroundColor = blackPanelBg;
    self.panel.layer.cornerRadius = 12.0;
    self.panel.layer.borderWidth = 1.4;
    self.panel.layer.borderColor = purpleAccent.CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.panelOffsetFromIcon = CGPointMake(self.panel.frame.origin.x - self.menuBtn.frame.origin.x,
                                           self.panel.frame.origin.y - self.menuBtn.frame.origin.y);

    // Header: Trái "Empty Mod", Giữa "TÊN GAME", Phải nút "Re-Hook" & nút "X" tắt menu
    UILabel *leftTitleLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 110, 22)];
    leftTitleLbl.text = @"Empty Mod";
    leftTitleLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    leftTitleLbl.font = [UIFont boldSystemFontOfSize:14];
    [self.panel addSubview:leftTitleLbl];

    UILabel *centerGameLbl = [[UILabel alloc] initWithFrame:CGRectMake((panelW - 210.0) / 2.0, 8, 210.0, 22)];
    centerGameLbl.text = CurrentGameTitle();
    centerGameLbl.textColor = [UIColor whiteColor];
    centerGameLbl.font = [UIFont boldSystemFontOfSize:14];
    centerGameLbl.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:centerGameLbl];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(panelW - 34, 8, 24, 22);
    closeBtn.backgroundColor = [UIColor colorWithRed:0.22 green:0.08 blue:0.34 alpha:0.95];
    closeBtn.layer.cornerRadius = 6.0;
    closeBtn.layer.borderWidth = 1.0;
    closeBtn.layer.borderColor = purpleAccent.CGColor;
    [closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:closeBtn];

    UIButton *rehookBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    rehookBtn.frame = CGRectMake(panelW - 114, 8, 74, 22);
    rehookBtn.backgroundColor = purpleDeep;
    rehookBtn.layer.cornerRadius = 6.0;
    rehookBtn.layer.borderWidth = 1.0;
    rehookBtn.layer.borderColor = purpleAccent.CGColor;
    [rehookBtn setTitle:@"Re-Hook" forState:UIControlStateNormal];
    [rehookBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    rehookBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [rehookBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:rehookBtn];

    UIView *dividerTop = [[UIView alloc] initWithFrame:CGRectMake(10, 34, panelW - 20, 1)];
    dividerTop.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.55];
    [self.panel addSubview:dividerTop];

    CGFloat bodyY = 42.0;
    CGFloat bodyH = panelH - bodyY - 10.0;

    // CỘT TRÁI: Tab icon PNG ngôi nhà & Tab MOD
    CGFloat leftW = 78.0;
    UIView *leftCol = [[UIView alloc] initWithFrame:CGRectMake(10, bodyY, leftW, bodyH)];
    leftCol.backgroundColor = blackCardBg;
    leftCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:leftCol];

    self.homeTabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeTabBtn.frame = CGRectMake(7, 10, leftW - 14, 42);
    self.homeTabBtn.backgroundColor = purpleDeep;
    self.homeTabBtn.layer.cornerRadius = 8.0;
    self.homeTabBtn.layer.borderWidth = 1.0;
    self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    [self.homeTabBtn setImage:HomeTabPngIcon() forState:UIControlStateNormal];
    [self.homeTabBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.homeTabBtn];

    self.modTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modTabBtn.frame = CGRectMake(7, 62, leftW - 14, 42);
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.modTabBtn.layer.cornerRadius = 8.0;
    [self.modTabBtn setTitle:@"MOD" forState:UIControlStateNormal];
    [self.modTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [self.modTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.modTabBtn];

    CGFloat contentX = 10 + leftW + 8.0;
    CGFloat contentW = panelW - contentX - 10.0;

    // --- TRANG NGÔI NHÀ ---
    self.homeInfoColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, contentW, bodyH)];
    self.homeInfoColumn.backgroundColor = blackCardBg;
    self.homeInfoColumn.layer.cornerRadius = 8.0;
    [self.panel addSubview:self.homeInfoColumn];

    UILabel *infoTitle = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, contentW - 20, 18)];
    infoTitle.text = @"THÔNG TIN BUNDLE • THIẾT BỊ • PHIÊN BẢN";
    infoTitle.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    infoTitle.font = [UIFont boldSystemFontOfSize:11];
    [self.homeInfoColumn addSubview:infoTitle];

    self.homeStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 30, contentW - 20, bodyH - 38)];
    self.homeStatusLabel.numberOfLines = 0;
    self.homeStatusLabel.textColor = [UIColor colorWithWhite:0.93 alpha:1.0];
    self.homeStatusLabel.font = [UIFont systemFontOfSize:11];
    self.homeStatusLabel.text = [NSString stringWithFormat:
                                 @"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@",
                                 CurrentBundleInfo(),
                                 CurrentDeviceModel(),
                                 CurrentGameVersion(),
                                 g_runtimeReportStr];
    [self.homeInfoColumn addSubview:self.homeStatusLabel];

    // --- TRANG CHỨC NĂNG MOD: Cột giữa công tắc, cột ngoài RVA LOG ---
    CGFloat halfGap = 8.0;
    CGFloat modColW = (contentW - halfGap) * 0.54;
    CGFloat logColW = contentW - halfGap - modColW;

    self.modControlsColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, modColW, bodyH)];
    self.modControlsColumn.backgroundColor = blackCardBg;
    self.modControlsColumn.layer.cornerRadius = 8.0;
    self.modControlsColumn.hidden = YES;
    [self.panel addSubview:self.modControlsColumn];

    self.modRvaLogColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX + modColW + halfGap, bodyY, logColW, bodyH)];
    self.modRvaLogColumn.backgroundColor = blackCardBg;
    self.modRvaLogColumn.layer.cornerRadius = 8.0;
    self.modRvaLogColumn.hidden = YES;
    [self.panel addSubview:self.modRvaLogColumn];

    [self addModRowInColumn:self.modControlsColumn title:@"Speed"       y:8   tag:101 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"Buff Dame"   y:44  tag:102 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"GodMod"      y:80  tag:103 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"Mana"        y:116 tag:104 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"No Skill CD" y:152 tag:105 accent:purpleAccent];

    UILabel *logTitle = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, logColW - 16, 16)];
    logTitle.text = @"RVA LOG";
    logTitle.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0];
    logTitle.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modRvaLogColumn addSubview:logTitle];

    self.rvaLogLabel = [[UILabel alloc] initWithFrame:CGRectMake(8, 22, logColW - 16, bodyH - 28)];
    self.rvaLogLabel.numberOfLines = 0;
    self.rvaLogLabel.textColor = [UIColor colorWithRed:0.86 green:0.78 blue:1.0 alpha:1.0];
    self.rvaLogLabel.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightRegular];
    self.rvaLogLabel.text = g_rvaLogStr;
    [self.modRvaLogColumn addSubview:self.rvaLogLabel];

    self.win.hidden = NO;

    __weak typeof(self) weakSelf = self;
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.8 repeats:YES block:^(NSTimer * _Nonnull timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.panel.hidden) return;
        strongSelf.homeStatusLabel.text = [NSString stringWithFormat:
                                           @"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@ | Hits: %d",
                                           CurrentBundleInfo(),
                                           CurrentDeviceModel(),
                                           CurrentGameVersion(),
                                           g_runtimeReportStr,
                                           g_hitCount];
        strongSelf.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
    }];
}

- (void)addModRowInColumn:(UIView *)col title:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag accent:(UIColor *)accent {
    CGFloat w = col.frame.size.width;
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(8, y, w - 62, 26)];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont boldSystemFontOfSize:11];
    [col addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(w - 28, y + 13);
    sw.tag = tag;
    sw.onTintColor = accent;
    sw.transform = CGAffineTransformMakeScale(0.68, 0.68);
    [sw addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [col addSubview:sw];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self syncPanelPositionWithIcon];
        self.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
    }
}

- (void)closePanel {
    self.panel.hidden = YES;
}

- (void)handlePanMenu:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.win];
    self.menuBtn.center = CGPointMake(self.menuBtn.center.x + delta.x, self.menuBtn.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:self.win];
    [self syncPanelPositionWithIcon];
}

- (void)showHomeTab {
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoColumn.hidden = NO;
    self.modControlsColumn.hidden = YES;
    self.modRvaLogColumn.hidden = YES;
    self.homeTabBtn.backgroundColor = purpleDeep;
    self.homeTabBtn.layer.borderWidth = 1.0;
    self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.modTabBtn.layer.borderWidth = 0.0;
}

- (void)showModTab {
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoColumn.hidden = YES;
    self.modControlsColumn.hidden = NO;
    self.modRvaLogColumn.hidden = NO;
    self.modTabBtn.backgroundColor = purpleDeep;
    self.modTabBtn.layer.borderWidth = 1.0;
    self.modTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.homeTabBtn.layer.borderWidth = 0.0;
    self.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
}

- (void)triggerAutoFind {
    RunAutoFindAndHook();
    self.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
}

- (void)onSwitchChanged:(UISwitch *)sender {
    switch (sender.tag) {
        case 101: g_modSpeed     = sender.isOn; break;
        case 102: g_modBuffDame  = sender.isOn; break;
        case 103: g_modGodMod    = sender.isOn; break;
        case 104: g_modMana      = sender.isOn; break;
        case 105: g_modNoSkillCD = sender.isOn; break;
        default: break;
    }
}

@end

// ============================================================================
// 4. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[EmptyModUI shared] setup];
                RunAutoFindAndHook();
            });
        }];
    }
}
