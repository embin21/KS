#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <substrate.h>
#import <mach-o/dyld.h>
#import <string.h>
#import <stdint.h>
#import <stdbool.h>

// ==========================================
// 1. CẤU HÌNH RVA & FIELD OFFSET
// ==========================================
static uintptr_t g_base = 0;

// --- Cụm 1: Sát thương, mục tiêu & tấn công quái ---
#define FIELD_C1_DAME            0x88       // Giá trị sát thương
#define FIELD_C1_DAME_MP         0x8C       // Giá trị sát thương MP
#define FIELD_C1_DAMAGE_BY       0x170      // Nhân vật gây sát thương
#define FIELD_C1_DAMAGE_THEN_DIE 0x178      // Cờ liên quan sát thương & trạng thái chết

#define RVA_C1_UPDATE_MON_ATK    0x173CC14  // updateMonsterAttack()
#define RVA_C1_UPDATE_DAMAGE     0x173F3B4  // updateDamage()
#define RVA_C1_SET_ATK_CHAR      0x173F87C  // setAttack(Char)
#define RVA_C1_SET_ATK_BUNHIN    0x173F8A4  // setAttack(BuNhin)
#define RVA_C1_ATK_OTHER_MON     0x1741D50  // attackOtherMonster(MonsterGame)
#define RVA_C1_SET_TYPE_ATK      0x1741D58  // setTypeAtk(...)
#define RVA_C1_ATK_IN_RANGE      0x1741D68  // attackOtherInRange()

// --- Cụm 2: Danh sách mục tiêu, animation & nhận sát thương ---
#define FIELD_C2_CURRENT_ATK     0x6C       // currentAttack
#define FIELD_C2_DAME            0x70       // dame
#define FIELD_C2_MON_FOCUS       0x1F8      // monsterFocus
#define FIELD_C2_LIST_ATK_MON    0x228      // listAttactMonster
#define FIELD_C2_LIST_MON_FOCUS  0x3F8      // listMonsterFocus

#define RVA_C2_SET_ATK           0x169B96C  // setAttack()
#define RVA_C2_PLAY_ANIM_ATK     0x169F8D0  // playAnimAttack()
#define RVA_C2_SET_LIST_FOCUS    0x169F994  // setListFocusAttack()
#define RVA_C2_DO_INJURE_0       0x16AB540  // doInjure()
#define RVA_C2_DO_INJURE_ARGS    0x16AF6B4  // doInjure(...)
#define RVA_C2_SET_INJURE        0x16AF9E8  // setInjure()

// --- Cụm 3: Thông tin đòn đánh / Dart / Mob ---
#define FIELD_C3_DAME            0x34       // dame
#define FIELD_C3_DAME_MP         0x38       // dameMp
#define FIELD_C3_TYPE_ATT        0x3C       // typeAtt
#define FIELD_C3_OBJ_C           0x40       // c (mObj)
#define FIELD_C3_IS_BOSS         0x50       // isBoss
#define FIELD_C3_MOB_TEMPLATE    0x58       // mobTemplate

#define RVA_C3_ADD_DART          0x160B104  // addMonsterDart(...)
#define RVA_C3_CTOR_DAME         0x160B2DC  // Constructor nhận dame, dameMp
#define RVA_C3_ADD_DART_OVL      0x160B5E8  // addMonsterDart(...) overload
#define RVA_C3_UPDATE            0x160BAA4  // update()
#define RVA_C3_TICK              0x160C610  // tick(int)

// --- Cụm 4: HP, trạng thái bị thương & hiệu ứng trúng đòn ---
#define RVA_C4_GET_HP            0x16C60E8  // getHP()
#define RVA_C4_GET_MAX_HP        0x16C60F0  // getMaxHP()
#define RVA_C4_ADD_EFF_HIT       0x16C6100  // addEffHit()
#define RVA_C4_SET_INJURE        0x16C6104  // setInjure()
#define RVA_C4_DO_INJURE         0x16C6124  // doInjure(...)

// ==========================================
// 2. TRẠNG THÁI MOD TRÊN MAINPAGE
// ==========================================
static BOOL g_modDamageBoost = NO;   // Buff dame / dameMp / updateDamage
static BOOL g_modAutoAttack    = NO;   // Hỗ trợ tấn công quái & phạm vi
static BOOL g_modGodInjure     = NO;   // Chặn nhận sát thương / giữ HP
static BOOL g_modDartTick      = NO;   // Xử lý dart / update / tick

