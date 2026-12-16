#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <stdint.h>
#import <stdbool.h>
#import <math.h>
#import "dobby.h"

// ============================================================================
// 1. OFFSETS & RVAs CỦA URBAN HEAT
// ============================================================================
#define UH_RVA_PCM_GET_COUNT          0x6B9AE98ULL
#define UH_RVA_PCM_GET_CLIENT         0x6B9AEE4ULL
#define UH_RVA_PCM_GET_OBSERVED       0x6B9AEECULL
#define UH_RVA_PCM_FIND_VM            0x6B9B008ULL
#define UH_RVA_PCM_TRY_GET_IDX        0x6B9B1C4ULL

#define UH_OFF_PCM_MAP                0x40
#define UH_OFF_PCM_VIEW_MODELS        0x48
#define UH_OFF_PCM_INPUT_MODEL        0x58
#define UH_OFF_PCM_CLIENT_VM          0x68

#define UH_OFF_CVM_IS_CLIENT          0xC8
#define UH_OFF_CVM_IS_ALLY            0xC9
#define UH_OFF_CVM_LIFE               0x110
#define UH_OFF_CVM_DEATH              0x11C
#define UH_OFF_CVM_HEALTH_RULES       0x144
#define UH_OFF_CVM_DAMAGED_FRAME      0x150
#define UH_OFF_CVM_HEALED_FRAME       0x151
#define UH_OFF_CVM_HEALTH             0x154
#define UH_OFF_CVM_HEALTH_REGEN       0x15C
#define UH_OFF_CVM_EXTRA_HEALTH       0x164
#define UH_OFF_CVM_MAX_EXTRA_HEALTH   0x168
#define UH_OFF_CVM_CURRENT_AMMO       0x18C
#define UH_OFF_CVM_EYE_POS            0x1EC
#define UH_OFF_CVM_CENTER_POS         0x1F8
#define UH_OFF_CVM_PITCH_DEG          0x210
#define UH_OFF_CVM_YAW_DEG            0x214
#define UH_OFF_CVM_WEAPON_ROT         0x218
#define UH_OFF_CVM_CHAR_ROT           0x228

#define UH_RVA_INPUT_UPDATE           0x7026EF8ULL
#define UH_OFF_INPUT_RAW_NO_AA        0x194
#define UH_OFF_INPUT_ACCUM_ROT_DEG    0x1D8

#define UH_RVA_AA_UPDATE              0x6EECA20ULL
#define UH_OFF_AA_FOUND_TARGET        0x84
#define UH_OFF_AA_INFLUENCE_DEG       0xA4
#define UH_OFF_AA_TARGET_ENTITY       0xAC
#define UH_OFF_AA_TARGET_CENTER_WS    0xB4

#define UH_RVA_SPREAD_INTERPOLATE     0x24AEFD0ULL
#define UH_RVA_PROJ_SPAWN             0x2464760ULL
#define UH_RVA_PROJ_UPDATE_STATE      0x24646D4ULL

#define UH_RVA_RW_GET_INSTANCE        0x71C0D90ULL
#define UH_OFF_RW_ENTITIES            0x20
#define UH_OFF_RW_CAM_POS             0x30
#define UH_RVA_RE_GET_POS             0x71BD1A8ULL
#define UH_OFF_RE_IGNORE_OCCLUSION    0x28
#define UH_OFF_RE_IS_VISIBLE          0x59
#define UH_OFF_RE_IS_OCCLUDED         0x5A

// ============================================================================
// 2. KIỂU DỮ LIỆU & ĐỌC/GHI BỘ NHỚ AN TOÀN
// ============================================================================
typedef struct {
    float x;
    float y;
    float z;
} UHVec3;

typedef struct {
    float x;
    float y;
} UHVec2;

typedef struct {
    float x;
    float y;
    float z;
    float w;
} UHQuat;

typedef struct {
    float Current;
    float Max;
} UHHealth;

typedef struct {
    int32_t IsAliveChangedTick;
    uint8_t IsAlive;
    uint8_t pad[3];
} UHLifeInfo;

