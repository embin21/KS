
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <string.h>
#import <stdint.h>

// ==========================================
// 1. TRẠNG THÁI SCAN & DEBUG
// ==========================================
static BOOL g_AutoScan = YES;
static int g_autoRefreshCount = 0;
static uint32_t g_dyldImageCount = 0;
static NSString *g_mainImageName = @"Main: --";
static NSString *g_scannedClassesSummary = @"Scan: Chua quet";
static NSString *g_autoStatusSummary = @"Auto: San sang";

// ==========================================
// 2. IL2CPP RUNTIME RESOLVER & SCANNER
// ==========================================
typedef void Il2CppDomain;
typedef void Il2CppAssembly;
typedef void Il2CppImage;
typedef void Il2CppClass;
typedef void Il2CppType;
typedef void Il2CppObject;
typedef void Il2CppArray;
typedef void MethodInfo;

typedef Il2CppDomain* (*fn_il2cpp_domain_get)(void);
typedef const Il2CppAssembly** (*fn_il2cpp_domain_get_assemblies)(const Il2CppDomain* domain, size_t* size);
typedef const Il2CppImage* (*fn_il2cpp_assembly_get_image)(const Il2CppAssembly* assembly);
typedef const char* (*fn_il2cpp_image_get_name)(const Il2CppImage* image);
typedef size_t (*fn_il2cpp_image_get_class_count)(const Il2CppImage* image);
typedef Il2CppClass* (*fn_il2cpp_image_get_class)(const Il2CppImage* image, size_t index);
typedef Il2CppClass* (*fn_il2cpp_class_from_name)(const Il2CppImage* image, const char* namespaze, const char* name);
typedef const char* (*fn_il2cpp_class_get_name)(Il2CppClass* klass);
typedef const Il2CppType* (*fn_il2cpp_class_get_type)(Il2CppClass* klass);
typedef Il2CppObject* (*fn_il2cpp_type_get_object)(const Il2CppType* type);
typedef const MethodInfo* (*fn_il2cpp_class_get_method_from_name)(Il2CppClass* klass, const char* name, int argsCount);
typedef Il2CppObject* (*fn_il2cpp_runtime_invoke)(const MethodInfo* method, void* obj, void** params, Il2CppObject** exc);
typedef uint32_t (*fn_il2cpp_array_length)(Il2CppArray* array);

static BOOL g_il2cppApiReady = NO;
static fn_il2cpp_domain_get p_domain_get = NULL;
static fn_il2cpp_domain_get_assemblies p_domain_get_assemblies = NULL;
static fn_il2cpp_assembly_get_image p_assembly_get_image = NULL;
static fn_il2cpp_image_get_name p_image_get_name = NULL;
static fn_il2cpp_image_get_class_count p_image_get_class_count = NULL;
static fn_il2cpp_image_get_class p_image_get_class = NULL;
static fn_il2cpp_class_from_name p_class_from_name = NULL;
static fn_il2cpp_class_get_name p_class_get_name = NULL;
static fn_il2cpp_class_get_type p_class_get_type = NULL;
static fn_il2cpp_type_get_object p_type_get_object = NULL;
static fn_il2cpp_class_get_method_from_name p_class_get_method_from_name = NULL;
static fn_il2cpp_runtime_invoke p_runtime_invoke = NULL;
static fn_il2cpp_array_length p_array_length = NULL;

