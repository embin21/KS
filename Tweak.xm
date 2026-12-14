#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <sys/utsname.h>
#import <unistd.h>
#import <string.h>
#import <stdint.h>
#import <stdarg.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/syscall.h>

#if defined(__has_include)
#if __has_include(<substrate.h>)
#import <substrate.h>
#endif
#endif

#ifndef MSHookFunction
#ifdef __cplusplus
extern "C" {
#endif
static inline void Ipk_MSHookFunctionFallback(void *symbol, void *replace, void **result) {
    typedef void (*MSHookFuncType)(void *, void *, void **);
    static MSHookFuncType fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ fn = (MSHookFuncType)dlsym(RTLD_DEFAULT, "MSHookFunction"); });
    if (fn) fn(symbol, replace, result);
}
#define MSHookFunction(symbol, replace, result) Ipk_MSHookFunctionFallback((void *)(symbol), (void *)(replace), (void **)(result))
#ifdef __cplusplus
}
#endif
#endif

// ============================================================================
// 0. BYPASS SHIELD — ẨN DYLIB / DEBUG / JB
// ============================================================================
static const char *kTargetDylibName = "KS.dylib"; // <-- ĐỔI theo tên file .dylib của Bin
static const char *kTargetDylibAlt  = "Tweak.dylib";       // <-- Fallback

static int (*orig_ptrace)(int, int, void *, int);
static int hook_ptrace(int req, int pid, void *addr, int data) {
    if (req == 31) return 0;
    return orig_ptrace ? orig_ptrace(req, pid, addr, data) : 0;
}

static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int ret = orig_sysctl ? orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen) : -1;
    if (name && namelen >= 2 && name[0] == 1 && (name[1] == 14 || name[1] == 3) &&
        ret == 0 && oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        struct kinfo_proc *info = (struct kinfo_proc *)oldp;
        info->kp_proc.p_flag &= ~0x00000800;
    }
    return ret;
}

static uint32_t (*orig_dyld_image_count)(void);
static uint32_t hook_dyld_image_count(void) {
    uint32_t c = orig_dyld_image_count ? orig_dyld_image_count() : 0;
    return c > 0 ? c - 1 : 0;
}

static const char* (*orig_dyld_get_image_name)(uint32_t);
static const char* hook_dyld_get_image_name(uint32_t idx) {
    const char *n = orig_dyld_get_image_name ? orig_dyld_get_image_name(idx) : NULL;
    if (n && (strstr(n, kTargetDylibName) || strstr(n, kTargetDylibAlt))) {
        return "/usr/lib/system/libsystem_kernel.dylib";
    }
    return n;
}

static NSArray *(*orig_windows)(id, SEL);
static NSArray *hook_windows(id self, SEL _cmd) {
    NSArray *wins = orig_windows ? orig_windows(self, _cmd) : @[];
    NSMutableArray *filtered = [NSMutableArray array];
    for (UIWindow *w in wins) {
        NSString *cls = NSStringFromClass([w class]);
        if ([cls containsString:@"TransparentWindow"] || [cls containsString:@"Bypass"] || [cls containsString:@"Passthrough"]) {
            continue;
        }
        [filtered addObject:w];
    }
    return filtered;
}

static int (*orig_stat)(const char *, struct stat *);
static int hook_stat(const char *path, struct stat *buf) {
    if (path && (strstr(path, "Cydia") || strstr(path, "Sileo") ||
                 strstr(path, "substrate") || strstr(path, "frida") ||
                 strstr(path, "cycript") || strstr(path, "UrbanBypass") ||
                 strstr(path, "Tweak.dylib"))) return -1;
    return orig_stat ? orig_stat(path, buf) : -1;
}

static int (*orig_access)(const char *, int);
static int hook_access(const char *path, int mode) {
    if (path && (strstr(path, "Cydia") || strstr(path, "Sileo") ||
                 strstr(path, "substrate") || strstr(path, "frida") ||
                 strstr(path, "UrbanBypass") || strstr(path, "Tweak.dylib"))) return -1;
    return orig_access ? orig_access(path, mode) : -1;
}

static int (*orig_csops)(pid_t, unsigned int, void *, size_t);
static int hook_csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize) {
    if (ops == 0) { if (useraddr) memset(useraddr, 0, usersize); return 0; }
    return orig_csops ? orig_csops(pid, ops, useraddr, usersize) : 0;
}

