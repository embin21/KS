#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>
#import "dobby.h"

// ============================================================================
// 1. CẤU HÌNH AN TOÀN (MẶC ĐỊNH TẮT HOOK RVA ĐANG TRẢ VỀ -1 & TẮT GHI RAM)
// ============================================================================
#define UH_ENABLE_RAW_RVA_HOOKS   0   // Chỉ bật 1 khi đã xác minh RVA trả về DobbyHook == 0
#define UH_ENABLE_RAM_WRITES      0   // Chỉ bật 1 khi đã có con trỏ instance & offset xác thực

#define UH_RVA_CVM_UPDATE         0x6BA05A4ULL
#define UH_RVA_INPUT_UPDATE       0x7026EF8ULL
#define UH_RVA_AA_UPDATE          0x6EECA20ULL
#define UH_RVA_SPREAD_INTERPOLATE 0x24AEFD0ULL

// Offset tham chiếu cho CharacterViewModel / PlayerCollectionModel
#define UH_OFF_PC_MAP             0x40ULL
#define UH_OFF_PC_VIEW_MODELS     0x48ULL
#define UH_OFF_PC_CLIENT_VM       0x68ULL
#define UH_OFF_CVM_IS_CLIENT      0xC8ULL
#define UH_OFF_CVM_IS_ALLY        0xC9ULL
#define UH_OFF_CVM_EYE_POS        0x1ECULL
#define UH_OFF_CVM_CENTER_POS     0x1F8ULL

// ============================================================================
// 2. TRẠNG THÁI RUNTIME & ĐỌC BỘ NHỚ AN TOÀN
// ============================================================================
static uintptr_t g_unityBase = 0;
static NSString *g_unityImageName = @"None";
static int g_lastHookRet = -999;
static int g_activeHookCount = 0;
static volatile uint64_t g_hookTicks = 0;
static volatile uintptr_t g_livePlayerCollection = 0;
static volatile uintptr_t g_liveClientVM = 0;

static BOOL g_il2cppReady = NO;
static size_t g_il2cppAsmCount = 0;
static NSString *g_lastScanSummary = @"Chưa quét IL2CPP";

typedef void* (*il2cpp_domain_get_fn)(void);
typedef void** (*il2cpp_domain_get_assemblies_fn)(void *domain, size_t *size);
typedef void* (*il2cpp_assembly_get_image_fn)(void *assembly);
typedef void* (*il2cpp_class_from_name_fn)(void *image, const char *namespaze, const char *name);
typedef void* (*il2cpp_class_get_method_from_name_fn)(void *klass, const char *name, int argsCount);

typedef struct {
    void *methodPointer;
} UHMethodInfoHead;

static BOOL UHPtrAligned(const void *p, size_t align) {
    if (!p || align == 0) return NO;
    uintptr_t v = (uintptr_t)p;
    if (v < 0x100000000ULL || v > 0x3FFFFFFFFFULL) return NO;
    return (v & (align - 1)) == 0;
}

static BOOL UHAddrReadable(uintptr_t addr, size_t len) {
    if (addr == 0 || len == 0) return NO;
    uintptr_t end = addr + len;
    if (end < addr) return NO;

    vm_address_t qAddr = (vm_address_t)addr;
    vm_size_t qSize = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    vm_region_basic_info_data_64_t info;
    mach_port_t objName = MACH_PORT_NULL;

    kern_return_t kr = vm_region_64(mach_task_self(), &qAddr, &qSize, VM_REGION_BASIC_INFO_COUNT_64,
                                   (vm_region_info_t)&info, &count, &objName);
    if (kr != KERN_SUCCESS) return NO;

    uintptr_t regStart = (uintptr_t)qAddr;
    uintptr_t regEnd = regStart + (uintptr_t)qSize;
    return (addr >= regStart && end <= regEnd && (info.protection & VM_PROT_READ) != 0);
}

static BOOL UHReadSafe(uintptr_t addr, void *outBuf, size_t len) {
    if (!outBuf || len == 0 || !UHAddrReadable(addr, len)) return NO;
    vm_size_t outSize = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(),
                                         (vm_address_t)addr,
                                         len,
                                         (vm_address_t)outBuf,
                                         &outSize);
    return (kr == KERN_SUCCESS && outSize == len);
}

