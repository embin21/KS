#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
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
static inline void UniMod_MSHookFunctionFallback(void *symbol, void *replace, void **result) {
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
#define MSHookFunction(symbol, replace, result) UniMod_MSHookFunctionFallback((void *)(symbol), (void *)(replace), (void **)(result))
#ifdef __cplusplus
}
#endif
#endif

// ============================================================================
// 0. CẤU HÌNH QUÉT ĐA GAME & TỰ SINH NÚT (MẶC ĐỊNH AN TOÀN CHO IOS SIDELOAD)
// ============================================================================
#define ENABLE_AUTO_HOOK_OFFSETS 0
#define MAX_SCAN_LOG_ENTRIES 160
#define MAX_DYNAMIC_MOD_BUTTONS 14

typedef NS_ENUM(NSInteger, UniFilterMode) {
    UniFilterAll = 0,
    UniFilterFPS,
    UniFilterRPGMMO,
    UniFilterCombatSkill,
    UniFilterStatMove
};

@interface DiscoveredTargetItem : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *rawName;
@property (nonatomic, assign) uint64_t rva;
@property (nonatomic, assign) uintptr_t runtimeAddr;
@property (nonatomic, assign) BOOL hookApplied;
@property (nonatomic, assign) BOOL featureEnabled;
@end

@implementation DiscoveredTargetItem
@end

static uintptr_t g_base = 0;
static uint64_t g_textSize = 0;
static int32_t g_baseImageIndex = -1;
static NSString *g_baseNameStr = @"Chưa quét base";

static UniFilterMode g_uniFilter = UniFilterAll;
static int g_foundRvaCount = 0;
static int g_foundMetaCount = 0;
static int g_foundScriptCount = 0;
static int g_hookedOffsetCount = 0;

static NSString *g_runtimeReportStr = @"Universal Scanner (FPS & RPG/MMO) • Sẵn sàng quét";
static NSString *g_rvaLogStr = @"Bấm [Quét & Hook] để quét module game, Obj-C/RVA, metadata & tài nguyên...";
static NSMutableArray<DiscoveredTargetItem *> *g_dynamicTargets = nil;

__attribute__((unused))
static NSMutableArray<DiscoveredTargetItem *> *DynamicTargetList(void) {
    if (!g_dynamicTargets) {
        g_dynamicTargets = [NSMutableArray array];
    }
    return g_dynamicTargets;
}

// ============================================================================
// 1. RESET DỮ LIỆU TÀI KHOẢN KHÁCH CỤC BỘ (DÙNG CHUNG MỌI GAME)
// ============================================================================
__attribute__((unused))
static NSString *ResetGuestAccountData(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSInteger clearedItems = 0;

    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
    if (bundleId.length > 0) {
        [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:bundleId];
        [[NSUserDefaults standardUserDefaults] synchronize];
        clearedItems++;
    }

    NSArray<id> *secClasses = @[(__bridge id)kSecClassGenericPassword, (__bridge id)kSecClassInternetPassword];
    for (id secClass in secClasses) {
        NSDictionary *query = @{ (__bridge id)kSecClass: secClass };
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        if (status == errSecSuccess || status == errSecItemNotFound) {
            clearedItems++;
        }
    }

    NSArray<NSString *> *searchDirs = @[
        [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject] ?: @"",
        NSTemporaryDirectory() ?: @""
    ];

    for (NSString *dir in searchDirs) {
        if (dir.length == 0 || ![fm fileExistsAtPath:dir]) continue;
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
        for (NSString *entry in entries) {
            NSString *lower = [entry lowercaseString];
            if ([lower containsString:@"guest"] ||
                [lower containsString:@"account"] ||
                [lower containsString:@"auth"] ||
                [lower containsString:@"login"] ||
                [lower containsString:@"session"] ||
                [lower containsString:@"user"] ||
                [lower containsString:@"token"]) {
                NSString *fullPath = [dir stringByAppendingPathComponent:entry];
                if ([fm removeItemAtPath:fullPath error:nil]) {
                    clearedItems++;
                }
            }
        }
    }

    return [NSString stringWithFormat:@"Đã dọn %ld mục dữ liệu khách cục bộ. Hãy thoát hẳn game rồi mở lại để đăng nhập khách mới.", (long)clearedItems];
}

// ============================================================================
// 2. BỘ LỌC TÊN HÀM / CLASS CHO ĐA THỂ LOẠI (FPS & RPG/MMO)
// ============================================================================
__attribute__((unused))
static BOOL ContainsKeywordToken(const char *haystack, const char *needle) {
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
static BOOL IsNoisySystemSymbol(const char *s) {
    if (!s || s[0] == '\0') return YES;
    if (strncmp(s, "__ZTI", 5) == 0 || strncmp(s, "__ZTS", 5) == 0 || strncmp(s, "__ZTV", 5) == 0 ||
        strncmp(s, "___ZTI", 6) == 0 || strncmp(s, "___ZTS", 6) == 0 || strncmp(s, "___ZTV", 6) == 0) return YES;
    if (strncasecmp(s, "OAL", 3) == 0 ||
        strncasecmp(s, "AL", 2) == 0 ||
        strncasecmp(s, "CCAction", 8) == 0 ||
        strncasecmp(s, "UI", 2) == 0 ||
        strncasecmp(s, "NS", 2) == 0 ||
        strncasecmp(s, "CA", 2) == 0 ||
        strncasecmp(s, "CG", 2) == 0 ||
        strncasecmp(s, "SK", 2) == 0 ||
        strncasecmp(s, "MTK", 3) == 0 ||
        strncmp(s, "_", 1) == 0) return YES;
    if (strcasestr(s, "webrtc") != NULL || strcasestr(s, "std::__1") != NULL ||
        strcasestr(s, "char_traits") != NULL || strcasestr(s, "BlockCache") != NULL ||
        strcasestr(s, "PushResampler") != NULL || strcasestr(s, "Audio") != NULL ||
        strcasestr(s, "Sound") != NULL || strcasestr(s, "Action") != NULL ||
        strcasestr(s, "Ease") != NULL) return YES;
    return NO;
}

__attribute__((unused))
static BOOL MatchesFPSKeywords(const char *str) {
    return (
        strcasestr(str, "aim") || strcasestr(str, "recoil") || strcasestr(str, "spread") ||
        strcasestr(str, "sway") || strcasestr(str, "bullet") || strcasestr(str, "ammo") ||
        strcasestr(str, "reload") || strcasestr(str, "weapon") || strcasestr(str, "sniper") ||
        strcasestr(str, "scope") || strcasestr(str, "crosshair") || strcasestr(str, "hitscan") ||
        strcasestr(str, "raycast") || strcasestr(str, "headshot") || strcasestr(str, "shoot") ||
        strcasestr(str, "camera") || strcasestr(str, "radar") ||
        ContainsKeywordToken(str, "gun") || ContainsKeywordToken(str, "mag") ||
        ContainsKeywordToken(str, "fov") || ContainsKeywordToken(str, "fps") ||
        ContainsKeywordToken(str, "esp") || ContainsKeywordToken(str, "fire")
    );
}

__attribute__((unused))
static BOOL MatchesRPGMMOKeywords(const char *str) {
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
        ContainsKeywordToken(str, "rpg") || ContainsKeywordToken(str, "mmo") ||
        ContainsKeywordToken(str, "mob") || ContainsKeywordToken(str, "npc") ||
        ContainsKeywordToken(str, "pet") || ContainsKeywordToken(str, "clan") ||
        ContainsKeywordToken(str, "pvp") || ContainsKeywordToken(str, "mp") ||
        ContainsKeywordToken(str, "hp") || ContainsKeywordToken(str, "exp") ||
        ContainsKeywordToken(str, "bag") || ContainsKeywordToken(str, "drop")
    );
}

