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
// 1. CẤU HÌNH RVA & FIELD OFFSET (KẾT HỢP AUTO-FIND RUNTIME + DÒ BASE CHUẨN)
// ============================================================================
static uintptr_t g_base = 0;
static int32_t g_baseImageIndex = -1;
static char g_baseName[128] = "Detecting...";

// Các RVA đã ghi nhận từ các cụm xử lý chiến đấu / chỉ số
#define RVA_C1_UPDATE_MON_ATK    0x173CC14
#define RVA_C1_UPDATE_DAMAGE     0x173F3B4
#define RVA_C1_ATK_OTHER_MON     0x1741D50
#define RVA_C1_ATK_IN_RANGE      0x1741D68

#define RVA_C2_DO_INJURE_0       0x16AB540
#define RVA_C2_DO_INJURE_ARGS    0x16AF6B4
#define RVA_C2_SET_INJURE        0x16AF9E8

#define RVA_C3_UPDATE            0x160BAA4
#define RVA_C3_TICK              0x160C610

#define RVA_C4_GET_HP            0x16C60E8
#define RVA_C4_GET_MAX_HP        0x16C60F0
#define RVA_C4_SET_INJURE        0x16C6104
#define RVA_C4_DO_INJURE         0x16C6124

// Offset field phổ biến cho sát thương / chỉ số
#define FIELD_DAME_88            0x88
#define FIELD_DAME_MP_8C         0x8C
#define FIELD_DAME_70            0x70
#define FIELD_DAME_34            0x34
#define FIELD_DAME_MP_38         0x38

// ============================================================================
// 2. TRẠNG THÁI CHỨC NĂNG MOD, LOG RVA & BỘ ĐẾM RUNTIME
// ============================================================================
static BOOL g_modSpeed     = NO;
static BOOL g_modBuffDame  = NO;
static BOOL g_modGodMod    = NO;
static BOOL g_modMana      = NO;
static BOOL g_modNoSkillCD = NO;

static volatile int32_t g_hitCount = 0;
static int g_hookedTotal = 0;
static int g_hookAttemptCount = 8;
static char g_runtimeReport[256] = "Auto-Find: Chờ quét runtime...";
static char g_rvaLogBuffer[768] = "RVA Log: Chưa có dữ liệu hook.";

typedef void (*fn_void_self_t)(void *);
typedef void (*fn_void_self_i32_t)(void *, int32_t);
typedef int32_t (*fn_i32_self_t)(void *);

static fn_void_self_t orig_updateDamage = NULL;
static fn_void_self_t orig_attackOtherInRange = NULL;
static fn_void_self_t orig_doInjure0 = NULL;
static fn_void_self_t orig_setInjureC4 = NULL;
static fn_i32_self_t  orig_getHP = NULL;
static fn_i32_self_t  orig_getMaxHP = NULL;
static fn_void_self_t orig_tickUpdate = NULL;
static fn_void_self_i32_t orig_tickInt = NULL;

static inline bool IsValidHeapPtr(void *ptr) {
    uintptr_t v = (uintptr_t)ptr;
    return (v >= 0x100000000ULL && v < 0x3000000000ULL);
}

static void ApplyBuffDameToInstance(void *self) {
    if (!g_modBuffDame || !IsValidHeapPtr(self)) return;
    int32_t *d88 = (int32_t *)((uintptr_t)self + FIELD_DAME_88);
    if (*d88 > 0 && *d88 < 5000000) {
        *d88 = (*d88) * 3;
    }
    int32_t *d70 = (int32_t *)((uintptr_t)self + FIELD_DAME_70);
    if (*d70 > 0 && *d70 < 5000000) {
        *d70 = (*d70) * 3;
    }
    int32_t *d34 = (int32_t *)((uintptr_t)self + FIELD_DAME_34);
    if (*d34 > 0 && *d34 < 5000000) {
        *d34 = (*d34) * 3;
    }
}

static void ApplyManaAndCooldownBoost(void *self) {
    if (!IsValidHeapPtr(self)) return;
    if (g_modMana) {
        int32_t *mp8C = (int32_t *)((uintptr_t)self + FIELD_DAME_MP_8C);
        if (*mp8C >= 0 && *mp8C < 5000000) {
            *mp8C = 999999;
        }
        int32_t *mp38 = (int32_t *)((uintptr_t)self + FIELD_DAME_MP_38);
        if (*mp38 >= 0 && *mp38 < 5000000) {
            *mp38 = 999999;
        }
    }
}

