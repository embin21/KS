#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <libkern/OSCacheControl.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>
#import <sys/utsname.h>

#define UNUSED_OFF __attribute__((unused))

// ============================================================================
// 1. CẤU HÌNH VÙNG MÃ & RVA / FIELD OFFSET
// ============================================================================
#define ENABLE_SAFE_HOOKS    1
#define EXPECTED_TEXT_SIZE   0x3DF4000ULL
#define IL2CPP_SEC_START     0x15918B8ULL
#define IL2CPP_SEC_SIZE      0x20A64C4ULL

// RVA chuẩn từ dump
#define DEF_RVA_CHAR_SET_HP           0x168DCA4ULL
#define DEF_RVA_CHAR_GET_HP           0x16B0308ULL
#define DEF_RVA_CHAR_GET_MAX_HP       0x16B0310ULL
#define DEF_RVA_CHAR_DO_INJURE_ARGS   0x16AF6B4ULL
#define DEF_RVA_CHAR_DO_INJURE_0      0x16AB540ULL
#define DEF_RVA_CHAR_SET_INJURE       0x16AF9E8ULL
#define DEF_RVA_CHAR_SET_MP           0x16AF6ACULL

#define DEF_RVA_MOB_GET_HP            0x1741FB0ULL
#define DEF_RVA_MOB_GET_MAX_HP        0x1741FB8ULL
#define DEF_RVA_MOB_GET_STATUS        0x173A6DCULL
#define DEF_RVA_MOB_UPDATE            0x173A6E4ULL
#define DEF_RVA_MOB_SET_INJURE        0x173F84CULL
#define DEF_RVA_MOB_UPDATE_DAMAGE     0x173F3B4ULL
#define DEF_RVA_MOB_UPDATE_ATK        0x173CC14ULL
#define DEF_RVA_MOB_SET_ATTACK        0x173F87CULL
#define DEF_RVA_MOB_CHECK_DIE         0x1741D14ULL
#define DEF_RVA_MOB_START_DIE         0x1741CE8ULL

#define DEF_RVA_DART_ADD_1            0x160B104ULL
#define DEF_RVA_DART_ADD_2            0x160B5E8ULL
#define DEF_RVA_DART_CTOR             0x160B2DCULL

#define DEF_RVA_SKILL_USE_AVAIL_NO    0x16552F8ULL
#define DEF_RVA_SKILL_STR_TIME_REPLAY 0x1655328ULL
#define DEF_RVA_SKILL_IS_COOLDOWN     0x16553ACULL
#define DEF_RVA_SKILL_IS_CD_TEMP      0x1655424ULL
#define DEF_RVA_SKILL_IS_PHAN_THAN    0x165549CULL
#define DEF_RVA_SKILL_RESET           0x168DFC4ULL
#define DEF_RVA_SKILL_UPDATE_AUTO     0x16928ECULL
#define DEF_RVA_SKILL_FIX_UPDATE_CHAR 0x16A9908ULL
#define DEF_RVA_SKILL_UPDATE_PAINT    0x1692158ULL
#define DEF_RVA_SKILL_SET_ATTACK      0x169B96CULL

// Field Offset mặc định
static uintptr_t g_offCharDame         UNUSED_OFF = 0x70;
static uintptr_t g_offCharDameDown     UNUSED_OFF = 0x74;
static uintptr_t g_offCharHpNew        UNUSED_OFF = 0x84;
static uintptr_t g_offCharMaxHp        UNUSED_OFF = 0x88;
static uintptr_t g_offCharHpShow       UNUSED_OFF = 0x8C;
static uintptr_t g_offCharHpPriv       UNUSED_OFF = 0xA0;
static uintptr_t g_offCharMp           UNUSED_OFF = 0x7C;
static uintptr_t g_offCharMaxMp        UNUSED_OFF = 0x80;

static uintptr_t g_offMobHp            UNUSED_OFF = 0x2C;
static uintptr_t g_offMobMaxHp         UNUSED_OFF = 0x30;
static uintptr_t g_offMobDame          UNUSED_OFF = 0x88;
static uintptr_t g_offMobDameMp        UNUSED_OFF = 0x8C;
static uintptr_t g_offMobCFocus        UNUSED_OFF = 0x78;
static uintptr_t g_offMobDamageBy      UNUSED_OFF = 0x170;
static uintptr_t g_offMobDamageThenDie UNUSED_OFF = 0x178;
static uintptr_t g_offMobIdSkillAtk    UNUSED_OFF = 0x188;

