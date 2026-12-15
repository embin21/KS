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
#import <math.h>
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
// 1. KIỂU DỮ LIỆU & CẤU HÌNH
// ============================================================================
typedef struct {
    float x, y, z;
} IpkVec3;

typedef struct {
    const char *label;
    uint64_t rva;
    const char *group;
} IpkRvaEntry;

static const IpkRvaEntry kUrbanHeatRvas[] = {
    { "PlayerCollection.get_Count",          0x6B9AE98ULL, "ESP" },
    { "PlayerCollection.get_ClientPlayer",   0x6B9AEE4ULL, "ESP" },
    { "PlayerCollection.get_ObservedPlayer", 0x6B9AEEECULL, "ESP" },
    { "CharacterViewModel.get_FeetPos",      0x6B9F0F4ULL, "ESP" },
    { "CharacterViewModel.Update",           0x6BA05A4ULL, "ESP" },
    { "CharacterViewModel.UpdateWeapons",    0x6BA125CULL, "ESP" },
    { "CharacterViewModel.UpdateDamageProj", 0x6BA2B84ULL, "AIM" },
    { "RenderCameraView..ctor",              0x7154398ULL, "CAM" },
    { "PlayersView..ctor",                   0x6AE7070ULL, "ESP" },
    { "CombatHudUiView..ctor",               0x6AEBDF0ULL, "ESP" },
    { "FloatingPlayerInfo..ctor",            0x6AFAC60ULL, "ESP" },
    { "ActorView..ctor",                     0x6B12660ULL, "ESP" },
    { "BulletsView..ctor",                   0x6B139B0ULL, "AIM" },
    { "FreeCameraModel..ctor",               0x6B99F08ULL, "CAM" },
    { "DeathCameraView..ctor",               0x6EDBA28ULL, "CAM" },
    { "Camera.get_main",                     0x8475AA0ULL, "CAM" },
    { "Camera.get_fieldOfView",              0x847222CULL, "CAM" },
    { "Camera.set_fieldOfView",              0x8472318ULL, "CAM" },
    { "Camera.get_worldToCameraMatrix",      0x84749DCULL, "CAM" },
    { "Camera.get_projectionMatrix",         0x8474C20ULL, "CAM" },
    { "Camera.WorldToScreenPoint",           0x8475248ULL, "ESP" },
    { "TransformToScreen",                   0x7153C4CULL, "ESP" },
    { "SetPositionAndRotation",              0x7153E8CULL, "CAM" },
    { "Transform.get_position",              0x84E18DCULL, "ESP" },
    { "Transform.LookAt",                    0x84E3538ULL, "AIM" },
    { "RenderWorld.DistanceToCamera",        0x71C10F8ULL, "ESP" },
    { "RenderEntity.get_Position",           0x71BD1A8ULL, "ESP" },
    { "RenderEntity.get_Bounds",             0x71BED70ULL, "ESP" },
    { "RenderEntity.get_IsVisible",          0x71BED14ULL, "ESP" },
    { "IsPlayerVisible",                     0x6BF395CULL, "ESP" },
    { "InputModel.Update",                   0x7026EF8ULL, "AIM" },
    { "AimAssist.Update",                    0x6EECA20ULL, "AIM" },
    { "AimAssist.FindTarget",                0x6EECFB4ULL, "AIM" },
    { "AimAssist.ApplyAutoAimIfNeeded",      0x6EEE154ULL, "AIM" },
    { "Spread.Interpolate",                  0x24AEFD0ULL, "AIM" }
};
static const size_t kUrbanHeatRvaCount = sizeof(kUrbanHeatRvas) / sizeof(kUrbanHeatRvas[0]);

static BOOL g_optEspLine      = NO;
static BOOL g_optEspBox       = NO;
static BOOL g_optEspDist      = NO;
static BOOL g_optEspVisOnly   = NO;
static BOOL g_optAimAssist    = NO;
static BOOL g_optAimSpread    = NO;
static BOOL g_optCamIpad      = NO;
static BOOL g_optCamFov       = NO;
static BOOL g_optCfgEnemyOnly = YES;
static float g_fovValueDeg    = 85.0f;
static NSString *g_cfgStatus  = @"Sẵn sàng";

static volatile uintptr_t g_livePlayerCollection = 0;
static volatile uintptr_t g_liveGameState        = 0;
static volatile uintptr_t g_liveRenderCameraView = 0;
static volatile uintptr_t g_liveInputModel       = 0;
static volatile uintptr_t g_liveAimAssistModule  = 0;
static volatile uint64_t  g_updTickCount       = 0;
static volatile uint64_t  g_ctorHitCount       = 0;
static volatile uint64_t  g_heapHitCount       = 0;
static volatile uint64_t  g_w2sCallCount       = 0;
static volatile uint64_t  g_writeHitCount      = 0;
static volatile BOOL      g_hooksInstalled     = NO;

static NSString *const kPrefEspLine      = @"ipk.uh.esp.line";
static NSString *const kPrefEspBox       = @"ipk.uh.esp.box";
static NSString *const kPrefEspDist      = @"ipk.uh.esp.dist";
static NSString *const kPrefEspVisOnly   = @"ipk.uh.esp.vis";
static NSString *const kPrefAimAssist    = @"ipk.uh.aim.assist";
static NSString *const kPrefAimSpread    = @"ipk.uh.aim.spread";
static NSString *const kPrefCamIpad      = @"ipk.uh.cam.ipad";
static NSString *const kPrefCamFov       = @"ipk.uh.cam.fov";
static NSString *const kPrefCfgEnemyOnly = @"ipk.uh.cfg.enemy";
static NSString *const kPrefFovDeg       = @"ipk.uh.cam.fov_deg";

static BOOL IpkIsValidHeapPtr(uintptr_t p) {
    return (p >= 0x100000000ULL && p <= 0x2FFFFFFFFFULL && ((p & 0x7ULL) == 0));
}

