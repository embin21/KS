#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <string.h>
#import <stdint.h>

// ==========================================
// 1. BIẾN TRẠNG THÁI MOD & SCAN
// ==========================================
static BOOL g_AutoScanEnabled = YES;
static BOOL g_ScanFields = YES;
static BOOL g_ScanMethods = YES;
static BOOL g_OnlyActiveInstances = YES;

static BOOL g_ModFeature1 = NO;
static BOOL g_ModFeature2 = NO;
static BOOL g_ModFeature3 = NO;

static int g_CurrentTab = 0;
static int g_PriorityMode = 0; // 0: Character/Mob/HP, 1: Combat/Skill/Map, 2: All
static int g_ScanClassLimit = 320;
static int g_ScanSuccessCount = 0;

static NSString *g_SearchKeyword = @"";
static NSString *g_ScanBannerStatus = @"Scan: Chưa quét";
static NSString *g_LastScanSummary = @"Sẵn sàng quét. Bấm [Scan Now] để dò class & offset.";
static NSString *g_FoundOffsetsText = @"Chưa có dữ liệu quét.";
static uintptr_t g_TargetModuleBase = 0;
static NSString *g_TargetModuleName = @"MainBinary";

// ==========================================
// 2. IL2CPP RUNTIME API & SCANNER MỞ RỘNG
// ==========================================
typedef void Il2CppDomain;
typedef void Il2CppAssembly;
typedef void Il2CppImage;
typedef void Il2CppClass;
typedef void Il2CppType;
typedef void Il2CppObject;
typedef void Il2CppArray;
typedef void MethodInfo;
typedef void FieldInfo;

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
typedef const MethodInfo* (*fn_il2cpp_class_get_methods)(Il2CppClass* klass, void** iter);
typedef const char* (*fn_il2cpp_method_get_name)(const MethodInfo* method);
typedef FieldInfo* (*fn_il2cpp_class_get_fields)(Il2CppClass* klass, void** iter);
typedef const char* (*fn_il2cpp_field_get_name)(FieldInfo* field);
typedef size_t (*fn_il2cpp_field_get_offset)(FieldInfo* field);
typedef Il2CppObject* (*fn_il2cpp_runtime_invoke)(const MethodInfo* method, void* obj, void** params, Il2CppObject** exc);
typedef uint32_t (*fn_il2cpp_array_length)(Il2CppArray* array);

static BOOL g_Il2CppReady = NO;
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
static fn_il2cpp_class_get_methods p_class_get_methods = NULL;
static fn_il2cpp_method_get_name p_method_get_name = NULL;
static fn_il2cpp_class_get_fields p_class_get_fields = NULL;
static fn_il2cpp_field_get_name p_field_get_name = NULL;
static fn_il2cpp_field_get_offset p_field_get_offset = NULL;
static fn_il2cpp_runtime_invoke p_runtime_invoke = NULL;
static fn_il2cpp_array_length p_array_length = NULL;

static void InitIl2CppAPI(void) {
    if (g_Il2CppReady) return;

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
    p_class_get_methods = (fn_il2cpp_class_get_methods)dlsym(RTLD_DEFAULT, "il2cpp_class_get_methods");
    p_method_get_name = (fn_il2cpp_method_get_name)dlsym(RTLD_DEFAULT, "il2cpp_method_get_name");
    p_class_get_fields = (fn_il2cpp_class_get_fields)dlsym(RTLD_DEFAULT, "il2cpp_class_get_fields");
    p_field_get_name = (fn_il2cpp_field_get_name)dlsym(RTLD_DEFAULT, "il2cpp_field_get_name");
    p_field_get_offset = (fn_il2cpp_field_get_offset)dlsym(RTLD_DEFAULT, "il2cpp_field_get_offset");
    p_runtime_invoke = (fn_il2cpp_runtime_invoke)dlsym(RTLD_DEFAULT, "il2cpp_runtime_invoke");
    p_array_length = (fn_il2cpp_array_length)dlsym(RTLD_DEFAULT, "il2cpp_array_length");

    if (p_domain_get && p_domain_get_assemblies && p_assembly_get_image &&
        p_image_get_name && p_image_get_class_count && p_image_get_class &&
        p_class_get_name && p_class_get_type && p_type_get_object &&
        p_runtime_invoke && p_array_length) {
        g_Il2CppReady = YES;
    }
}