static void InitIl2CppScanAPI(void) {
    if (g_il2cppApiReady) return;

    p_domain_get = (fn_il2cpp_domain_get)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
    p_domain_get_assemblies = (fn_il2cpp_domain_get_assemblies)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
    p_assembly_get_image = (fn_il2cpp_assembly_get_image)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
    p_image_get_name = (fn_il2cpp_image_get_name)dlsym(RTLD_DEFAULT, "il2cpp_image_get_name");
    p_image_get_class_count = (fn_il2cpp_image_get_class_count)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class_count");
    p_image_get_class = (fn_il2cpp_image_get_class)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class");
    p_class_from_name = (fn_il2cpp_class_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_from_name");
    p_class_get_name = (fn_il2cpp_class_get_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_name");
    p_class_get_type = (fn_il2cpp_class_get_type)dlsym(RTLD_DEFAULT, "il2cpp_class_get_type");
    p_type_get_object = (fn_il2cpp_type_get_object)dlsym(RTLD_DEFAULT, "il2cpp_type_get_object");
    p_class_get_method_from_name = (fn_il2cpp_class_get_method_from_name)dlsym(RTLD_DEFAULT, "il2cpp_class_get_method_from_name");
    p_runtime_invoke = (fn_il2cpp_runtime_invoke)dlsym(RTLD_DEFAULT, "il2cpp_runtime_invoke");
    p_array_length = (fn_il2cpp_array_length)dlsym(RTLD_DEFAULT, "il2cpp_array_length");

    if (p_domain_get && p_domain_get_assemblies && p_assembly_get_image &&
        p_image_get_name && p_image_get_class_count && p_image_get_class &&
        p_class_get_name && p_class_get_type && p_type_get_object &&
        p_class_get_method_from_name && p_runtime_invoke && p_array_length) {
        g_il2cppApiReady = YES;
    }
}

static void RefreshLoadedModulesInfo(void) {
    g_dyldImageCount = _dyld_image_count();
    const char *mainExe = _dyld_get_image_name(0);
    if (mainExe) {
        const char *baseName = strrchr(mainExe, '/');
        g_mainImageName = [NSString stringWithUTF8String:(baseName ? baseName + 1 : mainExe)];
    }
    for (uint32_t i = 0; i < g_dyldImageCount; i++) {
        const char *imgName = _dyld_get_image_name(i);
        if (imgName && strstr(imgName, "UnityFramework")) {
            g_mainImageName = @"UnityFramework";
            break;
        }
    }
}

static BOOL ContainsScanKeyword(const char *str) {
    if (!str) return NO;
    const char *keywords[] = {
        "Role", "Actor", "Entity", "Unit", "Player", "Character", "Npc", "Monster",
        "Skill", "Buff", "Bag", "Item", "Task", "Quest", "Scene", "Map", "Net", "UIManager"
    };
    size_t count = sizeof(keywords) / sizeof(keywords[0]);
    for (size_t i = 0; i < count; i++) {
        if (strcasestr(str, keywords[i]) != NULL) {
            return YES;
        }
    }
    return NO;
}

static const MethodInfo* GetFindObjectsOfTypeMethod(void) {
    InitIl2CppScanAPI();
    if (!g_il2cppApiReady || !p_domain_get || !p_domain_get_assemblies ||
        !p_assembly_get_image || !p_image_get_name || !p_class_from_name ||
        !p_class_get_method_from_name) {
        return NULL;
    }

    Il2CppDomain *domain = p_domain_get();
    if (!domain) return NULL;

    size_t asmCount = 0;
    const Il2CppAssembly **assemblies = p_domain_get_assemblies(domain, &asmCount);
    if (!assemblies) return NULL;

    for (size_t i = 0; i < asmCount; i++) {
        const Il2CppImage *img = p_assembly_get_image(assemblies[i]);
        if (!img) continue;
        const char *imgName = p_image_get_name(img);
        if (!imgName || strstr(imgName, "UnityEngine.CoreModule") == NULL) continue;

        Il2CppClass *klass = p_class_from_name(img, "UnityEngine", "Object");
        if (!klass) continue;

        const MethodInfo *method = p_class_get_method_from_name(klass, "FindObjectsOfType", 1);
        if (method) return method;
    }
    return NULL;
}

static void AutoRefreshScanState(void) {
    RefreshLoadedModulesInfo();
    if (!g_AutoScan) {
        g_autoStatusSummary = @"Auto: OFF";
        return;
    }

    InitIl2CppScanAPI();
    if (!g_il2cppApiReady) {
        g_autoStatusSummary = @"Auto: IL2CPP chua san sang";
        return;
    }

    Il2CppDomain *domain = p_domain_get ? p_domain_get() : NULL;
    size_t asmCount = 0;
    const Il2CppAssembly **assemblies = (domain && p_domain_get_assemblies) ? p_domain_get_assemblies(domain, &asmCount) : NULL;

    int csharpImages = 0;
    for (size_t i = 0; assemblies && i < asmCount; i++) {
        const Il2CppImage *img = p_assembly_get_image(assemblies[i]);
        const char *imgName = img ? p_image_get_name(img) : NULL;
        if (imgName && strstr(imgName, "Assembly-CSharp") != NULL) {
            csharpImages++;
        }
    }

    g_autoRefreshCount++;
    g_autoStatusSummary = [NSString stringWithFormat:@"Auto(#%d): Asm=%zu C#=%d",
                           g_autoRefreshCount, asmCount, csharpImages];
}

static NSString* ScanActiveRuntimeClasses(void) {
    InitIl2CppScanAPI();
    if (!g_il2cppApiReady) {
        return @"Scan: Khong tim thay IL2CPP API";
    }

    Il2CppDomain *domain = p_domain_get();
    if (!domain) {
        return @"Scan: Domain NULL";
    }

    const MethodInfo *findObjectsMethod = GetFindObjectsOfTypeMethod();
    size_t asmCount = 0;
    const Il2CppAssembly **assemblies = p_domain_get_assemblies(domain, &asmCount);
    if (!assemblies) {
        return @"Scan: Assembly NULL";
    }

    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    int checkedClasses = 0;

    for (size_t i = 0; i < asmCount; i++) {
        const Il2CppImage *img = p_assembly_get_image(assemblies[i]);
        if (!img) continue;

        const char *imgName = p_image_get_name(img);
        if (!imgName || strstr(imgName, "Assembly-CSharp") == NULL) continue;

        size_t clsCount = p_image_get_class_count(img);
        for (size_t c = 0; c < clsCount; c++) {
            Il2CppClass *klass = p_image_get_class(img, c);
            if (!klass) continue;

            const char *clsName = p_class_get_name(klass);
            if (!ContainsScanKeyword(clsName)) continue;

            checkedClasses++;
            if (checkedClasses > 240) break;

            uint32_t instanceCount = 0;
            if (findObjectsMethod) {
                const Il2CppType *clsType = p_class_get_type(klass);
                Il2CppObject *typeObj = clsType ? p_type_get_object(clsType) : NULL;
                if (typeObj) {
                    void *args[1] = { typeObj };
                    Il2CppObject *exc = NULL;
                    Il2CppArray *arr = (Il2CppArray *)p_runtime_invoke(findObjectsMethod, NULL, args, &exc);
                    if (!exc && arr) {
                        instanceCount = p_array_length(arr);
                    }
                }
            }

            if (instanceCount > 0) {
                [hits addObject:[NSString stringWithFormat:@"%s(%u)", clsName, instanceCount]];
                NSLog(@"[ScanTool] Class: %s | Instances: %u", clsName, instanceCount);
                if (hits.count >= 8) break;
            }
        }
        if (checkedClasses > 240 || hits.count >= 8) break;
    }

    if (hits.count == 0) {
        return [NSString stringWithFormat:@"Scan (%d cls): 0 instance", checkedClasses];
    }
    return [NSString stringWithFormat:@"Scan: %@", [hits componentsJoinedByString:@", "]];
}

// ==========================================
// 3. GIAO DIỆN DEBUG & SCAN OVERLAY
// ==========================================
@interface ScanRootVC : UIViewController
@end
@implementation ScanRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskAll;
}
@end

@interface ScanPassthroughWindow : UIWindow
@end
@implementation ScanPassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

static ScanPassthroughWindow *g_win = nil;
static UIButton *g_fab = nil;
static UIView *g_menuPanel = nil;
static UILabel *g_debugLabel = nil;
static UILabel *g_bannerLabel = nil;

@interface DebugScanMenu : NSObject
+ (instancetype)shared;
- (void)setupUI;
- (void)toggleMenu;
- (void)runScanNow;
- (void)handleDrag:(UIPanGestureRecognizer *)gesture;
@end

@implementation DebugScanMenu

+ (instancetype)shared {
    static DebugScanMenu *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [DebugScanMenu new]; });
    return inst;
}

