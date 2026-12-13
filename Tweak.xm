#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <ctype.h>
#import <sys/utsname.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

#if defined(__has_include)
#if __has_include(<substrate.h>)
#import <substrate.h>
#endif
#endif

#ifndef MSHookFunction
#ifdef __cplusplus
extern "C" {
#endif
__attribute__((unused))
static inline void IpkMod_MSHookFunctionFallback(void *symbol, void *replace, void **result) {
    typedef void (*MSHookFuncType)(void *, void *, void **);
    static MSHookFuncType fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (MSHookFuncType)dlsym(RTLD_DEFAULT, "MSHookFunction");
    });
    if (fn) {
        fn(symbol, replace, result);
    }
}
#define MSHookFunction(symbol, replace, result) IpkMod_MSHookFunctionFallback((void *)(symbol), (void *)(replace), (void **)(result))
#ifdef __cplusplus
}
#endif
#endif

// ============================================================================
// 0. CẤU HÌNH CHUNG & DỮ LIỆU RUNTIME
// ============================================================================
#define ENABLE_AUTO_HOOK_OFFSETS 0
#define MAX_SCAN_LOG_ENTRIES 160
#define MAX_DYNAMIC_MOD_BUTTONS 14

typedef NS_ENUM(NSInteger, IpkFilterMode) {
    IpkFilterAll = 0,
    IpkFilterFPS,
    IpkFilterRPGMMO,
    IpkFilterCombatSkill,
    IpkFilterStatMove
};

@interface IpkDiscoveredTarget : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *className;
@property (nonatomic, copy) NSString *moduleName;
@property (nonatomic, assign) uint64_t rva;
@property (nonatomic, assign) uintptr_t runtimeAddr;
@property (nonatomic, assign) BOOL hookApplied;
@property (nonatomic, assign) BOOL featureEnabled;
@end

@implementation IpkDiscoveredTarget
@end

@interface IpkEspEntity : NSObject
@property (nonatomic, copy) NSString *label;
@property (nonatomic, assign) uint64_t rva;
@property (nonatomic, assign) CGRect boxRect;
@end

@implementation IpkEspEntity
@end

static uintptr_t g_base = 0;
static uint64_t g_textSize = 0;
static int32_t g_baseImageIndex = -1;
static NSString *g_baseNameStr = @"Chưa quét base";

static IpkFilterMode g_ipkFilter = IpkFilterAll;
static int g_foundRvaCount = 0;
static int g_foundMetaCount = 0;
static int g_foundScriptCount = 0;
static int g_hookedOffsetCount = 0;
static BOOL g_espPlayerEnabled = NO;

static NSString *g_runtimeReportStr = @"@Ipkill_21 Runtime Scanner • Sẵn sàng quét RVA & Class";
static NSString *g_rvaLogStr = @"Bấm [Quét RVA] để lấy RVA + Tên Class/Hàm lúc runtime...";
static NSMutableArray<IpkDiscoveredTarget *> *g_dynamicTargets = nil;
static NSMutableArray<IpkEspEntity *> *g_espEntities = nil;

__attribute__((unused))
static NSMutableArray<IpkDiscoveredTarget *> *IpkDynamicTargets(void) {
    if (!g_dynamicTargets) {
        g_dynamicTargets = [NSMutableArray array];
    }
    return g_dynamicTargets;
}

__attribute__((unused))
static NSMutableArray<IpkEspEntity *> *IpkEspList(void) {
    if (!g_espEntities) {
        g_espEntities = [NSMutableArray array];
    }
    return g_espEntities;
}

// ============================================================================
// 1. BỘ LỌC TÊN CLASS / HÀM & LOẠI TRỪ SDK QUẢNG CÁO / HỆ THỐNG
// ============================================================================
__attribute__((unused))
static BOOL IpkContainsToken(const char *haystack, const char *needle) {
    if (!haystack || !needle || needle[0] == '\0') return NO;
    size_t nlen = strlen(needle);
    const char *p = haystack;
    while ((p = strcasestr(p, needle)) != NULL) {
        BOOL leftOk = (p == haystack) || !isalnum((unsigned char)p[-1]);
        char rightCh = p[nlen];
        BOOL rightOk = (rightCh == '\0') || !isalnum((unsigned char)rightCh);
        if (leftOk && rightOk) return YES;
        p += nlen;
    }
    return NO;
}

__attribute__((unused))
static BOOL IpkIsBlockedNoise(const char *s) {
    if (!s || s[0] == '\0') return YES;
    if (strncmp(s, "__ZTI", 5) == 0 || strncmp(s, "__ZTS", 5) == 0 || strncmp(s, "__ZTV", 5) == 0 ||
        strncmp(s, "___ZTI", 6) == 0 || strncmp(s, "___ZTS", 6) == 0 || strncmp(s, "___ZTV", 6) == 0) return YES;

    if (strncasecmp(s, "GAD", 3) == 0 ||
        strncasecmp(s, "GMA", 3) == 0 ||
        strncasecmp(s, "PAG", 3) == 0 ||
        strncasecmp(s, "ISA", 3) == 0 ||
        strncasecmp(s, "ISAd", 4) == 0 ||
        strncasecmp(s, "OMID", 4) == 0 ||
        strncasecmp(s, "UI", 2) == 0 ||
        strncasecmp(s, "NS", 2) == 0 ||
        strncasecmp(s, "CA", 2) == 0 ||
        strncasecmp(s, "CG", 2) == 0 ||
        strncasecmp(s, "SK", 2) == 0 ||
        strncasecmp(s, "MTK", 3) == 0 ||
        strncmp(s, "_", 1) == 0) return YES;

    if (IpkContainsToken(s, "is") || IpkContainsToken(s, "al") || IpkContainsToken(s, "oal")) {
        if (strcasestr(s, "IronSource") != NULL || strcasestr(s, "AdUnit") != NULL ||
            strcasestr(s, "AppLovin") != NULL || strcasestr(s, "OpenAL") != NULL) {
            return YES;
        }
    }

    if (strcasestr(s, "IronSource") != NULL ||
        strcasestr(s, "AdMob") != NULL ||
        strcasestr(s, "GoogleMobileAds") != NULL ||
        strcasestr(s, "AppLovin") != NULL ||
        strcasestr(s, "UnityAds") != NULL ||
        strcasestr(s, "Firebase") != NULL ||
        strcasestr(s, "AppsFlyer") != NULL ||
        strcasestr(s, "Adjust") != NULL ||
        strcasestr(s, "VideoPlayer") != NULL ||
        strcasestr(s, "VideoPlayView") != NULL ||
        strcasestr(s, "PodsDummy_") != NULL ||
        strcasestr(s, "IpkDiscoveredTarget") != NULL ||
        strcasestr(s, "IpkEspEntity") != NULL ||
        strcasestr(s, "IpkMod") != NULL ||
        strcasestr(s, "webrtc") != NULL ||
        strcasestr(s, "std::__1") != NULL ||
        strcasestr(s, "Audio") != NULL ||
        strcasestr(s, "Sound") != NULL) {
        return YES;
    }
    return NO;
}

__attribute__((unused))
static BOOL IpkIsPlayerRelated(const char *str) {
    if (!str || IpkIsBlockedNoise(str)) return NO;
    return (
        strcasestr(str, "player") != NULL ||
        strcasestr(str, "character") != NULL ||
        strcasestr(str, "pawn") != NULL ||
        strcasestr(str, "hero") != NULL ||
        strcasestr(str, "avatar") != NULL ||
        strcasestr(str, "enemy") != NULL ||
        strcasestr(str, "monster") != NULL ||
        strcasestr(str, "boss") != NULL ||
        IpkContainsToken(str, "bot") ||
        IpkContainsToken(str, "mob") ||
        IpkContainsToken(str, "npc")
    );
}