static volatile int32_t g_cntC1 = 0;
static volatile int32_t g_cntC2 = 0;
static volatile int32_t g_cntC3 = 0;
static volatile int32_t g_cntC4 = 0;

static inline bool IsValidPtr(void *p) {
    uintptr_t addr = (uintptr_t)p;
    return (addr >= 0x100000000ULL && addr < 0x2000000000ULL);
}

static void ApplyDamageBoostFields(void *inst) {
    if (!g_modDamageBoost || !IsValidPtr(inst)) return;
    // Ghi tăng giá trị sát thương tại các offset field đã khai báo (dùng an toàn khi kiểm tra con trỏ)
    int32_t *dame88 = (int32_t *)((uintptr_t)inst + FIELD_C1_DAME);
    int32_t *dameMp8C = (int32_t *)((uintptr_t)inst + FIELD_C1_DAME_MP);
    if (*dame88 > 0 && *dame88 < 10000000) *dame88 = (*dame88) * 5;
    if (*dameMp8C > 0 && *dameMp8C < 10000000) *dameMp8C = (*dameMp8C) * 5;
}

// ==========================================
// 3. ĐỊNH NGHĨA HOOK CHO CÁC CỤM HÀM
// ==========================================
// --- Cụm 1 ---
static void (*orig_c1_updateMonsterAttack)(void *self);
static void hook_c1_updateMonsterAttack(void *self) {
    __sync_fetch_and_add(&g_cntC1, 1);
    if (g_modDamageBoost) ApplyDamageBoostFields(self);
    orig_c1_updateMonsterAttack(self);
}

static void (*orig_c1_updateDamage)(void *self);
static void hook_c1_updateDamage(void *self) {
    __sync_fetch_and_add(&g_cntC1, 1);
    if (g_modDamageBoost) ApplyDamageBoostFields(self);
    orig_c1_updateDamage(self);
}

static void (*orig_c1_setAttackChar)(void *self, void *target);
static void hook_c1_setAttackChar(void *self, void *target) {
    __sync_fetch_and_add(&g_cntC1, 1);
    orig_c1_setAttackChar(self, target);
}

static void (*orig_c1_setAttackBuNhin)(void *self, void *target);
static void hook_c1_setAttackBuNhin(void *self, void *target) {
    __sync_fetch_and_add(&g_cntC1, 1);
    orig_c1_setAttackBuNhin(self, target);
}

static void (*orig_c1_attackOtherMonster)(void *self, void *mob);
static void hook_c1_attackOtherMonster(void *self, void *mob) {
    __sync_fetch_and_add(&g_cntC1, 1);
    if (g_modDamageBoost) ApplyDamageBoostFields(self);
    orig_c1_attackOtherMonster(self, mob);
}

static void (*orig_c1_setTypeAtk)(void *self, void *a1, void *a2);
static void hook_c1_setTypeAtk(void *self, void *a1, void *a2) {
    __sync_fetch_and_add(&g_cntC1, 1);
    orig_c1_setTypeAtk(self, a1, a2);
}

static void (*orig_c1_attackOtherInRange)(void *self);
static void hook_c1_attackOtherInRange(void *self) {
    __sync_fetch_and_add(&g_cntC1, 1);
    if (g_modDamageBoost) ApplyDamageBoostFields(self);
    orig_c1_attackOtherInRange(self);
}

// --- Cụm 2 ---
static void (*orig_c2_setAttack)(void *self);
static void hook_c2_setAttack(void *self) {
    __sync_fetch_and_add(&g_cntC2, 1);
    orig_c2_setAttack(self);
}

static void (*orig_c2_playAnimAttack)(void *self);
static void hook_c2_playAnimAttack(void *self) {
    __sync_fetch_and_add(&g_cntC2, 1);
    orig_c2_playAnimAttack(self);
}

static void (*orig_c2_setListFocusAttack)(void *self);
static void hook_c2_setListFocusAttack(void *self) {
    __sync_fetch_and_add(&g_cntC2, 1);
    orig_c2_setListFocusAttack(self);
}

static void (*orig_c2_doInjure0)(void *self);
static void hook_c2_doInjure0(void *self) {
    __sync_fetch_and_add(&g_cntC2, 1);
    if (g_modGodInjure) return;
    orig_c2_doInjure0(self);
}

