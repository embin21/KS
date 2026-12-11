#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <substrate.h>
#import <mach-o/dyld.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <sys/utsname.h>

// ============================================================================
// 1. CẤU HÌNH RVA & FIELD OFFSET ĐÃ GHI NHẬN (KẾT HỢP AUTO-FIND RUNTIME)
// ============================================================================
static uintptr_t g_base = 0;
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
// 2. TRẠNG THÁI CHỨC NĂNG MOD & BỘ ĐẾM RUNTIME
// ============================================================================
static BOOL g_modSpeed     = NO;
static BOOL g_modBuffDame  = NO;
static BOOL g_modGodMod    = NO;
static BOOL g_modMana      = NO;
static BOOL g_modNoSkillCD = NO;

static volatile int32_t g_hitCount = 0;
static char g_runtimeReport[256] = "Auto-Find: Chờ quét runtime...";

// Con trỏ hàm động / tự tìm lúc chạy (nếu mở rộng IL2CPP dlsym có thể gán thêm)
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
    return (v >= 0x100000000ULL && v < 0x2000000000ULL);
}

static void ApplyBuffDameToInstance(void *self) {
    if (!g_modBuffDame || !IsValidHeapPtr(self)) return;
    // Thử cập nhật an toàn các offset dame đã ghi nhận nếu giá trị nằm trong vùng hợp lý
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

static uintptr_t DetectGameBase(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "UnityFramework")) {
            const char *slash = strrchr(name, '/');
            snprintf(g_baseName, sizeof(g_baseName), "%s", slash ? slash + 1 : name);
            return (uintptr_t)_dyld_get_image_header(i);
        }
    }
    const char *mainName = _dyld_get_image_name(0);
    const char *slash = mainName ? strrchr(mainName, '/') : NULL;
    snprintf(g_baseName, sizeof(g_baseName), "%s", slash ? slash + 1 : "MainBinary");
    return (uintptr_t)_dyld_get_image_header(0);
}

// Quét / kiểm tra offset runtime & gắn hook an toàn
static void RunAutoFindAndHook(void) {
    if (g_base == 0) {
        g_base = DetectGameBase();
    }
    if (g_base == 0) {
        snprintf(g_runtimeReport, sizeof(g_runtimeReport), "Auto-Find: Không tìm thấy base image.");
        return;
    }

    int hooked = 0;
    struct {
        uintptr_t rva;
        void *hookFn;
        void **origFn;
    } targets[] = {
        { RVA_C1_UPDATE_DAMAGE,    (void *)hook_updateDamage,       (void **)&orig_updateDamage },
        { RVA_C1_ATK_IN_RANGE,     (void *)hook_attackOtherInRange, (void **)&orig_attackOtherInRange },
        { RVA_C2_DO_INJURE_0,      (void *)hook_doInjure0,          (void **)&orig_doInjure0 },
        { RVA_C4_SET_INJURE,       (void *)hook_setInjureC4,        (void **)&orig_setInjureC4 },
        { RVA_C4_GET_HP,           (void *)hook_getHP,              (void **)&orig_getHP },
        { RVA_C4_GET_MAX_HP,       (void *)hook_getMaxHP,           (void **)&orig_getMaxHP },
        { RVA_C3_UPDATE,           (void *)hook_tickUpdate,         (void **)&orig_tickUpdate },
        { RVA_C3_TICK,             (void *)hook_tickInt,            (void **)&orig_tickInt },
    };

    for (size_t i = 0; i < sizeof(targets) / sizeof(targets[0]); i++) {
        if (*targets[i].origFn == NULL && targets[i].rva != 0) {
            MSHookFunction((void *)(g_base + targets[i].rva), targets[i].hookFn, targets[i].origFn);
            if (*targets[i].origFn != NULL) {
                hooked++;
            }
        }
    }

    snprintf(g_runtimeReport, sizeof(g_runtimeReport),
             "Base: %s (0x%lx) | Hook OK: %d/%zu",
             g_baseName, (unsigned long)g_base, hooked, sizeof(targets) / sizeof(targets[0]));
}

// ============================================================================
// 3. THÔNG TIN THIẾT BỊ, BUNDLE & PHIÊN BẢN GAME
// ============================================================================
static NSString *CurrentDeviceModel(void) {
    struct utsname systemInfo;
    uname(&systemInfo);
    return [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding] ?: @"Unknown iOS";
}

static NSString *CurrentBundleInfo(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown.bundle";
    NSString *appName = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"Game");
    return [NSString stringWithFormat:@"%@ (%@)", appName, bundleId];
}

static NSString *CurrentGameVersion(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *ver = info[@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *build = info[@"CFBundleVersion"] ?: @"1";
    return [NSString stringWithFormat:@"v%@ (%@)", ver, build];
}

static NSString *CurrentGameTitle(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    return info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"GAME");
}

