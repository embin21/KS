#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <substrate.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <sys/utsname.h>

// ============================================================================
// 1. CẤU HÌNH RVA & FIELD OFFSET (CHAR / QUÁI / MONSTERDARTOBJ / SKILL)
// ============================================================================
#define ENABLE_SAFE_HOOKS 1
#define EXPECTED_TEXT_SIZE 0x3DF4000ULL
#define IL2CPP_SEC_START   0x15918B8ULL
#define IL2CPP_SEC_SIZE    0x20A64C4ULL

// --- Nhân vật (Char) ---
#define RVA_CHAR_SET_HP             0x168DCA4
#define RVA_CHAR_GET_HP             0x16B0308
#define RVA_CHAR_GET_MAX_HP         0x16B0310
#define RVA_CHAR_DO_INJURE_ARGS     0x16AF6B4
#define RVA_CHAR_DO_INJURE_0        0x16AB540
#define RVA_CHAR_SET_INJURE         0x16AF9E8
#define RVA_CHAR_SET_MP             0x16AF6AC

#define OFF_CHAR_DAME               0x70
#define OFF_CHAR_DAME_DOWN          0x74
#define OFF_CHAR_HP_NEW             0x84
#define OFF_CHAR_MAX_HP             0x88
#define OFF_CHAR_HP_SHOW            0x8C
#define OFF_CHAR_HP_PRIV            0xA0
#define OFF_CHAR_MP                 0x7C
#define OFF_CHAR_MAX_MP             0x80

// --- Quái (MonsterGame kế thừa ảo doInjure từ mObj) ---
#define RVA_MOB_GET_HP              0x1741FB0
#define RVA_MOB_GET_MAX_HP          0x1741FB8
#define RVA_MOB_SET_INJURE          0x173F84C
#define RVA_MOB_UPDATE_DAMAGE       0x173F3B4
#define RVA_MOB_UPDATE_ATK          0x173CC14
#define RVA_MOB_SET_ATTACK          0x173F87C
#define RVA_MOB_CHECK_DIE           0x1741D14
#define RVA_MOB_START_DIE           0x1741CE8

#define OFF_MOB_HP                  0x2C
#define OFF_MOB_MAX_HP              0x30
#define OFF_MOB_DAME                0x88
#define OFF_MOB_DAME_MP             0x8C
#define OFF_MOB_C_FOCUS             0x78
#define OFF_MOB_DAMAGE_BY           0x170
#define OFF_MOB_DAMAGE_THEN_DIE     0x178
#define OFF_MOB_ID_SKILL_ATK        0x188

// --- MonsterDartObj ---
#define RVA_DART_ADD_1              0x160B104
#define RVA_DART_ADD_2              0x160B5E8
#define RVA_DART_CTOR               0x160B2DC

#define OFF_DART_DAME               0x34
#define OFF_DART_DAME_MP            0x38
#define OFF_DART_MOB_TEMPLATE       0x58

// --- Skill ---
#define RVA_SKILL_USE_AVAIL_NO      0x16552F8
#define RVA_SKILL_STR_TIME_REPLAY   0x1655328
#define RVA_SKILL_IS_COOLDOWN       0x16553AC
#define RVA_SKILL_IS_CD_TEMP        0x1655424
#define RVA_SKILL_IS_PHAN_THAN      0x165549C
#define RVA_SKILL_RESET             0x168DFC4
#define RVA_SKILL_UPDATE_AUTO       0x16928EC
#define RVA_SKILL_FIX_UPDATE_CHAR   0x16A9908
#define RVA_SKILL_UPDATE_PAINT      0x1692158
#define RVA_SKILL_SET_ATTACK        0x169B96C

#define OFF_SKILL_ID                0x18
#define OFF_SKILL_LEVEL             0x20
#define OFF_SKILL_COOLDOWN          0x24
#define OFF_SKILL_LAST_TIME_USE     0x28
#define OFF_SKILL_TIME_ATK_TEMP     0x30
#define OFF_SKILL_MANA_USE          0x40

// ============================================================================
// 2. TRẠNG THÁI MOD & TIỆN ÍCH KIỂM TRA VÙNG NHỚ / IL2CPP
// ============================================================================
static uintptr_t g_base = 0;
static uint64_t g_textSize = 0;
static int32_t g_baseImageIndex = -1;
static NSString *g_baseNameStr = @"Chưa quét base";

