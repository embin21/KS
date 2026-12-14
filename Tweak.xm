#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <sys/utsname.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// ============================================================================
typedef struct {
    const char *title;
    const char *methodCandidates[4];
    const char *fieldCandidates[4];
    float patchFloat;
    BOOL patchBool;
    BOOL enabled;
    uintptr_t liveMethodPtr;
    size_t liveFieldOffset;
    int patchedCount;
    char matchedClass[48];
    char status[28];
} IpkDynamicHookRule;

static IpkDynamicHookRule g_dynRules[5] = {
    { "No Recoil",   { "DisableRecoil", "SetRecoil", "ApplyRecoil", NULL },   { "recoil", "kick", "recoilAmount", NULL },          0.0f,  NO,  NO, 0, 0, 0, "-", "OFF" },
    { "Fast Reload", { "Reload", "OnReload", "FinishReload", NULL },          { "reloadTime", "reloadDuration", "reload", NULL },  0.1f,  NO,  NO, 0, 0, 0, "-", "OFF" },
    { "Fire Rate",   { "Fire", "CanFire", "UpdateFireRate", NULL },           { "fireRate", "fireInterval", "delay", "cooldown" }, 0.03f, NO,  NO, 0, 0, 0, "-", "OFF" },
    { "Aim Assist",  { "UpdateAim", "AimAssist", "FindTarget", NULL },        { "aimAssist", "autoAim", "aimRadius", NULL },       1.0f,  YES, NO, 0, 0, 0, "-", "OFF" },
    { "No Spread",   { "GetSpread", "CalculateSpread", "ResetSpread", NULL }, { "spread", "currentSpread", "maxSpread", NULL },    0.0f,  NO,  NO, 0, 0, 0, "-", "OFF" }
};

typedef void* (*il2cpp_class_get_method_from_name_t)(void *klass, const char *name, int argsCount);
static il2cpp_class_get_method_from_name_t fn_class_get_method_dyn = NULL;

static uintptr_t IpkResolveClassMethodPtr(void *klass, const char *methodName) {
    if (!klass || !methodName) return 0;
    if (!fn_class_get_method_dyn) {
        fn_class_get_method_dyn = (il2cpp_class_get_method_from_name_t)dlsym(RTLD_DEFAULT, "il2cpp_class_get_method_from_name");
    }
    if (!fn_class_get_method_dyn) return 0;

    for (int argc = 0; argc <= 3; argc++) {
        void *methodInfo = fn_class_get_method_dyn(klass, methodName, argc);
        if (methodInfo && *(uintptr_t *)methodInfo > 0x100000000ULL) {
            return *(uintptr_t *)methodInfo;
        }
    }
    return 0;
}

