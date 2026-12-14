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
// 0. BYPASS SHIELD
// ============================================================================
static const char *kTargetDylibName = "UrbanBypass.dylib";
static const char *kTargetDylibAlt  = "Tweak.dylib";

static int (*orig_ptrace)(int, int, void *, int);
static int hook_ptrace(int req, int pid, void *addr, int data) {
    if (req == 31) return 0;
    return orig_ptrace ? orig_ptrace(req, pid, addr, data) : 0;
}

static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int ret = orig_sysctl ? orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen) : -1;
    if (name && namelen >= 2 && name[0] == 1 && (name[1] == 14 || name[1] == 3) &&
        ret == 0 && oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        struct kinfo_proc *info = (struct kinfo_proc *)oldp;
        info->kp_proc.p_flag &= ~0x00000800;
    }
    return ret;
}

static uint32_t (*orig_dyld_image_count)(void);
static uint32_t hook_dyld_image_count(void) {
    uint32_t c = orig_dyld_image_count ? orig_dyld_image_count() : 0;
    return c > 0 ? c - 1 : 0;
}

static const char* (*orig_dyld_get_image_name)(uint32_t);
static const char* hook_dyld_get_image_name(uint32_t idx) {
    const char *n = orig_dyld_get_image_name ? orig_dyld_get_image_name(idx) : NULL;
    if (n && (strstr(n, kTargetDylibName) || strstr(n, kTargetDylibAlt))) {
        return "/usr/lib/system/libsystem_kernel.dylib";
    }
    return n;
}

static NSArray *(*orig_windows)(id, SEL);
static NSArray *hook_windows(id self, SEL _cmd) {
    NSArray *wins = orig_windows ? orig_windows(self, _cmd) : @[];
    NSMutableArray *filtered = [NSMutableArray array];
    for (UIWindow *w in wins) {
        NSString *cls = NSStringFromClass([w class]);
        if ([cls containsString:@"TransparentWindow"] || [cls containsString:@"Bypass"] || [cls containsString:@"Passthrough"]) continue;
        [filtered addObject:w];
    }
    return filtered;
}

static int (*orig_stat)(const char *, struct stat *);
static int hook_stat(const char *path, struct stat *buf) {
    if (path && (strstr(path, "Cydia") || strstr(path, "Sileo") ||
                 strstr(path, "substrate") || strstr(path, "frida") ||
                 strstr(path, "cycript") || strstr(path, "UrbanBypass") ||
                 strstr(path, "Tweak.dylib"))) return -1;
    return orig_stat ? orig_stat(path, buf) : -1;
}

static int (*orig_access)(const char *, int);
static int hook_access(const char *path, int mode) {
    if (path && (strstr(path, "Cydia") || strstr(path, "Sileo") ||
                 strstr(path, "substrate") || strstr(path, "frida") ||
                 strstr(path, "UrbanBypass") || strstr(path, "Tweak.dylib"))) return -1;
    return orig_access ? orig_access(path, mode) : -1;
}

static int (*orig_csops)(pid_t, unsigned int, void *, size_t);
static int hook_csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize) {
    if (ops == 0) { if (useraddr) memset(useraddr, 0, usersize); return 0; }
    return orig_csops ? orig_csops(pid, ops, useraddr, usersize) : 0;
}

static char* (*orig_strstr)(const char *, const char *);
static char* hook_strstr(const char *haystack, const char *needle) {
    if (needle && (strcmp(needle, "substrate") == 0 ||
                   strcmp(needle, "frida") == 0 ||
                   strcmp(needle, "cycript") == 0 ||
                   strstr(needle, "UrbanBypass") ||
                   strstr(needle, "Tweak.dylib"))) return NULL;
    return orig_strstr ? orig_strstr(haystack, needle) : NULL;
}

