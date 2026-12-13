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
#import <sys/utsname.h>
#import <sys/sysctl.h>
#import <objc/runtime.h>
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
static inline void EmptyMod_MSHookFunctionFallback(void *symbol, void *replace, void **result) {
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
#define MSHookFunction(symbol, replace, result) EmptyMod_MSHookFunctionFallback((void *)(symbol), (void *)(replace), (void **)(result))
#ifdef __cplusplus
}
#endif
#endif

// ============================================================================
// 0. BYPASS & ÉP KIỂU CHUẨN CHO MSHookFunction
// ============================================================================
static const char *g_dylib_name = "KS.dylib"; // Đổi nếu tên file .dylib chèn vào IPA khác KS.dylib

static int (*orig_ptrace)(int, int, void *, int);
static int hook_ptrace(int req, int pid, void *addr, int data) {
    if (req == 31) return 0;
    return orig_ptrace ? orig_ptrace(req, pid, addr, data) : 0;
}

static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int ret = orig_sysctl ? orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen) : -1;
    if (name && namelen >= 2 && name[0] == 1 && name[1] == 14 && ret == 0 && oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        struct kinfo_proc *info = (struct kinfo_proc *)oldp;
        info->kp_proc.p_flag &= ~0x00000800;
    }
    return ret;
}

static BOOL HasTargetDylibLoaded(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strcasestr(name, g_dylib_name) != NULL) {
            return YES;
        }
    }
    return NO;
}

static uint32_t (*orig_dyld_image_count)(void);
static uint32_t hook_dyld_image_count(void) {
    uint32_t count = orig_dyld_image_count ? orig_dyld_image_count() : 0;
    if (HasTargetDylibLoaded() && count > 0) {
        return count - 1;
    }
    return count;
}

static const char *(*orig_dyld_get_image_name)(uint32_t);
static const char *hook_dyld_get_image_name(uint32_t image_index) {
    const char *name = orig_dyld_get_image_name ? orig_dyld_get_image_name(image_index) : NULL;
    if (name && strcasestr(name, g_dylib_name) != NULL) {
        return "/usr/lib/system/libsystem_kernel.dylib";
    }
    return name;
}

static NSArray *(*orig_windows)(id, SEL);
static NSArray *hook_windows(id self, SEL _cmd) {
    NSArray *wins = orig_windows ? orig_windows(self, _cmd) : @[];
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:wins.count];
    for (UIWindow *w in wins) {
        NSString *className = NSStringFromClass([w class]);
        if ([className containsString:@"EmptyModPassthroughWin"]) {
            continue;
        }
        [filtered addObject:w];
    }
    return filtered;
}

static void SafeHookSymbol(const char *symName, void *replacement, void **origOut) {
    if (!symName || !replacement) return;
    void *target = dlsym(RTLD_DEFAULT, symName);
    if (!target) return;
    MSHookFunction((void *)target, (void *)replacement, (void **)origOut);
}

static void InstallBypass(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        SafeHookSymbol("ptrace", (void *)hook_ptrace, (void **)&orig_ptrace);
        SafeHookSymbol("sysctl", (void *)hook_sysctl, (void **)&orig_sysctl);
        SafeHookSymbol("_dyld_image_count", (void *)hook_dyld_image_count, (void **)&orig_dyld_image_count);
        SafeHookSymbol("_dyld_get_image_name", (void *)hook_dyld_get_image_name, (void **)&orig_dyld_get_image_name);

        Class appClass = objc_getClass("UIApplication");
        if (appClass) {
            Method origMethod = class_getInstanceMethod(appClass, @selector(windows));
            if (origMethod) {
                IMP imp = method_getImplementation(origMethod);
                if (imp) {
                    MSHookFunction((void *)imp, (void *)hook_windows, (void **)&orig_windows);
                }
            }
        }
    });
}

// ============================================================================
// 1. CẤU HÌNH QUÉT RUNTIME FPS (CHỈ ĐỌC - KHÔNG PATCH __TEXT)
// ============================================================================
#define MAX_FPS_LOG_ENTRIES 160

typedef NS_ENUM(NSInteger, FpsFilterMode) {
    FpsFilterAll = 0,
    FpsFilterGunCombat,
    FpsFilterSurvivePos,
    FpsFilterEntities
};

static uintptr_t g_base = 0;
static uint64_t g_textSize = 0;
static int32_t g_baseImageIndex = -1;
static NSString *g_baseNameStr = @"Chưa quét base";