static BOOL g_modSpeed     = NO;
static BOOL g_modBuffDame  = NO;
static BOOL g_modGodMod    = NO;
static BOOL g_modMana      = NO;
static BOOL g_modNoSkillCD = NO;

static volatile int32_t g_hitCount = 0;
static int g_hookedTotal = 0;
static int g_hookAttemptCount = 0;
static NSString *g_runtimeReportStr = @"Đang chờ quét base & hook...";
static NSString *g_rvaLogStr = @"RVA Log: Đang khởi tạo hook...";

static inline bool IsLikelyPtr(void *ptr) {
    uintptr_t v = (uintptr_t)ptr;
    return (v >= 0x100000000ULL && v < 0x3000000000ULL && (v % sizeof(void *)) == 0);
}

static inline bool SafeWriteI32(void *obj, uintptr_t offset, int32_t value) {
    if (!IsLikelyPtr(obj)) return false;
    int32_t *slot = (int32_t *)((uintptr_t)obj + offset);
    if (!IsLikelyPtr(slot)) return false;
    *slot = value;
    return true;
}

static inline bool SafeReadI32(void *obj, uintptr_t offset, int32_t *outVal) {
    if (!IsLikelyPtr(obj) || !outVal) return false;
    int32_t *slot = (int32_t *)((uintptr_t)obj + offset);
    if (!IsLikelyPtr(slot)) return false;
    *outVal = *slot;
    return true;
}

static NSString *FormatProtString(vm_prot_t prot) {
    char buf[4] = {
        (prot & VM_PROT_READ) ? 'r' : '-',
        (prot & VM_PROT_WRITE) ? 'w' : '-',
        (prot & VM_PROT_EXECUTE) ? 'x' : '-',
        '\0'
    };
    return [NSString stringWithUTF8String:buf] ?: @"---";
}

static bool QueryRegionProt(uintptr_t addr, vm_prot_t *outProt) {
    vm_address_t regionAddr = (vm_address_t)addr;
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;

    kern_return_t kr = vm_region_64(mach_task_self(),
                                    &regionAddr,
                                    &regionSize,
                                    VM_REGION_BASIC_INFO_64,
                                    (vm_region_info_t)&info,
                                    &infoCount,
                                    &objectName);
    if (kr != KERN_SUCCESS) return false;
    if (outProt) *outProt = info.protection;
    return true;
}

static NSString *SectionTagForRva(uint64_t rva) {
    if (rva >= IL2CPP_SEC_START && rva < (IL2CPP_SEC_START + IL2CPP_SEC_SIZE)) {
        return @"il2cpp";
    }
    if (rva >= 0x4000ULL && rva < IL2CPP_SEC_START) {
        return @"__text";
    }
    return @"other";
}

#if ENABLE_SAFE_HOOKS
typedef void (*fn_void_p_t)(void *);
typedef void (*fn_void_p_i32_t)(void *, int32_t);
typedef void (*fn_void_inj_args_t)(void *, int32_t, int32_t, bool, int32_t, bool, bool);
typedef int32_t (*fn_i32_p_t)(void *);
typedef bool (*fn_bool_p_t)(void *);

static fn_void_p_i32_t    orig_char_setHP = NULL;
static fn_i32_p_t         orig_char_getHP = NULL;
static fn_i32_p_t         orig_char_getMaxHP = NULL;
static fn_void_inj_args_t orig_char_doInjureArgs = NULL;
static fn_void_p_t        orig_char_doInjure0 = NULL;
static fn_void_p_t        orig_char_setInjure = NULL;
static fn_void_p_i32_t    orig_char_setMP = NULL;

static fn_i32_p_t         orig_mob_getHP = NULL;
static fn_i32_p_t         orig_mob_getMaxHP = NULL;
static fn_void_p_t        orig_mob_updateDamage = NULL;
static fn_void_p_t        orig_mob_updateMonsterAttack = NULL;

static fn_void_p_t        orig_dart_add1 = NULL;
static fn_void_p_t        orig_dart_add2 = NULL;