static void InstallUrbanBypass(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        #define SAFE_HOOK(symName, hookFn, origVar) do { \
            void *_t = dlsym(RTLD_DEFAULT, symName); \
            if (_t) MSHookFunction(_t, (void *)(hookFn), (void **)&(origVar)); \
        } while(0)
        SAFE_HOOK("ptrace", hook_ptrace, orig_ptrace);
        SAFE_HOOK("sysctl", hook_sysctl, orig_sysctl);
        SAFE_HOOK("_dyld_image_count", hook_dyld_image_count, orig_dyld_image_count);
        SAFE_HOOK("_dyld_get_image_name", hook_dyld_get_image_name, orig_dyld_get_image_name);
        SAFE_HOOK("stat", hook_stat, orig_stat);
        SAFE_HOOK("access", hook_access, orig_access);
        SAFE_HOOK("csops", hook_csops, orig_csops);
        SAFE_HOOK("strstr", hook_strstr, orig_strstr);
        Class appClass = objc_getClass("UIApplication");
        if (appClass) {
            Method m = class_getInstanceMethod(appClass, @selector(windows));
            if (m) MSHookFunction((void *)method_getImplementation(m), (void *)hook_windows, (void **)&orig_windows);
        }
    });
}

// ============================================================================
// 1. TELEMETRY READ-ONLY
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
        @"Module: %@ (#%d) @ 0x%lx\nDyld Images: %u\nP_TRACED: %@\nJB Path Hits: %d/5",
        g_imgName, g_imgIdx, (unsigned long)g_imgBase, dylibs,
        traced ? @"YES" : @"NO", jbPaths];
}

// ============================================================================
// 2. IL2CPP RUNTIME SCANNER + SYMTAB RVA SCANNER
// ============================================================================
typedef void* (*il2cpp_domain_get_t)(void);
typedef void** (*il2cpp_domain_get_assemblies_t)(void *domain, size_t *size);
typedef void* (*il2cpp_assembly_get_image_t)(void *assembly);
typedef size_t (*il2cpp_image_get_class_count_t)(void *image);
typedef void* (*il2cpp_image_get_class_t)(void *image, size_t index);
typedef const char* (*il2cpp_class_get_name_t)(void *klass);
typedef const char* (*il2cpp_class_get_namespace_t)(void *klass);
typedef void* (*il2cpp_class_get_fields_t)(void *klass, void **iter);
typedef const char* (*il2cpp_field_get_name_t)(void *field);
typedef size_t (*il2cpp_field_get_offset_t)(void *field);
typedef void* (*il2cpp_class_get_methods_t)(void *klass, void **iter);
typedef const char* (*il2cpp_method_get_name_t)(void *method);

static il2cpp_domain_get_t fn_domain_get = NULL;
static il2cpp_domain_get_assemblies_t fn_domain_get_assemblies = NULL;
static il2cpp_assembly_get_image_t fn_assembly_get_image = NULL;
static il2cpp_image_get_class_count_t fn_image_get_class_count = NULL;
static il2cpp_image_get_class_t fn_image_get_class = NULL;
static il2cpp_class_get_name_t fn_class_get_name = NULL;
static il2cpp_class_get_namespace_t fn_class_get_namespace = NULL;
static il2cpp_class_get_fields_t fn_class_get_fields = NULL;
static il2cpp_field_get_name_t fn_field_get_name = NULL;
static il2cpp_field_get_offset_t fn_field_get_offset = NULL;
static il2cpp_class_get_methods_t fn_class_get_methods = NULL;
static il2cpp_method_get_name_t fn_method_get_name = NULL;

static uintptr_t g_scanBase = 0;
static int32_t g_scanBaseIdx = -1;
static NSString *g_scanBaseName = @"UnityFramework";
static BOOL g_scanDone = NO;
static BOOL g_scanIl2CppOk = NO;
static BOOL g_symtabFound = NO;
static size_t g_scanAssmTotal = 0;
static size_t g_scanClsTotal = 0;
static size_t g_symtabTotal = 0;
static NSMutableArray<NSString *> *g_scanEntries = nil;
static NSString *g_scanOutputLog = @"";

static BOOL IpkScanPtrSane(const void *p) {
    uintptr_t v = (uintptr_t)p;
    return (v >= 0x100000000ULL && v <= 0x2FFFFFFFFFULL && (v % 8 == 0));
}

