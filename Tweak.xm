#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <stdint.h>
#import <stdbool.h>
#import "dobby.h"

#define UH_RVA_INPUT_UPDATE       0x7026EF8ULL
#define UH_RVA_AA_UPDATE          0x6EECA20ULL
#define UH_RVA_SPREAD_INTERPOLATE 0x24AEFD0ULL
#define UH_RVA_PROJ_SPAWN         0x2464760ULL
#define UH_RVA_PROJ_UPDATE_STATE  0x24646D4ULL

static volatile uint64_t g_updInputCount = 0;
static volatile uint64_t g_updAimAssistCount = 0;
static volatile uint64_t g_updSpreadCount = 0;
static volatile uint64_t g_updSpawnProjCount = 0;
static volatile int g_hookedCount = 0;
static volatile int g_lastHookRet = 0;
static uintptr_t g_gameBaseAddr = 0;
static NSString *g_targetImageName = @"NONE";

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
                if (strcasestr(name, "UnityFramework") != NULL) break;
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
        *outName = bestName ? ([[NSString stringWithUTF8String:bestName] lastPathComponent] ?: @"Binary") : @"Unknown";
    }
    return bestBase;
}

static void UHHookRVA(uint64_t rva, void *replaceFn, void **origFn) {
    if (!g_gameBaseAddr || rva == 0 || !replaceFn) return;
    uintptr_t targetAddr = g_gameBaseAddr + (uintptr_t)rva;
    int ret = DobbyHook((void *)targetAddr, replaceFn, origFn);
    g_lastHookRet = ret;
    if (ret == 0) {
        g_hookedCount++;
    }
}

static void (*orig_InputModel_Update)(void *instance, void *methodInfo) = NULL;
static void hooked_InputModel_Update(void *instance, void *methodInfo) {
    g_updInputCount++;
    if (orig_InputModel_Update) orig_InputModel_Update(instance, methodInfo);
}

static void (*orig_AimAssist_Update)(void *instance, void *gameState, int32_t entity, void *rawInput, void *methodInfo) = NULL;
static void hooked_AimAssist_Update(void *instance, void *gameState, int32_t entity, void *rawInput, void *methodInfo) {
    g_updAimAssistCount++;
    if (orig_AimAssist_Update) orig_AimAssist_Update(instance, gameState, entity, rawInput, methodInfo);
}

static void (*orig_WeaponSpread_Interpolate)(void *left, void *right, float interpolant, void *methodInfo) = NULL;
static void hooked_WeaponSpread_Interpolate(void *left, void *right, float interpolant, void *methodInfo) {
    g_updSpreadCount++;
    if (orig_WeaponSpread_Interpolate) orig_WeaponSpread_Interpolate(left, right, interpolant, methodInfo);
}

static void (*orig_ProjectileFactory_Spawn)(void *factory, const void *spawnEvent, void *methodInfo) = NULL;
static void hooked_ProjectileFactory_Spawn(void *factory, const void *spawnEvent, void *methodInfo) {
    g_updSpawnProjCount++;
    if (orig_ProjectileFactory_Spawn) orig_ProjectileFactory_Spawn(factory, spawnEvent, methodInfo);
}

static void (*orig_ProjectileFactory_UpdateState)(void *factory, void *gameState, const void *simTime, void *methodInfo) = NULL;
static void hooked_ProjectileFactory_UpdateState(void *factory, void *gameState, const void *simTime, void *methodInfo) {
    if (orig_ProjectileFactory_UpdateState) orig_ProjectileFactory_UpdateState(factory, gameState, simTime, methodInfo);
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
        }
    }
}
