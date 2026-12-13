#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <sys/utsname.h>

// ============================================================================
// 1. CẤU HÌNH AN TOÀN RUNTIME SCANNER (KHÔNG PATCH MÃ TRÊN IOS SIDELOAD)
// ============================================================================
#define MAX_LOG_ENTRIES 120

typedef NS_ENUM(NSInteger, ScanFilterMode) {
    ScanFilterModeAll = 0,
    ScanFilterModeCombat,   // HP, Dame, Attack, Hurt, Dead
    ScanFilterModeSkill,    // Skill, CD, Cooldown, Mana, MP
    ScanFilterModeSpeed     // Speed, Move, TimeScale
};

static uintptr_t g_base = 0;
static uint64_t g_textSize = 0;
static int32_t g_baseImageIndex = -1;
static NSString *g_baseNameStr = @"Chưa quét base";

static BOOL g_scanMetadata  = YES;
static BOOL g_scanSymtab    = YES;
static BOOL g_scanScripts   = YES;
static ScanFilterMode g_filterMode = ScanFilterModeAll;

static int g_foundRvaCount = 0;
static int g_foundClassCount = 0;
static int g_foundScriptCount = 0;
static NSString *g_runtimeReportStr = @"Sẵn sàng quét Runtime & Auto-Update RVA";
static NSString *g_rvaLogStr = @"Nhấn [Quét Runtime] hoặc [Re-Hook] để tự động dò RVA, Class và Hàm...";

// ============================================================================
// 2. HÀM TIỆN ÍCH BỘ NHỚ & BỘ LỌC TỪ KHÓA CHỨC NĂNG
// ============================================================================
static BOOL MatchesFunctionFilter(const char *str) {
    if (!str || str[0] == '\0') return NO;
    
    // Luôn bỏ qua các chuỗi rác quá ngắn hoặc ký tự điều khiển
    size_t len = strlen(str);
    if (len < 4 || len > 120) return NO;

    if (g_filterMode == ScanFilterModeCombat) {
        return (strcasestr(str, "hp") != NULL ||
                strcasestr(str, "health") != NULL ||
                strcasestr(str, "damage") != NULL ||
                strcasestr(str, "dmg") != NULL ||
                strcasestr(str, "atk") != NULL ||
                strcasestr(str, "attack") != NULL ||
                strcasestr(str, "hurt") != NULL ||
                strcasestr(str, "god") != NULL ||
                strcasestr(str, "die") != NULL ||
                strcasestr(str, "dead") != NULL);
    } else if (g_filterMode == ScanFilterModeSkill) {
        return (strcasestr(str, "skill") != NULL ||
                strcasestr(str, "cooldown") != NULL ||
                strcasestr(str, "cd") != NULL ||
                strcasestr(str, "mana") != NULL ||
                strcasestr(str, "mp") != NULL ||
                strcasestr(str, "cast") != NULL);
    } else if (g_filterMode == ScanFilterModeSpeed) {
        return (strcasestr(str, "speed") != NULL ||
                strcasestr(str, "move") != NULL ||
                strcasestr(str, "timescale") != NULL ||
                strcasestr(str, "fast") != NULL);
    }

    // Chế độ Tất cả: Lọc các tên Class/Hàm gameplay phổ biến để log gọn gàng, dễ đọc
    return (strcasestr(str, "player") != NULL ||
            strcasestr(str, "hero") != NULL ||
            strcasestr(str, "role") != NULL ||
            strcasestr(str, "character") != NULL ||
            strcasestr(str, "monster") != NULL ||
            strcasestr(str, "enemy") != NULL ||
            strcasestr(str, "boss") != NULL ||
            strcasestr(str, "battle") != NULL ||
            strcasestr(str, "combat") != NULL ||
            strcasestr(str, "skill") != NULL ||
            strcasestr(str, "damage") != NULL ||
            strcasestr(str, "attack") != NULL ||
            strcasestr(str, "hp") != NULL ||
            strcasestr(str, "mp") != NULL ||
            strcasestr(str, "mana") != NULL ||
            strcasestr(str, "speed") != NULL ||
            strcasestr(str, "conch") != NULL);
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
    uint64_t textVmSize = 0;
    const uint8_t *cmdPtr = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__TEXT", 6) == 0) {
                textVmAddr = seg->vmaddr;
                textVmSize = seg->vmsize;
                break;
            }
        }
        cmdPtr += lc->cmdsize;
    }

    g_textSize = textVmSize;
    if (textVmAddr != 0) {
        return (uintptr_t)((intptr_t)textVmAddr + slide);
    }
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
    g_baseNameStr = ShortModuleNameFromPath(chosenName, @"MainBinary");
    g_baseImageIndex = chosenIdx;
    return ComputeEffectiveBase((uint32_t)chosenIdx);
}