// Gắn ảnh nút menu (ảnh 2) vào đây khi đóng gói tweak (ví dụ: [[NSBundle mainBundle] pathForResource:@"menu_icon" ofType:@"png"] hoặc base64)
static UIImage *MenuButtonIconImage(void) {
    NSString *path = [[NSBundle mainBundle] pathForResource:@"menu_icon" ofType:@"png"];
    if (path) {
        UIImage *img = [UIImage imageWithContentsOfFile:path];
        if (img) return img;
    }
    return nil;
}

// ============================================================================
// 4. GIAO DIỆN EMPTY MOD (BỐ CỤC NHƯ ẢNH 1)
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
@property (nonatomic, strong) UIView *homePageView;
@property (nonatomic, strong) UIView *modPageView;
@property (nonatomic, strong) UILabel *autoFindStatusLabel;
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

    // Nút mở menu (thay icon bằng ảnh 2)
    self.menuBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.menuBtn.frame = CGRectMake(24, 72, 46, 46);
    self.menuBtn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78];
    self.menuBtn.layer.cornerRadius = 23.0;
    self.menuBtn.layer.borderWidth = 1.5;
    self.menuBtn.layer.borderColor = [UIColor systemCyanColor].CGColor;
    self.menuBtn.clipsToBounds = YES;

    UIImage *customIcon = MenuButtonIconImage();
    if (customIcon) {
        [self.menuBtn setImage:customIcon forState:UIControlStateNormal];
        self.menuBtn.imageView.contentMode = UIViewContentModeScaleAspectFill;
    } else {
        [self.menuBtn setTitle:@"MENU" forState:UIControlStateNormal];
        [self.menuBtn setTitleColor:[UIColor systemCyanColor] forState:UIControlStateNormal];
        self.menuBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10];
    }

    [self.menuBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanMenu:)];
    [self.menuBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.menuBtn];

    // Khung menu chính (460 x 260) chia 3 cột giống ảnh 1:
    // Cột trái: Tab icon ngôi nhà + Tab chức năng mod
    // Cột giữa: Bundles, check máy đang sử dụng, phiên bản game
    // Cột phải: Nội dung trang (Home / Mod) & auto-find runtime
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(82, 42, 470, 265)];
    self.panel.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.11 alpha:0.95];
    self.panel.layer.cornerRadius = 12.0;
    self.panel.layer.borderWidth = 1.2;
    self.panel.layer.borderColor = [UIColor colorWithWhite:0.25 alpha:1.0].CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    // Header: Empty Mod + Tên Game
    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(14, 8, 220, 22)];
    titleLbl.text = @"Empty Mod";
    titleLbl.textColor = [UIColor systemCyanColor];
    titleLbl.font = [UIFont boldSystemFontOfSize:15];
    [self.panel addSubview:titleLbl];

    UILabel *gameNameLbl = [[UILabel alloc] initWithFrame:CGRectMake(236, 8, 220, 22)];
    gameNameLbl.text = [CurrentGameTitle() uppercaseString];
    gameNameLbl.textColor = [UIColor whiteColor];
    gameNameLbl.font = [UIFont boldSystemFontOfSize:13];
    gameNameLbl.textAlignment = NSTextAlignmentRight;
    [self.panel addSubview:gameNameLbl];

    UIView *dividerTop = [[UIView alloc] initWithFrame:CGRectMake(10, 34, 450, 1)];
    dividerTop.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1.0];
    [self.panel addSubview:dividerTop];

    // Cột trái (x: 10..96) - Tab ngôi nhà & Tab chức năng mod (đã bỏ lọc tên class)
    UIView *leftCol = [[UIView alloc] initWithFrame:CGRectMake(10, 42, 86, 212)];
    leftCol.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.03];
    leftCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:leftCol];

    self.homeTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.homeTabBtn.frame = CGRectMake(8, 12, 70, 38);
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.35 blue:0.55 alpha:0.9];
    self.homeTabBtn.layer.cornerRadius = 8.0;
    [self.homeTabBtn setTitle:@"🏠" forState:UIControlStateNormal];
    self.homeTabBtn.titleLabel.font = [UIFont systemFontOfSize:18];
    [self.homeTabBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.homeTabBtn];

    self.modTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modTabBtn.frame = CGRectMake(8, 60, 70, 44);
    self.modTabBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.modTabBtn.layer.cornerRadius = 8.0;
    [self.modTabBtn setTitle:@"MOD" forState:UIControlStateNormal];
    [self.modTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [self.modTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.modTabBtn];

    UIButton *scanBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    scanBtn.frame = CGRectMake(8, 158, 70, 40);
    scanBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.45 blue:0.32 alpha:0.85];
    scanBtn.layer.cornerRadius = 8.0;
    [scanBtn setTitle:@"Auto Scan" forState:UIControlStateNormal];
    [scanBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    scanBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10];
    [scanBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:scanBtn];

    // Cột giữa (x: 104..248) - Bundles, check máy đang sử dụng, phiên bản game
    UIView *midCol = [[UIView alloc] initWithFrame:CGRectMake(104, 42, 144, 212)];
    midCol.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    midCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:midCol];

    UILabel *midTitle = [[UILabel alloc] initWithFrame:CGRectMake(8, 8, 128, 18)];
    midTitle.text = @"THÔNG TIN";
    midTitle.textColor = [UIColor systemTealColor];
    midTitle.font = [UIFont boldSystemFontOfSize:11];
    [midCol addSubview:midTitle];

    UILabel *infoBody = [[UILabel alloc] initWithFrame:CGRectMake(8, 30, 128, 174)];
    infoBody.numberOfLines = 0;
    infoBody.textColor = [UIColor colorWithWhite:0.88 alpha:1.0];
    infoBody.font = [UIFont systemFontOfSize:10.5];
    infoBody.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Máy:\n%@\n\n• Phiên bản:\n%@",
                     CurrentBundleInfo(), CurrentDeviceModel(), CurrentGameVersion()];
    [midCol addSubview:infoBody];

    // Cột phải (x: 256..460) - Tab chức năng mod & trạng thái auto-find
    UIView *rightContainer = [[UIView alloc] initWithFrame:CGRectMake(256, 42, 204, 212)];
    rightContainer.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    rightContainer.layer.cornerRadius = 8.0;
    [self.panel addSubview:rightContainer];

    self.homePageView = [[UIView alloc] initWithFrame:rightContainer.bounds];
    [rightContainer addSubview:self.homePageView];

    UILabel *homeLbl = [[UILabel alloc] initWithFrame:CGRectMake(10, 10, 184, 20)];
    homeLbl.text = @"TRANG CHỦ - RUNTIME";
    homeLbl.textColor = [UIColor systemGreenColor];
    homeLbl.font = [UIFont boldSystemFontOfSize:11];
    [self.homePageView addSubview:homeLbl];

    self.autoFindStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 34, 184, 120)];
    self.autoFindStatusLabel.numberOfLines = 0;
    self.autoFindStatusLabel.textColor = [UIColor lightGrayColor];
    self.autoFindStatusLabel.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    self.autoFindStatusLabel.text = [NSString stringWithUTF8String:g_runtimeReport];
    [self.homePageView addSubview:self.autoFindStatusLabel];

    self.modPageView = [[UIView alloc] initWithFrame:rightContainer.bounds];
    self.modPageView.hidden = YES;
    [rightContainer addSubview:self.modPageView];

    [self addModSwitchRow:@"Speed"       y:8   tag:101];
    [self addModSwitchRow:@"Buff Dame"   y:46  tag:102];
    [self addModSwitchRow:@"GodMod"      y:84  tag:103];
    [self addModSwitchRow:@"Mana"        y:122 tag:104];
    [self addModSwitchRow:@"No Skill CD" y:160 tag:105];

    self.win.hidden = NO;

    [NSTimer scheduledTimerWithTimeInterval:0.6 repeats:YES block:^(NSTimer * _Nonnull timer) {
        if (!self.panel.hidden) {
            self.autoFindStatusLabel.text = [NSString stringWithFormat:@"%s\nHits: %d",
                                             g_runtimeReport, g_hitCount];
        }
    }];
}

- (void)addModSwitchRow:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(10, y, 120, 28)];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont boldSystemFontOfSize:11.5];
    [self.modPageView addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(166, y + 14);
    sw.tag = tag;
    sw.transform = CGAffineTransformMakeScale(0.72, 0.72);
    [sw addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.modPageView addSubview:sw];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
}

- (void)handlePanMenu:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.win];
    self.menuBtn.center = CGPointMake(self.menuBtn.center.x + delta.x, self.menuBtn.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:self.win];
}

- (void)showHomeTab {
    self.homePageView.hidden = NO;
    self.modPageView.hidden = YES;
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.35 blue:0.55 alpha:0.9];
    self.modTabBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
}

- (void)showModTab {
    self.homePageView.hidden = YES;
    self.modPageView.hidden = NO;
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.35 blue:0.55 alpha:0.9];
    self.homeTabBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
}

- (void)triggerAutoFind {
    RunAutoFindAndHook();
    self.autoFindStatusLabel.text = [NSString stringWithFormat:@"%s\nHits: %d",
                                     g_runtimeReport, g_hitCount];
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