static char* (*orig_strstr)(const char *, const char *);
static char* hook_strstr(const char *haystack, const char *needle) {
    if (needle && (strcmp(needle, "substrate") == 0 ||
                   strcmp(needle, "frida") == 0 ||
                   strcmp(needle, "cycript") == 0 ||
                   strstr(needle, "UrbanBypass") ||
                   strstr(needle, "Tweak.dylib"))) return NULL;
    return orig_strstr ? orig_strstr(haystack, needle) : NULL;
}static int hook_syscall(int number, ...) {
    if (number == 169) return 0; // SYS_csops
    va_list args; va_start(args, number);
    void *a1 = va_arg(args, void *); void *a2 = va_arg(args, void *);
    void *a3 = va_arg(args, void *); void *a4 = va_arg(args, void *);
    va_end(args);
    // Gọi syscall qua dlsym để tránh deprecation warning
    static int (*real_syscall)(int, ...) = NULL;
    if (!real_syscall) real_syscall = (int (*)(int, ...))dlsym(RTLD_DEFAULT, "syscall");
    if (real_syscall) return real_syscall(number, a1, a2, a3, a4);
    return -1;
}

static void InstallUrbanBypass(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        #define SAFE_HOOK(symName, hookFn, origVar) do { \
            void *_t = dlsym(RTLD_DEFAULT, symName); \
            if (_t) MSHookFunction(_t, (void *)(hookFn), (void **)&(origVar)); \
        } while(0)
        SAFE_HOOK("ptrace", hook_ptrace, orig_ptrace);
        SAFE_HOOK("sysctl", hook_sysctl, orig_sysctl);
        SAFE_HOOK("_dyld_image_count", hook_dyld_image_count, orig_dyld_image_count);
        SAFE_HOOK("_dyld_get_image_name", hook_dyld_get_image_name, orig_dyld_get_image_name);
        SAFE_HOOK("stat", hook_stat, orig_stat);
        SAFE_HOOK("access", hook_access, orig_access);
        SAFE_HOOK("csops", hook_csops, orig_csops);
        SAFE_HOOK("strstr", hook_strstr, orig_strstr);

        void *sys_sym = dlsym(RTLD_DEFAULT, "syscall");
        if (sys_sym) MSHookFunction(sys_sym, (void *)hook_syscall, NULL);

        Class appClass = objc_getClass("UIApplication");
        if (appClass) {
            Method m = class_getInstanceMethod(appClass, @selector(windows));
            if (m) MSHookFunction((void *)method_getImplementation(m), (void *)hook_windows, (void **)&orig_windows);
        }
    });
}

// ============================================================================
// 1. KIỂM TRA TRẠNG THÁI MÔI TRƯỜNG CHỈ ĐỌC (READ-ONLY TELEMETRY)
// ============================================================================
static uintptr_t g_imgBase = 0;
static int32_t g_imgIdx = -1;
static NSString *g_imgName = @"UnityFramework";
static NSString *g_envSummary = @"";

// [FIX] Loop NULL-terminated để vẫn tìm được UnityFramework khi count bị bypass giảm
static uintptr_t IpkLocateMainImage(void) {
    for (int32_t i = 0; i < 4096; i++) {
        const char *name = _dyld_get_image_name((uint32_t)i);
        if (!name) break;
        if (strstr(name, "UnityFramework")) {
            g_imgIdx = i;
            g_imgName = @"UnityFramework";
            return (uintptr_t)_dyld_get_image_header((uint32_t)i);
        }
    }
    g_imgIdx = 0;
    g_imgName = @"MainBinary";
    return (uintptr_t)_dyld_get_image_header(0);
}

static BOOL IpkHasTracedFlag(void) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc info;
    memset(&info, 0, sizeof(info));
    size_t size = sizeof(info);
    if (sysctl(mib, 4, &info, &size, NULL, 0) == 0 && size >= sizeof(info)) {
        return ((info.kp_proc.p_flag & P_TRACED) != 0);
    }
    return NO;
}