static BOOL IpkQueryRegion(uintptr_t addr, size_t len, vm_address_t *outStart, vm_size_t *outSize, vm_prot_t *outProt) {
    if (addr == 0 || len == 0) return NO;
    vm_address_t qAddr = (vm_address_t)addr;
    vm_size_t qSize = 0;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    vm_region_basic_info_data_64_t info;
    mach_port_t objName = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(), &qAddr, &qSize, VM_REGION_BASIC_INFO_64,
                                    (vm_region_info_t)&info, &count, &objName);
    if (kr != KERN_SUCCESS) return NO;
    uintptr_t s = addr;
    uintptr_t e = s + len;
    if (s < (uintptr_t)qAddr || e > (uintptr_t)qAddr + (uintptr_t)qSize) return NO;
    if (outStart) *outStart = qAddr;
    if (outSize) *outSize = qSize;
    if (outProt) *outProt = info.protection;
    return YES;
}

static BOOL IpkAddrReadable(const void *addr, size_t len) {
    vm_prot_t prot = 0;
    if (!IpkQueryRegion((uintptr_t)addr, len, NULL, NULL, &prot)) return NO;
    return ((prot & VM_PROT_READ) != 0);
}

static BOOL IpkReadSafe(uintptr_t addr, void *outBuf, size_t len) {
    if (!outBuf || len == 0 || !IpkAddrReadable((const void *)addr, len)) return NO;
    memcpy(outBuf, (const void *)addr, len);
    return YES;
}

// Ghi đè an toàn: thử ghi trực tiếp, nếu thiếu quyền ghi thì tạm mở vm_protect rồi khôi phục
static BOOL IpkWriteSafe(uintptr_t addr, const void *srcBuf, size_t len) {
    if (!srcBuf || len == 0) return NO;
    vm_address_t regStart = 0;
    vm_size_t regSize = 0;
    vm_prot_t prot = 0;
    if (!IpkQueryRegion(addr, len, &regStart, &regSize, &prot)) return NO;
    if ((prot & VM_PROT_READ) == 0) return NO;

    if ((prot & VM_PROT_WRITE) != 0) {
        memcpy((void *)addr, srcBuf, len);
        g_writeHitCount++;
        return YES;
    }

    kern_return_t kr = vm_protect(mach_task_self(), regStart, regSize, FALSE,
                                  prot | VM_PROT_READ | VM_PROT_WRITE);
    if (kr != KERN_SUCCESS) return NO;

    memcpy((void *)addr, srcBuf, len);
    vm_protect(mach_task_self(), regStart, regSize, FALSE, prot);
    g_writeHitCount++;
    return YES;
}

static void IpkLoadConfig(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    g_optEspLine      = [ud boolForKey:kPrefEspLine];
    g_optEspBox       = [ud boolForKey:kPrefEspBox];
    g_optEspDist      = [ud boolForKey:kPrefEspDist];
    g_optEspVisOnly   = [ud boolForKey:kPrefEspVisOnly];
    g_optAimAssist    = [ud boolForKey:kPrefAimAssist];
    g_optAimSpread    = [ud boolForKey:kPrefAimSpread];
    g_optCamIpad      = [ud boolForKey:kPrefCamIpad];
    g_optCamFov       = [ud boolForKey:kPrefCamFov];
    if ([ud objectForKey:kPrefCfgEnemyOnly] != nil) {
        g_optCfgEnemyOnly = [ud boolForKey:kPrefCfgEnemyOnly];
    } else {
        g_optCfgEnemyOnly = YES;
    }
    if ([ud objectForKey:kPrefFovDeg] != nil) {
        float v = [ud floatForKey:kPrefFovDeg];
        if (v >= 55.0f && v <= 120.0f) g_fovValueDeg = v;
    }
    g_cfgStatus = @"Đã tải cấu hình";
}

static void IpkSaveConfig(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:g_optEspLine forKey:kPrefEspLine];
    [ud setBool:g_optEspBox forKey:kPrefEspBox];
    [ud setBool:g_optEspDist forKey:kPrefEspDist];
    [ud setBool:g_optEspVisOnly forKey:kPrefEspVisOnly];
    [ud setBool:g_optAimAssist forKey:kPrefAimAssist];
    [ud setBool:g_optAimSpread forKey:kPrefAimSpread];
    [ud setBool:g_optCamIpad forKey:kPrefCamIpad];
    [ud setBool:g_optCamFov forKey:kPrefCamFov];
    [ud setBool:g_optCfgEnemyOnly forKey:kPrefCfgEnemyOnly];
    [ud setFloat:g_fovValueDeg forKey:kPrefFovDeg];
    [ud synchronize];
    g_cfgStatus = @"Đã lưu cấu hình";
}

// ============================================================================
// 2. XÁC THỰC & DÒ PlayerCollectionModel
// ============================================================================
static BOOL IpkLooksLikePlayerCollection(uintptr_t cand) {
    if (!IpkIsValidHeapPtr(cand)) return NO;
    uintptr_t listObj = 0;
    if (!IpkReadSafe(cand + 0x48, &listObj, sizeof(listObj)) || !IpkIsValidHeapPtr(listObj)) return NO;

    uintptr_t itemsPtr = 0;
    int32_t size = 0;
    if (!IpkReadSafe(listObj + 0x10, &itemsPtr, sizeof(itemsPtr)) || !IpkIsValidHeapPtr(itemsPtr)) return NO;
    if (!IpkReadSafe(listObj + 0x18, &size, sizeof(size)) || size <= 0 || size > 64) return NO;

    uintptr_t firstElem = 0;
    if (!IpkReadSafe(itemsPtr + 0x20, &firstElem, sizeof(firstElem)) || !IpkIsValidHeapPtr(firstElem)) return NO;

    IpkVec3 pos;
    memset(&pos, 0, sizeof(pos));
    if (!IpkReadSafe(firstElem + 0x1F8, &pos, sizeof(pos))) return NO;
    if (!isfinite(pos.x) || !isfinite(pos.y) || !isfinite(pos.z)) return NO;
    if (fabsf(pos.x) > 10000.0f || fabsf(pos.y) > 10000.0f || fabsf(pos.z) > 10000.0f) return NO;

    return YES;
}

static void IpkTryCaptureCollectionPointer(uintptr_t cand, BOOL fromCtor) {
    if (!IpkIsValidHeapPtr(cand)) return;
    if (IpkLooksLikePlayerCollection(cand)) {
        g_livePlayerCollection = cand;
        if (fromCtor) g_ctorHitCount++;
    }
}