static void ResolveTargetModuleBase(void) {
    g_TargetModuleBase = (uintptr_t)_dyld_get_image_header(0);
    const char *exe0 = _dyld_get_image_name(0);
    if (exe0) {
        const char *slash = strrchr(exe0, '/');
        g_TargetModuleName = [NSString stringWithUTF8String:(slash ? slash + 1 : exe0)];
    }
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "UnityFramework") != NULL) {
            g_TargetModuleBase = (uintptr_t)_dyld_get_image_header(i);
            g_TargetModuleName = @"UnityFramework";
            break;
        }
    }
}

static BOOL MatchesActiveFilters(const char *className) {
    if (!className) return NO;

    if (g_SearchKeyword.length > 0) {
        NSString *clsStr = [NSString stringWithUTF8String:className];
        if ([clsStr rangeOfString:g_SearchKeyword options:NSCaseInsensitiveSearch].location == NSNotFound) {
            return NO;
        }
    }

    if (g_PriorityMode == 0) {
        const char *keys[] = {
            "Ninja", "Shinobi", "Role", "Actor", "Hero", "Char", "Player",
            "Monster", "Mob", "Enemy", "Unit", "Health", "Hp", "Stat", "Pawn"
        };
        for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
            if (strcasestr(className, keys[i])) return YES;
        }
        return NO;
    } else if (g_PriorityMode == 1) {
        const char *keys[] = {
            "Battle", "Fight", "Combat", "Skill", "Damage", "Weapon", "Attack",
            "Map", "Zone", "Scene", "Bag", "Item", "Task", "Quest"
        };
        for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
            if (strcasestr(className, keys[i])) return YES;
        }
        return NO;
    }
    return YES;
}

static BOOL IsInterestingFieldName(const char *name) {
    if (!name) return NO;
    const char *keys[] = {
        "hp", "health", "maxHp", "mp", "mana", "chakra", "speed", "pos",
        "position", "team", "camp", "dead", "alive", "id", "dmg", "damage",
        "atk", "def", "cd", "cool", "lv", "level", "exp"
    };
    for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
        if (strcasestr(name, keys[i])) return YES;
    }
    return NO;
}

static BOOL IsInterestingMethodName(const char *name) {
    if (!name) return NO;
    const char *keys[] = {
        "Update", "FixedUpdate", "LateUpdate", "GetHealth", "SetHealth",
        "GetSpeed", "SetSpeed", "TakeDamage", "ApplyDamage", "Attack",
        "Cast", "UseSkill", "Move", "GetPosition"
    };
    for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
        if (strcasestr(name, keys[i])) return YES;
    }
    return NO;
}

static const MethodInfo* ResolveFindObjectsOfType(void) {
    if (!p_class_from_name || !p_class_get_method_from_name) return NULL;
    Il2CppDomain *domain = p_domain_get();
    size_t asmCount = 0;
    const Il2CppAssembly **assemblies = domain ? p_domain_get_assemblies(domain, &asmCount) : NULL;
    for (size_t i = 0; assemblies && i < asmCount; i++) {
        const Il2CppImage *img = p_assembly_get_image(assemblies[i]);
        const char *imgName = img ? p_image_get_name(img) : NULL;
        if (!imgName || strstr(imgName, "UnityEngine.CoreModule") == NULL) continue;
        Il2CppClass *objClass = p_class_from_name(img, "UnityEngine", "Object");
        if (objClass) {
            const MethodInfo *m = p_class_get_method_from_name(objClass, "FindObjectsOfType", 1);
            if (m) return m;
        }
    }
    return NULL;
}