static fn_bool_p_t        orig_skill_isCooldown = NULL;
static fn_bool_p_t        orig_skill_isCooldownTemp = NULL;
static fn_void_p_t        orig_skill_updateAutoSkill = NULL;
static fn_void_p_t        orig_skill_fixUpdateCharSkill = NULL;

static void hook_char_setHP(void *self, int32_t hp0) {
    __sync_fetch_and_add(&g_hitCount, 1);
    int32_t targetHp = hp0;
    if (g_modGodMod) {
        int32_t maxHp = 0;
        if (SafeReadI32(self, OFF_CHAR_MAX_HP, &maxHp) && maxHp > 0 && maxHp < 50000000) {
            targetHp = maxHp;
        } else if (targetHp <= 0) {
            targetHp = 100000;
        }
    }
    if (orig_char_setHP) orig_char_setHP(self, targetHp);
}

static int32_t hook_char_getHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    int32_t hp = orig_char_getHP ? orig_char_getHP(self) : 100;
    if (g_modGodMod && hp <= 0) {
        int32_t maxHp = 0;
        if (SafeReadI32(self, OFF_CHAR_MAX_HP, &maxHp) && maxHp > 0 && maxHp < 50000000) {
            return maxHp;
        }
        return 100000;
    }
    return hp;
}

static int32_t hook_char_getMaxHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    return orig_char_getMaxHP ? orig_char_getMaxHP(self) : 100;
}

static void hook_char_doInjureArgs(void *self, int32_t hpShow, int32_t mpShow, bool isBoss, int32_t idBoss, bool isShow, bool isDontTruHP) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modGodMod) {
        int32_t maxHp = 0;
        if (SafeReadI32(self, OFF_CHAR_MAX_HP, &maxHp) && maxHp > 0 && maxHp < 50000000) {
            SafeWriteI32(self, OFF_CHAR_HP_PRIV, maxHp);
            SafeWriteI32(self, OFF_CHAR_HP_SHOW, maxHp);
            SafeWriteI32(self, OFF_CHAR_HP_NEW, maxHp);
        }
        isDontTruHP = true;
        hpShow = 0;
    }
    if (orig_char_doInjureArgs) {
        orig_char_doInjureArgs(self, hpShow, mpShow, isBoss, idBoss, isShow, isDontTruHP);
    }
}

static void hook_char_doInjure0(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modGodMod) {
        int32_t maxHp = 0;
        if (SafeReadI32(self, OFF_CHAR_MAX_HP, &maxHp) && maxHp > 0 && maxHp < 50000000) {
            SafeWriteI32(self, OFF_CHAR_HP_PRIV, maxHp);
            SafeWriteI32(self, OFF_CHAR_HP_SHOW, maxHp);
            SafeWriteI32(self, OFF_CHAR_HP_NEW, maxHp);
        }
        return;
    }
    if (orig_char_doInjure0) orig_char_doInjure0(self);
}

static void hook_char_setInjure(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modGodMod) return;
    if (orig_char_setInjure) orig_char_setInjure(self);
}

static void hook_char_setMP(void *self, int32_t mp) {
    __sync_fetch_and_add(&g_hitCount, 1);
    int32_t outMp = mp;
    if (g_modMana) {
        int32_t maxMp = 0;
        if (SafeReadI32(self, OFF_CHAR_MAX_MP, &maxMp) && maxMp > 0 && maxMp < 50000000) {
            outMp = maxMp;
        } else {
            outMp = 999999;
        }
        SafeWriteI32(self, OFF_CHAR_MP, outMp);
    }
    if (orig_char_setMP) orig_char_setMP(self, outMp);
}

static int32_t hook_mob_getHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    return orig_mob_getHP ? orig_mob_getHP(self) : 100;
}

static int32_t hook_mob_getMaxHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    return orig_mob_getMaxHP ? orig_mob_getMaxHP(self) : 100;
}

static void hook_mob_updateDamage(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t curDame = 0;
        if (SafeReadI32(self, OFF_MOB_DAME, &curDame) && curDame > 0 && curDame < 50000000) {
            SafeWriteI32(self, OFF_MOB_DAME, curDame * 3);
        }
    }
    if (orig_mob_updateDamage) orig_mob_updateDamage(self);
}