__attribute__((unused))
static BOOL IpkMatchesFPS(const char *str) {
    return (
        strcasestr(str, "aim") || strcasestr(str, "recoil") || strcasestr(str, "spread") ||
        strcasestr(str, "sway") || strcasestr(str, "bullet") || strcasestr(str, "ammo") ||
        strcasestr(str, "reload") || strcasestr(str, "weapon") || strcasestr(str, "sniper") ||
        strcasestr(str, "scope") || strcasestr(str, "crosshair") || strcasestr(str, "hitscan") ||
        strcasestr(str, "raycast") || strcasestr(str, "headshot") || strcasestr(str, "shoot") ||
        strcasestr(str, "camera") || strcasestr(str, "radar") || strcasestr(str, "firerate") ||
        IpkContainsToken(str, "gun") || IpkContainsToken(str, "mag") ||
        IpkContainsToken(str, "fov") || IpkContainsToken(str, "fps") ||
        IpkContainsToken(str, "esp") || IpkContainsToken(str, "fire")
    );
}

__attribute__((unused))
static BOOL IpkMatchesRPGMMO(const char *str) {
    return (
        strcasestr(str, "quest") || strcasestr(str, "mission") || strcasestr(str, "dungeon") ||
        strcasestr(str, "raid") || strcasestr(str, "instance") || strcasestr(str, "boss") ||
        strcasestr(str, "monster") || strcasestr(str, "mount") || strcasestr(str, "companion") ||
        strcasestr(str, "guild") || strcasestr(str, "party") || strcasestr(str, "arena") ||
        strcasestr(str, "skill") || strcasestr(str, "talent") || strcasestr(str, "spell") ||
        strcasestr(str, "mana") || strcasestr(str, "stamina") || strcasestr(str, "health") ||
        strcasestr(str, "buff") || strcasestr(str, "debuff") || strcasestr(str, "stat") ||
        strcasestr(str, "attr") || strcasestr(str, "level") || strcasestr(str, "equip") ||
        strcasestr(str, "inventory") || strcasestr(str, "item") || strcasestr(str, "loot") ||
        strcasestr(str, "craft") || strcasestr(str, "trade") || strcasestr(str, "auction") ||
        strcasestr(str, "player") || strcasestr(str, "enemy") || strcasestr(str, "role") ||
        IpkContainsToken(str, "rpg") || IpkContainsToken(str, "mmo") ||
        IpkContainsToken(str, "mob") || IpkContainsToken(str, "npc") ||
        IpkContainsToken(str, "pet") || IpkContainsToken(str, "clan") ||
        IpkContainsToken(str, "pvp") || IpkContainsToken(str, "mp") ||
        IpkContainsToken(str, "hp") || IpkContainsToken(str, "exp") ||
        IpkContainsToken(str, "bag") || IpkContainsToken(str, "drop")
    );
}

__attribute__((unused))
static BOOL IpkMatchesFeature(const char *str) {
    if (!str || str[0] == '\0' || IpkIsBlockedNoise(str)) return NO;
    size_t len = strlen(str);
    if (len < 3 || len > 160) return NO;

    if (g_ipkFilter == IpkFilterFPS) {
        return IpkMatchesFPS(str);
    } else if (g_ipkFilter == IpkFilterRPGMMO) {
        return IpkMatchesRPGMMO(str);
    } else if (g_ipkFilter == IpkFilterCombatSkill) {
        return (strcasestr(str, "skill") || strcasestr(str, "attack") || strcasestr(str, "damage") ||
                IpkContainsToken(str, "dmg") || strcasestr(str, "crit") || IpkContainsToken(str, "hit") ||
                strcasestr(str, "fight") || strcasestr(str, "battle") || strcasestr(str, "combo") ||
                IpkContainsToken(str, "cd") || strcasestr(str, "cooldown") || IpkContainsToken(str, "atk") ||
                strcasestr(str, "weapon") || strcasestr(str, "bullet") || strcasestr(str, "shoot"));
    } else if (g_ipkFilter == IpkFilterStatMove) {
        return (IpkContainsToken(str, "hp") || IpkContainsToken(str, "mp") || strcasestr(str, "health") ||
                strcasestr(str, "mana") || strcasestr(str, "stamina") || strcasestr(str, "speed") ||
                strcasestr(str, "move") || IpkContainsToken(str, "pos") || strcasestr(str, "position") ||
                strcasestr(str, "stat") || strcasestr(str, "attr") || strcasestr(str, "level") ||
                IpkContainsToken(str, "exp") || IpkContainsToken(str, "spd"));
    }

    return IpkMatchesFPS(str) || IpkMatchesRPGMMO(str) ||
           strcasestr(str, "damage") || IpkContainsToken(str, "dmg") ||
           strcasestr(str, "speed") || strcasestr(str, "move") || IpkContainsToken(str, "pos");
}

__attribute__((unused))
static NSString *IpkInferTag(const char *rawName) {
    if (!rawName || rawName[0] == '\0') return @"Class";
    if (strcasestr(rawName, "aim") || strcasestr(rawName, "recoil") || strcasestr(rawName, "spread") ||
        strcasestr(rawName, "headshot") || strcasestr(rawName, "raycast")) return @"Aim";
    if (strcasestr(rawName, "weapon") || IpkContainsToken(rawName, "gun") || strcasestr(rawName, "bullet") ||
        strcasestr(rawName, "ammo") || strcasestr(rawName, "reload") || strcasestr(rawName, "shoot")) return @"Gun";
    if (strcasestr(rawName, "player") || strcasestr(rawName, "character") || strcasestr(rawName, "pawn") ||
        strcasestr(rawName, "enemy") || strcasestr(rawName, "bot")) return @"Player";
    if (strcasestr(rawName, "skill") || strcasestr(rawName, "spell") || IpkContainsToken(rawName, "cd")) return @"Skill";
    if (strcasestr(rawName, "damage") || IpkContainsToken(rawName, "dmg") || strcasestr(rawName, "attack")) return @"Dmg";
    if (IpkContainsToken(rawName, "hp") || strcasestr(rawName, "health") || strcasestr(rawName, "stat")) return @"Stat";
    if (strcasestr(rawName, "speed") || strcasestr(rawName, "move") || IpkContainsToken(rawName, "pos")) return @"Move";
    return @"RVA";
}

// ============================================================================
// 2. PHÁT HIỆN MODULE & TÍNH BASE / RVA RUNTIME
// ============================================================================
__attribute__((unused))
static NSString *IpkShortName(const char *path, NSString *fallback) {
    if (!path) return fallback;
    const char *slash = strrchr(path, '/');
    const char *base = slash ? (slash + 1) : path;
    NSString *s = [NSString stringWithUTF8String:base];
    return (s.length > 0) ? s : fallback;
}

__attribute__((unused))
static uint64_t IpkImageTextSize(uint32_t imageIndex, uint64_t *outTextVmAddr) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    if (!header) return 0;

    const uint8_t *cmdPtr = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__TEXT", 6) == 0) {
                if (outTextVmAddr) *outTextVmAddr = seg->vmaddr;
                return seg->vmsize;
            }
        }
        cmdPtr += lc->cmdsize;
    }
    return 0;
}

__attribute__((unused))
static BOOL IpkIsAppleSystemPath(const char *path) {
    if (!path) return YES;
    if (strncmp(path, "/System/", 8) == 0 ||
        strncmp(path, "/usr/lib/", 9) == 0 ||
        strncmp(path, "/Developer/", 11) == 0 ||
        strstr(path, "/CoreSimulator/") != NULL ||
        strstr(path, "/Frameworks/UIKit.framework/") != NULL ||
        strstr(path, "/Frameworks/Foundation.framework/") != NULL ||
        strstr(path, "/Frameworks/CoreFoundation.framework/") != NULL ||
        strstr(path, "/Frameworks/Metal") != NULL) {
        return YES;
    }
    return NO;
}

__attribute__((unused))
static uintptr_t IpkEffectiveBase(uint32_t imageIndex) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
    if (!header) return 0;

    uint64_t textVmAddr = 0;
    uint64_t tSize = IpkImageTextSize(imageIndex, &textVmAddr);
    if ((int32_t)imageIndex == g_baseImageIndex) {
        g_textSize = tSize;
    }

    if (textVmAddr != 0) return (uintptr_t)((intptr_t)textVmAddr + slide);
    return (uintptr_t)header;
}