// ============================================================================
// 3. ENGINE QUÉT RUNTIME & AUTO-UPDATE (RVA + CLASS/METHOD + SCRIPTS)
// ============================================================================

// 3A. Quét bảng Symbol (LC_SYMTAB) trong bộ nhớ để trích xuất RVA thật
static void ScanSymtabForRVA(NSMutableString *logOut, int *outRvaHits) {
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
        if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) {
                linkedit = seg;
            } else if (strcmp(seg->segname, SEG_TEXT) == 0) {
                textSeg = seg;
            }
        }
        cmdPtr += lc->cmdsize;
    }

    if (!symtab || !linkedit || !textSeg) {
        [logOut appendString:@"[SYMTAB] Binary không có bảng symbol công khai (đã strip).\n"];
        return;
    }

    uintptr_t linkeditBase = (uintptr_t)linkedit->vmaddr + (uintptr_t)slide - (uintptr_t)linkedit->fileoff;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
    const char *strtab = (const char *)(linkeditBase + symtab->stroff);

    int hits = 0;
    for (uint32_t s = 0; s < symtab->nsyms && hits < (MAX_LOG_ENTRIES / 2); s++) {
        uint32_t strx = syms[s].n_un.n_strx;
        if (strx == 0 || strx >= symtab->strsize) continue;
        if ((syms[s].n_type & N_TYPE) != N_SECT || syms[s].n_value == 0) continue;

        const char *rawName = strtab + strx;
        if (MatchesFunctionFilter(rawName)) {
            uint64_t rva = (syms[s].n_value >= textSeg->vmaddr) ? (syms[s].n_value - textSeg->vmaddr) : 0;
            if (rva > 0) {
                [logOut appendFormat:@"• [RVA: 0x%llx] %s\n", (unsigned long long)rva, rawName];
                hits++;
            }
        }
    }

    *outRvaHits = hits;
    if (hits == 0) {
        [logOut appendString:@"[SYMTAB] Đã strip symbol C# (chỉ còn hàm hệ thống/bridge).\n"];
    }
}

// 3B. Phân tích cấu trúc Header của global-metadata.dat để lấy tên Class & Method thật
typedef struct {
    uint32_t sanity;
    int32_t version;
    uint32_t stringLiteralOffset;
    uint32_t stringLiteralSize;
    uint32_t stringLiteralDataOffset;
    uint32_t stringLiteralDataSize;
    uint32_t stringOffset;
    uint32_t stringSize;
} Il2CppMetadataHeaderPrefix;

