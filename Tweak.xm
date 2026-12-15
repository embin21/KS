#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
#import <mach/vm_region.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <sys/utsname.h>
#import <unistd.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <stdarg.h>
#import <dlfcn.h>
#import <objc/runtime.h>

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
// 0. CẤU HÌNH, RVA & TRẠNG THÁI CHỨC NĂNG
// ============================================================================
typedef struct {
    float x, y, z;
} IpkVec3;

typedef struct {
    float m[4][4];
} IpkMat4;

typedef struct {
    const char *label;
    uint64_t rva;
    const char *group;
} IpkRvaEntry;

static const IpkRvaEntry kUrbanHeatRvas[] = {
    { "PlayerCollection.get_Count",         0x6B9AE98ULL, "ESP" },
    { "PlayerCollection.get_ClientPlayer",  0x6B9AEE4ULL, "ESP" },
    { "PlayerCollection.get_ObservedPlayer",0x6B9AEEECULL, "ESP" },
    { "CharacterViewModel.get_FeetPos",     0x6B9F0F4ULL, "ESP" },
    { "CharacterViewModel.Update",          0x6BA05A4ULL, "ESP" },
    { "CharacterViewModel.UpdateWeapons",   0x6BA125CULL, "ESP" },
    { "CharacterViewModel.UpdateDamageProj",0x6BA2B84ULL, "AIM" },
    { "RenderCameraView..ctor",             0x7154398ULL, "CAM" },
    { "PlayersView..ctor",                  0x6AE7070ULL, "ESP" },
    { "Camera.get_main",                    0x8475AA0ULL, "CAM" },
    { "Camera.get_fieldOfView",             0x847222CULL, "CAM" },
    { "Camera.set_fieldOfView",             0x8472318ULL, "CAM" },
    { "Camera.get_worldToCameraMatrix",     0x84749DCULL, "CAM" },
    { "Camera.get_projectionMatrix",        0x8474C20ULL, "CAM" },
    { "Camera.WorldToScreenPoint",          0x8475248ULL, "ESP" },
    { "TransformToScreen",                  0x7153C4CULL, "ESP" },
    { "SetPositionAndRotation",             0x7153E8CULL, "CAM" },
    { "Transform.get_position",             0x84E18DCULL, "ESP" },
    { "Transform.LookAt",                   0x84E3538ULL, "AIM" },
    { "RenderWorld.DistanceToCamera",       0x71C10F8ULL, "ESP" },
    { "RenderWorld.Cull",                   0x71C1198ULL, "ESP" },
    { "RenderWorld.IsPointVisibleThisFrame",0x71C0FD8ULL, "ESP" },
    { "RenderEntity.get_Position",          0x71BD1A8ULL, "ESP" },
    { "RenderEntity.get_Bounds",            0x71BED70ULL, "ESP" },
    { "RenderEntity.get_IsVisible",         0x71BED14ULL, "ESP" },
    { "IsPlayerVisible",                    0x6BF395CULL, "ESP" },
    { "IsVisible(from,to,mask)",            0x6BF406CULL, "ESP" },
    { "Raycast",                            0x6B62970ULL, "AIM" },
    { "InputModel.Update",                  0x7026EF8ULL, "AIM" },
    { "InputModel.GetCurrentAdsState",      0x70288F4ULL, "AIM" },
    { "InputModel.GetInputAimSensitivity",  0x7028B58ULL, "AIM" },
    { "AimAssist.Update",                   0x6EECA20ULL, "AIM" },
    { "AimAssist.FindTarget",               0x6EECFB4ULL, "AIM" },
    { "AimAssist.CheckEntityValidTarget",   0x6EEE5CCULL, "AIM" },
    { "AimAssist.GetCorrectionDeg",         0x6EEDE08ULL, "AIM" },
    { "AimAssist.GetAutoAimCorrectionDeg",  0x6EEDC34ULL, "AIM" },
    { "AimAssist.ApplyAutoAimIfNeeded",     0x6EEE154ULL, "AIM" },
    { "Spread.Interpolate",                 0x24AEFD0ULL, "AIM" },
    { "Weapon.InterruptFire",               0x2480B10ULL, "AIM" }
};
static const size_t kUrbanHeatRvaCount = sizeof(kUrbanHeatRvas) / sizeof(kUrbanHeatRvas[0]);

static BOOL g_optEspPlayer       = NO;
static BOOL g_optEspBounds       = NO;
static BOOL g_optEspVisOnly      = NO;
static BOOL g_optAimAssist       = NO;
static BOOL g_optAimRecoilSpread = NO;
static BOOL g_optCamW2S          = NO;
static BOOL g_optCamFov          = NO;
static BOOL g_optCfgEnemyOnly    = YES;
static float g_targetFovDeg      = 85.0f;
static NSString *g_cfgStatusMsg  = @"Config ready";

static volatile uintptr_t g_livePlayerCollection = 0;
static volatile uintptr_t g_liveGameState        = 0;
static volatile uintptr_t g_liveRenderCameraView = 0;
static volatile uintptr_t g_liveInputModel       = 0;
static volatile uintptr_t g_liveAimAssistModule  = 0;
static volatile uint64_t  g_updTickCount       = 0;
static volatile uint64_t  g_aimTickCount       = 0;
static volatile uint64_t  g_camTickCount       = 0;
static volatile BOOL      g_hooksInstalled     = NO;

static NSString *const kIpkPrefEspPlayer    = @"ipkill21.v2.esp_player";
static NSString *const kIpkPrefEspBounds    = @"ipkill21.v2.esp_bounds";
static NSString *const kIpkPrefEspVisOnly   = @"ipkill21.v2.esp_vis_only";
static NSString *const kIpkPrefAimAssist    = @"ipkill21.v2.aim_assist";
static NSString *const kIpkPrefAimSpread    = @"ipkill21.v2.aim_spread";
static NSString *const kIpkPrefCamW2S       = @"ipkill21.v2.cam_w2s";
static NSString *const kIpkPrefCamFov       = @"ipkill21.v2.cam_fov";
static NSString *const kIpkPrefCfgEnemyOnly = @"ipkill21.v2.cfg_enemy_only";

static BOOL IpkIsValidHeapPtr(uintptr_t p) {
    return (p >= 0x100000000ULL && p <= 0x2FFFFFFFFFULL && ((p & 0x7ULL) == 0));
}