static uintptr_t g_offDartDame         UNUSED_OFF = 0x34;
static uintptr_t g_offDartDameMp       UNUSED_OFF = 0x38;
static uintptr_t g_offDartMobTpl       UNUSED_OFF = 0x58;

static uintptr_t g_offSkillId          UNUSED_OFF = 0x18;
static uintptr_t g_offSkillLevel       UNUSED_OFF = 0x20;
static uintptr_t g_offSkillCooldown    UNUSED_OFF = 0x24;
static uintptr_t g_offSkillLastUse     UNUSED_OFF = 0x28;
static uintptr_t g_offSkillTimeTemp    UNUSED_OFF = 0x30;
static uintptr_t g_offSkillManaUse     UNUSED_OFF = 0x40;

// ============================================================================
// 2. BUILT-IN ARM64 INLINE HOOK ENGINE (KHÔNG CẦN SUBSTRATE / ELLEKIT NGOÀI)
// ============================================================================
#define MAX_INLINE_SLOTS 32
#define TRAMPOLINE_SLOT_SIZE 32

static uint8_t *g_trampolinePool = NULL;
static size_t g_trampolineUsed = 0;
static NSString *g_hookSymName = @"BuiltInARM64";
static NSString *g_lastHookErr = @"none";
static NSString *g_loadedHookImgsStr = @"Imgs: init";

static void ScanLoadedHookImages(void) {
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *path = _dyld_get_image_name(i);
        if (!path) continue;
        if (strcasestr(path, "substrate") ||
            strcasestr(path, "ellekit") ||
            strcasestr(path, "substitute") ||
            strcasestr(path, "dobby") ||
            strcasestr(path, "hook") ||
            strcasestr(path, "esign") ||
            strcasestr(path, "sideload") ||
            strcasestr(path, "ks.dylib")) {
            const char *slash = strrchr(path, '/');
            const char *shortName = slash ? (slash + 1) : path;
            NSString *item = [NSString stringWithUTF8String:shortName];
            if (item && ![found containsObject:item]) {
                [found addObject:item];
            }
        }
    }
    if (found.count > 0) {
        g_loadedHookImgsStr = [NSString stringWithFormat:@"Imgs(%u): %@", count, [found componentsJoinedByString:@", "]];
    } else {
        g_loadedHookImgsStr = [NSString stringWithFormat:@"Imgs(%u): standalone", count];
    }
}

static bool EnsureTrampolinePool(void) {
    if (g_trampolinePool != NULL) return true;
    vm_address_t addr = 0;
    vm_size_t poolSize = 0x4000; // 16KB
    kern_return_t kr = vm_allocate(mach_task_self(), &addr, poolSize, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS || addr == 0) {
        g_lastHookErr = [NSString stringWithFormat:@"vm_alloc=%d", kr];
        return false;
    }
    g_trampolinePool = (uint8_t *)addr;
    g_trampolineUsed = 0;
    return true;
}

static void WriteAbsJump16(uint8_t *dst, uintptr_t targetAddr) {
    // LDR X16, #8  -> 0x58000050
    // BR  X16      -> 0xD61F0200
    // .quad targetAddr
    uint32_t insn0 = 0x58000050;
    uint32_t insn1 = 0xD61F0200;
    memcpy(dst + 0, &insn0, 4);
    memcpy(dst + 4, &insn1, 4);
    memcpy(dst + 8, &targetAddr, 8);
}