static void IpkProbeHeapForPlayerCollection(void) {
    if (IpkLooksLikePlayerCollection(g_livePlayerCollection)) return;

    vm_address_t addr = 0x100000000ULL;
    mach_msg_type_number_t depth = 1;
    int regionsScanned = 0;

    while (addr < 0x200000000ULL && regionsScanned < 200) {
        vm_size_t size = 0;
        struct vm_region_submap_info_64 info;
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        kern_return_t kr = vm_region_recurse_64(mach_task_self(), &addr, &size, &depth,
                                                (vm_region_info_t)&info, &count);
        if (kr != KERN_SUCCESS) break;
        if (info.is_submap) { depth++; continue; }

        regionsScanned++;
        if ((info.protection & VM_PROT_READ) && size > 0 && size <= 0x200000) {
            uintptr_t cur = (uintptr_t)addr;
            uintptr_t end = cur + (uintptr_t)size;
            for (uintptr_t p = cur; p + 0x70 <= end; p += 8) {
                if (IpkLooksLikePlayerCollection(p)) {
                    g_livePlayerCollection = p;
                    g_heapHitCount++;
                    return;
                }
            }
        }
        addr += size;
    }
}

// ============================================================================
// 3. HOOKS ĐỌC & GHI ĐÈ RUNTIME
// ============================================================================
static uintptr_t g_imgBase = 0;
static int32_t g_imgIdx = -1;
static NSString *g_imgName = @"UnityFramework";

typedef void* (*FnGetMainCam)(void);
typedef void  (*FnSetFov)(void *cam, float fov);
#if defined(__aarch64__)
typedef IpkVec3 (*FnW2S_Ret)(void *cam, IpkVec3 worldPos);
#endif

static void IpkApplyActiveOverrides(void) {
    // Ghi đè AimAssistModule nếu đang bật Aim Assist
    uintptr_t aa = g_liveAimAssistModule;
    if (g_optAimAssist && IpkIsValidHeapPtr(aa)) {
        float boostDeg = 18.0f;
        IpkWriteSafe(aa + 0xA4, &boostDeg, sizeof(boostDeg)); // AAInfluenceDegrees
    }

    // Thử đồng bộ FOV trực tiếp lên Camera.get_main nếu bật Cam FOV / iPad
    if ((g_optCamFov || g_optCamIpad) && g_imgBase != 0) {
        uintptr_t getMainAddr = g_imgBase + 0x8475AA0ULL;
        uintptr_t setFovAddr  = g_imgBase + 0x8472318ULL;
        if (IpkAddrReadable((const void *)getMainAddr, 8) && IpkAddrReadable((const void *)setFovAddr, 8)) {
            void *cam = ((FnGetMainCam)getMainAddr)();
            if (IpkIsValidHeapPtr((uintptr_t)cam)) {
                float target = g_optCamFov ? g_fovValueDeg : 98.0f;
                ((FnSetFov)setFovAddr)(cam, target);
                g_writeHitCount++;
            }
        }
    }
}

static IpkVec3 IpkCallRealWorldToScreen(IpkVec3 worldPos, CGSize viewSize, BOOL *outOk) {
    if (outOk) *outOk = NO;
    IpkVec3 screenPos;
    memset(&screenPos, 0, sizeof(screenPos));
    screenPos.x = -1.0f;
    screenPos.y = -1.0f;
    screenPos.z = -1.0f;

    if (g_imgBase != 0) {
        uintptr_t getMainAddr = g_imgBase + 0x8475AA0ULL;
        uintptr_t w2sAddr     = g_imgBase + 0x8475248ULL;
        if (IpkAddrReadable((const void *)getMainAddr, 8) && IpkAddrReadable((const void *)w2sAddr, 8)) {
            void *cam = ((FnGetMainCam)getMainAddr)();
            if (IpkIsValidHeapPtr((uintptr_t)cam)) {
                g_w2sCallCount++;
                FnW2S_Ret fnRet = (FnW2S_Ret)w2sAddr;
                IpkVec3 sp = fnRet(cam, worldPos);
                if (sp.z > 0.01f && sp.z < 5000.0f && isfinite(sp.x) && isfinite(sp.y)) {
                    CGFloat scale = [UIScreen mainScreen].scale > 0 ? [UIScreen mainScreen].scale : 1.0;
                    screenPos.x = (float)((CGFloat)sp.x / scale);
                    screenPos.y = (float)(viewSize.height - ((CGFloat)sp.y / scale));
                    screenPos.z = sp.z;
                    if (outOk) *outOk = YES;
                    return screenPos;
                }
            }
        }
    }

    screenPos.x = (float)(viewSize.width * 0.5 + worldPos.x * 6.0);
    screenPos.y = (float)(viewSize.height * 0.5 - worldPos.y * 6.0);
    screenPos.z = fabsf(worldPos.z) > 0.1f ? fabsf(worldPos.z) : 15.0f;
    return screenPos;
}

static void (*orig_CharacterViewModel_Update)(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCollectionModel) = NULL;
static void hook_CharacterViewModel_Update(void *self, void *gameState, uint64_t entity, void *rawInputRef, void *playerCollectionModel) {
    IpkTryCaptureCollectionPointer((uintptr_t)playerCollectionModel, NO);
    if (IpkIsValidHeapPtr((uintptr_t)gameState)) g_liveGameState = (uintptr_t)gameState;
    if (IpkIsValidHeapPtr((uintptr_t)g_liveInputModel)) {
        uintptr_t aa = 0;
        if (IpkReadSafe((uintptr_t)g_liveInputModel + 0x30, &aa, sizeof(aa)) && IpkIsValidHeapPtr(aa)) {
            g_liveAimAssistModule = aa;
        }
    }
    IpkApplyActiveOverrides();
    g_updTickCount++;
    if (orig_CharacterViewModel_Update) {
        orig_CharacterViewModel_Update(self, gameState, entity, rawInputRef, playerCollectionModel);
    }
}