static BOOL g_scanSymtab   = YES;
static BOOL g_scanMetadata = YES;
static BOOL g_scanScripts  = YES;
static FpsFilterMode g_fpsFilter = FpsFilterAll;

static int g_foundRvaCount = 0;
static int g_foundMetaCount = 0;
static int g_foundScriptCount = 0;
static NSString *g_runtimeReportStr = @"Sẵn sàng quét RVA & Tên chức năng FPS";
static NSString *g_rvaLogStr = @"Bấm [Quét FPS] hoặc [Auto-Scan] để liệt kê RVA và tên hàm/class FPS...";

// ============================================================================
// 2. RESET DỮ LIỆU TÀI KHOẢN KHÁCH CỤC BỘ (AUTO-UPDATE TRẠNG THÁI)
// ============================================================================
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
                [lower containsString:@"user"]) {
                NSString *fullPath = [dir stringByAppendingPathComponent:entry];
                if ([fm removeItemAtPath:fullPath error:nil]) {
                    clearedItems++;
                }
            }
        }
    }

    return [NSString stringWithFormat:@"Đã dọn %ld mục dữ liệu khách cục bộ. Nên khởi động lại game để đăng nhập khách mới.", (long)clearedItems];
}

// ============================================================================
// 3. BỘ LỌC TÊN HÀM / CLASS FPS & LOẠI BỎ SYMBOL NHIỄU
// ============================================================================
static BOOL IsNoisySystemSymbol(const char *s) {
    if (!s || s[0] == '\0') return YES;
    if (strncmp(s, "__ZTI", 5) == 0 || strncmp(s, "__ZTS", 5) == 0 || strncmp(s, "__ZTV", 5) == 0 ||
        strncmp(s, "___ZTI", 6) == 0 || strncmp(s, "___ZTS", 6) == 0 || strncmp(s, "___ZTV", 6) == 0) return YES;
    if (strcasestr(s, "webrtc") != NULL || strcasestr(s, "std::__1") != NULL ||
        strcasestr(s, "char_traits") != NULL || strcasestr(s, "intelligibility") != NULL ||
        strcasestr(s, "BlockCache") != NULL || strcasestr(s, "PushResampler") != NULL) return YES;
    return NO;
}

static BOOL MatchesFpsFeature(const char *str) {
    if (!str || str[0] == '\0') return NO;
    if (IsNoisySystemSymbol(str)) return NO;

    size_t len = strlen(str);
    if (len < 3 || len > 140) return NO;

    if (g_fpsFilter == FpsFilterGunCombat) {
        return (strcasestr(str, "shoot") || strcasestr(str, "fire") || strcasestr(str, "bullet") ||
                strcasestr(str, "ammo") || strcasestr(str, "reload") || strcasestr(str, "recoil") ||
                strcasestr(str, "spread") || strcasestr(str, "damage") || strcasestr(str, "dmg") ||
                strcasestr(str, "hit") || strcasestr(str, "kill") || strcasestr(str, "attack"));
    } else if (g_fpsFilter == FpsFilterSurvivePos) {
        return (strcasestr(str, "health") || strcasestr(str, "hp") || strcasestr(str, "armor") ||
                strcasestr(str, "shield") || strcasestr(str, "aim") || strcasestr(str, "fov") ||
                strcasestr(str, "move") || strcasestr(str, "speed") || strcasestr(str, "position") ||
                strcasestr(str, "pos") || strcasestr(str, "jump") || strcasestr(str, "crouch"));
    } else if (g_fpsFilter == FpsFilterEntities) {
        return (strcasestr(str, "player") || strcasestr(str, "enemy") || strcasestr(str, "bot") ||
                strcasestr(str, "weapon") || strcasestr(str, "gun") || strcasestr(str, "rifle") ||
                strcasestr(str, "character") || strcasestr(str, "controller") || strcasestr(str, "manager"));
    }

    return (strcasestr(str, "shoot") || strcasestr(str, "fire") || strcasestr(str, "bullet") ||
            strcasestr(str, "ammo") || strcasestr(str, "reload") || strcasestr(str, "recoil") ||
            strcasestr(str, "aim") || strcasestr(str, "fov") || strcasestr(str, "health") ||
            strcasestr(str, "armor") || strcasestr(str, "shield") || strcasestr(str, "damage") ||
            strcasestr(str, "hit") || strcasestr(str, "weapon") || strcasestr(str, "gun") ||
            strcasestr(str, "player") || strcasestr(str, "enemy") || strcasestr(str, "bot") ||
            strcasestr(str, "move") || strcasestr(str, "speed"));
}

