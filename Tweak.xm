#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <sys/utsname.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// ============================================================================
// 1. IL2CPP RUNTIME API + QUÉT ĐỘNG CLASS, METHOD POINTER & FIELD OFFSET
// ============================================================================
typedef struct { float x, y, z; } IpkVec3;

typedef void* (*il2cpp_domain_get_t)(void);
typedef void** (*il2cpp_domain_get_assemblies_t)(void *domain, size_t *size);
typedef void* (*il2cpp_assembly_get_image_t)(void *assembly);
typedef size_t (*il2cpp_image_get_class_count_t)(void *image);
typedef void* (*il2cpp_image_get_class_t)(void *image, size_t index);
typedef const char* (*il2cpp_class_get_name_t)(void *klass);
typedef const char* (*il2cpp_class_get_namespace_t)(void *klass);
typedef void* (*il2cpp_class_get_method_from_name_t)(void *klass, const char *name, int argsCount);
typedef void* (*il2cpp_class_get_fields_t)(void *klass, void **iter);
typedef const char* (*il2cpp_field_get_name_t)(void *field);
typedef size_t (*il2cpp_field_get_offset_t)(void *field);
typedef void* (*il2cpp_type_get_object_t)(void *type);
typedef void* (*il2cpp_class_get_type_t)(void *klass);
typedef void* (*il2cpp_resolve_icall_t)(const char *name);

static il2cpp_domain_get_t fn_domain_get = NULL;
static il2cpp_domain_get_assemblies_t fn_domain_get_assemblies = NULL;
static il2cpp_assembly_get_image_t fn_assembly_get_image = NULL;
static il2cpp_image_get_class_count_t fn_image_get_class_count = NULL;
static il2cpp_image_get_class_t fn_image_get_class = NULL;
static il2cpp_class_get_name_t fn_class_get_name = NULL;
static il2cpp_class_get_namespace_t fn_class_get_namespace = NULL;
static il2cpp_class_get_method_from_name_t fn_class_get_method = NULL;
static il2cpp_class_get_fields_t fn_class_get_fields = NULL;
static il2cpp_field_get_name_t fn_field_get_name = NULL;
static il2cpp_field_get_offset_t fn_field_get_offset = NULL;
static il2cpp_type_get_object_t fn_type_get_object = NULL;
static il2cpp_class_get_type_t fn_class_get_type = NULL;
static il2cpp_resolve_icall_t fn_resolve_icall = NULL;

typedef void* (*Camera_get_main_t)(void);
typedef void (*Camera_WorldToScreenPoint_Injected_t)(void *cam, IpkVec3 *pos, int eye, IpkVec3 *outScreen);
typedef void* (*Component_get_transform_t)(void *comp);
typedef void (*Transform_get_position_Injected_t)(void *trans, IpkVec3 *outPos);
typedef void* (*Object_FindObjectsOfType_t)(void *sysType);
typedef int (*Screen_get_dim_t)(void);

static Camera_get_main_t icall_Camera_get_main = NULL;
static Camera_WorldToScreenPoint_Injected_t icall_WorldToScreen = NULL;
static Component_get_transform_t icall_Component_get_transform = NULL;
static Transform_get_position_Injected_t icall_Transform_get_position = NULL;
static Object_FindObjectsOfType_t icall_FindObjectsOfType = NULL;
static Screen_get_dim_t icall_Screen_get_width = NULL;
static Screen_get_dim_t icall_Screen_get_height = NULL;

static BOOL g_il2cppInited = NO;
static BOOL g_il2cppSymbolsFound = NO;
static size_t g_scannedAssemblies = 0;
static size_t g_scannedClasses = 0;

static void *g_actorSysTypes[8] = { NULL };
static NSString *g_actorClassNames[8] = { nil };
static int g_actorTypeCount = 0;

static void *g_weaponSysTypes[6] = { NULL };
static NSString *g_weaponClassNames[6] = { nil };
static int g_weaponTypeCount = 0;

static NSMutableArray<NSString *> *g_sampledCombatClasses = nil;

static BOOL IpkIsValidPtr(const void *p) {
    uintptr_t v = (uintptr_t)p;
    return (v > 0x100000000ULL && v < 0x3000000000ULL && (v % 4 == 0));
}

static void *IpkClassToSystemType(void *klass) {
    if (!klass || !fn_class_get_type || !fn_type_get_object) return NULL;
    void *t = fn_class_get_type(klass);
    return t ? fn_type_get_object(t) : NULL;
}

static void IpkAddActorType(void *sysT, NSString *nameStr) {
    if (!sysT || !nameStr || g_actorTypeCount >= 8) return;
    for (int i = 0; i < g_actorTypeCount; i++) {
        if (g_actorSysTypes[i] == sysT) return;
    }
    g_actorSysTypes[g_actorTypeCount] = sysT;
    g_actorClassNames[g_actorTypeCount] = nameStr;
    g_actorTypeCount++;
}

static void IpkAddWeaponType(void *sysT, NSString *nameStr) {
    if (!sysT || !nameStr || g_weaponTypeCount >= 6) return;
    for (int i = 0; i < g_weaponTypeCount; i++) {
        if (g_weaponSysTypes[i] == sysT) return;
    }
    g_weaponSysTypes[g_weaponTypeCount] = sysT;
    g_weaponClassNames[g_weaponTypeCount] = nameStr;
    g_weaponTypeCount++;
}

static BOOL IpkIsExcludedUiOrSettingClass(const char *cname) {
    if (!cname || cname[0] == '\0') return YES;
    if (strcasestr(cname, "Settings") || strcasestr(cname, "Setting") ||
        strcasestr(cname, "Config") || strcasestr(cname, "Data") ||
        strcasestr(cname, "UI") || strcasestr(cname, "Lobby") ||
        strcasestr(cname, "Menu") || strcasestr(cname, "Canvas") ||
        strcasestr(cname, "HUD") || strcasestr(cname, "Camera") ||
        strcasestr(cname, "Ad") || strcasestr(cname, "Pool") ||
        strcasestr(cname, "Button") || strcasestr(cname, "Panel") ||
        strcasestr(cname, "Shop") || strcasestr(cname, "Skin") ||
        strcasestr(cname, "Pick")) {
        return YES;
    }
    return NO;
}

static BOOL IpkIsCombatActorClass(const char *cname) {
    if (IpkIsExcludedUiOrSettingClass(cname)) return NO;
    return (strcasestr(cname, "player") != NULL ||
            strcasestr(cname, "character") != NULL ||
            strcasestr(cname, "enemy") != NULL ||
            strcasestr(cname, "shooter") != NULL ||
            strcasestr(cname, "bot") != NULL ||
            strcasestr(cname, "unit") != NULL ||
            strcasestr(cname, "fighter") != NULL ||
            strcasestr(cname, "actor") != NULL ||
            strcasestr(cname, "pawn") != NULL);
}