#define DEFINE_CTOR_CAPTURE_HOOK(NAME, RVA_VAL) \
static void (*orig_##NAME)(void *a0, void *a1, void *a2, void *a3, void *a4) = NULL; \
static void hook_##NAME(void *a0, void *a1, void *a2, void *a3, void *a4) { \
    if (strcmp(#NAME, "RenderCameraView_ctor") == 0 && IpkIsValidHeapPtr((uintptr_t)a0)) { \
        g_liveRenderCameraView = (uintptr_t)a0; \
    } \
    void *cands[] = { a0, a1, a2, a3, a4 }; \
    for (int i = 0; i < 5; i++) { \
        IpkTryCaptureCollectionPointer((uintptr_t)cands[i], YES); \
    } \
    if (orig_##NAME) orig_##NAME(a0, a1, a2, a3, a4); \
}

DEFINE_CTOR_CAPTURE_HOOK(PlayersView_ctor, 0x6AE7070ULL)
DEFINE_CTOR_CAPTURE_HOOK(CombatHudUiView_ctor, 0x6AEBDF0ULL)
DEFINE_CTOR_CAPTURE_HOOK(FloatingPlayerInfo_ctor, 0x6AFAC60ULL)
DEFINE_CTOR_CAPTURE_HOOK(ActorView_ctor, 0x6B12660ULL)
DEFINE_CTOR_CAPTURE_HOOK(RenderCameraView_ctor, 0x7154398ULL)

static void (*orig_InputModel_Update)(void *self) = NULL;
static void hook_InputModel_Update(void *self) {
    if (IpkIsValidHeapPtr((uintptr_t)self)) {
        g_liveInputModel = (uintptr_t)self;
        uintptr_t aa = 0;
        if (IpkReadSafe((uintptr_t)self + 0x30, &aa, sizeof(aa)) && IpkIsValidHeapPtr(aa)) {
            g_liveAimAssistModule = aa;
        }
    }
    if (orig_InputModel_Update) orig_InputModel_Update(self);
}

static void (*orig_AimAssist_ApplyAutoAim)(void *self) = NULL;
static void hook_AimAssist_ApplyAutoAim(void *self) {
    if (IpkIsValidHeapPtr((uintptr_t)self)) {
        g_liveAimAssistModule = (uintptr_t)self;
        if (g_optAimAssist) {
            float deg = 18.0f;
            IpkWriteSafe((uintptr_t)self + 0xA4, &deg, sizeof(deg));
        }
    }
    if (orig_AimAssist_ApplyAutoAim) orig_AimAssist_ApplyAutoAim(self);
}

static float (*orig_Spread_Interpolate)(void *self, float dt) = NULL;
static float hook_Spread_Interpolate(void *self, float dt) {
    float ret = orig_Spread_Interpolate ? orig_Spread_Interpolate(self, dt) : 0.0f;
    if (g_optAimSpread && IpkIsValidHeapPtr((uintptr_t)self)) {
        float zero = 0.0f;
        IpkWriteSafe((uintptr_t)self + 0x0, &zero, sizeof(float));
        IpkWriteSafe((uintptr_t)self + 0x4, &zero, sizeof(float));
        return 0.0f;
    }
    return ret;
}

static void (*orig_Cam_set_fieldOfView)(void *self, float fov) = NULL;
static void hook_Cam_set_fieldOfView(void *self, float fov) {
    float target = fov;
    if (g_optCamFov) {
        target = g_fovValueDeg;
        g_writeHitCount++;
    } else if (g_optCamIpad) {
        target = MAX(fov, 98.0f);
        g_writeHitCount++;
    }
    if (orig_Cam_set_fieldOfView) orig_Cam_set_fieldOfView(self, target);
}

static void IpkInstallHooks(void) {
    if (g_imgBase == 0 || g_hooksInstalled) return;
    #define SAFE_HOOK_RVA(rvaHex, fnH, fnO) do { \
        uintptr_t _a = g_imgBase + (uintptr_t)(rvaHex); \
        if (IpkAddrReadable((const void *)_a, 16)) { \
            MSHookFunction((void *)_a, (void *)(fnH), (void **)&(fnO)); \
        } \
    } while(0)

    SAFE_HOOK_RVA(0x6BA05A4ULL, hook_CharacterViewModel_Update, orig_CharacterViewModel_Update);
    SAFE_HOOK_RVA(0x6AE7070ULL, hook_PlayersView_ctor, orig_PlayersView_ctor);
    SAFE_HOOK_RVA(0x6AEBDF0ULL, hook_CombatHudUiView_ctor, orig_CombatHudUiView_ctor);
    SAFE_HOOK_RVA(0x6AFAC60ULL, hook_FloatingPlayerInfo_ctor, orig_FloatingPlayerInfo_ctor);
    SAFE_HOOK_RVA(0x6B12660ULL, hook_ActorView_ctor, orig_ActorView_ctor);
    SAFE_HOOK_RVA(0x7154398ULL, hook_RenderCameraView_ctor, orig_RenderCameraView_ctor);
    SAFE_HOOK_RVA(0x7026EF8ULL, hook_InputModel_Update, orig_InputModel_Update);
    SAFE_HOOK_RVA(0x6EEE154ULL, hook_AimAssist_ApplyAutoAim, orig_AimAssist_ApplyAutoAim);
    SAFE_HOOK_RVA(0x24AEFD0ULL, hook_Spread_Interpolate, orig_Spread_Interpolate);
    SAFE_HOOK_RVA(0x8472318ULL, hook_Cam_set_fieldOfView, orig_Cam_set_fieldOfView);

    g_hooksInstalled = YES;
}

// ============================================================================
// 4. THU THẬP MỤC TIÊU ESP QUA WORLDTOSCREENPOINT
// ============================================================================
typedef struct {
    CGPoint screenPos;
    float dist;
    BOOL onScreen;
} IpkEspItem;

static NSUInteger IpkCollectTargetsW2S(CGSize viewSize, IpkEspItem *outItems, NSUInteger maxCount) {
    if (!outItems || maxCount == 0) return 0;
    uintptr_t col = g_livePlayerCollection;
    if (!IpkLooksLikePlayerCollection(col)) return 0;

    uintptr_t listObj = 0;
    if (!IpkReadSafe(col + 0x48, &listObj, sizeof(listObj)) || !IpkIsValidHeapPtr(listObj)) return 0;

    uintptr_t itemsArr = 0;
    int32_t count = 0;
    if (!IpkReadSafe(listObj + 0x10, &itemsArr, sizeof(itemsArr)) || !IpkIsValidHeapPtr(itemsArr)) return 0;
    if (!IpkReadSafe(listObj + 0x18, &count, sizeof(count)) || count <= 0 || count > 64) return 0;

    NSUInteger found = 0;
    for (int32_t i = 0; i < count && found < maxCount; i++) {
        uintptr_t cvm = 0;
        if (!IpkReadSafe(itemsArr + 0x20 + (uintptr_t)i * sizeof(uintptr_t), &cvm, sizeof(cvm))) continue;
        if (!IpkIsValidHeapPtr(cvm)) continue;

        uint8_t isClient = 0, isAlly = 0;
        IpkVec3 centerPos;
        memset(&centerPos, 0, sizeof(centerPos));
        IpkReadSafe(cvm + 0xC8, &isClient, sizeof(isClient));
        IpkReadSafe(cvm + 0xC9, &isAlly, sizeof(isAlly));
        if (!IpkReadSafe(cvm + 0x1F8, &centerPos, sizeof(centerPos))) continue;

        if (isClient != 0) continue;
        if (g_optCfgEnemyOnly && isAlly != 0) continue;

        BOOL w2sOk = NO;
        IpkVec3 sp = IpkCallRealWorldToScreen(centerPos, viewSize, &w2sOk);
        BOOL inside = (w2sOk && sp.x >= 0.0f && sp.x <= viewSize.width &&
                       sp.y >= 0.0f && sp.y <= viewSize.height);
        if (!inside) continue;

        IpkEspItem item;
        memset(&item, 0, sizeof(item));
        item.screenPos = CGPointMake(sp.x, sp.y);
        item.dist = sp.z > 0 ? sp.z : fabsf(centerPos.z);
        item.onScreen = YES;
        outItems[found++] = item;
    }
    return found;
}

// ============================================================================
// 5. TELEMETRY & SCAN LOG
// ============================================================================
static NSString *g_envText = @"";
static NSString *g_scanText = @"";

static uintptr_t IpkFindUnityFramework(void) {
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

static void IpkRefreshEnv(void) {
    g_envText = [NSString stringWithFormat:
        @"Module: %@ (#%d) @ 0x%lx\nHooks: %@ | Upd:%llu | Ctor:%llu | Heap:%llu\nW2S:%llu | Wr:%llu | FOV:%.0f\nCol:0x%llx | CamV:0x%llx | AA:0x%llx",
        g_imgName, g_imgIdx, (unsigned long)g_imgBase,
        g_hooksInstalled ? @"ON" : @"OFF",
        (unsigned long long)g_updTickCount,
        (unsigned long long)g_ctorHitCount,
        (unsigned long long)g_heapHitCount,
        (unsigned long long)g_w2sCallCount,
        (unsigned long long)g_writeHitCount,
        g_fovValueDeg,
        (unsigned long long)g_livePlayerCollection,
        (unsigned long long)g_liveRenderCameraView,
        (unsigned long long)g_liveAimAssistModule];
}

static void IpkRebuildScanLog(void) {
    IpkProbeHeapForPlayerCollection();
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"Base: 0x%lx | Col: 0x%llx | Wr: %llu\n",
     (unsigned long)g_imgBase, (unsigned long long)g_livePlayerCollection, (unsigned long long)g_writeHitCount];
    for (size_t i = 0; i < kUrbanHeatRvaCount; i++) {
        IpkRvaEntry e = kUrbanHeatRvas[i];
        uintptr_t va = g_imgBase ? (g_imgBase + (uintptr_t)e.rva) : 0;
        BOOL rd = (va != 0) && IpkAddrReadable((const void *)va, 4);
        [sb appendFormat:@"[%s] %s: 0x%llx (%@)\n",
         e.group, e.label, (unsigned long long)e.rva, rd ? @"RD" : @"--"];
    }
    g_scanText = [sb copy];
}

// ============================================================================
// 6. OVERLAY ESP & GIAO DIỆN 2 CỘT + THANH TAB DƯỚI
// ============================================================================
@interface IpkOverlayCanvas : UIView
@property (nonatomic, strong) CAShapeLayer *shapeLayer;
@end

@implementation IpkOverlayCanvas
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        _shapeLayer = [CAShapeLayer layer];
        _shapeLayer.fillColor = [UIColor clearColor].CGColor;
        _shapeLayer.strokeColor = [UIColor colorWithRed:0.74 green:0.42 blue:1.0 alpha:0.92].CGColor;
        _shapeLayer.lineWidth = 1.5;
        [self.layer addSublayer:_shapeLayer];
    }
    return self;
}