static bool BuiltInARM64Hook(void *target, void *replaceFn, void **origFn) {
    if (!target || !replaceFn || !origFn) return false;
    if (!EnsureTrampolinePool()) return false;
    if (g_trampolineUsed + TRAMPOLINE_SLOT_SIZE > 0x4000) {
        g_lastHookErr = @"pool_full";
        return false;
    }

    uintptr_t targetAddr = (uintptr_t)target;
    uintptr_t replaceAddr = (uintptr_t)replaceFn;

    // Kiểm tra các lệnh đầu có chứa PC-relative branch/adrp dễ lệch khi dời 16 byte không
    const uint32_t *origInsns = (const uint32_t *)targetAddr;
    for (int i = 0; i < 4; i++) {
        uint32_t op = origInsns[i];
        // B / BL (0x14000000 / 0x94000000) hoặc B.cond / CBZ / CBNZ / TBZ / TBNZ
        if ((op & 0x7C000000) == 0x14000000 ||
            (op & 0xFF000010) == 0x54000000 ||
            (op & 0x7E000000) == 0x34000000 ||
            (op & 0x7E000000) == 0x36000000) {
            g_lastHookErr = @"pc_rel_branch";
            return false;
        }
    }

    // 1. Cấp quyền RW cho pool để ghi trampoline
    kern_return_t krPoolRW = vm_protect(mach_task_self(),
                                        (vm_address_t)g_trampolinePool,
                                        0x4000,
                                        FALSE,
                                        VM_PROT_READ | VM_PROT_WRITE);
    if (krPoolRW != KERN_SUCCESS) {
        g_lastHookErr = [NSString stringWithFormat:@"pool_rw=%d", krPoolRW];
        return false;
    }

    uint8_t *tramp = g_trampolinePool + g_trampolineUsed;
    g_trampolineUsed += TRAMPOLINE_SLOT_SIZE;

    // Sao chép 16 byte đầu hàm gốc + nhảy về targetAddr + 16
    memcpy(tramp, (void *)targetAddr, 16);
    WriteAbsJump16(tramp + 16, targetAddr + 16);

    // Chuyển pool sang RX để thực thi trampoline
    kern_return_t krPoolRX = vm_protect(mach_task_self(),
                                        (vm_address_t)g_trampolinePool,
                                        0x4000,
                                        FALSE,
                                        VM_PROT_READ | VM_PROT_EXECUTE);
    if (krPoolRX != KERN_SUCCESS) {
        g_lastHookErr = [NSString stringWithFormat:@"pool_rx_blocked=%d(NO_JIT)", krPoolRX];
        return false;
    }
    sys_icache_invalidate(tramp, TRAMPOLINE_SLOT_SIZE);

    // 2. Mở quyền ghi trang chứa hàm gốc (VM_PROT_COPY nếu trang gốc chỉ RX)
    vm_size_t pageSize = vm_page_size;
    vm_address_t pageStart = targetAddr & ~(pageSize - 1);
    vm_size_t patchSpan = ((targetAddr + 16) > (pageStart + pageSize)) ? (pageSize * 2) : pageSize;

    kern_return_t krCodeRW = vm_protect(mach_task_self(),
                                        pageStart,
                                        patchSpan,
                                        FALSE,
                                        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (krCodeRW != KERN_SUCCESS) {
        g_lastHookErr = [NSString stringWithFormat:@"code_rw=%d", krCodeRW];
        return false;
    }

    // Ghi lệnh nhảy tới replaceFn tại đầu hàm gốc
    WriteAbsJump16((uint8_t *)targetAddr, replaceAddr);

    // Khôi phục lại quyền RX cho trang mã game
    kern_return_t krCodeRX = vm_protect(mach_task_self(),
                                        pageStart,
                                        patchSpan,
                                        FALSE,
                                        VM_PROT_READ | VM_PROT_EXECUTE);
    if (krCodeRX != KERN_SUCCESS) {
        g_lastHookErr = [NSString stringWithFormat:@"code_rx=%d(W^X)", krCodeRX];
        return false;
    }
    sys_icache_invalidate((void *)targetAddr, 16);

    *origFn = (void *)tramp;
    return true;
}

static bool InvokeHookFunction(void *target, void *replaceFn, void **origFn) {
    return BuiltInARM64Hook(target, replaceFn, origFn);
}

// ============================================================================
// 3. TRẠNG THÁI MOD & AUTO-SCAN SIGNATURE / OFFSET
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
static int g_autoFoundRvaCount = 0;
static int g_autoUpdatedFieldCount = 0;
static NSString *g_probeStatusStr = @"Probe: init";
static NSString *g_runtimeReportStr = @"Đang chờ quét base & auto-offset...";
static NSString *g_rvaLogStr = @"RVA Log: Đang khởi tạo...";

typedef struct {
    const char *key;
    NSString *label;
    uint64_t defaultRva;
    uint64_t resolvedRva;
    BOOL foundBySig;
    const uint8_t *sig;
    const uint8_t *mask;
    size_t sigLen;
    void *hookFn;
    void **origFn;
    BOOL hookedOk;
} AutoRvaSlot;

__attribute__((noinline, naked))
static int32_t ProbeTargetFn(int32_t x) {
    __asm__ volatile(
        "nop\n"
        "nop\n"
        "nop\n"
        "nop\n"
        "add w0, w0, #1\n"
        "ret\n"
    );
}

typedef int32_t (*fn_probe_t)(int32_t);
static fn_probe_t orig_probe_fn = NULL;
static volatile int32_t g_probeHits = 0;

static int32_t hook_probe_fn(int32_t x) {
    __sync_fetch_and_add(&g_probeHits, 1);
    int32_t baseVal = orig_probe_fn ? orig_probe_fn(x) : (x + 1);
    return baseVal + 10;
}

static void ProbeHookEngine(void) {
    ScanLoadedHookImages();
#if ENABLE_SAFE_HOOKS
    if (orig_probe_fn == NULL) {
        InvokeHookFunction((void *)ProbeTargetFn, (void *)hook_probe_fn, (void **)&orig_probe_fn);
    }
    if (orig_probe_fn != NULL) {
        int32_t beforeHits = g_probeHits;
        int32_t res = ProbeTargetFn(5);
        if (g_probeHits > beforeHits) {
            g_probeStatusStr = [NSString stringWithFormat:@"%@: OK (res=%d)", g_hookSymName, res];
        } else {
            g_probeStatusStr = [NSString stringWithFormat:@"%@: ORIG_SET/NO_HIT", g_hookSymName];
        }
    } else {
        g_probeStatusStr = [NSString stringWithFormat:@"%@: FAIL(%@)", g_hookSymName, g_lastHookErr];
    }
#else
    g_probeStatusStr = @"HookEngine: DISABLED";
#endif
}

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

static void AutoCalibrateHpOffsets(void *obj, uintptr_t *hpOff, uintptr_t *maxHpOff, int32_t knownHp) {
    if (!IsLikelyPtr(obj) || !hpOff || !maxHpOff) return;

    int32_t curHp = 0, curMax = 0;
    bool curHpValid = SafeReadI32(obj, *hpOff, &curHp) && curHp >= 0 && curHp <= 20000000;
    bool curMaxValid = SafeReadI32(obj, *maxHpOff, &curMax) && curMax > 0 && curMax <= 20000000 && curHp <= curMax;
    if (curHpValid && curMaxValid) return;

    for (uintptr_t offA = 0x18; offA <= 0x160; offA += 4) {
        int32_t vA = 0;
        if (!SafeReadI32(obj, offA, &vA)) continue;
        if (vA <= 0 || vA > 20000000) continue;

        for (uintptr_t offB = 0x18; offB <= 0x160; offB += 4) {
            if (offA == offB) continue;
            int32_t vB = 0;
            if (!SafeReadI32(obj, offB, &vB)) continue;
            if (vB <= 0 || vB > 20000000) continue;

            if (vA >= vB && (knownHp <= 0 || vB == knownHp)) {
                if (*maxHpOff != offA || *hpOff != offB) {
                    *maxHpOff = offA;
                    *hpOff = offB;
                    __sync_fetch_and_add(&g_autoUpdatedFieldCount, 1);
                }
                return;
            }
        }
    }
}

static uint64_t ScanSignatureInIl2Cpp(uintptr_t base, uint64_t textSize, const uint8_t *sig, const uint8_t *mask, size_t sigLen, uint64_t hintRva) {
    if (base == 0 || !sig || !mask || sigLen == 0) return 0;

    uint64_t startRva = IL2CPP_SEC_START;
    uint64_t endRva = MIN(IL2CPP_SEC_START + IL2CPP_SEC_SIZE, textSize);
    if (endRva <= startRva + sigLen) return 0;

    if (hintRva >= startRva && hintRva + sigLen < endRva) {
        uint64_t winStart = (hintRva > 0x40000ULL + startRva) ? (hintRva - 0x40000ULL) : startRva;
        uint64_t winEnd = MIN(hintRva + 0x40000ULL, endRva - sigLen);
        for (uint64_t rva = winStart; rva <= winEnd; rva += 4) {
            vm_prot_t prot = 0;
            if (!QueryRegionProt(base + (uintptr_t)rva, &prot) || !(prot & VM_PROT_READ)) continue;
            const uint8_t *p = (const uint8_t *)(base + (uintptr_t)rva);
            bool match = true;
            for (size_t i = 0; i < sigLen; i++) {
                if (mask[i] != 0x00 && p[i] != sig[i]) {
                    match = false;
                    break;
                }
            }
            if (match) return rva;
        }
    }

    for (uint64_t rva = startRva; rva <= endRva - sigLen; rva += 4) {
        if ((rva & 0xFFFULL) == 0) {
            vm_prot_t prot = 0;
            if (!QueryRegionProt(base + (uintptr_t)rva, &prot) || !(prot & VM_PROT_READ)) {
                rva += 0x1000ULL - 4ULL;
                continue;
            }
        }
        const uint8_t *p = (const uint8_t *)(base + (uintptr_t)rva);
        bool match = true;
        for (size_t i = 0; i < sigLen; i++) {
            if (mask[i] != 0x00 && p[i] != sig[i]) {
                match = false;
                break;
            }
        }
        if (match) return rva;
    }

    return 0;
}

#if ENABLE_SAFE_HOOKS
typedef void (*fn_void_p_t)(void *);
typedef void (*fn_void_p_i32_t)(void *, int32_t);
typedef void (*fn_void_inj_args_t)(void *, int32_t, int32_t, bool, int32_t, bool, bool);
typedef int32_t (*fn_i32_p_t)(void *);
typedef bool (*fn_bool_p_t)(void *);

static fn_void_p_i32_t     orig_char_setHP = NULL;
static fn_i32_p_t          orig_char_getHP = NULL;
static fn_i32_p_t          orig_char_getMaxHP = NULL;
static fn_void_inj_args_t  orig_char_doInjureArgs = NULL;
static fn_void_p_t         orig_char_doInjure0 = NULL;
static fn_void_p_t         orig_char_setInjure = NULL;
static fn_void_p_i32_t     orig_char_setMP = NULL;

static fn_i32_p_t          orig_mob_getHP = NULL;
static fn_i32_p_t          orig_mob_getMaxHP = NULL;
static fn_i32_p_t          orig_mob_getStatus = NULL;
static fn_void_p_t         orig_mob_update = NULL;
static fn_void_p_t         orig_mob_updateDamage = NULL;
static fn_void_p_t         orig_mob_updateMonsterAttack = NULL;

static fn_void_p_t         orig_dart_add1 = NULL;
static fn_void_p_t         orig_dart_add2 = NULL;

static fn_bool_p_t         orig_skill_isCooldown = NULL;
static fn_bool_p_t         orig_skill_isCooldownTemp = NULL;
static fn_void_p_t         orig_skill_updateAutoSkill = NULL;
static fn_void_p_t         orig_skill_fixUpdateCharSkill = NULL;

static const uint8_t kSigMobGetStatus[]  = { 0x00, 0x40, 0x40, 0xB9, 0xC0, 0x03, 0x5F, 0xD6 };
static const uint8_t kMaskMobGetStatus[] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };

static const uint8_t kSigMobUpdate[]     = { 0xFF, 0xC3, 0x01, 0xD1, 0xE9, 0x23, 0x01, 0x6D };
static const uint8_t kMaskMobUpdate[]    = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };

static void hook_char_setHP(void *self, int32_t hp0) {
    __sync_fetch_and_add(&g_hitCount, 1);
    AutoCalibrateHpOffsets(self, &g_offCharHpPriv, &g_offCharMaxHp, hp0);
    int32_t targetHp = hp0;
    if (g_modGodMod) {
        int32_t maxHp = 0;
        if (SafeReadI32(self, g_offCharMaxHp, &maxHp) && maxHp > 0 && maxHp < 50000000) {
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
    AutoCalibrateHpOffsets(self, &g_offCharHpPriv, &g_offCharMaxHp, hp);
    if (g_modGodMod && hp <= 0) {
        int32_t maxHp = 0;
        if (SafeReadI32(self, g_offCharMaxHp, &maxHp) && maxHp > 0 && maxHp < 50000000) {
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
        if (SafeReadI32(self, g_offCharMaxHp, &maxHp) && maxHp > 0 && maxHp < 50000000) {
            SafeWriteI32(self, g_offCharHpPriv, maxHp);
            SafeWriteI32(self, g_offCharHpShow, maxHp);
            SafeWriteI32(self, g_offCharHpNew, maxHp);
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
        if (SafeReadI32(self, g_offCharMaxHp, &maxHp) && maxHp > 0 && maxHp < 50000000) {
            SafeWriteI32(self, g_offCharHpPriv, maxHp);
            SafeWriteI32(self, g_offCharHpShow, maxHp);
            SafeWriteI32(self, g_offCharHpNew, maxHp);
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
        if (SafeReadI32(self, g_offCharMaxMp, &maxMp) && maxMp > 0 && maxMp < 50000000) {
            outMp = maxMp;
        } else {
            outMp = 999999;
        }
        SafeWriteI32(self, g_offCharMp, outMp);
    }
    if (orig_char_setMP) orig_char_setMP(self, outMp);
}

static int32_t hook_mob_getHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    int32_t hp = orig_mob_getHP ? orig_mob_getHP(self) : 100;
    AutoCalibrateHpOffsets(self, &g_offMobHp, &g_offMobMaxHp, hp);
    return hp;
}

static int32_t hook_mob_getMaxHP(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    return orig_mob_getMaxHP ? orig_mob_getMaxHP(self) : 100;
}

static int32_t hook_mob_getStatus(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    return orig_mob_getStatus ? orig_mob_getStatus(self) : 0;
}

static void hook_mob_update(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t curDame = 0;
        if (SafeReadI32(self, g_offMobDame, &curDame) && curDame > 0 && curDame < 50000000) {
            SafeWriteI32(self, g_offMobDame, curDame * 3);
        }
    }
    if (orig_mob_update) orig_mob_update(self);
}

static void hook_mob_updateDamage(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t curDame = 0;
        if (SafeReadI32(self, g_offMobDame, &curDame) && curDame > 0 && curDame < 50000000) {
            SafeWriteI32(self, g_offMobDame, curDame * 3);
        }
    }
    if (orig_mob_updateDamage) orig_mob_updateDamage(self);
}

static void hook_mob_updateMonsterAttack(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t curDame = 0;
        if (SafeReadI32(self, g_offMobDame, &curDame) && curDame > 0 && curDame < 50000000) {
            SafeWriteI32(self, g_offMobDame, curDame * 2);
        }
    }
    if (orig_mob_updateMonsterAttack) orig_mob_updateMonsterAttack(self);
}

static void hook_dart_add1(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t d34 = 0;
        if (SafeReadI32(self, g_offDartDame, &d34) && d34 > 0 && d34 < 50000000) {
            SafeWriteI32(self, g_offDartDame, d34 * 3);
        }
    }
    if (orig_dart_add1) orig_dart_add1(self);
}