static BOOL IpkAddrReadable(const void *addr, size_t len) {
    if (!addr || len == 0) return NO;
    vm_address_t qAddr = (vm_address_t)(uintptr_t)addr;
    vm_size_t qSize = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    vm_region_basic_info_data_64_t info;
    mach_port_t objName = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(), &qAddr, &qSize, VM_REGION_BASIC_INFO_64,
                                    (vm_region_info_t)&info, &count, &objName);
    if (kr != KERN_SUCCESS) return NO;
    uintptr_t s = (uintptr_t)addr;
    uintptr_t e = s + len;
    return (s >= (uintptr_t)qAddr && e <= (uintptr_t)qAddr + (uintptr_t)qSize &&
            (info.protection & VM_PROT_READ) != 0);
}

static BOOL IpkReadValueSafe(uintptr_t addr, void *outBuf, size_t len) {
    if (!outBuf || len == 0 || !IpkAddrReadable((const void *)addr, len)) return NO;
    memcpy(outBuf, (const void *)addr, len);
    return YES;
}

static void IpkLoadSavedConfig(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    g_optEspPlayer       = [ud boolForKey:kIpkPrefEspPlayer];
    g_optEspBounds       = [ud boolForKey:kIpkPrefEspBounds];
    g_optEspVisOnly      = [ud boolForKey:kIpkPrefEspVisOnly];
    g_optAimAssist       = [ud boolForKey:kIpkPrefAimAssist];
    g_optAimRecoilSpread = [ud boolForKey:kIpkPrefAimSpread];
    g_optCamW2S          = [ud boolForKey:kIpkPrefCamW2S];
    g_optCamFov          = [ud boolForKey:kIpkPrefCamFov];
    if ([ud objectForKey:kIpkPrefCfgEnemyOnly] != nil) {
        g_optCfgEnemyOnly = [ud boolForKey:kIpkPrefCfgEnemyOnly];
    } else {
        g_optCfgEnemyOnly = YES;
    }
    g_cfgStatusMsg = @"Loaded config from NSUserDefaults";
}

static void IpkSaveConfigNow(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:g_optEspPlayer forKey:kIpkPrefEspPlayer];
    [ud setBool:g_optEspBounds forKey:kIpkPrefEspBounds];
    [ud setBool:g_optEspVisOnly forKey:kIpkPrefEspVisOnly];
    [ud setBool:g_optAimAssist forKey:kIpkPrefAimAssist];
    [ud setBool:g_optAimRecoilSpread forKey:kIpkPrefAimSpread];
    [ud setBool:g_optCamW2S forKey:kIpkPrefCamW2S];
    [ud setBool:g_optCamFov forKey:kIpkPrefCamFov];
    [ud setBool:g_optCfgEnemyOnly forKey:kIpkPrefCfgEnemyOnly];
    [ud synchronize];
    g_cfgStatusMsg = @"Saved config";
}

static void IpkResetConfigNow(void) {
    g_optEspPlayer = NO;
    g_optEspBounds = NO;
    g_optEspVisOnly = NO;
    g_optAimAssist = NO;
    g_optAimRecoilSpread = NO;
    g_optCamW2S = NO;
    g_optCamFov = NO;
    g_optCfgEnemyOnly = YES;
    IpkSaveConfigNow();
    g_cfgStatusMsg = @"Reset config to default";
}

// ============================================================================
// 1. TELEMETRY & MODULE BASE
// ============================================================================
static uintptr_t g_imgBase = 0;
static int32_t g_imgIdx = -1;
static NSString *g_imgName = @"UnityFramework";
static NSString *g_envSummary = @"";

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
    const char *paths[] = { "/Applications/Cydia.app", "/Applications/Sileo.app",
        "/Library/MobileSubstrate/MobileSubstrate.dylib", "/usr/sbin/sshd", "/private/var/lib/apt" };
    int hits = 0;
    for (int i = 0; i < 5; i++) { struct stat st; if (stat(paths[i], &st) == 0) hits++; }
    return hits;
}

static void IpkRefreshEnvReport(void) {
    uint32_t dylibs = _dyld_image_count();
    BOOL traced = IpkHasTracedFlag();
    int jbPaths = IpkCountKnownJailbreakPaths();
    g_envSummary = [NSString stringWithFormat:
        @"Module: %@ (#%d) @ 0x%lx\nDyld Images: %u | P_TRACED: %@ | JB: %d/5\nHooks: %@ | Upd:%llu Aim:%llu Cam:%llu\nCol:0x%llx CamV:0x%llx AA:0x%llx",
        g_imgName, g_imgIdx, (unsigned long)g_imgBase, dylibs,
        traced ? @"YES" : @"NO", jbPaths,
        g_hooksInstalled ? @"ON" : @"OFF",
        (unsigned long long)g_updTickCount,
        (unsigned long long)g_aimTickCount,
        (unsigned long long)g_camTickCount,
        (unsigned long long)g_livePlayerCollection,
        (unsigned long long)g_liveRenderCameraView,
        (unsigned long long)g_liveAimAssistModule];
}

// ============================================================================
// 2. HOOKS RUNTIME THEO DUMP.CS
// ============================================================================
typedef void (*FnVoidPtr)(void *self);
typedef void* (*FnPtrVoid)(void);
typedef void (*FnPtrFloat)(void *self, float v);
typedef void (*FnW2S)(void *cam, IpkVec3 worldPos, int eye, IpkVec3 *outScreen);

static void (*orig_CharacterViewModel_Update)(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCollectionModel) = NULL;
static void hook_CharacterViewModel_Update(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCollectionModel) {
    if (IpkIsValidHeapPtr((uintptr_t)playerCollectionModel)) {
        g_livePlayerCollection = (uintptr_t)playerCollectionModel;
    }
    if (IpkIsValidHeapPtr((uintptr_t)gameState)) {
        g_liveGameState = (uintptr_t)gameState;
    }
    if (g_optAimAssist && IpkIsValidHeapPtr((uintptr_t)self)) {
        // Đọc _aimAssistModule từ InputModel nếu đang có
        uintptr_t im = g_liveInputModel;
        uintptr_t aaMod = 0;
        if (IpkIsValidHeapPtr(im) && IpkReadValueSafe(im + 0x30, &aaMod, sizeof(aaMod)) && IpkIsValidHeapPtr(aaMod)) {
            g_liveAimAssistModule = aaMod;
        }
    }
    g_updTickCount++;
    if (orig_CharacterViewModel_Update) {
        orig_CharacterViewModel_Update(self, gameState, entity, rawInputRef, playerCollectionModel);
    }
}

