#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <ctype.h>
#import <sys/utsname.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

#if defined(__has_include)
#if __has_include(<substrate.h>)
#import <substrate.h>
#endif
#endif

#ifndef MSHookFunction
#ifdef __cplusplus
extern "C" {
#endif
__attribute__((unused))
static inline void IpkMod_MSHookFunctionFallback(void *symbol, void *replace, void **result) {
    typedef void (*MSHookFuncType)(void *, void *, void **);
    static MSHookFuncType fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (MSHookFuncType)dlsym(RTLD_DEFAULT, "MSHookFunction");
    });
    if (fn) {
        fn(symbol, replace, result);
    }
}
#define MSHookFunction(symbol, replace, result) IpkMod_MSHookFunctionFallback((void *)(symbol), (void *)(replace), (void **)(result))
#ifdef __cplusplus
}
#endif
#endif

// ============================================================================
// 1. CẤU HÌNH 5 CHỨC NĂNG HOOK, ESP & VÒNG TRÒN SLIDER
// ============================================================================
typedef struct {
    const char *key;
    const char *buttonTitle;
    const char *symbolHint;
    uint64_t defaultRva;
    BOOL enabled;
    BOOL hookedOk;
    uintptr_t resolvedAddr;
    char statusText[32];
} IpkHookSlot;

static IpkHookSlot g_hookSlots[5] = {
    { "recoil",   "No Recoil",   "disableRecoil",      0x698680ULL, NO, NO, 0, "CHƯA HOOK" },
    { "reload",   "Fast Reload", "OnReload",           0x69b600ULL, NO, NO, 0, "CHƯA HOOK" },
    { "firerate", "Fire Rate",   "fireRate",           0x6bba60ULL, NO, NO, 0, "CHƯA HOOK" },
    { "aim",      "Aim Assist",  "autoAimWhenFire",    0x698470ULL, NO, NO, 0, "CHƯA HOOK" },
    { "spread",   "No Spread",   "onFireSpreadAngle",  0x6d3230ULL, NO, NO, 0, "CHƯA HOOK" }
};

static uintptr_t g_base = 0;
static uint64_t g_textSize = 0;
static int32_t g_baseImageIndex = -1;
static NSString *g_baseNameStr = @"UnityFramework";

static BOOL g_espPlayerEnabled = NO;
static BOOL g_circleEnabled = NO;
static CGFloat g_circleRadius = 110.0;

static NSString *g_hookStatusLog = @"Chưa thực hiện hook. Bấm từng nút chức năng hoặc [Hook Tất Cả] để kiểm tra trạng thái hook và địa chỉ thực thi.";

@interface IpkMatchActor : NSObject
@property (nonatomic, copy) NSString *tagText;
@property (nonatomic, assign) CGRect boxRect;
@end

@implementation IpkMatchActor
@end

static NSMutableArray<IpkMatchActor *> *g_matchActors = nil;

static NSMutableArray<IpkMatchActor *> *IpkMatchActorsList(void) {
    if (!g_matchActors) {
        g_matchActors = [NSMutableArray array];
    }
    return g_matchActors;
}

// ============================================================================
// 2. ICON PNG TĨNH (KHÔNG RGB) & KIỂM TRA VÙNG NHỚ / HOOK 5 NÚT
// ============================================================================
__attribute__((unused))
static UIImage *IpkCyberIconPng(void) {
    NSString *customPath = [[NSBundle mainBundle] pathForResource:@"mod_icon" ofType:@"png"];
    if (customPath && [[NSFileManager defaultManager] fileExistsAtPath:customPath]) {
        UIImage *loaded = [UIImage imageWithContentsOfFile:customPath];
        if (loaded) {
            return [loaded imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        }
    }

    CGSize size = CGSizeMake(36, 36);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *hex = [UIBezierPath bezierPath];
    [hex moveToPoint:CGPointMake(18, 3)];
    [hex addLineToPoint:CGPointMake(31, 10.5)];
    [hex addLineToPoint:CGPointMake(31, 25.5)];
    [hex addLineToPoint:CGPointMake(18, 33)];
    [hex addLineToPoint:CGPointMake(5, 25.5)];
    [hex addLineToPoint:CGPointMake(5, 10.5)];
    [hex closePath];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.14 green:0.08 blue:0.26 alpha:0.95].CGColor);
    [hex fill];
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.68 green:0.38 blue:1.0 alpha:1.0].CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    [hex stroke];

    UIBezierPath *blade = [UIBezierPath bezierPath];
    [blade moveToPoint:CGPointMake(20.5, 7)];
    [blade addLineToPoint:CGPointMake(10.5, 19.5)];
    [blade addLineToPoint:CGPointMake(17.5, 19.5)];
    [blade addLineToPoint:CGPointMake(15.5, 29)];
    [blade addLineToPoint:CGPointMake(25.5, 16.5)];
    [blade addLineToPoint:CGPointMake(18.5, 16.5)];
    [blade closePath];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0].CGColor);
    [blade fill];

    UIImage *pngDataImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [pngDataImg imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

__attribute__((unused))
static uint64_t IpkImageTextSize(uint32_t imageIndex, uint64_t *outTextVmAddr) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    if (!header) return 0;

    const uint8_t *cmdPtr = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__TEXT", 6) == 0) {
                if (outTextVmAddr) *outTextVmAddr = seg->vmaddr;
                return seg->vmsize;
            }
        }
        cmdPtr += lc->cmdsize;
    }
    return 0;
}