static volatile uint64_t g_updInputCount = 0;
static volatile uint64_t g_updAimAssistCount = 0;
static volatile uint64_t g_updSpreadCount = 0;
static volatile uint64_t g_updSpawnProjCount = 0;
static volatile int g_hookedCount = 0;
static volatile int g_lastHookRet = 0;
static NSString *g_engineStatus = @"Dobby(Static)";
static NSString *g_targetImageName = @"NONE";
static uintptr_t g_gameBaseAddr = 0;
static volatile uintptr_t g_lastClientVM = 0;
static volatile uintptr_t g_lastInputModel = 0;

static BOOL UHIsAlignedPtr(uintptr_t addr, size_t align) {
    if (!addr || align == 0) return NO;
    return (addr & (align - 1)) == 0;
}

static BOOL UHReadMem(uintptr_t src, void *dst, size_t size) {
    if (!src || !dst || size == 0) return NO;
    vm_size_t outSize = 0;
    kern_return_t kr = vm_read_overwrite(
        mach_task_self(),
        (vm_address_t)src,
        (vm_size_t)size,
        (vm_address_t)dst,
        &outSize
    );
    return (kr == KERN_SUCCESS && outSize == size) ? YES : NO;
}

static BOOL UHWriteMem(uintptr_t dst, const void *src, size_t size) {
    if (!dst || !src || size == 0) return NO;
    vm_address_t pageStart = trunc_page((vm_address_t)dst);
    vm_size_t pageLen = round_page((vm_address_t)dst + size) - pageStart;

    kern_return_t kr = vm_protect(mach_task_self(), pageStart, pageLen, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) return NO;

    vm_size_t outSize = 0;
    kr = vm_write(mach_task_self(), (vm_address_t)dst, (vm_offset_t)src, (mach_msg_type_number_t)size);
    (void)outSize;
    return (kr == KERN_SUCCESS) ? YES : NO;
}

static uintptr_t UHResolveGameBase(NSString **outName) {
    uint32_t count = _dyld_image_count();
    uintptr_t bestBase = 0;
    const char *bestName = NULL;

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (strcasestr(name, "UnityFramework") != NULL || strcasestr(name, "Urban") != NULL) {
            const struct mach_header *hdr = _dyld_get_image_header(i);
            if (hdr) {
                bestBase = (uintptr_t)hdr;
                bestName = name;
                if (strcasestr(name, "UnityFramework") != NULL) {
                    break;
                }
            }
        }
    }

    if (!bestBase && count > 0) {
        const struct mach_header *hdr = _dyld_get_image_header(0);
        if (hdr) {
            bestBase = (uintptr_t)hdr;
            bestName = _dyld_get_image_name(0);
        }
    }

    if (outName) {
        if (bestName) {
            NSString *full = [NSString stringWithUTF8String:bestName];
            *outName = [full lastPathComponent] ?: @"Binary";
        } else {
            *outName = @"Unknown";
        }
    }
    return bestBase;
}

static BOOL UHHookRVA(uint64_t rva, void *replaceFn, void **origFn) {
    if (!g_gameBaseAddr || rva == 0 || !replaceFn) return NO;
    uintptr_t targetAddr = g_gameBaseAddr + (uintptr_t)rva;
    int ret = DobbyHook((void *)targetAddr, replaceFn, origFn);
    g_lastHookRet = ret;
    if (ret == 0) {
        g_hookedCount++;
        return YES;
    }
    return NO;
}

// ============================================================================
// 3. TRẠNG THÁI TÍNH NĂNG MOD
// ============================================================================
static BOOL UHFlagEnabled(NSString *key);