static BOOL IpkIsCombatWeaponClass(const char *cname) {
    if (IpkIsExcludedUiOrSettingClass(cname)) return NO;
    return (strcasestr(cname, "weapon") != NULL ||
            strcasestr(cname, "gun") != NULL ||
            strcasestr(cname, "shoot") != NULL ||
            strcasestr(cname, "fire") != NULL ||
            strcasestr(cname, "recoil") != NULL ||
            strcasestr(cname, "attack") != NULL);
}

static uintptr_t IpkResolveClassMethodPtr(void *klass, const char *methodName) {
    if (!klass || !methodName || !fn_class_get_method) return 0;
    for (int argc = 0; argc <= 3; argc++) {
        void *mInfo = fn_class_get_method(klass, methodName, argc);
        if (mInfo && *(uintptr_t *)mInfo > 0x100000000ULL) {
            return *(uintptr_t *)mInfo;
        }
    }
    return 0;
}

static void IpkInitIl2Cpp(void) {
    if (g_il2cppInited) return;

    fn_domain_get = (il2cpp_domain_get_t)dlsym(RTLD_DEFAULT, "il2cpp_domain_get");
    fn_domain_get_assemblies = (il2cpp_domain_get_assemblies_t)dlsym(RTLD_DEFAULT, "il2cpp_domain_get_assemblies");
    fn_assembly_get_image = (il2cpp_assembly_get_image_t)dlsym(RTLD_DEFAULT, "il2cpp_assembly_get_image");
    fn_image_get_class_count = (il2cpp_image_get_class_count_t)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class_count");
    fn_image_get_class = (il2cpp_image_get_class_t)dlsym(RTLD_DEFAULT, "il2cpp_image_get_class");
    fn_class_get_name = (il2cpp_class_get_name_t)dlsym(RTLD_DEFAULT, "il2cpp_class_get_name");
    fn_class_get_namespace = (il2cpp_class_get_namespace_t)dlsym(RTLD_DEFAULT, "il2cpp_class_get_namespace");
    fn_class_get_method = (il2cpp_class_get_method_from_name_t)dlsym(RTLD_DEFAULT, "il2cpp_class_get_method_from_name");
    fn_class_get_fields = (il2cpp_class_get_fields_t)dlsym(RTLD_DEFAULT, "il2cpp_class_get_fields");
    fn_field_get_name = (il2cpp_field_get_name_t)dlsym(RTLD_DEFAULT, "il2cpp_field_get_name");
    fn_field_get_offset = (il2cpp_field_get_offset_t)dlsym(RTLD_DEFAULT, "il2cpp_field_get_offset");
    fn_type_get_object = (il2cpp_type_get_object_t)dlsym(RTLD_DEFAULT, "il2cpp_type_get_object");
    fn_class_get_type = (il2cpp_class_get_type_t)dlsym(RTLD_DEFAULT, "il2cpp_class_get_type");
    fn_resolve_icall = (il2cpp_resolve_icall_t)dlsym(RTLD_DEFAULT, "il2cpp_resolve_icall");

    g_il2cppSymbolsFound = (fn_domain_get != NULL && fn_resolve_icall != NULL);

    if (fn_resolve_icall) {
        icall_Camera_get_main = (Camera_get_main_t)fn_resolve_icall("UnityEngine.Camera::get_main()");
        icall_WorldToScreen = (Camera_WorldToScreenPoint_Injected_t)fn_resolve_icall("UnityEngine.Camera::WorldToScreenPoint_Injected(UnityEngine.Vector3&,UnityEngine.Camera/MonoOrStereoscopicEye,UnityEngine.Vector3&)");
        icall_Component_get_transform = (Component_get_transform_t)fn_resolve_icall("UnityEngine.Component::get_transform()");
        icall_Transform_get_position = (Transform_get_position_Injected_t)fn_resolve_icall("UnityEngine.Transform::get_position_Injected(UnityEngine.Vector3&)");
        icall_FindObjectsOfType = (Object_FindObjectsOfType_t)fn_resolve_icall("UnityEngine.Object::FindObjectsOfType(System.Type)");
        icall_Screen_get_width = (Screen_get_dim_t)fn_resolve_icall("UnityEngine.Screen::get_width()");
        icall_Screen_get_height = (Screen_get_dim_t)fn_resolve_icall("UnityEngine.Screen::get_height()");
    }

    if (!g_sampledCombatClasses) {
        g_sampledCombatClasses = [NSMutableArray array];
    }

    if (fn_domain_get && fn_domain_get_assemblies && fn_assembly_get_image &&
        fn_image_get_class_count && fn_image_get_class && fn_class_get_name) {
        void *domain = fn_domain_get();
        size_t aCount = 0;
        void **assemblies = domain ? fn_domain_get_assemblies(domain, &aCount) : NULL;
        g_scannedAssemblies = aCount;

        for (size_t a = 0; a < aCount; a++) {
            void *img = fn_assembly_get_image(assemblies[a]);
            if (!img) continue;

            size_t cCount = fn_image_get_class_count(img);
            size_t limit = MIN(cCount, (size_t)4500);
            for (size_t i = 0; i < limit; i++) {
                void *klass = fn_image_get_class(img, i);
                if (!klass) continue;
                const char *cname = fn_class_get_name(klass);
                if (!cname) continue;
                g_scannedClasses++;

                if (IpkIsCombatActorClass(cname)) {
                    void *sysT = IpkClassToSystemType(klass);
                    NSString *ns = [NSString stringWithUTF8String:cname];
                    if (sysT) IpkAddActorType(sysT, ns);
                    if (g_sampledCombatClasses.count < 8 && ![g_sampledCombatClasses containsObject:ns]) {
                        [g_sampledCombatClasses addObject:ns];
                    }
                }

                if (IpkIsCombatWeaponClass(cname)) {
                    void *sysT = IpkClassToSystemType(klass);
                    NSString *ns = [NSString stringWithUTF8String:cname];
                    if (sysT) IpkAddWeaponType(sysT, ns);
                }
            }
        }
    }

    g_il2cppInited = YES;
}

// ============================================================================
// 2. DỮ LIỆU 5 CHỨC NĂNG ĐỘNG (METHOD PTR + FIELD PATCH) & RVA LOG
// ============================================================================
typedef struct {
    const char *title;
    const char *methodHints[4];
    const char *fieldHints[4];
    float modFloatVal;
    BOOL isBoolField;
    BOOL enabled;
    uintptr_t liveMethodPtr;
    size_t foundOffset;
    int patchedInstances;
    char status[24];
} IpkModItem;