static int IpkCountKnownJailbreakPaths(void) {
    const char *paths[] = {
        "/Applications/Cydia.app",
        "/Applications/Sileo.app",
        "/Library/MobileSubstrate/MobileSubstrate.dylib",
        "/usr/sbin/sshd",
        "/private/var/lib/apt"
    };
    int hits = 0;
    for (int i = 0; i < 5; i++) {
        struct stat st;
        if (stat(paths[i], &st) == 0) hits++;
    }
    return hits;
}

static void IpkRefreshEnvReport(void) {
    uint32_t dylibs = _dyld_image_count();
    BOOL traced = IpkHasTracedFlag();
    int jbPaths = IpkCountKnownJailbreakPaths();

    g_envSummary = [NSString stringWithFormat:
        @"Module: %@ (#%d) @ 0x%lx\n"
        @"Dyld Images: %u\n"
        @"P_TRACED: %@\n"
        @"JB Path Hits: %d/5",
        g_imgName, g_imgIdx, (unsigned long)g_imgBase,
        dylibs,
        traced ? @"YES" : @"NO",
        jbPaths];
}

// ============================================================================
// 2. ICON ĐẦU LÂU & ICON HOME
// ============================================================================
static UIImage *IpkMakeSkullIcon(void) {
    CGSize sz = CGSizeMake(34, 34);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *bg = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(2, 2, 30, 30)];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.12 green:0.08 blue:0.22 alpha:0.96].CGColor);
    [bg fill];
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0].CGColor);
    CGContextSetLineWidth(ctx, 1.5);
    [bg stroke];

    UIBezierPath *skull = [UIBezierPath bezierPathWithArcCenter:CGPointMake(17, 14.5)
                                                          radius:8.0
                                                      startAngle:M_PI * 0.85
                                                        endAngle:M_PI * 2.15
                                                       clockwise:YES];
    [skull addLineToPoint:CGPointMake(22.2, 21.5)];
    [skull addLineToPoint:CGPointMake(19.5, 22.5)];
    [skull addLineToPoint:CGPointMake(19.5, 26.5)];
    [skull addLineToPoint:CGPointMake(14.5, 26.5)];
    [skull addLineToPoint:CGPointMake(14.5, 22.5)];
    [skull addLineToPoint:CGPointMake(11.8, 21.5)];
    [skull closePath];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.94 green:0.92 blue:1.0 alpha:1.0].CGColor);
    [skull fill];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.12 green:0.08 blue:0.22 alpha:1.0].CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(11.8, 13.0, 4.0, 4.5));
    CGContextFillEllipseInRect(ctx, CGRectMake(18.2, 13.0, 4.0, 4.5));

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static UIImage *IpkMakeHomeIcon(void) {
    CGSize sz = CGSizeMake(24, 24);
    UIGraphicsBeginImageContextWithOptions(sz, NO, 0.0);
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
// 3. GIAO DIỆN MENU
// ============================================================================
@class IpkEnvMenuController;

@interface IpkFixedAxisVC : UIViewController
@property (nonatomic, copy) void (^onLayout)(void);
@end

@interface IpkTransparentWindow : UIWindow @end
@implementation IpkTransparentWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}
@end

@interface IpkEnvMenuController : NSObject
@property (nonatomic, strong) IpkTransparentWindow *win;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, assign) CFTimeInterval lastUpdate;

@property (nonatomic, strong) UIButton *fabBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *brandLbl;
@property (nonatomic, strong) UILabel *titleLbl;
@property (nonatomic, strong) UIButton *closeBtn;
@property (nonatomic, strong) UIView *divider;

@property (nonatomic, strong) UIView *sidebar;
@property (nonatomic, strong) UIButton *homeBtn;
@property (nonatomic, strong) UIButton *checkTabBtn;

@property (nonatomic, strong) UIView *homeCard;
@property (nonatomic, strong) UILabel *homeLbl;

@property (nonatomic, strong) UIView *logCard;
@property (nonatomic, strong) UILabel *logHeaderLbl;
@property (nonatomic, strong) UITextView *logView;

+ (instancetype)shared;
- (UIWindowScene *)activeScene;
- (void)setup;
@end