__attribute__((unused))
static BOOL MatchesUniFeature(const char *str) {
    if (!str || str[0] == '\0') return NO;
    if (IsNoisySystemSymbol(str)) return NO;

    size_t len = strlen(str);
    if (len < 3 || len > 160) return NO;

    if (g_uniFilter == UniFilterFPS) {
        return MatchesFPSKeywords(str);
    } else if (g_uniFilter == UniFilterRPGMMO) {
        return MatchesRPGMMOKeywords(str);
    } else if (g_uniFilter == UniFilterCombatSkill) {
        return (strcasestr(str, "skill") || strcasestr(str, "attack") || strcasestr(str, "damage") ||
                ContainsKeywordToken(str, "dmg") || strcasestr(str, "crit") || ContainsKeywordToken(str, "hit") ||
                strcasestr(str, "fight") || strcasestr(str, "battle") || strcasestr(str, "combo") ||
                ContainsKeywordToken(str, "cd") || strcasestr(str, "cooldown") || ContainsKeywordToken(str, "atk") ||
                strcasestr(str, "weapon") || strcasestr(str, "bullet") || strcasestr(str, "shoot"));
    } else if (g_uniFilter == UniFilterStatMove) {
        return (ContainsKeywordToken(str, "hp") || ContainsKeywordToken(str, "mp") || strcasestr(str, "health") ||
                strcasestr(str, "mana") || strcasestr(str, "stamina") || strcasestr(str, "speed") ||
                strcasestr(str, "move") || ContainsKeywordToken(str, "pos") || strcasestr(str, "position") ||
                strcasestr(str, "stat") || strcasestr(str, "attr") || strcasestr(str, "level") ||
                ContainsKeywordToken(str, "exp") || ContainsKeywordToken(str, "spd"));
    }

    return MatchesFPSKeywords(str) || MatchesRPGMMOKeywords(str) ||
           strcasestr(str, "damage") || ContainsKeywordToken(str, "dmg") ||
           strcasestr(str, "speed") || strcasestr(str, "move") || ContainsKeywordToken(str, "pos");
}

__attribute__((unused))
static NSString *InferFunctionalPrefix(const char *rawName) {
    if (!rawName || rawName[0] == '\0') return @"Func";

    if (strcasestr(rawName, "aim") || strcasestr(rawName, "recoil") || strcasestr(rawName, "spread") ||
        strcasestr(rawName, "headshot") || strcasestr(rawName, "raycast") || strcasestr(rawName, "hitscan")) {
        return @"FPS/Aim";
    }
    if (strcasestr(rawName, "weapon") || ContainsKeywordToken(rawName, "gun") || strcasestr(rawName, "bullet") ||
        strcasestr(rawName, "ammo") || strcasestr(rawName, "reload") || strcasestr(rawName, "shoot")) {
        return @"FPS/Gun";
    }
    if (strcasestr(rawName, "scope") || ContainsKeywordToken(rawName, "fov") || strcasestr(rawName, "camera") ||
        strcasestr(rawName, "radar") || strcasestr(rawName, "esp")) {
        return @"FPS/View";
    }

    if (strcasestr(rawName, "skill") || strcasestr(rawName, "spell") || strcasestr(rawName, "talent") ||
        ContainsKeywordToken(rawName, "cd") || strcasestr(rawName, "cooldown")) {
        return @"RPG/Skill";
    }
    if (strcasestr(rawName, "damage") || ContainsKeywordToken(rawName, "dmg") || strcasestr(rawName, "crit") ||
        strcasestr(rawName, "attack") || ContainsKeywordToken(rawName, "atk")) {
        return @"Dame/Hit";
    }
    if (ContainsKeywordToken(rawName, "hp") || ContainsKeywordToken(rawName, "mp") || strcasestr(rawName, "health") ||
        strcasestr(rawName, "mana") || strcasestr(rawName, "stamina") || strcasestr(rawName, "stat") ||
        strcasestr(rawName, "level") || ContainsKeywordToken(rawName, "exp")) {
        return @"RPG/Stat";
    }
    if (strcasestr(rawName, "speed") || ContainsKeywordToken(rawName, "spd") || strcasestr(rawName, "move") ||
        ContainsKeywordToken(rawName, "pos") || strcasestr(rawName, "position")) {
        return @"Tốc/Pos";
    }
    if (strcasestr(rawName, "boss") || strcasestr(rawName, "raid") || strcasestr(rawName, "dungeon") ||
        strcasestr(rawName, "monster") || ContainsKeywordToken(rawName, "mob") ||
        ContainsKeywordToken(rawName, "npc") || ContainsKeywordToken(rawName, "pet") ||
        strcasestr(rawName, "mount") || strcasestr(rawName, "guild") || strcasestr(rawName, "party")) {
        return @"MMO/World";
    }
    if (strcasestr(rawName, "item") || strcasestr(rawName, "equip") || strcasestr(rawName, "inventory") ||
        ContainsKeywordToken(rawName, "bag") || strcasestr(rawName, "quest") || strcasestr(rawName, "loot") ||
        strcasestr(rawName, "trade") || strcasestr(rawName, "auction")) {
        return @"MMO/Đồ";
    }
    return @"Mod";
}

// ============================================================================
// 3. PHÁT HIỆN MODULE & TÍNH BASE ADDRESS (TƯƠNG THÍCH MỌI GAME)
// ============================================================================
__attribute__((unused))
static NSString *ShortModuleNameFromPath(const char *path, NSString *fallback) {
    if (!path) return fallback;
    const char *slash = strrchr(path, '/');
    const char *base = slash ? (slash + 1) : path;
    NSString *s = [NSString stringWithUTF8String:base];
    return (s.length > 0) ? s : fallback;
}

__attribute__((unused))
static uint64_t GetImageTextSize(uint32_t imageIndex, uint64_t *outTextVmAddr) {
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
static BOOL IsAppleSystemImagePath(const char *path) {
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
static uintptr_t ComputeEffectiveBase(uint32_t imageIndex) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
    if (!header) return 0;

    uint64_t textVmAddr = 0;
    uint64_t tSize = GetImageTextSize(imageIndex, &textVmAddr);
    if ((int32_t)imageIndex == g_baseImageIndex) {
        g_textSize = tSize;
    }

    if (textVmAddr != 0) return (uintptr_t)((intptr_t)textVmAddr + slide);
    return (uintptr_t)header;
}

__attribute__((unused))
static uintptr_t DetectGameBase(void) {
    uint32_t count = _dyld_image_count();
    int32_t chosenIdx = 0;
    uint64_t bestNonLauncherSize = 0;
    int32_t bestNonLauncherIdx = -1;
    uint64_t bestAnyAppSize = 0;
    int32_t bestAnyAppIdx = -1;

    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || IsAppleSystemImagePath(name)) continue;

        uint64_t tSize = GetImageTextSize(i, NULL);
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
    g_baseNameStr = ShortModuleNameFromPath(chosenName, @"GAME");
    g_baseImageIndex = chosenIdx;
    return ComputeEffectiveBase((uint32_t)chosenIdx);
}