static IpkModItem g_modItems[5] = {
    { "No Recoil",   { "DisableRecoil", "SetRecoil", "ApplyRecoil", NULL },   { "recoil", "kick", "shake", NULL },             0.0f,  NO,  NO, 0, 0, 0, "OFF" },
    { "Fast Reload", { "Reload", "OnReload", "FinishReload", NULL },          { "reload", "reloadTime", "reloadSpeed", NULL }, 0.1f,  NO,  NO, 0, 0, 0, "OFF" },
    { "Fire Rate",   { "Fire", "CanFire", "UpdateFireRate", NULL },           { "fireRate", "fireInterval", "cooldown", "rate" }, 0.03f, NO, NO, 0, 0, 0, "OFF" },
    { "Aim Assist",  { "UpdateAim", "AimAssist", "FindTarget", NULL },        { "aim", "autoAim", "target", "lock" },          1.0f,  YES, NO, 0, 0, 0, "OFF" },
    { "No Spread",   { "GetSpread", "CalculateSpread", "ResetSpread", NULL }, { "spread", "accuracy", "dispersion", NULL },    0.0f,  NO,  NO, 0, 0, 0, "OFF" }
};

static uintptr_t g_base = 0;
static int32_t g_baseIdx = -1;
static NSString *g_baseModName = @"UnityFramework";
static NSString *g_rvaLogText = @"";

static BOOL g_espEnabled = NO;
static BOOL g_aimCircleEnabled = NO;
static BOOL g_isAimLocked = NO;
static CGFloat g_circleRadius = 110.0;
static CGPoint g_aimTargetPoint = { 0, 0 };
static int g_lastLiveActorCount = 0;
static NSString *g_activeActorSource = @"None";

@interface IpkEspBox : NSObject
@property (nonatomic, assign) CGRect rect;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, assign) float distance;
@end
@implementation IpkEspBox
@end

static NSMutableArray<IpkEspBox *> *g_liveEspBoxes = nil;
static NSMutableArray<IpkEspBox *> *IpkLiveEspBoxes(void) {
    if (!g_liveEspBoxes) g_liveEspBoxes = [NSMutableArray array];
    return g_liveEspBoxes;
}

static uintptr_t IpkDetectBase(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "UnityFramework")) {
            g_baseIdx = (int32_t)i;
            g_baseModName = @"UnityFramework";
            return (uintptr_t)_dyld_get_image_header(i);
        }
    }
    g_baseIdx = 0;
    g_baseModName = @"MainBinary";
    return (uintptr_t)_dyld_get_image_header(0);
}

static void IpkApplyModsAndDynamicScanTick(void) {
    BOOL anyOn = NO;
    for (int i = 0; i < 5; i++) {
        if (g_modItems[i].enabled) { anyOn = YES; break; }
    }
    if (!anyOn) return;

    IpkInitIl2Cpp();
    if (!fn_domain_get || !fn_domain_get_assemblies || !fn_assembly_get_image ||
        !fn_image_get_class_count || !fn_image_get_class || !fn_class_get_name) {
        return;
    }

    for (int m = 0; m < 5; m++) {
        g_modItems[m].patchedInstances = 0;
    }

    void *domain = fn_domain_get();
    size_t aCount = 0;
    void **assemblies = domain ? fn_domain_get_assemblies(domain, &aCount) : NULL;
    if (assemblies && aCount > 0) {
        for (size_t a = 0; a < aCount; a++) {
            void *img = fn_assembly_get_image(assemblies[a]);
            if (!img) continue;
            size_t cCount = fn_image_get_class_count(img);
            size_t limit = MIN(cCount, (size_t)4000);

            for (size_t i = 0; i < limit; i++) {
                void *klass = fn_image_get_class(img, i);
                if (!klass) continue;
                const char *cname = fn_class_get_name(klass);
                if (!cname || IpkIsExcludedUiOrSettingClass(cname)) continue;

                for (int m = 0; m < 5; m++) {
                    IpkModItem *mod = &g_modItems[m];
                    if (!mod->enabled) continue;

                    if (mod->liveMethodPtr == 0) {
                        for (int mh = 0; mh < 4; mh++) {
                            if (!mod->methodHints[mh]) continue;
                            uintptr_t ptr = IpkResolveClassMethodPtr(klass, mod->methodHints[mh]);
                            if (ptr != 0) {
                                mod->liveMethodPtr = ptr;
                                break;
                            }
                        }
                    }

                    if (mod->foundOffset == 0 && fn_class_get_fields && fn_field_get_name && fn_field_get_offset) {
                        void *iter = NULL;
                        void *field = NULL;
                        while ((field = fn_class_get_fields(klass, &iter)) != NULL) {
                            const char *fname = fn_field_get_name(field);
                            if (!fname) continue;
                            for (int fh = 0; fh < 4; fh++) {
                                if (mod->fieldHints[fh] && strcasestr(fname, mod->fieldHints[fh])) {
                                    size_t off = fn_field_get_offset(field);
                                    if (off >= 0x10 && off <= 0x2000) {
                                        mod->foundOffset = off;
                                        break;
                                    }
                                }
                            }
                            if (mod->foundOffset != 0) break;
                        }
                    }
                }
            }
        }
    }

    if (icall_FindObjectsOfType) {
        int totalTypes = g_weaponTypeCount + g_actorTypeCount;
        for (int t = 0; t < totalTypes; t++) {
            void *sysType = (t < g_weaponTypeCount) ? g_weaponSysTypes[t] : g_actorSysTypes[t - g_weaponTypeCount];
            if (!sysType) continue;

            void *arrObj = icall_FindObjectsOfType(sysType);
            if (!IpkIsValidPtr(arrObj)) continue;

            uint64_t len = *(uint64_t *)((uintptr_t)arrObj + 0x18);
            if (len == 0 || len > 128) continue;
            void **items = (void **)((uintptr_t)arrObj + 0x20);

            for (uint64_t i = 0; i < len; i++) {
                void *inst = items[i];
                if (!IpkIsValidPtr(inst)) continue;

                for (int m = 0; m < 5; m++) {
                    IpkModItem *mod = &g_modItems[m];
                    if (!mod->enabled || mod->foundOffset == 0) continue;

                    uintptr_t fieldAddr = (uintptr_t)inst + mod->foundOffset;
                    if (mod->isBoolField) {
                        *(uint8_t *)fieldAddr = 1;
                    } else {
                        *(float *)fieldAddr = mod->modFloatVal;
                    }
                    mod->patchedInstances++;
                }
            }
        }
    }

    for (int m = 0; m < 5; m++) {
        IpkModItem *mod = &g_modItems[m];
        if (!mod->enabled) {
            snprintf(mod->status, sizeof(mod->status), "OFF");
        } else if (mod->patchedInstances > 0) {
            snprintf(mod->status, sizeof(mod->status), "OK (%d)", mod->patchedInstances);
        } else if (mod->liveMethodPtr != 0 || mod->foundOffset != 0) {
            snprintf(mod->status, sizeof(mod->status), "PTR_OK");
        } else {
            snprintf(mod->status, sizeof(mod->status), "NO_OBJ/FLD");
        }
    }
}