@implementation IpkFixedAxisVC
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIWindowScene *sc = [[IpkEnvMenuController shared] activeScene];
    UIInterfaceOrientation ori = sc ? sc.interfaceOrientation : UIInterfaceOrientationPortrait;
    if (ori == UIInterfaceOrientationPortrait) return UIInterfaceOrientationMaskPortrait;
    if (ori == UIInterfaceOrientationPortraitUpsideDown) return UIInterfaceOrientationMaskPortraitUpsideDown;
    if (ori == UIInterfaceOrientationLandscapeLeft) return UIInterfaceOrientationMaskLandscapeLeft;
    return UIInterfaceOrientationMaskLandscapeRight;
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    UIWindowScene *sc = [[IpkEnvMenuController shared] activeScene];
    return (sc && sc.interfaceOrientation != UIInterfaceOrientationUnknown) ? sc.interfaceOrientation : UIInterfaceOrientationPortrait;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.onLayout) self.onLayout();
}
@end

@implementation IpkEnvMenuController

+ (instancetype)shared {
    static IpkEnvMenuController *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[IpkEnvMenuController alloc] init]; });
    return inst;
}

- (UIWindowScene *)activeScene {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)sc;
            if (ws.activationState == UISceneActivationStateForegroundActive ||
                ws.activationState == UISceneActivationStateForegroundInactive) return ws;
        }
    }
    return nil;
}

- (CGRect)boundsNow {
    UIWindowScene *sc = [self activeScene];
    if (sc && !CGRectIsEmpty(sc.coordinateSpace.bounds)) return sc.coordinateSpace.bounds;
    return [UIScreen mainScreen].bounds;
}

- (void)layoutMenu {
    if (!self.win || !self.panel) return;
    CGRect b = [self boundsNow];
    self.win.frame = b;
    self.win.rootViewController.view.frame = b;

    CGFloat fx = MIN(MAX(12.0, self.fabBtn.frame.origin.x), MAX(12.0, b.size.width - 56.0));
    CGFloat fy = MIN(MAX(42.0, self.fabBtn.frame.origin.y), MAX(42.0, b.size.height - 64.0));
    self.fabBtn.frame = CGRectMake(fx, fy, 44, 44);

    BOOL portrait = (b.size.height >= b.size.width);
    CGFloat pad = 12.0;
    if (portrait) {
        CGFloat pw = MAX(250.0, b.size.width - pad * 2.0);
        CGFloat topY = MAX(92.0, CGRectGetMaxY(self.fabBtn.frame) + 10.0);
        CGFloat maxH = MAX(170.0, b.size.height - topY - 16.0);
        CGFloat ph = MIN(310.0, maxH);
        CGFloat px = (b.size.width - pw) * 0.5;
        CGFloat py = MIN(topY, MAX(16.0, b.size.height - ph - 16.0));
        self.panel.frame = CGRectMake(px, py, pw, ph);
    } else {
        CGFloat pw = MIN(520.0, MAX(280.0, b.size.width - self.fabBtn.frame.size.width - 32.0));
        CGFloat ph = MIN(280.0, MAX(180.0, b.size.height - 32.0));
        CGFloat px = self.fabBtn.frame.origin.x + self.fabBtn.frame.size.width + 10.0;
        if (px + pw > b.size.width - pad) px = self.fabBtn.frame.origin.x - pw - 10.0;
        px = MIN(MAX(pad, px), MAX(pad, b.size.width - pw - pad));
        CGFloat py = MIN(MAX(16.0, self.fabBtn.frame.origin.y - 16.0), MAX(16.0, b.size.height - ph - 16.0));
        self.panel.frame = CGRectMake(px, py, pw, ph);
    }

    CGFloat pw = self.panel.frame.size.width;
    CGFloat ph = self.panel.frame.size.height;
    self.brandLbl.frame = CGRectMake(12, 9, 92, 22);
    self.closeBtn.frame = CGRectMake(pw - 34, 9, 22, 22);
    self.titleLbl.frame = CGRectMake(106, 9, MAX(50.0, pw - 146.0), 22);
    self.divider.frame = CGRectMake(10, 36, pw - 20, 1);

    CGFloat bodyY = 44.0;
    CGFloat bodyH = MAX(80.0, ph - bodyY - 10.0);
    CGFloat sideW = (pw < 330.0) ? 54.0 : 64.0;

    self.sidebar.frame = CGRectMake(10, bodyY, sideW, bodyH);
    self.homeBtn.frame = CGRectMake(6, 8, sideW - 12, 38);
    self.checkTabBtn.frame = CGRectMake(6, 52, sideW - 12, 38);

    CGFloat cx = 10.0 + sideW + 8.0;
    CGFloat cw = MAX(120.0, pw - cx - 10.0);

    self.homeCard.frame = CGRectMake(cx, bodyY, cw, bodyH);
    self.homeLbl.frame = CGRectMake(10, 8, cw - 20, bodyH - 16);

    self.logCard.frame = CGRectMake(cx, bodyY, cw, bodyH);
    self.logHeaderLbl.frame = CGRectMake(10, 6, cw - 20, 18);
    self.logView.frame = CGRectMake(8, 26, cw - 16, MAX(40.0, bodyH - 34.0));
}