static BOOL IpkScanAddrReadable(const void *addr, size_t len) {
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

static uintptr_t IpkScanFindBase(void) {
    for (int32_t i = 0; i < 4096; i++) {
        const char *name = _dyld_get_image_name((uint32_t)i);
        if (!name) break;
        if (strstr(name, "UnityFramework")) {
            g_scanBaseIdx = i;
            g_scanBaseName = @"UnityFramework";
            return (uintptr_t)_dyld_get_image_header((uint32_t)i);
        }
    }
    g_scanBaseIdx = 0;
    g_scanBaseName = @"MainBinary";
    return (uintptr_t)_dyld_get_image_header(0);
}

static BOOL IpkScanMatchClass(const char *cname) {
    if (!cname || cname[0] == '\0') return NO;
    const char *keys[] = { "AimAssist", "AutoAim", "Bullet", "Projectile", "Tracer",
        "GameCamera", "ViewMatrix", "ProjectionMatrix", "Bounds", "OutlineRenderView", "LineRenderer" };
    for (int i = 0; i < 11; i++) if (strcasestr(cname, keys[i])) return YES;
    return NO;
}

static BOOL IpkScanMatchField(const char *fname) {
    if (!fname || fname[0] == '\0') return NO;
    const char *keys[] = { "AutoAimRect", "AutoAimEnableVertical",
        "AutoAimInAdsCenterX", "AutoAimInAdsCenterY", "AutoAimInAdsSpeedPerSec",
        "viewMatrix", "ViewMatrix", "projectionMatrix",
        "m_WorldToCameraMatrix", "m_StereoViewMatrix", "TargetBounds" };
    for (int i = 0; i < 11; i++) if (strcasestr(fname, keys[i])) return YES;
    return NO;
}

static BOOL IpkScanMatchMethod(const char *mname) {
    if (!mname || mname[0] == '\0') return NO;
    const char *keys[] = { "ApplyAutoAimIfNeeded", "GetAimAssistCorrectionDegrees",
        "GetAimAssistInfluenceDegrees", "GetAutoAimCorrectionDegrees",
        "ResolveAutoAimEnabled", "IsAimAssistEnabled", "IsAutoAimEnabled",
        "BuildProjectile", "BuildProjectiles", "SpawnProjectiles",
        "InterpolateProjectiles", "HandleProjectileHits",
        "TryGetBulletSurfacePenetration", "CalculatePenetration",
        "GetMatricesAndCameraPosition", "SetViewMatrix",
        "GetUnityProjectionMatrix", "GetGPUProjectionMatrix",
        "BoundsFromTransform", "GetBoundsRect", "ShowOutline",
        "InitializeLineRenderer", "UpdateLineRenderer", "DrawLine" };
    for (int i = 0; i < 24; i++) if (strcasestr(mname, keys[i])) return YES;
    return NO;
}

static BOOL IpkMatchSymtabAimEsp(const char *symName) {
    if (!symName || symName[0] == '\0') return NO;

    const char *skipKeys[] = {
        "Sprite", "Shader", "Material", "Texture", "Audio", "Sound",
        "Canvas", "Button", "Scroll", "Animation", "Animator", "Particle",
        "AppsFlyer", "UnityIAP", "UnityApp", "UnityFacebook",
        "UnitySetMax", "PlayerSetting", "NEW_PLAYERS", "Adjust",
        "Firebase", "Facebook", "Swift", "std::__", "___ZTV", "___ZTI"
    };
    for (int i = 0; i < 26; i++) {
        if (strcasestr(symName, skipKeys[i])) return NO;
    }
    if (strncasecmp(symName, "_Unity", 6) == 0) return NO;
    if (strncasecmp(symName, "Unity", 5) == 0) return NO;

    const char *keepKeys[] = {
        "AimAssist", "AutoAim", "AimBot", "AimCorrection",
        "FireBullet", "SpawnBullet", "BulletHit", "ProjectileHit",
        "ApplyDamage", "TakeDamage", "DealDamage", "CalculateDamage",
        "GetHealth", "SetHealth", "get_Health", "set_Health",
        "GetPlayer", "get_Player", "LocalPlayer", "PlayerController",
        "GetCamera", "MainCamera", "ViewMatrix", "WorldToScreen",
        "GetTransform", "get_transform", "GetPosition", "get_position"
    };
    for (int i = 0; i < 28; i++) {
        if (strcasestr(symName, keepKeys[i])) return YES;
    }
    return NO;
}

static void *IpkSymtabLookupSymbol(uintptr_t baseAddr, const char *symName) {
    if (!baseAddr || !symName || symName[0] == '\0') return NULL;
    const struct mach_header_64 *hdr = (const struct mach_header_64 *)baseAddr;
    if (hdr->magic != MH_MAGIC_64) return NULL;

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
    if (!symtab || !linkedit || symtab->nsyms == 0) return NULL;

    intptr_t slide = 0;
    for (int32_t i = 0; i < 4096; i++) {
        if ((uintptr_t)_dyld_get_image_header((uint32_t)i) == baseAddr) {
            slide = _dyld_get_image_vmaddr_slide((uint32_t)i);
            break;
        }
    }
    uintptr_t linkeditBase = (uintptr_t)linkedit->vmaddr + slide;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkeditBase + symtab->symoff - linkedit->fileoff);
    const char *strtab = (const char *)(linkeditBase + symtab->stroff - linkedit->fileoff);

    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        if (syms[i].n_un.n_strx == 0 || syms[i].n_value == 0) continue;
        const char *name = strtab + syms[i].n_un.n_strx;
        if (name[0] == '_' && strcmp(name + 1, symName) == 0) {
            return (void *)((uintptr_t)syms[i].n_value + slide);
        }
    }
    return NULL;
}