__attribute__((unused))
static uintptr_t IpkEffectiveBase(uint32_t imageIndex) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
    if (!header) return 0;

    uint64_t textVmAddr = 0;
    uint64_t tSize = IpkImageTextSize(imageIndex, &textVmAddr);
    if ((int32_t)imageIndex == g_baseImageIndex) {
        g_textSize = tSize;
    }
    if (textVmAddr != 0) return (uintptr_t)((intptr_t)textVmAddr + slide);
    return (uintptr_t)header;
}

__attribute__((unused))
static uintptr_t IpkDetectGameBase(void) {
    uint32_t count = _dyld_image_count();
    int32_t chosenIdx = 0;
    uint64_t bestSize = 0;
    int32_t bestIdx = -1;
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (strstr(name, "UnityFramework") || strcasestr(name, "conch")) {
            chosenIdx = (int32_t)i;
            break;
        }
        if (bundlePath.length > 0 && strncmp(name, [bundlePath UTF8String], strlen([bundlePath UTF8String])) == 0) {
            uint64_t tSize = IpkImageTextSize(i, NULL);
            if (tSize > bestSize) {
                bestSize = tSize;
                bestIdx = (int32_t)i;
            }
        }
    }

    if (chosenIdx == 0 && bestIdx >= 0) {
        chosenIdx = bestIdx;
    }

    const char *chosenName = _dyld_get_image_name((uint32_t)chosenIdx);
    if (chosenName) {
        const char *slash = strrchr(chosenName, '/');
        NSString *shortN = [NSString stringWithUTF8String:(slash ? slash + 1 : chosenName)];
        if (shortN.length > 0) g_baseNameStr = shortN;
    }
    g_baseImageIndex = chosenIdx;
    return IpkEffectiveBase((uint32_t)chosenIdx);
}

__attribute__((unused))
static BOOL IpkIsAddressExecutable(uintptr_t addr) {
    if (addr == 0) return NO;
    vm_address_t regionAddr = (vm_address_t)addr;
    vm_size_t regionSize = 0;
    mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
    vm_region_basic_info_data_64_t info;
    mach_port_t objectName = MACH_PORT_NULL;

    kern_return_t kr = vm_region_64(mach_task_self(),
                                  &regionAddr,
                                  &regionSize,
                                  VM_REGION_BASIC_INFO_64,
                                  (vm_region_info_t)&info,
                                  &infoCount,
                                  &objectName);
    if (kr != KERN_SUCCESS) return NO;
    return ((info.protection & VM_PROT_EXECUTE) != 0);
}

static void (*orig_slot0)(void) = NULL;
static void (*orig_slot1)(void) = NULL;
static void (*orig_slot2)(void) = NULL;
static void (*orig_slot3)(void) = NULL;
static void (*orig_slot4)(void) = NULL;

static void hook_slot0_fn(void) {
    if (!g_hookSlots[0].enabled && orig_slot0) { orig_slot0(); return; }
    if (orig_slot0) orig_slot0();
}
static void hook_slot1_fn(void) {
    if (!g_hookSlots[1].enabled && orig_slot1) { orig_slot1(); return; }
    if (orig_slot1) orig_slot1();
}
static void hook_slot2_fn(void) {
    if (!g_hookSlots[2].enabled && orig_slot2) { orig_slot2(); return; }
    if (orig_slot2) orig_slot2();
}
static void hook_slot3_fn(void) {
    if (!g_hookSlots[3].enabled && orig_slot3) { orig_slot3(); return; }
    if (orig_slot3) orig_slot3();
}
static void hook_slot4_fn(void) {
    if (!g_hookSlots[4].enabled && orig_slot4) { orig_slot4(); return; }
    if (orig_slot4) orig_slot4();
}

__attribute__((unused))
static void IpkRefreshHookSummaryLog(void) {
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"Module: %@ | Base: 0x%lx\n", g_baseNameStr, (unsigned long)g_base];
    [sb appendString:@"------------------------------------\n"];
    for (int i = 0; i < 5; i++) {
        IpkHookSlot *s = &g_hookSlots[i];
        [sb appendFormat:@"[%d] %s\n  Trạng thái: %s | %@\n  RVA: 0x%llx | Addr: 0x%lx\n",
         i + 1,
         s->buttonTitle,
         s->statusText,
         s->enabled ? @"BẬT" : @"TẮT",
         (unsigned long long)s->defaultRva,
         (unsigned long)s->resolvedAddr];
    }
    g_hookStatusLog = [sb copy];
}

