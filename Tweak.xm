#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <stdint.h>
#import <stdbool.h>
#import "dobby.h"

// RVA & Offset theo dữ liệu Urban Heat
#define UH_RVA_CVM_UPDATE          0x6BA05A4ULL
#define UH_RVA_INPUT_UPDATE        0x7026EF8ULL
#define UH_RVA_AA_UPDATE           0x6EECA20ULL
#define UH_RVA_SPREAD_INTERPOLATE  0x24AEFD0ULL

#define UH_OFF_PCM_VIEW_MODELS     0x48
#define UH_OFF_PCM_CLIENT_VM       0x68

#define UH_OFF_CVM_IS_CLIENT       0xC8
#define UH_OFF_CVM_IS_ALLY         0xC9
#define UH_OFF_CVM_HEALTH          0x154
#define UH_OFF_CVM_EXTRA_HEALTH    0x164
#define UH_OFF_CVM_AMMO            0x18C
#define UH_OFF_INPUT_ACCUM_ROT     0x1D8
#define UH_OFF_AA_FOUND_TARGET     0x84
#define UH_OFF_AA_INFLUENCE_DEG    0xA4

typedef struct {
    float Current;
    float Max;
} UHHealth;

typedef struct {
    float x;
    float y;
} UHVec2;

static volatile uint64_t g_cvmUpdateCount = 0;
static volatile uint64_t g_inputUpdateCount = 0;
static volatile int g_hookCount = 0;
static volatile int g_lastRet = 0;
static uintptr_t g_gameBase = 0;
static volatile uintptr_t g_lastPCM = 0;
static volatile uintptr_t g_lastClientVM = 0;
static NSString *g_engineLabel = @"NONE";

static BOOL UHValidPtr(uintptr_t ptr) {
    return (ptr >= 0x100000000ULL && ptr < 0x2000000000ULL && (ptr & 0x7ULL) == 0);
}

static BOOL UHRead(uintptr_t addr, void *outBuf, size_t len) {
    if (!UHValidPtr(addr) || !outBuf || len == 0) return NO;
    vm_size_t outSize = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)addr, len, (vm_address_t)outBuf, &outSize);
    return (kr == KERN_SUCCESS && outSize == len);
}

static BOOL UHWrite(uintptr_t addr, const void *inBuf, size_t len) {
    if (!UHValidPtr(addr) || !inBuf || len == 0) return NO;
    vm_address_t pageStart = trunc_page((vm_address_t)addr);
    vm_size_t pageLen = round_page((vm_address_t)addr + len) - pageStart;
    if (vm_protect(mach_task_self(), pageStart, pageLen, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
        return NO;
    }
    return (vm_write(mach_task_self(), (vm_address_t)addr, (vm_offset_t)inBuf, (mach_msg_type_number_t)len) == KERN_SUCCESS);
}

static uintptr_t UHFindGameBase(void) {
    uint32_t n = _dyld_image_count();
    uintptr_t fallback = 0;
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        const struct mach_header *hdr = _dyld_get_image_header(i);
        if (!name || !hdr) continue;
        if (i == 0) fallback = (uintptr_t)hdr;
        if (strcasestr(name, "UnityFramework") != NULL) {
            return (uintptr_t)hdr;
        }
    }
    return fallback;
}

static void UHHook(uint64_t rva, void *replaceFn, void **origFn) {
    if (!g_gameBase || !rva || !replaceFn) return;
    int ret = DobbyHook((void *)(g_gameBase + (uintptr_t)rva), replaceFn, origFn);
    g_lastRet = ret;
    if (ret == 0) {
        g_hookCount++;
        g_engineLabel = @"Dobby(Static)";
    }
}

// Menu state
static BOOL g_godMode = NO;
static BOOL g_infAmmo = NO;
static BOOL g_noRecoil = NO;
static BOOL g_noSpread = NO;
static BOOL g_aimAssist = NO;

static void UHApplyPlayerMods(uintptr_t cvm) {
    if (!UHValidPtr(cvm)) return;
    uint8_t isClient = 0;
    if (!UHRead(cvm + UH_OFF_CVM_IS_CLIENT, &isClient, sizeof(isClient)) || !isClient) return;

    g_lastClientVM = cvm;
    if (g_godMode) {
        UHHealth hp = {0};
        if (UHRead(cvm + UH_OFF_CVM_HEALTH, &hp, sizeof(hp))) {
            float maxVal = (hp.Max > 1.0f) ? hp.Max : 100.0f;
            hp.Current = maxVal;
            hp.Max = maxVal;
            UHWrite(cvm + UH_OFF_CVM_HEALTH, &hp, sizeof(hp));
        }
        float extra = 100.0f;
        UHWrite(cvm + UH_OFF_CVM_EXTRA_HEALTH, &extra, sizeof(extra));
    }
    if (g_infAmmo) {
        int32_t ammo = 999;
        UHWrite(cvm + UH_OFF_CVM_AMMO, &ammo, sizeof(ammo));
    }
}