static BOOL UHWriteSafe(uintptr_t addr, const void *inBuf, size_t len) {
#if !UH_ENABLE_RAM_WRITES
    (void)addr; (void)inBuf; (void)len;
    return NO;
#else
    if (!inBuf || len == 0 || !UHAddrReadable(addr, len)) return NO;
    kern_return_t protKr = vm_protect(mach_task_self(),
                                     (vm_address_t)addr,
                                     len,
                                     FALSE,
                                     VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (protKr != KERN_SUCCESS) return NO;

    kern_return_t writeKr = vm_write(mach_task_self(),
                                     (vm_address_t)addr,
                                     (vm_offset_t)inBuf,
                                     (mach_msg_type_number_t)len);
    return (writeKr == KERN_SUCCESS);
#endif
}

// ============================================================================
// 3. DÒ IL2CPP RUNTIME AN TOÀN (KHÔNG GỌI HÀM INSTANCE KHI CHƯA CÓ THIS)
// ============================================================================
static void *UHResolveMethodPointerSafe(const char *ns, const char *clsName, const char *methodName, int argsCount) {
    if (!clsName || !methodName) return NULL;

    il2cpp_domain_get_fn fnDomain = (il2cpp_domain_get_fn)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
    il2cpp_domain_get_assemblies_fn fnAsms = (il2cpp_domain_get_assemblies_fn)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
    il2cpp_assembly_get_image_fn fnImg = (il2cpp_assembly_get_image_fn)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
    il2cpp_class_from_name_fn fnClass = (il2cpp_class_from_name_fn)dlsym(RTLD_DEFAULT, "il2cpp_class_from_name");
    il2cpp_class_get_method_from_name_fn fnMethod = (il2cpp_class_get_method_from_name_fn)dlsym(RTLD_DEFAULT, "il2cpp_class_get_method_from_name");

    if (!fnDomain || !fnAsms || !fnImg || !fnClass || !fnMethod) {
        g_il2cppReady = NO;
        return NULL;
    }

    void *domain = fnDomain();
    if (!UHPtrAligned(domain, sizeof(void *))) {
        g_il2cppReady = NO;
        return NULL;
    }

    size_t count = 0;
    void **asms = fnAsms(domain, &count);
    if (!UHPtrAligned(asms, sizeof(void *)) || count == 0 || count > 2048) {
        g_il2cppReady = NO;
        return NULL;
    }

    g_il2cppReady = YES;
    g_il2cppAsmCount = count;

    for (size_t i = 0; i < count; i++) {
        void *asmPtr = NULL;
        if (!UHReadSafe((uintptr_t)(asms + i), &asmPtr, sizeof(asmPtr))) continue;
        if (!UHPtrAligned(asmPtr, sizeof(void *))) continue;

        void *img = fnImg(asmPtr);
        if (!UHPtrAligned(img, sizeof(void *))) continue;

        void *klass = fnClass(img, ns ? ns : "", clsName);
        if (!UHPtrAligned(klass, sizeof(void *))) continue;

        void *methodInfo = fnMethod(klass, methodName, argsCount);
        if (!UHPtrAligned(methodInfo, sizeof(void *))) continue;

        UHMethodInfoHead head = {0};
        if (UHReadSafe((uintptr_t)methodInfo, &head, sizeof(head)) &&
            UHPtrAligned(head.methodPointer, 4)) {
            return head.methodPointer;
        }
    }
    return NULL;
}

static void UHRunRuntimeProbe(void) {
    void *pGetRW = UHResolveMethodPointerSafe("", "RenderWorld", "get_Instance", 0);
    void *pFindVM = UHResolveMethodPointerSafe("Code.GGClient.Models.Characters", "PlayerCollectionModel", "FindViewModel", 1);

    uintptr_t rvaRW = (pGetRW && g_unityBase && (uintptr_t)pGetRW > g_unityBase)
        ? (uintptr_t)pGetRW - g_unityBase : 0;
    uintptr_t rvaVM = (pFindVM && g_unityBase && (uintptr_t)pFindVM > g_unityBase)
        ? (uintptr_t)pFindVM - g_unityBase : 0;

    g_lastScanSummary = [NSString stringWithFormat:
                         @"IL2CPP:%@ (Asm:%zu)\nRW.get_Inst: 0x%llx\nPC.FindVM: 0x%llx",
                         g_il2cppReady ? @"OK" : @"N/A",
                         g_il2cppAsmCount,
                         (unsigned long long)rvaRW,
                         (unsigned long long)rvaVM];
}

// ============================================================================
// 4. HOOK CÓ KIỂM SOÁT (CHỈ GỌI ORIG KHI DOBBYHOOK TRẢ VỀ 0)
// ============================================================================
static void (*orig_CVM_Update)(void *a0, void *a1, void *a2, void *a3, void *a4) = NULL;
static void hooked_CVM_Update(void *a0, void *a1, void *a2, void *a3, void *a4) {
    g_hookTicks++;
    if (UHPtrAligned(a4, sizeof(void *))) {
        g_livePlayerCollection = (uintptr_t)a4;
        uintptr_t cli = 0;
        if (UHReadSafe((uintptr_t)a4 + UH_OFF_PC_CLIENT_VM, &cli, sizeof(cli)) &&
            UHPtrAligned(cli, sizeof(void *))) {
            g_liveClientVM = cli;
        }
    }
    if (orig_CVM_Update) {
        orig_CVM_Update(a0, a1, a2, a3, a4);
    }
}

static void UHTryInstallSafeHooks(uintptr_t base, const char *path) {
    if (!base || g_unityBase != 0) return;
    g_unityBase = base;
    if (path) {
        const char *slash = strrchr(path, '/');
        NSString *nm = [NSString stringWithUTF8String:(slash ? slash + 1 : path)];
        if (nm.length > 0) g_unityImageName = nm;
    }

#if UH_ENABLE_RAW_RVA_HOOKS
    void *target = (void *)(base + (uintptr_t)UH_RVA_CVM_UPDATE);
    void *origTmp = NULL;
    int st = DobbyHook(target, (void *)&hooked_CVM_Update, &origTmp);
    g_lastHookRet = st;
    if (st == 0 && origTmp != NULL) {
        orig_CVM_Update = (void (*)(void *, void *, void *, void *, void *))origTmp;
        g_activeHookCount++;
    } else {
        // Không giữ con trỏ hook lỗi để tránh gọi nhầm
        orig_CVM_Update = NULL;
    }
#else
    g_lastHookRet = -1;
#endif
}

static void UHOnImageLoaded(const struct mach_header *mh, intptr_t slide) {
    (void)slide;
    if (!mh || g_unityBase != 0) return;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        if (_dyld_get_image_header(i) == mh) {
            const char *name = _dyld_get_image_name(i);
            if (name && strcasestr(name, "UnityFramework") != NULL) {
                UHTryInstallSafeHooks((uintptr_t)mh, name);
                return;
            }
        }
    }
}