static void RunAutoFindOffsetsScan(void) {
    InitIl2CppAPI();
    ResolveTargetModuleBase();

    if (!g_Il2CppReady) {
        g_ScanBannerStatus = @"Scan: Lỗi (Chưa có IL2CPP API)";
        g_LastScanSummary = @"Quét thất bại: không tìm thấy symbol il2cpp_* trên tiến trình.";
        g_FoundOffsetsText = @"Không thể quét vì chưa resolve được IL2CPP Runtime API.";
        return;
    }

    Il2CppDomain *domain = p_domain_get();
    size_t asmCount = 0;
    const Il2CppAssembly **assemblies = domain ? p_domain_get_assemblies(domain, &asmCount) : NULL;
    if (!assemblies) {
        g_ScanBannerStatus = @"Scan: Lỗi (Domain/Assembly NULL)";
        g_LastScanSummary = @"Quét thất bại: không lấy được danh sách Assembly.";
        return;
    }

    const MethodInfo *findObjects = ResolveFindObjectsOfType();
    NSMutableArray<NSString *> *activeLines = [NSMutableArray array];
    NSMutableArray<NSString *> *zeroLines = [NSMutableArray array];
    int scanned = 0;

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
            if (!MatchesActiveFilters(clsName)) continue;

            scanned++;
            if (scanned > g_ScanClassLimit) break;

            uint32_t instCount = 0;
            if (findObjects) {
                const Il2CppType *t = p_class_get_type(klass);
                Il2CppObject *typeObj = t ? p_type_get_object(t) : NULL;
                if (typeObj) {
                    void *args[1] = { typeObj };
                    Il2CppObject *exc = NULL;
                    Il2CppArray *arr = (Il2CppArray *)p_runtime_invoke(findObjects, NULL, args, &exc);
                    if (!exc && arr) {
                        instCount = p_array_length(arr);
                    }
                }
            }

            if (g_OnlyActiveInstances && instCount == 0 && g_PriorityMode != 2) {
                continue;
            }

            NSMutableString *entry = [NSMutableString stringWithFormat:@"[%s] inst=%u", clsName, instCount];

            if (g_ScanFields && p_class_get_fields && p_field_get_name && p_field_get_offset) {
                void *fIter = NULL;
                FieldInfo *field = NULL;
                int fShown = 0;
                while ((field = p_class_get_fields(klass, &fIter)) != NULL && fShown < 4) {
                    const char *fName = p_field_get_name(field);
                    if (IsInterestingFieldName(fName)) {
                        size_t off = p_field_get_offset(field);
                        [entry appendFormat:@" | %s=+0x%zx", fName, off];
                        fShown++;
                    }
                }
            }

            if (g_ScanMethods && p_class_get_methods && p_method_get_name) {
                void *mIter = NULL;
                const MethodInfo *method = NULL;
                int mShown = 0;
                while ((method = p_class_get_methods(klass, &mIter)) != NULL && mShown < 3) {
                    const char *mName = p_method_get_name(method);
                    if (IsInterestingMethodName(mName)) {
                        uintptr_t rawPtr = *(uintptr_t *)method;
                        if (rawPtr > g_TargetModuleBase && g_TargetModuleBase > 0) {
                            [entry appendFormat:@" | %s()@RVA:0x%lx", mName, (unsigned long)(rawPtr - g_TargetModuleBase)];
                        } else {
                            [entry appendFormat:@" | %s()", mName];
                        }
                        mShown++;
                    }
                }
            }

            NSLog(@"[ModScan] %@", entry);
            if (instCount > 0) {
                [activeLines addObject:entry];
            } else {
                [zeroLines addObject:entry];
            }

            if (activeLines.count + zeroLines.count >= 14) break;
        }
        if (scanned > g_ScanClassLimit || activeLines.count + zeroLines.count >= 14) break;
    }

    NSMutableArray<NSString *> *merged = [NSMutableArray array];
    [merged addObjectsFromArray:activeLines];
    if (!g_OnlyActiveInstances || activeLines.count < 6) {
        [merged addObjectsFromArray:zeroLines];
    }

    int matchedCount = (int)merged.count;
    g_ScanSuccessCount++;
    g_ScanBannerStatus = [NSString stringWithFormat:@"Scan #%d: Đã quét thành công (%d khớp)",
                          g_ScanSuccessCount, matchedCount];
    g_LastScanSummary = [NSString stringWithFormat:@"ĐÃ QUÉT THÀNH CÔNG (#%d) | %@ (0x%lx) | %d class",
                         g_ScanSuccessCount, g_TargetModuleName, (unsigned long)g_TargetModuleBase, scanned];

    if (merged.count == 0) {
        g_FoundOffsetsText = @"Đã quét thành công nhưng chưa có class khớp (thử tắt [Chỉ Inst > 0] hoặc nhập từ khóa tìm kiếm).";
    } else {
        g_FoundOffsetsText = [merged componentsJoinedByString:@"\n"];
    }
}

// ==========================================
// 3. MENU XUYÊN CHẠM 2 CỘT (KHÓA KHUNG NGANG)
// ==========================================
static CGRect CurrentLandscapeRect(void) {
    CGRect b = [UIScreen mainScreen].bounds;
    CGFloat w = MAX(b.size.width, b.size.height);
    CGFloat h = MIN(b.size.width, b.size.height);
    return CGRectMake(0, 0, w, h);
}

@interface MenuHostRootVC : UIViewController
@end
@implementation MenuHostRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}
@end

@interface PassthroughOverlayWindow : UIWindow
@end
@implementation PassthroughOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

static PassthroughOverlayWindow *g_OverlayWin = nil;
static UIButton *g_FabBtn = nil;
static UIView *g_MainPanel = nil;
static UILabel *g_TopBanner = nil;