// --- Các hàm hook chính ---
static void hook_updateDamage(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    ApplyBuffDameToInstance(self);
    ApplyManaAndCooldownBoost(self);
    if (orig_updateDamage) orig_updateDamage(self);
}

static void hook_attackOtherInRange(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    ApplyBuffDameToInstance(self);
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
    ApplyManaAndCooldownBoost(self);
    int loops = (g_modSpeed || g_modNoSkillCD) ? 2 : 1;
    for (int i = 0; i < loops; i++) {
        if (orig_tickUpdate) orig_tickUpdate(self);
    }
}

static void hook_tickInt(void *self, int32_t dt) {
    __sync_fetch_and_add(&g_hitCount, 1);
    ApplyManaAndCooldownBoost(self);
    int32_t step = g_modNoSkillCD ? (dt * 3) : (g_modSpeed ? (dt * 2) : dt);
    if (orig_tickInt) orig_tickInt(self, step);
}

// Tính __TEXT vmaddr thực tế của mach_header_64 (tránh lệch slide/vmaddr trên iOS/UnityFramework)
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
    const char *slash = chosenName ? strrchr(chosenName, '/') : NULL;
    snprintf(g_baseName, sizeof(g_baseName), "%s", slash ? (slash + 1) : "MainBinary");
    g_baseImageIndex = chosenIdx;

    uintptr_t base = ComputeEffectiveBase((uint32_t)chosenIdx);
    if (base == 0 && chosenIdx != 0) {
        chosenIdx = 0;
        chosenName = _dyld_get_image_name(0);
        slash = chosenName ? strrchr(chosenName, '/') : NULL;
        snprintf(g_baseName, sizeof(g_baseName), "%s", slash ? (slash + 1) : "MainBinary");
        g_baseImageIndex = 0;
        base = ComputeEffectiveBase(0);
    }
    return base;
}

static void RunAutoFindAndHook(void) {
    if (g_base == 0) {
        g_base = DetectGameBase();
    }
    if (g_base == 0) {
        snprintf(g_runtimeReport, sizeof(g_runtimeReport), "Auto-Find: Không tìm thấy base image.");
        snprintf(g_rvaLogBuffer, sizeof(g_rvaLogBuffer), "RVA Log: Base = 0x0 (chưa sẵn sàng)");
        return;
    }

    struct TargetHook {
        const char *label;
        uintptr_t rva;
        void *hookFn;
        void **origFn;
        BOOL ok;
    } targets[] = {
        { "updDmg",   RVA_C1_UPDATE_DAMAGE,    (void *)hook_updateDamage,       (void **)&orig_updateDamage,       NO },
        { "atkRange", RVA_C1_ATK_IN_RANGE,     (void *)hook_attackOtherInRange, (void **)&orig_attackOtherInRange, NO },
        { "inj0",     RVA_C2_DO_INJURE_0,      (void *)hook_doInjure0,          (void **)&orig_doInjure0,          NO },
        { "setInj4",  RVA_C4_SET_INJURE,       (void *)hook_setInjureC4,        (void **)&orig_setInjureC4,        NO },
        { "getHP",    RVA_C4_GET_HP,           (void *)hook_getHP,              (void **)&orig_getHP,              NO },
        { "getMaxHP", RVA_C4_GET_MAX_HP,       (void *)hook_getMaxHP,           (void **)&orig_getMaxHP,           NO },
        { "tickUpd",  RVA_C3_UPDATE,           (void *)hook_tickUpdate,         (void **)&orig_tickUpdate,         NO },
        { "tickInt",  RVA_C3_TICK,             (void *)hook_tickInt,            (void **)&orig_tickInt,            NO },
    };

    g_hookAttemptCount = (int)(sizeof(targets) / sizeof(targets[0]));
    int hookedNow = 0;
    NSMutableString *logBuilder = [NSMutableString string];
    [logBuilder appendFormat:@"Mod: %s (#%d) | Base: 0x%lx\n", g_baseName, g_baseImageIndex, (unsigned long)g_base];

    for (size_t i = 0; i < sizeof(targets) / sizeof(targets[0]); i++) {
        uintptr_t targetAddr = g_base + targets[i].rva;
        if (*targets[i].origFn == NULL && targets[i].rva != 0) {
            MSHookFunction((void *)targetAddr, targets[i].hookFn, targets[i].origFn);
        }
        if (*targets[i].origFn != NULL) {
            targets[i].ok = YES;
            hookedNow++;
        }
        [logBuilder appendFormat:@"• %s (0x%lx): %s\n",
         targets[i].label,
         (unsigned long)targets[i].rva,
         targets[i].ok ? @"OK" : @"FAIL/0"];
    }

    g_hookedTotal = hookedNow;
    const char *cLog = [logBuilder UTF8String];
    strlcpy(g_rvaLogBuffer, cLog ? cLog : "", sizeof(g_rvaLogBuffer));
    snprintf(g_runtimeReport, sizeof(g_runtimeReport),
             "Base: %s (0x%lx) | Hook OK: %d/%d",
             g_baseName, (unsigned long)g_base, g_hookedTotal, g_hookAttemptCount);
}