static void IpkScanSymtabRVA(uintptr_t baseAddr, NSMutableArray<NSString *> *outEntries, NSUInteger maxItems) {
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
        [outEntries addObject:@"[SYMTAB] Stripped (no symbols)"];
        return;
    }
    g_symtabTotal = symtab->nsyms;
    g_symtabFound = YES;

    intptr_t slide = 0;
    for (int32_t i = 0; i < 4096; i++) {
        if ((uintptr_t)_dyld_get_image_header((uint32_t)i) == baseAddr) {
            slide = _dyld_get_image_vmaddr_slide((uint32_t)i);
            break;
        }
    }
    uintptr_t linkeditBase = (uintptr_t)linkedit->vmaddr + slide;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkeditBase + symtab->symoff - linkedit->fileoff);
    const char *strtab = (const char *)(linkeditBase + symtab->stroff - linkedit->fileoff);

    int hits = 0;
    for (uint32_t i = 0; i < symtab->nsyms && hits < (int)maxItems; i++) {
        if (syms[i].n_un.n_strx == 0 || syms[i].n_value == 0) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;

        const char *name = strtab + syms[i].n_un.n_strx;
        if (!IpkMatchSymtabAimEsp(name)) continue;

        uintptr_t actual = (uintptr_t)syms[i].n_value + slide;
        uint64_t rva = (uint64_t)(actual - baseAddr);
        [outEntries addObject:[NSString stringWithFormat:@"[RVA 0x%llx] %s",
                               (unsigned long long)rva, name]];
        hits++;
    }

    if (hits == 0) {
        [outEntries addObject:[NSString stringWithFormat:@"[SYMTAB] %u symbols, 0 matched Aim/ESP filter",
                               symtab->nsyms]];
    }
}

static void *IpkResolveSymbolAcrossImages(const char *symName) {
    if (!symName || symName[0] == '\0') return NULL;
    void *sym = dlsym(RTLD_DEFAULT, symName);
    if (sym) return sym;

    uintptr_t ufBase = 0;
    for (int32_t i = 0; i < 4096; i++) {
        const char *p = _dyld_get_image_name((uint32_t)i);
        if (!p) break;
        if (strstr(p, "UnityFramework")) {
            ufBase = (uintptr_t)_dyld_get_image_header((uint32_t)i);
            break;
        }
    }
    if (ufBase) {
        void *found = IpkSymtabLookupSymbol(ufBase, symName);
        if (found) return found;
    }

    for (int32_t i = 0; i < 4096; i++) {
        const char *imgPath = _dyld_get_image_name((uint32_t)i);
        if (!imgPath) break;
        if (!strstr(imgPath, "UnityFramework") && i != 0) continue;
        void *handle = dlopen(imgPath, RTLD_LAZY | RTLD_NOLOAD);
        if (!handle) continue;
        void *found = dlsym(handle, symName);
        if (found) return found;
    }
    return NULL;
}