- (void)setup {
    if (self.win) { [self layoutMenu]; self.win.hidden = NO; return; }

    g_imgBase = IpkLocateMainImage();
    IpkRefreshEnvReport();

    CGRect b = [self boundsNow];
    UIWindowScene *sc = [self activeScene];
    self.win = sc ? [[IpkTransparentWindow alloc] initWithWindowScene:sc]
                  : [[IpkTransparentWindow alloc] initWithFrame:b];
    self.win.frame = b;
    self.win.windowLevel = UIWindowLevelNormal + 10;
    self.win.backgroundColor = [UIColor clearColor];

    IpkFixedAxisVC *vc = [[IpkFixedAxisVC alloc] init];
    vc.view.frame = b;
    vc.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) weakSelf = self;
    vc.onLayout = ^{ [weakSelf layoutMenu]; };
    self.win.rootViewController = vc;

    UIColor *panelBg = [UIColor colorWithRed:0.06 green:0.06 blue:0.09 alpha:0.96];
    UIColor *cardBg  = [UIColor colorWithRed:0.10 green:0.09 blue:0.16 alpha:0.90];
    UIColor *violet  = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    UIColor *borderV = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];

    self.fabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fabBtn.frame = CGRectMake(14, 52, 44, 44);
    self.fabBtn.backgroundColor = [UIColor colorWithRed:0.07 green:0.06 blue:0.12 alpha:0.96];
    self.fabBtn.layer.cornerRadius = 22.0;
    self.fabBtn.layer.borderWidth = 1.6;
    self.fabBtn.layer.borderColor = borderV.CGColor;
    self.fabBtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.fabBtn setImage:IpkMakeSkullIcon() forState:UIControlStateNormal];
    [self.fabBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFab:)];
    [self.fabBtn addGestureRecognizer:pan];
    [vc.view addSubview:self.fabBtn];

    self.panel = [[UIView alloc] initWithFrame:CGRectZero];
    self.panel.backgroundColor = panelBg;
    self.panel.layer.cornerRadius = 14.0;
    self.panel.layer.borderWidth = 1.5;
    self.panel.layer.borderColor = borderV.CGColor;
    self.panel.hidden = YES;
    [vc.view addSubview:self.panel];

    self.brandLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.brandLbl.text = @"@Ipkill_21";
    self.brandLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.brandLbl.font = [UIFont boldSystemFontOfSize:13.0];
    [self.panel addSubview:self.brandLbl];

    NSString *appName = [[NSBundle mainBundle] infoDictionary][@"CFBundleDisplayName"]
        ?: ([[NSBundle mainBundle] infoDictionary][@"CFBundleName"] ?: @"GAME");
    self.titleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLbl.text = [appName uppercaseString];
    self.titleLbl.textColor = [UIColor whiteColor];
    self.titleLbl.font = [UIFont boldSystemFontOfSize:12.5];
    self.titleLbl.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:self.titleLbl];

    self.closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closeBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.13 blue:0.24 alpha:0.95];
    self.closeBtn.layer.cornerRadius = 7.0;
    [self.closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [self.closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.closeBtn];

    self.divider = [[UIView alloc] initWithFrame:CGRectZero];
    self.divider.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.45];
    [self.panel addSubview:self.divider];

    self.sidebar = [[UIView alloc] initWithFrame:CGRectZero];
    self.sidebar.backgroundColor = cardBg;
    self.sidebar.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.sidebar];

    self.homeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
    self.homeBtn.layer.cornerRadius = 8.0;
    [self.homeBtn setImage:IpkMakeHomeIcon() forState:UIControlStateNormal];
    [self.homeBtn addTarget:self action:@selector(showHome) forControlEvents:UIControlEventTouchUpInside];
    [self.sidebar addSubview:self.homeBtn];

    self.checkTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.checkTabBtn.backgroundColor = violet;
    self.checkTabBtn.layer.cornerRadius = 8.0;
    [self.checkTabBtn setTitle:@"INFO" forState:UIControlStateNormal];
    [self.checkTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.checkTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [self.checkTabBtn addTarget:self action:@selector(showCheck) forControlEvents:UIControlEventTouchUpInside];
    [self.sidebar addSubview:self.checkTabBtn];

    self.homeCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.homeCard.backgroundColor = cardBg;
    self.homeCard.layer.cornerRadius = 10.0;
    self.homeCard.hidden = YES;
    [self.panel addSubview:self.homeCard];

    self.homeLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeLbl.numberOfLines = 0;
    self.homeLbl.textColor = [UIColor whiteColor];
    self.homeLbl.font = [UIFont systemFontOfSize:11.0];
    struct utsname sysInfo;
    uname(&sysInfo);
    NSString *machine = [NSString stringWithCString:sysInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS";
    NSString *osVer = [[UIDevice currentDevice] systemVersion] ?: @"";
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
    NSString *ver = [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"] ?: @"1.0";
    self.homeLbl.text = [NSString stringWithFormat:@"• Bundle:\n%@\n\n• Thiết bị: %@ (iOS %@)\n• Phiên bản: v%@\n• Module: %@ (0x%lx)",
                         bid, machine, osVer, ver, g_imgName, (unsigned long)g_imgBase];
    [self.homeCard addSubview:self.homeLbl];

    self.logCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.logCard.backgroundColor = cardBg;
    self.logCard.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.logCard];

    self.logHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.logHeaderLbl.text = @"ENV & INTEGRITY TELEMETRY";
    self.logHeaderLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.logHeaderLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.logCard addSubview:self.logHeaderLbl];

    self.logView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.logView.backgroundColor = [UIColor clearColor];
    self.logView.editable = NO;
    self.logView.selectable = YES;
    self.logView.textContainerInset = UIEdgeInsetsMake(0, 0, 0, 0);
    self.logView.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    self.logView.font = [UIFont monospacedSystemFontOfSize:9.0 weight:UIFontWeightRegular];
    self.logView.text = g_envSummary;
    [self.logCard addSubview:self.logView];

    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick)];
    self.link.preferredFramesPerSecond = 30;
    [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [self layoutMenu];
    self.win.hidden = NO;
}