static void hook_mob_updateMonsterAttack(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t curDame = 0;
        if (SafeReadI32(self, OFF_MOB_DAME, &curDame) && curDame > 0 && curDame < 50000000) {
            SafeWriteI32(self, OFF_MOB_DAME, curDame * 2);
        }
    }
    if (orig_mob_updateMonsterAttack) orig_mob_updateMonsterAttack(self);
}

static void hook_dart_add1(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t d34 = 0;
        if (SafeReadI32(self, OFF_DART_DAME, &d34) && d34 > 0 && d34 < 50000000) {
            SafeWriteI32(self, OFF_DART_DAME, d34 * 3);
        }
    }
    if (orig_dart_add1) orig_dart_add1(self);
}

static void hook_dart_add2(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t d34 = 0;
        if (SafeReadI32(self, OFF_DART_DAME, &d34) && d34 > 0 && d34 < 50000000) {
            SafeWriteI32(self, OFF_DART_DAME, d34 * 3);
        }
    }
    if (orig_dart_add2) orig_dart_add2(self);
}

static bool hook_skill_isCooldown(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modNoSkillCD) {
        SafeWriteI32(self, OFF_SKILL_COOLDOWN, 0);
        SafeWriteI32(self, OFF_SKILL_LAST_TIME_USE, 0);
        return false;
    }
    return orig_skill_isCooldown ? orig_skill_isCooldown(self) : false;
}

static bool hook_skill_isCooldownTemp(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modNoSkillCD) {
        SafeWriteI32(self, OFF_SKILL_TIME_ATK_TEMP, 0);
        return false;
    }
    return orig_skill_isCooldownTemp ? orig_skill_isCooldownTemp(self) : false;
}

static void hook_skill_updateAutoSkill(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modMana) {
        SafeWriteI32(self, OFF_SKILL_MANA_USE, 0);
    }
    if (g_modNoSkillCD) {
        SafeWriteI32(self, OFF_SKILL_COOLDOWN, 0);
        SafeWriteI32(self, OFF_SKILL_TIME_ATK_TEMP, 0);
    }
    if (orig_skill_updateAutoSkill) orig_skill_updateAutoSkill(self);
}

static void hook_skill_fixUpdateCharSkill(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modNoSkillCD || g_modSpeed) {
        SafeWriteI32(self, OFF_SKILL_COOLDOWN, 0);
        SafeWriteI32(self, OFF_SKILL_TIME_ATK_TEMP, 0);
    }
    if (orig_skill_fixUpdateCharSkill) orig_skill_fixUpdateCharSkill(self);
}

typedef struct {
    NSString *label;
    uintptr_t rva;
    void *hookFn;
    void **origFn;
    BOOL ok;
} EmptyModHookEntry;
#endif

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
        if (name && strstr(name, "UnityFramework")) {
            chosenIdx = (int32_t)i;
            break;
        }
    }

    const char *chosenName = _dyld_get_image_name((uint32_t)chosenIdx);
    g_baseNameStr = ShortModuleNameFromPath(chosenName, @"MainBinary");
    g_baseImageIndex = chosenIdx;
    return ComputeEffectiveBase((uint32_t)chosenIdx);
}