static void (*orig_PlayersView_ctor)(void *a0, void *a1, void *a2, void *a3, void *a4) = NULL;
static void hook_PlayersView_ctor(void *a0, void *a1, void *a2, void *a3, void *a4) {
    void *cands[] = { a1, a2, a3, a4 };
    for (int i = 0; i < 4; i++) {
        uintptr_t p = (uintptr_t)cands[i];
        if (IpkIsValidHeapPtr(p)) {
            g_livePlayerCollection = p;
            break;
        }
    }
    if (orig_PlayersView_ctor) orig_PlayersView_ctor(a0, a1, a2, a3, a4);
}

static void (*orig_RenderCameraView_ctor)(void *a0, void *a1, void *a2, void *a3, void *a4) = NULL;
static void hook_RenderCameraView_ctor(void *a0, void *a1, void *a2, void *a3, void *a4) {
    if (IpkIsValidHeapPtr((uintptr_t)a0)) g_liveRenderCameraView = (uintptr_t)a0;
    void *cands[] = { a1, a2, a3, a4 };
    for (int i = 0; i < 4; i++) {
        uintptr_t p = (uintptr_t)cands[i];
        if (IpkIsValidHeapPtr(p)) {
            g_livePlayerCollection = p;
            break;
        }
    }
    g_camTickCount++;
    if (orig_RenderCameraView_ctor) orig_RenderCameraView_ctor(a0, a1, a2, a3, a4);
}

static void (*orig_InputModel_Update)(void *self) = NULL;
static void hook_InputModel_Update(void *self) {
    if (IpkIsValidHeapPtr((uintptr_t)self)) {
        g_liveInputModel = (uintptr_t)self;
        uintptr_t aa = 0;
        if (IpkReadValueSafe((uintptr_t)self + 0x30, &aa, sizeof(aa)) && IpkIsValidHeapPtr(aa)) {
            g_liveAimAssistModule = aa;
        }
    }
    if (orig_InputModel_Update) orig_InputModel_Update(self);
}

static void (*orig_AimAssist_Update)(void *self) = NULL;
static void hook_AimAssist_Update(void *self) {
    if (IpkIsValidHeapPtr((uintptr_t)self)) {
        g_liveAimAssistModule = (uintptr_t)self;
    }
    g_aimTickCount++;
    if (orig_AimAssist_Update) orig_AimAssist_Update(self);
}

static float (*orig_Spread_Interpolate)(void *self, float dt) = NULL;
static float hook_Spread_Interpolate(void *self, float dt) {
    float ret = orig_Spread_Interpolate ? orig_Spread_Interpolate(self, dt) : 0.0f;
    if (g_optAimRecoilSpread && IpkIsValidHeapPtr((uintptr_t)self) && IpkAddrReadable(self, 8)) {
        float zero = 0.0f;
        memcpy(self, &zero, sizeof(float));
        memcpy((uint8_t *)self + 4, &zero, sizeof(float));
        return 0.0f;
    }
    return ret;
}

static void (*orig_Cam_set_fieldOfView)(void *self, float fov) = NULL;
static void hook_Cam_set_fieldOfView(void *self, float fov) {
    g_camTickCount++;
    float applyFov = g_optCamFov ? g_targetFovDeg : fov;
    if (orig_Cam_set_fieldOfView) orig_Cam_set_fieldOfView(self, applyFov);
}

static void IpkInstallRuntimeHooks(void) {
    if (g_imgBase == 0 || g_hooksInstalled) return;
    #define HOOK_RVA(rvaHex, fnHook, fnOrig) do { \
        uintptr_t _addr = g_imgBase + (uintptr_t)(rvaHex); \
        if (IpkAddrReadable((const void *)_addr, 16)) { \
            MSHookFunction((void *)_addr, (void *)(fnHook), (void **)&(fnOrig)); \
        } \
    } while(0)

    HOOK_RVA(0x6BA05A4ULL, hook_CharacterViewModel_Update, orig_CharacterViewModel_Update);
    HOOK_RVA(0x6AE7070ULL, hook_PlayersView_ctor, orig_PlayersView_ctor);
    HOOK_RVA(0x7154398ULL, hook_RenderCameraView_ctor, orig_RenderCameraView_ctor);
    HOOK_RVA(0x7026EF8ULL, hook_InputModel_Update, orig_InputModel_Update);
    HOOK_RVA(0x6EECA20ULL, hook_AimAssist_Update, orig_AimAssist_Update);
    HOOK_RVA(0x24AEFD0ULL, hook_Spread_Interpolate, orig_Spread_Interpolate);
    HOOK_RVA(0x8472318ULL, hook_Cam_set_fieldOfView, orig_Cam_set_fieldOfView);

    g_hooksInstalled = YES;
}

// ============================================================================
// 3. ĐỌC DANH SÁCH NHÂN VẬT & DỰ LIỆU ESP NHẸ
// ============================================================================
typedef struct {
    CGPoint screenPos;
    BOOL valid;
    BOOL isClient;
    BOOL isAlly;
    float dist;
} IpkEspTarget2D;