- (void)handleDrag:(UIPanGestureRecognizer *)gesture {
    UIView *target = gesture.view;
    if (!target || !target.superview) return;

    CGPoint translation = [gesture translationInView:target.superview];
    CGPoint newCenter = CGPointMake(target.center.x + translation.x, target.center.y + translation.y);

    CGFloat halfW = target.bounds.size.width * 0.5;
    CGFloat halfH = target.bounds.size.height * 0.5;
    CGFloat maxW = target.superview.bounds.size.width;
    CGFloat maxH = target.superview.bounds.size.height;

    newCenter.x = MAX(halfW + 6.0, MIN(maxW - halfW - 6.0, newCenter.x));
    newCenter.y = MAX(halfH + 6.0, MIN(maxH - halfH - 6.0, newCenter.y));

    target.center = newCenter;
    [gesture setTranslation:CGPointZero inView:target.superview];
}

- (void)refreshBanner {
    if (!g_bannerLabel) return;
    g_bannerLabel.text = [NSString stringWithFormat:@" %@ | Images:%u | IL2CPP:%@",
                          g_mainImageName, g_dyldImageCount, g_il2cppApiReady ? @"OK" : @"NO"];
}

- (void)refreshDebugText {
    if (!g_debugLabel) return;
    g_debugLabel.text = [NSString stringWithFormat:
        @"[Debug Scan]\n%@ | Images: %u\nIL2CPP API: %@\n%@\n%@",
        g_mainImageName, g_dyldImageCount,
        g_il2cppApiReady ? @"Ready" : @"Not Found",
        g_autoStatusSummary, g_scannedClassesSummary];
}