static void ScanGlobalMetadataClassesAndMethods(NSMutableString *logOut, int *outClassHits) {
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
        [logOut appendString:@"[METADATA] Không tìm thấy global-metadata.dat trong bundle.\n"];
        return;
    }

    NSData *metaData = [NSData dataWithContentsOfFile:metaPath options:NSDataReadingMappedIfSafe error:nil];
    if (!metaData || metaData.length < sizeof(Il2CppMetadataHeaderPrefix)) {
        [logOut appendString:@"[METADATA] Lỗi đọc dữ liệu global-metadata.dat.\n"];
        return;
    }

    const uint8_t *bytes = (const uint8_t *)metaData.bytes;
    const Il2CppMetadataHeaderPrefix *hdr = (const Il2CppMetadataHeaderPrefix *)bytes;

    if (hdr->sanity != 0xFAB11BAF) {
        [logOut appendFormat:@"[METADATA] File metadata đã bị mã hóa/nén (Magic: 0x%X).\n", hdr->sanity];
        return;
    }

    uint32_t strOff = hdr->stringOffset;
    uint32_t strSize = hdr->stringSize;
    if ((uint64_t)strOff + (uint64_t)strSize > metaData.length) {
        [logOut appendString:@"[METADATA] Kích thước bảng chuỗi không hợp lệ.\n"];
        return;
    }

    [logOut appendFormat:@"[METADATA v%d] Danh sách Class / Hàm mục tiêu:\n", hdr->version];

    const char *strTable = (const char *)(bytes + strOff);
    uint32_t cursor = 0;
    int hits = 0;

    while (cursor < strSize && hits < (MAX_LOG_ENTRIES / 2)) {
        const char *currStr = strTable + cursor;
        size_t slen = strnlen(currStr, strSize - cursor);
        if (slen == 0) {
            cursor++;
            continue;
        }

        // Lọc các định danh hợp lệ (không chứa khoảng trắng, khớp từ khóa chức năng)
        BOOL isIdentifier = YES;
        for (size_t k = 0; k < slen; k++) {
            char ch = currStr[k];
            if (!((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
                  (ch >= '0' && ch <= '9') || ch == '_' || ch == '.')) {
                isIdentifier = NO;
                break;
            }
        }

        if (isIdentifier && MatchesFunctionFilter(currStr)) {
            [logOut appendFormat:@"  + %s\n", currStr];
            hits++;
        }

        cursor += (uint32_t)slen + 1;
    }

    *outClassHits = hits;
}

// 3C. Quét các file JS Script (Laya/Conch/MLMgameruntime) trong gói IPA
static void ScanBundledScripts(NSMutableString *logOut, int *outScriptHits) {
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    NSDirectoryEnumerator *enumerator = [[NSFileManager defaultManager] enumeratorAtPath:bundlePath];
    int hits = 0;

    [logOut appendString:@"[SCRIPTS] Các file JS / Runtime phát hiện:\n"];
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

    if (hits == 0) {
        [logOut appendString:@"  (Không có file .js tĩnh trong bundle)\n"];
    }
    *outScriptHits = hits;
}

// Hàm tổng hợp chạy quét Runtime & Auto-Update RVA
static void RunRuntimeAutoDiscovery(void) {
    if (g_base == 0) {
        g_base = DetectGameBase();
    }

    NSMutableString *logBuilder = [NSMutableString string];
    [logBuilder appendFormat:@"=== AUTO-UPDATE RUNTIME LOG ===\nModule: %@ (#%d)\nBase: 0x%lx | Size: 0x%llx\n\n",
     g_baseNameStr,
     g_baseImageIndex,
     (unsigned long)g_base,
     (unsigned long long)g_textSize];

    int rvaHits = 0;
    int classHits = 0;
    int scriptHits = 0;

    if (g_scanSymtab) {
        ScanSymtabForRVA(logBuilder, &rvaHits);
        [logBuilder appendString:@"\n"];
    }
    if (g_scanMetadata) {
        ScanGlobalMetadataClassesAndMethods(logBuilder, &classHits);
        [logBuilder appendString:@"\n"];
    }
    if (g_scanScripts) {
        ScanBundledScripts(logBuilder, &scriptHits);
    }

    g_foundRvaCount = rvaHits;
    g_foundClassCount = classHits;
    g_foundScriptCount = scriptHits;
    g_rvaLogStr = [logBuilder copy];
    g_runtimeReportStr = [NSString stringWithFormat:@"Base: 0x%lx | RVA: %d | Class/Hàm: %d | JS: %d",
                          (unsigned long)g_base, g_foundRvaCount, g_foundClassCount, g_foundScriptCount];
}