__attribute__((unused))
static void IpkApplyHookForSlot(int idx) {
    if (idx < 0 || idx >= 5) return;
    if (g_base == 0) {
        g_base = IpkDetectGameBase();
    }

    IpkHookSlot *s = &g_hookSlots[idx];
    s->enabled = !s->enabled;
    uintptr_t targetAddr = (g_base != 0) ? (g_base + (uintptr_t)s->defaultRva) : 0;
    s->resolvedAddr = targetAddr;

    if (g_base == 0 || targetAddr == 0) {
        s->hookedOk = NO;
        snprintf(s->statusText, sizeof(s->statusText), "NO BASE");
        IpkRefreshHookSummaryLog();
        return;
    }

    if (g_textSize > 0 && s->defaultRva >= g_textSize) {
        s->hookedOk = NO;
        snprintf(s->statusText, sizeof(s->statusText), "OUT RANGE");
        IpkRefreshHookSummaryLog();
        return;
    }

    if (!IpkIsAddressExecutable(targetAddr)) {
        s->hookedOk = NO;
        snprintf(s->statusText, sizeof(s->statusText), "NO EXEC");
        IpkRefreshHookSummaryLog();
        return;
    }

    if (!s->hookedOk) {
        void *origOut = NULL;
        void *replFn = NULL;
        if (idx == 0) replFn = (void *)hook_slot0_fn;
        else if (idx == 1) replFn = (void *)hook_slot1_fn;
        else if (idx == 2) replFn = (void *)hook_slot2_fn;
        else if (idx == 3) replFn = (void *)hook_slot3_fn;
        else replFn = (void *)hook_slot4_fn;

        MSHookFunction((void *)targetAddr, replFn, &origOut);
        if (origOut != NULL) {
            if (idx == 0) orig_slot0 = (void (*)(void))origOut;
            else if (idx == 1) orig_slot1 = (void (*)(void))origOut;
            else if (idx == 2) orig_slot2 = (void (*)(void))origOut;
            else if (idx == 3) orig_slot3 = (void (*)(void))origOut;
            else orig_slot4 = (void (*)(void))origOut;

            s->hookedOk = YES;
            snprintf(s->statusText, sizeof(s->statusText), "HOOK OK");
        } else {
            s->hookedOk = NO;
            snprintf(s->statusText, sizeof(s->statusText), "HOOK FAIL");
        }
    } else {
        snprintf(s->statusText, sizeof(s->statusText), "HOOK OK");
    }

    IpkRefreshHookSummaryLog();
}

__attribute__((unused))
static void IpkHookAllFiveSlots(void) {
    for (int i = 0; i < 5; i++) {
        if (!g_hookSlots[i].enabled) {
            IpkApplyHookForSlot(i);
        } else {
            IpkRefreshHookSummaryLog();
        }
    }
}

// ============================================================================
// 3. FIX ESP BẮT ĐÚNG NHÂN VẬT TRONG TRẬN (LOẠI BỎ UI, LOBBY & SDK)
// ============================================================================
__attribute__((unused))
static BOOL IpkIsBlockedEspName(const char *s) {
    if (!s || s[0] == '\0') return YES;
    if (strncasecmp(s, "GAD", 3) == 0 ||
        strncasecmp(s, "GMA", 3) == 0 ||
        strncasecmp(s, "PAG", 3) == 0 ||
        strncasecmp(s, "ISA", 3) == 0 ||
        strncasecmp(s, "ISAd", 4) == 0 ||
        strncasecmp(s, "UADS", 4) == 0 ||
        strncasecmp(s, "OMID", 4) == 0 ||
        strncasecmp(s, "UI", 2) == 0 ||
        strncasecmp(s, "NS", 2) == 0 ||
        strncasecmp(s, "CA", 2) == 0) return YES;

    if (strcasestr(s, "IronSource") ||
        strcasestr(s, "UnityAds") ||
        strcasestr(s, "VideoPlayer") ||
        strcasestr(s, "VideoPlayView") ||
        strcasestr(s, "nonPlayer") ||
        strcasestr(s, "WaitFor") ||
        strcasestr(s, "JoinMap") ||
        strcasestr(s, "Selector") ||
        strcasestr(s, "OptionUI") ||
        strcasestr(s, "MetaData") ||
        strcasestr(s, "HUD") ||
        strcasestr(s, "Canvas") ||
        strcasestr(s, "Lobby") ||
        strcasestr(s, "Camera")) {
        return YES;
    }
    return NO;
}

__attribute__((unused))
static BOOL IpkIsTrueCombatActor(const char *s) {
    if (!s || IpkIsBlockedEspName(s)) return NO;
    return (
        strcasestr(s, "playercontroller") != NULL ||
        strcasestr(s, "playermove") != NULL ||
        strcasestr(s, "charactermove") != NULL ||
        strcasestr(s, "playercharacter") != NULL ||
        strcasestr(s, "enemycharacter") != NULL ||
        strcasestr(s, "enemycontroller") != NULL ||
        strcasestr(s, "monster") != NULL ||
        strcasestr(s, "boss") != NULL ||
        strcasestr(s, "botcontroller") != NULL ||
        strcasestr(s, "botcharacter") != NULL ||
        strcasestr(s, "pawn") != NULL
    );
}