- (void)setupUI {
    if (g_win && g_fab && g_fab.superview) return;

    UIWindowScene *scene = nil;
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]] &&
            sc.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)sc;
            break;
        }
    }
    if (!scene) return;

    RefreshLoadedModulesInfo();
    InitIl2CppScanAPI();

    if (!g_win) {
        g_win = [[ScanPassthroughWindow alloc] initWithWindowScene:scene];
        g_win.windowLevel = UIWindowLevelNormal + 50;
        g_win.backgroundColor = [UIColor clearColor];
        g_win.rootViewController = [ScanRootVC new];
        g_win.rootViewController.view.backgroundColor = [UIColor clearColor];
        g_win.hidden = NO;
    }

    if (!g_bannerLabel) {
        g_bannerLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 12, 340, 24)];
        g_bannerLabel.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.08 alpha:0.75];
        g_bannerLabel.textColor = [UIColor greenColor];
        g_bannerLabel.font = [UIFont fontWithName:@"Menlo-Bold" size:10] ?: [UIFont boldSystemFontOfSize:10];
        g_bannerLabel.layer.cornerRadius = 6;
        g_bannerLabel.layer.borderWidth = 1;
        g_bannerLabel.layer.borderColor = [UIColor greenColor].CGColor;
        g_bannerLabel.clipsToBounds = YES;
        g_bannerLabel.userInteractionEnabled = NO;
        [g_win.rootViewController.view addSubview:g_bannerLabel];
    }

    CGFloat screenW = g_win.bounds.size.width;
    if (!g_fab) {
        g_fab = [UIButton buttonWithType:UIButtonTypeCustom];
        g_fab.frame = CGRectMake(MAX(16.0, screenW - 68.0), 46.0, 48.0, 48.0);
        g_fab.backgroundColor = [UIColor colorWithRed:0.1 green:0.1 blue:0.12 alpha:0.85];
        g_fab.layer.cornerRadius = 24.0;
        g_fab.layer.borderColor = [UIColor greenColor].CGColor;
        g_fab.layer.borderWidth = 1.5;
        [g_fab setTitle:@"D" forState:UIControlStateNormal];
        [g_fab setTitleColor:[UIColor greenColor] forState:UIControlStateNormal];
        [g_fab addTarget:self action:@selector(toggleMenu) forControlEvents:UIControlEventTouchUpInside];

        UIPanGestureRecognizer *fabPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
        [g_fab addGestureRecognizer:fabPan];
        [g_win.rootViewController.view addSubview:g_fab];
    }

    [self refreshBanner];
}