static void (*orig_c2_doInjureArgs)(void *self, void *a1, void *a2, void *a3);
static void hook_c2_doInjureArgs(void *self, void *a1, void *a2, void *a3) {
    __sync_fetch_and_add(&g_cntC2, 1);
    if (g_modGodInjure) return;
    orig_c2_doInjureArgs(self, a1, a2, a3);
}

static void (*orig_c2_setInjure)(void *self);
static void hook_c2_setInjure(void *self) {
    __sync_fetch_and_add(&g_cntC2, 1);
    if (g_modGodInjure) return;
    orig_c2_setInjure(self);
}

// --- Cụm 3 ---
static void (*orig_c3_addMonsterDart)(void *self, void *a1, void *a2, void *a3);
static void hook_c3_addMonsterDart(void *self, void *a1, void *a2, void *a3) {
    __sync_fetch_and_add(&g_cntC3, 1);
    orig_c3_addMonsterDart(self, a1, a2, a3);
}

static void (*orig_c3_ctorDame)(void *self, void *a1, void *a2, void *a3);
static void hook_c3_ctorDame(void *self, void *a1, void *a2, void *a3) {
    __sync_fetch_and_add(&g_cntC3, 1);
    orig_c3_ctorDame(self, a1, a2, a3);
}

static void (*orig_c3_addMonsterDartOvl)(void *self, void *a1, void *a2, void *a3, void *a4);
static void hook_c3_addMonsterDartOvl(void *self, void *a1, void *a2, void *a3, void *a4) {
    __sync_fetch_and_add(&g_cntC3, 1);
    orig_c3_addMonsterDartOvl(self, a1, a2, a3, a4);
}

static void (*orig_c3_update)(void *self);
static void hook_c3_update(void *self) {
    __sync_fetch_and_add(&g_cntC3, 1);
    orig_c3_update(self);
}

static void (*orig_c3_tick)(void *self, int32_t v);
static void hook_c3_tick(void *self, int32_t v) {
    __sync_fetch_and_add(&g_cntC3, 1);
    orig_c3_tick(self, v);
}

// --- Cụm 4 ---
static int32_t (*orig_c4_getHP)(void *self);
static int32_t hook_c4_getHP(void *self) {
    __sync_fetch_and_add(&g_cntC4, 1);
    int32_t hp = orig_c4_getHP(self);
    if (g_modGodInjure && hp <= 0) return 1;
    return hp;
}

static int32_t (*orig_c4_getMaxHP)(void *self);
static int32_t hook_c4_getMaxHP(void *self) {
    __sync_fetch_and_add(&g_cntC4, 1);
    return orig_c4_getMaxHP(self);
}

static void (*orig_c4_addEffHit)(void *self);
static void hook_c4_addEffHit(void *self) {
    __sync_fetch_and_add(&g_cntC4, 1);
    if (g_modGodInjure) return;
    orig_c4_addEffHit(self);
}

static void (*orig_c4_setInjure)(void *self);
static void hook_c4_setInjure(void *self) {
    __sync_fetch_and_add(&g_cntC4, 1);
    if (g_modGodInjure) return;
    orig_c4_setInjure(self);
}

static void (*orig_c4_doInjure)(void *self, void *a1, void *a2, void *a3);
static void hook_c4_doInjure(void *self, void *a1, void *a2, void *a3) {
    __sync_fetch_and_add(&g_cntC4, 1);
    if (g_modGodInjure) return;
    orig_c4_doInjure(self, a1, a2, a3);
}

#define HOOK_RVA(rva, hookFn, origFn) do { \
    if ((rva) != 0) { \
        MSHookFunction((void *)(g_base + (rva)), (void *)(hookFn), (void **)&(origFn)); \
    } \
} while (0)

static uintptr_t ResolveTargetBase(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "UnityFramework")) {
            return (uintptr_t)_dyld_get_image_header(i);
        }
    }
    return (uintptr_t)_dyld_get_image_header(0);
}