static void IpkRebuildRvaLog(void) {
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"Mod: %@ (#%d) | Base: 0x%lx\n", g_baseModName, g_baseIdx, (unsigned long)g_base];
    [sb appendFormat:@"IL2CPP=%@ | Assm:%zu Cls:%zu\n",
     g_il2cppSymbolsFound ? @"OK" : @"STRIPPED",
     g_scannedAssemblies,
     g_scannedClasses];
    [sb appendFormat:@"ESP:%@ (%d) | Aim:%@\n",
     g_espEnabled ? @"ON" : @"OFF",
     g_lastLiveActorCount,
     g_aimCircleEnabled ? (g_isAimLocked ? @"LOCKED" : @"SCAN") : @"OFF"];
    [sb appendString:@"------------------------------------\n"];

    int activeCount = 0;
    for (int i = 0; i < 5; i++) {
        IpkModItem *mod = &g_modItems[i];
        if (mod->enabled && (mod->patchedInstances > 0 || mod->liveMethodPtr != 0)) activeCount++;
        uint64_t rel = (mod->liveMethodPtr > g_base) ? (uint64_t)(mod->liveMethodPtr - g_base) : (uint64_t)mod->foundOffset;
        [sb appendFormat:@"• %s [0x%llx]: %s\n", mod->title, (unsigned long long)rel, mod->status];
    }

    if (g_sampledCombatClasses.count > 0) {
        [sb appendFormat:@"\nCls: %@", [[g_sampledCombatClasses subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)3, g_sampledCombatClasses.count))] componentsJoinedByString:@","]];
    }
    [sb appendFormat:@"\nActive Mods: %d/5", activeCount];
    g_rvaLogText = [sb copy];
}

// ============================================================================
// 3. CẬP NHẬT ESP THEO NHÂN VẬT THẬT & KIỂM TRA MỤC TIÊU TRONG VÒNG TRÒN AIM
// ============================================================================
static void IpkUpdateLiveEspAndAimState(CGSize viewSize) {
    [IpkLiveEspBoxes() removeAllObjects];
    g_lastLiveActorCount = 0;
    g_isAimLocked = NO;

    CGPoint screenCenter = CGPointMake(viewSize.width * 0.5, viewSize.height * 0.5);
    g_aimTargetPoint = screenCenter;

    if (!g_espEnabled && !g_aimCircleEnabled) return;

    IpkInitIl2Cpp();
    if (!icall_Camera_get_main || !icall_WorldToScreen || !icall_Component_get_transform ||
        !icall_Transform_get_position || !icall_FindObjectsOfType || g_actorTypeCount == 0) {
        return;
    }

    void *mainCam = icall_Camera_get_main();
    if (!IpkIsValidPtr(mainCam)) return;

    void *camTrans = icall_Component_get_transform(mainCam);
    IpkVec3 camPos = {0, 0, 0};
    if (IpkIsValidPtr(camTrans)) icall_Transform_get_position(camTrans, &camPos);

    int unityW = icall_Screen_get_width ? icall_Screen_get_width() : 0;
    int unityH = icall_Screen_get_height ? icall_Screen_get_height() : 0;
    CGFloat screenW = viewSize.width;
    CGFloat screenH = viewSize.height;
    CGFloat scaleX = (unityW > 0) ? (screenW / (CGFloat)unityW) : (1.0 / [UIScreen mainScreen].scale);
    CGFloat scaleY = (unityH > 0) ? (screenH / (CGFloat)unityH) : (1.0 / [UIScreen mainScreen].scale);

    CGFloat bestDistToCenter = g_circleRadius;

    for (int t = 0; t < g_actorTypeCount; t++) {
        void *sysType = g_actorSysTypes[t];
        if (!sysType) continue;

        void *arrObj = icall_FindObjectsOfType(sysType);
        if (!IpkIsValidPtr(arrObj)) continue;

        uint64_t len = *(uint64_t *)((uintptr_t)arrObj + 0x18);
        if (len == 0 || len > 64) continue;

        g_activeActorSource = g_actorClassNames[t] ?: @"Actor";
        void **items = (void **)((uintptr_t)arrObj + 0x20);

        for (uint64_t i = 0; i < len; i++) {
            void *comp = items[i];
            if (!IpkIsValidPtr(comp)) continue;

            void *trans = icall_Component_get_transform(comp);
            if (!IpkIsValidPtr(trans)) continue;

            IpkVec3 footPos = {0, 0, 0};
            icall_Transform_get_position(trans, &footPos);

            float dx = footPos.x - camPos.x;
            float dy = footPos.y - camPos.y;
            float dz = footPos.z - camPos.z;
            float dist = sqrtf(dx * dx + dy * dy + dz * dz);
            if (dist < 1.5f || dist > 260.0f) continue;

            IpkVec3 headPos = { footPos.x, footPos.y + 1.85f, footPos.z };
            IpkVec3 footScr = {0, 0, 0};
            IpkVec3 headScr = {0, 0, 0};

            icall_WorldToScreen(mainCam, &footPos, 2, &footScr);
            icall_WorldToScreen(mainCam, &headPos, 2, &headScr);

            if (footScr.z <= 0.1f || headScr.z <= 0.1f) continue;

            CGFloat fx = (CGFloat)footScr.x * scaleX;
            CGFloat hx = (CGFloat)headScr.x * scaleX;
            CGFloat fy = screenH - ((CGFloat)footScr.y * scaleY);
            CGFloat hy = screenH - ((CGFloat)headScr.y * scaleY);

            if (!isfinite(fx) || !isfinite(fy) || !isfinite(hy) || hy >= fy) continue;

            CGFloat boxH = MAX(18.0, MIN(screenH * 0.85, fy - hy));
            CGFloat boxW = MAX(12.0, boxH * 0.50);
            CGFloat cx = (fx + hx) * 0.5;
            CGFloat topY = fy - boxH;
            CGFloat aimPtY = topY + boxH * 0.25; // Vùng đầu/thân trên để aim

            if (cx < -40.0 || cx > screenW + 40.0 || topY < -40.0 || topY > screenH + 40.0) continue;

            if (g_aimCircleEnabled) {
                CGFloat dCenter = hypotf((float)(cx - screenCenter.x), (float)(aimPtY - screenCenter.y));
                if (dCenter <= bestDistToCenter) {
                    bestDistToCenter = dCenter;
                    g_isAimLocked = YES;
                    g_aimTargetPoint = CGPointMake(cx, aimPtY);
                }
            }

            if (g_espEnabled) {
                IpkEspBox *box = [[IpkEspBox alloc] init];
                box.rect = CGRectMake(cx - boxW * 0.5, topY, boxW, boxH);
                box.distance = dist;
                box.label = [NSString stringWithFormat:@"Enemy [%.0fm]", dist];
                [IpkLiveEspBoxes() addObject:box];
                g_lastLiveActorCount++;
            }
        }

        if (g_lastLiveActorCount > 0) break;
    }
}