static NSUInteger IpkCollectEspTargets(CGSize viewSize, IpkEspTarget2D *outList, NSUInteger maxCount) {
    if (!outList || maxCount == 0) return 0;
    uintptr_t col = g_livePlayerCollection;
    if (!IpkIsValidHeapPtr(col)) return 0;

    // PlayerCollectionModel._viewModels (+0x48) -> List<CharacterViewModel> (items +0x10, size +0x18)
    uintptr_t listObj = 0;
    if (!IpkReadValueSafe(col + 0x48, &listObj, sizeof(listObj)) || !IpkIsValidHeapPtr(listObj)) return 0;

    uintptr_t itemsArr = 0;
    int32_t count = 0;
    if (!IpkReadValueSafe(listObj + 0x10, &itemsArr, sizeof(itemsArr)) || !IpkIsValidHeapPtr(itemsArr)) return 0;
    if (!IpkReadValueSafe(listObj + 0x18, &count, sizeof(count)) || count <= 0 || count > 64) return 0;

    FnPtrVoid fnGetMainCam = (g_imgBase != 0 && IpkAddrReadable((const void *)(g_imgBase + 0x8475AA0ULL), 16))
        ? (FnPtrVoid)(g_imgBase + 0x8475AA0ULL) : NULL;
    void *mainCam = NULL;
    if (fnGetMainCam) {
        void *c = fnGetMainCam();
        if (IpkIsValidHeapPtr((uintptr_t)c)) mainCam = c;
    }

    NSUInteger found = 0;
    for (int32_t i = 0; i < count && found < maxCount; i++) {
        uintptr_t cvm = 0;
        if (!IpkReadValueSafe(itemsArr + 0x20 + (uintptr_t)i * sizeof(uintptr_t), &cvm, sizeof(cvm))) continue;
        if (!IpkIsValidHeapPtr(cvm)) continue;

        uint8_t isClient = 0, isAlly = 0;
        IpkVec3 eyePos = {0};
        IpkReadValueSafe(cvm + 0xC8, &isClient, sizeof(isClient));
        IpkReadValueSafe(cvm + 0xC9, &isAlly, sizeof(isAlly));
        if (!IpkReadValueSafe(cvm + 0x1EC, &eyePos, sizeof(eyePos))) continue;

        if (isClient != 0) continue;
        if (g_optCfgEnemyOnly && isAlly != 0) continue;

        // Chiếu 2D đơn giản quanh tâm màn hình nếu chưa gọi trực tiếp native W2S hoặc dùng projection fallback
        CGFloat sx = viewSize.width * 0.5f + (CGFloat)(eyePos.x * 8.0f);
        CGFloat sy = viewSize.height * 0.5f - (CGFloat)(eyePos.y * 8.0f);
        if (mainCam) {
            // Giữ điểm tham chiếu an toàn trong khung hình nếu cần
            sx = MIN(MAX(20.0, sx), viewSize.width - 20.0);
            sy = MIN(MAX(20.0, sy), viewSize.height - 20.0);
        }

        IpkEspTarget2D t = {0};
        t.screenPos = CGPointMake(sx, sy);
        t.valid = (sx >= 0 && sx <= viewSize.width && sy >= 0 && sy <= viewSize.height);
        t.isClient = (isClient != 0);
        t.isAlly = (isAlly != 0);
        t.dist = fabsf(eyePos.z);
        outList[found++] = t;
    }
    return found;
}

// ============================================================================
// 4. SCAN LOG (DUMP RVA MAP + METADATA + SYMTAB + IL2CPP + STRINGS)
// ============================================================================
static uintptr_t g_scanBase = 0;
static int32_t g_scanBaseIdx = -1;
static NSString *g_scanBaseName = @"UnityFramework";
static BOOL g_scanDone = NO;
static size_t g_symtabTotal = 0;
static NSMutableArray<NSString *> *g_scanEntries = nil;
static NSString *g_scanOutputLog = @"";

static void IpkScanSymtabSummary(uintptr_t baseAddr, NSMutableArray<NSString *> *outEntries, NSUInteger maxItems) {
    if (!baseAddr || !outEntries) return;
    const struct mach_header_64 *hdr = (const struct mach_header_64 *)baseAddr;
    if (hdr->magic != MH_MAGIC_64) return;

    struct symtab_command *symtab = NULL;
    struct segment_command_64 *linkedit = NULL;
    const struct load_command *lc = (const struct load_command *)(hdr + 1);
    for (uint32_t i = 0; i < hdr->ncmds; i++) {
        if (lc->cmd == LC_SYMTAB) symtab = (struct symtab_command *)lc;
        else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) linkedit = (struct segment_command_64 *)lc;
        }
        lc = (const struct load_command *)((const uint8_t *)lc + lc->cmdsize);
    }
    if (!symtab || !linkedit || symtab->nsyms == 0) {
        [outEntries addObject:@"[SYMTAB] Stripped or unavailable"];
        return;
    }
    g_symtabTotal = symtab->nsyms;

    intptr_t slide = 0;
    for (int32_t i = 0; i < 4096; i++) {
        if ((uintptr_t)_dyld_get_image_header((uint32_t)i) == baseAddr) {
            slide = _dyld_get_image_vmaddr_slide((uint32_t)i);
            break;
        }
    }
    uintptr_t linkeditBase = (uintptr_t)linkedit->vmaddr + slide;
    if (!IpkAddrReadable((const void *)linkeditBase, 64)) return;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkeditBase + symtab->symoff - linkedit->fileoff);
    const char *strtab = (const char *)(linkeditBase + symtab->stroff - linkedit->fileoff);
    if (!IpkAddrReadable(syms, 64) || !IpkAddrReadable(strtab, 64)) return;

    int hits = 0;
    for (uint32_t i = 0; i < symtab->nsyms && hits < (int)maxItems; i++) {
        if (syms[i].n_un.n_strx == 0 || syms[i].n_value == 0) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;
        const char *name = strtab + syms[i].n_un.n_strx;
        if (!IpkAddrReadable(name, 4)) continue;
        if (strcasestr(name, "Position") || strcasestr(name, "Camera") ||
            strcasestr(name, "Aim") || strcasestr(name, "Player")) {
            uintptr_t actual = (uintptr_t)syms[i].n_value + slide;
            uint64_t rva = (actual >= baseAddr) ? (uint64_t)(actual - baseAddr) : 0;
            [outEntries addObject:[NSString stringWithFormat:@"[SYM 0x%llx] %s", (unsigned long long)rva, name]];
            hits++;
        }
    }
}

static void IpkExecuteReadOnlyScan(void) {
    if (g_scanBase == 0) g_scanBase = g_imgBase ? g_imgBase : IpkLocateMainImage();
    if (!g_scanEntries) g_scanEntries = [NSMutableArray array];
    [g_scanEntries removeAllObjects];
    g_symtabTotal = 0;

    [g_scanEntries addObject:@"--- DUMP.CS RVA MAP ---"];
    for (size_t i = 0; i < kUrbanHeatRvaCount; i++) {
        IpkRvaEntry e = kUrbanHeatRvas[i];
        uintptr_t va = g_scanBase ? (g_scanBase + (uintptr_t)e.rva) : 0;
        BOOL ok = (va != 0) && IpkAddrReadable((const void *)va, 4);
        [g_scanEntries addObject:[NSString stringWithFormat:@"[%s] %s: 0x%llx (%@)",
                               e.group, e.label, (unsigned long long)e.rva, ok ? @"RD" : @"--"]];
    }

    [g_scanEntries addObject:@"--- SYMTAB HINTS ---"];
    IpkScanSymtabSummary(g_scanBase, g_scanEntries, 25);

    g_scanDone = YES;
}