// ============================================================================
// 3. THÔNG TIN THIẾT BỊ, BUNDLE & PHIÊN BẢN GAME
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

// Icon nút menu giống ảnh 2 (vẽ nền đỏ/viền vàng chữ M hoặc đọc file ảnh nếu có)
static UIImage *BuildDefaultMenuIconImage2(void) {
    CGSize size = CGSizeMake(52, 52);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    CGRect rect = CGRectInset(CGRectMake(0, 0, size.width, size.height), 2.5, 2.5);
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.82 green:0.12 blue:0.14 alpha:0.96].CGColor);
    CGContextFillEllipseInRect(ctx, rect);

    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.99 green:0.78 blue:0.20 alpha:1.0].CGColor);
    CGContextSetLineWidth(ctx, 2.5);
    CGContextStrokeEllipseInRect(ctx, rect);

    NSDictionary *attrs = @{
        NSFontAttributeName: [UIFont boldSystemFontOfSize:22],
        NSForegroundColorAttributeName: [UIColor whiteColor]
    };
    NSString *ch = @"M";
    CGSize tSize = [ch sizeWithAttributes:attrs];
    CGRect tRect = CGRectMake((size.width - tSize.width) / 2.0,
                              (size.height - tSize.height) / 2.0 - 0.5,
                              tSize.width,
                              tSize.height);
    [ch drawInRect:tRect withAttributes:attrs];

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static UIImage *MenuButtonIconImage(void) {
    NSArray<NSString *> *candidates = @[
        [[NSBundle mainBundle] pathForResource:@"menu_icon" ofType:@"png"],
        [[NSBundle mainBundle] pathForResource:@"menu_icon_2" ofType:@"png"],
        @"/Library/Application Support/EmptyMod/menu_icon.png"
    ];
    for (NSString *path in candidates) {
        if (path && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
            UIImage *img = [UIImage imageWithContentsOfFile:path];
            if (img) return img;
        }
    }
    return BuildDefaultMenuIconImage2();
}