// ============================================================================
// 4. ICON PNG TĨNH & ICON NGÔI NHÀ
// ============================================================================
static UIImage *IpkCyberIconPng(void) {
    NSString *customPath = [[NSBundle mainBundle] pathForResource:@"mod_icon" ofType:@"png"];
    if (customPath && [[NSFileManager defaultManager] fileExistsAtPath:customPath]) {
        UIImage *loaded = [UIImage imageWithContentsOfFile:customPath];
        if (loaded) return [loaded imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }

    CGSize size = CGSizeMake(34, 34);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *hex = [UIBezierPath bezierPath];
    [hex moveToPoint:CGPointMake(17, 2.5)];
    [hex addLineToPoint:CGPointMake(29.5, 9.8)];
    [hex addLineToPoint:CGPointMake(29.5, 24.2)];
    [hex addLineToPoint:CGPointMake(17, 31.5)];
    [hex addLineToPoint:CGPointMake(4.5, 24.2)];
    [hex addLineToPoint:CGPointMake(4.5, 9.8)];
    [hex closePath];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.13 green:0.08 blue:0.24 alpha:0.95].CGColor);
    [hex fill];
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.62 green:0.35 blue:0.96 alpha:1.0].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    [hex stroke];

    UIBezierPath *bolt = [UIBezierPath bezierPath];
    [bolt moveToPoint:CGPointMake(19.5, 6.5)];
    [bolt addLineToPoint:CGPointMake(10.0, 18.5)];
    [bolt addLineToPoint:CGPointMake(16.8, 18.5)];
    [bolt addLineToPoint:CGPointMake(14.8, 27.5)];
    [bolt addLineToPoint:CGPointMake(24.0, 15.5)];
    [bolt addLineToPoint:CGPointMake(17.5, 15.5)];
    [bolt closePath];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.35 green:0.88 blue:1.0 alpha:1.0].CGColor);
    [bolt fill];

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static UIImage *IpkHomeHouseIcon(void) {
    CGSize size = CGSizeMake(24, 24);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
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

// ============================================================================
// 5. LỚP OVERLAY VẼ ESP + VÒNG TRÒN AIM ĐỔI MÀU KHI AIM
// ============================================================================
@interface IpkLiveOverlayView : UIView
@end

@implementation IpkLiveOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    CGPoint center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));

    if (g_aimCircleEnabled) {
        // Đổi màu khi aim: Xanh ngọc khi đang dò, Đỏ cam khi có mục tiêu trong vòng tròn aim
        UIColor *ringColor = g_isAimLocked
            ? [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.96]
            : [UIColor colorWithRed:0.20 green:0.96 blue:0.54 alpha:0.90];

        CGContextSetStrokeColorWithColor(ctx, ringColor.CGColor);
        CGContextSetLineWidth(ctx, g_isAimLocked ? 2.4 : 1.7);
        CGContextStrokeEllipseInRect(ctx, CGRectMake(center.x - g_circleRadius,
                                                     center.y - g_circleRadius,
                                                     g_circleRadius * 2.0,
                                                     g_circleRadius * 2.0));

        if (g_isAimLocked) {
            CGContextMoveToPoint(ctx, center.x, center.y);
            CGContextAddLineToPoint(ctx, g_aimTargetPoint.x, g_aimTargetPoint.y);
            CGContextStrokePath(ctx);

            CGContextSetFillColorWithColor(ctx, ringColor.CGColor);
            CGContextFillEllipseInRect(ctx, CGRectMake(g_aimTargetPoint.x - 4.0,
                                                       g_aimTargetPoint.y - 4.0,
                                                       8.0, 8.0));
        }
    }

    if (g_espEnabled) {
        NSArray<IpkEspBox *> *boxes = IpkLiveEspBoxes();
        for (IpkEspBox *b in boxes) {
            UIColor *boxColor = (g_aimCircleEnabled && g_isAimLocked)
                ? [UIColor colorWithRed:1.0 green:0.58 blue:0.0 alpha:0.95]
                : [UIColor colorWithRed:1.0 green:0.25 blue:0.25 alpha:0.95];

            CGContextSetStrokeColorWithColor(ctx, boxColor.CGColor);
            CGContextSetLineWidth(ctx, 1.6);
            CGContextStrokeRect(ctx, b.rect);

            CGContextMoveToPoint(ctx, center.x, 16.0);
            CGContextAddLineToPoint(ctx, CGRectGetMidX(b.rect), CGRectGetMinY(b.rect));
            CGContextStrokePath(ctx);

            NSDictionary *attrs = @{
                NSFontAttributeName: [UIFont boldSystemFontOfSize:9.0],
                NSForegroundColorAttributeName: [UIColor whiteColor],
                NSBackgroundColorAttributeName: [UIColor colorWithWhite:0.05 alpha:0.78]
            };
            [b.label drawAtPoint:CGPointMake(b.rect.origin.x, MAX(14.0, b.rect.origin.y - 13.0))
                  withAttributes:attrs];
        }
    }
}
@end

// ============================================================================
// 6. GIAO DIỆN CHUẨN ẢNH 3 (ESP TRONG CỘT GIỮA + AIM THEO VÒNG TRÒN ĐỔI MÀU)
// ============================================================================
@class IpkUIController;

@interface IpkLockedRootVC : UIViewController
@property (nonatomic, copy) void (^onLayout)(void);
@end

@interface IpkPassWindow : UIWindow @end
@implementation IpkPassWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view || [hit isKindOfClass:[IpkLiveOverlayView class]]) {
        return nil;
    }
    return hit;
}
@end

@interface IpkUIController : NSObject
@property (nonatomic, strong) IpkPassWindow *win;
@property (nonatomic, strong) IpkLiveOverlayView *overlayView;
@property (nonatomic, strong) CADisplayLink *frameLink;

@property (nonatomic, strong) UIButton *fabBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *brandLbl;
@property (nonatomic, strong) UILabel *gameTitleLbl;
@property (nonatomic, strong) UIButton *closeBtn;
@property (nonatomic, strong) UIView *topDivider;

@property (nonatomic, strong) UIView *leftSidebar;
@property (nonatomic, strong) UIButton *homeNavBtn;
@property (nonatomic, strong) UIButton *modNavBtn;

@property (nonatomic, strong) UIView *homeCard;
@property (nonatomic, strong) UILabel *homeInfoLbl;

@property (nonatomic, strong) UIView *modMiddleCard;
@property (nonatomic, strong) UIView *modRightCard;
@property (nonatomic, strong) NSMutableArray<UILabel *> *switchLabels;
@property (nonatomic, strong) NSMutableArray<UISwitch *> *featureSwitches;

@property (nonatomic, strong) UILabel *espMiddleLbl;
@property (nonatomic, strong) UISwitch *espMiddleSwitch;

@property (nonatomic, strong) UILabel *aimCircleLbl;
@property (nonatomic, strong) UISwitch *aimCircleSwitch;
@property (nonatomic, strong) UILabel *radiusValLbl;
@property (nonatomic, strong) UISlider *radiusSlider;