static BOOL IpkMatchAimBulletEsp(const char *name) {
    if (!name || name[0] == '\0') return NO;
    const char *skipKeys[] = {
        "Sprite", "Shader", "Material", "Texture", "Audio", "Sound",
        "Canvas", "Button", "Scroll", "Animation", "Animator", "Particle",
        "AppsFlyer", "UnityIAP", "UnityApp", "UnityFacebook", "UnityEngine",
        "UnitySetMax", "Player Setting", "PlayerSettings", "NEW_PLAYERS",
        "SK2", "Adjust", "Firebase", "Facebook"
    };
    for (int i = 0; i < 25; i++) {
        if (strcasestr(name, skipKeys[i])) return NO;
    }
    if (strncasecmp(name, "Unity", 5) == 0) return NO;
    if (name[0] == '[' && strncasecmp(name + 1, "Unity", 5) == 0) return NO;
    if (name[0] == '[' && strncasecmp(name + 1, "Apps", 4) == 0) return NO;

    const char *keepKeys[] = {
        "Aim", "AutoAim", "AimAssist", "Recoil", "Spread",
        "Bullet", "Projectile", "Ballistic", "Penetration", "Hitbox", "Damage",
        "Player", "Character", "Enemy", "Bot", "Actor", "Pawn",
        "Health", "IsDead", "Team", "Position", "Bone", "Head",
        "Camera", "ViewMatrix", "ProjectionMatrix", "WorldToScreen",
        "Bounds", "Outline", "Tracer", "LineRenderer"
    };
    for (int i = 0; i < 31; i++) {
        if (strcasestr(name, keepKeys[i])) {
            size_t tlen = strlen(keepKeys[i]);
            if (tlen < 5) {
                const char *p = name;
                while ((p = strcasestr(p, keepKeys[i])) != NULL) {
                    char next = *(p + tlen);
                    if (!((next >= 'a' && next <= 'z') || (next >= 'A' && next <= 'Z') ||
                          (next >= '0' && next <= '9') || next == '_')) return YES;
                    p++;
                }
            } else return YES;
        }
    }
    return NO;
}

static void IpkScanAimBulletEspStrings(uintptr_t baseAddr, NSMutableArray<NSString *> *outEntries, NSUInteger maxItems) {
    if (!outEntries || baseAddr == 0) return;
    const struct mach_header_64 *hdr = (const struct mach_header_64 *)baseAddr;
    if (hdr->magic != MH_MAGIC_64) return;

    uint8_t *cmdPtr = (uint8_t *)(hdr + 1);
    for (uint32_t c = 0; c < hdr->ncmds && outEntries.count < maxItems; c++) {
        struct load_command *lc = (struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            struct segment_command_64 *seg = (struct segment_command_64 *)cmdPtr;
            struct section_64 *sec = (struct section_64 *)(seg + 1);
            for (uint32_t s = 0; s < seg->nsects && outEntries.count < maxItems; s++) {
                if (strcmp(sec[s].sectname, "__cstring") != 0) continue;
                uintptr_t secStart = (uintptr_t)(baseAddr + sec[s].addr - seg->vmaddr);
                size_t secSize = (size_t)sec[s].size;
                if (secSize == 0 || secSize > 0x4000000) continue;
                const char *cur = (const char *)secStart;
                const char *end = cur + secSize;
                while (cur < end && outEntries.count < maxItems) {
                    size_t avail = (size_t)(end - cur);
                    size_t len = strnlen(cur, avail);
                    if (len >= 5 && len <= 96 && len < avail && IpkMatchAimBulletEsp(cur)) {
                        uint64_t off = (uint64_t)((uintptr_t)cur - baseAddr);
                        [outEntries addObject:[NSString stringWithFormat:@"[STR +0x%llx] %s",
                                               (unsigned long long)off, cur]];
                    }
                    cur += (len < avail) ? (len + 1) : (avail > 0 ? avail : 1);
                }
            }
        }
        cmdPtr += lc->cmdsize;
    }
}