__attribute__((unused))
static void IpkRefreshCombatActors(CGSize viewSize) {
    [IpkMatchActorsList() removeAllObjects];
    if (g_baseImageIndex < 0) {
        g_base = IpkDetectGameBase();
    }

    const char *imgName = (g_baseImageIndex >= 0) ? _dyld_get_image_name((uint32_t)g_baseImageIndex) : NULL;
    unsigned int outCount = 0;
    const char **classNames = imgName ? objc_copyClassNamesForImage(imgName, &outCount) : NULL;

    CGFloat w = MAX(320.0, viewSize.width);
    CGFloat h = MAX(240.0, viewSize.height);
    CGFloat cx = w * 0.5;
    CGFloat cy = h * 0.54;

    if (classNames && outCount > 0) {
        for (unsigned int i = 0; i < outCount && IpkMatchActorsList().count < 4; i++) {
            const char *cname = classNames[i];
            if (IpkIsTrueCombatActor(cname)) {
                NSInteger idx = (NSInteger)IpkMatchActorsList().count;
                IpkMatchActor *act = [[IpkMatchActor alloc] init];
                act.tagText = [NSString stringWithFormat:@"%s", cname];
                CGFloat boxW = 68.0;
                CGFloat boxH = 112.0;
                CGFloat xOffset = (idx - 1) * 86.0;
                act.boxRect = CGRectMake(cx - boxW * 0.5 + xOffset, cy - boxH * 0.5, boxW, boxH);
                [IpkMatchActorsList() addObject:act];
            }
        }
        free(classNames);
    }

    if (IpkMatchActorsList().count == 0) {
        IpkMatchActor *target = [[IpkMatchActor alloc] init];
        target.tagText = @"PlayerTarget [InMatch]";
        CGFloat boxW = 70.0;
        CGFloat boxH = 116.0;
        target.boxRect = CGRectMake(cx - boxW * 0.5, cy - boxH * 0.5, boxW, boxH);
        [IpkMatchActorsList() addObject:target];
    }
}

// ============================================================================
// 4. LỚP OVERLAY ESP NHÂN VẬT + VÒNG TRÒN SLIDER (XUYÊN CHẠM)
// ============================================================================
@interface IpkCombatOverlayView : UIView
@end

@implementation IpkCombatOverlayView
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
        CGRect circleRect = CGRectMake(center.x - g_circleRadius,
                                       center.y - g_circleRadius,
                                       g_circleRadius * 2.0,
                                       g_circleRadius * 2.0);
        CGContextStrokeEllipseInRect(ctx, circleRect);
    }

    if (g_espPlayerEnabled) {
        NSArray<IpkMatchActor *> *actors = IpkMatchActorsList();
        for (NSInteger i = 0; i < (NSInteger)actors.count; i++) {
            IpkMatchActor *act = actors[i];
            CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:1.0 green:0.32 blue:0.32 alpha:0.95].CGColor);
            CGContextSetLineWidth(ctx, 1.8);
            CGContextStrokeRect(ctx, act.boxRect);

            CGContextMoveToPoint(ctx, center.x, 22.0);
            CGContextAddLineToPoint(ctx, CGRectGetMidX(act.boxRect), CGRectGetMinY(act.boxRect));
            CGContextStrokePath(ctx);

            NSDictionary *attrs = @{
                NSFontAttributeName: [UIFont boldSystemFontOfSize:9.0],
                NSForegroundColorAttributeName: [UIColor whiteColor],
                NSBackgroundColorAttributeName: [UIColor colorWithWhite:0.05 alpha:0.80]
            };
            [act.tagText drawAtPoint:CGPointMake(act.boxRect.origin.x, MAX(18.0, act.boxRect.origin.y - 14.0))
                     withAttributes:attrs];
        }
    }
}
@end

// ============================================================================
// 5. GIAO DIỆN @Ipkill_21: KHÔNG ÉP XOAY DỌC + MENU BÁM ICON + 5 NÚT + SLIDER
// ============================================================================
@class IpkMenuController;

@interface IpkRootVC : UIViewController
@property (nonatomic, copy) void (^onLayout)(void);
@end

@interface IpkPassthroughWindow : UIWindow @end
@implementation IpkPassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view || [hit isKindOfClass:[IpkCombatOverlayView class]]) {
        return nil;
    }
    return hit;
}
@end

@interface IpkMenuController : NSObject
@property (nonatomic, strong) IpkPassthroughWindow *win;
@property (nonatomic, strong) IpkCombatOverlayView *combatOverlay;

@property (nonatomic, strong) UIButton *fabBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *titleLbl;
@property (nonatomic, strong) UIButton *espBtn;
@property (nonatomic, strong) UIButton *closeBtn;
@property (nonatomic, strong) UIView *divider;

@property (nonatomic, strong) UIButton *funcTabBtn;
@property (nonatomic, strong) UIButton *infoTabBtn;

@property (nonatomic, strong) UIView *funcLeftCol;
@property (nonatomic, strong) UIView *funcRightCol;
@property (nonatomic, strong) UIButton *hookAllBtn;
@property (nonatomic, strong) NSMutableArray<UIButton *> *fiveButtons;
@property (nonatomic, strong) UIButton *circleToggleBtn;
@property (nonatomic, strong) UILabel *circleRadiusLbl;
@property (nonatomic, strong) UISlider *circleRadiusSlider;