@property (nonatomic, strong) UILabel *rvaHeaderLbl;
@property (nonatomic, strong) UITextView *rvaLogView;

+ (instancetype)shared;
- (UIWindowScene *)activeScene;
- (void)setup;
@end

@implementation IpkLockedRootVC
- (BOOL)shouldAutorotate { return NO; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIWindowScene *sc = [[IpkUIController shared] activeScene];
    UIInterfaceOrientation ori = sc ? sc.interfaceOrientation : UIInterfaceOrientationLandscapeRight;
    if (ori == UIInterfaceOrientationPortrait) return UIInterfaceOrientationMaskPortrait;
    if (ori == UIInterfaceOrientationPortraitUpsideDown) return UIInterfaceOrientationMaskPortraitUpsideDown;
    if (ori == UIInterfaceOrientationLandscapeLeft) return UIInterfaceOrientationMaskLandscapeLeft;
    return UIInterfaceOrientationMaskLandscapeRight;
}
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    UIWindowScene *sc = [[IpkUIController shared] activeScene];
    return (sc && sc.interfaceOrientation != UIInterfaceOrientationUnknown) ? sc.interfaceOrientation : UIInterfaceOrientationLandscapeRight;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.onLayout) self.onLayout();
}
@end

@implementation IpkUIController

+ (instancetype)shared {
    static IpkUIController *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[IpkUIController alloc] init]; });
    return inst;
}

- (UIWindowScene *)activeScene {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)sc;
            if (ws.activationState == UISceneActivationStateForegroundActive ||
                ws.activationState == UISceneActivationStateForegroundInactive) {
                return ws;
            }
        }
    }
    return nil;
}

- (CGRect)gameBounds {
    UIWindowScene *sc = [self activeScene];
    if (sc && !CGRectIsEmpty(sc.coordinateSpace.bounds)) {
        return sc.coordinateSpace.bounds;
    }
    return [UIScreen mainScreen].bounds;
}

- (void)positionPanelFollowingFab:(CGRect)b {
    CGRect fab = self.fabBtn.frame;
    BOOL portrait = (b.size.height > b.size.width);
    CGFloat pw = portrait ? MIN(360.0, b.size.width - 16.0) : MIN(560.0, b.size.width - fab.size.width - 28.0);
    CGFloat ph = portrait ? MIN(410.0, b.size.height - fab.size.height - 64.0) : MIN(312.0, b.size.height - 20.0);

    CGFloat px = fab.origin.x + fab.size.width + 10.0;
    if (px + pw > b.size.width - 8.0) {
        px = fab.origin.x - pw - 10.0;
    }
    px = MIN(MAX(8.0, px), MAX(8.0, b.size.width - pw - 8.0));

    CGFloat py = fab.origin.y - 20.0;
    py = MIN(MAX(10.0, py), MAX(10.0, b.size.height - ph - 10.0));

    self.panel.frame = CGRectMake(px, py, pw, ph);
}

- (void)layoutSubviewsOnly {
    if (!self.win || !self.panel) return;
    CGRect b = [self gameBounds];
    self.win.frame = b;
    self.win.rootViewController.view.frame = b;
    self.overlayView.frame = b;

    CGFloat fx = MIN(MAX(10.0, self.fabBtn.frame.origin.x), MAX(10.0, b.size.width - 54.0));
    CGFloat fy = MIN(MAX(36.0, self.fabBtn.frame.origin.y), MAX(36.0, b.size.height - 60.0));
    self.fabBtn.frame = CGRectMake(fx, fy, 44, 44);

    [self positionPanelFollowingFab:b];

    CGFloat pw = self.panel.frame.size.width;
    CGFloat ph = self.panel.frame.size.height;

    self.brandLbl.frame = CGRectMake(14, 10, 110, 24);
    self.closeBtn.frame = CGRectMake(pw - 36, 10, 24, 24);
    self.gameTitleLbl.frame = CGRectMake(126, 10, MAX(60.0, pw - 170.0), 24);
    self.topDivider.frame = CGRectMake(12, 40, pw - 24, 1);

    CGFloat bodyY = 48.0;
    CGFloat bodyH = ph - bodyY - 12.0;
    CGFloat sideW = 68.0;

    self.leftSidebar.frame = CGRectMake(12, bodyY, sideW, bodyH);
    self.homeNavBtn.frame = CGRectMake(6, 8, sideW - 12, 42);
    self.modNavBtn.frame = CGRectMake(6, 58, sideW - 12, 42);

    CGFloat contentX = 12 + sideW + 8.0;
    CGFloat contentW = pw - contentX - 12.0;

    self.homeCard.frame = CGRectMake(contentX, bodyY, contentW, bodyH);
    self.homeInfoLbl.frame = CGRectMake(12, 10, contentW - 24, bodyH - 20);

    CGFloat midW = contentW * 0.50;
    CGFloat rightW = contentW - midW - 8.0;
    self.modMiddleCard.frame = CGRectMake(contentX, bodyY, midW, bodyH);
    self.modRightCard.frame = CGRectMake(contentX + midW + 8.0, bodyY, rightW, bodyH);

    // 5 chức năng + 1 ESP + 1 Aim theo vòng tròn = 7 dòng gọn gàng trong cột giữa
    CGFloat rowH = 24.0;
    for (int i = 0; i < 5 && i < (int)self.switchLabels.count; i++) {
        CGFloat ry = 6.0 + i * rowH;
        self.switchLabels[(NSUInteger)i].frame = CGRectMake(10, ry, midW - 56.0, 20);
        UISwitch *sw = self.featureSwitches[(NSUInteger)i];
        sw.center = CGPointMake(midW - 26.0, ry + 10.0);
    }

    CGFloat espY = 6.0 + 5 * rowH;
    self.espMiddleLbl.frame = CGRectMake(10, espY, midW - 56.0, 20);
    self.espMiddleSwitch.center = CGPointMake(midW - 26.0, espY + 10.0);

    CGFloat aimY = 6.0 + 6 * rowH;
    self.aimCircleLbl.frame = CGRectMake(10, aimY, midW - 56.0, 20);
    self.aimCircleSwitch.center = CGPointMake(midW - 26.0, aimY + 10.0);

    CGFloat sliderY = MIN(bodyH - 24.0, aimY + 23.0);
    self.radiusValLbl.frame = CGRectMake(10, sliderY, 44, 20);
    self.radiusSlider.frame = CGRectMake(54, sliderY, MAX(40.0, midW - 64.0), 20);

    self.rvaHeaderLbl.frame = CGRectMake(10, 8, rightW - 20, 18);
    self.rvaLogView.frame = CGRectMake(8, 28, rightW - 16, MAX(40.0, bodyH - 36.0));
}