static void UHApplyCharacterCheats(uintptr_t cvm) {
    if (!UHIsAlignedPtr(cvm, sizeof(void *))) return;

    uint8_t isClient = 0;
    if (!UHReadMem(cvm + UH_OFF_CVM_IS_CLIENT, &isClient, sizeof(isClient))) return;

    if (isClient) {
        g_lastClientVM = cvm;

        if (UHFlagEnabled(@"god_mode")) {
            UHHealth hp = {0};
            if (UHReadMem(cvm + UH_OFF_CVM_HEALTH, &hp, sizeof(hp))) {
                float targetMax = (hp.Max > 1.0f) ? hp.Max : 100.0f;
                if (hp.Current < targetMax || hp.Max != targetMax) {
                    hp.Current = targetMax;
                    hp.Max = targetMax;
                    UHWriteMem(cvm + UH_OFF_CVM_HEALTH, &hp, sizeof(hp));
                }
            }
            float extra = 100.0f;
            UHWriteMem(cvm + UH_OFF_CVM_EXTRA_HEALTH, &extra, sizeof(extra));
        }

        if (UHFlagEnabled(@"inf_ammo")) {
            int32_t ammo = 999;
            UHWriteMem(cvm + UH_OFF_CVM_CURRENT_AMMO, &ammo, sizeof(ammo));
        }
    } else {
        uint8_t isAlly = 0;
        UHReadMem(cvm + UH_OFF_CVM_IS_ALLY, &isAlly, sizeof(isAlly));
        if (!isAlly && UHFlagEnabled(@"esp_occlusion")) {
            uint8_t ignoreOcc = 1;
            uint8_t isVis = 1;
            uint8_t isOcc = 0;
            UHWriteMem(cvm + UH_OFF_CVM_LIFE + 0x4, &isVis, sizeof(isVis));
            (void)ignoreOcc;
            (void)isOcc;
        }
    }
}

// ============================================================================
// 4. CÁC HÀM HOOK THEO RVA CỦA URBAN HEAT
// ============================================================================
static void (*orig_InputModel_Update)(void *instance) = NULL;
static void hooked_InputModel_Update(void *instance) {
    g_updInputCount++;
    if (instance) {
        g_lastInputModel = (uintptr_t)instance;
        if (UHFlagEnabled(@"no_recoil")) {
            UHVec2 zeroRot = {0.0f, 0.0f};
            UHWriteMem((uintptr_t)instance + UH_OFF_INPUT_ACCUM_ROT_DEG, &zeroRot, sizeof(zeroRot));
        }
    }
    if (orig_InputModel_Update) {
        orig_InputModel_Update(instance);
    }
}

static void (*orig_AimAssist_Update)(void *instance, void *gameState, int32_t entity, void *rawInput) = NULL;
static void hooked_AimAssist_Update(void *instance, void *gameState, int32_t entity, void *rawInput) {
    g_updAimAssistCount++;
    if (instance && UHFlagEnabled(@"aim_assist")) {
        uint8_t found = 0;
        if (UHReadMem((uintptr_t)instance + UH_OFF_AA_FOUND_TARGET, &found, sizeof(found)) && found) {
            UHVec2 boost = {0.35f, 0.35f};
            UHWriteMem((uintptr_t)instance + UH_OFF_AA_INFLUENCE_DEG, &boost, sizeof(boost));
        }
    }
    if (orig_AimAssist_Update) {
        orig_AimAssist_Update(instance, gameState, entity, rawInput);
    }
}

static void (*orig_WeaponSpread_Interpolate)(void *left, void *right, float interpolant) = NULL;
static void hooked_WeaponSpread_Interpolate(void *left, void *right, float interpolant) {
    g_updSpreadCount++;
    if (UHFlagEnabled(@"no_spread") && left) {
        float zeroSpread = 0.0f;
        UHWriteMem((uintptr_t)left + 0x0, &zeroSpread, sizeof(zeroSpread));
        UHWriteMem((uintptr_t)left + 0x4, &zeroSpread, sizeof(zeroSpread));
    }
    if (orig_WeaponSpread_Interpolate) {
        orig_WeaponSpread_Interpolate(left, right, interpolant);
    }
}

static void (*orig_ProjectileFactory_Spawn)(void *factory, const void *spawnEvent) = NULL;
static void hooked_ProjectileFactory_Spawn(void *factory, const void *spawnEvent) {
    g_updSpawnProjCount++;
    if (g_lastClientVM) {
        UHApplyCharacterCheats(g_lastClientVM);
    }
    if (orig_ProjectileFactory_Spawn) {
        orig_ProjectileFactory_Spawn(factory, spawnEvent);
    }
}

static void (*orig_ProjectileFactory_UpdateState)(void *factory, void *gameState, const void *simTime) = NULL;
static void hooked_ProjectileFactory_UpdateState(void *factory, void *gameState, const void *simTime) {
    if (g_lastClientVM) {
        UHApplyCharacterCheats(g_lastClientVM);
    }
    if (orig_ProjectileFactory_UpdateState) {
        orig_ProjectileFactory_UpdateState(factory, gameState, simTime);
    }
}