static void IpkRunDynamicHookAndPatch(void) {
    IpkInitIl2Cpp();
    if (!fn_domain_get || !fn_domain_get_assemblies || !fn_assembly_get_image ||
        !fn_image_get_class_count || !fn_image_get_class || !fn_class_get_name) {
        return;
    }

    void *domain = fn_domain_get();
    size_t aCount = 0;
    void **assemblies = domain ? fn_domain_get_assemblies(domain, &aCount) : NULL;
    if (!assemblies || aCount == 0) return;

    for (int r = 0; r < 5; r++) {
        g_dynRules[r].patchedCount = 0;
        if (!g_dynRules[r].enabled) {
            snprintf(g_dynRules[r].status, sizeof(g_dynRules[r].status), "OFF");
        }
    }

    // 1. Dò methodPointer & field offset thực tế từ class trong các assembly
    for (size_t a = 0; a < aCount; a++) {
        void *img = fn_assembly_get_image(assemblies[a]);
        if (!img) continue;
        size_t cCount = fn_image_get_class_count(img);
        size_t limit = MIN(cCount, (size_t)4000);

        for (size_t i = 0; i < limit; i++) {
            void *klass = fn_image_get_class(img, i);
            if (!klass) continue;
            const char *cname = fn_class_get_name(klass);
            if (!cname || IpkIsExcludedUiOrSettingClass(cname)) continue;

            for (int r = 0; r < 5; r++) {
                IpkDynamicHookRule *rule = &g_dynRules[r];
                if (!rule->enabled) continue;

                if (rule->liveMethodPtr == 0) {
                    for (int m = 0; m < 4; m++) {
                        if (!rule->methodCandidates[m]) continue;
                        uintptr_t mPtr = IpkResolveClassMethodPtr(klass, rule->methodCandidates[m]);
                        if (mPtr != 0) {
                            rule->liveMethodPtr = mPtr;
                            snprintf(rule->matchedClass, sizeof(rule->matchedClass), "%s", cname);
                            break;
                        }
                    }
                }

                if (rule->liveFieldOffset == 0 && fn_class_get_fields && fn_field_get_name && fn_field_get_offset) {
                    void *iter = NULL;
                    void *field = NULL;
                    while ((field = fn_class_get_fields(klass, &iter)) != NULL) {
                        const char *fname = fn_field_get_name(field);
                        if (!fname) continue;
                        for (int f = 0; f < 4; f++) {
                            if (rule->fieldCandidates[f] && strcasestr(fname, rule->fieldCandidates[f])) {
                                size_t off = fn_field_get_offset(field);
                                if (off >= 0x10 && off <= 0x2000) {
                                    rule->liveFieldOffset = off;
                                    snprintf(rule->matchedClass, sizeof(rule->matchedClass), "%s", cname);
                                    break;
                                }
                            }
                        }
                        if (rule->liveFieldOffset != 0) break;
                    }
                }
            }
        }
    }

    // 2. Patch trực tiếp trên instance đang sống trong scene qua FindObjectsOfType
    if (icall_FindObjectsOfType) {
        int totalTypes = g_weaponTypeCount + g_actorTypeCount;
        for (int t = 0; t < totalTypes; t++) {
            void *sysType = (t < g_weaponTypeCount) ? g_weaponSysTypes[t] : g_actorSysTypes[t - g_weaponTypeCount];
            if (!sysType) continue;

            void *arrObj = icall_FindObjectsOfType(sysType);
            if (!IpkIsValidPtr(arrObj)) continue;

            uint64_t len = *(uint64_t *)((uintptr_t)arrObj + 0x18);
            if (len == 0 || len > 128) continue;
            void **items = (void **)((uintptr_t)arrObj + 0x20);

            for (uint64_t idx = 0; idx < len; idx++) {
                void *inst = items[idx];
                if (!IpkIsValidPtr(inst)) continue;

                for (int r = 0; r < 5; r++) {
                    IpkDynamicHookRule *rule = &g_dynRules[r];
                    if (!rule->enabled || rule->liveFieldOffset == 0) continue;

                    uintptr_t addr = (uintptr_t)inst + rule->liveFieldOffset;
                    if (rule->patchBool) {
                        *(uint8_t *)addr = 1;
                    } else {
                        *(float *)addr = rule->patchFloat;
                    }
                    rule->patchedCount++;
                }
            }
        }
    }

    // 3. Cập nhật trạng thái hiển thị
    for (int r = 0; r < 5; r++) {
        IpkDynamicHookRule *rule = &g_dynRules[r];
        if (!rule->enabled) continue;
        if (rule->patchedCount > 0) {
            snprintf(rule->status, sizeof(rule->status), "PATCHED (%d)", rule->patchedCount);
        } else if (rule->liveMethodPtr != 0 || rule->liveFieldOffset != 0) {
            snprintf(rule->status, sizeof(rule->status), "PTR_FOUND");
        } else {
            snprintf(rule->status, sizeof(rule->status), "NO_MATCH");
        }
    }
}
// ============================================================================
// 4. ICON PNG TĨNH & ICON NGÔI NHÀ
// ============================================================================
static UIImage *IpkCyberIconPng(void) {
    NSString *customPath = [[NSBundle mainBundle] pathForResource:@"mod_icon" ofType:@"png"];
    if (customPath && [[NSFileManager defaultManager] fileExistsAtPath:customPath]) {
        UIImage *loaded = [UIImage imageWithContentsOfFile:customPath];
        if (loaded) return [loaded imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }

    CGSize size = CGSizeMake(34, 34);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *hex = [UIBezierPath bezierPath];
    [hex moveToPoint:CGPointMake(17, 2.5)];
    [hex addLineToPoint:CGPointMake(29.5, 9.8)];
    [hex addLineToPoint:CGPointMake(29.5, 24.2)];
    [hex addLineToPoint:CGPointMake(17, 31.5)];
    [hex addLineToPoint:CGPointMake(4.5, 24.2)];
    [hex addLineToPoint:CGPointMake(4.5, 9.8)];
    [hex closePath];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.13 green:0.08 blue:0.24 alpha:0.95].CGColor);
    [hex fill];
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.62 green:0.35 blue:0.96 alpha:1.0].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    [hex stroke];

    UIBezierPath *bolt = [UIBezierPath bezierPath];
    [bolt moveToPoint:CGPointMake(19.5, 6.5)];
    [bolt addLineToPoint:CGPointMake(10.0, 18.5)];
    [bolt addLineToPoint:CGPointMake(16.8, 18.5)];
    [bolt addLineToPoint:CGPointMake(14.8, 27.5)];
    [bolt addLineToPoint:CGPointMake(24.0, 15.5)];
    [bolt addLineToPoint:CGPointMake(17.5, 15.5)];
    [bolt closePath];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.35 green:0.88 blue:1.0 alpha:1.0].CGColor);
    [bolt fill];

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static UIImage *IpkHomeHouseIcon(void) {
    CGSize size = CGSizeMake(24, 24);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *house = [UIBezierPath bezierPath];
    [house moveToPoint:CGPointMake(12, 3)];
    [house addLineToPoint:CGPointMake(21, 11)];
    [house addLineToPoint:CGPointMake(18.5, 11)];
    [house addLineToPoint:CGPointMake(18.5, 20)];
    [house addLineToPoint:CGPointMake(14, 20)];
    [house addLineToPoint:CGPointMake(14, 14.5)];
    [house addLineToPoint:CGPointMake(10, 14.5)];
    [house addLineToPoint:CGPointMake(10, 20)];
    [house addLineToPoint:CGPointMake(5.5, 20)];
    [house addLineToPoint:CGPointMake(5.5, 11)];
    [house addLineToPoint:CGPointMake(3, 11)];
    [house closePath];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.48 green:0.25 blue:0.85 alpha:1.0].CGColor);
    [house fill];

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// ============================================================================
// 5. LỚP OVERLAY VẼ ESP THEO NHÂN VẬT + VÒNG TRÒN SLIDER
// ============================================================================
@interface IpkLiveOverlayView : UIView
@end