- (void)redraw {
    self.shapeLayer.frame = self.bounds;
    if (!g_optEspLine && !g_optEspBox && !g_optEspDist) {
        self.shapeLayer.path = NULL;
        return;
    }

    IpkEspItem list[24];
    NSUInteger n = IpkCollectTargetsW2S(self.bounds.size, list, 24);
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGPoint originTop = CGPointMake(self.bounds.size.width * 0.5, 24.0);

    for (NSUInteger i = 0; i < n; i++) {
        CGPoint p = list[i].screenPos;
        if (g_optEspLine) {
            [path moveToPoint:originTop];
            [path addLineToPoint:p];
        }
        if (g_optEspBox) {
            CGFloat bw = MAX(18.0, 560.0 / MAX(list[i].dist, 6.0));
            CGFloat bh = bw * 1.75;
            [path appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(p.x - bw * 0.5, p.y - bh * 0.5, bw, bh)]];
        }
        if (g_optEspDist) {
            [path appendPath:[UIBezierPath bezierPathWithArcCenter:p radius:3.0 startAngle:0 endAngle:M_PI * 2 clockwise:YES]];
        }
    }
    self.shapeLayer.path = path.CGPath;
}
@end

@interface IpkMenuHostVC : UIViewController
@property (nonatomic, copy) void (^onLayout)(void);
@end

@implementation IpkMenuHostVC
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; if (self.onLayout) self.onLayout(); }
@end

@interface IpkPassthroughWindow : UIWindow @end
@implementation IpkPassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view || [hit isKindOfClass:[IpkOverlayCanvas class]]) {
        return nil;
    }
    return hit;
}
@end

@interface IpkModMenu : NSObject
@property (nonatomic, strong) IpkPassthroughWindow *win;
@property (nonatomic, strong) IpkOverlayCanvas *overlay;
@property (nonatomic, strong) CADisplayLink *ticker;
@property (nonatomic, assign) CFTimeInterval lastTelemetryTime;

@property (nonatomic, strong) UIButton *fabBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *headerLbl;
@property (nonatomic, strong) UIButton *closeBtn;