static void IpkExecuteReadOnlyScan(void) {
    if (g_scanBase == 0) g_scanBase = IpkScanFindBase();
    if (!g_scanEntries) g_scanEntries = [NSMutableArray array];
    [g_scanEntries removeAllObjects];
    g_scanAssmTotal = 0; g_scanClsTotal = 0;
    g_symtabFound = NO; g_symtabTotal = 0;

    // === DIAGNOSTIC: metadata files ===
    {
        NSString *bp = [[NSBundle mainBundle] bundlePath];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray *paths = @[
            [bp stringByAppendingPathComponent:@"Data/Managed/Metadata/global-metadata.dat"],
            [bp stringByAppendingPathComponent:@"Data/Managed/Assembly-CSharp.dll"],
            [bp stringByAppendingPathComponent:@"Frameworks/UnityFramework.framework/Data/Managed/Metadata/global-metadata.dat"],
            [bp stringByAppendingPathComponent:@"Data/Managed/Assembly-CSharp-firstpass.dll"]
        ];
        NSArray *labels = @[@"metadata.dat", @"CSharp.dll", @"metadata(fw)", @"CSharpFP.dll"];
        for (NSUInteger i = 0; i < paths.count; i++) {
            BOOL exists = [fm fileExistsAtPath:paths[i]];
            [g_scanEntries addObject:[NSString stringWithFormat:@"%@: %@",
                labels[i], exists ? @"YES" : @"NO"]];
        }
    }

    // === SYMTAB RVA SCAN ===
    if (g_scanEntries.count < 40) {
        [g_scanEntries addObject:@"--- SYMTAB RVA SCAN ---"];
        IpkScanSymtabRVA(g_scanBase, g_scanEntries, 40);
    }

    // === IL2CPP API scan ===
    fn_domain_get             = (il2cpp_domain_get_t)IpkResolveSymbolAcrossImages("il2cpp_domain_get");
    fn_domain_get_assemblies  = (il2cpp_domain_get_assemblies_t)IpkResolveSymbolAcrossImages("il2cpp_domain_get_assemblies");
    fn_assembly_get_image     = (il2cpp_assembly_get_image_t)IpkResolveSymbolAcrossImages("il2cpp_assembly_get_image");
    fn_image_get_class_count  = (il2cpp_image_get_class_count_t)IpkResolveSymbolAcrossImages("il2cpp_image_get_class_count");
    fn_image_get_class        = (il2cpp_image_get_class_t)IpkResolveSymbolAcrossImages("il2cpp_image_get_class");
    fn_class_get_name         = (il2cpp_class_get_name_t)IpkResolveSymbolAcrossImages("il2cpp_class_get_name");
    fn_class_get_namespace    = (il2cpp_class_get_namespace_t)IpkResolveSymbolAcrossImages("il2cpp_class_get_namespace");
    fn_class_get_fields       = (il2cpp_class_get_fields_t)IpkResolveSymbolAcrossImages("il2cpp_class_get_fields");
    fn_field_get_name         = (il2cpp_field_get_name_t)IpkResolveSymbolAcrossImages("il2cpp_field_get_name");
    fn_field_get_offset       = (il2cpp_field_get_offset_t)IpkResolveSymbolAcrossImages("il2cpp_field_get_offset");
    fn_class_get_methods      = (il2cpp_class_get_methods_t)IpkResolveSymbolAcrossImages("il2cpp_class_get_methods");
    fn_method_get_name        = (il2cpp_method_get_name_t)IpkResolveSymbolAcrossImages("il2cpp_method_get_name");

    g_scanIl2CppOk = (fn_domain_get && fn_domain_get_assemblies && fn_assembly_get_image &&
                     fn_image_get_class_count && fn_image_get_class && fn_class_get_name);

    if (g_scanIl2CppOk) {
        [g_scanEntries addObject:@"--- IL2CPP CLASS SCAN ---"];
        void *domain = fn_domain_get();
        size_t aCount = 0;
        void **assemblies = IpkScanPtrSane(domain) ? fn_domain_get_assemblies(domain, &aCount) : NULL;
        g_scanAssmTotal = aCount;

        for (size_t a = 0; a < aCount && assemblies; a++) {
            void *img = fn_assembly_get_image(assemblies[a]);
            if (!IpkScanPtrSane(img)) continue;
            size_t cCount = fn_image_get_class_count(img);
            size_t limit = MIN(cCount, (size_t)3500);
            for (size_t i = 0; i < limit; i++) {
                void *klass = fn_image_get_class(img, i);
                if (!IpkScanPtrSane(klass)) continue;
                const char *cname = fn_class_get_name(klass);
                if (!cname || !IpkScanAddrReadable(cname, 4)) continue;
                g_scanClsTotal++;

                if (IpkScanMatchClass(cname) && g_scanEntries.count < 60) {
                    const char *ns = fn_class_get_namespace ? fn_class_get_namespace(klass) : "";
                    if (ns && IpkScanAddrReadable(ns, 1) && ns[0] != '\0') {
                        [g_scanEntries addObject:[NSString stringWithFormat:@"Cls %s.%s", ns, cname]];
                    } else {
                        [g_scanEntries addObject:[NSString stringWithFormat:@"Cls %s", cname]];
                    }
                }

                // === FIELD SCAN ===
                if (fn_class_get_fields && fn_field_get_name && fn_field_get_offset && g_scanEntries.count < 60) {
                    void *iter = NULL, *field = NULL; int fCount = 0;
                    while ((field = fn_class_get_fields(klass, &iter)) != NULL && fCount < 3) {
                        const char *fname = fn_field_get_name(field);
                        if (!fname || !IpkScanAddrReadable(fname, 2) || !IpkScanMatchField(fname)) continue;
                        size_t off = fn_field_get_offset(field);
                        if (off >= 0x8 && off <= 0x2000) {
                            [g_scanEntries addObject:[NSString stringWithFormat:@"%s.%s (+0x%zx)", cname, fname, off]];
                            fCount++;
                            if (g_scanEntries.count >= 60) break;
                        }
                    }
                }

                // === METHOD SCAN ===
                if (fn_class_get_methods && fn_method_get_name && g_scanEntries.count < 60) {
                    void *mIter = NULL, *method = NULL; int mCount = 0;
                    while ((method = fn_class_get_methods(klass, &mIter)) != NULL && mCount < 3) {
                        const char *mname = fn_method_get_name(method);
                        if (!mname || !IpkScanAddrReadable(mname, 2) || !IpkScanMatchMethod(mname)) continue;
                        uintptr_t mPtr = (IpkScanPtrSane(method) && IpkScanAddrReadable(method, sizeof(uintptr_t)))
                            ? *(uintptr_t *)method : 0;
                        uint64_t rva = (mPtr > g_scanBase) ? (uint64_t)(mPtr - g_scanBase) : 0;
                        [g_scanEntries addObject:[NSString stringWithFormat:@"%s::%s (RVA 0x%llx)",
                                                  cname, mname, (unsigned long long)rva]];
                        mCount++;
                        if (g_scanEntries.count >= 60) break;
                    }
                }
                if (g_scanEntries.count >= 60) break;
            }
            if (g_scanEntries.count >= 60) break;
        }
    }

    if (g_scanEntries.count < 60) {
        [g_scanEntries addObject:@"--- STRING HINT SCAN ---"];
        IpkScanAimBulletEspStrings(g_scanBase, g_scanEntries, 70);
    }

    if (g_scanEntries.count == 0) {
        [g_scanEntries addObject:@"No matching items"];
    }
    g_scanDone = YES;
}