static NSString *ShortModuleNameFromPath(const char *path, NSString *fallback) {
    if (!path) return fallback;
    const char *slash = strrchr(path, '/');
    const char *base = slash ? (slash + 1) : path;
    NSString *s = [NSString stringWithUTF8String:base];
    return (s.length > 0) ? s : fallback;
}

static uintptr_t ComputeEffectiveBase(uint32_t imageIndex) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(imageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide(imageIndex);
    if (!header) return 0;

    uint64_t textVmAddr = 0;
    const uint8_t *cmdPtr = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__TEXT", 6) == 0) {
                textVmAddr = seg->vmaddr;
                g_textSize = seg->vmsize;
                break;
            }
        }
        cmdPtr += lc->cmdsize;
    }

    if (textVmAddr != 0) return (uintptr_t)((intptr_t)textVmAddr + slide);
    return (uintptr_t)header;
}

static uintptr_t DetectGameBase(void) {
    uint32_t count = _dyld_image_count();
    int32_t chosenIdx = 0;

    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (strstr(name, "UnityFramework") || strcasestr(name, "conch")) {
            chosenIdx = (int32_t)i;
            break;
        }
    }

    const char *chosenName = _dyld_get_image_name((uint32_t)chosenIdx);
    g_baseNameStr = ShortModuleNameFromPath(chosenName, @"Game");
    g_baseImageIndex = chosenIdx;
    return ComputeEffectiveBase((uint32_t)chosenIdx);
}

// ============================================================================
// 4. QUÉT RVA + TÊN HÀM/CLASS FPS & SCRIPTS
// ============================================================================
static void ScanFpsSymtabRVA(NSMutableString *logOut, int *outRvaHits) {
    if (g_baseImageIndex < 0) return;

    const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header((uint32_t)g_baseImageIndex);
    intptr_t slide = _dyld_get_image_vmaddr_slide((uint32_t)g_baseImageIndex);
    if (!mh) return;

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

    if (!symtab || !linkedit || !textSeg) {
        [logOut appendString:@"[RVA/SYM] Không có bảng symbol công khai (đã strip).\n"];
        return;
    }

    uintptr_t linkeditBase = (uintptr_t)linkedit->vmaddr + (uintptr_t)slide - (uintptr_t)linkedit->fileoff;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
    const char *strtab = (const char *)(linkeditBase + symtab->stroff);

    int hits = 0;
    [logOut appendString:@"[RVA & TÊN HÀM FPS]\n"];
    for (uint32_t s = 0; s < symtab->nsyms && hits < (MAX_FPS_LOG_ENTRIES / 2); s++) {
        uint32_t strx = syms[s].n_un.n_strx;
        if (strx == 0 || strx >= symtab->strsize) continue;
        if ((syms[s].n_type & N_TYPE) != N_SECT || syms[s].n_value == 0) continue;

        const char *rawName = strtab + strx;
        if (MatchesFpsFeature(rawName)) {
            uint64_t rva = (syms[s].n_value >= textSeg->vmaddr) ? (syms[s].n_value - textSeg->vmaddr) : 0;
            if (rva > 0) {
                [logOut appendFormat:@"• [RVA: 0x%llx] %s\n", (unsigned long long)rva, rawName];
                hits++;
            }
        }
    }

    if (hits == 0) [logOut appendString:@"  (Không có symbol hàm FPS khớp bộ lọc hiện tại)\n"];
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
} FpsMetadataPrefix;

static void ScanFpsMetadataNames(NSMutableString *logOut, int *outMetaHits) {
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
        [logOut appendString:@"[METADATA] Không có global-metadata.dat (dùng RVA/JS/Dump).\n"];
        return;
    }

    NSData *metaData = [NSData dataWithContentsOfFile:metaPath options:NSDataReadingMappedIfSafe error:nil];
    if (!metaData || metaData.length < sizeof(FpsMetadataPrefix)) {
        [logOut appendString:@"[METADATA] Không đọc được file metadata.\n"];
        return;
    }

    const uint8_t *bytes = (const uint8_t *)metaData.bytes;
    const FpsMetadataPrefix *hdr = (const FpsMetadataPrefix *)bytes;
    if (hdr->sanity != 0xFAB11BAF || (uint64_t)hdr->stringOffset + (uint64_t)hdr->stringSize > metaData.length) {
        [logOut appendString:@"[METADATA] Header metadata không chuẩn hoặc đã mã hóa.\n"];
        return;
    }

    [logOut appendFormat:@"[CLASS / TÊN CHỨC NĂNG FPS (v%d)]\n", hdr->version];
    const char *strTable = (const char *)(bytes + hdr->stringOffset);
    uint32_t cursor = 0;
    int hits = 0;

    while (cursor < hdr->stringSize && hits < (MAX_FPS_LOG_ENTRIES / 2)) {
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

        if (validId && MatchesFpsFeature(currStr)) {
            [logOut appendFormat:@"  + %s\n", currStr];
            hits++;
        }

        cursor += (uint32_t)slen + 1;
    }
    *outMetaHits = hits;
}

