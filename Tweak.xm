#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <stdint.h>
#import <stdbool.h>
#import "dobby.h"

// Bật/tắt từng RVA để tìm đúng hàm gây văng
#define ENABLE_HOOK_CVM_UPDATE        1   // 0x6BA05A4 (CharacterViewModel.Update)
#define ENABLE_HOOK_INPUT_UPDATE      0   // 0x7026EF8 (InputModel.Update)
#define ENABLE_HOOK_AA_UPDATE         0   // 0x6EECA20 (AimAssist.Update)
#define ENABLE_HOOK_SPREAD_INTERP     0   // 0x24AEFD0 (WeaponSpread.Interpolate)

#define UH_RVA_CVM_UPDATE             0x6BA05A4ULL
#define UH_RVA_INPUT_UPDATE           0x7026EF8ULL
#define UH_RVA_AA_UPDATE              0x6EECA20ULL
#define UH_RVA_SPREAD_INTERPOLATE     0x24AEFD0ULL

static volatile uint64_t g_cvmHits = 0;
static volatile uint64_t g_inputHits = 0;
static volatile uint64_t g_aaHits = 0;
static volatile uint64_t g_spreadHits = 0;
static volatile int g_hookOk = 0;
static volatile int g_lastHookStatus = -999;
static uintptr_t g_baseAddr = 0;
static NSString *g_baseName = @"None";

static uintptr_t UHFindTargetImage(NSString **outName) {
    uint32_t count = _dyld_image_count();
    uintptr_t firstHdr = 0;
    const char *firstName = NULL;

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        const struct mach_header *hdr = _dyld_get_image_header(i);
        if (!name || !hdr) continue;
        if (i == 0) {
            firstHdr = (uintptr_t)hdr;
            firstName = name;
        }
        if (strcasestr(name, "UnityFramework") != NULL) {
            if (outName) {
                *outName = [[NSString stringWithUTF8String:name] lastPathComponent] ?: @"UnityFramework";
            }
            return (uintptr_t)hdr;
        }
    }

    if (outName) {
        *outName = firstName ? ([[NSString stringWithUTF8String:firstName] lastPathComponent] ?: @"MainBinary") : @"None";
    }
    return firstHdr;
}

static void UHSafeHook(uint64_t rva, void *fn, void **orig) {
    if (!g_baseAddr || !rva || !fn) return;
    int st = DobbyHook((void *)(g_baseAddr + (uintptr_t)rva), fn, orig);
    g_lastHookStatus = st;
    if (st == 0) {
        g_hookOk++;
    }
}

// Dùng chữ ký tổng quát 6 tham số cho hàm instance arm64 để tránh thiếu tham số/MethodInfo
static void (*orig_CVM_Update)(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5) = NULL;
static void hooked_CVM_Update(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5) {
    g_cvmHits++;
    if (orig_CVM_Update) orig_CVM_Update(a0, a1, a2, a3, a4, a5);
}

static void (*orig_Input_Update)(void *a0, void *a1, void *a2, void *a3) = NULL;
static void hooked_Input_Update(void *a0, void *a1, void *a2, void *a3) {
    g_inputHits++;
    if (orig_Input_Update) orig_Input_Update(a0, a1, a2, a3);
}

static void (*orig_AA_Update)(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5) = NULL;
static void hooked_AA_Update(void *a0, void *a1, void *a2, void *a3, void *a4, void *a5) {
    g_aaHits++;
    if (orig_AA_Update) orig_AA_Update(a0, a1, a2, a3, a4, a5);
}

static void (*orig_Spread_Interp)(void *a0, void *a1, float a2, void *a3, void *a4) = NULL;
static void hooked_Spread_Interp(void *a0, void *a1, float a2, void *a3, void *a4) {
    g_spreadHits++;
    if (orig_Spread_Interp) orig_Spread_Interp(a0, a1, a2, a3, a4);
}

static UIViewController *UHTopViewControllerSafe(void) {
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return nil;
    UIWindow *targetWin = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]] &&
                scene.activationState == UISceneActivationStateForegroundActive) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                for (UIWindow *w in ws.windows) {
                    if (w.isKeyWindow) {
                        targetWin = w;
                        break;
                    }
                }
                if (!targetWin) targetWin = ws.windows.firstObject;
                break;
            }
        }
    }
    if (!targetWin) {
        targetWin = [UIApplication sharedApplication].keyWindow ?: [UIApplication sharedApplication].windows.firstObject;
    }
    UIViewController *vc = targetWin.rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    if (!vc || vc.isBeingPresented || vc.isBeingDismissed || [vc isKindOfClass:[UIAlertController class]]) {
        return nil;
    }
    return vc;
}

static void UHShowStatusIfSafe(void) {
    UIViewController *vc = UHTopViewControllerSafe();
    if (!vc) return;

    NSString *msg = [NSString stringWithFormat:
                     @"Base: %@ (0x%llx)\nHooks OK: %d (last=%d)\nCVM:%llu | Inp:%llu\nAA:%llu | Spr:%llu",
                     g_baseName, (unsigned long long)g_baseAddr,
                     g_hookOk, g_lastHookStatus,
                     (unsigned long long)g_cvmHits, (unsigned long long)g_inputHits,
                     (unsigned long long)g_aaHits, (unsigned long long)g_spreadHits];

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"KS Hook Monitor"
                                                             message:msg
                                                      preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleDefault handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

%ctor {
    @autoreleasepool {
        NSString *name = nil;
        g_baseAddr = UHFindTargetImage(&name);
        g_baseName = name ?: @"None";

        if (g_baseAddr != 0) {
#if ENABLE_HOOK_CVM_UPDATE
            UHSafeHook(UH_RVA_CVM_UPDATE, (void *)&hooked_CVM_Update, (void **)&orig_CVM_Update);
#endif
#if ENABLE_HOOK_INPUT_UPDATE
            UHSafeHook(UH_RVA_INPUT_UPDATE, (void *)&hooked_Input_Update, (void **)&orig_Input_Update);
#endif
#if ENABLE_HOOK_AA_UPDATE
            UHSafeHook(UH_RVA_AA_UPDATE, (void *)&hooked_AA_Update, (void **)&orig_AA_Update);
#endif
#if ENABLE_HOOK_SPREAD_INTERP
            UHSafeHook(UH_RVA_SPREAD_INTERPOLATE, (void *)&hooked_Spread_Interp, (void **)&orig_Spread_Interp);
#endif
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UHShowStatusIfSafe();
        });
    }
}