static void InstallAllHooks(void) {
    if (g_base != 0) return;
    g_base = ResolveTargetBase();
    if (g_base == 0) {
        NSLog(@"[EMPTY MOD] Khong tim thay base image!");
        return;
    }

    // Cụm 1
    HOOK_RVA(RVA_C1_UPDATE_MON_ATK, hook_c1_updateMonsterAttack, orig_c1_updateMonsterAttack);
    HOOK_RVA(RVA_C1_UPDATE_DAMAGE,    hook_c1_updateDamage,        orig_c1_updateDamage);
    HOOK_RVA(RVA_C1_SET_ATK_CHAR,    hook_c1_setAttackChar,       orig_c1_setAttackChar);
    HOOK_RVA(RVA_C1_SET_ATK_BUNHIN,  hook_c1_setAttackBuNhin,     orig_c1_setAttackBuNhin);
    HOOK_RVA(RVA_C1_ATK_OTHER_MON,   hook_c1_attackOtherMonster,  orig_c1_attackOtherMonster);
    HOOK_RVA(RVA_C1_SET_TYPE_ATK,    hook_c1_setTypeAtk,          orig_c1_setTypeAtk);
    HOOK_RVA(RVA_C1_ATK_IN_RANGE,    hook_c1_attackOtherInRange,  orig_c1_attackOtherInRange);

    // Cụm 2
    HOOK_RVA(RVA_C2_SET_ATK,         hook_c2_setAttack,           orig_c2_setAttack);
    HOOK_RVA(RVA_C2_PLAY_ANIM_ATK,   hook_c2_playAnimAttack,      orig_c2_playAnimAttack);
    HOOK_RVA(RVA_C2_SET_LIST_FOCUS,  hook_c2_setListFocusAttack,  orig_c2_setListFocusAttack);
    HOOK_RVA(RVA_C2_DO_INJURE_0,     hook_c2_doInjure0,           orig_c2_doInjure0);
    HOOK_RVA(RVA_C2_DO_INJURE_ARGS,  hook_c2_doInjureArgs,        orig_c2_doInjureArgs);
    HOOK_RVA(RVA_C2_SET_INJURE,      hook_c2_setInjure,           orig_c2_setInjure);

    // Cụm 3
    HOOK_RVA(RVA_C3_ADD_DART,        hook_c3_addMonsterDart,      orig_c3_addMonsterDart);
    HOOK_RVA(RVA_C3_CTOR_DAME,       hook_c3_ctorDame,            orig_c3_ctorDame);
    HOOK_RVA(RVA_C3_ADD_DART_OVL,    hook_c3_addMonsterDartOvl,   orig_c3_addMonsterDartOvl);
    HOOK_RVA(RVA_C3_UPDATE,          hook_c3_update,              orig_c3_update);
    HOOK_RVA(RVA_C3_TICK,            hook_c3_tick,                orig_c3_tick);

    // Cụm 4
    HOOK_RVA(RVA_C4_GET_HP,          hook_c4_getHP,               orig_c4_getHP);
    HOOK_RVA(RVA_C4_GET_MAX_HP,      hook_c4_getMaxHP,            orig_c4_getMaxHP);
    HOOK_RVA(RVA_C4_ADD_EFF_HIT,     hook_c4_addEffHit,           orig_c4_addEffHit);
    HOOK_RVA(RVA_C4_SET_INJURE,      hook_c4_setInjure,           orig_c4_setInjure);
    HOOK_RVA(RVA_C4_DO_INJURE,       hook_c4_doInjure,            orig_c4_doInjure);

    NSLog(@"[EMPTY MOD] Da cai hook xong tai base: 0x%lx", (unsigned long)g_base);
}

// ==========================================
// 4. MENU XUYÊN CHẠM - CHỈ GIỮ MAINPAGE (EMPTY MOD)
// ==========================================
@interface EmptyModRootVC : UIViewController @end
@implementation EmptyModRootVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }
- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation { return UIInterfaceOrientationLandscapeRight; }
@end

@interface PassthroughWindow : UIWindow @end
@implementation PassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

@interface EmptyModMenu : NSObject
@property (nonatomic, strong) PassthroughWindow *win;
@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) UIView *mainpage;
@property (nonatomic, strong) UILabel *statusLabel;
+ (instancetype)shared;
- (void)setup;
@end

@implementation EmptyModMenu

+ (instancetype)shared {
    static EmptyModMenu *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[EmptyModMenu alloc] init];
    });
    return inst;
}