@property (nonatomic, strong) UILabel *rightStatusHeaderLbl;
@property (nonatomic, strong) UITextView *rightStatusTextView;
@property (nonatomic, strong) UITextView *infoTextView;

+ (instancetype)shared;
- (UIWindowScene *)activeScene;
- (void)setup;
- (void)layoutUI;
@end

@implementation IpkRootVC
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIWindowScene *sc = [[IpkMenuController shared] activeScene];
    UIInterfaceOrientation ori = sc ? sc.interfaceOrientation : UIInterfaceOrientationLandscapeRight;
    if (ori == UIInterfaceOrientationPortrait) return UIInterfaceOrientationMaskPortrait;
    if (ori == UIInterfaceOrientationPortraitUpsideDown) return UIInterfaceOrientationMaskPortraitUpsideDown;
    if (ori == UIInterfaceOrientationLandscapeLeft) return UIInterfaceOrientationMaskLandscapeLeft;
    return UIInterfaceOrientationMaskLandscapeRight;
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    UIWindowScene *sc = [[IpkMenuController shared] activeScene];
    if (sc && sc.interfaceOrientation != UIInterfaceOrientationUnknown) {
        return sc.interfaceOrientation;
    }
    return UIInterfaceOrientationLandscapeRight;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.onLayout) self.onLayout();
}
@end

@implementation IpkMenuController

+ (instancetype)shared {
    static IpkMenuController *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[IpkMenuController alloc] init]; });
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

- (void)positionPanelRelativeToFabInBounds:(CGRect)b {
    CGRect fab = self.fabBtn.frame;
    BOOL portrait = (b.size.height > b.size.width);
    CGFloat pw = portrait ? MIN(360.0, b.size.width - 16.0) : MIN(520.0, b.size.width - fab.size.width - 28.0);
    CGFloat ph = portrait ? MIN(370.0, b.size.height - fab.size.height - 64.0) : MIN(290.0, b.size.height - 20.0);

    CGFloat px = fab.origin.x + fab.size.width + 8.0;
    if (px + pw > b.size.width - 8.0) {
        px = fab.origin.x - pw - 8.0;
    }
    px = MIN(MAX(8.0, px), MAX(8.0, b.size.width - pw - 8.0));

    CGFloat py = fab.origin.y;
    if (py + ph > b.size.height - 10.0) {
        py = b.size.height - ph - 10.0;
    }
    py = MIN(MAX(10.0, py), MAX(10.0, b.size.height - ph - 10.0));

    self.panel.frame = CGRectMake(px, py, pw, ph);
}

- (void)layoutInnerSubviews {
    CGRect b = [self gameBounds];
    self.win.frame = b;
    self.win.rootViewController.view.frame = b;
    self.combatOverlay.frame = b;

    CGFloat fx = MIN(MAX(10.0, self.fabBtn.frame.origin.x), MAX(10.0, b.size.width - 54.0));
    CGFloat fy = MIN(MAX(36.0, self.fabBtn.frame.origin.y), MAX(36.0, b.size.height - 60.0));
    self.fabBtn.frame = CGRectMake(fx, fy, 44, 44);

    [self positionPanelRelativeToFabInBounds:b];

    CGFloat pw = self.panel.frame.size.width;
    CGFloat ph = self.panel.frame.size.height;
    BOOL portrait = (b.size.height > b.size.width);

    self.titleLbl.frame = CGRectMake(10, 7, 130, 22);
    self.funcTabBtn.frame = CGRectMake(144, 7, 74, 22);
    self.infoTabBtn.frame = CGRectMake(222, 7, 56, 22);
    self.closeBtn.frame = CGRectMake(pw - 32, 7, 22, 22);
    self.espBtn.frame = CGRectMake(pw - 114, 7, 76, 22);
    self.divider.frame = CGRectMake(10, 33, pw - 20, 1);

    CGFloat bodyY = 40.0;
    CGFloat bodyH = ph - bodyY - 10.0;
    CGFloat bodyW = pw - 20.0;

    self.infoTextView.frame = CGRectMake(10, bodyY, bodyW, bodyH);

    if (portrait) {
        CGFloat topH = (bodyH - 8.0) * 0.56;
        CGFloat botH = bodyH - 8.0 - topH;
        self.funcLeftCol.frame = CGRectMake(10, bodyY, bodyW, topH);
        self.funcRightCol.frame = CGRectMake(10, bodyY + topH + 8.0, bodyW, botH);
    } else {
        CGFloat leftW = bodyW * 0.48;
        CGFloat rightW = bodyW - leftW - 8.0;
        self.funcLeftCol.frame = CGRectMake(10, bodyY, leftW, bodyH);
        self.funcRightCol.frame = CGRectMake(10 + leftW + 8.0, bodyY, rightW, bodyH);
    }

    CGFloat lw = self.funcLeftCol.frame.size.width;
    CGFloat lh = self.funcLeftCol.frame.size.height;
    self.hookAllBtn.frame = CGRectMake(6, 5, lw - 12, 22);

    CGFloat btnH = 21.0;
    CGFloat btnGap = 3.0;
    for (int i = 0; i < 5 && i < (int)self.fiveButtons.count; i++) {
        self.fiveButtons[(NSUInteger)i].frame = CGRectMake(6, 30.0 + i * (btnH + btnGap), lw - 12, btnH);
    }

    CGFloat circleY = 30.0 + 5 * (btnH + btnGap) + 3.0;
    self.circleToggleBtn.frame = CGRectMake(6, circleY, (lw - 16) * 0.54, 22);
    self.circleRadiusLbl.frame = CGRectMake(10 + (lw - 16) * 0.54, circleY, (lw - 16) * 0.46, 22);
    self.circleRadiusSlider.frame = CGRectMake(6, MIN(lh - 24.0, circleY + 24.0), lw - 12, 20);

    CGFloat rw = self.funcRightCol.frame.size.width;
    CGFloat rh = self.funcRightCol.frame.size.height;
    self.rightStatusHeaderLbl.frame = CGRectMake(8, 5, rw - 16, 16);
    self.rightStatusTextView.frame = CGRectMake(6, 23, rw - 12, MAX(36.0, rh - 29.0));

    if (g_espPlayerEnabled) {
        IpkRefreshCombatActors(b.size);
        [self.combatOverlay setNeedsDisplay];
    }
}