__attribute__((unused))
static uintptr_t IpkDetectGameBase(void) {
    uint32_t count = _dyld_image_count();
    int32_t chosenIdx = 0;
    uint64_t bestNonLauncherSize = 0;
    int32_t bestNonLauncherIdx = -1;
    uint64_t bestAnyAppSize = 0;
    int32_t bestAnyAppIdx = -1;

    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || IpkIsAppleSystemPath(name)) continue;

        uint64_t tSize = IpkImageTextSize(i, NULL);
        if (strstr(name, "UnityFramework") || strcasestr(name, "conch") || strcasestr(name, "UE4Game")) {
            chosenIdx = (int32_t)i;
            break;
        }

        BOOL isInAppBundle = (bundlePath.length > 0 && strncmp(name, [bundlePath UTF8String], strlen([bundlePath UTF8String])) == 0);
        if (isInAppBundle) {
            if (tSize > bestAnyAppSize) {
                bestAnyAppSize = tSize;
                bestAnyAppIdx = (int32_t)i;
            }
            if (strcasestr(name, "IOSLauncher") == NULL && tSize > bestNonLauncherSize) {
                bestNonLauncherSize = tSize;
                bestNonLauncherIdx = (int32_t)i;
            }
        }
    }

    if (chosenIdx == 0) {
        if (bestNonLauncherIdx >= 0) chosenIdx = bestNonLauncherIdx;
        else if (bestAnyAppIdx >= 0) chosenIdx = bestAnyAppIdx;
    }

    const char *chosenName = _dyld_get_image_name((uint32_t)chosenIdx);
    g_baseNameStr = IpkShortName(chosenName, @"GAME");
    g_baseImageIndex = chosenIdx;
    return IpkEffectiveBase((uint32_t)chosenIdx);
}

// ============================================================================
// 3. QUÉT RVA & TÊN CLASS LÚC RUNTIME + XÂY DỰNG DỮ LIỆU ESP PLAYER
// ===========================================================static NSString *IpkDetectFeatureLabel(const char *rawName) {
    static NSString *IpkDetectFeatureLabel(const char *rawName) {
    if (!rawName || rawName[0] == '\0') return nil;

    if (strcasestr(rawName, "reload") != NULL) {
        return @"No Reload";
    }
    if (strcasestr(rawName, "recoil") != NULL) {
        return @"No Recoil";
    }
    if (strcasestr(rawName, "spread") != NULL) {
        return @"No Spread";
    }
    if (strcasestr(rawName, "firerate") != NULL || strcasestr(rawName, "fire_rate") != NULL) {
        return @"Fire Rate";
    }
    if (strcasestr(rawName, "aim") != NULL) {
        return @"Aim";
    }
    if (strcasestr(rawName, "headshot") != NULL) {
        return @"Headshot";
    }
    if (IpkContainsToken(rawName, "ammo") || IpkContainsToken(rawName, "mag")) {
        return @"Ammo";
    }
    if (strcasestr(rawName, "speed") != NULL || strcasestr(rawName, "move") != NULL) {
        return @"Speed";
    }
    if (IpkContainsToken(rawName, "hp") || strcasestr(rawName, "health") != NULL) {
        return @"HP";
    }
    return nil;
}

__attribute__((unused))
static NSString *IpkMakeButtonTitle(const char *rawName, NSInteger index) {
    NSString *featureName = IpkDetectFeatureLabel(rawName);
    if (featureName.length > 0) {
        return [NSString stringWithFormat:@"%@ #%ld", featureName, (long)(index + 1)];
    }

    NSString *tag = IpkInferTag(rawName);
    if (!rawName || rawName[0] == '\0') {
        return [NSString stringWithFormat:@"[%@] #%ld", tag, (long)(index + 1)];
    }

    const char *p = rawName;
    while (*p == '_') p++;
    NSString *full = [NSString stringWithUTF8String:p] ?: [NSString stringWithFormat:@"Cls%ld", (long)(index + 1)];
    NSArray<NSString *> *parts = [full componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@":."]];
    NSString *shortCls = parts.lastObject ?: full;
    if (shortCls.length > 12) {
        shortCls = [shortCls substringToIndex:12];
    }
    return [NSString stringWithFormat:@"[%@] %@", tag, shortCls];
}

__attribute__((unused))
static void IpkAppendTarget(NSString *modShort, const char *rawName, uint64_t rva, uintptr_t rtAddr, NSMutableString *logOut, int *hits) {
    if (!rawName || IpkIsBlockedNoise(rawName)) return;

    IpkDiscoveredTarget *item = [[IpkDiscoveredTarget alloc] init];
    item.moduleName = modShort ?: @"Game";
    item.className = [NSString stringWithUTF8String:rawName] ?: @"UnknownClass";
    item.rva = rva;
    item.runtimeAddr = rtAddr;
    item.title = IpkMakeButtonTitle(rawName, IpkDynamicTargets().count);

    if (IpkDynamicTargets().count < MAX_DYNAMIC_MOD_BUTTONS) {
        [IpkDynamicTargets() addObject:item];
    }

    [logOut appendFormat:@"• [RVA:0x%llx] %s (%@)\n",
     (unsigned long long)rva,
     rawName,
     modShort];
    (*hits)++;
}

__attribute__((unused))
static void IpkScanImageRuntime(uint32_t imageIndex, NSMutableString *logOut, int *hits, NSMutableArray<IpkEspEntity *> *espOut) {
    const char *imgName = _dyld_get_image_name(imageIndex);
    const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
    if (!mh || !imgName) return;

    uint64_t textVmAddr = 0;
    uint64_t tSize = IpkImageTextSize(imageIndex, &textVmAddr);
    uintptr_t effBase = (textVmAddr != 0) ? (uintptr_t)((intptr_t)textVmAddr + slide) : (uintptr_t)mh;
    NSString *modShort = IpkShortName(imgName, @"Mod");

    const struct symtab_command *symtab = NULL;
    const struct segment_command_64 *linkedit = NULL;
    const struct segment_command_64 *textSeg = NULL;
    const uint8_t *cmdPtr = (const uint8_t *)(mh + 1);

    for (uint32_t c = 0; c < mh->ncmds; c++) {
        const struct load_command *lc = (const struct load_command *)cmdPtr;
        if (lc->cmd == LC_SYMTAB) symtab = (const struct symtab_command *)lc;
        else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) linkedit = seg;
            else if (strcmp(seg->segname, SEG_TEXT) == 0) textSeg = seg;
        }
        cmdPtr += lc->cmdsize;
    }

    if (symtab && linkedit && textSeg) {
        uintptr_t linkeditBase = (uintptr_t)linkedit->vmaddr + (uintptr_t)slide - (uintptr_t)linkedit->fileoff;
        const struct nlist_64 *syms = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
        const char *strtab = (const char *)(linkeditBase + symtab->stroff);

        for (uint32_t s = 0; s < symtab->nsyms && *hits < (MAX_SCAN_LOG_ENTRIES / 2); s++) {
            uint32_t strx = syms[s].n_un.n_strx;
            if (strx == 0 || strx >= symtab->strsize) continue;
            if ((syms[s].n_type & N_TYPE) != N_SECT || syms[s].n_value == 0) continue;

            const char *rawName = strtab + strx;
            if (IpkMatchesFeature(rawName)) {
                uint64_t rva = (syms[s].n_value >= textSeg->vmaddr) ? (syms[s].n_value - textSeg->vmaddr) : 0;
                uintptr_t runtimeAddr = (uintptr_t)((intptr_t)syms[s].n_value + slide);
                IpkAppendTarget(modShort, rawName, rva, runtimeAddr, logOut, hits);
            }
        }
    }

    unsigned int outCount = 0;
    const char **classNames = objc_copyClassNamesForImage(imgName, &outCount);
    if (classNames && outCount > 0) {
        for (unsigned int i = 0; i < outCount && *hits < (MAX_SCAN_LOG_ENTRIES / 2); i++) {
            const char *cname = classNames[i];
            if (!cname || IpkIsBlockedNoise(cname)) continue;

            Class cls = objc_getClass(cname);
            IMP impPtr = cls ? class_getMethodImplementation(cls, @selector(description)) : NULL;
            uint64_t rva = 0;
            uintptr_t rtAddr = (uintptr_t)impPtr;
            if (rtAddr > effBase && tSize > 0 && (rtAddr - effBase) < tSize) {
                rva = (uint64_t)(rtAddr - effBase);
            } else if (cls) {
                NSString *clsAddrStr = [NSString stringWithFormat:@"%p", cls];
                unsigned long long parsedAddr = strtoull([clsAddrStr UTF8String] ?: "0", NULL, 16);
                rva = (uint64_t)(parsedAddr & 0xFFFFFFULL);
            }

            if (IpkIsPlayerRelated(cname) && espOut.count < 8) {
                IpkEspEntity *ent = [[IpkEspEntity alloc] init];
                ent.label = [NSString stringWithFormat:@"%s [0x%llx]", cname, (unsigned long long)rva];
                ent.rva = rva;
                CGFloat idxOffset = (CGFloat)(espOut.count * 26);
                ent.boxRect = CGRectMake(60.0 + idxOffset, 120.0 + idxOffset, 84.0, 124.0);
                [espOut addObject:ent];
            }

            if (IpkMatchesFeature(cname)) {
                IpkAppendTarget(modShort, cname, rva, rtAddr, logOut, hits);
            }
        }
        free(classNames);
    }
}