// ============================================================================
// 4. TỰ ĐỘNG HOOK OFFSET & ĐẺ NÚT CHỨC NĂNG
// ============================================================================
static void *g_autoHookOrigPtr = NULL;

__attribute__((unused))
static void AutoOffsetTrampolineHook(void *a0, void *a1, void *a2, void *a3) {
    typedef void *(*GenericFn4)(void *, void *, void *, void *);
    GenericFn4 origFn = (GenericFn4)g_autoHookOrigPtr;
    if (origFn) {
        (void)origFn(a0, a1, a2, a3);
    }
}

__attribute__((unused))
static BOOL TryAutoHookTarget(DiscoveredTargetItem *target) {
    if (!target || target.runtimeAddr == 0) return NO;
    if (target.hookApplied) return YES;

#if ENABLE_AUTO_HOOK_OFFSETS
    void *origOut = NULL;
    MSHookFunction((void *)target.runtimeAddr, (void *)AutoOffsetTrampolineHook, (void **)&origOut);
    if (origOut != NULL) {
        g_autoHookOrigPtr = origOut;
        target.hookApplied = YES;
        g_hookedOffsetCount++;
        return YES;
    }
#endif
    return NO;
}

__attribute__((unused))
static NSString *MakeShortButtonTitle(const char *rawName, NSInteger index) {
    NSString *prefix = InferFunctionalPrefix(rawName);
    if (!rawName || rawName[0] == '\0') {
        return [NSString stringWithFormat:@"[%@] #%ld", prefix, (long)(index + 1)];
    }
    const char *p = rawName;
    while (*p == '_') p++;
    NSString *full = [NSString stringWithUTF8String:p] ?: [NSString stringWithFormat:@"Fn%ld", (long)(index + 1)];
    NSArray<NSString *> *parts = [full componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@":."]];
    NSString *candidate = parts.lastObject ?: full;
    if (candidate.length > 10) {
        candidate = [candidate substringToIndex:10];
    }
    return [NSString stringWithFormat:@"[%@] %@", prefix, candidate];
}

// ============================================================================
// 5. QUÉT MODULE, RVA, OBJ-C, METADATA & SCRIPTS / ASSETS
// ============================================================================
__attribute__((unused))
static void ScanLoadedAppModules(NSMutableString *logOut) {
    uint32_t count = _dyld_image_count();
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    int printed = 0;

    [logOut appendString:@"[MODULES GAME ĐÃ NẠP]\n"];
    for (uint32_t i = 0; i < count && printed < 14; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || IsAppleSystemImagePath(name)) continue;
        BOOL isInApp = (bundlePath.length > 0 && strncmp(name, [bundlePath UTF8String], strlen([bundlePath UTF8String])) == 0);
        if (isInApp || strcasestr(name, "UnityFramework") != NULL || strcasestr(name, "conch") != NULL ||
            strcasestr(name, "lua") != NULL || strcasestr(name, "cocos") != NULL) {
            uint64_t tSize = GetImageTextSize(i, NULL);
            [logOut appendFormat:@"  #%u %@ (0x%llx)\n", i, ShortModuleNameFromPath(name, @"Img"), (unsigned long long)tSize];
            printed++;
        }
    }
    if (printed == 0) {
        [logOut appendString:@"  (Chỉ có module khởi chạy chính)\n"];
    }
}

__attribute__((unused))
static void ScanSingleImageSymbolsAndClasses(uint32_t imageIndex, BOOL allowAnyNameInSmallDylib, NSMutableString *logOut, int *hits) {
    const char *imgName = _dyld_get_image_name(imageIndex);
    const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
    if (!mh || !imgName) return;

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

    NSString *modShort = ShortModuleNameFromPath(imgName, @"Mod");

    if (symtab && linkedit && textSeg) {
        uintptr_t linkeditBase = (uintptr_t)linkedit->vmaddr + (uintptr_t)slide - (uintptr_t)linkedit->fileoff;
        const struct nlist_64 *syms = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
        const char *strtab = (const char *)(linkeditBase + symtab->stroff);

        for (uint32_t s = 0; s < symtab->nsyms && *hits < (MAX_SCAN_LOG_ENTRIES / 2); s++) {
            uint32_t strx = syms[s].n_un.n_strx;
            if (strx == 0 || strx >= symtab->strsize) continue;
            if ((syms[s].n_type & N_TYPE) != N_SECT || syms[s].n_value == 0) continue;

            const char *rawName = strtab + strx;
            BOOL matched = MatchesUniFeature(rawName) || (allowAnyNameInSmallDylib && !IsNoisySystemSymbol(rawName) && strlen(rawName) >= 3);
            if (matched) {
                uint64_t rva = (syms[s].n_value >= textSeg->vmaddr) ? (syms[s].n_value - textSeg->vmaddr) : 0;
                uintptr_t runtimeAddr = (uintptr_t)((intptr_t)syms[s].n_value + slide);
                if (rva > 0) {
                    DiscoveredTargetItem *item = [[DiscoveredTargetItem alloc] init];
                    item.rva = rva;
                    item.runtimeAddr = runtimeAddr;
                    item.rawName = [NSString stringWithUTF8String:rawName] ?: @"UnknownSym";
                    item.title = MakeShortButtonTitle(rawName, DynamicTargetList().count);
                    BOOL hooked = TryAutoHookTarget(item);

                    if (DynamicTargetList().count < MAX_DYNAMIC_MOD_BUTTONS) {
                        [DynamicTargetList() addObject:item];
                    }

                    [logOut appendFormat:@"• [%@ RVA:0x%llx] %s [%@]\n",
                     modShort,
                     (unsigned long long)rva,
                     rawName,
                     hooked ? @"HOOKED" : (ENABLE_AUTO_HOOK_OFFSETS ? @"SKIP" : @"READY")];
                    (*hits)++;
                }
            }
        }
    }

    unsigned int outCount = 0;
    const char **classNames = objc_copyClassNamesForImage(imgName, &outCount);
    if (classNames && outCount > 0) {
        uint64_t textVmAddr = 0;
        uint64_t tSize = GetImageTextSize(imageIndex, &textVmAddr);
        uintptr_t effBase = (textVmAddr != 0) ? (uintptr_t)((intptr_t)textVmAddr + slide) : (uintptr_t)mh;

        for (unsigned int i = 0; i < outCount && *hits < (MAX_SCAN_LOG_ENTRIES / 2); i++) {
            const char *cname = classNames[i];
            if (!cname) continue;
            BOOL matched = MatchesUniFeature(cname) || (allowAnyNameInSmallDylib && !IsNoisySystemSymbol(cname) && strlen(cname) >= 3);
            if (matched) {
                Class cls = objc_getClass(cname);
                IMP impPtr = cls ? class_getMethodImplementation(cls, @selector(description)) : NULL;
                uint64_t rva = 0;
                uintptr_t rtAddr = (uintptr_t)impPtr;
                if (rtAddr > effBase && tSize > 0 && (rtAddr - effBase) < tSize) {
                    rva = (uint64_t)(rtAddr - effBase);
                }

                DiscoveredTargetItem *item = [[DiscoveredTargetItem alloc] init];
                item.rva = rva;
                item.runtimeAddr = rtAddr;
                item.rawName = [NSString stringWithUTF8String:cname] ?: @"ObjCClass";
                item.title = MakeShortButtonTitle(cname, DynamicTargetList().count);
                BOOL hooked = TryAutoHookTarget(item);

                if (DynamicTargetList().count < MAX_DYNAMIC_MOD_BUTTONS) {
                    [DynamicTargetList() addObject:item];
                }

                [logOut appendFormat:@"• [%@ ObjC:0x%llx] %s [%@]\n",
                 modShort,
                 (unsigned long long)rva,
                 cname,
                 hooked ? @"HOOKED" : @"READY"];
                (*hits)++;
            }
        }
        free(classNames);
    }
}