// CharacterViewModel.Update(GameState, Entity, ref RawInput, PlayerCollectionModel)
static void (*orig_CVM_Update)(void *self, void *gameState, int32_t entity, void *rawInput, void *pcm, void *methodInfo) = NULL;
static void hooked_CVM_Update(void *self, void *gameState, int32_t entity, void *rawInput, void *pcm, void *methodInfo) {
    g_cvmUpdateCount++;
    if (UHValidPtr((uintptr_t)pcm)) {
        g_lastPCM = (uintptr_t)pcm;
        uintptr_t clientVM = 0;
        if (UHRead((uintptr_t)pcm + UH_OFF_PCM_CLIENT_VM, &clientVM, sizeof(clientVM)) && UHValidPtr(clientVM)) {
            g_lastClientVM = clientVM;
        }
    }
    if (UHValidPtr((uintptr_t)self)) {
        UHApplyPlayerMods((uintptr_t)self);
    }
    if (orig_CVM_Update) {
        orig_CVM_Update(self, gameState, entity, rawInput, pcm, methodInfo);
    }
}

static void (*orig_Input_Update)(void *self, void *methodInfo) = NULL;
static void hooked_Input_Update(void *self, void *methodInfo) {
    g_inputUpdateCount++;
    if (g_noRecoil && UHValidPtr((uintptr_t)self)) {
        UHVec2 zero = {0.0f, 0.0f};
        UHWrite((uintptr_t)self + UH_OFF_INPUT_ACCUM_ROT, &zero, sizeof(zero));
    }
    if (orig_Input_Update) orig_Input_Update(self, methodInfo);
}

static void (*orig_Spread_Interpolate)(void *left, void *right, float t, void *methodInfo) = NULL;
static void hooked_Spread_Interpolate(void *left, void *right, float t, void *methodInfo) {
    if (g_noSpread && UHValidPtr((uintptr_t)left)) {
        float zero = 0.0f;
        UHWrite((uintptr_t)left + 0x0, &zero, sizeof(zero));
        UHWrite((uintptr_t)left + 0x4, &zero, sizeof(zero));
    }
    if (orig_Spread_Interpolate) orig_Spread_Interpolate(left, right, t, methodInfo);
}

static void (*orig_AA_Update)(void *self, void *gameState, int32_t entity, void *rawInput, void *methodInfo) = NULL;
static void hooked_AA_Update(void *self, void *gameState, int32_t entity, void *rawInput, void *methodInfo) {
    if (g_aimAssist && UHValidPtr((uintptr_t)self)) {
        uint8_t found = 0;
        if (UHRead((uintptr_t)self + UH_OFF_AA_FOUND_TARGET, &found, sizeof(found)) && found) {
            UHVec2 boost = {0.35f, 0.35f};
            UHWrite((uintptr_t)self + UH_OFF_AA_INFLUENCE_DEG, &boost, sizeof(boost));
        }
    }
    if (orig_AA_Update) orig_AA_Update(self, gameState, entity, rawInput, methodInfo);
}

// Menu overlay (cố định ngang)
@interface UHMenuVC : UIViewController
@property (nonatomic, strong) UILabel *statsLabel;
@end