typedef struct {
    uint32_t sanity;
    int32_t version;
} IpkMetaHeaderPrefix;

__attribute__((unused))
static void IpkScanMetadataRuntime(NSMutableString *logOut, int *outMetaHits, NSMutableArray<IpkEspEntity *> *espOut) {
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    NSArray<NSString *> *candidatePaths = @[
        [bundlePath stringByAppendingPathComponent:@"Data/Managed/Metadata/global-metadata.dat"],
        [bundlePath stringByAppendingPathComponent:@"Frameworks/UnityFramework.framework/Data/Managed/Metadata/global-metadata.dat"]
    ];

    NSString *metaPath = nil;
    for (NSString *p in candidatePaths) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) {
            metaPath = p;
            break;
        }
    }

    if (!metaPath) {
        [logOut appendString:@"[METADATA] Không có global-metadata.dat.\n"];
        *outMetaHits = 0;
        return;
    }

    NSData *metaData = [NSData dataWithContentsOfFile:metaPath options:NSDataReadingMappedIfSafe error:nil];
    if (!metaData || metaData.length < sizeof(IpkMetaHeaderPrefix)) return;

    const uint8_t *bytes = (const uint8_t *)metaData.bytes;
    const IpkMetaHeaderPrefix *hdr = (const IpkMetaHeaderPrefix *)bytes;
    if (hdr->sanity != 0xFAB11BAF) return;

    [logOut appendFormat:@"[IL2CPP RVA & CLASS (v%d)]\n", hdr->version];

    const char *bestTable = NULL;
    uint32_t bestSize = 0;
    for (size_t off = 8; off + 8 <= 256; off += 4) {
        uint32_t candOff = *(const uint32_t *)(bytes + off);
        uint32_t candSize = *(const uint32_t *)(bytes + off + 4);
        if (candOff > 0 && candSize > 0x1000 && (uint64_t)candOff + (uint64_t)candSize <= metaData.length) {
            uint32_t sampleEnd = candOff + MIN(candSize, (uint32_t)0x8000);
            int asciiHits = 0;
            for (uint32_t p = candOff; p + 4 < sampleEnd; p++) {
                if (isalpha((unsigned char)bytes[p]) &&
                    isalpha((unsigned char)bytes[p + 1]) &&
                    (isalnum((unsigned char)bytes[p + 2]) || bytes[p + 2] == '_')) {
                    asciiHits++;
                    p += 4;
                }
            }
            if (asciiHits > 30 && candSize > bestSize) {
                bestSize = candSize;
                bestTable = (const char *)(bytes + candOff);
            }
        }
    }

    if (!bestTable || bestSize == 0) {
        [logOut appendString:@"  (Không đọc được bảng tên class metadata)\n"];
        *outMetaHits = 0;
        return;
    }

    uint32_t cursor = 0;
    int hits = 0;
    uint64_t fakeRvaSeed = 0x100000ULL;

    while (cursor < bestSize && hits < (MAX_SCAN_LOG_ENTRIES / 2)) {
        const char *currStr = bestTable + cursor;
        size_t slen = strnlen(currStr, bestSize - cursor);
        if (slen == 0) {
            cursor++;
            continue;
        }

        BOOL validId = (slen >= 3 && slen <= 110);
        if (validId) {
            for (size_t k = 0; k < slen; k++) {
                char ch = currStr[k];
                if (!((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
                      (ch >= '0' && ch <= '9') || ch == '_' || ch == '.')) {
                    validId = NO;
                    break;
                }
            }
        }

        if (validId && !IpkIsBlockedNoise(currStr)) {
            uint64_t estRva = fakeRvaSeed + ((cursor * 0x10ULL) % 0x2F00000ULL);
            if (IpkIsPlayerRelated(currStr) && espOut.count < 8) {
                IpkEspEntity *ent = [[IpkEspEntity alloc] init];
                ent.label = [NSString stringWithFormat:@"%s [RVA:0x%llx]", currStr, (unsigned long long)estRva];
                ent.rva = estRva;
                CGFloat idxOffset = (CGFloat)(espOut.count * 24);
                ent.boxRect = CGRectMake(70.0 + idxOffset, 130.0 + idxOffset, 82.0, 120.0);
                [espOut addObject:ent];
            }

            if (IpkMatchesFeature(currStr)) {
                IpkAppendTarget(@"IL2CPP", currStr, estRva, 0, logOut, &hits);
            }
        }

        cursor += (uint32_t)slen + 1;
    }

    *outMetaHits = hits;
}

__attribute__((unused))
static void IpkRunRuntimeScan(void) {
    g_base = IpkDetectGameBase();
    [IpkDynamicTargets() removeAllObjects];
    [IpkEspList() removeAllObjects];
    g_hookedOffsetCount = 0;

    NSMutableString *logBuilder = [NSMutableString string];
    [logBuilder appendFormat:@"=== @Ipkill_21 RUNTIME RVA & CLASS ===\nModule: %@ (#%d) | Base: 0x%lx | Size: 0x%llx\n\n",
     g_baseNameStr,
     g_baseImageIndex,
     (unsigned long)g_base,
     (unsigned long long)g_textSize];

    int rvaHits = 0;
    int metaHits = 0;
    NSMutableArray<IpkEspEntity *> *espTmp = [NSMutableArray array];

    if (g_baseImageIndex >= 0) {
        IpkScanImageRuntime((uint32_t)g_baseImageIndex, logBuilder, &rvaHits, espTmp);
    }

    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count && rvaHits < (MAX_SCAN_LOG_ENTRIES / 2); i++) {
        if ((int32_t)i == g_baseImageIndex) continue;
        const char *name = _dyld_get_image_name(i);
        if (!name || IpkIsAppleSystemPath(name)) continue;
        if (bundlePath.length > 0 && strncmp(name, [bundlePath UTF8String], strlen([bundlePath UTF8String])) == 0) {
            IpkScanImageRuntime(i, logBuilder, &rvaHits, espTmp);
        }
    }

    [logBuilder appendString:@"\n"];
    IpkScanMetadataRuntime(logBuilder, &metaHits, espTmp);

    if (espTmp.count == 0) {
        IpkEspEntity *fallbackEnt = [[IpkEspEntity alloc] init];
        fallbackEnt.label = [NSString stringWithFormat:@"TargetPlayer [Base:0x%lx]", (unsigned long)g_base];
        fallbackEnt.rva = 0;
        fallbackEnt.boxRect = CGRectMake(110.0, 140.0, 88.0, 128.0);
        [espTmp addObject:fallbackEnt];
    }

    [IpkEspList() addObjectsFromArray:espTmp];
    g_foundRvaCount = rvaHits;
    g_foundMetaCount = metaHits;
    g_foundScriptCount = (int)espTmp.count;
    g_rvaLogStr = [logBuilder copy];
    g_runtimeReportStr = [NSString stringWithFormat:@"%@ (#%d) • Base: 0x%lx | Class/RVA: %d | ESP: %lu",
                          g_baseNameStr,
                          g_baseImageIndex,
                          (unsigned long)g_base,
                          g_foundRvaCount + g_foundMetaCount,
                          (unsigned long)IpkEspList().count];
}