static void ScanFpsScripts(NSMutableString *logOut, int *outScriptHits) {
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    NSDirectoryEnumerator *enumerator = [[NSFileManager defaultManager] enumeratorAtPath:bundlePath];
    int hits = 0;

    [logOut appendString:@"[JS SCRIPTS]\n"];
    for (NSString *relPath in enumerator) {
        if ([[relPath pathExtension] isEqualToString:@"js"]) {
            NSString *fullPath = [bundlePath stringByAppendingPathComponent:relPath];
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:fullPath error:nil];
            unsigned long long fsize = [attrs fileSize];
            [logOut appendFormat:@"  * %@ (%.2f KB)\n", [relPath lastPathComponent], (double)fsize / 1024.0];
            hits++;
            if (hits >= 25) break;
        }
    }
    *outScriptHits = hits;
}

static void RunFpsAutoDiscovery(void) {
    if (g_base == 0) g_base = DetectGameBase();

    NSMutableString *logBuilder = [NSMutableString string];
    [logBuilder appendFormat:@"=== FPS RVA & FUNCTION SCANNER ===\nModule: %@ (#%d) | Base: 0x%lx\n\n",
     g_baseNameStr, g_baseImageIndex, (unsigned long)g_base];

    int rvaHits = 0;
    int metaHits = 0;
    int scriptHits = 0;

    if (g_scanSymtab) {
        ScanFpsSymtabRVA(logBuilder, &rvaHits);
        [logBuilder appendString:@"\n"];
    }
    if (g_scanMetadata) {
        ScanFpsMetadataNames(logBuilder, &metaHits);
        [logBuilder appendString:@"\n"];
    }
    if (g_scanScripts) ScanFpsScripts(logBuilder, &scriptHits);

    g_foundRvaCount = rvaHits;
    g_foundMetaCount = metaHits;
    g_foundScriptCount = scriptHits;
    g_rvaLogStr = [logBuilder copy];
    g_runtimeReportStr = [NSString stringWithFormat:@"Base: 0x%lx | RVA: %d | Tên: %d | JS: %d",
                          (unsigned long)g_base, g_foundRvaCount, g_foundMetaCount, g_foundScriptCount];
}

// ============================================================================
// 5. THÔNG TIN THIẾT BỊ, BUNDLE & PHIÊN BẢN GAME
// ============================================================================
static NSString *CurrentDeviceModel(void) {
    struct utsname systemInfo;
    uname(&systemInfo);
    NSString *machine = [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS";
    NSString *osVer = [[UIDevice currentDevice] systemVersion] ?: @"";
    return [NSString stringWithFormat:@"%@ (iOS %@)", machine, osVer];
}

static NSString *CurrentBundleInfo(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown.bundle";
    NSString *appName = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"FPS Game");
    return [NSString stringWithFormat:@"%@\n%@", appName, bundleId];
}

static NSString *CurrentGameVersion(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *ver = info[@"CFBundleShortVersionString"] ?: @"1.0";
    NSString *build = info[@"CFBundleVersion"] ?: @"1";
    return [NSString stringWithFormat:@"v%@ (Build %@)", ver, build];
}

static NSString *CurrentGameTitle(void) {
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    NSString *title = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"FPS SCANNER");
    return [title uppercaseString];
}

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
// 6. GIAO DIỆN EMPTY MOD
// ============================================================================
@interface EmptyModRootVC : UIViewController @end
@implementation EmptyModRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }
@end

@interface EmptyModPassthroughWin : UIWindow @end
@implementation EmptyModPassthroughWin
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}
@end