- (void)setup {
    if (self.win) {
        [self layoutSubviewsOnly];
        self.win.hidden = NO;
        return;
    }

    g_base = IpkDetectBase();
    IpkInitIl2Cpp();
    IpkRebuildRvaLog();

    CGRect b = [self gameBounds];
    UIWindowScene *sc = [self activeScene];
    self.win = sc ? [[IpkPassWindow alloc] initWithWindowScene:sc]
                  : [[IpkPassWindow alloc] initWithFrame:b];
    self.win.frame = b;
    self.win.windowLevel = UIWindowLevelNormal + 10;
    self.win.backgroundColor = [UIColor clearColor];

    IpkLockedRootVC *rootVC = [[IpkLockedRootVC alloc] init];
    rootVC.view.frame = b;
    rootVC.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) weakSelf = self;
    rootVC.onLayout = ^{ [weakSelf layoutSubviewsOnly]; };
    self.win.rootViewController = rootVC;

    self.overlayView = [[IpkLiveOverlayView alloc] initWithFrame:b];
    self.overlayView.hidden = YES;
    [rootVC.view addSubview:self.overlayView];

    UIColor *panelBg = [UIColor colorWithRed:0.06 green:0.06 blue:0.09 alpha:0.95];
    UIColor *cardBg  = [UIColor colorWithRed:0.10 green:0.09 blue:0.16 alpha:0.88];
    UIColor *violet  = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    UIColor *borderV = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];

    self.fabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fabBtn.frame = CGRectMake(16, 110, 44, 44);
    self.fabBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.05 blue:0.10 alpha:0.95];
    self.fabBtn.layer.cornerRadius = 22.0;
    self.fabBtn.layer.borderWidth = 1.6;
    self.fabBtn.layer.borderColor = borderV.CGColor;
    self.fabBtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.fabBtn setImage:IpkCyberIconPng() forState:UIControlStateNormal];
    [self.fabBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragFab:)];
    [self.fabBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.fabBtn];

    self.panel = [[UIView alloc] initWithFrame:CGRectZero];
    self.panel.backgroundColor = panelBg;
    self.panel.layer.cornerRadius = 14.0;
    self.panel.layer.borderWidth = 1.5;
    self.panel.layer.borderColor = borderV.CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.brandLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.brandLbl.text = @"@Ipkill_21";
    self.brandLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.brandLbl.font = [UIFont boldSystemFontOfSize:13.5];
    [self.panel addSubview:self.brandLbl];

    NSString *appName = [[NSBundle mainBundle] infoDictionary][@"CFBundleDisplayName"]
        ?: ([[NSBundle mainBundle] infoDictionary][@"CFBundleName"] ?: @"GAME");
    self.gameTitleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.gameTitleLbl.text = [appName uppercaseString];
    self.gameTitleLbl.textColor = [UIColor whiteColor];
    self.gameTitleLbl.font = [UIFont boldSystemFontOfSize:13.0];
    self.gameTitleLbl.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:self.gameTitleLbl];

    self.closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closeBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.13 blue:0.24 alpha:0.95];
    self.closeBtn.layer.cornerRadius = 7.0;
    [self.closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [self.closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:self.closeBtn];

    self.topDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.topDivider.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.45];
    [self.panel addSubview:self.topDivider];

    self.leftSidebar = [[UIView alloc] initWithFrame:CGRectZero];
    self.leftSidebar.backgroundColor = cardBg;
    self.leftSidebar.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.leftSidebar];

    self.homeNavBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeNavBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
    self.homeNavBtn.layer.cornerRadius = 8.0;
    [self.homeNavBtn setImage:IpkHomeHouseIcon() forState:UIControlStateNormal];
    [self.homeNavBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [self.leftSidebar addSubview:self.homeNavBtn];

    self.modNavBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modNavBtn.backgroundColor = violet;
    self.modNavBtn.layer.cornerRadius = 8.0;
    [self.modNavBtn setTitle:@"MOD" forState:UIControlStateNormal];
    [self.modNavBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modNavBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.modNavBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [self.leftSidebar addSubview:self.modNavBtn];

    self.homeCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.homeCard.backgroundColor = cardBg;
    self.homeCard.layer.cornerRadius = 10.0;
    self.homeCard.hidden = YES;
    [self.panel addSubview:self.homeCard];

    self.homeInfoLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeInfoLbl.numberOfLines = 0;
    self.homeInfoLbl.textColor = [UIColor whiteColor];
    self.homeInfoLbl.font = [UIFont systemFontOfSize:11.0];
    struct utsname sysInfo;
    uname(&sysInfo);
    NSString *machine = [NSString stringWithCString:sysInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS";
    NSString *osVer = [[UIDevice currentDevice] systemVersion] ?: @"";
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
    NSString *ver = [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"] ?: @"1.0";
    self.homeInfoLbl.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Thiết bị: %@ (iOS %@)\n• Phiên bản game: v%@\n• Module: %@ (Base: 0x%lx)",
                             bid, machine, osVer, ver, g_baseModName, (unsigned long)g_base];
    [self.homeCard addSubview:self.homeInfoLbl];

    self.modMiddleCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.modMiddleCard.backgroundColor = cardBg;
    self.modMiddleCard.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.modMiddleCard];

    self.switchLabels = [NSMutableArray arrayWithCapacity:5];
    self.featureSwitches = [NSMutableArray arrayWithCapacity:5];

    for (int i = 0; i < 5; i++) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectZero];
        lbl.text = [NSString stringWithUTF8String:g_modItems[i].title];
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont boldSystemFontOfSize:10.0];
        [self.modMiddleCard addSubview:lbl];
        [self.switchLabels addObject:lbl];

        UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
        sw.tag = 300 + i;
        sw.onTintColor = violet;
        sw.transform = CGAffineTransformMakeScale(0.62, 0.62);
        [sw addTarget:self action:@selector(onFeatureSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        [self.modMiddleCard addSubview:sw];
        [self.featureSwitches addObject:sw];
    }

    // Công tắc ESP nằm trong cột giữa
    self.espMiddleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.espMiddleLbl.text = @"ESP";
    self.espMiddleLbl.textColor = [UIColor colorWithRed:0.45 green:0.85 blue:1.0 alpha:1.0];
    self.espMiddleLbl.font = [UIFont boldSystemFontOfSize:10.0];
    [self.modMiddleCard addSubview:self.espMiddleLbl];

    self.espMiddleSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.espMiddleSwitch.onTintColor = [UIColor colorWithRed:0.20 green:0.65 blue:0.95 alpha:1.0];
    self.espMiddleSwitch.transform = CGAffineTransformMakeScale(0.62, 0.62);
    [self.espMiddleSwitch addTarget:self action:@selector(onEspMiddleSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.modMiddleCard addSubview:self.espMiddleSwitch];

    // Công tắc Aim theo vòng tròn + Slider
    self.aimCircleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.aimCircleLbl.text = @"Aim theo vòng tròn";
    self.aimCircleLbl.textColor = [UIColor colorWithRed:0.55 green:0.98 blue:0.72 alpha:1.0];
    self.aimCircleLbl.font = [UIFont boldSystemFontOfSize:10.0];
    [self.modMiddleCard addSubview:self.aimCircleLbl];

    self.aimCircleSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    self.aimCircleSwitch.onTintColor = [UIColor colorWithRed:0.25 green:0.78 blue:0.48 alpha:1.0];
    self.aimCircleSwitch.transform = CGAffineTransformMakeScale(0.62, 0.62);
    [self.aimCircleSwitch addTarget:self action:@selector(onAimCircleSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [self.modMiddleCard addSubview:self.aimCircleSwitch];

    self.radiusValLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.radiusValLbl.text = [NSString stringWithFormat:@"R:%.0f", g_circleRadius];
    self.radiusValLbl.textColor = [UIColor colorWithRed:0.55 green:0.98 blue:0.72 alpha:1.0];
    self.radiusValLbl.font = [UIFont boldSystemFontOfSize:9.5];
    [self.modMiddleCard addSubview:self.radiusValLbl];

    self.radiusSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.radiusSlider.minimumValue = 25.0;
    self.radiusSlider.maximumValue = 220.0;
    self.radiusSlider.value = (float)g_circleRadius;
    self.radiusSlider.minimumTrackTintColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.55 alpha:1.0];
    [self.radiusSlider addTarget:self action:@selector(onRadiusSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.modMiddleCard addSubview:self.radiusSlider];

    self.modRightCard = [[UIView alloc] initWithFrame:CGRectZero];
    self.modRightCard.backgroundColor = cardBg;
    self.modRightCard.layer.cornerRadius = 10.0;
    [self.panel addSubview:self.modRightCard];

    self.rvaHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.rvaHeaderLbl.text = @"RVA LOG";
    self.rvaHeaderLbl.textColor = [UIColor colorWithRed:0.75 green:0.52 blue:1.0 alpha:1.0];
    self.rvaHeaderLbl.font = [UIFont boldSystemFontOfSize:11.0];
    [self.modRightCard addSubview:self.rvaHeaderLbl];

    self.rvaLogView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.rvaLogView.backgroundColor = [UIColor clearColor];
    self.rvaLogView.editable = NO;
    self.rvaLogView.selectable = YES;
    self.rvaLogView.textContainerInset = UIEdgeInsetsMake(0, 0, 0, 0);
    self.rvaLogView.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    self.rvaLogView.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.rvaLogView.text = g_rvaLogText;
    [self.modRightCard addSubview:self.rvaLogView];

    self.frameLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayTick)];
    self.frameLink.preferredFramesPerSecond = 30;
    [self.frameLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [self layoutSubviewsOnly];
    self.win.hidden = NO;
}

- (void)refreshOverlayVisibility {
    self.overlayView.hidden = (!g_espEnabled && !g_aimCircleEnabled);
    [self.overlayView setNeedsDisplay];
}

- (void)onDisplayTick {
    BOOL prevLock = g_isAimLocked;
    IpkApplyModsAndDynamicScanTick();
    if (g_espEnabled || g_aimCircleEnabled) {
        IpkUpdateLiveEspAndAimState([self gameBounds].size);
        [self refreshOverlayVisibility];
        if (prevLock != g_isAimLocked && !self.panel.hidden) {
            IpkRebuildRvaLog();
            self.rvaLogView.text = g_rvaLogText;
        }
    }
}

- (void)onFeatureSwitchChanged:(UISwitch *)sender {
    int idx = (int)(sender.tag - 300);
    if (idx >= 0 && idx < 5) {
        g_modItems[idx].enabled = sender.isOn;
        if (!sender.isOn) {
            snprintf(g_modItems[idx].status, sizeof(g_modItems[idx].status), "OFF");
        }
        IpkApplyModsAndDynamicScanTick();
        IpkRebuildRvaLog();
        self.rvaLogView.text = g_rvaLogText;
    }
}

- (void)onEspMiddleSwitchChanged:(UISwitch *)sender {
    g_espEnabled = sender.isOn;
    if (g_espEnabled) {
        IpkUpdateLiveEspAndAimState([self gameBounds].size);
    }
    IpkRebuildRvaLog();
    self.rvaLogView.text = g_rvaLogText;
    [self refreshOverlayVisibility];
}

- (void)onAimCircleSwitchChanged:(UISwitch *)sender {
    g_aimCircleEnabled = sender.isOn;
    if (!g_aimCircleEnabled) {
        g_isAimLocked = NO;
    } else {
        IpkUpdateLiveEspAndAimState([self gameBounds].size);
    }
    IpkRebuildRvaLog();
    self.rvaLogView.text = g_rvaLogText;
    [self refreshOverlayVisibility];
}

- (void)onRadiusSliderChanged:(UISlider *)slider {
    g_circleRadius = (CGFloat)slider.value;
    self.radiusValLbl.text = [NSString stringWithFormat:@"R:%.0f", g_circleRadius];
    if (g_aimCircleEnabled) {
        IpkUpdateLiveEspAndAimState([self gameBounds].size);
        [self.overlayView setNeedsDisplay];
    }
}

- (void)showHomeTab {
    self.homeCard.hidden = NO;
    self.modMiddleCard.hidden = YES;
    self.modRightCard.hidden = YES;
    self.homeNavBtn.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    self.modNavBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
}

- (void)showModTab {
    self.homeCard.hidden = YES;
    self.modMiddleCard.hidden = NO;
    self.modRightCard.hidden = NO;
    self.modNavBtn.backgroundColor = [UIColor colorWithRed:0.46 green:0.20 blue:0.84 alpha:1.0];
    self.homeNavBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.95];
    IpkRebuildRvaLog();
    self.rvaLogView.text = g_rvaLogText;
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self positionPanelFollowingFab:[self gameBounds]];
        [self layoutSubviewsOnly];
        IpkRebuildRvaLog();
        self.rvaLogView.text = g_rvaLogText;
    }
}

- (void)closePanel {
    self.panel.hidden = YES;
}

- (void)dragFab:(UIPanGestureRecognizer *)pan {
    CGRect b = [self gameBounds];
    CGPoint d = [pan translationInView:self.win];
    CGFloat nx = MIN(MAX(10.0, self.fabBtn.frame.origin.x + d.x), MAX(10.0, b.size.width - 54.0));
    CGFloat ny = MIN(MAX(36.0, self.fabBtn.frame.origin.y + d.y), MAX(36.0, b.size.height - 60.0));
    self.fabBtn.frame = CGRectMake(nx, ny, 44, 44);
    [pan setTranslation:CGPointZero inView:self.win];

    if (!self.panel.hidden) {
        [self positionPanelFollowingFab:b];
        [self layoutSubviewsOnly];
    }
}

@end

// ============================================================================
// 7. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkUIController shared] setup];
            });
        });

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkUIController shared] setup];
            });
        }];
    }
}