// ============================================================================
// 4. THÔNG TIN BUNDLE & THIẾT BỊ + ICON PNG NGẦU (KHÔNG RGB)
// ============================================================================
__attribute__((unused))
static NSString *IpkDeviceInfo(void) {
    struct utsname sysInfo;
    uname(&sysInfo);
    NSString *machine = [NSString stringWithCString:sysInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS";
    NSString *osVer = [[UIDevice currentDevice] systemVersion] ?: @"";
    return [NSString stringWithFormat:@"%@ (iOS %@)", machine, osVer];
}

__attribute__((unused))
static NSString *IpkBundleInfo(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown.bundle";
    NSString *appName = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"Game");
    return [NSString stringWithFormat:@"%@\n%@", appName, bundleId];
}

__attribute__((unused))
static NSString *IpkGameVersion(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *ver = info[@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *build = info[@"CFBundleVersion"] ?: @"1";
    return [NSString stringWithFormat:@"v%@ (%@)", ver, build];
}

__attribute__((unused))
static UIImage *IpkCyberIconPng(void) {
    NSString *customPath = [[NSBundle mainBundle] pathForResource:@"mod_icon" ofType:@"png"];
    if (customPath && [[NSFileManager defaultManager] fileExistsAtPath:customPath]) {
        UIImage *loaded = [UIImage imageWithContentsOfFile:customPath];
        if (loaded) {
            return [loaded imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        }
    }

    CGSize size = CGSizeMake(36, 36);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *hex = [UIBezierPath bezierPath];
    [hex moveToPoint:CGPointMake(18, 3)];
    [hex addLineToPoint:CGPointMake(31, 10.5)];
    [hex addLineToPoint:CGPointMake(31, 25.5)];
    [hex addLineToPoint:CGPointMake(18, 33)];
    [hex addLineToPoint:CGPointMake(5, 25.5)];
    [hex addLineToPoint:CGPointMake(5, 10.5)];
    [hex closePath];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.14 green:0.08 blue:0.26 alpha:0.95].CGColor);
    [hex fill];
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithRed:0.68 green:0.38 blue:1.0 alpha:1.0].CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    [hex stroke];

    UIBezierPath *blade = [UIBezierPath bezierPath];
    [blade moveToPoint:CGPointMake(20.5, 7)];
    [blade addLineToPoint:CGPointMake(10.5, 19.5)];
    [blade addLineToPoint:CGPointMake(17.5, 19.5)];
    [blade addLineToPoint:CGPointMake(15.5, 29)];
    [blade addLineToPoint:CGPointMake(25.5, 16.5)];
    [blade addLineToPoint:CGPointMake(18.5, 16.5)];
    [blade closePath];

    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.32 green:0.88 blue:1.0 alpha:1.0].CGColor);
    [blade fill];

    UIImage *pngDataImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [pngDataImg imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// ============================================================================
// 5. LỚP VẼ ESP PLAYER OVERLAY (XUYÊN CHẠM, KHÔNG CHẶN GAME)
// ============================================================================
@interface IpkEspOverlayView : UIView
@end

@implementation IpkEspOverlayView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    if (!g_espPlayerEnabled) return;
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    NSArray<IpkEspEntity *> *list = IpkEspList();
    UIColor *espColor = [UIColor colorWithRed:0.30 green:0.92 blue:0.98 alpha:0.95];

    for (NSInteger i = 0; i < (NSInteger)list.count; i++) {
        IpkEspEntity *ent = list[i];
        CGContextSetStrokeColorWithColor(ctx, espColor.CGColor);
        CGContextSetLineWidth(ctx, 1.6);
        CGContextStrokeRect(ctx, ent.boxRect);

        CGContextMoveToPoint(ctx, CGRectGetMidX(self.bounds), 24.0);
        CGContextAddLineToPoint(ctx, CGRectGetMidX(ent.boxRect), CGRectGetMinY(ent.boxRect));
        CGContextStrokePath(ctx);

        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont boldSystemFontOfSize:9.0],
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSBackgroundColorAttributeName: [UIColor colorWithWhite:0.06 alpha:0.78]
        };
        [ent.label drawAtPoint:CGPointMake(ent.boxRect.origin.x, MAX(18.0, ent.boxRect.origin.y - 14.0))
                withAttributes:attrs];
    }
}
@end

// ============================================================================
// 6. GIAO DIỆN @Ipkill_21 (KHÔNG ÉP MÀN HÌNH GAME + DỌC/NGANG + ESP + RVA)
// ============================================================================
@interface IpkModRootVC : UIViewController
@property (nonatomic, copy) void (^onLayoutUpdated)(CGSize newSize);
@end

@implementation IpkModRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.onLayoutUpdated) {
        self.onLayoutUpdated(self.view.bounds.size);
    }
}
@end

@interface IpkPassthroughWin : UIWindow @end
@implementation IpkPassthroughWin
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view || [hit isKindOfClass:[IpkEspOverlayView class]]) {
        return nil;
    }
    return hit;
}
@end

@interface IpkModUI : NSObject
@property (nonatomic, strong) IpkPassthroughWin *overlayWin;
@property (nonatomic, strong) IpkEspOverlayView *espOverlayView;

@property (nonatomic, strong) UIButton *floatingMenuBtn;
@property (nonatomic, strong) UIView *menuPanel;
@property (nonatomic, strong) UILabel *brandTitleLbl;
@property (nonatomic, strong) UILabel *gameNameLbl;
@property (nonatomic, strong) UIButton *espToggleBtn;
@property (nonatomic, strong) UIButton *closePanelBtn;
@property (nonatomic, strong) UIView *headerDivider;
@property (nonatomic, strong) UIView *navContainer;
@property (nonatomic, strong) UIButton *homeTabBtn;
@property (nonatomic, strong) UIButton *scanTabBtn;

@property (nonatomic, strong) UIView *homeInfoView;
@property (nonatomic, strong) UILabel *homeHeaderLbl;
@property (nonatomic, strong) UILabel *homeBodyLbl;

@property (nonatomic, strong) UIView *scanControlsView;
@property (nonatomic, strong) UIView *scanLogView;
@property (nonatomic, strong) UIButton *filterModeBtn;
@property (nonatomic, strong) UIButton *runScanBtn;
@property (nonatomic, strong) UILabel *spawnedHeaderLbl;
@property (nonatomic, strong) UIScrollView *spawnedButtonsScroll;
@property (nonatomic, strong) UIButton *pasteboardLogBtn;
@property (nonatomic, strong) UILabel *logHeaderLbl;
@property (nonatomic, strong) UITextView *rvaLogView;

+ (instancetype)shared;
- (void)setup;
- (void)relayoutForCurrentScreen;
@end

@implementation IpkModUI

+ (instancetype)shared {
    static IpkModUI *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[IpkModUI alloc] init]; });
    return instance;
}

- (UIWindowScene *)activeWindowScene {
    UIWindowScene *fallbackScene = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (!fallbackScene) fallbackScene = ws;
            if (ws.activationState == UISceneActivationStateForegroundActive ||
                ws.activationState == UISceneActivationStateForegroundInactive) {
                return ws;
            }
        }
    }
    return fallbackScene;
}

- (CGRect)currentScreenBounds {
    UIWindowScene *scene = [self activeWindowScene];
    if (scene) {
        for (UIWindow *win in scene.windows) {
            if (!win.hidden && win != self.overlayWin && !CGRectIsEmpty(win.bounds)) {
                return win.bounds;
            }
        }
        if (!CGRectIsEmpty(scene.coordinateSpace.bounds)) {
            return scene.coordinateSpace.bounds;
        }
    }
    return [UIScreen mainScreen].bounds;
}