__attribute__((unused))
static void ScanLhtSymtabAndSpawnTargets(NSMutableString *logOut, int *outRvaHits) {
    int hits = 0;
    [logOut appendString:@"[RVA & HÀM FPS / RPG-MMO]\n"];

    if (g_baseImageIndex >= 0) {
        ScanSingleImageSymbolsAndClasses((uint32_t)g_baseImageIndex, NO, logOut, &hits);
    }

    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count && hits < (MAX_SCAN_LOG_ENTRIES / 2); i++) {
        if ((int32_t)i == g_baseImageIndex) continue;
        const char *name = _dyld_get_image_name(i);
        if (!name || IsAppleSystemImagePath(name)) continue;

        BOOL isInApp = (bundlePath.length > 0 && strncmp(name, [bundlePath UTF8String], strlen([bundlePath UTF8String])) == 0);
        if (isInApp) {
            uint64_t tSize = GetImageTextSize(i, NULL);
            BOOL isSmallHelperDylib = (tSize > 0 && tSize < 0x100000);
            ScanSingleImageSymbolsAndClasses(i, isSmallHelperDylib, logOut, &hits);
        }
    }

    if (hits == 0) {
        [logOut appendString:@"  (Không có symbol/class khớp bộ lọc hiện tại)\n"];
    }
    *outRvaHits = hits;
}

typedef struct {
    uint32_t sanity;
    int32_t version;
    uint32_t stringLiteralOffset;
    uint32_t stringLiteralSize;
    uint32_t stringLiteralDataOffset;
    uint32_t stringLiteralDataSize;
    uint32_t stringOffset;
    uint32_t stringSize;
} UniMetadataPrefix;

__attribute__((unused))
static void ScanLhtMetadataNames(NSMutableString *logOut, int *outMetaHits) {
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
        [logOut appendString:@"[METADATA] Không có global-metadata.dat (không dùng Unity IL2CPP).\n"];
        *outMetaHits = 0;
        return;
    }

    NSData *metaData = [NSData dataWithContentsOfFile:metaPath options:NSDataReadingMappedIfSafe error:nil];
    if (!metaData || metaData.length < sizeof(UniMetadataPrefix)) return;

    const uint8_t *bytes = (const uint8_t *)metaData.bytes;
    const UniMetadataPrefix *hdr = (const UniMetadataPrefix *)bytes;
    if (hdr->sanity != 0xFAB11BAF || (uint64_t)hdr->stringOffset + (uint64_t)hdr->stringSize > metaData.length) return;

    [logOut appendFormat:@"[UNITY IL2CPP METADATA (v%d)]\n", hdr->version];
    const char *strTable = (const char *)(bytes + hdr->stringOffset);
    uint32_t cursor = 0;
    int hits = 0;

    while (cursor < hdr->stringSize && hits < (MAX_SCAN_LOG_ENTRIES / 2)) {
        const char *currStr = strTable + cursor;
        size_t slen = strnlen(currStr, hdr->stringSize - cursor);
        if (slen == 0) {
            cursor++;
            continue;
        }

        BOOL validId = YES;
        for (size_t k = 0; k < slen; k++) {
            char ch = currStr[k];
            if (!((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '.')) {
                validId = NO;
                break;
            }
        }

        if (validId && MatchesUniFeature(currStr)) {
            if (DynamicTargetList().count < MAX_DYNAMIC_MOD_BUTTONS) {
                DiscoveredTargetItem *item = [[DiscoveredTargetItem alloc] init];
                item.rva = 0;
                item.runtimeAddr = 0;
                item.rawName = [NSString stringWithUTF8String:currStr] ?: @"MetaSym";
                item.title = MakeShortButtonTitle(currStr, DynamicTargetList().count);
                [DynamicTargetList() addObject:item];
            }
            [logOut appendFormat:@"  + %s\n", currStr];
            hits++;
        }

        cursor += (uint32_t)slen + 1;
    }
    *outMetaHits = hits;
}

__attribute__((unused))
static BOOL IsIgnorableAssetFile(NSString *fileName) {
    NSString *lower = [fileName lowercaseString];
    if ([lower isEqualToString:@"info.plist"] ||
        [lower isEqualToString:@"pkginfo"] ||
        [lower hasPrefix:@"tahoma"] ||
        [lower hasPrefix:@"number."] ||
        [lower hasPrefix:@"icon"] ||
        [lower hasPrefix:@"launch"]) {
        return YES;
    }
    return NO;
}

__attribute__((unused))
static void ScanLhtScripts(NSMutableString *logOut, int *outScriptHits) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    NSString *docPath = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject] ?: @"";
    NSString *libPath = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) firstObject] ?: @"";
    NSSet<NSString *> *interestingExts = [NSSet setWithArray:@[
        @"lua", @"luac", @"jsc", @"js", @"json", @"xml", @"dat", @"bin", @"bytes", @"cfg", @"sqlite", @"db"
    ]];

    int hits = 0;
    [logOut appendString:@"[SCRIPTS / ASSETS]\n"];

    NSArray<NSString *> *roots = @[bundlePath, docPath, libPath];
    for (NSString *root in roots) {
        if (root.length == 0 || ![fm fileExistsAtPath:root]) continue;
        NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:root];
        for (NSString *relPath in enumerator) {
            NSString *ext = [[relPath pathExtension] lowercaseString];
            NSString *baseName = [relPath lastPathComponent];
            if ([interestingExts containsObject:ext] && !IsIgnorableAssetFile(baseName)) {
                NSString *fullPath = [root stringByAppendingPathComponent:relPath];
                NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
                unsigned long long fsize = [attrs fileSize];
                [logOut appendFormat:@"  * %@ (%.2f KB)\n", baseName, (double)fsize / 1024.0];
                hits++;
                if (hits >= 25) break;
            }
        }
        if (hits >= 25) break;
    }

    if (hits == 0) {
        [logOut appendString:@"  (Không thấy file script/dữ liệu rời — dữ liệu đóng gói bên trong binary/nhánh tải)\n"];
    }
    *outScriptHits = hits;
}