@property (nonatomic, strong) UIView *leftCol;
@property (nonatomic, strong) UIView *rightCol;
@property (nonatomic, strong) UIView *bottomBar;

@property (nonatomic, strong) UIButton *tabEsp;
@property (nonatomic, strong) UIButton *tabAim;
@property (nonatomic, strong) UIButton *tabCam;
@property (nonatomic, strong) UIButton *tabScan;
@property (nonatomic, strong) UIButton *tabInfo;

@property (nonatomic, strong) UISwitch *swLine;
@property (nonatomic, strong) UISwitch *swBox;
@property (nonatomic, strong) UISwitch *swDist;
@property (nonatomic, strong) UISwitch *swEnemyOnly;
@property (nonatomic, strong) UISwitch *swAimAssist;
@property (nonatomic, strong) UISwitch *swAimSpread;
@property (nonatomic, strong) UISwitch *swCamIpad;
@property (nonatomic, strong) UISwitch *swCamFov;
@property (nonatomic, strong) UISlider *fovSlider;
@property (nonatomic, strong) UILabel *fovValLbl;
@property (nonatomic, strong) UIButton *saveBtn;
@property (nonatomic, strong) UILabel *statusLbl;
@property (nonatomic, strong) UITextView *infoBox;

+ (instancetype)shared;
- (void)setup;
@end

@implementation IpkModMenu {
    NSInteger _activeTab;
}

+ (instancetype)shared {
    static IpkModMenu *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[IpkModMenu alloc] init]; });
    return inst;
}

- (UIWindowScene *)activeScene {
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)s;
            if (ws.activationState == UISceneActivationStateForegroundActive ||
                ws.activationState == UISceneActivationStateForegroundInactive) return ws;
        }
    }
    return nil;
}

- (CGRect)screenBounds {
    UIWindowScene *sc = [self activeScene];
    if (sc && !CGRectIsEmpty(sc.coordinateSpace.bounds)) return sc.coordinateSpace.bounds;
    return [UIScreen mainScreen].bounds;
}