// ============================================================================
// 4. THÔNG TIN THIẾT BỊ, BUNDLE & PHIÊN BẢN GAME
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
    NSString *appName = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"Cuồng Chiến Truyền Kỳ");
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
    NSString *title = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"CUỒNG CHIẾN TRUYỀN KỲ");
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
    [roof fill];
    [wall fill];

    UIBezierPath *door = [UIBezierPath bezierPathWithRect:CGRectMake(10.2, 15.2, 3.6, 5.8)];
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithRed:0.06 green:0.04 blue:0.10 alpha:1.0].CGColor);
    [door fill];

    UIImage *pngImg = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [pngImg imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// ============================================================================
// 5. GIAO DIỆN EMPTY MOD (GIỮ NGUYÊN KHUNG UI + NÂNG CẤP TAB QUÉT RUNTIME)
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
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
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
    dispatch_once(&onceToken, ^{
        instance = [[EmptyModUI alloc] init];
    });
    return instance;
}

- (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (CGRect)landscapeScreenBounds {
    CGRect b = [UIScreen mainScreen].bounds;
    if (b.size.width < b.size.height) {
        CGFloat tmp = b.size.width;
        b.size.width = b.size.height;
        b.size.height = tmp;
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
    x = MIN(MAX(8.0, x), maxX);
    y = MIN(MAX(8.0, y), maxY);

    self.panel.frame = CGRectMake(x, y, self.panel.frame.size.width, self.panel.frame.size.height);
}

- (void)setup {
    if (self.win) return;

    CGRect bounds = [self landscapeScreenBounds];
    UIWindowScene *scene = [self activeWindowScene];
    if (scene) {
        self.win = [[EmptyModPassthroughWin alloc] initWithWindowScene:scene];
    } else {
        self.win = [[EmptyModPassthroughWin alloc] initWithFrame:bounds];
    }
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

    // Nút tròn M nổi trên màn hình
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

    // Khung Panel chính
    CGFloat panelW = MIN(580.0, bounds.size.width - 96.0);
    CGFloat panelH = MIN(295.0, bounds.size.height - 24.0);
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(84, 34, panelW, panelH)];
    self.panel.backgroundColor = blackPanelBg;
    self.panel.layer.cornerRadius = 12.0;
    self.panel.layer.borderWidth = 1.4;
    self.panel.layer.borderColor = purpleAccent.CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.panelOffsetFromIcon = CGPointMake(self.panel.frame.origin.x - self.menuBtn.frame.origin.x,
                                           self.panel.frame.origin.y - self.menuBtn.frame.origin.y);

    // Thanh tiêu đề trên cùng
    UILabel *leftTitleLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 110, 22)];
    leftTitleLbl.text = @"Empty Mod";
    leftTitleLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    leftTitleLbl.font = [UIFont boldSystemFontOfSize:14];
    [self.panel addSubview:leftTitleLbl];

    UILabel *centerGameLbl = [[UILabel alloc] initWithFrame:CGRectMake((panelW - 220.0) / 2.0, 8, 220.0, 22)];
    centerGameLbl.text = CurrentGameTitle();
    centerGameLbl.textColor = [UIColor whiteColor];
    centerGameLbl.font = [UIFont boldSystemFontOfSize:13];
    centerGameLbl.textAlignment = NSTextAlignmentCenter;
    [self.panel addSubview:centerGameLbl];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(panelW - 34, 8, 24, 22);
    closeBtn.backgroundColor = [UIColor colorWithRed:0.22 green:0.08 blue:0.34 alpha:0.95];
    closeBtn.layer.cornerRadius = 6.0;
    closeBtn.layer.borderWidth = 1.0;
    closeBtn.layer.borderColor = purpleAccent.CGColor;
    [closeBtn setTitle:@"X" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [closeBtn addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:closeBtn];

    UIButton *rehookBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    rehookBtn.frame = CGRectMake(panelW - 118, 8, 78, 22);
    rehookBtn.backgroundColor = purpleDeep;
    rehookBtn.layer.cornerRadius = 6.0;
    rehookBtn.layer.borderWidth = 1.0;
    rehookBtn.layer.borderColor = purpleAccent.CGColor;
    [rehookBtn setTitle:@"Auto-Scan" forState:UIControlStateNormal];
    [rehookBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    rehookBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [rehookBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:rehookBtn];

    UIView *dividerTop = [[UIView alloc] initWithFrame:CGRectMake(10, 34, panelW - 20, 1)];
    dividerTop.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.55];
    [self.panel addSubview:dividerTop];

    CGFloat bodyY = 42.0;
    CGFloat bodyH = panelH - bodyY - 10.0;

    // Cột điều hướng bên trái (Home & MOD)
    CGFloat leftW = 74.0;
    UIView *leftCol = [[UIView alloc] initWithFrame:CGRectMake(10, bodyY, leftW, bodyH)];
    leftCol.backgroundColor = blackCardBg;
    leftCol.layer.cornerRadius = 8.0;
    [self.panel addSubview:leftCol];

    self.homeTabBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    self.homeTabBtn.frame = CGRectMake(7, 10, leftW - 14, 42);
    self.homeTabBtn.backgroundColor = purpleDeep;
    self.homeTabBtn.layer.cornerRadius = 8.0;
    self.homeTabBtn.layer.borderWidth = 1.0;
    self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    [self.homeTabBtn setImage:HomeTabPngIcon() forState:UIControlStateNormal];
    [self.homeTabBtn addTarget:self action:@selector(showHomeTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.homeTabBtn];

    self.modTabBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.modTabBtn.frame = CGRectMake(7, 62, leftW - 14, 42);
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.modTabBtn.layer.cornerRadius = 8.0;
    [self.modTabBtn setTitle:@"SCAN" forState:UIControlStateNormal];
    [self.modTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [self.modTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.modTabBtn];

    CGFloat contentX = 10 + leftW + 8.0;
    CGFloat contentW = panelW - contentX - 10.0;

    // Nội dung Tab Home
    self.homeInfoColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, contentW, bodyH)];
    self.homeInfoColumn.backgroundColor = blackCardBg;
    self.homeInfoColumn.layer.cornerRadius = 8.0;
    [self.panel addSubview:self.homeInfoColumn];

    UILabel *infoTitle = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, contentW - 20, 18)];
    infoTitle.text = @"THÔNG TIN BUNDLE • THIẾT BỊ • TRẠNG THÁI QUÉT";
    infoTitle.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    infoTitle.font = [UIFont boldSystemFontOfSize:11];
    [self.homeInfoColumn addSubview:infoTitle];

    self.homeStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 30, contentW - 20, bodyH - 38)];
    self.homeStatusLabel.numberOfLines = 0;
    self.homeStatusLabel.textColor = [UIColor colorWithWhite:0.93 alpha:1.0];
    self.homeStatusLabel.font = [UIFont systemFontOfSize:11];
    self.homeStatusLabel.text = [NSString stringWithFormat:
                                 @"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@",
                                 CurrentBundleInfo(),
                                 CurrentDeviceModel(),
                                 CurrentGameVersion(),
                                 g_runtimeReportStr];
    [self.homeInfoColumn addSubview:self.homeStatusLabel];

    // Nội dung Tab MOD (Thay bằng Cấu hình Quét Runtime & Log RVA/Class/Hàm)
    CGFloat halfGap = 8.0;
    CGFloat modColW = (contentW - halfGap) * 0.40;
    CGFloat logColW = contentW - halfGap - modColW;

    self.modControlsColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, modColW, bodyH)];
    self.modControlsColumn.backgroundColor = blackCardBg;
    self.modControlsColumn.layer.cornerRadius = 8.0;
    self.modControlsColumn.hidden = YES;
    [self.panel addSubview:self.modControlsColumn];

    self.modRvaLogColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX + modColW + halfGap, bodyY, logColW, bodyH)];
    self.modRvaLogColumn.backgroundColor = blackCardBg;
    self.modRvaLogColumn.layer.cornerRadius = 8.0;
    self.modRvaLogColumn.hidden = YES;
    [self.panel addSubview:self.modRvaLogColumn];

    // Các tùy chọn quét runtime ở cột trái
    [self addScanToggleInColumn:self.modControlsColumn title:@"Quét Metadata"  y:8   tag:201 isOn:g_scanMetadata accent:purpleAccent];
    [self addScanToggleInColumn:self.modControlsColumn title:@"Quét RVA Sym"   y:42  tag:202 isOn:g_scanSymtab   accent:purpleAccent];
    [self addScanToggleInColumn:self.modControlsColumn title:@"Quét JS Script" y:76  tag:203 isOn:g_scanScripts  accent:purpleAccent];

    // Nút chuyển bộ lọc từ khóa chức năng
    self.filterBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.filterBtn.frame = CGRectMake(8, 114, modColW - 16, 28);
    self.filterBtn.backgroundColor = [UIColor colorWithRed:0.18 green:0.12 blue:0.28 alpha:0.95];
    self.filterBtn.layer.cornerRadius = 6.0;
    self.filterBtn.layer.borderWidth = 1.0;
    self.filterBtn.layer.borderColor = purpleAccent.CGColor;
    [self.filterBtn setTitle:@"Lọc: Tất cả" forState:UIControlStateNormal];
    [self.filterBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.filterBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [self.filterBtn addTarget:self action:@selector(cycleFilterMode) forControlEvents:UIControlEventTouchUpInside];
    [self.modControlsColumn addSubview:self.filterBtn];

    // Nút Quét Runtime ngay lập tức
    UIButton *scanNowBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    scanNowBtn.frame = CGRectMake(8, 150, modColW - 16, 30);
    scanNowBtn.backgroundColor = purpleDeep;
    scanNowBtn.layer.cornerRadius = 6.0;
    scanNowBtn.layer.borderWidth = 1.0;
    scanNowBtn.layer.borderColor = purpleAccent.CGColor;
    [scanNowBtn setTitle:@"Quét Runtime" forState:UIControlStateNormal];
    [scanNowBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    scanNowBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [scanNowBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.modControlsColumn addSubview:scanNowBtn];

    // Nút Copy Log để lấy RVA/Class ra ngoài
    UIButton *copyLogBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    copyLogBtn.frame = CGRectMake(8, 188, modColW - 16, 26);
    copyLogBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    copyLogBtn.layer.cornerRadius = 6.0;
    [copyLogBtn setTitle:@"Copy Log" forState:UIControlStateNormal];
    [copyLogBtn setTitleColor:[UIColor colorWithRed:0.82 green:0.65 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
    copyLogBtn.titleLabel.font = [UIFont boldSystemFontOfSize:10.5];
    [copyLogBtn addTarget:self action:@selector(copyLogToClipboard) forControlEvents:UIControlEventTouchUpInside];
    [self.modControlsColumn addSubview:copyLogBtn];

    // Cột phải: Log RVA & Class/Hàm (Có thanh cuộn để xem nhiều kết quả)
    UILabel *logTitle = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, logColW - 16, 16)];
    logTitle.text = @"RUNTIME RVA & CLASS/HÀM LOG";
    logTitle.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0];
    logTitle.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modRvaLogColumn addSubview:logTitle];

    self.rvaLogTextView = [[UITextView alloc] initWithFrame:CGRectMake(6, 24, logColW - 12, bodyH - 30)];
    self.rvaLogTextView.backgroundColor = [UIColor clearColor];
    self.rvaLogTextView.editable = NO;
    self.rvaLogTextView.selectable = YES;
    self.rvaLogTextView.showsVerticalScrollIndicator = YES;
    self.rvaLogTextView.textContainerInset = UIEdgeInsetsMake(2, 2, 2, 2);
    self.rvaLogTextView.textColor = [UIColor colorWithRed:0.88 green:0.82 blue:1.0 alpha:1.0];
    self.rvaLogTextView.font = [UIFont monospacedSystemFontOfSize:8.5 weight:UIFontWeightRegular];
    self.rvaLogTextView.text = g_rvaLogStr;
    [self.modRvaLogColumn addSubview:self.rvaLogTextView];

    self.win.hidden = NO;

    __weak typeof(self) weakSelf = self;
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.panel.hidden) return;
        strongSelf.homeStatusLabel.text = [NSString stringWithFormat:
                                           @"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@",
                                           CurrentBundleInfo(),
                                           CurrentDeviceModel(),
                                           CurrentGameVersion(),
                                           g_runtimeReportStr];
    }];
}