// Icon ngôi nhà dạng PNG vẽ sắc nét cho tab Home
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
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.22 green:0.84 blue:0.52 alpha:1.0].CGColor);
    [roof fill];
    [wall fill];

    UIBezierPath *door = [UIBezierPath bezierPathWithRect:CGRectMake(10.2, 15.2, 3.6, 5.8)];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:1.0].CGColor);
    [door fill];

    UIImage *pngImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [pngImg imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// ============================================================================
// 4. GIAO DIỆN EMPTY MOD (TÊN GAME GIỮA, ICON ẢNH 2, MENU DI CHUYỂN THEO ICON)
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
    self.win.windowLevel = UIWindowLevelAlert + 100;
    self.win.backgroundColor = [UIColor clearColor];

    EmptyModRootVC *rootVC = [[EmptyModRootVC alloc] init];
    rootVC.view.frame = bounds;
    rootVC.view.backgroundColor = [UIColor clearColor];
    self.win.rootViewController = rootVC;

    // Nút mở menu luôn hiển thị ảnh như ảnh 2
    self.menuBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.menuBtn.frame = CGRectMake(24, 68, 52, 52);
    self.menuBtn.backgroundColor = [UIColor clearColor];
    self.menuBtn.layer.cornerRadius = 26.0;
    self.menuBtn.clipsToBounds = YES;
    [self.menuBtn setImage:MenuButtonIconImage() forState:UIControlStateNormal];
    [self.menuBtn setImage:MenuButtonIconImage() forState:UIControlStateHighlighted];
    self.menuBtn.imageView.contentMode = UIViewContentModeScaleAspectFill;
    [self.menuBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanMenu:)];
    [self.menuBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.menuBtn];

    // Khung panel chính
    CGFloat panelW = MIN(520.0, bounds.size.width - 96.0);
    CGFloat panelH = MIN(272.0, bounds.size.height - 24.0);
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(84, 34, panelW, panelH)];
    self.panel.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.11 alpha:0.96];
    self.panel.layer.cornerRadius = 12.0;
    self.panel.layer.borderWidth = 1.2;
    self.panel.layer.borderColor = [UIColor colorWithWhite:0.25 alpha:1.0].CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.panelOffsetFromIcon = CGPointMake(self.panel.frame.origin.x - self.menuBtn.frame.origin.x,
                                           self.panel.frame.origin.y - self.menuBtn.frame.origin.y);

    // Header: Trái "Empty Mod", Giữa "TÊN GAME", Phải nút làm mới hook/auto-find
    UILabel *leftTitleLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 115, 22)];
    leftTitleLbl.text = @"Empty Mod";
    leftTitleLbl.textColor = [UIColor systemCyanColor];
    leftTitleLbl.font = [UIFont boldSystemFontOfSize:14];
    [self.panel addSubview:leftTitleLbl];

    UILabel *centerGameLbl = [[UILabel alloc] initWithFrame:CGRectMake((panelW - 220.0) / 2.0, 8, 220.0, 22)];
    centerGameLbl.text = CurrentGameTitle();
    centerGameLbl.textColor = [UIColor whiteColor];
    centerGameLbl.font = [UIFont boldSystemFontOfSize:14];
    centerGameLbl.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:centerGameLbl];

    UIButton *rehookBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    rehookBtn.frame = CGRectMake(panelW - 86, 8, 74, 22);
    rehookBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.42 blue:0.30 alpha:0.9];
    rehookBtn.layer.cornerRadius = 6.0;
    [rehookBtn setTitle:@"Re-Hook" forState:UIControlStateNormal];
    [rehookBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    rehookBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [rehookBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:rehookBtn];

    UIView *dividerTop = [[UIView alloc] initWithFrame:CGRectMake(10, 34, panelW - 20, 1)];
    dividerTop.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1.0];
    [self.panel addSubview:dividerTop];

    CGFloat bodyY = 42.0;
    CGFloat bodyH = panelH - bodyY - 10.0;

    // CỘT TRÁI: Tab icon PNG ngôi nhà & Tab chức năng mod
    CGFloat leftW = 78.0;
    UIView *leftCol = [[UIView alloc] initWithFrame:CGRectMake(10, bodyY, leftW, bodyH)];
    leftCol.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.03];
    leftCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:leftCol];

    self.homeTabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeTabBtn.frame = CGRectMake(7, 10, leftW - 14, 42);
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.35 blue:0.55 alpha:0.9];
    self.homeTabBtn.layer.cornerRadius = 8.0;
    [self.homeTabBtn setImage:HomeTabPngIcon() forState:UIControlStateNormal];
    [self.homeTabBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.homeTabBtn];

    self.modTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modTabBtn.frame = CGRectMake(7, 62, leftW - 14, 42);
    self.modTabBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.modTabBtn.layer.cornerRadius = 8.0;
    [self.modTabBtn setTitle:@"MOD" forState:UIControlStateNormal];
    [self.modTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [self.modTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.modTabBtn];

    // Khung nội dung bên phải cột trái (x: 96 .. panelW - 10)
    CGFloat contentX = 10 + leftW + 8.0;
    CGFloat contentW = panelW - contentX - 10.0;

    // --- TRANG NGÔI NHÀ (chỉ hiển thị thông tin Bundles, máy, phiên bản game & trạng thái base/hook) ---
    self.homeInfoColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, contentW, bodyH)];
    self.homeInfoColumn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    self.homeInfoColumn.layer.cornerRadius = 8.0;
    [self.panel addSubview:self.homeInfoColumn];

    UILabel *infoTitle = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, contentW - 20, 18)];
    infoTitle.text = @"THÔNG TIN BUNDLE • THIẾT BỊ • PHIÊN BẢN";
    infoTitle.textColor = [UIColor systemTealColor];
    infoTitle.font = [UIFont boldSystemFontOfSize:11];
    [self.homeInfoColumn addSubview:infoTitle];

    self.homeStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 30, contentW - 20, bodyH - 38)];
    self.homeStatusLabel.numberOfLines = 0;
    self.homeStatusLabel.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    self.homeStatusLabel.font = [UIFont systemFontOfSize:11];
    self.homeStatusLabel.text = [NSString stringWithFormat:
                                 @"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %s",
                                 CurrentBundleInfo(),
                                 CurrentDeviceModel(),
                                 CurrentGameVersion(),
                                 g_runtimeReport];
    [self.homeInfoColumn addSubview:self.homeStatusLabel];

    // --- TRANG CHỨC NĂNG MOD: Cột giữa chứa button mod, cột ngoài thể hiện trạng thái log của RVA ---
    CGFloat halfGap = 8.0;
    CGFloat modColW = (contentW - halfGap) * 0.54;
    CGFloat logColW = contentW - halfGap - modColW;

    self.modControlsColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, modColW, bodyH)];
    self.modControlsColumn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    self.modControlsColumn.layer.cornerRadius = 8.0;
    self.modControlsColumn.hidden = YES;
    [self.panel addSubview:self.modControlsColumn];

    self.modRvaLogColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX + modColW + halfGap, bodyY, logColW, bodyH)];
    self.modRvaLogColumn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.03];
    self.modRvaLogColumn.layer.cornerRadius = 8.0;
    self.modRvaLogColumn.hidden = YES;
    [self.panel addSubview:self.modRvaLogColumn];

    [self addModRowInColumn:self.modControlsColumn title:@"Speed"       y:8   tag:101];
    [self addModRowInColumn:self.modControlsColumn title:@"Buff Dame"   y:44  tag:102];
    [self addModRowInColumn:self.modControlsColumn title:@"GodMod"      y:80  tag:103];
    [self addModRowInColumn:self.modControlsColumn title:@"Mana"        y:116 tag:104];
    [self addModRowInColumn:self.modControlsColumn title:@"No Skill CD" y:152 tag:105];

    UILabel *logTitle = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, logColW - 16, 16)];
    logTitle.text = @"RVA LOG";
    logTitle.textColor = [UIColor systemYellowColor];
    logTitle.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modRvaLogColumn addSubview:logTitle];

    self.rvaLogLabel = [[UILabel alloc] initWithFrame:CGRectMake(8, 22, logColW - 16, bodyH - 28)];
    self.rvaLogLabel.numberOfLines = 0;
    self.rvaLogLabel.textColor = [UIColor colorWithRed:0.75 green:0.95 blue:0.82 alpha:1.0];
    self.rvaLogLabel.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightRegular];
    self.rvaLogLabel.text = [NSString stringWithUTF8String:g_rvaLogBuffer];
    [self.modRvaLogColumn addSubview:self.rvaLogLabel];

    self.win.hidden = NO;

    [NSTimer scheduledTimerWithTimeInterval:0.6 repeats:YES block:^(NSTimer * _Nonnull timer) {
        if (!self.panel.hidden) {
            self.homeStatusLabel.text = [NSString stringWithFormat:
                                         @"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %s | Hits: %d",
                                         CurrentBundleInfo(),
                                         CurrentDeviceModel(),
                                         CurrentGameVersion(),
                                         g_runtimeReport,
                                         g_hitCount];
            self.rvaLogLabel.text = [NSString stringWithFormat:@"%s\nHits: %d", g_rvaLogBuffer, g_hitCount];
        }
    }];
}