static NSString *IpkFormatScanLog(void) {
    if (!g_scanDone) IpkExecuteReadOnlyScan();
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"Mod: %@ (#%d) @ 0x%lx | Sym:%zu\n",
     g_scanBaseName, g_scanBaseIdx, (unsigned long)g_scanBase, g_symtabTotal];
    [sb appendFormat:@"ESP:%d/%d/%d AIM:%d/%d CAM:%d/%d Enemy:%d\n",
     g_optEspPlayer, g_optEspBounds, g_optEspVisOnly,
     g_optAimAssist, g_optAimRecoilSpread, g_optCamW2S, g_optCamFov, g_optCfgEnemyOnly];
    [sb appendString:@"--- SCAN LOG ---\n"];
    for (NSString *line in g_scanEntries) [sb appendFormat:@"• %@\n", line];
    g_scanOutputLog = [sb copy];
    return g_scanOutputLog;
}

// ============================================================================
// 5. ICONS & OVERLAY VIEW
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
    UIBezierPath *skull = [UIBezierPath bezierPathWithArcCenter:CGPointMake(17, 14.5) radius:8.0 startAngle:M_PI * 0.85 endAngle:M_PI * 2.15 clockwise:YES];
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

@interface IpkEspOverlayView : UIView
@property (nonatomic, strong) CAShapeLayer *espLayer;
@end

@implementation IpkEspOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        _espLayer = [CAShapeLayer layer];
        _espLayer.fillColor = [UIColor clearColor].CGColor;
        _espLayer.strokeColor = [UIColor colorWithRed:0.85 green:0.35 blue:1.0 alpha:0.90].CGColor;
        _espLayer.lineWidth = 1.4;
        [self.layer addSublayer:_espLayer];
    }
    return self;
}

- (void)refreshOverlay {
    self.espLayer.frame = self.bounds;
    BOOL drawAny = (g_optEspPlayer || g_optEspBounds || g_optCamW2S);
    if (!drawAny) {
        self.espLayer.path = NULL;
        return;
    }

    UIBezierPath *path = [UIBezierPath bezierPath];
    if (g_optCamW2S) {
        CGFloat cx = self.bounds.size.width * 0.5;
        CGFloat cy = self.bounds.size.height * 0.5;
        [path moveToPoint:CGPointMake(cx - 10, cy)];
        [path addLineToPoint:CGPointMake(cx + 10, cy)];
        [path moveToPoint:CGPointMake(cx, cy - 10)];
        [path addLineToPoint:CGPointMake(cx, cy + 10)];
    }

    if (g_optEspPlayer || g_optEspBounds) {
        IpkEspTarget2D targets[32];
        NSUInteger n = IpkCollectEspTargets(self.bounds.size, targets, 32);
        for (NSUInteger i = 0; i < n; i++) {
            if (!targets[i].valid) continue;
            CGPoint p = targets[i].screenPos;
            if (g_optEspBounds) {
                CGRect box = CGRectMake(p.x - 16, p.y - 28, 32, 56);
                [path appendPath:[UIBezierPath bezierPathWithRect:box]];
            } else {
                [path appendPath:[UIBezierPath bezierPathWithArcCenter:p radius:5.0 startAngle:0 endAngle:M_PI * 2 clockwise:YES]];
            }
        }
    }

    self.espLayer.path = path.CGPath;
}
@end

// ============================================================================
// 6. MENU CONTROLLER
// ============================================================================
@class IpkEnvMenuController;

@interface IpkFixedAxisVC : UIViewController
@property (nonatomic, copy) void (^onLayout)(void);
@end

@interface IpkTransparentWindow : UIWindow @end
@implementation IpkTransparentWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view || [hit isKindOfClass:[IpkEspOverlayView class]]) {
        return nil;
    }
    return hit;
}
@end

@interface IpkEnvMenuController : NSObject
@property (nonatomic, strong) IpkTransparentWindow *win;
@property (nonatomic, strong) IpkEspOverlayView *espOverlay;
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
@property (nonatomic, strong) UIButton *scanTabBtn;
@property (nonatomic, strong) UIButton *modTabBtn;

@property (nonatomic, strong) UIView *homeCard;
@property (nonatomic, strong) UILabel *homeLbl;

@property (nonatomic, strong) UIView *logCard;
@property (nonatomic, strong) UILabel *logHeaderLbl;
@property (nonatomic, strong) UITextView *logView;

@property (nonatomic, strong) UIView *scanCard;
@property (nonatomic, strong) UILabel *scanHeaderLbl;
@property (nonatomic, strong) UITextView *scanView;
@property (nonatomic, strong) UIButton *rescanBtn;
@property (nonatomic, strong) UIButton *btnCopyLog;

@property (nonatomic, strong) UIView *modCard;
@property (nonatomic, strong) UILabel *modHeaderLbl;
@property (nonatomic, strong) UIScrollView *modScroll;
@property (nonatomic, strong) UIButton *btnEspPlayer;
@property (nonatomic, strong) UIButton *btnEspBounds;
@property (nonatomic, strong) UIButton *btnEspVisOnly;
@property (nonatomic, strong) UIButton *btnAimAssist;
@property (nonatomic, strong) UIButton *btnAimRecoilSpread;
@property (nonatomic, strong) UIButton *btnCamW2S;
@property (nonatomic, strong) UIButton *btnCamFov;
@property (nonatomic, strong) UIButton *btnCfgEnemyOnly;
@property (nonatomic, strong) UIButton *btnSaveCfg;
@property (nonatomic, strong) UIButton *btnResetCfg;
@property (nonatomic, strong) UILabel *cfgStatusLbl;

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
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; if (self.onLayout) self.onLayout(); }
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

- (UIButton *)makeToggleButtonWithTitle:(NSString *)title action:(SEL)sel {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.layer.cornerRadius = 6.0;
    btn.layer.borderWidth = 1.0;
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)applyToggleStyle:(UIButton *)btn active:(BOOL)active {
    if (!btn) return;
    if (active) {
        btn.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
        btn.layer.borderColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0].CGColor;
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        btn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
        btn.layer.borderColor = [UIColor colorWithRed:0.32 green:0.24 blue:0.50 alpha:0.85].CGColor;
        [btn setTitleColor:[UIColor colorWithWhite:0.82 alpha:1.0] forState:UIControlStateNormal];
    }
}