__attribute__((unused))
static void RunLhtAutoDiscovery(void) {
    g_base = DetectGameBase();
    [DynamicTargetList() removeAllObjects];
    g_hookedOffsetCount = 0;

    NSMutableString *logBuilder = [NSMutableString string];
    [logBuilder appendFormat:@"=== UNIVERSAL GAME SCANNER ===\nModule: %@ (#%d) | Base: 0x%lx | Size: 0x%llx\nAutoHook: %s\n\n",
     g_baseNameStr,
     g_baseImageIndex,
     (unsigned long)g_base,
     (unsigned long long)g_textSize,
     ENABLE_AUTO_HOOK_OFFSETS ? "ON" : "SAFE_OFF"];

    ScanLoadedAppModules(logBuilder);
    [logBuilder appendString:@"\n"];

    int rvaHits = 0;
    int metaHits = 0;
    int scriptHits = 0;

    ScanLhtSymtabAndSpawnTargets(logBuilder, &rvaHits);
    [logBuilder appendString:@"\n"];
    ScanLhtMetadataNames(logBuilder, &metaHits);
    [logBuilder appendString:@"\n"];
    ScanLhtScripts(logBuilder, &scriptHits);

    g_foundRvaCount = rvaHits;
    g_foundMetaCount = metaHits;
    g_foundScriptCount = scriptHits;
    g_rvaLogStr = [logBuilder copy];
    g_runtimeReportStr = [NSString stringWithFormat:@"%@ (#%d) • Base: 0x%lx | Hit: %d | Nút: %lu",
                          g_baseNameStr,
                          g_baseImageIndex,
                          (unsigned long)g_base,
                          g_foundRvaCount + g_foundMetaCount + g_foundScriptCount,
                          (unsigned long)DynamicTargetList().count];
}

// ============================================================================
// 6. THÔNG TIN THIẾT BỊ, BUNDLE & PHIÊN BẢN GAME
// ============================================================================
__attribute__((unused))
static NSString *CurrentDeviceModel(void) {
    struct utsname systemInfo;
    uname(&systemInfo);
    NSString *machine = [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS";
    NSString *osVer = [[UIDevice currentDevice] systemVersion] ?: @"";
    return [NSString stringWithFormat:@"%@ (iOS %@)", machine, osVer];
}

__attribute__((unused))
static NSString *CurrentBundleInfo(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown.bundle";
    NSString *appName = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"Game Mod");
    return [NSString stringWithFormat:@"%@\n%@", appName, bundleId];
}

__attribute__((unused))
static NSString *CurrentGameVersion(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *ver = info[@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *build = info[@"CFBundleVersion"] ?: @"1";
    return [NSString stringWithFormat:@"v%@ (Build %@)", ver, build];
}

__attribute__((unused))
static NSString *CurrentGameTitle(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *title = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"GAME MOD");
    return [title uppercaseString];
}

__attribute__((unused))
static UIImage *HomeTabPngIcon(void) {
    NSString *path = [[NSBundle mainBundle] pathForResource:@"home_icon" ofType:@"png"];
    if (path && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
        UIImage *img = [UIImage imageWithContentsOfFile:path];
        if (img) return [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    }

    CGSize size = CGSizeMake(24, 24);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();

    UIBezierPath *roof = [UIBezierPath bezierPath];
    [roof moveToPoint:CGPointMake(12, 3)];
    [roof addLineToPoint:CGPointMake(22, 11.5)];
    [roof addLineToPoint:CGPointMake(2, 11.5)];
    [roof closePath];

    UIBezierPath *wall = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(5.5, 11.5, 13, 9.5) cornerRadius:1.5];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.68 green:0.38 blue:0.98 alpha:1.0].CGColor);
    [roof fill]; [wall fill];

    UIBezierPath *door = [UIBezierPath bezierPathWithRect:CGRectMake(10.2, 15.2, 3.6, 5.8)];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.06 green:0.04 blue:0.10 alpha:1.0].CGColor);
    [door fill];

    UIImage *pngImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [pngImg imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// ============================================================================
// 7. GIAO DIỆN MENU ADAPTIVE (MÀN HÌNH DỌC & MÀN HÌNH NGANG)
// ============================================================================
@interface UniversalModRootVC : UIViewController
@property (nonatomic, copy) void (^onLayoutUpdated)(CGSize newSize);
@end

@implementation UniversalModRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.onLayoutUpdated) {
        self.onLayoutUpdated(self.view.bounds.size);
    }
}
@end

@interface UniversalModPassthroughWin : UIWindow @end
@implementation UniversalModPassthroughWin
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}
@end

@interface UniversalModUI : NSObject
@property (nonatomic, strong) UniversalModPassthroughWin *overlayWin;
@property (nonatomic, strong) UIButton *floatingMenuBtn;
@property (nonatomic, strong) UIView *menuPanel;
@property (nonatomic, strong) UILabel *headerBrandLbl;
@property (nonatomic, strong) UILabel *headerGameTitleLbl;
@property (nonatomic, strong) UIButton *closePanelBtn;
@property (nonatomic, strong) UIButton *resetGuestBtn;
@property (nonatomic, strong) UIView *headerDivider;
@property (nonatomic, strong) UIView *navContainer;
@property (nonatomic, strong) UIButton *homeTabBtn;
@property (nonatomic, strong) UIButton *scanTabBtn;
@property (nonatomic, strong) UIView *homeInfoView;
@property (nonatomic, strong) UILabel *homeSectionLbl;
@property (nonatomic, strong) UILabel *homeDetailsLbl;
@property (nonatomic, strong) UIView *scanControlsView;
@property (nonatomic, strong) UIView *scanLogView;
@property (nonatomic, strong) UIButton *filterModeBtn;
@property (nonatomic, strong) UIButton *runScanBtn;
@property (nonatomic, strong) UILabel *spawnedSectionLbl;
@property (nonatomic, strong) UIScrollView *spawnedButtonsScroll;
@property (nonatomic, strong) UIButton *exportLogBtn;
@property (nonatomic, strong) UILabel *logSectionLbl;
@property (nonatomic, strong) UITextView *rvaLogView;
@property (nonatomic, assign) BOOL isScanTabActive;
+ (instancetype)shared;
- (void)setup;
- (void)relayoutForCurrentScreen;
@end

@implementation UniversalModUI

+ (instancetype)shared {
    static UniversalModUI *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[UniversalModUI alloc] init]; });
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
    if (scene && scene.coordinateSpace.bounds.size.width > 0 && scene.coordinateSpace.bounds.size.height > 0) {
        return scene.coordinateSpace.bounds;
    }
    return [UIScreen mainScreen].bounds;
}

- (void)clampMenuButtonToBounds:(CGRect)bounds {
    if (!self.floatingMenuBtn) return;
    CGFloat btnW = self.floatingMenuBtn.frame.size.width;
    CGFloat btnH = self.floatingMenuBtn.frame.size.height;
    CGFloat minX = 10.0;
    CGFloat minY = 36.0;
    CGFloat maxX = MAX(minX, bounds.size.width - btnW - 10.0);
    CGFloat maxY = MAX(minY, bounds.size.height - btnH - 24.0);
    CGFloat x = MIN(MAX(minX, self.floatingMenuBtn.frame.origin.x), maxX);
    CGFloat y = MIN(MAX(minY, self.floatingMenuBtn.frame.origin.y), maxY);
    self.floatingMenuBtn.frame = CGRectMake(x, y, btnW, btnH);
}