static void RunAutoFindAndHook(void) {
#if !ENABLE_SAFE_HOOKS
    if (g_base == 0) g_base = DetectGameBase();
    g_hookedTotal = 0;
    g_hookAttemptCount = 17;
    g_runtimeReportStr = [NSString stringWithFormat:@"UI Mode (Base: %@ 0x%lx)",
                          g_baseNameStr, (unsigned long)g_base];
    g_rvaLogStr = @"ENABLE_SAFE_HOOKS = 0\nChưa gắn hook.";
#else
    if (g_base == 0) {
        g_base = DetectGameBase();
    }
    if (g_base == 0) {
        g_runtimeReportStr = @"Base = 0x0 (chưa sẵn sàng)";
        g_rvaLogStr = @"RVA Log: Không tìm thấy base.";
        return;
    }

    EmptyModHookEntry targets[] = {
        { @"cSetHP",   RVA_CHAR_SET_HP,           (void *)hook_char_setHP,               (void **)&orig_char_setHP,               NO },
        { @"cGetHP",   RVA_CHAR_GET_HP,           (void *)hook_char_getHP,               (void **)&orig_char_getHP,               NO },
        { @"cMaxHP",   RVA_CHAR_GET_MAX_HP,       (void *)hook_char_getMaxHP,            (void **)&orig_char_getMaxHP,            NO },
        { @"cInjArgs", RVA_CHAR_DO_INJURE_ARGS,   (void *)hook_char_doInjureArgs,        (void **)&orig_char_doInjureArgs,        NO },
        { @"cInj0",    RVA_CHAR_DO_INJURE_0,      (void *)hook_char_doInjure0,           (void **)&orig_char_doInjure0,           NO },
        { @"cSetInj",  RVA_CHAR_SET_INJURE,       (void *)hook_char_setInjure,           (void **)&orig_char_setInjure,           NO },
        { @"cSetMP",   RVA_CHAR_SET_MP,           (void *)hook_char_setMP,               (void **)&orig_char_setMP,               NO },
        { @"mGetHP",   RVA_MOB_GET_HP,            (void *)hook_mob_getHP,                (void **)&orig_mob_getHP,                NO },
        { @"mMaxHP",   RVA_MOB_GET_MAX_HP,        (void *)hook_mob_getMaxHP,            (void **)&orig_mob_getMaxHP,            NO },
        { @"mUpdDmg",  RVA_MOB_UPDATE_DAMAGE,     (void *)hook_mob_updateDamage,        (void **)&orig_mob_updateDamage,        NO },
        { @"mUpdAtk",  RVA_MOB_UPDATE_ATK,        (void *)hook_mob_updateMonsterAttack, (void **)&orig_mob_updateMonsterAttack, NO },
        { @"dart1",    RVA_DART_ADD_1,            (void *)hook_dart_add1,               (void **)&orig_dart_add1,               NO },
        { @"dart2",    RVA_DART_ADD_2,            (void *)hook_dart_add2,               (void **)&orig_dart_add2,               NO },
        { @"skCD",     RVA_SKILL_IS_COOLDOWN,     (void *)hook_skill_isCooldown,        (void **)&orig_skill_isCooldown,        NO },
        { @"skCDTmp",  RVA_SKILL_IS_CD_TEMP,      (void *)hook_skill_isCooldownTemp,    (void **)&orig_skill_isCooldownTemp,    NO },
        { @"skAuto",   RVA_SKILL_UPDATE_AUTO,     (void *)hook_skill_updateAutoSkill,   (void **)&orig_skill_updateAutoSkill,   NO },
        { @"skFix",    RVA_SKILL_FIX_UPDATE_CHAR, (void *)hook_skill_fixUpdateCharSkill,(void **)&orig_skill_fixUpdateCharSkill, NO },
    };

    size_t count = sizeof(targets) / sizeof(targets[0]);
    g_hookAttemptCount = (int)count;
    int hookedNow = 0;

    NSMutableString *logBuilder = [NSMutableString string];
    uint64_t effectiveTextSize = (g_textSize > 0) ? g_textSize : EXPECTED_TEXT_SIZE;
    [logBuilder appendFormat:@"Mod: %@ (#%d) | Base: 0x%lx\n__TEXT: 0x%llx | il2cpp: 0x%llx+0x%llx\n",
     g_baseNameStr, g_baseImageIndex, (unsigned long)g_base,
     (unsigned long long)effectiveTextSize, (unsigned long long)IL2CPP_SEC_START, (unsigned long long)IL2CPP_SEC_SIZE];

    for (size_t i = 0; i < count; i++) {
        uintptr_t targetAddr = g_base + targets[i].rva;
        BOOL inRange = ((uint64_t)targets[i].rva < effectiveTextSize);
        vm_prot_t prot = 0;
        BOOL hasRegion = QueryRegionProt(targetAddr, &prot);
        NSString *protStr = hasRegion ? FormatProtString(prot) : @"err";
        NSString *secName = SectionTagForRva((uint64_t)targets[i].rva);

        if (inRange && *targets[i].origFn == NULL && targets[i].rva != 0) {
            MSHookFunction((void *)targetAddr, targets[i].hookFn, targets[i].origFn);
        }
        if (*targets[i].origFn != NULL) {
            targets[i].ok = YES;
            hookedNow++;
        }

        NSString *statusText = targets[i].ok ? @"OK" : (inRange ? @"FAIL/0" : @"OUT_RANGE");
        [logBuilder appendFormat:@"• %@ [%@/%@] (0x%lx): %@\n",
         targets[i].label,
         secName,
         protStr,
         (unsigned long)targets[i].rva,
         statusText];
    }

    g_hookedTotal = hookedNow;
    g_rvaLogStr = [logBuilder copy];
    g_runtimeReportStr = [NSString stringWithFormat:@"Base: %@ (0x%lx) | Hook OK: %d/%d",
                          g_baseNameStr, (unsigned long)g_base, g_hookedTotal, g_hookAttemptCount];
#endif
}