@interface EmptyModUI : NSObject
@property (nonatomic, strong) EmptyModPassthroughWin *win;
@property (nonatomic, strong) UIButton *menuBtn;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIButton *homeTabBtn;
@property (nonatomic, strong) UIButton *modTabBtn;
@property (nonatomic, strong) UIView *homeInfoColumn;
@property (nonatomic, strong) UIView *modControlsColumn;
@property (nonatomic, strong) UIView *modRvaLogColumn;
@property (nonatomic, strong) UILabel *homeStatusLabel;
@property (nonatomic, strong) UITextView *rvaLogTextView;
@property (nonatomic, strong) UIButton *filterBtn;
@property (nonatomic, strong) NSTimer *refreshTimer;
@property (nonatomic, assign) CGPoint panelOffsetFromIcon;
+ (instancetype)shared;
- (void)setup;
@end

@implementation EmptyModUI

+ (instancetype)shared {
    static EmptyModUI *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[EmptyModUI alloc] init]; });
    return instance;
}

- (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)scene;
    }
    return nil;
}

- (CGRect)landscapeScreenBounds {
    CGRect b = [UIScreen mainScreen].bounds;
    if (b.size.width < b.size.height) {
        CGFloat tmp = b.size.width; b.size.width = b.size.height; b.size.height = tmp;
    }
    return b;
}

- (void)syncPanelPositionWithIcon {
    if (!self.menuBtn || !self.panel) return;
    CGFloat x = self.menuBtn.frame.origin.x + self.panelOffsetFromIcon.x;
    CGFloat y = self.menuBtn.frame.origin.y + self.panelOffsetFromIcon.y;
    CGRect bounds = self.win ? self.win.bounds : [self landscapeScreenBounds];
    CGFloat maxX = MAX(8.0, bounds.size.width - self.panel.frame.size.width - 8.0);
    CGFloat maxY = MAX(8.0, bounds.size.height - self.panel.frame.size.height - 8.0);
    x = MIN(MAX(8.0, x), maxX); y = MIN(MAX(8.0, y), maxY);
    self.panel.frame = CGRectMake(x, y, self.panel.frame.size.width, self.panel.frame.size.height);
}