@implementation IpkLiveOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    CGPoint center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));

    if (g_circleEnabled) {
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:0.92].CGColor);
        CGContextSetLineWidth(ctx, 1.8);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(center.x - g_circleRadius,
                                                     center.y - g_circleRadius,
                                                     g_circleRadius * 2.0,
                                                     g_circleRadius * 2.0));
    }

    if (g_espEnabled) {
        NSArray<IpkEspBox *> *boxes = IpkLiveEspBoxes();
        for (IpkEspBox *b in boxes) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:1.0 green:0.25 blue:0.25 alpha:0.95].CGColor);
            CGContextSetLineWidth(ctx, 1.6);
            CGContextStrokeRect(ctx, b.rect);

            CGContextMoveToPoint(ctx, center.x, 16.0);
            CGContextAddLineToPoint(ctx, CGRectGetMidX(b.rect), CGRectGetMinY(b.rect));
            CGContextStrokePath(ctx);

            NSDictionary *attrs = @{
                NSFontAttributeName: [UIFont boldSystemFontOfSize:9.0],
                NSForegroundColorAttributeName: [UIColor whiteColor],
                NSBackgroundColorAttributeName: [UIColor colorWithWhite:0.05 alpha:0.78]
            };
            [b.label drawAtPoint:CGPointMake(b.rect.origin.x, MAX(14.0, b.rect.origin.y - 13.0))
                  withAttributes:attrs];
        }
    }
}
@end

// ============================================================================
// 6. GIAO DIỆN CHUẨN ẢNH 3 + BÁM THEO NÚT ICON
// ============================================================================
@class IpkUIController;