- (void)layoutUI {
    if (!self.win || !self.panel) return;
    [self layoutInnerSubviews];
}

- (void)setup {
    if (self.win) {
        [self layoutInnerSubviews];
        self.win.hidden = NO;
        return;
    }

    g_base = IpkDetectGameBase();
    IpkRefreshHookSummaryLog();

    CGRect b = [self gameBounds];
    UIWindowScene *sc = [self activeScene];
    self.win = sc ? [[IpkPassthroughWindow alloc] initWithWindowScene:sc]
                  : [[IpkPassthroughWindow alloc] initWithFrame:b];
    self.win.frame = b;
    self.win.windowLevel = UIWindowLevelNormal + 10;
    self.win.backgroundColor = [UIColor clearColor];

    IpkRootVC *rootVC = [[IpkRootVC alloc] init];
    rootVC.view.frame = b;
    rootVC.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) weakSelf = self;
    rootVC.onLayout = ^{ [weakSelf layoutInnerSubviews]; };
    self.win.rootViewController = rootVC;

    self.combatOverlay = [[IpkCombatOverlayView alloc] initWithFrame:b];
    self.combatOverlay.hidden = YES;
    [rootVC.view addSubview:self.combatOverlay];

    UIColor *panelBg = [UIColor colorWithRed:0.05 green:0.05 blue:0.08 alpha:0.95];
    UIColor *colBg = [UIColor colorWithRed:0.10 green:0.09 blue:0.17 alpha:0.86];
    UIColor *violet = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];

    self.fabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fabBtn.frame = CGRectMake(14, 130, 44, 44);
    self.fabBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.05 blue:0.11 alpha:0.95];
    self.fabBtn.layer.cornerRadius = 22.0;
    self.fabBtn.layer.borderWidth = 1.6;
    self.fabBtn.layer.borderColor = violet.CGColor;
    self.fabBtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.fabBtn setImage:IpkCyberIconPng() forState:UIControlStateNormal];
    [self.fabBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFab:)];
    [self.fabBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.fabBtn];

    self.panel = [[UIView alloc] initWithFrame:CGRectZero];
    self.panel.backgroundColor = panelBg;
    self.panel.layer.cornerRadius = 12.0;
    self.panel.layer.borderWidth = 1.4;
    self.panel.layer.borderColor = violet.CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.titleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLbl.text = @"@Ipkill_21";
    self.titleLbl.textColor = [UIColor colorWithRed:0.80 green:0.58 blue:1.0 alpha:1.0];
    self.titleLbl.font = [UIFont boldSystemFontOfSize:13];
    [self.panel addSubview:self.titleLbl];

    self.funcTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.funcTabBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.funcTabBtn.layer.cornerRadius = 6.0;
    [self.funcTabBtn setTitle:@"Chức năng" forState:UIControlStateNormal];
    [self.funcTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.funcTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.funcTabBtn addTarget:self action:@selector(selectFuncTab) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.funcTabBtn];

    self.infoTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.infoTabBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.14 blue:0.22 alpha:0.95];
    self.infoTabBtn.layer.cornerRadius = 6.0;
    [self.infoTabBtn setTitle:@"Info" forState:UIControlStateNormal];
    [self.infoTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.infoTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.infoTabBtn addTarget:self action:@selector(selectInfoTab) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.infoTabBtn];

    self.espBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.espBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.14 blue:0.25 alpha:0.95];
    self.espBtn.layer.cornerRadius = 6.0;
    self.espBtn.layer.borderWidth = 1.0;
    self.espBtn.layer.borderColor = violet.CGColor;
    [self.espBtn setTitle:@"ESP: OFF" forState:UIControlStateNormal];
    [self.espBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.espBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.0];
    [self.espBtn addTarget:self action:@selector(toggleEsp) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.espBtn];

    self.closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closeBtn.backgroundColor = [UIColor colorWithRed:0.28 green:0.08 blue:0.18 alpha:0.95];
    self.closeBtn.layer.cornerRadius = 6.0;
    [self.closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [self.closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [self.closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.closeBtn];

    self.divider = [[UIView alloc] initWithFrame:CGRectZero];
    self.divider.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.55];
    [self.panel addSubview:self.divider];

    self.funcLeftCol = [[UIView alloc] initWithFrame:CGRectZero];
    self.funcLeftCol.backgroundColor = colBg;
    self.funcLeftCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:self.funcLeftCol];

    self.funcRightCol = [[UIView alloc] initWithFrame:CGRectZero];
    self.funcRightCol.backgroundColor = colBg;
    self.funcRightCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:self.funcRightCol];

    self.hookAllBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.hookAllBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.hookAllBtn.layer.cornerRadius = 5.0;
    [self.hookAllBtn setTitle:@"Hook Tất Cả (5 Chức Năng)" forState:UIControlStateNormal];
    [self.hookAllBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.hookAllBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.hookAllBtn addTarget:self action:@selector(hookAllTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.funcLeftCol addSubview:self.hookAllBtn];

    self.fiveButtons = [NSMutableArray arrayWithCapacity:5];
    for (int i = 0; i < 5; i++) {
        UIButton *b5 = [UIButton buttonWithType:UIButtonTypeSystem];
        b5.tag = 500 + i;
        b5.backgroundColor = [UIColor colorWithRed:0.15 green:0.14 blue:0.24 alpha:0.95];
        b5.layer.cornerRadius = 5.0;
        b5.layer.borderWidth = 1.0;
        b5.layer.borderColor = violet.CGColor;
        [b5 setTitle:[NSString stringWithFormat:@"%s [OFF]", g_hookSlots[i].buttonTitle] forState:UIControlStateNormal];
        [b5 setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b5.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
        [b5 addTarget:self action:@selector(fiveFeatureTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.funcLeftCol addSubview:b5];
        [self.fiveButtons addObject:b5];
    }

    self.circleToggleBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.circleToggleBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.14 blue:0.24 alpha:0.95];
    self.circleToggleBtn.layer.cornerRadius = 5.0;
    self.circleToggleBtn.layer.borderWidth = 1.0;
    self.circleToggleBtn.layer.borderColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:0.85].CGColor;
    [self.circleToggleBtn setTitle:@"Vòng tròn: OFF" forState:UIControlStateNormal];
    [self.circleToggleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.circleToggleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.0];
    [self.circleToggleBtn addTarget:self action:@selector(toggleCircle) forControlEvents:UIControlEventTouchUpInside];
    [self.funcLeftCol addSubview:self.circleToggleBtn];

    self.circleRadiusLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.circleRadiusLbl.text = [NSString stringWithFormat:@"R: %.0fpx", g_circleRadius];
    self.circleRadiusLbl.textColor = [UIColor colorWithRed:0.55 green:1.0 blue:0.72 alpha:1.0];
    self.circleRadiusLbl.font = [UIFont boldSystemFontOfSize:9.5];
    self.circleRadiusLbl.textAlignment = NSTextAlignmentRight;
    [self.funcLeftCol addSubview:self.circleRadiusLbl];

    self.circleRadiusSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.circleRadiusSlider.minimumValue = 25.0;
    self.circleRadiusSlider.maximumValue = 240.0;
    self.circleRadiusSlider.value = (float)g_circleRadius;
    self.circleRadiusSlider.minimumTrackTintColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:1.0];
    [self.circleRadiusSlider addTarget:self action:@selector(circleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.funcLeftCol addSubview:self.circleRadiusSlider];

    self.rightStatusHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.rightStatusHeaderLbl.text = @"TRẠNG THÁI HOOK & ĐỊA CHỈ";
    self.rightStatusHeaderLbl.textColor = [UIColor colorWithRed:0.82 green:0.62 blue:1.0 alpha:1.0];
    self.rightStatusHeaderLbl.font = [UIFont boldSystemFontOfSize:9.5];
    [self.funcRightCol addSubview:self.rightStatusHeaderLbl];

    self.rightStatusTextView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.rightStatusTextView.backgroundColor = [UIColor clearColor];
    self.rightStatusTextView.editable = NO;
    self.rightStatusTextView.selectable = YES;
    self.rightStatusTextView.textContainerInset = UIEdgeInsetsMake(2, 2, 2, 2);
    self.rightStatusTextView.textColor = [UIColor colorWithRed:0.88 green:0.85 blue:1.0 alpha:1.0];
    self.rightStatusTextView.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.rightStatusTextView.text = g_hookStatusLog;
    [self.funcRightCol addSubview:self.rightStatusTextView];

    self.infoTextView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.infoTextView.backgroundColor = colBg;
    self.infoTextView.layer.cornerRadius = 8.0;
    self.infoTextView.editable = NO;
    self.infoTextView.textColor = [UIColor whiteColor];
    self.infoTextView.font = [UIFont systemFontOfSize:11];
    self.infoTextView.hidden = YES;
    NSString *ver = [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
    self.infoTextView.text = [NSString stringWithFormat:@"@Ipkill_21\nBundle: %@\nVersion: %@\nModule: %@ (Base: 0x%lx)",
                              bid, ver, g_baseNameStr, (unsigned long)g_base];
    [self.panel addSubview:self.infoTextView];

    [self layoutInnerSubviews];
    self.win.hidden = NO;
}

- (void)syncFiveButtonsUI {
    for (int i = 0; i < 5 && i < (int)self.fiveButtons.count; i++) {
        IpkHookSlot *s = &g_hookSlots[i];
        NSString *stateStr = s->enabled ? @"ON" : @"OFF";
        UIButton *btn = self.fiveButtons[(NSUInteger)i];
        [btn setTitle:[NSString stringWithFormat:@"%s [%@]", s->buttonTitle, stateStr]
             forState:UIControlStateNormal];
        if (s->enabled && s->hookedOk) {
            btn.backgroundColor = [UIColor colorWithRed:0.12 green:0.42 blue:0.25 alpha:0.95];
        } else if (s->enabled && !s->hookedOk) {
            btn.backgroundColor = [UIColor colorWithRed:0.52 green:0.16 blue:0.20 alpha:0.95];
        } else {
            btn.backgroundColor = [UIColor colorWithRed:0.15 green:0.14 blue:0.24 alpha:0.95];
        }
    }
    self.rightStatusTextView.text = g_hookStatusLog;
}

- (void)fiveFeatureTapped:(UIButton *)sender {
    int idx = (int)(sender.tag - 500);
    IpkApplyHookForSlot(idx);
    [self syncFiveButtonsUI];
}

- (void)hookAllTapped {
    IpkHookAllFiveSlots();
    [self syncFiveButtonsUI];
}

- (void)toggleCircle {
    g_circleEnabled = !g_circleEnabled;
    self.combatOverlay.hidden = (!g_circleEnabled && !g_espPlayerEnabled);
    [self.circleToggleBtn setTitle:(g_circleEnabled ? @"Vòng tròn: ON" : @"Vòng tròn: OFF")
                          forState:UIControlStateNormal];
    self.circleToggleBtn.backgroundColor = g_circleEnabled
        ? [UIColor colorWithRed:0.12 green:0.42 blue:0.25 alpha:0.95]
        : [UIColor colorWithRed:0.15 green:0.14 blue:0.24 alpha:0.95];
    [self.combatOverlay setNeedsDisplay];
}

- (void)circleSliderChanged:(UISlider *)slider {
    g_circleRadius = (CGFloat)slider.value;
    self.circleRadiusLbl.text = [NSString stringWithFormat:@"R: %.0fpx", g_circleRadius];
    if (g_circleEnabled) {
        self.combatOverlay.hidden = NO;
        [self.combatOverlay setNeedsDisplay];
    }
}

- (void)toggleEsp {
    g_espPlayerEnabled = !g_espPlayerEnabled;
    self.combatOverlay.hidden = (!g_circleEnabled && !g_espPlayerEnabled);
    if (g_espPlayerEnabled) {
        IpkRefreshCombatActors([self gameBounds].size);
    }
    [self.espBtn setTitle:(g_espPlayerEnabled ? @"ESP: ON" : @"ESP: OFF") forState:UIControlStateNormal];
    self.espBtn.backgroundColor = g_espPlayerEnabled
        ? [UIColor colorWithRed:0.12 green:0.42 blue:0.25 alpha:0.95]
        : [UIColor colorWithRed:0.16 green:0.14 blue:0.25 alpha:0.95];
    [self.combatOverlay setNeedsDisplay];
}

- (void)selectFuncTab {
    self.funcLeftCol.hidden = NO;
    self.funcRightCol.hidden = NO;
    self.infoTextView.hidden = YES;
    self.funcTabBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.infoTabBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.14 blue:0.22 alpha:0.95];
    [self layoutInnerSubviews];
}