- (void)relayoutForCurrentScreen {
    if (!self.overlayWin || !self.menuPanel) return;
    CGRect bounds = [self currentScreenBounds];
    self.overlayWin.frame = bounds;
    self.overlayWin.rootViewController.view.frame = bounds;
    [self clampMenuButtonToBounds:bounds];

    BOOL isPortrait = (bounds.size.height > bounds.size.width);
    CGFloat panelW = isPortrait
        ? MIN(430.0, bounds.size.width - 24.0)
        : MIN(580.0, bounds.size.width - 96.0);
    CGFloat panelH = isPortrait
        ? MIN(470.0, bounds.size.height - 130.0)
        : MIN(295.0, bounds.size.height - 24.0);

    CGFloat panelX = isPortrait
        ? (bounds.size.width - panelW) * 0.5
        : MIN(MAX(8.0, self.floatingMenuBtn.frame.origin.x + 60.0), MAX(8.0, bounds.size.width - panelW - 8.0));
    CGFloat panelY = isPortrait
        ? MIN(MAX(64.0, (bounds.size.height - panelH) * 0.5), MAX(64.0, bounds.size.height - panelH - 20.0))
        : MIN(MAX(12.0, (bounds.size.height - panelH) * 0.5), MAX(12.0, bounds.size.height - panelH - 12.0));

    self.menuPanel.frame = CGRectMake(panelX, panelY, panelW, panelH);

    self.headerBrandLbl.frame = CGRectMake(12, 8, 95, 22);
    self.closePanelBtn.frame = CGRectMake(panelW - 34, 8, 24, 22);
    self.resetGuestBtn.frame = CGRectMake(panelW - 120, 8, 80, 22);
    CGFloat centerX = 108.0;
    CGFloat centerW = MAX(60.0, panelW - centerX - 126.0);
    self.headerGameTitleLbl.frame = CGRectMake(centerX, 8, centerW, 22);
    self.headerDivider.frame = CGRectMake(10, 34, panelW - 20, 1);

    CGFloat bodyY = 42.0;
    CGFloat bodyH = panelH - bodyY - 10.0;

    if (isPortrait) {
        CGFloat topTabH = 40.0;
        self.navContainer.frame = CGRectMake(10, bodyY, panelW - 20, topTabH);
        CGFloat tabBtnW = (self.navContainer.frame.size.width - 21.0) * 0.5;
        self.homeTabBtn.frame = CGRectMake(7, 4, tabBtnW, 32);
        self.scanTabBtn.frame = CGRectMake(14 + tabBtnW, 4, tabBtnW, 32);

        CGFloat contentY = bodyY + topTabH + 8.0;
        CGFloat contentH = MAX(120.0, panelH - contentY - 10.0);
        CGFloat contentW = panelW - 20.0;

        self.homeInfoView.frame = CGRectMake(10, contentY, contentW, contentH);
        self.homeSectionLbl.frame = CGRectMake(10, 8, contentW - 20, 18);
        self.homeDetailsLbl.frame = CGRectMake(10, 30, contentW - 20, contentH - 38);

        CGFloat gap = 8.0;
        CGFloat topControlsH = (contentH - gap) * 0.48;
        CGFloat bottomLogH = contentH - gap - topControlsH;

        self.scanControlsView.frame = CGRectMake(10, contentY, contentW, topControlsH);
        self.scanLogView.frame = CGRectMake(10, contentY + topControlsH + gap, contentW, bottomLogH);

        CGFloat halfBtnW = (contentW - 16.0) * 0.5;
        self.filterModeBtn.frame = CGRectMake(6, 6, halfBtnW, 24);
        self.runScanBtn.frame = CGRectMake(10 + halfBtnW, 6, halfBtnW, 24);
        self.spawnedSectionLbl.frame = CGRectMake(8, 34, contentW - 16, 14);
        self.spawnedButtonsScroll.frame = CGRectMake(6, 50, contentW - 12, MAX(36.0, topControlsH - 80.0));
        self.exportLogBtn.frame = CGRectMake(6, topControlsH - 26, contentW - 12, 22);

        self.logSectionLbl.frame = CGRectMake(8, 6, contentW - 16, 16);
        self.rvaLogView.frame = CGRectMake(6, 24, contentW - 12, MAX(40.0, bottomLogH - 28.0));
    } else {
        CGFloat leftW = 74.0;
        self.navContainer.frame = CGRectMake(10, bodyY, leftW, bodyH);
        self.homeTabBtn.frame = CGRectMake(7, 10, leftW - 14, 42);
        self.scanTabBtn.frame = CGRectMake(7, 62, leftW - 14, 42);

        CGFloat contentX = 10 + leftW + 8.0;
        CGFloat contentW = panelW - contentX - 10.0;

        self.homeInfoView.frame = CGRectMake(contentX, bodyY, contentW, bodyH);
        self.homeSectionLbl.frame = CGRectMake(10, 8, contentW - 20, 18);
        self.homeDetailsLbl.frame = CGRectMake(10, 30, contentW - 20, bodyH - 38);

        CGFloat halfGap = 8.0;
        CGFloat modColW = (contentW - halfGap) * 0.43;
        CGFloat logColW = contentW - halfGap - modColW;

        self.scanControlsView.frame = CGRectMake(contentX, bodyY, modColW, bodyH);
        self.scanLogView.frame = CGRectMake(contentX + modColW + halfGap, bodyY, logColW, bodyH);

        self.filterModeBtn.frame = CGRectMake(6, 6, (modColW - 16) * 0.50, 24);
        CGFloat scanX = 10 + (modColW - 16) * 0.50;
        self.runScanBtn.frame = CGRectMake(scanX, 6, modColW - scanX - 6, 24);
        self.spawnedSectionLbl.frame = CGRectMake(8, 34, modColW - 16, 14);
        self.spawnedButtonsScroll.frame = CGRectMake(6, 50, modColW - 12, MAX(40.0, bodyH - 84.0));
        self.exportLogBtn.frame = CGRectMake(6, bodyH - 28, modColW - 12, 22);

        self.logSectionLbl.frame = CGRectMake(8, 6, logColW - 16, 16);
        self.rvaLogView.frame = CGRectMake(6, 24, logColW - 12, MAX(40.0, bodyH - 30.0));
    }

    [self rebuildSpawnedFeatureButtons];
}