@interface IpkLockedRootVC : UIViewController
@property (nonatomic, copy) void (^onLayout)(void);
@end

@interface IpkPassWindow : UIWindow @end
@implementation IpkPassWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view || [hit isKindOfClass:[IpkLiveOverlayView class]]) {
        return nil;
    }
    return hit;
}
@end

@interface IpkUIController : NSObject
@property (nonatomic, strong) IpkPassWindow *win;
@property (nonatomic, strong) IpkLiveOverlayView *overlayView;
@property (nonatomic, strong) CADisplayLink *frameLink;

@property (nonatomic, strong) UIButton *fabBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *brandLbl;
@property (nonatomic, strong) UILabel *gameTitleLbl;
@property (nonatomic, strong) UIButton *espTopBtn;
@property (nonatomic, strong) UIButton *closeBtn;
@property (nonatomic, strong) UIView *topDivider;

@property (nonatomic, strong) UIView *leftSidebar;
@property (nonatomic, strong) UIButton *homeNavBtn;
@property (nonatomic, strong) UIButton *modNavBtn;

@property (nonatomic, strong) UIView *homeCard;
@property (nonatomic, strong) UILabel *homeInfoLbl;

@property (nonatomic, strong) UIView *modMiddleCard;
@property (nonatomic, strong) UIView *modRightCard;
@property (nonatomic, strong) NSMutableArray<UILabel *> *switchLabels;
@property (nonatomic, strong) NSMutableArray<UISwitch *> *featureSwitches;

@property (nonatomic, strong) UILabel *circleLbl;
@property (nonatomic, strong) UISwitch *circleSwitch;
@property (nonatomic, strong) UILabel *radiusValLbl;
@property (nonatomic, strong) UISlider *radiusSlider;

@property (nonatomic, strong) UILabel *rvaHeaderLbl;
@property (nonatomic, strong) UITextView *rvaLogView;

+ (instancetype)shared;
- (UIWindowScene *)activeScene;
- (void)setup;
@end

@implementation IpkLockedRootVC
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIWindowScene *sc = [[IpkUIController shared] activeScene];
    UIInterfaceOrientation ori = sc ? sc.interfaceOrientation : UIInterfaceOrientationLandscapeRight;
    if (ori == UIInterfaceOrientationPortrait) return UIInterfaceOrientationMaskPortrait;
    if (ori == UIInterfaceOrientationPortraitUpsideDown) return UIInterfaceOrientationMaskPortraitUpsideDown;
    if (ori == UIInterfaceOrientationLandscapeLeft) return UIInterfaceOrientationMaskLandscapeLeft;
    return UIInterfaceOrientationMaskLandscapeRight;
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    UIWindowScene *sc = [[IpkUIController shared] activeScene];
    return (sc && sc.interfaceOrientation != UIInterfaceOrientationUnknown) ? sc.interfaceOrientation : UIInterfaceOrientationLandscapeRight;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.onLayout) self.onLayout();
}
@end

@implementation IpkUIController

+ (instancetype)shared {
    static IpkUIController *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[IpkUIController alloc] init]; });
    return inst;
}

- (UIWindowScene *)activeScene {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)sc;
            if (ws.activationState == UISceneActivationStateForegroundActive ||
                ws.activationState == UISceneActivationStateForegroundInactive) {
                return ws;
            }
        }
    }
    return nil;
}

- (CGRect)gameBounds {
    UIWindowScene *sc = [self activeScene];
    if (sc && !CGRectIsEmpty(sc.coordinateSpace.bounds)) {
        return sc.coordinateSpace.bounds;
    }
    return [UIScreen mainScreen].bounds;
}

- (void)positionPanelFollowingFab:(CGRect)b {
    CGRect fab = self.fabBtn.frame;
    BOOL portrait = (b.size.height > b.size.width);
    CGFloat pw = portrait ? MIN(360.0, b.size.width - 16.0) : MIN(560.0, b.size.width - fab.size.width - 28.0);
    CGFloat ph = portrait ? MIN(390.0, b.size.height - fab.size.height - 64.0) : MIN(300.0, b.size.height - 22.0);

    CGFloat px = fab.origin.x + fab.size.width + 10.0;
    if (px + pw > b.size.width - 8.0) {
        px = fab.origin.x - pw - 10.0;
    }
    px = MIN(MAX(8.0, px), MAX(8.0, b.size.width - pw - 8.0));

    CGFloat py = fab.origin.y - 20.0;
    py = MIN(MAX(10.0, py), MAX(10.0, b.size.height - ph - 10.0));

    self.panel.frame = CGRectMake(px, py, pw, ph);
}