- (void)setup {
    if (self.win) return;
    CGRect bounds = [self landscapeScreenBounds];
    UIWindowScene *scene = [self activeWindowScene];
    if (scene) self.win = [[EmptyModPassthroughWin alloc] initWithWindowScene:scene];
    else self.win = [[EmptyModPassthroughWin alloc] initWithFrame:bounds];

    self.win.windowLevel = UIWindowLevelNormal + 50;
    self.win.backgroundColor = [UIColor clearColor];

    EmptyModRootVC *rootVC = [[EmptyModRootVC alloc] init];
    rootVC.view.frame = bounds;
    rootVC.view.backgroundColor = [UIColor clearColor];
    self.win.rootViewController = rootVC;

    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    UIColor *blackPanelBg = [UIColor colorWithRed:0.05 green:0.04 blue:0.08 alpha:0.96];
    UIColor *blackCardBg  = [UIColor colorWithRed:0.10 green:0.07 blue:0.16 alpha:0.75];

    self.menuBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.menuBtn.frame = CGRectMake(24, 68, 52, 52);
    self.menuBtn.backgroundColor = [UIColor colorWithRed:0.04 green:0.04 blue:0.05 alpha:0.96];
    self.menuBtn.layer.cornerRadius = 26.0;
    self.menuBtn.layer.borderWidth = 2.0;
    self.menuBtn.layer.borderColor = purpleAccent.CGColor;
    self.menuBtn.clipsToBounds = NO;
    [self.menuBtn setTitle:@"M" forState:UIControlStateNormal];
    [self.menuBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.menuBtn.titleLabel.font = [UIFont boldSystemFontOfSize:22];
    [self.menuBtn addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanMenu:)];
    [self.menuBtn addGestureRecognizer:pan];
    [rootVC.view addSubview:self.menuBtn];

    CGFloat panelW = MIN(580.0, bounds.size.width - 96.0);
    CGFloat panelH = MIN(295.0, bounds.size.height - 24.0);
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(84, 34, panelW, panelH)];
    self.panel.backgroundColor = blackPanelBg;
    self.panel.layer.cornerRadius = 12.0;
    self.panel.layer.borderWidth = 1.4;
    self.panel.layer.borderColor = purpleAccent.CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.panelOffsetFromIcon = CGPointMake(self.panel.frame.origin.x - self.menuBtn.frame.origin.x, self.panel.frame.origin.y - self.menuBtn.frame.origin.y);

    UILabel *leftTitleLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 110, 22)];
    leftTitleLbl.text = @"Empty Mod"; leftTitleLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0]; leftTitleLbl.font = [UIFont boldSystemFontOfSize:14];
    [self.panel addSubview:leftTitleLbl];

    UILabel *centerGameLbl = [[UILabel alloc] initWithFrame:CGRectMake((panelW - 220.0) / 2.0, 8, 220.0, 22)];
    centerGameLbl.text = CurrentGameTitle(); centerGameLbl.textColor = [UIColor whiteColor]; centerGameLbl.font = [UIFont boldSystemFontOfSize:13]; centerGameLbl.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:centerGameLbl];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(panelW - 34, 8, 24, 22);
    closeBtn.backgroundColor = [UIColor colorWithRed:0.22 green:0.08 blue:0.34 alpha:0.95];
    closeBtn.layer.cornerRadius = 6.0; closeBtn.layer.borderWidth = 1.0; closeBtn.layer.borderColor = purpleAccent.CGColor;
    [closeBtn setTitle:@"X" forState:UIControlStateNormal]; [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal]; closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:closeBtn];

    UIButton *rehookBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    rehookBtn.frame = CGRectMake(panelW - 118, 8, 78, 22);
    rehookBtn.backgroundColor = purpleDeep; rehookBtn.layer.cornerRadius = 6.0; rehookBtn.layer.borderWidth = 1.0; rehookBtn.layer.borderColor = purpleAccent.CGColor;
    [rehookBtn setTitle:@"Auto-Scan" forState:UIControlStateNormal]; [rehookBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal]; rehookBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [rehookBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:rehookBtn];

    UIView *dividerTop = [[UIView alloc] initWithFrame:CGRectMake(10, 34, panelW - 20, 1)];
    dividerTop.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.55];
    [self.panel addSubview:dividerTop];

    CGFloat bodyY = 42.0; CGFloat bodyH = panelH - bodyY - 10.0;
    CGFloat leftW = 74.0;
    UIView *leftCol = [[UIView alloc] initWithFrame:CGRectMake(10, bodyY, leftW, bodyH)];
    leftCol.backgroundColor = blackCardBg; leftCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:leftCol];

    self.homeTabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeTabBtn.frame = CGRectMake(7, 10, leftW - 14, 42);
    self.homeTabBtn.backgroundColor = purpleDeep; self.homeTabBtn.layer.cornerRadius = 8.0; self.homeTabBtn.layer.borderWidth = 1.0; self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    [self.homeTabBtn setImage:HomeTabPngIcon() forState:UIControlStateNormal];
    [self.homeTabBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.homeTabBtn];

    self.modTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modTabBtn.frame = CGRectMake(7, 62, leftW - 14, 42);
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9]; self.modTabBtn.layer.cornerRadius = 8.0;
    [self.modTabBtn setTitle:@"FPS SCAN" forState:UIControlStateNormal]; [self.modTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal]; self.modTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.modTabBtn];

    CGFloat contentX = 10 + leftW + 8.0; CGFloat contentW = panelW - contentX - 10.0;

    self.homeInfoColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, contentW, bodyH)];
    self.homeInfoColumn.backgroundColor = blackCardBg; self.homeInfoColumn.layer.cornerRadius = 8.0;
    [self.panel addSubview:self.homeInfoColumn];

    UILabel *infoTitle = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, contentW - 20, 18)];
    infoTitle.text = @"THÔNG TIN BUNDLE • THIẾT BỊ • TRẠNG THÁI QUÉT FPS"; infoTitle.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0]; infoTitle.font = [UIFont boldSystemFontOfSize:11];
    [self.homeInfoColumn addSubview:infoTitle];

    self.homeStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 30, contentW - 20, bodyH - 38)];
    self.homeStatusLabel.numberOfLines = 0; self.homeStatusLabel.textColor = [UIColor colorWithWhite:0.93 alpha:1.0]; self.homeStatusLabel.font = [UIFont systemFontOfSize:11];
    self.homeStatusLabel.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@", CurrentBundleInfo(), CurrentDeviceModel(), CurrentGameVersion(), g_runtimeReportStr];
    [self.homeInfoColumn addSubview:self.homeStatusLabel];

    CGFloat halfGap = 8.0; CGFloat modColW = (contentW - halfGap) * 0.40; CGFloat logColW = contentW - halfGap - modColW;

    self.modControlsColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, modColW, bodyH)];
    self.modControlsColumn.backgroundColor = blackCardBg; self.modControlsColumn.layer.cornerRadius = 8.0; self.modControlsColumn.hidden = YES;
    [self.panel addSubview:self.modControlsColumn];

    self.modRvaLogColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX + modColW + halfGap, bodyY, logColW, bodyH)];
    self.modRvaLogColumn.backgroundColor = blackCardBg; self.modRvaLogColumn.layer.cornerRadius = 8.0; self.modRvaLogColumn.hidden = YES;
    [self.panel addSubview:self.modRvaLogColumn];

    [self addScanToggleInColumn:self.modControlsColumn title:@"Quét RVA Sym" y:4 tag:301 isOn:g_scanSymtab accent:purpleAccent];
    [self addScanToggleInColumn:self.modControlsColumn title:@"Quét Tên Meta" y:32 tag:302 isOn:g_scanMetadata accent:purpleAccent];
    [self addScanToggleInColumn:self.modControlsColumn title:@"Quét JS Script" y:60 tag:303 isOn:g_scanScripts accent:purpleAccent];

    self.filterBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.filterBtn.frame = CGRectMake(8, 92, modColW - 16, 25);
    self.filterBtn.backgroundColor = [UIColor colorWithRed:0.18 green:0.12 blue:0.28 alpha:0.95]; self.filterBtn.layer.cornerRadius = 6.0; self.filterBtn.layer.borderWidth = 1.0; self.filterBtn.layer.borderColor = purpleAccent.CGColor;
    [self.filterBtn setTitle:@"Lọc: FPS All" forState:UIControlStateNormal]; [self.filterBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal]; self.filterBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [self.filterBtn addTarget:self action:@selector(cycleFpsFilter) forControlEvents:UIControlEventTouchUpInside];
    [self.modControlsColumn addSubview:self.filterBtn];

    UIButton *scanNowBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    scanNowBtn.frame = CGRectMake(8, 122, modColW - 16, 26);
    scanNowBtn.backgroundColor = purpleDeep; scanNowBtn.layer.cornerRadius = 6.0; scanNowBtn.layer.borderWidth = 1.0; scanNowBtn.layer.borderColor = purpleAccent.CGColor;
    [scanNowBtn setTitle:@"Quét FPS" forState:UIControlStateNormal]; [scanNowBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal]; scanNowBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [scanNowBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.modControlsColumn addSubview:scanNowBtn];

    UIButton *resetGuestBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    resetGuestBtn.frame = CGRectMake(8, 153, modColW - 16, 26);
    resetGuestBtn.backgroundColor = [UIColor colorWithRed:0.28 green:0.11 blue:0.46 alpha:0.95]; resetGuestBtn.layer.cornerRadius = 6.0; resetGuestBtn.layer.borderWidth = 1.0; resetGuestBtn.layer.borderColor = purpleAccent.CGColor;
    [resetGuestBtn setTitle:@"Reset Khách" forState:UIControlStateNormal]; [resetGuestBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal]; resetGuestBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [resetGuestBtn addTarget:self action:@selector(handleResetGuest) forControlEvents:UIControlEventTouchUpInside];
    [self.modControlsColumn addSubview:resetGuestBtn];

    UIButton *copyLogBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    copyLogBtn.frame = CGRectMake(8, 184, modColW - 16, 24);
    copyLogBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9]; copyLogBtn.layer.cornerRadius = 6.0;
    [copyLogBtn setTitle:@"Copy RVA Log" forState:UIControlStateNormal]; [copyLogBtn setTitleColor:[UIColor colorWithRed:0.82 green:0.65 blue:1.0 alpha:1.0] forState:UIControlStateNormal]; copyLogBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.0];
    [copyLogBtn addTarget:self action:@selector(copyLogToClipboard) forControlEvents:UIControlEventTouchUpInside];
    [self.modControlsColumn addSubview:copyLogBtn];

    UILabel *logTitle = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, logColW - 16, 16)];
    logTitle.text = @"FPS RVA & TÊN CHỨC NĂNG LOG"; logTitle.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0]; logTitle.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modRvaLogColumn addSubview:logTitle];

    self.rvaLogTextView = [[UITextView alloc] initWithFrame:CGRectMake(6, 24, logColW - 12, bodyH - 30)];
    self.rvaLogTextView.backgroundColor = [UIColor clearColor]; self.rvaLogTextView.editable = NO; self.rvaLogTextView.selectable = YES; self.rvaLogTextView.showsVerticalScrollIndicator = YES;
    self.rvaLogTextView.textContainerInset = UIEdgeInsetsMake(2, 2, 2, 2); self.rvaLogTextView.textColor = [UIColor colorWithRed:0.88 green:0.82 blue:1.0 alpha:1.0]; self.rvaLogTextView.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.rvaLogTextView.text = g_rvaLogStr;
    [self.modRvaLogColumn addSubview:self.rvaLogTextView];

    self.win.hidden = NO;

    __weak typeof(self) weakSelf = self;
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.panel.hidden || strongSelf.homeInfoColumn.hidden) return;
        strongSelf.homeStatusLabel.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@", CurrentBundleInfo(), CurrentDeviceModel(), CurrentGameVersion(), g_runtimeReportStr];
    }];
}