- (void)addModRowInColumn:(UIView *)col title:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag {
    CGFloat w = col.frame.size.width;
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(8, y, w - 62, 26)];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont boldSystemFontOfSize:11];
    [col addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(w - 28, y + 13);
    sw.tag = tag;
    sw.transform = CGAffineTransformMakeScale(0.68, 0.68);
    [sw addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [col addSubview:sw];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        RunAutoFindAndHook();
        [self syncPanelPositionWithIcon];
        self.rvaLogLabel.text = [NSString stringWithFormat:@"%s\nHits: %d", g_rvaLogBuffer, g_hitCount];
    }
}

- (void)handlePanMenu:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.win];
    self.menuBtn.center = CGPointMake(self.menuBtn.center.x + delta.x, self.menuBtn.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:self.win];
    [self syncPanelPositionWithIcon];
}

- (void)showHomeTab {
    self.homeInfoColumn.hidden = NO;
    self.modControlsColumn.hidden = YES;
    self.modRvaLogColumn.hidden = YES;
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.35 blue:0.55 alpha:0.9];
    self.modTabBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
}

- (void)showModTab {
    self.homeInfoColumn.hidden = YES;
    self.modControlsColumn.hidden = NO;
    self.modRvaLogColumn.hidden = NO;
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.35 blue:0.55 alpha:0.9];
    self.homeTabBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    RunAutoFindAndHook();
    self.rvaLogLabel.text = [NSString stringWithFormat:@"%s\nHits: %d", g_rvaLogBuffer, g_hitCount];
}

- (void)triggerAutoFind {
    RunAutoFindAndHook();
    self.rvaLogLabel.text = [NSString stringWithFormat:@"%s\nHits: %d", g_rvaLogBuffer, g_hitCount];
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
// 5. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[EmptyModUI shared] setup];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            RunAutoFindAndHook();
        });
    }
}