- (void)layoutSubviewsOnly {
    if (!self.win || !self.panel) return;
    CGRect b = [self gameBounds];
    self.win.frame = b;
    self.win.rootViewController.view.frame = b;
    self.overlayView.frame = b;

    CGFloat fx = MIN(MAX(10.0, self.fabBtn.frame.origin.x), MAX(10.0, b.size.width - 54.0));
    CGFloat fy = MIN(MAX(36.0, self.fabBtn.frame.origin.y), MAX(36.0, b.size.height - 60.0));
    self.fabBtn.frame = CGRectMake(fx, fy, 44, 44);

    [self positionPanelFollowingFab:b];

    CGFloat pw = self.panel.frame.size.width;
    CGFloat ph = self.panel.frame.size.height;

    self.brandLbl.frame = CGRectMake(14, 10, 110, 24);
    self.closeBtn.frame = CGRectMake(pw - 36, 10, 24, 24);
    self.espTopBtn.frame = CGRectMake(pw - 118, 10, 76, 24);
    self.gameTitleLbl.frame = CGRectMake(126, 10, MAX(60.0, pw - 250.0), 24);
    self.topDivider.frame = CGRectMake(12, 40, pw - 24, 1);

    CGFloat bodyY = 48.0;
    CGFloat bodyH = ph - bodyY - 12.0;
    CGFloat sideW = 68.0;

    self.leftSidebar.frame = CGRectMake(12, bodyY, sideW, bodyH);
    self.homeNavBtn.frame = CGRectMake(6, 8, sideW - 12, 42);
    self.modNavBtn.frame = CGRectMake(6, 58, sideW - 12, 42);

    CGFloat contentX = 12 + sideW + 8.0;
    CGFloat contentW = pw - contentX - 12.0;

    self.homeCard.frame = CGRectMake(contentX, bodyY, contentW, bodyH);
    self.homeInfoLbl.frame = CGRectMake(12, 10, contentW - 24, bodyH - 20);

    CGFloat midW = contentW * 0.48;
    CGFloat rightW = contentW - midW - 8.0;
    self.modMiddleCard.frame = CGRectMake(contentX, bodyY, midW, bodyH);
    self.modRightCard.frame = CGRectMake(contentX + midW + 8.0, bodyY, rightW, bodyH);

    CGFloat rowH = 26.0;
    for (int i = 0; i < 5 && i < (int)self.switchLabels.count; i++) {
        CGFloat ry = 8.0 + i * rowH;
        self.switchLabels[(NSUInteger)i].frame = CGRectMake(10, ry, midW - 58.0, 22);
        UISwitch *sw = self.featureSwitches[(NSUInteger)i];
        sw.center = CGPointMake(midW - 28.0, ry + 11.0);
    }

    CGFloat circleY = 8.0 + 5 * rowH + 4.0;
    self.circleLbl.frame = CGRectMake(10, circleY, midW - 58.0, 22);
    self.circleSwitch.center = CGPointMake(midW - 28.0, circleY + 11.0);

    CGFloat sliderY = MIN(bodyH - 26.0, circleY + 25.0);
    self.radiusValLbl.frame = CGRectMake(10, sliderY, 44, 20);
    self.radiusSlider.frame = CGRectMake(54, sliderY, MAX(40.0, midW - 64.0), 20);

    self.rvaHeaderLbl.frame = CGRectMake(10, 8, rightW - 20, 18);
    self.rvaLogView.frame = CGRectMake(8, 28, rightW - 16, MAX(40.0, bodyH - 36.0));
}