// ============================================================================
// 5. GIAO DIỆN NỔI XUYÊN CHẠM (KHÔNG CHẶN TOUCH KHI ĐÓNG / NGOÀI PANEL)
// ============================================================================
@interface UHPassThroughWindow : UIWindow @end
@implementation UHPassThroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

@interface UHRootVC : UIViewController @end
@implementation UHRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
@end

@interface UHMenuController : NSObject
@property (nonatomic, strong) UHPassThroughWindow *win;
@property (nonatomic, strong) UIButton *toggleBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UITextView *infoView;
+ (instancetype)shared;
- (void)installIfNeeded;
- (void)togglePanel;
- (void)refreshInfo;
- (void)handlePan:(UIPanGestureRecognizer *)pan;
@end

@implementation UHMenuController

+ (instancetype)shared {
    static UHMenuController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[UHMenuController alloc] init];
    });
    return inst;
}

- (CGRect)landscapeBounds {
    CGRect b = [UIScreen mainScreen].bounds;
    CGFloat w = MAX(b.size.width, b.size.height);
    CGFloat h = MIN(b.size.width, b.size.height);
    return CGRectMake(0, 0, w, h);
}

- (UIWindowScene *)activeScene {
    if (@available(iOS 13.0, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if ([sc isKindOfClass:[UIWindowScene class]] &&
                sc.activationState == UISceneActivationStateForegroundActive) {
                return (UIWindowScene *)sc;
            }
        }
    }
    return nil;
}