- (UISwitch *)makeVioletSwitchWithAction:(SEL)sel state:(BOOL)on {
    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.on = on;
    sw.onTintColor = [UIColor colorWithRed:0.50 green:0.22 blue:0.88 alpha:1.0];
    sw.transform = CGAffineTransformMakeScale(0.78, 0.78);
    [sw addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (UIView *)makeRowWithTitle:(NSString *)title toggle:(UIControl *)ctrl {
    UIView *row = [[UIView alloc] initWithFrame:CGRectZero];
    row.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.19 alpha:0.95];
    row.layer.cornerRadius = 8.0;
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = title;
    lbl.textColor = [UIColor colorWithWhite:0.93 alpha:1.0];
    lbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
    lbl.tag = 701;
    [row addSubview:lbl];
    [row addSubview:ctrl];
    return row;
}

- (void)layoutRow:(UIView *)row width:(CGFloat)w height:(CGFloat)h y:(CGFloat)y {
    row.frame = CGRectMake(0, y, w, h);
    UILabel *lbl = [row viewWithTag:701];
    lbl.frame = CGRectMake(10, 0, w - 68, h);
    UIView *ctrl = row.subviews.lastObject;
    if (ctrl != lbl) {
        CGFloat cw = ctrl.bounds.size.width > 0 ? ctrl.bounds.size.width : 44;
        CGFloat ch = ctrl.bounds.size.height > 0 ? ctrl.bounds.size.height : 26;
        ctrl.frame = CGRectMake(w - cw - 8, (h - ch) * 0.5, cw, ch);
    }
}

- (void)clearContainer:(UIView *)v {
    for (UIView *sub in [v.subviews copy]) [sub removeFromSuperview];
}

- (void)rebuildColumns {
    [self clearContainer:self.leftCol];
    [self clearContainer:self.rightCol];

    CGFloat lw = self.leftCol.bounds.size.width;
    CGFloat rw = self.rightCol.bounds.size.width;
    if (lw <= 10 || rw <= 10) return;

    UIView *r1 = [self makeRowWithTitle:@"Kẻ Đường (Line)" toggle:self.swLine];
    UIView *r2 = [self makeRowWithTitle:@"Khung Hộp (Box)" toggle:self.swBox];
    UIView *r3 = [self makeRowWithTitle:@"Khoảng Cách" toggle:self.swDist];
    UIView *r4 = [self makeRowWithTitle:@"Chỉ Lọc Địch" toggle:self.swEnemyOnly];
    [self.leftCol addSubview:r1];
    [self.leftCol addSubview:r2];
    [self.leftCol addSubview:r3];
    [self.leftCol addSubview:r4];

    [self layoutRow:r1 width:lw height:32 y:0];
    [self layoutRow:r2 width:lw height:32 y:38];
    [self layoutRow:r3 width:lw height:32 y:76];
    [self layoutRow:r4 width:lw height:32 y:114];

    self.fovValLbl.frame = CGRectMake(4, 152, lw - 8, 16);
    self.fovValLbl.text = [NSString stringWithFormat:@"Góc Nhìn Rộng: %.0f°", g_fovValueDeg];
    self.fovSlider.frame = CGRectMake(4, 170, lw - 8, 22);
    self.fovSlider.value = g_fovValueDeg;
    [self.leftCol addSubview:self.fovValLbl];
    [self.leftCol addSubview:self.fovSlider];

    if (_activeTab == 0 || _activeTab == 1 || _activeTab == 2) {
        UIView *rr1 = [self makeRowWithTitle:@"Aim Assist" toggle:self.swAimAssist];
        UIView *rr2 = [self makeRowWithTitle:@"Giảm Độ Tản Đạn" toggle:self.swAimSpread];
        UIView *rr3 = [self makeRowWithTitle:@"Góc Nhìn iPad" toggle:self.swCamIpad];
        UIView *rr4 = [self makeRowWithTitle:@"Khoá FOV Camera" toggle:self.swCamFov];
        [self.rightCol addSubview:rr1];
        [self.rightCol addSubview:rr2];
        [self.rightCol addSubview:rr3];
        [self.rightCol addSubview:rr4];
        [self layoutRow:rr1 width:rw height:32 y:0];
        [self layoutRow:rr2 width:rw height:32 y:38];
        [self layoutRow:rr3 width:rw height:32 y:76];
        [self layoutRow:rr4 width:rw height:32 y:114];

        self.saveBtn.frame = CGRectMake(0, 154, rw, 28);
        self.statusLbl.frame = CGRectMake(4, 184, rw - 8, 16);
        self.statusLbl.text = g_cfgStatus;
        [self.rightCol addSubview:self.saveBtn];
        [self.rightCol addSubview:self.statusLbl];
    } else {
        if (_activeTab == 3) {
            IpkRebuildScanLog();
            self.infoBox.text = g_scanText;
        } else {
            IpkRefreshEnv();
            self.infoBox.text = g_envText;
        }
        self.infoBox.frame = CGRectMake(0, 0, rw, self.rightCol.bounds.size.height);
        [self.rightCol addSubview:self.infoBox];
    }
}

- (void)layoutUI {
    if (!self.win || !self.panel) return;
    CGRect b = [self screenBounds];
    self.win.frame = b;
    self.win.rootViewController.view.frame = b;
    self.overlay.frame = b;
    [self.overlay redraw];

    CGFloat fx = MIN(MAX(12.0, self.fabBtn.frame.origin.x), MAX(12.0, b.size.width - 52.0));
    CGFloat fy = MIN(MAX(20.0, self.fabBtn.frame.origin.y), MAX(20.0, b.size.height - 52.0));
    self.fabBtn.frame = CGRectMake(fx, fy, 40, 40);

    CGFloat pw = MIN(560.0, MAX(320.0, b.size.width - 120.0));
    CGFloat ph = MIN(295.0, MAX(210.0, b.size.height - 44.0));
    CGFloat px = (b.size.width - pw) * 0.5;
    CGFloat py = (b.size.height - ph) * 0.5;
    self.panel.frame = CGRectMake(px, py, pw, ph);

    self.headerLbl.frame = CGRectMake(14, 10, pw - 56, 22);
    self.closeBtn.frame = CGRectMake(pw - 36, 10, 24, 24);

    CGFloat barH = 34.0;
    CGFloat contentTop = 38.0;
    CGFloat contentH = MAX(110.0, ph - contentTop - barH - 12.0);
    CGFloat colGap = 12.0;
    CGFloat colW = (pw - 28.0 - colGap) * 0.5;

    self.leftCol.frame = CGRectMake(14, contentTop, colW, contentH);
    self.rightCol.frame = CGRectMake(14 + colW + colGap, contentTop, colW, contentH);

    self.bottomBar.frame = CGRectMake(14, ph - barH - 8.0, pw - 28.0, barH);
    NSArray<UIButton *> *tabs = @[self.tabEsp, self.tabAim, self.tabCam, self.tabScan, self.tabInfo];
    CGFloat tw = (self.bottomBar.bounds.size.width - (tabs.count - 1) * 6.0) / tabs.count;
    for (NSUInteger i = 0; i < tabs.count; i++) {
        tabs[i].frame = CGRectMake(i * (tw + 6.0), 2, tw, barH - 4.0);
        BOOL sel = ((NSInteger)i == _activeTab);
        tabs[i].backgroundColor = sel ? [UIColor colorWithRed:0.48 green:0.20 blue:0.86 alpha:1.0]
                                    : [UIColor colorWithRed:0.14 green:0.13 blue:0.21 alpha:0.95];
    }

    [self rebuildColumns];
}

- (UIButton *)buildTabButtonWithTitle:(NSString *)title tag:(NSInteger)tag {
    UIButton *tb = [UIButton buttonWithType:UIButtonTypeSystem];
    tb.layer.cornerRadius = 8.0;
    tb.tag = tag;
    [tb setTitle:title forState:UIControlStateNormal];
    [tb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    tb.titleLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [tb addTarget:self action:@selector(onSelectTab:) forControlEvents:UIControlEventTouchUpInside];
    [self.bottomBar addSubview:tb];
    return tb;
}

- (void)setup {
    if (g_imgBase == 0) g_imgBase = IpkFindUnityFramework();
    IpkInstallHooks();
    IpkProbeHeapForPlayerCollection();
    IpkApplyActiveOverrides();
    IpkRefreshEnv();

    if (self.win) {
        [self layoutUI];
        self.win.hidden = NO;
        return;
    }

    CGRect b = [self screenBounds];
    UIWindowScene *sc = [self activeScene];
    self.win = sc ? [[IpkPassthroughWindow alloc] initWithWindowScene:sc]
                  : [[IpkPassthroughWindow alloc] initWithFrame:b];
    self.win.windowLevel = UIWindowLevelNormal + 10;
    self.win.backgroundColor = [UIColor clearColor];

    IpkMenuHostVC *vc = [[IpkMenuHostVC alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) wSelf = self;
    vc.onLayout = ^{ [wSelf layoutUI]; };
    self.win.rootViewController = vc;

    self.overlay = [[IpkOverlayCanvas alloc] initWithFrame:b];
    [vc.view addSubview:self.overlay];

    UIColor *violetBorder = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:0.95];

    self.fabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.fabBtn.frame = CGRectMake(16, 28, 40, 40);
    self.fabBtn.backgroundColor = [UIColor colorWithRed:0.10 green:0.08 blue:0.17 alpha:0.95];
    self.fabBtn.layer.cornerRadius = 20.0;
    self.fabBtn.layer.borderWidth = 1.5;
    self.fabBtn.layer.borderColor = violetBorder.CGColor;
    [self.fabBtn setTitle:@"✦" forState:UIControlStateNormal];
    [self.fabBtn setTitleColor:[UIColor colorWithRed:0.82 green:0.58 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
    [self.fabBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.fabBtn addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)]];
    [vc.view addSubview:self.fabBtn];

    self.panel = [[UIView alloc] initWithFrame:CGRectZero];
    self.panel.backgroundColor = [UIColor colorWithRed:0.07 green:0.06 blue:0.11 alpha:0.95];
    self.panel.layer.cornerRadius = 16.0;
    self.panel.layer.borderWidth = 1.5;
    self.panel.layer.borderColor = violetBorder.CGColor;
    self.panel.hidden = YES;
    [vc.view addSubview:self.panel];

    self.headerLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.headerLbl.text = @"▌ URBAN HEAT  ·  @Ipkill_21";
    self.headerLbl.textColor = [UIColor whiteColor];
    self.headerLbl.font = [UIFont boldSystemFontOfSize:12.5];
    [self.panel addSubview:self.headerLbl];

    self.closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.closeBtn setTitle:@"✕" forState:UIControlStateNormal];
    [self.closeBtn setTitleColor:[UIColor colorWithWhite:0.85 alpha:1.0] forState:UIControlStateNormal];
    self.closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [self.closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.closeBtn];

    self.leftCol = [[UIView alloc] initWithFrame:CGRectZero];
    self.rightCol = [[UIView alloc] initWithFrame:CGRectZero];
    self.bottomBar = [[UIView alloc] initWithFrame:CGRectZero];
    [self.panel addSubview:self.leftCol];
    [self.panel addSubview:self.rightCol];
    [self.panel addSubview:self.bottomBar];

    self.swLine      = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optEspLine];
    self.swBox       = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optEspBox];
    self.swDist      = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optEspDist];
    self.swEnemyOnly = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optCfgEnemyOnly];
    self.swAimAssist = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optAimAssist];
    self.swAimSpread = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optAimSpread];
    self.swCamIpad   = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optCamIpad];
    self.swCamFov    = [self makeVioletSwitchWithAction:@selector(onToggleSwitch) state:g_optCamFov];

    self.fovValLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.fovValLbl.textColor = [UIColor colorWithRed:0.82 green:0.65 blue:1.0 alpha:1.0];
    self.fovValLbl.font = [UIFont boldSystemFontOfSize:11.0];

    self.fovSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.fovSlider.minimumValue = 60.0f;
    self.fovSlider.maximumValue = 115.0f;
    self.fovSlider.minimumTrackTintColor = [UIColor colorWithRed:0.55 green:0.25 blue:0.92 alpha:1.0];
    [self.fovSlider addTarget:self action:@selector(onFovChanged:) forControlEvents:UIControlEventValueChanged];

    self.saveBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.saveBtn.backgroundColor = [UIColor colorWithRed:0.48 green:0.20 blue:0.86 alpha:1.0];
    self.saveBtn.layer.cornerRadius = 8.0;
    [self.saveBtn setTitle:@"Lưu Cấu Hình" forState:UIControlStateNormal];
    [self.saveBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.saveBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.5];
    [self.saveBtn addTarget:self action:@selector(onSavePressed) forControlEvents:UIControlEventTouchUpInside];

    self.statusLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLbl.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    self.statusLbl.font = [UIFont monospacedSystemFontOfSize:9.5 weight:UIFontWeightRegular];

    self.infoBox = [[UITextView alloc] initWithFrame:CGRectZero];
    self.infoBox.backgroundColor = [UIColor colorWithRed:0.12 green:0.11 blue:0.18 alpha:0.95];
    self.infoBox.layer.cornerRadius = 8.0;
    self.infoBox.editable = NO;
    self.infoBox.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    self.infoBox.font = [UIFont monospacedSystemFontOfSize:9.0 weight:UIFontWeightRegular];

    self.tabEsp  = [self buildTabButtonWithTitle:@"ESP" tag:0];
    self.tabAim  = [self buildTabButtonWithTitle:@"AIM" tag:1];
    self.tabCam  = [self buildTabButtonWithTitle:@"CAM" tag:2];
    self.tabScan = [self buildTabButtonWithTitle:@"SCAN" tag:3];
    self.tabInfo = [self buildTabButtonWithTitle:@"INFO" tag:4];

    self.ticker = [CADisplayLink displayLinkWithTarget:self selector:@selector(onFrame)];
    self.ticker.preferredFramesPerSecond = 30;
    [self.ticker addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [self layoutUI];
    self.win.hidden = NO;
}