- (void)setup {
    if (self.win) {
        [self layoutSubviewsOnly];
        self.win.hidden = NO;
        return;
    }

    g_base = IpkDetectBase();
    IpkInitIl2Cpp();
    IpkRebuildRvaLog();

    CGRect b = [self gameBounds];
    UIWindowScene *sc = [self activeScene];
    self.win = sc ? [[IpkPassWindow alloc] initWithWindowScene:sc]
                  : [[IpkPassWindow alloc] initWithFrame:b];
    self.win.frame = b;
    self.win.windowLevel = UIWindowLevelNormal + 10;
    self.win.backgroundColor = [UIColor clearColor];

    IpkLockedRootVC *rootVC = [[IpkLockedRootVC alloc] init];
    rootVC.view.frame = b;
    rootVC.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) weakSelf = self;
    rootVC.onLayout = ^{ [weakSelf layoutSubviewsOnly]; };
    self.win.rootViewController = rootVC;

    self.overlayView = [[IpkLiveOverlayView alloc] initWithFrame:b];
    self.overlayView.hidden = YES;
    [rootVC.view addSubview:self.overlayView];

    UIColor *panelBg = [UIColor colorWithRed:0.06 green:0.06 blue:0.09 alpha:0.95];
    UIColor *cardBg  = [UIColor colorWithRed:0.10 green:0.09 blue:0.16 alpha:0.88];
    UIColor *violet  = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    UIColor *borderV = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];

    self.fabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fabBtn.frame = CGRectMake(16, 110, 44, 44);
    self.fabBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.05 blue:0.10 alpha:0.95];
    self.fabBtn.layer.cornerRadius = 22.0;
    self.fabBtn.layer.borderWidth = 1.6;
    self.fabBtn.layer.borderColor = borderV.CGColor;
    self.fabBtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.fabBtn setImage:IpkCyberIconPng() forState:UIControlStateNormal];
    [self.fabBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFab:)];
    [self.fabBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.fabBtn];

    self.panel = [[UIView alloc] initWithFrame:CGRectZero];
    self.panel.backgroundColor = panelBg;
    self.panel.layer.cornerRadius = 14.0;
    self.panel.layer.borderWidth = 1.5;
    self.panel.layer.borderColor = borderV.CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.brandLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.brandLbl.text = @"@Ipkill_21";
    self.brandLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.brandLbl.font = [UIFont boldSystemFontOfSize:13.5];
    [self.panel addSubview:self.brandLbl];

    NSString *appName = [[NSBundle mainBundle] infoDictionary][@"CFBundleDisplayName"]
        ?: ([[NSBundle mainBundle] infoDictionary][@"CFBundleName"] ?: @"GAME");
    self.gameTitleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.gameTitleLbl.text = [appName uppercaseString];
    self.gameTitleLbl.textColor = [UIColor whiteColor];
    self.gameTitleLbl.font = [UIFont boldSystemFontOfSize:13.0];
    self.gameTitleLbl.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:self.gameTitleLbl];

    self.espTopBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.espTopBtn.backgroundColor = violet;
    self.espTopBtn.layer.cornerRadius = 7.0;
    [self.espTopBtn setTitle:@"ESP: OFF" forState:UIControlStateNormal];
    [self.espTopBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.espTopBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.espTopBtn addTarget:self action:@selector(toggleEsp) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.espTopBtn];

    self.closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closeBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.13 blue:0.24 alpha:0.95];
    self.closeBtn.layer.cornerRadius = 7.0;
    [self.closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [self.closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.closeBtn];

    self.topDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.topDivider.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.45];
    [self.panel addSubview:self.topDivider];

    self.leftSidebar = [[UIView alloc] initWithFrame:CGRectZero];
    self.leftSidebar.backgroundColor = cardBg;
    self.leftSidebar.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.leftSidebar];

    self.homeNavBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeNavBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
    self.homeNavBtn.layer.cornerRadius = 8.0;
    [self.homeNavBtn setImage:IpkHomeHouseIcon() forState:UIControlStateNormal];
    [self.homeNavBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [self.leftSidebar addSubview:self.homeNavBtn];

    self.modNavBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modNavBtn.backgroundColor = violet;
    self.modNavBtn.layer.cornerRadius = 8.0;
    [self.modNavBtn setTitle:@"MOD" forState:UIControlStateNormal];
    [self.modNavBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modNavBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.modNavBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [self.leftSidebar addSubview:self.modNavBtn];

    self.homeCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.homeCard.backgroundColor = cardBg;
    self.homeCard.layer.cornerRadius = 10.0;
    self.homeCard.hidden = YES;
    [self.panel addSubview:self.homeCard];

    self.homeInfoLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeInfoLbl.numberOfLines = 0;
    self.homeInfoLbl.textColor = [UIColor whiteColor];
    self.homeInfoLbl.font = [UIFont systemFontOfSize:11.0];
    struct utsname sysInfo;
    uname(&sysInfo);
    NSString *machine = [NSString stringWithCString:sysInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS";
    NSString *osVer = [[UIDevice currentDevice] systemVersion] ?: @"";
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
    NSString *ver = [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"] ?: @"1.0";
    self.homeInfoLbl.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Thiết bị: %@ (iOS %@)\n• Phiên bản game: v%@\n• Module: %@ (Base: 0x%lx)",
                             bid, machine, osVer, ver, g_baseModName, (unsigned long)g_base];
    [self.homeCard addSubview:self.homeInfoLbl];

    self.modMiddleCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.modMiddleCard.backgroundColor = cardBg;
    self.modMiddleCard.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.modMiddleCard];

    self.switchLabels = [NSMutableArray arrayWithCapacity:5];
    self.featureSwitches = [NSMutableArray arrayWithCapacity:5];

    for (int i = 0; i < 5; i++) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
        lbl.text = [NSString stringWithUTF8String:g_heapMods[i].title];
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont boldSystemFontOfSize:10.5];
        [self.modMiddleCard addSubview:lbl];
        [self.switchLabels addObject:lbl];

        UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
        sw.tag = 300 + i;
        sw.onTintColor = violet;
        sw.transform = CGAffineTransformMakeScale(0.66, 0.66);
        [sw addTarget:self action:@selector(onFeatureSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        [self.modMiddleCard addSubview:sw];
        [self.featureSwitches addObject:sw];
    }

    self.circleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.circleLbl.text = @"Vòng tròn";
    self.circleLbl.textColor = [UIColor colorWithRed:0.55 green:0.98 blue:0.72 alpha:1.0];
    self.circleLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modMiddleCard addSubview:self.circleLbl];

    self.circleSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.circleSwitch.onTintColor = [UIColor colorWithRed:0.25 green:0.78 blue:0.48 alpha:1.0];
    self.circleSwitch.transform = CGAffineTransformMakeScale(0.66, 0.66);
    [self.circleSwitch addTarget:self action:@selector(onCircleSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.modMiddleCard addSubview:self.circleSwitch];

    self.radiusValLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.radiusValLbl.text = [NSString stringWithFormat:@"R:%.0f", g_circleRadius];
    self.radiusValLbl.textColor = [UIColor colorWithRed:0.55 green:0.98 blue:0.72 alpha:1.0];
    self.radiusValLbl.font = [UIFont boldSystemFontOfSize:9.5];
    [self.modMiddleCard addSubview:self.radiusValLbl];

    self.radiusSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.radiusSlider.minimumValue = 25.0;
    self.radiusSlider.maximumValue = 220.0;
    self.radiusSlider.value = (float)g_circleRadius;
    self.radiusSlider.minimumTrackTintColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:1.0];
    [self.radiusSlider addTarget:self action:@selector(onRadiusSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.modMiddleCard addSubview:self.radiusSlider];

    self.modRightCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.modRightCard.backgroundColor = cardBg;
    self.modRightCard.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.modRightCard];

    self.rvaHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.rvaHeaderLbl.text = @"RVA LOG";
    self.rvaHeaderLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.rvaHeaderLbl.font = [UIFont boldSystemFontOfSize:11.0];
    [self.modRightCard addSubview:self.rvaHeaderLbl];

    self.rvaLogView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.rvaLogView.backgroundColor = [UIColor clearColor];
    self.rvaLogView.editable = NO;
    self.rvaLogView.selectable = YES;
    self.rvaLogView.textContainerInset = UIEdgeInsetsMake(0, 0, 0, 0);
    self.rvaLogView.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    self.rvaLogView.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.rvaLogView.text = g_rvaLogText;
    [self.modRightCard addSubview:self.rvaLogView];

    self.frameLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayTick)];
    self.frameLink.preferredFramesPerSecond = 30;
    [self.frameLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [self layoutSubviewsOnly];
    self.win.hidden = NO;
}