- (void)toggleMenu {
    if (!g_menuPanel) {
        CGFloat w = 330.0, h = 290.0;
        CGFloat sw = g_win.bounds.size.width;
        CGFloat sh = g_win.bounds.size.height;

        g_menuPanel = [[UIView alloc] initWithFrame:CGRectMake((sw - w) * 0.5, (sh - h) * 0.5, w, h)];
        g_menuPanel.backgroundColor = [UIColor colorWithRed:0.08 green:0.08 blue:0.1 alpha:0.95];
        g_menuPanel.layer.cornerRadius = 12.0;
        g_menuPanel.layer.borderWidth = 1.0;
        g_menuPanel.layer.borderColor = [UIColor greenColor].CGColor;
        g_menuPanel.hidden = YES;

        UIPanGestureRecognizer *panelPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
        [g_menuPanel addGestureRecognizer:panelPan];

        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(12, 12, w - 60, 26)];
        title.text = @"DEBUG SCANNER";
        title.textColor = [UIColor greenColor];
        title.font = [UIFont boldSystemFontOfSize:16];
        [g_menuPanel addSubview:title];

        UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        closeBtn.frame = CGRectMake(w - 46, 10, 36, 30);
        [closeBtn setTitle:@"X" forState:UIControlStateNormal];
        [closeBtn setTitleColor:[UIColor redColor] forState:UIControlStateNormal];
        closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:16];
        [closeBtn addTarget:self action:@selector(toggleMenu) forControlEvents:UIControlEventTouchUpInside];
        [g_menuPanel addSubview:closeBtn];

        UILabel *lblAuto = [[UILabel alloc] initWithFrame:CGRectMake(16, 46, 180, 28)];
        lblAuto.text = @"Auto Refresh Info";
        lblAuto.textColor = [UIColor whiteColor];
        lblAuto.font = [UIFont systemFontOfSize:13];
        [g_menuPanel addSubview:lblAuto];

        UISwitch *swAuto = [[UISwitch alloc] initWithFrame:CGRectMake(w - 68, 45, 51, 31)];
        swAuto.on = g_AutoScan;
        swAuto.onTintColor = [UIColor greenColor];
        [swAuto addTarget:self action:@selector(toggleAuto:) forControlEvents:UIControlEventValueChanged];
        [g_menuPanel addSubview:swAuto];

        UIButton *btnScan = [UIButton buttonWithType:UIButtonTypeSystem];
        btnScan.frame = CGRectMake(16, 84, w - 32, 32);
        btnScan.backgroundColor = [UIColor colorWithRed:0.14 green:0.24 blue:0.16 alpha:1.0];
        btnScan.layer.cornerRadius = 6.0;
        btnScan.layer.borderWidth = 1.0;
        btnScan.layer.borderColor = [UIColor greenColor].CGColor;
        [btnScan setTitle:@"Scan Runtime Classes" forState:UIControlStateNormal];
        [btnScan setTitleColor:[UIColor greenColor] forState:UIControlStateNormal];
        btnScan.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        [btnScan addTarget:self action:@selector(runScanNow) forControlEvents:UIControlEventTouchUpInside];
        [g_menuPanel addSubview:btnScan];

        g_debugLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 124, w - 32, 150)];
        g_debugLabel.numberOfLines = 8;
        g_debugLabel.textColor = [UIColor yellowColor];
        g_debugLabel.font = [UIFont fontWithName:@"Courier" size:11];
        g_debugLabel.text = @"[Debug Scan]\nDang khoi tao...";
        [g_menuPanel addSubview:g_debugLabel];

        [g_win.rootViewController.view addSubview:g_menuPanel];

        [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
            AutoRefreshScanState();
            [self refreshBanner];
            [self refreshDebugText];
        }];
    }

    g_menuPanel.hidden = !g_menuPanel.hidden;
    if (!g_menuPanel.hidden) {
        [self refreshDebugText];
        [g_win.rootViewController.view bringSubviewToFront:g_menuPanel];
    }
}

- (void)toggleAuto:(UISwitch *)sender {
    g_AutoScan = sender.isOn;
    AutoRefreshScanState();
    [self refreshBanner];
    [self refreshDebugText];
}

- (void)runScanNow {
    g_scannedClassesSummary = @"Scan: Dang quet...";
    [self refreshDebugText];
    dispatch_async(dispatch_get_main_queue(), ^{
        g_scannedClassesSummary = ScanActiveRuntimeClasses();
        [self refreshDebugText];
    });
}

@end

// ==========================================
// 4. KHỞI TẠO
// ==========================================
%ctor {
    @autoreleasepool {
        NSLog(@"[ScanTool] Loaded!");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[DebugScanMenu shared] setupUI];
        });
    }
}