// ============================================================================
// 3. THÔNG TIN THIẾT BỊ, BUNDLE & PHIÊN BẢN GAME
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
    NSString *appName = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"Game");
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
    NSString *title = info[@"CFBundleDisplayName"] ?: (info[@"CFBundleName"] ?: @"GAME");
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
// 4. GIAO DIỆN EMPTY MOD (ĐEN PHỐI TÍM, NÚT M ĐEN CHỮ TRẮNG, CÓ NÚT X TẮT)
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
@property (nonatomic, strong) UILabel *rvaLogLabel;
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

    CGFloat panelW = MIN(560.0, bounds.size.width - 96.0);
    CGFloat panelH = MIN(288.0, bounds.size.height - 24.0);
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(84, 34, panelW, panelH)];
    self.panel.backgroundColor = blackPanelBg;
    self.panel.layer.cornerRadius = 12.0;
    self.panel.layer.borderWidth = 1.4;
    self.panel.layer.borderColor = purpleAccent.CGColor;
    self.panel.hidden = YES;
    [rootVC.view addSubview:self.panel];

    self.panelOffsetFromIcon = CGPointMake(self.panel.frame.origin.x - self.menuBtn.frame.origin.x,
                                           self.panel.frame.origin.y - self.menuBtn.frame.origin.y);

    UILabel *leftTitleLbl = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 110, 22)];
    leftTitleLbl.text = @"Empty Mod";
    leftTitleLbl.textColor = [UIColor colorWithRed:0.78 green:0.55 blue:1.0 alpha:1.0];
    leftTitleLbl.font = [UIFont boldSystemFontOfSize:14];
    [self.panel addSubview:leftTitleLbl];

    UILabel *centerGameLbl = [[UILabel alloc] initWithFrame:CGRectMake((panelW - 210.0) / 2.0, 8, 210.0, 22)];
    centerGameLbl.text = CurrentGameTitle();
    centerGameLbl.textColor = [UIColor whiteColor];
    centerGameLbl.font = [UIFont boldSystemFontOfSize:14];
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
    rehookBtn.frame = CGRectMake(panelW - 114, 8, 74, 22);
    rehookBtn.backgroundColor = purpleDeep;
    rehookBtn.layer.cornerRadius = 6.0;
    rehookBtn.layer.borderWidth = 1.0;
    rehookBtn.layer.borderColor = purpleAccent.CGColor;
    [rehookBtn setTitle:@"Re-Hook" forState:UIControlStateNormal];
    [rehookBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    rehookBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [rehookBtn addTarget:self action:@selector(triggerAutoFind) forControlEvents:UIControlEventTouchUpInside];
    [self.panel addSubview:rehookBtn];

    UIView *dividerTop = [[UIView alloc] initWithFrame:CGRectMake(10, 34, panelW - 20, 1)];
    dividerTop.backgroundColor = [UIColor colorWithRed:0.45 green:0.22 blue:0.75 alpha:0.55];
    [self.panel addSubview:dividerTop];

    CGFloat bodyY = 42.0;
    CGFloat bodyH = panelH - bodyY - 10.0;

    CGFloat leftW = 78.0;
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
    [self.modTabBtn setTitle:@"MOD" forState:UIControlStateNormal];
    [self.modTabBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.modTabBtn.titleLabel.font = [UIFont boldSystemFontOfSize:12];
    [self.modTabBtn addTarget:self action:@selector(showModTab) forControlEvents:UIControlEventTouchUpInside];
    [leftCol addSubview:self.modTabBtn];

    CGFloat contentX = 10 + leftW + 8.0;
    CGFloat contentW = panelW - contentX - 10.0;

    self.homeInfoColumn = [[UIView alloc] initWithFrame:CGRectMake(contentX, bodyY, contentW, bodyH)];
    self.homeInfoColumn.backgroundColor = blackCardBg;
    self.homeInfoColumn.layer.cornerRadius = 8.0;
    [self.panel addSubview:self.homeInfoColumn];

    UILabel *infoTitle = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, contentW - 20, 18)];
    infoTitle.text = @"THÔNG TIN BUNDLE • THIẾT BỊ • PHIÊN BẢN";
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

    CGFloat halfGap = 8.0;
    CGFloat modColW = (contentW - halfGap) * 0.42;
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

    [self addModRowInColumn:self.modControlsColumn title:@"Speed"       y:8   tag:101 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"Buff Dame"   y:44  tag:102 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"GodMod"      y:80  tag:103 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"Mana"        y:116 tag:104 accent:purpleAccent];
    [self addModRowInColumn:self.modControlsColumn title:@"No Skill CD" y:152 tag:105 accent:purpleAccent];

    UILabel *logTitle = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, logColW - 16, 16)];
    logTitle.text = @"RVA LOG";
    logTitle.textColor = [UIColor colorWithRed:0.82 green:0.60 blue:1.0 alpha:1.0];
    logTitle.font = [UIFont boldSystemFontOfSize:10.5];
    [self.modRvaLogColumn addSubview:logTitle];

    self.rvaLogLabel = [[UILabel alloc] initWithFrame:CGRectMake(8, 22, logColW - 16, bodyH - 28)];
    self.rvaLogLabel.numberOfLines = 0;
    self.rvaLogLabel.textColor = [UIColor colorWithRed:0.86 green:0.78 blue:1.0 alpha:1.0];
    self.rvaLogLabel.font = [UIFont monospacedSystemFontOfSize:7.5 weight:UIFontWeightRegular];
    self.rvaLogLabel.text = g_rvaLogStr;
    [self.modRvaLogColumn addSubview:self.rvaLogLabel];

    self.win.hidden = NO;

    __weak typeof(self) weakSelf = self;
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.8 repeats:YES block:^(NSTimer * _Nonnull timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.panel.hidden) return;
        strongSelf.homeStatusLabel.text = [NSString stringWithFormat:
                                           @"• Bundles:\n%@\n\n• Máy đang sử dụng: %@\n• Phiên bản game: %@\n\n• %@ | Hits: %d",
                                           CurrentBundleInfo(),
                                           CurrentDeviceModel(),
                                           CurrentGameVersion(),
                                           g_runtimeReportStr,
                                           g_hitCount];
        strongSelf.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
    }];
}