// ============================================================================
// 5. LANDSCAPE MOD MENU ("UH")
// ============================================================================
@interface UrbanModController : UIViewController
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIScrollView *contentScroll;
@property (nonatomic, assign) NSInteger selectedTab;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *toggles;
@property (nonatomic, strong) NSTimer *refreshTimer;
- (void)refreshUI;
@end

static UrbanModController *g_modVC = nil;

static BOOL UHFlagEnabled(NSString *key) {
    if (!g_modVC || !key) return NO;
    return [g_modVC.toggles[key] boolValue];
}

@implementation UrbanModController

- (instancetype)init {
    self = [super init];
    if (self) {
        _selectedTab = 0;
        _toggles = [@{
            @"god_mode": @NO,
            @"inf_ammo": @NO,
            @"no_recoil": @NO,
            @"no_spread": @NO,
            @"aim_assist": @NO,
            @"esp_occlusion": @NO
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
    CGFloat menuW = MIN(480.0, w * 0.74);
    CGFloat menuH = MIN(310.0, h * 0.84);
    return CGRectMake((w - menuW) * 0.5, (h - menuH) * 0.5, menuW, menuH);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    UIView *panel = [[UIView alloc] initWithFrame:[self landscapeSafeFrame]];
    panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.88];
    panel.layer.cornerRadius = 12.0;
    panel.layer.borderWidth = 1.0;
    panel.layer.borderColor = [[UIColor colorWithRed:0.20 green:0.85 blue:0.45 alpha:0.85] CGColor];
    panel.clipsToBounds = YES;
    [self.view addSubview:panel];

    UILabel *titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 10, 170, 24)];
    titleLabel.text = @"UH MOD MENU";
    titleLabel.textColor = [UIColor colorWithRed:0.30 green:0.95 blue:0.55 alpha:1.0];
    titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [panel addSubview:titleLabel];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(186, 10, panel.bounds.size.width - 200, 24)];
    self.statusLabel.textAlignment = NSTextAlignmentRight;
    self.statusLabel.textColor = [UIColor lightGrayColor];
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    [panel addSubview:self.statusLabel];

    NSArray<NSString *> *tabs = @[@"GAME", @"AIM / GUN", @"INFO"];
    for (NSUInteger i = 0; i < tabs.count; i++) {
        UIButton *tabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        tabBtn.frame = CGRectMake(16 + i * 102, 40, 94, 28);
        [tabBtn setTitle:tabs[i] forState:UIControlStateNormal];
        tabBtn.tag = (NSInteger)i;
        [tabBtn addTarget:self action:@selector(onTabTapped:) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:tabBtn];
    }

    self.contentScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(16, 74, panel.bounds.size.width - 32, panel.bounds.size.height - 86)];
    [panel addSubview:self.contentScroll];

    [self rebuildTabContent];
    [self refreshUI];

    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                     target:self
                                                   selector:@selector(refreshUI)
                                                   userInfo:nil
                                                    repeats:YES];
}

- (void)dealloc {
    [self.refreshTimer invalidate];
}

- (void)onTabTapped:(UIButton *)sender {
    self.selectedTab = sender.tag;
    [self rebuildTabContent];
    [self refreshUI];
}