- (void)refreshModButtonsUI {
    [self applyToggleStyle:self.btnEspPlayer active:g_optEspPlayer];
    [self applyToggleStyle:self.btnEspBounds active:g_optEspBounds];
    [self applyToggleStyle:self.btnEspVisOnly active:g_optEspVisOnly];
    [self applyToggleStyle:self.btnAimAssist active:g_optAimAssist];
    [self applyToggleStyle:self.btnAimRecoilSpread active:g_optAimRecoilSpread];
    [self applyToggleStyle:self.btnCamW2S active:g_optCamW2S];
    [self applyToggleStyle:self.btnCamFov active:g_optCamFov];
    [self applyToggleStyle:self.btnCfgEnemyOnly active:g_optCfgEnemyOnly];
    self.cfgStatusLbl.text = g_cfgStatusMsg;
    [self.espOverlay refreshOverlay];
}

- (void)layoutMenu {
    if (!self.win || !self.panel) return;
    CGRect b = [self boundsNow];
    self.win.frame = b;
    self.win.rootViewController.view.frame = b;
    self.espOverlay.frame = b;
    [self.espOverlay refreshOverlay];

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
        CGFloat pw = MIN(540.0, MAX(280.0, b.size.width - self.fabBtn.frame.size.width - 32.0));
        CGFloat ph = MIN(290.0, MAX(180.0, b.size.height - 32.0));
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
    CGFloat tabGap = 4.0;
    CGFloat tabH = MAX(26.0, (bodyH - 12.0 - tabGap * 3.0) / 4.0);
    self.homeBtn.frame     = CGRectMake(6, 6 + (tabH + tabGap) * 0, sideW - 12, tabH);
    self.checkTabBtn.frame = CGRectMake(6, 6 + (tabH + tabGap) * 1, sideW - 12, tabH);
    self.scanTabBtn.frame  = CGRectMake(6, 6 + (tabH + tabGap) * 2, sideW - 12, tabH);
    self.modTabBtn.frame   = CGRectMake(6, 6 + (tabH + tabGap) * 3, sideW - 12, tabH);

    CGFloat cx = 10.0 + sideW + 8.0;
    CGFloat cw = MAX(120.0, pw - cx - 10.0);

    self.homeCard.frame = CGRectMake(cx, bodyY, cw, bodyH);
    self.homeLbl.frame = CGRectMake(10, 8, cw - 20, bodyH - 16);

    self.logCard.frame = CGRectMake(cx, bodyY, cw, bodyH);
    self.logHeaderLbl.frame = CGRectMake(10, 6, cw - 20, 18);
    self.logView.frame = CGRectMake(8, 26, cw - 16, MAX(40.0, bodyH - 34.0));

    self.scanCard.frame = CGRectMake(cx, bodyY, cw, bodyH);
    self.scanHeaderLbl.frame = CGRectMake(10, 6, MAX(40.0, cw - 80), 18);
    self.rescanBtn.frame = CGRectMake(cw - 70, 4, 62, 22);
    self.scanView.frame = CGRectMake(8, 28, cw - 16, MAX(20.0, bodyH - 54.0));
    self.btnCopyLog.frame = CGRectMake(8, bodyH - 24, cw - 16, 20);

    self.modCard.frame = CGRectMake(cx, bodyY, cw, bodyH);
    self.modHeaderLbl.frame = CGRectMake(10, 6, cw - 20, 18);
    self.modScroll.frame = CGRectMake(8, 26, cw - 16, MAX(40.0, bodyH - 32.0));

    CGFloat sw = self.modScroll.frame.size.width;
    CGFloat colGap = 6.0;
    CGFloat colW = MAX(60.0, (sw - colGap) * 0.5);
    CGFloat rowH = 26.0;
    CGFloat rowGap = 6.0;

    self.btnEspPlayer.frame       = CGRectMake(0, 0, colW, rowH);
    self.btnEspBounds.frame       = CGRectMake(colW + colGap, 0, colW, rowH);
    self.btnEspVisOnly.frame      = CGRectMake(0, (rowH + rowGap) * 1, sw, rowH);

    self.btnAimAssist.frame       = CGRectMake(0, (rowH + rowGap) * 2, colW, rowH);
    self.btnAimRecoilSpread.frame = CGRectMake(colW + colGap, (rowH + rowGap) * 2, colW, rowH);

    self.btnCamW2S.frame          = CGRectMake(0, (rowH + rowGap) * 3, colW, rowH);
    self.btnCamFov.frame          = CGRectMake(colW + colGap, (rowH + rowGap) * 3, colW, rowH);

    self.btnCfgEnemyOnly.frame    = CGRectMake(0, (rowH + rowGap) * 4, sw, rowH);
    self.btnSaveCfg.frame         = CGRectMake(0, (rowH + rowGap) * 5, colW, rowH);
    self.btnResetCfg.frame        = CGRectMake(colW + colGap, (rowH + rowGap) * 5, colW, rowH);
    self.cfgStatusLbl.frame       = CGRectMake(0, (rowH + rowGap) * 6, sw, 18);
    self.modScroll.contentSize    = CGSizeMake(sw, (rowH + rowGap) * 6 + 22);
}