- (void)setup {
    if (self.overlayWin) {
        [self relayoutForCurrentScreen];
        self.overlayWin.hidden = NO;
        return;
    }

    CGRect bounds = [self currentScreenBounds];
    UIWindowScene *scene = [self activeWindowScene];
    if (scene) {
        self.overlayWin = [[UniversalModPassthroughWin alloc] initWithWindowScene:scene];
        self.overlayWin.frame = bounds;
    } else {
        self.overlayWin = [[UniversalModPassthroughWin alloc] initWithFrame:bounds];
    }

    self.overlayWin.windowLevel = UIWindowLevelAlert + 25;
    self.overlayWin.backgroundColor = [UIColor clearColor];

    UniversalModRootVC *rootVC = [[UniversalModRootVC alloc] init];
    rootVC.view.frame = bounds;
    rootVC.view.backgroundColor = [UIColor clearColor];
    __weak typeof(self) weakSelf = self;
    rootVC.onLayoutUpdated = ^(CGSize newSize) {
        [weakSelf relayoutForCurrentScreen];
    };
    self.overlayWin.rootViewController = rootVC;

    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    UIColor *blackPanelBg = [UIColor colorWithRed:0.05 green:0.04 blue:0.08 alpha:0.96];
    UIColor *blackCardBg  = [UIColor colorWithRed:0.10 green:0.07 blue:0.16 alpha:0.78];

    self.floatingMenuBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.floatingMenuBtn.frame = CGRectMake(20, 68, 50, 50);
    self.floatingMenuBtn.backgroundColor = [UIColor colorWithRed:0.04 green:0.04 blue:0.05 alpha:0.96];
    self.floatingMenuBtn.layer.cornerRadius = 25.0;
    self.floatingMenuBtn.layer.borderWidth = 2.0;
    self.floatingMenuBtn.layer.borderColor = purpleAccent.CGColor;
    [self.floatingMenuBtn setTitle:@"M" forState:UIControlStateNormal];
    [self.floatingMenuBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.floatingMenuBtn.titleLabel.font = [UIFont boldSystemFontOfSize:21];
    [self.floatingMenuBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanMenu:)];
    [self.floatingMenuBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.floatingMenuBtn];

    self.menuPanel = [[UIView alloc] initWithFrame:CGRectZero];
    self.menuPanel.backgroundColor = blackPanelBg;
    self.menuPanel.layer.cornerRadius = 12.0;
    self.menuPanel.layer.borderWidth = 1.4;
    self.menuPanel.layer.borderColor = purpleAccent.CGColor;
    self.menuPanel.hidden = YES;
    [rootVC.view addSubview:self.menuPanel];

    self.headerBrandLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.headerBrandLbl.text = @"UniMod";
    self.headerBrandLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    self.headerBrandLbl.font = [UIFont boldSystemFontOfSize:14];
    [self.menuPanel addSubview:self.headerBrandLbl];

    self.headerGameTitleLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.headerGameTitleLbl.text = CurrentGameTitle();
    self.headerGameTitleLbl.textColor = [UIColor whiteColor];
    self.headerGameTitleLbl.font = [UIFont boldSystemFontOfSize:12.5];
    self.headerGameTitleLbl.textAlignment = NSTextAlignmentCenter;
    self.headerGameTitleLbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.menuPanel addSubview:self.headerGameTitleLbl];

    self.closePanelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.closePanelBtn.backgroundColor = [UIColor colorWithRed:0.22 green:0.08 blue:0.34 alpha:0.95];
    self.closePanelBtn.layer.cornerRadius = 6.0;
    self.closePanelBtn.layer.borderWidth = 1.0;
    self.closePanelBtn.layer.borderColor = purpleAccent.CGColor;
    [self.closePanelBtn setTitle:@"X" forState:UIControlStateNormal];
    [self.closePanelBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.closePanelBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [self.closePanelBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.menuPanel addSubview:self.closePanelBtn];

    self.resetGuestBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.resetGuestBtn.backgroundColor = purpleDeep;
    self.resetGuestBtn.layer.cornerRadius = 6.0;
    self.resetGuestBtn.layer.borderWidth = 1.0;
    self.resetGuestBtn.layer.borderColor = purpleAccent.CGColor;
    [self.resetGuestBtn setTitle:@"Reset Khách" forState:UIControlStateNormal];
    [self.resetGuestBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.resetGuestBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.resetGuestBtn addTarget:self action:@selector(handleResetGuest) forControlEvents:UIControlEventTouchUpInside];
    [self.menuPanel addSubview:self.resetGuestBtn];

    self.headerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerDivider.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.55];
    [self.menuPanel addSubview:self.headerDivider];

    self.navContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.navContainer.backgroundColor = blackCardBg;
    self.navContainer.layer.cornerRadius = 8.0;
    [self.menuPanel addSubview:self.navContainer];

    self.homeTabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeTabBtn.backgroundColor = purpleDeep;
    self.homeTabBtn.layer.cornerRadius = 8.0;
    self.homeTabBtn.layer.borderWidth = 1.0;
    self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    [self.homeTabBtn setImage:HomeTabPngIcon() forState:UIControlStateNormal];
    [self.homeTabBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [self.navContainer addSubview:self.homeTabBtn];

    self.scanTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.scanTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.scanTabBtn.layer.cornerRadius = 8.0;
    [self.scanTabBtn setTitle:@"GAME SCAN" forState:UIControlStateNormal];
    [self.scanTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.scanTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.scanTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [self.navContainer addSubview:self.scanTabBtn];

    self.homeInfoView = [[UIView alloc] initWithFrame:CGRectZero];
    self.homeInfoView.backgroundColor = blackCardBg;
    self.homeInfoView.layer.cornerRadius = 8.0;
    [self.menuPanel addSubview:self.homeInfoView];

    self.homeSectionLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeSectionLbl.text = @"THÔNG TIN BUNDLE • THIẾT BỊ • TRẠNG THÁI QUÉT";
    self.homeSectionLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    self.homeSectionLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.homeInfoView addSubview:self.homeSectionLbl];

    self.homeDetailsLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.homeDetailsLbl.numberOfLines = 0;
    self.homeDetailsLbl.textColor = [UIColor colorWithWhite:0.93 alpha:1.0];
    self.homeDetailsLbl.font = [UIFont systemFontOfSize:11];
    self.homeDetailsLbl.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@", CurrentBundleInfo(), CurrentDeviceModel(), CurrentGameVersion(), g_runtimeReportStr];
    [self.homeInfoView addSubview:self.homeDetailsLbl];

    self.scanControlsView = [[UIView alloc] initWithFrame:CGRectZero];
    self.scanControlsView.backgroundColor = blackCardBg;
    self.scanControlsView.layer.cornerRadius = 8.0;
    self.scanControlsView.hidden = YES;
    [self.menuPanel addSubview:self.scanControlsView];

    self.scanLogView = [[UIView alloc] initWithFrame:CGRectZero];
    self.scanLogView.backgroundColor = blackCardBg;
    self.scanLogView.layer.cornerRadius = 8.0;
    self.scanLogView.hidden = YES;
    [self.menuPanel addSubview:self.scanLogView];

    self.filterModeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.filterModeBtn.backgroundColor = [UIColor colorWithRed:0.18 green:0.12 blue:0.28 alpha:0.95];
    self.filterModeBtn.layer.cornerRadius = 6.0;
    self.filterModeBtn.layer.borderWidth = 1.0;
    self.filterModeBtn.layer.borderColor = purpleAccent.CGColor;
    [self.filterModeBtn setTitle:@"Lọc: All" forState:UIControlStateNormal];
    [self.filterModeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.filterModeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.filterModeBtn addTarget:self action:@selector(cycleLhtFilter) forControlEvents:UIControlEventTouchUpInside];
    [self.scanControlsView addSubview:self.filterModeBtn];

    self.runScanBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.runScanBtn.backgroundColor = purpleDeep;
    self.runScanBtn.layer.cornerRadius = 6.0;
    self.runScanBtn.layer.borderWidth = 1.0;
    self.runScanBtn.layer.borderColor = purpleAccent.CGColor;
    [self.runScanBtn setTitle:@"Quét & Hook" forState:UIControlStateNormal];
    [self.runScanBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.runScanBtn.titleLabel.font = [UIFont boldSystemFontOfSize:9.5];
    [self.runScanBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.scanControlsView addSubview:self.runScanBtn];

    self.spawnedSectionLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.spawnedSectionLbl.text = @"NÚT CHỨC NĂNG TỰ TẠO";
    self.spawnedSectionLbl.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0];
    self.spawnedSectionLbl.font = [UIFont boldSystemFontOfSize:9.5];
    [self.scanControlsView addSubview:self.spawnedSectionLbl];

    self.spawnedButtonsScroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    self.spawnedButtonsScroll.showsVerticalScrollIndicator = YES;
    [self.scanControlsView addSubview:self.spawnedButtonsScroll];

    self.exportLogBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.exportLogBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.exportLogBtn.layer.cornerRadius = 6.0;
    [self.exportLogBtn setTitle:@"Copy RVA Log" forState:UIControlStateNormal];
    [self.exportLogBtn setTitleColor:[UIColor colorWithRed:0.82 green:0.65 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
    self.exportLogBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.exportLogBtn addTarget:self action:@selector(copyLogToClipboard) forControlEvents:UIControlEventTouchUpInside];
    [self.scanControlsView addSubview:self.exportLogBtn];

    self.logSectionLbl = [[UILabel alloc] initWithFrame:CGRectZero];
    self.logSectionLbl.text = @"RUNTIME RVA & LOG";
    self.logSectionLbl.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0];
    self.logSectionLbl.font = [UIFont boldSystemFontOfSize:10.5];
    [self.scanLogView addSubview:self.logSectionLbl];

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

- (void)rebuildSpawnedFeatureButtons {
    if (!self.spawnedButtonsScroll) return;
    for (UIView *sub in [self.spawnedButtonsScroll.subviews copy]) {
        [sub removeFromSuperview];
    }

    NSArray<DiscoveredTargetItem *> *items = DynamicTargetList();
    CGFloat rowH = 26.0;
    CGFloat gap = 4.0;
    CGFloat w = MAX(60.0, self.spawnedButtonsScroll.bounds.size.width - 4.0);

    if (items.count == 0) {
        UILabel *emptyLbl = [[UILabel alloc] initWithFrame:CGRectMake(4, 4, w - 8, 36)];
        emptyLbl.numberOfLines = 2;
        emptyLbl.text = @"Chưa có nút tự tạo. Bấm [Quét & Hook] để quét.";
        emptyLbl.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
        emptyLbl.font = [UIFont systemFontOfSize:9.5];
        [self.spawnedButtonsScroll addSubview:emptyLbl];
        self.spawnedButtonsScroll.contentSize = CGSizeMake(w, 44);
        return;
    }

    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    for (NSInteger i = 0; i < (NSInteger)items.count; i++) {
        DiscoveredTargetItem *target = items[i];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.frame = CGRectMake(2, i * (rowH + gap), w - 4, rowH);
        btn.tag = 500 + i;
        btn.layer.cornerRadius = 6.0;
        btn.layer.borderWidth = 1.0;
        btn.layer.borderColor = purpleAccent.CGColor;
        btn.backgroundColor = target.featureEnabled
            ? [UIColor colorWithRed:0.38 green:0.16 blue:0.72 alpha:0.95]
            : [UIColor colorWithRed:0.15 green:0.11 blue:0.24 alpha:0.92];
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
    NSInteger idx = sender.tag - 500;
    NSArray<DiscoveredTargetItem *> *items = DynamicTargetList();
    if (idx < 0 || idx >= (NSInteger)items.count) return;

    DiscoveredTargetItem *target = items[idx];
    target.featureEnabled = !target.featureEnabled;
    if (target.featureEnabled && target.runtimeAddr != 0) {
        TryAutoHookTarget(target);
    }

    [self rebuildSpawnedFeatureButtons];
    self.rvaLogView.text = [NSString stringWithFormat:@"[NÚT CHỨC NĂNG: %@ -> %@]\nRVA: 0x%llx | %@\n\n%@",
                            target.title,
                            target.featureEnabled ? @"BẬT" : @"TẮT",
                            (unsigned long long)target.rva,
                            target.rawName,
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
    self.isScanTabActive = NO;
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoView.hidden = NO;
    self.scanControlsView.hidden = YES;
    self.scanLogView.hidden = YES;
    self.homeTabBtn.backgroundColor = purpleDeep;
    self.homeTabBtn.layer.borderWidth = 1.0;
    self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.scanTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.scanTabBtn.layer.borderWidth = 0.0;
    self.homeDetailsLbl.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@", CurrentBundleInfo(), CurrentDeviceModel(), CurrentGameVersion(), g_runtimeReportStr];
}

- (void)showModTab {
    self.isScanTabActive = YES;
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoView.hidden = YES;
    self.scanControlsView.hidden = NO;
    self.scanLogView.hidden = NO;
    self.scanTabBtn.backgroundColor = purpleDeep;
    self.scanTabBtn.layer.borderWidth = 1.0;
    self.scanTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.homeTabBtn.layer.borderWidth = 0.0;
    [self relayoutForCurrentScreen];
    self.rvaLogView.text = g_rvaLogStr;
}

- (void)cycleLhtFilter {
    g_uniFilter = (UniFilterMode)((g_uniFilter + 1) % 5);
    NSString *title = @"Lọc: All";
    if (g_uniFilter == UniFilterFPS) title = @"Lọc: FPS";
    else if (g_uniFilter == UniFilterRPGMMO) title = @"Lọc: RPG/MMO";
    else if (g_uniFilter == UniFilterCombatSkill) title = @"Lọc: Skill/Dmg";
    else if (g_uniFilter == UniFilterStatMove) title = @"Lọc: HP/Pos";
    [self.filterModeBtn setTitle:title forState:UIControlStateNormal];
    [self triggerAutoFind];
}

- (void)triggerAutoFind {
    self.rvaLogView.text = @"Đang quét module game, FPS/RPG-MMO, Obj-C/RVA & tài nguyên...";
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        RunLhtAutoDiscovery();
        dispatch_async(dispatch_get_main_queue(), ^{
            [self rebuildSpawnedFeatureButtons];
            self.rvaLogView.text = g_rvaLogStr;
        });
    });
}

- (void)handleResetGuest {
    self.rvaLogView.text = @"Đang dọn dữ liệu khách cục bộ & cập nhật trạng thái...";
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSString *msg = ResetGuestAccountData();
        RunLhtAutoDiscovery();
        NSString *out = [NSString stringWithFormat:@"[RESET KHÁCH]\n%@\n\n%@", msg, g_rvaLogStr];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self rebuildSpawnedFeatureButtons];
            self.rvaLogView.text = out;
        });
    });
}

- (void)copyLogToClipboard {
    [UIPasteboard generalPasteboard].string = g_rvaLogStr ?: @"";
    self.rvaLogView.text = [NSString stringWithFormat:@"[ĐÃ COPY LOG]\n\n%@", g_rvaLogStr];
}

@end

// ============================================================================
// 8. KHỞI TẠO ĐA SCENE / ĐA HƯỚNG MÀN HÌNH
// ============================================================================
%ctor {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[UniversalModUI shared] setup];
            });
        });

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[UniversalModUI shared] setup];
            });
        }];
    }
}
