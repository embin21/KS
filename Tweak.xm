#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>
#import "dobby.h"

// Tắt hết hook RVA để kiểm tra xem văng sau 2s có phải do hook hay do màn load/game
#define UH_HOOK_CVM       0
#define UH_HOOK_INPUT     0
#define UH_HOOK_AA        0
#define UH_HOOK_SPREAD    0

#define UH_RVA_CVM        0x6BA05A4ULL
#define UH_RVA_INPUT      0x7026EF8ULL
#define UH_RVA_AA         0x6EECA20ULL
#define UH_RVA_SPREAD     0x24AEFD0ULL

static volatile uint64_t g_cvmHits = 0;
static volatile uint64_t g_inputHits = 0;
static volatile uint64_t g_aaHits = 0;
static volatile uint64_t g_spreadHits = 0;

static volatile int g_retCVM = -999;
static volatile int g_retInput = -999;
static volatile int g_retAA = -999;
static volatile int g_retSpread = -999;

static volatile BOOL g_hooksInstalled = NO;
static uintptr_t g_gameBase = 0;
static char g_gameImgName[128] = "NONE";

static void (*orig_CVM)(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) = NULL;
static void hooked_CVM(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) {
    g_cvmHits++;
    if (orig_CVM) orig_CVM(a0, a1, a2, a3, a4, a5, a6, a7);
}

static void (*orig_Input)(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) = NULL;
static void hooked_Input(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) {
    g_inputHits++;
    if (orig_Input) orig_Input(a0, a1, a2, a3, a4, a5, a6, a7);
}

static void (*orig_AA)(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) = NULL;
static void hooked_AA(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) {
    g_aaHits++;
    if (orig_AA) orig_AA(a0, a1, a2, a3, a4, a5, a6, a7);
}

static void (*orig_Spread)(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) = NULL;
static void hooked_Spread(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) {
    g_spreadHits++;
    if (orig_Spread) orig_Spread(a0, a1, a2, a3, a4, a5, a6, a7);
}

static void UHInstallHooksOnce(uintptr_t base, const char *path) {
    if (g_hooksInstalled || !base) return;
    g_hooksInstalled = YES;
    g_gameBase = base;

    if (path) {
        const char *slash = strrchr(path, '/');
        const char *shortName = slash ? (slash + 1) : path;
        strlcpy(g_gameImgName, shortName, sizeof(g_gameImgName));
    }

#if UH_HOOK_CVM
    g_retCVM = DobbyHook((void *)(base + (uintptr_t)UH_RVA_CVM), (void *)&hooked_CVM, (void **)&orig_CVM);
#endif
#if UH_HOOK_INPUT
    g_retInput = DobbyHook((void *)(base + (uintptr_t)UH_RVA_INPUT), (void *)&hooked_Input, (void **)&orig_Input);
#endif
#if UH_HOOK_AA
    g_retAA = DobbyHook((void *)(base + (uintptr_t)UH_RVA_AA), (void *)&hooked_AA, (void **)&orig_AA);
#endif
#if UH_HOOK_SPREAD
    g_retSpread = DobbyHook((void *)(base + (uintptr_t)UH_RVA_SPREAD), (void *)&hooked_Spread, (void **)&orig_Spread);
#endif
}

static void UHOnDyldImageAdded(const struct mach_header *mh, intptr_t slide) {
    (void)slide;
    if (!mh || g_hooksInstalled) return;

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (_dyld_get_image_header(i) == mh) {
            const char *name = _dyld_get_image_name(i);
            if (name && strcasestr(name, "UnityFramework") != NULL) {
                UHInstallHooksOnce((uintptr_t)mh, name);
                return;
            }
        }
    }
}

static UIViewController *UHGetSafeTopVC(void) {
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return nil;
    UIWindow *win = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive) {
                win = ((UIWindowScene *)s).windows.firstObject;
                break;
            }
        }
    }
    if (!win) win = [UIApplication sharedApplication].windows.firstObject;
    UIViewController *vc = win.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    if (!vc || vc.isBeingPresented || vc.isBeingDismissed || [vc isKindOfClass:[UIAlertController class]]) return nil;
    return vc;
}

static void UHShowMonitorAlert(void) {
    UIViewController *vc = UHGetSafeTopVC();
    if (!vc) return;

    NSString *msg = [NSString stringWithFormat:
                     @"Img: %s\nBase: 0x%llx\nret: %d/%d/%d/%d\nCVM:%llu Inp:%llu AA:%llu Spr:%llu",
                     g_gameImgName, (unsigned long long)g_gameBase,
                     g_retCVM, g_retInput, g_retAA, g_retSpread,
                     (unsigned long long)g_cvmHits, (unsigned long long)g_inputHits,
                     (unsigned long long)g_aaHits, (unsigned long long)g_spreadHits];

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"KS Hook Check"
                                                             message:msg
                                                      preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

%ctor {
    @autoreleasepool {
        _dyld_register_func_for_add_image(&UHOnDyldImageAdded);

        if (!g_hooksInstalled) {
            uint32_t count = _dyld_image_count();
            for (uint32_t i = 0; i < count; i++) {
                const char *name = _dyld_get_image_name(i);
                const struct mach_header *hdr = _dyld_get_image_header(i);
                if (name && hdr && strcasestr(name, "UnityFramework") != NULL) {
                    UHInstallHooksOnce((uintptr_t)hdr, name);
                    break;
                }
            }
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UHShowMonitorAlert();
        });
    }
}