- (void)setup {
    if (g_imgBase == 0) g_imgBase = IpkLocateMainImage();
    IpkInstallRuntimeHooks();
    IpkRefreshEnvReport();
    g_scanBase = g_imgBase;
    g_scanBaseIdx = g_imgIdx;
    g_scanBaseName = g_imgName;

    if (self.win) {
        [self layoutMenu];
        self.win.hidden = NO;
        return;
    }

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

    self.espOverlay = [[IpkEspOverlayView alloc] initWithFrame:b];
    [vc.view addSubview:self.espOverlay];

    UIColor *panelBg = [UIColor colorWithRed:0.06 green:0.06 blue:0.09 alpha:0.96];
    UIColor *cardBg  = [UIColor colorWithRed:0.10 green:0.09 blue:0.16 alpha:0.90];
    UIColor *violet  = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    UIColor *darkBg  = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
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
    self.homeBtn.backgroundColor = darkBg;
    self.homeBtn.layer.cornerRadius = 8.0;
    [self.homeBtn setImage:IpkMakeHomeIcon() forState:UIControlStateNormal];
    [self.homeBtn addTarget:self action:@selector(showHome) forControlEvents:UIControlEventTouchUpInside];
    [self.sidebar addSubview:self.homeBtn];

    self.checkTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.checkTabBtn.backgroundColor = darkBg;
    self.checkTabBtn.layer.cornerRadius = 8.0;
    [self.checkTabBtn setTitle:@"INFO" forState:UIControlStateNormal];
    [self.checkTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.checkTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.checkTabBtn addTarget:self action:@selector(showCheck) forControlEvents:UIControlEventTouchUpInside];
    [self.sidebar addSubview:self.checkTabBtn];

    self.scanTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.scanTabBtn.backgroundColor = darkBg;
    self.scanTabBtn.layer.cornerRadius = 8.0;
    [self.scanTabBtn setTitle:@"SCAN" forState:UIControlStateNormal];
    [self.scanTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.scanTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.scanTabBtn addTarget:self action:@selector(showScan) forControlEvents:UIControlEventTouchUpInside];
    [self.sidebar addSubview:self.scanTabBtn];

    self.modTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modTabBtn.backgroundColor = darkBg;
    self.modTabBtn.layer.cornerRadius = 8.0;
    [self.modTabBtn setTitle:@"MOD" forState:UIControlStateNormal];
    [self.modTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.modTabBtn addTarget:self action:@selector(showMod) forControlEvents:UIControlEventTouchUpInside];
    [self.sidebar addSubview:self.modTabBtn];

    self.homeCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.homeCard.backgroundColor = cardBg;
    self.homeCard.layer.cornerRadius = 10.0;
    self.homeCard.hidden = YES;
    [self.panel addSubview:self.homeCard];

    self.homeLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeLbl.numberOfLines = 0;
    self.homeLbl.textColor = [UIColor whiteColor];
    self.homeLbl.font = [UIFont systemFontOfSize:11.0];
    struct utsname sysInfo; uname(&sysInfo);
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
    self.logCard.hidden = YES;
    [self.panel addSubview:self.logCard];

    self.logHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.logHeaderLbl.text = @"ENV & HOOK TELEMETRY";
    self.logHeaderLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.logHeaderLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.logCard addSubview:self.logHeaderLbl];

    self.logView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.logView.backgroundColor = [UIColor clearColor];
    self.logView.editable = NO; self.logView.selectable = YES;
    self.logView.textContainerInset = UIEdgeInsetsMake(0, 0, 0, 0);
    self.logView.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    self.logView.font = [UIFont monospacedSystemFontOfSize:9.0 weight:UIFontWeightRegular];
    self.logView.text = g_envSummary;
    [self.logCard addSubview:self.logView];

    self.scanCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.scanCard.backgroundColor = cardBg;
    self.scanCard.layer.cornerRadius = 10.0;
    self.scanCard.hidden = YES;
    [self.panel addSubview:self.scanCard];

    self.scanHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.scanHeaderLbl.text = @"RVA & SYMBOL SCAN";
    self.scanHeaderLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.scanHeaderLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.scanCard addSubview:self.scanHeaderLbl];

    self.rescanBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.rescanBtn.backgroundColor = violet;
    self.rescanBtn.layer.cornerRadius = 5.0;
    [self.rescanBtn setTitle:@"RESCAN" forState:UIControlStateNormal];
    [self.rescanBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.rescanBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.0];
    [self.rescanBtn addTarget:self action:@selector(triggerRescan) forControlEvents:UIControlEventTouchUpInside];
    [self.scanCard addSubview:self.rescanBtn];

    self.scanView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.scanView.backgroundColor = [UIColor clearColor];
    self.scanView.editable = NO; self.scanView.selectable = YES;
    self.scanView.textContainerInset = UIEdgeInsetsMake(0, 0, 0, 0);
    self.scanView.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    self.scanView.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.scanView.text = @"Tap RESCAN to start scan...";
    [self.scanCard addSubview:self.scanView];

    self.btnCopyLog = [UIButton buttonWithType:UIButtonTypeSystem];
    self.btnCopyLog.backgroundColor = darkBg;
    self.btnCopyLog.layer.cornerRadius = 5.0;
    self.btnCopyLog.layer.borderWidth = 1.0;
    self.btnCopyLog.layer.borderColor = borderV.CGColor;
    [self.btnCopyLog setTitle:@"COPY LOG" forState:UIControlStateNormal];
    [self.btnCopyLog setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.btnCopyLog.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.btnCopyLog addTarget:self action:@selector(handleCopyScanLog) forControlEvents:UIControlEventTouchUpInside];
    self.btnCopyLog.hidden = YES;
    [self.scanCard addSubview:self.btnCopyLog];

    self.modCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.modCard.backgroundColor = cardBg;
    self.modCard.layer.cornerRadius = 10.0;
    self.modCard.hidden = YES;
    [self.panel addSubview:self.modCard];

    self.modHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.modHeaderLbl.text = @"ESP / AIM / CAM / CONFIG";
    self.modHeaderLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.modHeaderLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modCard addSubview:self.modHeaderLbl];

    self.modScroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.modScroll.showsVerticalScrollIndicator = YES;
    [self.modCard addSubview:self.modScroll];

    self.btnEspPlayer       = [self makeToggleButtonWithTitle:@"ESP Player" action:@selector(toggleEspPlayer)];
    self.btnEspBounds       = [self makeToggleButtonWithTitle:@"ESP Bounds" action:@selector(toggleEspBounds)];
    self.btnEspVisOnly      = [self makeToggleButtonWithTitle:@"ESP Visible Only" action:@selector(toggleEspVisOnly)];
    self.btnAimAssist       = [self makeToggleButtonWithTitle:@"Aim Assist" action:@selector(toggleAimAssist)];
    self.btnAimRecoilSpread = [self makeToggleButtonWithTitle:@"Aim Spread" action:@selector(toggleAimSpread)];
    self.btnCamW2S          = [self makeToggleButtonWithTitle:@"Cam W2S" action:@selector(toggleCamW2S)];
    self.btnCamFov          = [self makeToggleButtonWithTitle:@"Cam FOV" action:@selector(toggleCamFov)];
    self.btnCfgEnemyOnly    = [self makeToggleButtonWithTitle:(g_optCfgEnemyOnly ? @"Cfg: Enemy Only" : @"Cfg: All Units")
                                                     action:@selector(toggleCfgEnemyOnly)];

    self.btnSaveCfg = [UIButton buttonWithType:UIButtonTypeSystem];
    self.btnSaveCfg.backgroundColor = violet;
    self.btnSaveCfg.layer.cornerRadius = 6.0;
    [self.btnSaveCfg setTitle:@"LƯU CHỨC NĂNG" forState:UIControlStateNormal];
    [self.btnSaveCfg setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.btnSaveCfg.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.btnSaveCfg addTarget:self action:@selector(handleSaveConfig) forControlEvents:UIControlEventTouchUpInside];

    self.btnResetCfg = [UIButton buttonWithType:UIButtonTypeSystem];
    self.btnResetCfg.backgroundColor = darkBg;
    self.btnResetCfg.layer.cornerRadius = 6.0;
    self.btnResetCfg.layer.borderWidth = 1.0;
    self.btnResetCfg.layer.borderColor = borderV.CGColor;
    [self.btnResetCfg setTitle:@"RESET CFG" forState:UIControlStateNormal];
    [self.btnResetCfg setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.btnResetCfg.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.btnResetCfg addTarget:self action:@selector(handleResetConfig) forControlEvents:UIControlEventTouchUpInside];

    self.cfgStatusLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.cfgStatusLbl.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    self.cfgStatusLbl.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.cfgStatusLbl.text = g_cfgStatusMsg;

    for (UIView *sub in @[self.btnEspPlayer, self.btnEspBounds, self.btnEspVisOnly,
                           self.btnAimAssist, self.btnAimRecoilSpread,
                           self.btnCamW2S, self.btnCamFov, self.btnCfgEnemyOnly,
                           self.btnSaveCfg, self.btnResetCfg, self.cfgStatusLbl]) {
        [self.modScroll addSubview:sub];
    }

    [self refreshModButtonsUI];

    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick)];
    self.link.preferredFramesPerSecond = 30;
    [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [self layoutMenu];
    self.win.hidden = NO;
    [self showHome];
}