- (void)onDisplayTick {
    IpkApplyHeapModsTick();
    if (g_espEnabled) {
        IpkUpdateLiveEspBoxes([self gameBounds].size);
    }
    if (g_espEnabled || g_circleEnabled) {
        [self.overlayView setNeedsDisplay];
    }
}

- (void)onFeatureSwitchChanged:(UISwitch *)sender {
    int idx = (int)(sender.tag - 300);
    if (idx >= 0 && idx < 5) {
        g_heapMods[idx].enabled = sender.isOn;
        if (!sender.isOn) {
            snprintf(g_heapMods[idx].status, sizeof(g_heapMods[idx].status), "OFF");
        }
        IpkApplyHeapModsTick();
        IpkRebuildRvaLog();
        self.rvaLogView.text = g_rvaLogText;
    }
}

- (void)onCircleSwitchChanged:(UISwitch *)sender {
    g_circleEnabled = sender.isOn;
    self.overlayView.hidden = (!g_espEnabled && !g_circleEnabled);
    [self.overlayView setNeedsDisplay];
}

- (void)onRadiusSliderChanged:(UISlider *)slider {
    g_circleRadius = (CGFloat)slider.value;
    self.radiusValLbl.text = [NSString stringWithFormat:@"R:%.0f", g_circleRadius];
    if (g_circleEnabled) {
        [self.overlayView setNeedsDisplay];
    }
}