static NSString *IpkFormatScanLog(void) {
    if (!g_scanDone) IpkExecuteReadOnlyScan();
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"Mod: %@ (#%d) @ 0x%lx\n", g_scanBaseName, g_scanBaseIdx, (unsigned long)g_scanBase];
    [sb appendFormat:@"IL2CPP:%@ | Assm:%zu Cls:%zu | Symtab:%zu\n",
     g_scanIl2CppOk ? @"OK" : @"N/A", g_scanAssmTotal, g_scanClsTotal, g_symtabTotal];
    [sb appendString:@"--- SCAN LOG ---\n"];
    for (NSString *line in g_scanEntries) [sb appendFormat:@"• %@\n", line];
    g_scanOutputLog = [sb copy];
    return g_scanOutputLog;
}

// ============================================================================
// 3. ICONS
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

// ============================================================================
// 4. UI
// ============================================================================
@class IpkEnvMenuController;

@interface IpkFixedAxisVC : UIViewController
@property (nonatomic, copy) void (^onLayout)(void);
@end

@interface IpkTransparentWindow : UIWindow @end
@implementation IpkTransparentWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}
@end

@interface IpkEnvMenuController : NSObject
@property (nonatomic, strong) IpkTransparentWindow *win;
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

- (void)layoutMenu {
    if (!self.win || !self.panel) return;
    CGRect b = [self boundsNow];
    self.win.frame = b;
    self.win.rootViewController.view.frame = b;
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
        CGFloat pw = MIN(520.0, MAX(280.0, b.size.width - self.fabBtn.frame.size.width - 32.0));
        CGFloat ph = MIN(280.0, MAX(180.0, b.size.height - 32.0));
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
    self.homeBtn.frame = CGRectMake(6, 6, sideW - 12, 34);
    self.checkTabBtn.frame = CGRectMake(6, 44, sideW - 12, 34);
    self.scanTabBtn.frame = CGRectMake(6, 82, sideW - 12, 34);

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
}