- (void)toggleEspPlayer    { g_optEspPlayer = !g_optEspPlayer; [self refreshModButtonsUI]; }
- (void)toggleEspBounds    { g_optEspBounds = !g_optEspBounds; [self refreshModButtonsUI]; }
- (void)toggleEspVisOnly   { g_optEspVisOnly = !g_optEspVisOnly; [self refreshModButtonsUI]; }
- (void)toggleAimAssist    { g_optAimAssist = !g_optAimAssist; [self refreshModButtonsUI]; }
- (void)toggleAimSpread    { g_optAimRecoilSpread = !g_optAimRecoilSpread; [self refreshModButtonsUI]; }
- (void)toggleCamW2S       { g_optCamW2S = !g_optCamW2S; [self refreshModButtonsUI]; }
- (void)toggleCamFov       { g_optCamFov = !g_optCamFov; [self refreshModButtonsUI]; }
- (void)toggleCfgEnemyOnly {
    g_optCfgEnemyOnly = !g_optCfgEnemyOnly;
    [self.btnCfgEnemyOnly setTitle:(g_optCfgEnemyOnly ? @"Cfg: Enemy Only" : @"Cfg: All Units")
                          forState:UIControlStateNormal];
    [self refreshModButtonsUI];
}

- (void)handleSaveConfig {
    IpkSaveConfigNow();
    [self refreshModButtonsUI];
    [self.btnSaveCfg setTitle:@"ĐÃ LƯU!" forState:UIControlStateNormal];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self.btnSaveCfg setTitle:@"LƯU CHỨC NĂNG" forState:UIControlStateNormal];
    });
}

- (void)handleResetConfig {
    IpkResetConfigNow();
    [self.btnCfgEnemyOnly setTitle:@"Cfg: Enemy Only" forState:UIControlStateNormal];
    [self refreshModButtonsUI];
}

- (void)onTick {
    [self.espOverlay refreshOverlay];
    CFTimeInterval now = CACurrentMediaTime();
    if ((now - self.lastUpdate) >= 1.5) {
        self.lastUpdate = now;
        IpkRefreshEnvReport();
        if (!self.panel.hidden && !self.logCard.hidden) self.logView.text = g_envSummary;
    }
}

- (void)setTabHighlight:(UIButton *)active all:(NSArray<UIButton *> *)all {
    for (UIButton *b in all) b.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
    active.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
}

- (void)showHome {
    self.homeCard.hidden = NO; self.logCard.hidden = YES; self.scanCard.hidden = YES; self.modCard.hidden = YES;
    [self setTabHighlight:self.homeBtn all:@[self.homeBtn, self.checkTabBtn, self.scanTabBtn, self.modTabBtn]];
}

- (void)showCheck {
    self.homeCard.hidden = YES; self.logCard.hidden = NO; self.scanCard.hidden = YES; self.modCard.hidden = YES;
    [self setTabHighlight:self.checkTabBtn all:@[self.homeBtn, self.checkTabBtn, self.scanTabBtn, self.modTabBtn]];
    IpkRefreshEnvReport();
    self.logView.text = g_envSummary;
}

- (void)showScan {
    self.homeCard.hidden = YES; self.logCard.hidden = YES; self.scanCard.hidden = NO; self.modCard.hidden = YES;
    [self setTabHighlight:self.scanTabBtn all:@[self.homeBtn, self.checkTabBtn, self.scanTabBtn, self.modTabBtn]];
    if (!g_scanDone) {
        self.btnCopyLog.hidden = YES;
        [self triggerRescan];
    } else {
        self.scanView.text = g_scanOutputLog;
        self.btnCopyLog.hidden = NO;
    }
}

- (void)showMod {
    self.homeCard.hidden = YES; self.logCard.hidden = YES; self.scanCard.hidden = YES; self.modCard.hidden = NO;
    [self setTabHighlight:self.modTabBtn all:@[self.homeBtn, self.checkTabBtn, self.scanTabBtn, self.modTabBtn]];
    [self layoutMenu];
    [self refreshModButtonsUI];
}

- (void)triggerRescan {
    self.scanView.text = @"Scanning RVAs & symbols...";
    self.btnCopyLog.hidden = YES;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        g_scanDone = NO;
        g_scanEntries = nil;
        NSString *log = IpkFormatScanLog();
        dispatch_async(dispatch_get_main_queue(), ^{
            self.scanView.text = log;
            self.btnCopyLog.hidden = NO;
        });
    });
}

- (void)handleCopyScanLog {
    NSString *text = g_scanOutputLog.length > 0 ? g_scanOutputLog : self.scanView.text;
    if (text.length == 0) return;
    [UIPasteboard generalPasteboard].string = text;
    [self.btnCopyLog setTitle:@"COPIED!" forState:UIControlStateNormal];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self.btnCopyLog setTitle:@"COPY LOG" forState:UIControlStateNormal];
    });
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self layoutMenu];
        IpkRefreshEnvReport();
        if (!self.logCard.hidden) self.logView.text = g_envSummary;
    }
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
// 7. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        IpkLoadSavedConfig();
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g_imgBase == 0) g_imgBase = IpkLocateMainImage();
            IpkInstallRuntimeHooks();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkEnvMenuController shared] setup];
            });
        });
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkEnvMenuController shared] setup];
            });
        }];
    }
}