- (void)addScanToggleInColumn:(UIView *)col title:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag isOn:(BOOL)isOn accent:(UIColor *)accent {
    CGFloat w = col.frame.size.width;
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(8, y, w - 54, 24)];
    lbl.text = title; lbl.textColor = [UIColor whiteColor]; lbl.font = [UIFont boldSystemFontOfSize:10.0];
    [col addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(w - 24, y + 12); sw.tag = tag; sw.on = isOn; sw.onTintColor = accent;
    sw.transform = CGAffineTransformMakeScale(0.62, 0.62);
    [sw addTarget:self action:@selector(onScanSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [col addSubview:sw];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) { [self syncPanelPositionWithIcon]; self.rvaLogTextView.text = g_rvaLogStr; }
}

- (void)closePanel { self.panel.hidden = YES; }

- (void)handlePanMenu:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.win];
    self.menuBtn.center = CGPointMake(self.menuBtn.center.x + delta.x, self.menuBtn.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:self.win];
    [self syncPanelPositionWithIcon];
}

- (void)showHomeTab {
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoColumn.hidden = NO; self.modControlsColumn.hidden = YES; self.modRvaLogColumn.hidden = YES;
    self.homeTabBtn.backgroundColor = purpleDeep; self.homeTabBtn.layer.borderWidth = 1.0; self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9]; self.modTabBtn.layer.borderWidth = 0.0;
    self.homeStatusLabel.text = [NSString stringWithFormat:@"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@", CurrentBundleInfo(), CurrentDeviceModel(), CurrentGameVersion(), g_runtimeReportStr];
}