- (void)addModRowInColumn:(UIView *)col title:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag accent:(UIColor *)accent {
    CGFloat w = col.frame.size.width;
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(8, y, w - 58, 26)];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont boldSystemFontOfSize:10.5];
    [col addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(w - 25, y + 13);
    sw.tag = tag;
    sw.onTintColor = accent;
    sw.transform = CGAffineTransformMakeScale(0.66, 0.66);
    [sw addTarget:self action:@selector(onSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [col addSubview:sw];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self syncPanelPositionWithIcon];
        self.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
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
    self.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
}

- (void)triggerAutoFind {
    RunAutoFindAndHook();
    self.rvaLogLabel.text = [NSString stringWithFormat:@"%@\nHits: %d", g_rvaLogStr, g_hitCount];
}

- (void)onSwitchChanged:(UISwitch *)sender {
    switch (sender.tag) {
        case 101: g_modSpeed     = sender.isOn; break;
        case 102: g_modBuffDame  = sender.isOn; break;
        case 103: g_modGodMod    = sender.isOn; break;
        case 104: g_modMana      = sender.isOn; break;
        case 105: g_modNoSkillCD = sender.isOn; break;
        default: break;
    }
}

@end

// ============================================================================
// 5. KHỞI TẠO
// ============================================================================
%ctor {
    @autoreleasepool {
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                       object:nil
                                                        queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[EmptyModUI shared] setup];
                RunAutoFindAndHook();
            });
        }];
    }
}