static UITextField *g_SearchField = nil;
static UILabel *g_SummaryLabel = nil;
static UITextView *g_OutputView = nil;
static UILabel *g_LimitValueLabel = nil;
static NSMutableArray<UIButton *> *g_NavButtons = nil;
static NSMutableArray<UIButton *> *g_ModeButtons = nil;

@interface ModScannerMenu : NSObject <UITextFieldDelegate>
+ (instancetype)shared;
- (void)setupMenu;
- (void)toggleMainPanel;
- (void)triggerScan;
- (void)handleDrag:(UIPanGestureRecognizer *)gesture;
@end

@implementation ModScannerMenu

+ (instancetype)shared {
    static ModScannerMenu *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [ModScannerMenu new];
    });
    return instance;
}

- (UIWindowScene *)activeScene {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (void)applyButtonStyle:(UIButton *)btn
                   title:(NSString *)title
              background:(UIColor *)bgColor
               textColor:(UIColor *)fgColor
                leftPad:(CGFloat)leftPad
                    font:(UIFont *)font
               alignment:(UIControlContentHorizontalAlignment)align {
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.title = title;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(0, leftPad, 0, 6);
        cfg.baseForegroundColor = fgColor;
        cfg.background.backgroundColor = bgColor;
        cfg.background.cornerRadius = btn.layer.cornerRadius;
        if (font) {
            UIFont *targetFont = font;
            cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
                NSMutableDictionary<NSAttributedStringKey, id> *out = [incoming mutableCopy];
                out[NSFontAttributeName] = targetFont;
                return out;
            };
        }
        btn.configuration = cfg;
        btn.contentHorizontalAlignment = align;
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [btn setTitle:title forState:UIControlStateNormal];
        [btn setTitleColor:fgColor forState:UIControlStateNormal];
        btn.backgroundColor = bgColor;
        btn.contentHorizontalAlignment = align;
        btn.titleEdgeInsets = UIEdgeInsetsMake(0, leftPad, 0, 0);
        if (font) btn.titleLabel.font = font;
#pragma clang diagnostic pop
    }
}