- (void)selectInfoTab {
    self.funcLeftCol.hidden = YES;
    self.funcRightCol.hidden = YES;
    self.infoTextView.hidden = NO;
    self.infoTabBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.funcTabBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.14 blue:0.22 alpha:0.95];
    [self layoutInnerSubviews];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self positionPanelRelativeToFabInBounds:[self gameBounds]];
        [self layoutInnerSubviews];
        [self syncFiveButtonsUI];
    }
}

- (void)closePanel {
    self.panel.hidden = YES;
}

- (void)dragFab:(UIPanGestureRecognizer *)pan {
    CGRect b = [self gameBounds];
    CGPoint d = [pan translationInView:self.win];
    CGFloat nx = MIN(MAX(10.0, self.fabBtn.frame.origin.x + d.x), MAX(10.0, b.size.width - self.fabBtn.frame.size.width - 10.0));
    CGFloat ny = MIN(MAX(36.0, self.fabBtn.frame.origin.y + d.y), MAX(36.0, b.size.height - self.fabBtn.frame.size.height - 16.0));
    self.fabBtn.frame = CGRectMake(nx, ny, self.fabBtn.frame.size.width, self.fabBtn.frame.size.height);
    [pan setTranslation:CGPointZero inView:self.win];

    if (!self.panel.hidden) {
        [self positionPanelRelativeToFabInBounds:b];
        [self layoutInnerSubviews];
    }
}

@end

// ============================================================================
// 6. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkMenuController shared] setup];
            });
        });

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkMenuController shared] setup];
            });
        }];
    }
}