- (UIWindowScene *)activeScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive &&
            [scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (CGRect)landscapeBounds {
    CGRect b = [UIScreen mainScreen].bounds;
    if (b.size.width < b.size.height) {
        CGFloat t = b.size.width;
        b.size.width = b.size.height;
        b.size.height = t;
    }
    return b;
}

- (void)setup {
    if (self.win) return;

    CGRect bounds = [self landscapeBounds];
    UIWindowScene *scene = [self activeScene];
    if (scene) {
        self.win = [[PassthroughWindow alloc] initWithWindowScene:scene];
    } else {
        self.win = [[PassthroughWindow alloc] initWithFrame:bounds];
    }

    self.win.windowLevel = UIWindowLevelAlert + 100;
    self.win.backgroundColor = [UIColor clearColor];

    EmptyModRootVC *rootVC = [[EmptyModRootVC alloc] init];
    rootVC.view.frame = bounds;
    rootVC.view.backgroundColor = [UIColor clearColor];
    self.win.rootViewController = rootVC;

    // Nút nổi EMPTY MOD kéo thả được
    self.fab = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fab.frame = CGRectMake(20, 80, 74, 38);
    self.fab.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.82];
    self.fab.layer.cornerRadius = 19.0;
    self.fab.layer.borderWidth = 1.2;
    self.fab.layer.borderColor = [UIColor systemGreenColor].CGColor;
    [self.fab setTitle:@"EMPTY MOD" forState:UIControlStateNormal];
    [self.fab setTitleColor:[UIColor systemGreenColor] forState:UIControlStateNormal];
    self.fab.titleLabel.font = [UIFont boldSystemFontOfSize:10];
    [self.fab addTarget:self action:@selector(toggleMainpage) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *panFab = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanFab:)];
    [self.fab addGestureRecognizer:panFab];
    [rootVC.view addSubview:self.fab];

    // Mainpage duy nhất chứa các nút chức năng mod
    self.mainpage = [[UIView alloc] initWithFrame:CGRectMake(104, 60, 270, 225)];
    self.mainpage.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.11 alpha:0.94];
    self.mainpage.layer.cornerRadius = 12.0;
    self.mainpage.layer.borderWidth = 1.0;
    self.mainpage.layer.borderColor = [UIColor darkGrayColor].CGColor;
    self.mainpage.hidden = YES;
    [rootVC.view addSubview:self.mainpage];

    UILabel *header = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, 246, 22)];
    header.text = @"EMPTY MOD";
    header.textColor = [UIColor systemGreenColor];
    header.font = [UIFont boldSystemFontOfSize:14];
    header.textAlignment = NSTextAlignmentCenter;
    [self.mainpage addSubview:header];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(12, 30, 246, 18)];
    self.statusLabel.text = @"C1:0 | C2:0 | C3:0 | C4:0";
    self.statusLabel.textColor = [UIColor lightGrayColor];
    self.statusLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    self.statusLabel.textAlignment = NSTextAlignmentCenter;
    [self.mainpage addSubview:self.statusLabel];

    [self addModRow:@"Mod Dame / updateDamage" y:56 tag:1];
    [self addModRow:@"Mod Attack / InRange"     y:94 tag:2];
    [self addModRow:@"Mod God / doInjure / HP"  y:132 tag:3];
    [self addModRow:@"Mod Dart / Update / Tick" y:170 tag:4];

    self.win.hidden = NO;

    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer * _Nonnull timer) {
        if (!self.mainpage.hidden) {
            self.statusLabel.text = [NSString stringWithFormat:@"C1:%d | C2:%d | C3:%d | C4:%d",
                                     g_cntC1, g_cntC2, g_cntC3, g_cntC4];
        }
    }];
}

- (void)addModRow:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(14, y, 190, 30)];
    lbl.text = title;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:12];
    [self.mainpage addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
    sw.center = CGPointMake(234, y + 15);
    sw.tag = tag;
    sw.transform = CGAffineTransformMakeScale(0.78, 0.78);
    [sw addTarget:self action:@selector(onToggleMod:) forControlEvents:UIControlEventValueChanged];
    [self.mainpage addSubview:sw];
}

- (void)toggleMainpage {
    self.mainpage.hidden = !self.mainpage.hidden;
}

- (void)handlePanFab:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self.win];
    self.fab.center = CGPointMake(self.fab.center.x + delta.x, self.fab.center.y + delta.y);
    [pan setTranslation:CGPointZero inView:self.win];
}

- (void)onToggleMod:(UISwitch *)sender {
    switch (sender.tag) {
        case 1: g_modDamageBoost = sender.isOn; break;
        case 2: g_modAutoAttack    = sender.isOn; break;
        case 3: g_modGodInjure     = sender.isOn; break;
        case 4: g_modDartTick      = sender.isOn; break;
        default: break;
    }
}

@end

// ==========================================
// 5. KHỞI TẠO
// ==========================================
%ctor {
    @autoreleasepool {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[EmptyModMenu shared] setup];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            InstallAllHooks();
        });
    }
}