- (void)rebuildTabContent {
    for (UIView *sub in [self.contentScroll.subviews copy]) {
        [sub removeFromSuperview];
    }

    if (self.selectedTab == 2) {
        UILabel *info = [[UILabel alloc] initWithFrame:CGRectMake(0, 4, self.contentScroll.bounds.size.width, 190)];
        info.numberOfLines = 0;
        info.textColor = [UIColor whiteColor];
        info.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
        info.text = [NSString stringWithFormat:
                     @"Engine: %@ (Hooks: %d, ret:%d)\nImage: %@ (0x%llx)\nInputUpd: %llu | AA: %llu\nSpread: %llu | Proj: %llu\nClientVM: 0x%llx",
                     g_engineStatus,
                     g_hookedCount,
                     g_lastHookRet,
                     g_targetImageName,
                     (unsigned long long)g_gameBaseAddr,
                     (unsigned long long)g_updInputCount,
                     (unsigned long long)g_updAimAssistCount,
                     (unsigned long long)g_updSpreadCount,
                     (unsigned long long)g_updSpawnProjCount,
                     (unsigned long long)g_lastClientVM];
        [self.contentScroll addSubview:info];
        self.contentScroll.contentSize = CGSizeMake(self.contentScroll.bounds.size.width, 200);
        return;
    }

    NSArray<NSArray<NSString *> *> *items = nil;
    if (self.selectedTab == 0) {
        items = @[
            @[@"God Mode (Health +0x154)", @"god_mode"],
            @[@"Infinite Ammo (+0x18C)", @"inf_ammo"],
            @[@"ESP Occlusion Bypass", @"esp_occlusion"]
        ];
    } else {
        items = @[
            @[@"No Recoil (RotDeg +0x1D8)", @"no_recoil"],
            @[@"No Bullet Spread (0x24AEFD0)", @"no_spread"],
            @[@"Aim Assist Boost (0x6EECA20)", @"aim_assist"]
        ];
    }

    CGFloat y = 2;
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
        y += 38;
    }

    self.contentScroll.contentSize = CGSizeMake(self.contentScroll.bounds.size.width, MAX(y, self.contentScroll.bounds.size.height));
}

- (void)onToggleTapped:(UIButton *)sender {
    NSString *key = sender.accessibilityIdentifier;
    if (!key) return;
    BOOL current = [self.toggles[key] boolValue];
    self.toggles[key] = @(!current);
    if (g_lastClientVM) {
        UHApplyCharacterCheats(g_lastClientVM);
    }
    [self rebuildTabContent];
}

- (void)refreshUI {
    self.statusLabel.text = [NSString stringWithFormat:@"H:%d | ret:%d | Upd:%llu",
                             g_hookedCount,
                             g_lastHookRet,
                             (unsigned long long)(g_updInputCount + g_updAimAssistCount)];
    if (self.selectedTab == 2) {
        [self rebuildTabContent];
    }
}

@end

// ============================================================================
// 6. OVERLAY WINDOW & KHỞI TẠO (%ctor)
// ============================================================================
static UIWindow *g_modWindow = nil;
static BOOL g_menuVisible = NO;

static void UHEnsureModWindow(void) {
    if (g_modWindow) return;

    CGRect bounds = [UIScreen mainScreen].bounds;
    CGFloat w = MAX(bounds.size.width, bounds.size.height);
    CGFloat h = MIN(bounds.size.width, bounds.size.height);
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

static void UHToggleModMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UHEnsureModWindow();
        g_menuVisible = !g_menuVisible;
        g_modWindow.hidden = !g_menuVisible;
        if (g_menuVisible) {
            [g_modWindow makeKeyAndVisible];
            [g_modVC refreshUI];
        }
    });
}

%ctor {
    @autoreleasepool {
        NSString *imgName = nil;
        g_gameBaseAddr = UHResolveGameBase(&imgName);
        g_targetImageName = imgName ?: @"Unknown";

        if (g_gameBaseAddr != 0) {
            UHHookRVA(UH_RVA_INPUT_UPDATE, (void *)&hooked_InputModel_Update, (void **)&orig_InputModel_Update);
            UHHookRVA(UH_RVA_AA_UPDATE, (void *)&hooked_AimAssist_Update, (void **)&orig_AimAssist_Update);
            UHHookRVA(UH_RVA_SPREAD_INTERPOLATE, (void *)&hooked_WeaponSpread_Interpolate, (void **)&orig_WeaponSpread_Interpolate);
            UHHookRVA(UH_RVA_PROJ_SPAWN, (void *)&hooked_ProjectileFactory_Spawn, (void **)&orig_ProjectileFactory_Spawn);
            UHHookRVA(UH_RVA_PROJ_UPDATE_STATE, (void *)&hooked_ProjectileFactory_UpdateState, (void **)&orig_ProjectileFactory_UpdateState);
        } else {
            g_engineStatus = @"BaseNotFound";
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UHToggleModMenu();
        });
    }
}