- (void)setupMenu {
    if (g_OverlayWin && g_FabBtn) {
        g_OverlayWin.hidden = NO;
        [g_OverlayWin.rootViewController.view bringSubviewToFront:g_FabBtn];
        return;
    }

    UIWindowScene *scene = [self activeScene];
    CGRect landRect = CurrentLandscapeRect();

    ResolveTargetModuleBase();
    InitIl2CppAPI();

    if (scene) {
        g_OverlayWin = [[PassthroughOverlayWindow alloc] initWithWindowScene:scene];
    } else {
        g_OverlayWin = [[PassthroughOverlayWindow alloc] initWithFrame:landRect];
    }

    g_OverlayWin.windowLevel = UIWindowLevelAlert + 50;
    g_OverlayWin.backgroundColor = [UIColor clearColor];

    MenuHostRootVC *rootVC = [MenuHostRootVC new];
    rootVC.view.frame = landRect;
    rootVC.view.backgroundColor = [UIColor clearColor];
    g_OverlayWin.rootViewController = rootVC;
    g_OverlayWin.hidden = NO;

    g_TopBanner = [[UILabel alloc] initWithFrame:CGRectMake(24, 20, 290, 24)];
    g_TopBanner.backgroundColor = [UIColor colorWithRed:0.06f green:0.08f blue:0.10f alpha:0.85f];
    g_TopBanner.textColor = [UIColor systemGreenColor];
    g_TopBanner.font = [UIFont fontWithName:@"Menlo-Bold" size:10] ?: [UIFont boldSystemFontOfSize:10];
    g_TopBanner.layer.cornerRadius = 6.0f;
    g_TopBanner.layer.borderWidth = 1.0f;
    g_TopBanner.layer.borderColor = [UIColor systemGreenColor].CGColor;
    g_TopBanner.clipsToBounds = YES;
    g_TopBanner.userInteractionEnabled = NO;
    g_TopBanner.text = [NSString stringWithFormat:@" %@", g_ScanBannerStatus];
    [rootVC.view addSubview:g_TopBanner];

    CGFloat sw = landRect.size.width;
    g_FabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    g_FabBtn.frame = CGRectMake(MAX(24.0f, sw - 80.0f), 54.0f, 48.0f, 48.0f);
    g_FabBtn.layer.cornerRadius = 24.0f;
    g_FabBtn.layer.borderWidth = 1.5f;
    g_FabBtn.layer.borderColor = [UIColor systemBlueColor].CGColor;
    [self applyButtonStyle:g_FabBtn
                     title:@"M"
                background:[UIColor colorWithRed:0.09f green:0.10f blue:0.13f alpha:0.95f]
                 textColor:[UIColor whiteColor]
                   leftPad:0
                      font:[UIFont boldSystemFontOfSize:15]
                 alignment:UIControlContentHorizontalAlignmentCenter];
    [g_FabBtn addTarget:self action:@selector(toggleMainPanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *fabPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
    [g_FabBtn addGestureRecognizer:fabPan];
    [rootVC.view addSubview:g_FabBtn];
    [rootVC.view bringSubviewToFront:g_FabBtn];
}

- (void)handleDrag:(UIPanGestureRecognizer *)gesture {
    UIView *v = gesture.view;
    if (!v || !v.superview) return;
    CGPoint delta = [gesture translationInView:v.superview];
    CGFloat hw = v.bounds.size.width * 0.5f;
    CGFloat hh = v.bounds.size.height * 0.5f;
    CGFloat mw = v.superview.bounds.size.width;
    CGFloat mh = v.superview.bounds.size.height;

    CGFloat nx = MAX(hw + 8.0f, MIN(mw - hw - 8.0f, v.center.x + delta.x));
    CGFloat ny = MAX(hh + 8.0f, MIN(mh - hh - 8.0f, v.center.y + delta.y));
    v.center = CGPointMake(nx, ny);
    [gesture setTranslation:CGPointZero inView:v.superview];
}

- (void)buildMainPanelIfNeeded {
    if (g_MainPanel) return;

    CGRect landRect = CurrentLandscapeRect();
    CGFloat sw = landRect.size.width;
    CGFloat sh = landRect.size.height;
    CGFloat panelW = MIN(640.0f, MAX(480.0f, sw - 64.0f));
    CGFloat panelH = MIN(350.0f, MAX(255.0f, sh - 44.0f));

    g_MainPanel = [[UIView alloc] initWithFrame:CGRectMake((sw - panelW) * 0.5f, (sh - panelH) * 0.5f, panelW, panelH)];
    g_MainPanel.backgroundColor = [UIColor colorWithRed:0.06f green:0.07f blue:0.09f alpha:0.96f];
    g_MainPanel.layer.cornerRadius = 12.0f;
    g_MainPanel.layer.borderWidth = 1.0f;
    g_MainPanel.layer.borderColor = [UIColor colorWithWhite:0.20f alpha:1.0f].CGColor;
    g_MainPanel.hidden = YES;

    UIPanGestureRecognizer *panelPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
    [g_MainPanel addGestureRecognizer:panelPan];

    CGFloat sideW = 160.0f;

    UIView *leftCol = [[UIView alloc] initWithFrame:CGRectMake(0, 0, sideW, panelH)];
    leftCol.backgroundColor = [UIColor colorWithRed:0.08f green:0.09f blue:0.12f alpha:1.0f];
    leftCol.layer.cornerRadius = 12.0f;
    leftCol.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner;
    [g_MainPanel addSubview:leftCol];

    UILabel *brandTitle = [[UILabel alloc] initWithFrame:CGRectMake(14, 14, sideW - 28, 22)];
    brandTitle.text = @"MOD & SCANNER";
    brandTitle.textColor = [UIColor whiteColor];
    brandTitle.font = [UIFont boldSystemFontOfSize:13];
    [leftCol addSubview:brandTitle];

    g_SearchField = [[UITextField alloc] initWithFrame:CGRectMake(12, 46, sideW - 24, 26)];
    g_SearchField.backgroundColor = [UIColor colorWithRed:0.12f green:0.14f blue:0.18f alpha:1.0f];
    g_SearchField.textColor = [UIColor whiteColor];
    g_SearchField.font = [UIFont systemFontOfSize:11];
    g_SearchField.placeholder = @"Lọc tên class...";
    g_SearchField.layer.cornerRadius = 6.0f;
    g_SearchField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 26)];
    g_SearchField.leftViewMode = UITextFieldViewModeAlways;
    g_SearchField.returnKeyType = UIReturnKeyDone;
    g_SearchField.delegate = self;
    [g_SearchField addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
    [leftCol addSubview:g_SearchField];

    NSArray<NSString *> *tabs = @[ @"Scanner & Mod", @"Log Offset", @"Chức Năng Mod", @"Trạng Thái" ];
    g_NavButtons = [NSMutableArray array];
    for (int i = 0; i < (int)tabs.count; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(10, 84 + i * 34.0f, sideW - 20, 28.0f);
        btn.tag = i;
        btn.layer.cornerRadius = 6.0f;
        [self applyButtonStyle:btn
                         title:tabs[i]
                    background:[UIColor clearColor]
                     textColor:[UIColor lightGrayColor]
                       leftPad:10
                          font:[UIFont systemFontOfSize:11.5f weight:UIFontWeightMedium]
                     alignment:UIControlContentHorizontalAlignmentLeft];
        [btn addTarget:self action:@selector(selectTab:) forControlEvents:UIControlEventTouchUpInside];
        [leftCol addSubview:btn];
        [g_NavButtons addObject:btn];
    }

    CGFloat rightX = sideW + 10.0f;
    CGFloat rightW = panelW - rightX - 10.0f;
    UIView *rightCol = [[UIView alloc] initWithFrame:CGRectMake(rightX, 10, rightW, panelH - 20)];
    [g_MainPanel addSubview:rightCol];

    UILabel *topHeader = [[UILabel alloc] initWithFrame:CGRectMake(4, 0, rightW - 120, 24)];
    topHeader.text = @"Auto Offset & Mod Controls";
    topHeader.textColor = [UIColor whiteColor];
    topHeader.font = [UIFont boldSystemFontOfSize:13.5f];
    [rightCol addSubview:topHeader];

    UIButton *scanNowBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    scanNowBtn.frame = CGRectMake(rightW - 118, -2, 86, 26);
    scanNowBtn.layer.cornerRadius = 6.0f;
    [self applyButtonStyle:scanNowBtn
                     title:@"Scan Now"
                background:[UIColor systemBlueColor]
                 textColor:[UIColor whiteColor]
                   leftPad:0
                      font:[UIFont boldSystemFontOfSize:11]
                 alignment:UIControlContentHorizontalAlignmentCenter];
    [scanNowBtn addTarget:self action:@selector(triggerScan) forControlEvents:UIControlEventTouchUpInside];
    [rightCol addSubview:scanNowBtn];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    closeBtn.frame = CGRectMake(rightW - 26, -2, 26, 26);
    closeBtn.layer.cornerRadius = 6.0f;
    [self applyButtonStyle:closeBtn
                     title:@"✕"
                background:[UIColor clearColor]
                 textColor:[UIColor lightGrayColor]
                   leftPad:0
                      font:[UIFont boldSystemFontOfSize:13]
                 alignment:UIControlContentHorizontalAlignmentCenter];
    [closeBtn addTarget:self action:@selector(toggleMainPanel) forControlEvents:UIControlEventTouchUpInside];
    [rightCol addSubview:closeBtn];

    g_SummaryLabel = [[UILabel alloc] initWithFrame:CGRectMake(4, 26, rightW - 8, 18)];
    g_SummaryLabel.text = g_LastScanSummary;
    g_SummaryLabel.textColor = [UIColor systemGreenColor];
    g_SummaryLabel.font = [UIFont fontWithName:@"Menlo-Bold" size:10] ?: [UIFont boldSystemFontOfSize:10];
    [rightCol addSubview:g_SummaryLabel];

    CGFloat cardTop = 48.0f;
    CGFloat cardH = rightCol.bounds.size.height - cardTop;
    CGFloat halfW = (rightW - 10.0f) * 0.5f;

    UIView *leftCard = [[UIView alloc] initWithFrame:CGRectMake(0, cardTop, halfW, cardH)];
    leftCard.backgroundColor = [UIColor colorWithRed:0.09f green:0.11f blue:0.14f alpha:1.0f];
    leftCard.layer.cornerRadius = 8.0f;
    leftCard.layer.borderWidth = 1.0f;
    leftCard.layer.borderColor = [UIColor colorWithWhite:0.18f alpha:1.0f].CGColor;
    [rightCol addSubview:leftCard];

    [self addSwitchRowTo:leftCard title:@"Mod Chức Năng 1" y:4 isOn:g_ModFeature1 action:@selector(toggleMod1:)];
    [self addSwitchRowTo:leftCard title:@"Mod Chức Năng 2" y:32 isOn:g_ModFeature2 action:@selector(toggleMod2:)];
    [self addSwitchRowTo:leftCard title:@"Mod Chức Năng 3" y:60 isOn:g_ModFeature3 action:@selector(toggleMod3:)];
    [self addSwitchRowTo:leftCard title:@"Chỉ Inst > 0" y:88 isOn:g_OnlyActiveInstances action:@selector(toggleOnlyActive:)];
    [self addSwitchRowTo:leftCard title:@"Tự Động Quét" y:116 isOn:g_AutoScanEnabled action:@selector(toggleAutoScan:)];
    [self addSwitchRowTo:leftCard title:@"Quét Field Offset" y:144 isOn:g_ScanFields action:@selector(toggleScanFields:)];
    [self addSwitchRowTo:leftCard title:@"Quét Method RVA" y:172 isOn:g_ScanMethods action:@selector(toggleScanMethods:)];

    UILabel *limitTitle = [[UILabel alloc] initWithFrame:CGRectMake(12, 202, 120, 16)];
    limitTitle.text = @"Giới hạn Class";
    limitTitle.textColor = [UIColor lightGrayColor];
    limitTitle.font = [UIFont systemFontOfSize:10.5f];
    [leftCard addSubview:limitTitle];

    g_LimitValueLabel = [[UILabel alloc] initWithFrame:CGRectMake(halfW - 60, 202, 48, 16)];
    g_LimitValueLabel.text = [NSString stringWithFormat:@"%d", g_ScanClassLimit];
    g_LimitValueLabel.textColor = [UIColor systemBlueColor];
    g_LimitValueLabel.font = [UIFont boldSystemFontOfSize:10.5f];
    g_LimitValueLabel.textAlignment = NSTextAlignmentRight;
    [leftCard addSubview:g_LimitValueLabel];

    UISlider *limitSlider = [[UISlider alloc] initWithFrame:CGRectMake(12, 220, halfW - 24, 20)];
    limitSlider.minimumValue = 40.0f;
    limitSlider.maximumValue = 500.0f;
    limitSlider.value = (float)g_ScanClassLimit;
    limitSlider.tintColor = [UIColor systemBlueColor];
    [limitSlider addTarget:self action:@selector(limitChanged:) forControlEvents:UIControlEventValueChanged];
    [leftCard addSubview:limitSlider];

    UIView *rightCard = [[UIView alloc] initWithFrame:CGRectMake(halfW + 10.0f, cardTop, halfW, cardH)];
    rightCard.backgroundColor = [UIColor colorWithRed:0.09f green:0.11f blue:0.14f alpha:1.0f];
    rightCard.layer.cornerRadius = 8.0f;
    rightCard.layer.borderWidth = 1.0f;
    rightCard.layer.borderColor = [UIColor colorWithWhite:0.18f alpha:1.0f].CGColor;
    [rightCol addSubview:rightCard];

    NSArray<NSString *> *modes = @[ @"Role/Mob", @"Combat", @"All" ];
    g_ModeButtons = [NSMutableArray array];
    CGFloat mBtnW = (halfW - 32.0f) / 3.0f;
    for (int m = 0; m < 3; m++) {
        UIButton *mb = [UIButton buttonWithType:UIButtonTypeCustom];
        mb.frame = CGRectMake(12 + m * (mBtnW + 4.0f), 10, mBtnW, 24);
        mb.tag = m;
        mb.layer.cornerRadius = 5.0f;
        [self applyButtonStyle:mb
                         title:modes[m]
                    background:[UIColor colorWithRed:0.14f green:0.16f blue:0.20f alpha:1.0f]
                     textColor:[UIColor lightGrayColor]
                       leftPad:0
                          font:[UIFont boldSystemFontOfSize:10]
                     alignment:UIControlContentHorizontalAlignmentCenter];
        [mb addTarget:self action:@selector(selectMode:) forControlEvents:UIControlEventTouchUpInside];
        [rightCard addSubview:mb];
        [g_ModeButtons addObject:mb];
    }

    g_OutputView = [[UITextView alloc] initWithFrame:CGRectMake(10, 42, halfW - 20, cardH - 52)];
    g_OutputView.backgroundColor = [UIColor colorWithRed:0.05f green:0.06f blue:0.08f alpha:1.0f];
    g_OutputView.textColor = [UIColor colorWithRed:0.65f green:0.95f blue:0.75f alpha:1.0f];
    g_OutputView.font = [UIFont fontWithName:@"Menlo" size:9.5f] ?: [UIFont systemFontOfSize:9.5f];
    g_OutputView.editable = NO;
    g_OutputView.layer.cornerRadius = 6.0f;
    g_OutputView.text = g_FoundOffsetsText;
    [rightCard addSubview:g_OutputView];

    [g_OverlayWin.rootViewController.view addSubview:g_MainPanel];
    [self refreshStyles];

    [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        if (g_AutoScanEnabled && g_MainPanel && !g_MainPanel.hidden) {
            [self triggerScan];
        }
    }];
}