static void hook_dart_add2(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modBuffDame) {
        int32_t d34 = 0;
        if (SafeReadI32(self, g_offDartDame, &d34) && d34 > 0 && d34 < 50000000) {
            SafeWriteI32(self, g_offDartDame, d34 * 3);
        }
    }
    if (orig_dart_add2) orig_dart_add2(self);
}

static bool hook_skill_isCooldown(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modNoSkillCD) {
        SafeWriteI32(self, g_offSkillCooldown, 0);
        SafeWriteI32(self, g_offSkillLastUse, 0);
        return false;
    }
    return orig_skill_isCooldown ? orig_skill_isCooldown(self) : false;
}

static bool hook_skill_isCooldownTemp(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modNoSkillCD) {
        SafeWriteI32(self, g_offSkillTimeTemp, 0);
        return false;
    }
    return orig_skill_isCooldownTemp ? orig_skill_isCooldownTemp(self) : false;
}

static void hook_skill_updateAutoSkill(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modMana) {
        SafeWriteI32(self, g_offSkillManaUse, 0);
    }
    if (g_modNoSkillCD) {
        SafeWriteI32(self, g_offSkillCooldown, 0);
        SafeWriteI32(self, g_offSkillTimeTemp, 0);
    }
    if (orig_skill_updateAutoSkill) orig_skill_updateAutoSkill(self);
}