- (void)onToggleSwitch {
    g_optEspLine      = self.swLine.on;
    g_optEspBox       = self.swBox.on;
    g_optEspDist      = self.swDist.on;
    g_optCfgEnemyOnly = self.swEnemyOnly.on;
    g_optAimAssist    = self.swAimAssist.on;
    g_optAimSpread    = self.swAimSpread.on;
    g_optCamIpad      = self.swCamIpad.on;
    g_optCamFov       = self.swCamFov.on;
    IpkApplyActiveOverrides();
    [self.overlay redraw];
}

- (void)onFovChanged:(UISlider *)sl {
    g_fovValueDeg = sl.value;
    self.fovValLbl.text = [NSString stringWithFormat:@"Góc Nhìn Rộng: %.0f°", g_fovValueDeg];
    IpkApplyActiveOverrides();
}

- (void)onSavePressed {
    [self onToggleSwitch];
    IpkSaveConfig();
    self.statusLbl.text = g_cfgStatus;
}

- (void)onSelectTab:(UIButton *)btn {
    _activeTab = btn.tag;
    [self layoutUI];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        IpkProbeHeapForPlayerCollection();
        IpkApplyActiveOverrides();
        [self layoutUI];
    }
}

- (void)closePanel {
    self.panel.hidden = YES;
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    CGRect b = [self screenBounds];
    CGPoint d = [pan translationInView:self.win];
    CGFloat nx = MIN(MAX(12.0, self.fabBtn.frame.origin.x + d.x), MAX(12.0, b.size.width - 52.0));
    CGFloat ny = MIN(MAX(20.0, self.fabBtn.frame.origin.y + d.y), MAX(20.0, b.size.height - 52.0));
    self.fabBtn.frame = CGRectMake(nx, ny, 40, 40);
    [pan setTranslation:CGPointZero inView:self.win];
}

- (void)onFrame {
    [self.overlay redraw];
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastTelemetryTime >= 1.5) {
        self.lastTelemetryTime = now;
        if (!IpkLooksLikePlayerCollection(g_livePlayerCollection)) {
            IpkProbeHeapForPlayerCollection();
        }
        IpkApplyActiveOverrides();
        IpkRefreshEnv();
        if (!self.panel.hidden && _activeTab == 4) {
            self.infoBox.text = g_envText;
        }
    }
}
@end

%ctor {
    @autoreleasepool {
        IpkLoadConfig();
        dispatch_async(dispatch_get_main_queue(), ^{
            g_imgBase = IpkFindUnityFramework();
            IpkInstallHooks();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkModMenu shared] setup];
            });
        });
    }
}