- (void)onTick {
    CFTimeInterval now = CACurrentMediaTime();
    if ((now - self.lastUpdate) >= 2.0) {
        self.lastUpdate = now;
        IpkRefreshEnvReport();
        if (!self.panel.hidden) self.logView.text = g_envSummary;
    }
}

- (void)showHome {
    self.homeCard.hidden = NO; self.logCard.hidden = YES;
    self.homeBtn.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    self.checkTabBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
}

- (void)showCheck {
    self.homeCard.hidden = YES; self.logCard.hidden = NO;
    self.checkTabBtn.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    self.homeBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
    IpkRefreshEnvReport();
    self.logView.text = g_envSummary;
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) { [self layoutMenu]; IpkRefreshEnvReport(); self.logView.text = g_envSummary; }
}

- (void)closePanel { self.panel.hidden = YES; }

- (void)dragFab:(UIPanGestureRecognizer *)pan {
    CGRect b = [self boundsNow];
    CGPoint d = [pan translationInView:self.win];
    CGFloat nx = MIN(MAX(12.0, self.fabBtn.frame.origin.x + d.x), MAX(12.0, b.size.width - 56.0));
    CGFloat ny = MIN(MAX(42.0, self.fabBtn.frame.origin.y + d.y), MAX(42.0, b.size.height - 64.0));
    self.fabBtn.frame = CGRectMake(nx, ny, 44, 44);
    [pan setTranslation:CGPointZero inView:self.win];
    if (!self.panel.hidden) [self layoutMenu];
}
@end

// ============================================================================
// 4. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        // [BYPASS] Cài đặt bypass shield trước tiên
        InstallUrbanBypass();

        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkEnvMenuController shared] setup];
            });
        });

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkEnvMenuController shared] setup];
            });
        }];
    }
}