static void hook_skill_fixUpdateCharSkill(void *self) {
    __sync_fetch_and_add(&g_hitCount, 1);
    if (g_modNoSkillCD || g_modSpeed) {
        SafeWriteI32(self, g_offSkillCooldown, 0);
        SafeWriteI32(self, g_offSkillTimeTemp, 0);
    }
    if (orig_skill_fixUpdateCharSkill) orig_skill_fixUpdateCharSkill(self);
}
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

static void RunAutoUpdateAndHook(void) {
    ProbeHookEngine();

#if !ENABLE_SAFE_HOOKS
    if (g_base == 0) g_base = DetectGameBase();
    g_hookedTotal = 0;
    g_hookAttemptCount = 19;
    g_runtimeReportStr = [NSString stringWithFormat:@"UI Mode (Base: %@ 0x%lx) | %@",
                          g_baseNameStr, (unsigned long)g_base, g_probeStatusStr];
    g_rvaLogStr = [NSString stringWithFormat:@"%@\n%@\nENABLE_SAFE_HOOKS = 0", g_probeStatusStr, g_loadedHookImgsStr];
#else
    if (g_base == 0) {
        g_base = DetectGameBase();
    }
    if (g_base == 0) {
        g_runtimeReportStr = [NSString stringWithFormat:@"Base = 0x0 | %@", g_probeStatusStr];
        g_rvaLogStr = [NSString stringWithFormat:@"%@\n%@\nKhông tìm thấy base.", g_probeStatusStr, g_loadedHookImgsStr];
        return;
    }

    uint64_t effectiveTextSize = (g_textSize > 0) ? g_textSize : EXPECTED_TEXT_SIZE;

    AutoRvaSlot slots[] = {
        { "cSetHP",   @"cSetHP",   DEF_RVA_CHAR_SET_HP,           0, NO, NULL,             NULL,              0,                        (void *)hook_char_setHP,               (void **)&orig_char_setHP,               NO },
        { "cGetHP",   @"cGetHP",   DEF_RVA_CHAR_GET_HP,           0, NO, NULL,             NULL,              0,                        (void *)hook_char_getHP,               (void **)&orig_char_getHP,               NO },
        { "cMaxHP",   @"cMaxHP",   DEF_RVA_CHAR_GET_MAX_HP,       0, NO, NULL,             NULL,              0,                        (void *)hook_char_getMaxHP,            (void **)&orig_char_getMaxHP,            NO },
        { "cInjArg",  @"cInjArg",  DEF_RVA_CHAR_DO_INJURE_ARGS,   0, NO, NULL,             NULL,              0,                        (void *)hook_char_doInjureArgs,        (void **)&orig_char_doInjureArgs,        NO },
        { "cInj0",    @"cInj0",    DEF_RVA_CHAR_DO_INJURE_0,      0, NO, NULL,             NULL,              0,                        (void *)hook_char_doInjure0,           (void **)&orig_char_doInjure0,           NO },
        { "cSetInj",  @"cSetInj",  DEF_RVA_CHAR_SET_INJURE,       0, NO, NULL,             NULL,              0,                        (void *)hook_char_setInjure,           (void **)&orig_char_setInjure,           NO },
        { "cSetMP",   @"cSetMP",   DEF_RVA_CHAR_SET_MP,           0, NO, NULL,             NULL,              0,                        (void *)hook_char_setMP,               (void **)&orig_char_setMP,               NO },
        { "mGetHP",   @"mGetHP",   DEF_RVA_MOB_GET_HP,            0, NO, NULL,             NULL,              0,                        (void *)hook_mob_getHP,                (void **)&orig_mob_getHP,                NO },
        { "mMaxHP",   @"mMaxHP",   DEF_RVA_MOB_GET_MAX_HP,        0, NO, NULL,             NULL,              0,                        (void *)hook_mob_getMaxHP,            (void **)&orig_mob_getMaxHP,            NO },
        { "mStatus",  @"mStatus",  DEF_RVA_MOB_GET_STATUS,        0, NO, kSigMobGetStatus, kMaskMobGetStatus, sizeof(kSigMobGetStatus),  (void *)hook_mob_getStatus,             (void **)&orig_mob_getStatus,             NO },
        { "mUpd",     @"mUpd",     DEF_RVA_MOB_UPDATE,            0, NO, kSigMobUpdate,    kMaskMobUpdate,    sizeof(kSigMobUpdate),     (void *)hook_mob_update,                (void **)&orig_mob_update,                NO },
        { "mUpdDmg",  @"mUpdDmg",  DEF_RVA_MOB_UPDATE_DAMAGE,     0, NO, NULL,             NULL,              0,                        (void *)hook_mob_updateDamage,        (void **)&orig_mob_updateDamage,        NO },
        { "mUpdAtk",  @"mUpdAtk",  DEF_RVA_MOB_UPDATE_ATK,        0, NO, NULL,             NULL,              0,                        (void *)hook_mob_updateMonsterAttack, (void **)&orig_mob_updateMonsterAttack, NO },
        { "dart1",    @"dart1",    DEF_RVA_DART_ADD_1,            0, NO, NULL,             NULL,              0,                        (void *)hook_dart_add1,               (void **)&orig_dart_add1,               NO },
        { "dart2",    @"dart2",    DEF_RVA_DART_ADD_2,            0, NO, NULL,             NULL,              0,                        (void *)hook_dart_add2,               (void **)&orig_dart_add2,               NO },
        { "skCD",     @"skCD",     DEF_RVA_SKILL_IS_COOLDOWN,     0, NO, NULL,             NULL,              0,                        (void *)hook_skill_isCooldown,        (void **)&orig_skill_isCooldown,        NO },
        { "skCDTmp",  @"skCDTmp",  DEF_RVA_SKILL_IS_CD_TEMP,      0, NO, NULL,             NULL,              0,                        (void *)hook_skill_isCooldownTemp,    (void **)&orig_skill_isCooldownTemp,    NO },
        { "skAuto",   @"skAuto",   DEF_RVA_SKILL_UPDATE_AUTO,     0, NO, NULL,             NULL,              0,                        (void *)hook_skill_updateAutoSkill,   (void **)&orig_skill_updateAutoSkill,   NO },
        { "skFix",    @"skFix",    DEF_RVA_SKILL_FIX_UPDATE_CHAR, 0, NO, NULL,             NULL,              0,                        (void *)hook_skill_fixUpdateCharSkill,(void **)&orig_skill_fixUpdateCharSkill, NO },
    };

    size_t count = sizeof(slots) / sizeof(slots[0]);
    g_hookAttemptCount = (int)count;
    int hookedNow = 0;
    int autoFoundNow = 0;

    NSMutableString *logBuilder = [NSMutableString string];
    [logBuilder appendFormat:@"Mod: %@ (#%d) | Base: 0x%lx\n%@ | OffCal: %d\n%@\n",
     g_baseNameStr, g_baseImageIndex, (unsigned long)g_base, g_probeStatusStr, g_autoUpdatedFieldCount, g_loadedHookImgsStr];

    for (size_t i = 0; i < count; i++) {
        uint64_t scannedRva = ScanSignatureInIl2Cpp(g_base, effectiveTextSize, slots[i].sig, slots[i].mask, slots[i].sigLen, slots[i].defaultRva);
        if (scannedRva != 0) {
            slots[i].resolvedRva = scannedRva;
            slots[i].foundBySig = YES;
            autoFoundNow++;
        } else {
            slots[i].resolvedRva = slots[i].defaultRva;
            slots[i].foundBySig = NO;
        }

        uintptr_t targetAddr = g_base + (uintptr_t)slots[i].resolvedRva;
        BOOL inRange = (slots[i].resolvedRva < effectiveTextSize);
        vm_prot_t prot = 0;
        BOOL hasRegion = QueryRegionProt(targetAddr, &prot);
        NSString *protStr = hasRegion ? FormatProtString(prot) : @"err";

        if (inRange && *slots[i].origFn == NULL && slots[i].resolvedRva != 0) {
            InvokeHookFunction((void *)targetAddr, slots[i].hookFn, slots[i].origFn);
        }
        if (*slots[i].origFn != NULL) {
            slots[i].hookedOk = YES;
            hookedNow++;
        }

        NSString *srcTag = slots[i].foundBySig ? @"AUTO" : @"DEF";
        NSString *stateTag = slots[i].hookedOk ? @"OK" : (inRange ? @"FAIL/0" : @"OUT");
        [logBuilder appendFormat:@"• %@ [%@/%@/%@] 0x%llx: %@\n",
         slots[i].label,
         srcTag,
         @"il2cpp",
         protStr,
         (unsigned long long)slots[i].resolvedRva,
         stateTag];
    }

    g_autoFoundRvaCount = autoFoundNow;
    g_hookedTotal = hookedNow;
    g_rvaLogStr = [logBuilder copy];
    g_runtimeReportStr = [NSString stringWithFormat:@"Base: 0x%lx | AutoRVA: %d | Hook OK: %d/%d",
                          (unsigned long)g_base, g_autoFoundRvaCount, g_hookedTotal, g_hookAttemptCount];
#endif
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
// 5. GIAO DIỆN EMPTY MOD (ĐEN PHỐI TÍM, NÚT M ĐEN CHỮ TRẮNG, CÓ NÚT X TẮT)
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
    self.rvaLogLabel.font = [UIFont monospacedSystemFontOfSize:7.2 weight:UIFontWeightRegular];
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
    RunAutoUpdateAndHook();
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
                RunAutoUpdateAndHook();
            });
        }];
    }
}