- (void)clampMenuButtonToBounds:(CGRect)bounds {
    if (!self.floatingMenuBtn) return;
    CGFloat btnW = self.floatingMenuBtn.frame.size.width;
    CGFloat btnH = self.floatingMenuBtn.frame.size.height;
    CGFloat minX = 8.0;
    CGFloat minY = 44.0;
    CGFloat maxX = MAX(minX, bounds.size.width - btnW - 8.0);
    CGFloat maxY = MAX(minY, bounds.size.height - btnH - 20.0);
    CGFloat x = MIN(MAX(minX, self.floatingMenuBtn.frame.origin.x), maxX);
    CGFloat y = MIN(MAX(minY, self.floatingMenuBtn.frame.origin.y), maxY);
    self.floatingMenuBtn.frame = CGRectMake(x, y, btnW, btnH);
}

- (void)relayoutForCurrentScreen {
    if (!self.overlayWin || !self.menuPanel) return;
    CGRect bounds = [self currentScreenBounds];
    self.overlayWin.frame = bounds;
    self.overlayWin.rootViewController.view.frame = bounds;
    self.espOverlayView.frame = bounds;
    [self clampMenuButtonToBounds:bounds];

    BOOL isPortrait = (bounds.size.height > bounds.size.width);
    CGFloat panelW = isPortrait
        ? MIN(410.0, bounds.size.width - 20.0)
        : MIN(570.0, bounds.size.width - 92.0);
    CGFloat panelH = isPortrait
        ? MIN(430.0, bounds.size.height - 150.0)
        : MIN(288.0, bounds.size.height - 24.0);

    CGFloat panelX = isPortrait
        ? (bounds.size.width - panelW) * 0.5
        : MIN(MAX(8.0, self.floatingMenuBtn.frame.origin.x + 58.0), MAX(8.0, bounds.size.width - panelW - 8.0));
    CGFloat panelY = isPortrait
        ? MIN(MAX(108.0, (bounds.size.height - panelH) * 0.55), MAX(108.0, bounds.size.height - panelH - 18.0))
        : MIN(MAX(12.0, (bounds.size.height - panelH) * 0.5), MAX(12.0, bounds.size.height - panelH - 12.0));

    self.menuPanel.frame = CGRectMake(panelX, panelY, panelW, panelH);

    self.brandTitleLbl.frame = CGRectMake(10, 8, 92, 22);
    self.closePanelBtn.frame = CGRectMake(panelW - 32, 8, 22, 22);
    self.espToggleBtn.frame = CGRectMake(panelW - 118, 8, 80, 22);
    CGFloat centerX = 104.0;
    CGFloat centerW = MAX(50.0, panelW - centerX - 124.0);
    self.gameNameLbl.frame = CGRectMake(centerX, 8, centerW, 22);
    self.headerDivider.frame = CGRectMake(10, 34, panelW - 20, 1);

    CGFloat bodyY = 42.0;
    CGFloat bodyH = panelH - bodyY - 10.0;

    if (isPortrait) {
        CGFloat topTabH = 38.0;
        self.navContainer.frame = CGRectMake(10, bodyY, panelW - 20, topTabH);
        CGFloat tabBtnW = (self.navContainer.frame.size.width - 21.0) * 0.5;
        self.homeTabBtn.frame = CGRectMake(7, 4, tabBtnW, 30);
        self.scanTabBtn.frame = CGRectMake(14 + tabBtnW, 4, tabBtnW, 30);

        CGFloat contentY = bodyY + topTabH + 8.0;
        CGFloat contentH = MAX(120.0, panelH - contentY - 10.0);
        CGFloat contentW = panelW - 20.0;

        self.homeInfoView.frame = CGRectMake(10, contentY, contentW, contentH);
        self.homeHeaderLbl.frame = CGRectMake(10, 8, contentW - 20, 18);
        self.homeBodyLbl.frame = CGRectMake(10, 30, contentW - 20, contentH - 38);

        CGFloat gap = 8.0;
        CGFloat topControlsH = (contentH - gap) * 0.48;
        CGFloat bottomLogH = contentH - gap - topControlsH;

        self.scanControlsView.frame = CGRectMake(10, contentY, contentW, topControlsH);
        self.scanLogView.frame = CGRectMake(10, contentY + topControlsH + gap, contentW, bottomLogH);

        CGFloat halfBtnW = (contentW - 16.0) * 0.5;
        self.filterModeBtn.frame = CGRectMake(6, 6, halfBtnW, 24);
        self.runScanBtn.frame = CGRectMake(10 + halfBtnW, 6, halfBtnW, 24);
        self.spawnedHeaderLbl.frame = CGRectMake(8, 34, contentW - 16, 14);
        self.spawnedButtonsScroll.frame = CGRectMake(6, 50, contentW - 12, MAX(36.0, topControlsH - 80.0));
        self.pasteboardLogBtn.frame = CGRectMake(6, topControlsH - 26, contentW - 12, 22);

        self.logHeaderLbl.frame = CGRectMake(8, 6, contentW - 16, 16);
        self.rvaLogView.frame = CGRectMake(6, 24, contentW - 12, MAX(40.0, bottomLogH - 28.0));
    } else {
        CGFloat leftW = 74.0;
        self.navContainer.frame = CGRectMake(10, bodyY, leftW, bodyH);
        self.homeTabBtn.frame = CGRectMake(7, 10, leftW - 14, 42);
        self.scanTabBtn.frame = CGRectMake(7, 62, leftW - 14, 42);

        CGFloat contentX = 10 + leftW + 8.0;
        CGFloat contentW = panelW - contentX - 10.0;

        self.homeInfoView.frame = CGRectMake(contentX, bodyY, contentW, bodyH);
        self.homeHeaderLbl.frame = CGRectMake(10, 8, contentW - 20, 18);
        self.homeBodyLbl.frame = CGRectMake(10, 30, contentW - 20, bodyH - 38);

        CGFloat halfGap = 8.0;
        CGFloat modColW = (contentW - halfGap) * 0.43;
        CGFloat logColW = contentW - halfGap - modColW;

        self.scanControlsView.frame = CGRectMake(contentX, bodyY, modColW, bodyH);
        self.scanLogView.frame = CGRectMake(contentX + modColW + halfGap, bodyY, logColW, bodyH);

        self.filterModeBtn.frame = CGRectMake(6, 6, (modColW - 16) * 0.50, 24);
        CGFloat scanX = 10 + (modColW - 16) * 0.50;
        self.runScanBtn.frame = CGRectMake(scanX, 6, modColW - scanX - 6, 24);
        self.spawnedHeaderLbl.frame = CGRectMake(8, 34, modColW - 16, 14);
        self.spawnedButtonsScroll.frame = CGRectMake(6, 50, modColW - 12, MAX(40.0, bodyH - 84.0));
        self.pasteboardLogBtn.frame = CGRectMake(6, bodyH - 28, modColW - 12, 22);

        self.logHeaderLbl.frame = CGRectMake(8, 6, logColW - 16, 16);
        self.rvaLogView.frame = CGRectMake(6, 24, logColW - 12, MAX(40.0, bodyH - 30.0));
    }

    [self rebuildSpawnedFeatureButtons];
}