- (void)installIfNeeded {
    if (self.win) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;

    CGRect bounds = [self landscapeBounds];
    UIWindowScene *scene = [self activeScene];
    if (scene) {
        self.win = [[UHPassThroughWindow alloc] initWithWindowScene:scene];
    } else {
        self.win = [[UHPassThroughWindow alloc] initWithFrame:bounds];
    }

    self.win.frame = bounds;
    self.win.windowLevel = UIWindowLevelNormal + 40;
    self.win.backgroundColor = [UIColor clearColor];
    self.win.userInteractionEnabled = YES;

    UHRootVC *vc = [[UHRootVC alloc] init];
    vc.view.frame = bounds;
    vc.view.backgroundColor = [UIColor clearColor];
    self.win.rootViewController = vc;

    self.toggleBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.toggleBtn.frame = CGRectMake(20, 64, 46, 46);
    self.toggleBtn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.85];
    self.toggleBtn.layer.cornerRadius = 23.0;
    self.toggleBtn.layer.borderWidth = 1.5;
    self.toggleBtn.layer.borderColor = [[UIColor colorWithRed:0.25 green:0.90 blue:0.55 alpha:0.9] CGColor];
    [self.toggleBtn setTitle:@"KS" forState:UIControlStateNormal];
    [self.toggleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.toggleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [self.toggleBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.toggleBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)]];
    [vc.view addSubview:self.toggleBtn];

    self.panel = [[UIView alloc] initWithFrame:CGRectMake(76, 48, 340, 210)];
    self.panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.90];
    self.panel.layer.cornerRadius = 10.0;
    self.panel.layer.borderWidth = 1.0;
    self.panel.layer.borderColor = [[UIColor darkGrayColor] CGColor];
    self.panel.hidden = YES;
    [vc.view addSubview:self.panel];

    UIButton *scanBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    scanBtn.frame = CGRectMake(12, 10, 145, 30);
    [scanBtn setTitle:@"Dò IL2CPP RVA" forState:UIControlStateNormal];
    [scanBtn addTarget:self action:@selector(onScanTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:scanBtn];

    UIButton *hideBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    hideBtn.frame = CGRectMake(260, 10, 68, 30);
    [hideBtn setTitle:@"Ẩn" forState:UIControlStateNormal];
    [hideBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:hideBtn];

    self.infoView = [[UITextView alloc] initWithFrame:CGRectMake(12, 46, 316, 152)];
    self.infoView.editable = NO;
    self.infoView.selectable = NO;
    self.infoView.backgroundColor = [UIColor clearColor];
    self.infoView.textColor = [UIColor colorWithRed:0.85 green:0.95 blue:0.88 alpha:1.0];
    self.infoView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    [self.panel addSubview:self.infoView];

    self.win.hidden = NO;
    [self refreshInfo];
}

- (void)onScanTapped {
    UHRunRuntimeProbe();
    [self refreshInfo];
}

- (void)togglePanel {
    if (!self.panel) return;
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self refreshInfo];
    }
}

- (void)refreshInfo {
    if (!self.infoView) return;
    self.infoView.text = [NSString stringWithFormat:
                          @"Img: %@ @ 0x%llx\nRawHook: %d (Active:%d)\nTicks: %llu | PC: 0x%llx\n%@",
                          g_unityImageName,
                          (unsigned long long)g_unityBase,
                          g_lastHookRet,
                          g_activeHookCount,
                          (unsigned long long)g_hookTicks,
                          (unsigned long long)g_livePlayerCollection,
                          g_lastScanSummary];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (!self.win || !self.toggleBtn) return;
    CGPoint d = [pan translationInView:self.win];
    self.toggleBtn.center = CGPointMake(self.toggleBtn.center.x + d.x, self.toggleBtn.center.y + d.y);
    [pan setTranslation:CGPointZero inView:self.win];
}

@end

%ctor {
    @autoreleasepool {
        _dyld_register_func_for_add_image(&UHOnImageLoaded);

        if (g_unityBase == 0) {
            uint32_t cnt = _dyld_image_count();
            for (uint32_t i = 0; i < cnt; i++) {
                const char *nm = _dyld_get_image_name(i);
                const struct mach_header *hdr = _dyld_get_image_header(i);
                if (nm && hdr && strcasestr(nm, "UnityFramework") != NULL) {
                    UHTryInstallSafeHooks((uintptr_t)hdr, nm);
                    break;
                }
            }
        }

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[UHMenuController shared] installIfNeeded];
            });
        }];
    }
}