@implementation UHMenuVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    CGRect b = [UIScreen mainScreen].bounds;
    CGFloat w = MAX(b.size.width, b.size.height);
    CGFloat h = MIN(b.size.width, b.size.height);
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake((w - 420) * 0.5, (h - 260) * 0.5, 420, 260)];
    box.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.88];
    box.layer.cornerRadius = 10.0;
    box.layer.borderWidth = 1.0;
    box.layer.borderColor = [UIColor greenColor].CGColor;
    [self.view addSubview:box];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(14, 10, 180, 22)];
    title.text = @"UH MENU";
    title.textColor = [UIColor greenColor];
    title.font = [UIFont boldSystemFontOfSize:15];
    [box addSubview:title];

    self.statsLabel = [[UILabel alloc] initWithFrame:CGRectMake(14, 34, 392, 34)];
    self.statsLabel.textColor = [UIColor whiteColor];
    self.statsLabel.numberOfLines = 2;
    self.statsLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    [box addSubview:self.statsLabel];

    NSArray *rows = @[
        @[@"God Mode", @1],
        @[@"Inf Ammo", @2],
        @[@"No Recoil", @3],
        @[@"No Spread", @4],
        @[@"Aim Assist", @5]
    ];
    for (NSUInteger i = 0; i < rows.count; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = CGRectMake(14, 74 + i * 34, 240, 30);
        btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        btn.tag = [rows[i][1] integerValue];
        [btn addTarget:self action:@selector(toggleOpt:) forControlEvents:UIControlEventTouchUpInside];
        [self updateBtnTitle:btn name:rows[i][0]];
        [box addSubview:btn];
    }

    [self refreshStats];
}

- (void)updateBtnTitle:(UIButton *)btn name:(NSString *)name {
    BOOL on = NO;
    if (btn.tag == 1) on = g_godMode;
    else if (btn.tag == 2) on = g_infAmmo;
    else if (btn.tag == 3) on = g_noRecoil;
    else if (btn.tag == 4) on = g_noSpread;
    else if (btn.tag == 5) on = g_aimAssist;
    [btn setTitle:[NSString stringWithFormat:@"%@ : %@", name, on ? @"ON" : @"OFF"] forState:UIControlStateNormal];
    [btn setTitleColor:(on ? [UIColor greenColor] : [UIColor whiteColor]) forState:UIControlStateNormal];
}

- (void)toggleOpt:(UIButton *)btn {
    NSString *name = @"";
    if (btn.tag == 1) { g_godMode = !g_godMode; name = @"God Mode"; }
    else if (btn.tag == 2) { g_infAmmo = !g_infAmmo; name = @"Inf Ammo"; }
    else if (btn.tag == 3) { g_noRecoil = !g_noRecoil; name = @"No Recoil"; }
    else if (btn.tag == 4) { g_noSpread = !g_noSpread; name = @"No Spread"; }
    else if (btn.tag == 5) { g_aimAssist = !g_aimAssist; name = @"Aim Assist"; }
    [self updateBtnTitle:btn name:name];
    [self refreshStats];
}

- (void)refreshStats {
    self.statsLabel.text = [NSString stringWithFormat:@"%@ (H:%d ret:%d) | CVM:%llu Inp:%llu\nPCM:0x%llx CVM:0x%llx",
                            g_engineLabel, g_hookCount, g_lastRet,
                            (unsigned long long)g_cvmUpdateCount, (unsigned long long)g_inputUpdateCount,
                            (unsigned long long)g_lastPCM, (unsigned long long)g_lastClientVM];
}
@end

static UIWindow *g_win = nil;
static UHMenuVC *g_vc = nil;

static void UHShowMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_win) {
            CGRect b = [UIScreen mainScreen].bounds;
            CGRect frame = CGRectMake(0, 0, MAX(b.size.width, b.size.height), MIN(b.size.width, b.size.height));
            if (@available(iOS 13.0, *)) {
                for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
                    if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive) {
                        g_win = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s];
                        break;
                    }
                }
            }
            if (!g_win) g_win = [[UIWindow alloc] initWithFrame:frame];
            g_win.frame = frame;
            g_win.windowLevel = UIWindowLevelAlert + 100;
            g_win.backgroundColor = [UIColor clearColor];
            g_vc = [[UHMenuVC alloc] init];
            g_win.rootViewController = g_vc;
        }
        g_win.hidden = NO;
        [g_win makeKeyAndVisible];
        [g_vc refreshStats];
    });
}

%ctor {
    @autoreleasepool {
        g_gameBase = UHFindGameBase();
        if (g_gameBase) {
            UHHook(UH_RVA_CVM_UPDATE, (void *)&hooked_CVM_Update, (void **)&orig_CVM_Update);
            UHHook(UH_RVA_INPUT_UPDATE, (void *)&hooked_Input_Update, (void **)&orig_Input_Update);
            UHHook(UH_RVA_SPREAD_INTERPOLATE, (void *)&hooked_Spread_Interpolate, (void **)&orig_Spread_Interpolate);
            UHHook(UH_RVA_AA_UPDATE, (void *)&hooked_AA_Update, (void **)&orig_AA_Update);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UHShowMenu();
        });
    }
}