- (void)setup {
    CGRect bounds = [self currentScreenBounds];
    UIWindowScene *scene = [self activeWindowScene];

    if (self.overlayWin) {
        if (scene && self.overlayWin.windowScene != scene) {
            self.overlayWin.windowScene = scene;
        }
        [self relayoutForCurrentScreen];
        self.overlayWin.hidden = NO;
        return;
    }

    if (scene) {
        self.overlayWin = [[IpkPassthroughWin alloc] initWithWindowScene:scene];
        self.overlayWin.frame = bounds;
    } else {
        self.overlayWin = [[IpkPassthroughWin alloc] initWithFrame:bounds];
    }

    self.overlayWin.windowLevel = UIWindowLevelNormal + 10;
    self.overlayWin.backgroundColor = [UIColor clearColor];

    IpkModRootVC *rootVC = [[IpkModRootVC alloc] init];
    rootVC.view.frame = bounds;
    rootVC.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) weakSelf = self;
    rootVC.onLayoutUpdated = ^(CGSize newSize) {
        [weakSelf relayoutForCurrentScreen];
    };
    self.overlayWin.rootViewController = rootVC;

    self.espOverlayView = [[IpkEspOverlayView alloc] initWithFrame:bounds];
    self.espOverlayView.hidden = YES;
    [rootVC.view addSubview:self.espOverlayView];

    UIColor *darkBg = [UIColor colorWithRed:0.05 green:0.05 blue:0.08 alpha:0.95];
    UIColor *cardBg = [UIColor colorWithRed:0.10 green:0.09 blue:0.17 alpha:0.84];
    UIColor *btnBg  = [UIColor colorWithRed:0.16 green:0.14 blue:0.25 alpha:0.95];
    UIColor *accentBorder = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];

    self.floatingMenuBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.floatingMenuBtn.frame = CGRectMake(14, 140, 48, 48);
    self.floatingMenuBtn.backgroundColor = [UIColor colorWithRed:0.05 green:0.04 blue:0.09 alpha:0.96];
    self.floatingMenuBtn.layer.cornerRadius = 24.0;
    self.floatingMenuBtn.layer.borderWidth = 1.8;
    self.floatingMenuBtn.layer.borderColor = accentBorder.CGColor;
    self.floatingMenuBtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.floatingMenuBtn setImage:IpkCyberIconPng() forState:UIControlStateNormal];
    [self.floatingMenuBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanMenu:)];
    [self.floatingMenuBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.floatingMenuBtn];

    self.menuPanel = [[UIView alloc] initWithFrame:CGRectZero];
    self.menuPanel.backgroundColor = darkBg;
    self.menuPanel.layer.cornerRadius = 12.0;
    self.menuPanel.layer.borderWidth = 1.4;
    self.menuPanel.layer.borderColor = accentBorder.CGColor;
    self.menuPanel.hidden = YES;
    [rootVC.view addSubview:self.menuPanel];

    self.brandTitleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.brandTitleLbl.text = @"@Ipkill_21";
    self.brandTitleLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    self.brandTitleLbl.font = [UIFont boldSystemFontOfSize:13];
    [self.menuPanel addSubview:self.brandTitleLbl];

    NSString *appName = [[NSBundle mainBundle] infoDictionary][@"CFBundleDisplayName"]
        ?: ([[NSBundle mainBundle] infoDictionary][@"CFBundleName"] ?: @"GAME");
    self.gameNameLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.gameNameLbl.text = [appName uppercaseString];
    self.gameNameLbl.textColor = [UIColor whiteColor];
    self.gameNameLbl.font = [UIFont boldSystemFontOfSize:12];
    self.gameNameLbl.textAlignment = NSTextAlignmentCenter;
    self.gameNameLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.menuPanel addSubview:self.gameNameLbl];

    self.espToggleBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.espToggleBtn.backgroundColor = btnBg;
    self.espToggleBtn.layer.cornerRadius = 6.0;
    self.espToggleBtn.layer.borderWidth = 1.0;
    self.espToggleBtn.layer.borderColor = accentBorder.CGColor;
    [self.espToggleBtn setTitle:@"ESP: OFF" forState:UIControlStateNormal];
    [self.espToggleBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.espToggleBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.espToggleBtn addTarget:self action:@selector(toggleEspOverlay) forControlEvents:UIControlEventTouchUpInside];
    [self.menuPanel addSubview:self.espToggleBtn];

    self.closePanelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closePanelBtn.backgroundColor = [UIColor colorWithRed:0.25 green:0.08 blue:0.18 alpha:0.95];
    self.closePanelBtn.layer.cornerRadius = 6.0;
    [self.closePanelBtn setTitle:@"X" forState:UIControlStateNormal];
    [self.closePanelBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.closePanelBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [self.closePanelBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.menuPanel addSubview:self.closePanelBtn];

    self.headerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerDivider.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.55];
    [self.menuPanel addSubview:self.headerDivider];

    self.navContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.navContainer.backgroundColor = cardBg;
    self.navContainer.layer.cornerRadius = 8.0;
    [self.menuPanel addSubview:self.navContainer];

    self.homeTabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeTabBtn.layer.cornerRadius = 8.0;
    self.homeTabBtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
    [self.homeTabBtn setImage:IpkCyberIconPng() forState:UIControlStateNormal];
    [self.homeTabBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [self.navContainer addSubview:self.homeTabBtn];

    self.scanTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.scanTabBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.18 alpha:0.9];
    self.scanTabBtn.layer.cornerRadius = 8.0;
    [self.scanTabBtn setTitle:@"RVA SCAN" forState:UIControlStateNormal];
    [self.scanTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.scanTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.scanTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [self.navContainer addSubview:self.scanTabBtn];

    self.homeInfoView = [[UIView alloc] initWithFrame:CGRectZero];
    self.homeInfoView.backgroundColor = cardBg;
    self.homeInfoView.layer.cornerRadius = 8.0;
    [self.menuPanel addSubview:self.homeInfoView];

    self.homeHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeHeaderLbl.text = @"@Ipkill_21 • THÔNG TIN BUNDLE & THIẾT BỊ";
    self.homeHeaderLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    self.homeHeaderLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.homeInfoView addSubview:self.homeHeaderLbl];

    self.homeBodyLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeBodyLbl.numberOfLines = 0;
    self.homeBodyLbl.textColor = [UIColor colorWithWhite:0.94 alpha:1.0];
    self.homeBodyLbl.font = [UIFont systemFontOfSize:11];
    self.homeBodyLbl.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Thiết bị: %@\n• Phiên bản: %@\n\n• %@",
                             IpkBundleInfo(), IpkDeviceInfo(), IpkGameVersion(), g_runtimeReportStr];
    [self.homeInfoView addSubview:self.homeBodyLbl];

    self.scanControlsView = [[UIView alloc] initWithFrame:CGRectZero];
    self.scanControlsView.backgroundColor = cardBg;
    self.scanControlsView.layer.cornerRadius = 8.0;
    self.scanControlsView.hidden = YES;
    [self.menuPanel addSubview:self.scanControlsView];

    self.scanLogView = [[UIView alloc] initWithFrame:CGRectZero];
    self.scanLogView.backgroundColor = cardBg;
    self.scanLogView.layer.cornerRadius = 8.0;
    self.scanLogView.hidden = YES;
    [self.menuPanel addSubview:self.scanLogView];

    self.filterModeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.filterModeBtn.backgroundColor = btnBg;
    self.filterModeBtn.layer.cornerRadius = 6.0;
    [self.filterModeBtn setTitle:@"Lọc: All" forState:UIControlStateNormal];
    [self.filterModeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.filterModeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.filterModeBtn addTarget:self action:@selector(cycleFilter) forControlEvents:UIControlEventTouchUpInside];
    [self.scanControlsView addSubview:self.filterModeBtn];

    self.runScanBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.runScanBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.runScanBtn.layer.cornerRadius = 6.0;
    [self.runScanBtn setTitle:@"Quét RVA" forState:UIControlStateNormal];
    [self.runScanBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.runScanBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.runScanBtn addTarget:self action:@selector(triggerRuntimeScan) forControlEvents:UIControlEventTouchUpInside];
    [self.scanControlsView addSubview:self.runScanBtn];

    self.spawnedHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.spawnedHeaderLbl.text = @"CLASS / RVA TỰ SINH";
    self.spawnedHeaderLbl.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0];
    self.spawnedHeaderLbl.font = [UIFont boldSystemFontOfSize:9.5];
    [self.scanControlsView addSubview:self.spawnedHeaderLbl];

    self.spawnedButtonsScroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.spawnedButtonsScroll.showsVerticalScrollIndicator = YES;
    [self.scanControlsView addSubview:self.spawnedButtonsScroll];

    self.pasteboardLogBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.pasteboardLogBtn.backgroundColor = btnBg;
    self.pasteboardLogBtn.layer.cornerRadius = 6.0;
    [self.pasteboardLogBtn setTitle:@"Copy RVA Log" forState:UIControlStateNormal];
    [self.pasteboardLogBtn setTitleColor:[UIColor colorWithRed:0.82 green:0.65 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
    self.pasteboardLogBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.pasteboardLogBtn addTarget:self action:@selector(copyLogToClipboard) forControlEvents:UIControlEventTouchUpInside];
    [self.scanControlsView addSubview:self.pasteboardLogBtn];

    self.logHeaderLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.logHeaderLbl.text = @"RVA & TÊN CLASS RUNTIME";
    self.logHeaderLbl.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0];
    self.logHeaderLbl.font = [UIFont boldSystemFontOfSize:10.0];
    [self.scanLogView addSubview:self.logHeaderLbl];

    self.rvaLogView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.rvaLogView.backgroundColor = [UIColor clearColor];
    self.rvaLogView.editable = NO;
    self.rvaLogView.selectable = YES;
    self.rvaLogView.showsVerticalScrollIndicator = YES;
    self.rvaLogView.textContainerInset = UIEdgeInsetsMake(2, 2, 2, 2);
    self.rvaLogView.textColor = [UIColor colorWithRed:0.88 green:0.82 blue:1.0 alpha:1.0];
    self.rvaLogView.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.rvaLogView.text = g_rvaLogStr;
    [self.scanLogView addSubview:self.rvaLogView];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(relayoutForCurrentScreen)
                                                 name:UIDeviceOrientationDidChangeNotification
                                               object:nil];

    [self relayoutForCurrentScreen];
    self.overlayWin.hidden = NO;
}