- (void)showModTab {
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoColumn.hidden = YES; self.modControlsColumn.hidden = NO; self.modRvaLogColumn.hidden = NO;
    self.modTabBtn.backgroundColor = purpleDeep; self.modTabBtn.layer.borderWidth = 1.0; self.modTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9]; self.homeTabBtn.layer.borderWidth = 0.0;
    self.rvaLogTextView.text = g_rvaLogStr;
}

- (void)cycleFpsFilter {
    g_fpsFilter = (FpsFilterMode)((g_fpsFilter + 1) % 4);
    NSString *title = @"Lọc: FPS All";
    if (g_fpsFilter == FpsFilterGunCombat) title = @"Lọc: Bắn/Dame";
    else if (g_fpsFilter == FpsFilterSurvivePos) title = @"Lọc: HP/Aim/Pos";
    else if (g_fpsFilter == FpsFilterEntities) title = @"Lọc: Súng/Bot";
    [self.filterBtn setTitle:title forState:UIControlStateNormal];
    [self triggerAutoFind];
}

- (void)triggerAutoFind {
    self.rvaLogTextView.text = @"Đang quét RVA & tên chức năng FPS...";
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        RunFpsAutoDiscovery();
        dispatch_async(dispatch_get_main_queue(), ^{ self.rvaLogTextView.text = g_rvaLogStr; });
    });
}

- (void)handleResetGuest {
    self.rvaLogTextView.text = @"Đang reset dữ liệu khách & auto-update trạng thái quét...";
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSString *resetMsg = ResetGuestAccountData();
        RunFpsAutoDiscovery();
        NSString *combined = [NSString stringWithFormat:@"[RESET KHÁCH]\n%@\n\n%@", resetMsg, g_rvaLogStr];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.rvaLogTextView.text = combined;
        });
    });
}

- (void)copyLogToClipboard {
    [UIPasteboard generalPasteboard].string = g_rvaLogStr ?: @"";
    self.rvaLogTextView.text = [NSString stringWithFormat:@"[ĐÃ COPY RVA & TÊN CHỨC NĂNG FPS]\n\n%@", g_rvaLogStr];
}

- (void)onScanSwitchChanged:(UISwitch *)sender {
    switch (sender.tag) {
        case 301: g_scanSymtab = sender.isOn; break;
        case 302: g_scanMetadata = sender.isOn; break;
        case 303: g_scanScripts = sender.isOn; break;
        default: break;
    }
}

@end

// ============================================================================
// 7. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        InstallBypass();

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[EmptyModUI shared] setup];
            });
        }];
    }
}