- (void)addSwitchRowTo:(UIView *)parent title:(NSString *)title y:(CGFloat)y isOn:(BOOL)isOn action:(SEL)sel {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, y + 3, parent.bounds.size.width - 72, 18)];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:10.5f];
    [parent addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(parent.bounds.size.width - 30, y + 12);
    sw.transform = CGAffineTransformMakeScale(0.68f, 0.68f);
    sw.on = isOn;
    sw.onTintColor = [UIColor systemBlueColor];
    [sw addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [parent addSubview:sw];
}

- (void)refreshStyles {
    NSArray<NSString *> *tabs = @[ @"Scanner & Mod", @"Log Offset", @"Chức Năng Mod", @"Trạng Thái" ];
    for (UIButton *b in g_NavButtons) {
        BOOL active = (b.tag == g_CurrentTab);
        NSString *t = (b.tag >= 0 && b.tag < (NSInteger)tabs.count) ? tabs[b.tag] : @"";
        [self applyButtonStyle:b
                         title:t
                    background:(active ? [UIColor systemBlueColor] : [UIColor clearColor])
                     textColor:(active ? [UIColor whiteColor] : [UIColor lightGrayColor])
                       leftPad:10
                          font:[UIFont systemFontOfSize:11.5f weight:UIFontWeightMedium]
                     alignment:UIControlContentHorizontalAlignmentLeft];
    }

    NSArray<NSString *> *modes = @[ @"Role/Mob", @"Combat", @"All" ];
    for (UIButton *mb in g_ModeButtons) {
        BOOL active = (mb.tag == g_PriorityMode);
        NSString *mTitle = (mb.tag >= 0 && mb.tag < (NSInteger)modes.count) ? modes[mb.tag] : @"";
        [self applyButtonStyle:mb
                         title:mTitle
                    background:(active ? [UIColor systemBlueColor] : [UIColor colorWithRed:0.14f green:0.16f blue:0.20f alpha:1.0f])
                     textColor:(active ? [UIColor whiteColor] : [UIColor lightGrayColor])
                       leftPad:0
                          font:[UIFont boldSystemFontOfSize:10]
                     alignment:UIControlContentHorizontalAlignmentCenter];
    }
}

- (void)toggleMainPanel {
    [self buildMainPanelIfNeeded];
    g_MainPanel.hidden = !g_MainPanel.hidden;
    if (!g_MainPanel.hidden) {
        [g_OverlayWin.rootViewController.view bringSubviewToFront:g_MainPanel];
        [g_OverlayWin.rootViewController.view bringSubviewToFront:g_FabBtn];
        [self triggerScan];
    }
}

- (void)selectTab:(UIButton *)sender {
    g_CurrentTab = (int)sender.tag;
    [self refreshStyles];
}

- (void)selectMode:(UIButton *)sender {
    g_PriorityMode = (int)sender.tag;
    [self refreshStyles];
    [self triggerScan];
}

- (void)searchChanged:(UITextField *)sender {
    g_SearchKeyword = sender.text ?: @"";
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    [self triggerScan];
    return YES;
}

- (void)toggleMod1:(UISwitch *)sender { g_ModFeature1 = sender.isOn; }
- (void)toggleMod2:(UISwitch *)sender { g_ModFeature2 = sender.isOn; }
- (void)toggleMod3:(UISwitch *)sender { g_ModFeature3 = sender.isOn; }
- (void)toggleOnlyActive:(UISwitch *)sender { g_OnlyActiveInstances = sender.isOn; }
- (void)toggleAutoScan:(UISwitch *)sender { g_AutoScanEnabled = sender.isOn; }
- (void)toggleScanFields:(UISwitch *)sender { g_ScanFields = sender.isOn; }
- (void)toggleScanMethods:(UISwitch *)sender { g_ScanMethods = sender.isOn; }

- (void)limitChanged:(UISlider *)sender {
    g_ScanClassLimit = (int)sender.value;
    g_LimitValueLabel.text = [NSString stringWithFormat:@"%d", g_ScanClassLimit];
}

- (void)triggerScan {
    RunAutoFindOffsetsScan();
    if (g_TopBanner) {
        g_TopBanner.text = [NSString stringWithFormat:@" %@", g_ScanBannerStatus];
    }
    if (g_SummaryLabel) {
        g_SummaryLabel.text = g_LastScanSummary;
    }
    if (g_OutputView) {
        g_OutputView.text = g_FoundOffsetsText;
    }
}

@end

// ==========================================
// 4. KHỞI TẠO
// ==========================================
%ctor {
    @autoreleasepool {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[ModScannerMenu shared] setupMenu];
        });
    }
}