- (void)toggleEsp {
    g_espEnabled = !g_espEnabled;
    self.overlayView.hidden = (!g_espEnabled && !g_circleEnabled);
    [self.espTopBtn setTitle:(g_espEnabled ? @"ESP: ON" : @"ESP: OFF") forState:UIControlStateNormal];
    self.espTopBtn.backgroundColor = g_espEnabled
        ? [UIColor colorWithRed:0.15 green:0.55 blue:0.32 alpha:1.0]
        : [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    if (g_espEnabled) {
        IpkUpdateLiveEspBoxes([self gameBounds].size);
    }
    IpkRebuildRvaLog();
    self.rvaLogView.text = g_rvaLogText;
    [self.overlayView setNeedsDisplay];
}

- (void)showHomeTab {
    self.homeCard.hidden = NO;
    self.modMiddleCard.hidden = YES;
    self.modRightCard.hidden = YES;
    self.homeNavBtn.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    self.modNavBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
}

- (void)showModTab {
    self.homeCard.hidden = YES;
    self.modMiddleCard.hidden = NO;
    self.modRightCard.hidden = NO;
    self.modNavBtn.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    self.homeNavBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
    IpkRebuildRvaLog();
    self.rvaLogView.text = g_rvaLogText;
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self positionPanelFollowingFab:[self gameBounds]];
        [self layoutSubviewsOnly];
        IpkRebuildRvaLog();
        self.rvaLogView.text = g_rvaLogText;
    }
}

- (void)closePanel {
    self.panel.hidden = YES;
}

- (void)dragFab:(UIPanGestureRecognizer *)pan {
    CGRect b = [self gameBounds];
    CGPoint d = [pan translationInView:self.win];
    CGFloat nx = MIN(MAX(10.0, self.fabBtn.frame.origin.x + d.x), MAX(10.0, b.size.width - 54.0));
    CGFloat ny = MIN(MAX(36.0, self.fabBtn.frame.origin.y + d.y), MAX(36.0, b.size.height - 60.0));
    self.fabBtn.frame = CGRectMake(nx, ny, 44, 44);
    [pan setTranslation:CGPointZero inView:self.win];

    if (!self.panel.hidden) {
        [self positionPanelFollowingFab:b];
        [self layoutSubviewsOnly];
    }
}

@end

// ============================================================================
// 7. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkUIController shared] setup];
            });
        });

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkUIController shared] setup];
            });
        }];
    }
}