- (void)addScanToggleInColumn:(UIView *)col title:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag isOn:(BOOL)isOn accent:(UIColor *)accent {
    CGFloat w = col.frame.size.width;
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(8, y, w - 54, 26)];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont boldSystemFontOfSize:10.0];
    [col addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(w - 24, y + 13);
    sw.tag = tag;
    sw.on = isOn;
    sw.onTintColor = accent;
    sw.transform = CGAffineTransformMakeScale(0.64, 0.64);
    [sw addTarget:self action:@selector(onScanSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [col addSubview:sw];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self syncPanelPositionWithIcon];
        self.rvaLogTextView.text = g_rvaLogStr;
    }
}

- (void)closePanel {
    self.panel.hidden = YES;
}

- (void)handlePanMenu:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.win];
    self.menuBtn.center = CGPointMake(self.menuBtn.center.x + delta.x, self.menuBtn.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:self.win];
    [self syncPanelPositionWithIcon];
}

- (void)showHomeTab {
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoColumn.hidden = NO;
    self.modControlsColumn.hidden = YES;
    self.modRvaLogColumn.hidden = YES;
    self.homeTabBtn.backgroundColor = purpleDeep;
    self.homeTabBtn.layer.borderWidth = 1.0;
    self.homeTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.modTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.modTabBtn.layer.borderWidth = 0.0;
}