- (void)setup {
    if (self.win) { [self layoutMenu]; self.win.hidden = NO; return; }
    g_imgBase = IpkLocateMainImage();
    IpkRefreshEnvReport();
    g_scanBase = g_imgBase;
    g_scanBaseIdx = g_imgIdx;
    g_scanBaseName = g_imgName;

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
    self.logHeaderLbl.text = @"ENV & INTEGRITY TELEMETRY";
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
    self.scanHeaderLbl.text = @"RVA & STRING SCAN";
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

    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick)];
    self.link.preferredFramesPerSecond = 30;
    [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    [self layoutMenu];
    self.win.hidden = NO;

    [self showHome];
}

- (void)onTick {
    CFTimeInterval now = CACurrentMediaTime();
    if ((now - self.lastUpdate) >= 2.0) {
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
    self.homeCard.hidden = NO; self.logCard.hidden = YES; self.scanCard.hidden = YES;
    [self setTabHighlight:self.homeBtn all:@[self.homeBtn, self.checkTabBtn, self.scanTabBtn]];
}

- (void)showCheck {
    self.homeCard.hidden = YES; self.logCard.hidden = NO; self.scanCard.hidden = YES;
    [self setTabHighlight:self.checkTabBtn all:@[self.homeBtn, self.checkTabBtn, self.scanTabBtn]];
    IpkRefreshEnvReport();
    self.logView.text = g_envSummary;
}

- (void)showScan {
    self.homeCard.hidden = YES; self.logCard.hidden = YES; self.scanCard.hidden = NO;
    [self setTabHighlight:self.scanTabBtn all:@[self.homeBtn, self.checkTabBtn, self.scanTabBtn]];
    if (!g_scanDone) {
        self.btnCopyLog.hidden = YES;
        [self triggerRescan];
    } else {
        self.scanView.text = g_scanOutputLog;
        self.btnCopyLog.hidden = NO;
    }
}

- (void)triggerRescan {
    self.scanView.text = @"Scanning symtab RVA + IL2CPP + strings...";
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
// 5. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        InstallUrbanBypass();
        dispatch_async(dispatch_get_main_queue(), ^{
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