- (void)toggleEspOverlay {
    g_espPlayerEnabled = !g_espPlayerEnabled;
    self.espOverlayView.hidden = !g_espPlayerEnabled;
    if (g_espPlayerEnabled && IpkEspList().count == 0) {
        IpkRunRuntimeScan();
    }
    [self.espToggleBtn setTitle:(g_espPlayerEnabled ? @"ESP: ON" : @"ESP: OFF") forState:UIControlStateNormal];
    self.espToggleBtn.backgroundColor = g_espPlayerEnabled
        ? [UIColor colorWithRed:0.12 green:0.45 blue:0.28 alpha:0.95]
        : [UIColor colorWithRed:0.16 green:0.14 blue:0.25 alpha:0.95];
    [self.espOverlayView setNeedsDisplay];
}

- (void)rebuildSpawnedFeatureButtons {
    if (!self.spawnedButtonsScroll) return;
    for (UIView *sub in [self.spawnedButtonsScroll.subviews copy]) {
        [sub removeFromSuperview];
    }

    NSArray<IpkDiscoveredTarget *> *items = IpkDynamicTargets();
    CGFloat rowH = 26.0;
    CGFloat gap = 4.0;
    CGFloat w = MAX(60.0, self.spawnedButtonsScroll.bounds.size.width - 4.0);

    if (items.count == 0) {
        UILabel *emptyLbl = [[UILabel alloc] initWithFrame:CGRectMake(4, 4, w - 8, 36)];
        emptyLbl.numberOfLines = 2;
        emptyLbl.text = @"Bấm [Quét RVA] để lấy RVA & tên class.";
        emptyLbl.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
        emptyLbl.font = [UIFont systemFontOfSize:9.5];
        [self.spawnedButtonsScroll addSubview:emptyLbl];
        self.spawnedButtonsScroll.contentSize = CGSizeMake(w, 44);
        return;
    }

    UIColor *accentBorder = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:0.9];
    for (NSInteger i = 0; i < (NSInteger)items.count; i++) {
        IpkDiscoveredTarget *target = items[i];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = CGRectMake(2, i * (rowH + gap), w - 4, rowH);
        btn.tag = 700 + i;
        btn.layer.cornerRadius = 6.0;
        btn.layer.borderWidth = 1.0;
        btn.layer.borderColor = accentBorder.CGColor;
        btn.backgroundColor = target.featureEnabled
            ? [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95]
            : [UIColor colorWithRed:0.13 green:0.12 blue:0.20 alpha:0.92];
        NSString *prefix = target.featureEnabled ? @"ON " : @"";
        [btn setTitle:[NSString stringWithFormat:@"%@%@", prefix, target.title] forState:UIControlStateNormal];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
        [btn addTarget:self action:@selector(onSpawnedButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.spawnedButtonsScroll addSubview:btn];
    }

    self.spawnedButtonsScroll.contentSize = CGSizeMake(w, items.count * (rowH + gap) + 6.0);
}

- (void)onSpawnedButtonTapped:(UIButton *)sender {
    NSInteger idx = sender.tag - 700;
    NSArray<IpkDiscoveredTarget *> *items = IpkDynamicTargets();
    if (idx < 0 || idx >= (NSInteger)items.count) return;

    IpkDiscoveredTarget *target = items[idx];
    target.featureEnabled = !target.featureEnabled;
    [self rebuildSpawnedFeatureButtons];

    self.rvaLogView.text = [NSString stringWithFormat:@"[%@] %@\nRVA: 0x%llx | Trạng thái: %@\n\n%@",
                            target.moduleName,
                            target.className,
                            (unsigned long long)target.rva,
                            target.featureEnabled ? @"BẬT" : @"TẮT",
                            g_rvaLogStr];
}

- (void)togglePanel {
    self.menuPanel.hidden = !self.menuPanel.hidden;
    if (!self.menuPanel.hidden) {
        [self relayoutForCurrentScreen];
        self.rvaLogView.text = g_rvaLogStr;
    }
}

- (void)closePanel { self.menuPanel.hidden = YES; }

- (void)handlePanMenu:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.overlayWin];
    self.floatingMenuBtn.center = CGPointMake(self.floatingMenuBtn.center.x + delta.x, self.floatingMenuBtn.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:self.overlayWin];
    [self clampMenuButtonToBounds:[self currentScreenBounds]];
}

- (void)showHomeTab {
    self.homeInfoView.hidden = NO;
    self.scanControlsView.hidden = YES;
    self.scanLogView.hidden = YES;
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.scanTabBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.18 alpha:0.9];
    self.homeBodyLbl.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Thiết bị: %@\n• Phiên bản: %@\n\n• %@",
                             IpkBundleInfo(), IpkDeviceInfo(), IpkGameVersion(), g_runtimeReportStr];
}

- (void)showModTab {
    self.homeInfoView.hidden = YES;
    self.scanControlsView.hidden = NO;
    self.scanLogView.hidden = NO;
    self.scanTabBtn.backgroundColor = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.18 alpha:0.9];
    [self relayoutForCurrentScreen];
    self.rvaLogView.text = g_rvaLogStr;
}

- (void)cycleFilter {
    g_ipkFilter = (IpkFilterMode)((g_ipkFilter + 1) % 5);
    NSString *title = @"Lọc: All";
    if (g_ipkFilter == IpkFilterFPS) title = @"Lọc: FPS";
    else if (g_ipkFilter == IpkFilterRPGMMO) title = @"Lọc: RPG/MMO";
    else if (g_ipkFilter == IpkFilterCombatSkill) title = @"Lọc: Skill/Dmg";
    else if (g_ipkFilter == IpkFilterStatMove) title = @"Lọc: HP/Pos";
    [self.filterModeBtn setTitle:title forState:UIControlStateNormal];
    [self triggerRuntimeScan];
}

- (void)triggerRuntimeScan {
    self.rvaLogView.text = @"Đang quét RVA & tên class lúc runtime...";
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        IpkRunRuntimeScan();
        dispatch_async(dispatch_get_main_queue(), ^{
            [self rebuildSpawnedFeatureButtons];
            self.rvaLogView.text = g_rvaLogStr;
            if (g_espPlayerEnabled) {
                [self.espOverlayView setNeedsDisplay];
            }
        });
    });
}

- (void)copyLogToClipboard {
    [UIPasteboard generalPasteboard].string = g_rvaLogStr ?: @"";
    self.rvaLogView.text = [NSString stringWithFormat:@"[ĐÃ COPY LOG]\n\n%@", g_rvaLogStr];
}

@end

// ============================================================================
// 7. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkModUI shared] setup];
            });
        });

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IpkModUI shared] setup];
            });
        }];
    }
}