- (void)showModTab {
    UIColor *purpleAccent = [UIColor colorWithRed:0.65 green:0.35 blue:0.98 alpha:1.0];
    UIColor *purpleDeep   = [UIColor colorWithRed:0.34 green:0.14 blue:0.62 alpha:0.95];
    self.homeInfoColumn.hidden = YES;
    self.modControlsColumn.hidden = NO;
    self.modRvaLogColumn.hidden = NO;
    self.modTabBtn.backgroundColor = purpleDeep;
    self.modTabBtn.layer.borderWidth = 1.0;
    self.modTabBtn.layer.borderColor = purpleAccent.CGColor;
    self.homeTabBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.10 blue:0.22 alpha:0.9];
    self.homeTabBtn.layer.borderWidth = 0.0;
    self.rvaLogTextView.text = g_rvaLogStr;
}

- (void)cycleFilterMode {
    g_filterMode = (ScanFilterMode)((g_filterMode + 1) % 4);
    NSString *title = @"Lọc: Tất cả";
    if (g_filterMode == ScanFilterModeCombat) title = @"Lọc: Dame/HP";
    else if (g_filterMode == ScanFilterModeSkill) title = @"Lọc: Skill/CD";
    else if (g_filterMode == ScanFilterModeSpeed) title = @"Lọc: Speed";
    [self.filterBtn setTitle:title forState:UIControlStateNormal];
    [self triggerAutoFind];
}

- (void)triggerAutoFind {
    self.rvaLogTextView.text = @"Đang quét runtime & phân tích metadata...";
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        RunRuntimeAutoDiscovery();
        dispatch_async(dispatch_get_main_queue(), ^{
            self.rvaLogTextView.text = g_rvaLogStr;
        });
    });
}

- (void)copyLogToClipboard {
    [UIPasteboard generalPasteboard].string = g_rvaLogStr ?: @"";
    self.rvaLogTextView.text = [NSString stringWithFormat:@"[ĐÃ COPY LOG VÀO BỘ NHỚ TẠM]\n\n%@", g_rvaLogStr];
}

- (void)onScanSwitchChanged:(UISwitch *)sender {
    switch (sender.tag) {
        case 201: g_scanMetadata = sender.isOn; break;
        case 202: g_scanSymtab   = sender.isOn; break;
        case 203: g_scanScripts  = sender.isOn; break;
        default: break;
    }
}

@end

// ============================================================================
// 6. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[EmptyModUI shared] setup];
                dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    RunRuntimeAutoDiscovery();
                });
            });
        }];
    }
}
