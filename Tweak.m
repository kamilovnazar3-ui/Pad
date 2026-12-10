// Tweak.m — кастомный сенсорный оверлей для GTA 4 (iOS, arm64, ARC, iOS 15+)
// Сборка: -fobjc-arc -miphoneos-version-min=15.0 -weak_framework GameController

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

// Apple-контроллер падает на Menu/Options/L3/R3 в cfg.elements.
// 0 = безопасный набор (по умолчанию). 1 = пробуем расширенный, при исключении откат на безопасный.
#define TRY_EXTENDED_ELEMENTS 0

static NSString *const kLayoutKey = @"PadLayoutV2";

@class PadItem, PadPassView;
static PadPassView *gRoot;
static UIView *gPanel;
static BOOL gEdit;
static PadItem *gSel;

static GCVirtualController *gVC;
static GCExtendedGamepad *gPad;
static BOOL gRegistered;

static NSObject *gLock;
static NSMutableDictionary<NSString *, NSNumber *> *gState;  // значения-подмены по ключам
static NSMutableDictionary<NSString *, id> *gElems;          // ключ -> элемент GC
static NSMapTable *gElemKeys;                                // элемент -> ключ (по указателю)

#pragma mark - Подмена value / isPressed

static float (*o_btnValue)(id, SEL);
static BOOL (*o_btnPressed)(id, SEL);
static float (*o_axisValue)(id, SEL);

static NSNumber *Override(id el) {
    @synchronized (gLock) {
        NSString *k = [gElemKeys objectForKey:el];
        return k ? gState[k] : nil;
    }
}
static float h_btnValue(id self, SEL _cmd) {
    NSNumber *n = Override(self);
    return n ? n.floatValue : o_btnValue(self, _cmd);
}
static BOOL h_btnPressed(id self, SEL _cmd) {
    NSNumber *n = Override(self);
    return n ? (n.floatValue >= 0.5f) : o_btnPressed(self, _cmd);
}
static float h_axisValue(id self, SEL _cmd) {
    NSNumber *n = Override(self);
    return n ? n.floatValue : o_axisValue(self, _cmd);
}

static void HookMethod(Class c, SEL s, IMP newImp, IMP *orig) {
    Method m = class_getInstanceMethod(c, s);
    if (!m) return;
    IMP cur = method_getImplementation(m);
    if (cur == newImp) return;
    if (*orig && *orig != cur) {
        NSLog(@"[Pad] skip hook %@ on %@ (other original IMP)", NSStringFromSelector(s), NSStringFromClass(c));
        return;
    }
    *orig = cur;
    method_setImplementation(m, newImp);
}

static void Reg(NSString *key, id el) {
    if (!el) { NSLog(@"[Pad] element %@ is nil on this controller", key); return; }
    @synchronized (gLock) {
        gElems[key] = el;
        [gElemKeys setObject:key forKey:el];
    }
    Class c = [el class];
    if ([el isKindOfClass:[GCControllerButtonInput class]]) {
        HookMethod(c, @selector(value), (IMP)h_btnValue, (IMP *)&o_btnValue);
        HookMethod(c, @selector(isPressed), (IMP)h_btnPressed, (IMP *)&o_btnPressed);
    } else if ([el isKindOfClass:[GCControllerAxisInput class]]) {
        HookMethod(c, @selector(value), (IMP)h_axisValue, (IMP *)&o_axisValue);
    }
}

static void TryRegister(void) {
    if (gRegistered || !gVC) return;
    GCExtendedGamepad *p = gVC.controller.extendedGamepad;
    if (!p) return;
    gPad = p;
    Reg(@"A", p.buttonA); Reg(@"B", p.buttonB); Reg(@"X", p.buttonX); Reg(@"Y", p.buttonY);
    Reg(@"L1", p.leftShoulder); Reg(@"R1", p.rightShoulder);
    Reg(@"L2", p.leftTrigger);  Reg(@"R2", p.rightTrigger);
    Reg(@"L3", p.leftThumbstickButton); Reg(@"R3", p.rightThumbstickButton);
    Reg(@"MENU", p.buttonMenu); Reg(@"OPT", p.buttonOptions);
    Reg(@"DU", p.dpad.up); Reg(@"DD", p.dpad.down); Reg(@"DL", p.dpad.left); Reg(@"DR", p.dpad.right);
    Reg(@"DPX", p.dpad.xAxis); Reg(@"DPY", p.dpad.yAxis);
    Reg(@"LSX", p.leftThumbstick.xAxis);  Reg(@"LSY", p.leftThumbstick.yAxis);
    Reg(@"RSX", p.rightThumbstick.xAxis); Reg(@"RSY", p.rightThumbstick.yAxis);
    Reg(@"LU", p.leftThumbstick.up);  Reg(@"LD", p.leftThumbstick.down);
    Reg(@"LL", p.leftThumbstick.left); Reg(@"LR", p.leftThumbstick.right);
    Reg(@"RU", p.rightThumbstick.up);  Reg(@"RD", p.rightThumbstick.down);
    Reg(@"RL", p.rightThumbstick.left); Reg(@"RR", p.rightThumbstick.right);
    gRegistered = YES;
    NSLog(@"[Pad] gamepad elements registered");
}

#pragma mark - Состояние и принудительный вызов коллбэков

static id ElemFor(NSString *k) { @synchronized (gLock) { return gElems[k]; } }
static float StateVal(NSString *k) { @synchronized (gLock) { return gState[k].floatValue; } }
static float SetState(NSString *k, float v) {
    @synchronized (gLock) {
        NSNumber *o = gState[k];
        gState[k] = @(v);
        return o ? o.floatValue : 0.0f;
    }
}

static void FirePad(GCControllerElement *el) {
    GCExtendedGamepad *p = gPad;
    if (p && p.valueChangedHandler) p.valueChangedHandler(p, el);
}

static void FireKey(NSString *k, float old, float v) {
    if (old == v) return;
    id el = ElemFor(k);
    if (!el) return;
    if ([el isKindOfClass:[GCControllerButtonInput class]]) {
        GCControllerButtonInput *b = el;
        BOOL pr = v >= 0.5f, was = old >= 0.5f;
        if (b.valueChangedHandler) b.valueChangedHandler(b, v, pr);
        if (pr != was && b.pressedChangedHandler) b.pressedChangedHandler(b, v, pr);
        FirePad(b);
    } else if ([el isKindOfClass:[GCControllerAxisInput class]]) {
        GCControllerAxisInput *a = el;
        if (a.valueChangedHandler) a.valueChangedHandler(a, v);
        FirePad(a);
    }
}

static void PadSetStick(BOOL left, float x, float y) {
    NSString *p = left ? @"L" : @"R";
    NSArray<NSString *> *ks = @[[p stringByAppendingString:@"SX"], [p stringByAppendingString:@"SY"],
                                [p stringByAppendingString:@"U"],  [p stringByAppendingString:@"D"],
                                [p stringByAppendingString:@"L"],  [p stringByAppendingString:@"R"]];
    float vs[6] = { x, y, fmaxf(0, y), fmaxf(0, -y), fmaxf(0, -x), fmaxf(0, x) };
    float olds[6];
    for (int i = 0; i < 6; i++) olds[i] = SetState(ks[i], vs[i]);
    for (int i = 0; i < 6; i++) FireKey(ks[i], olds[i], vs[i]);
    if (olds[0] != x || olds[1] != y) {
        GCControllerDirectionPad *d = left ? gPad.leftThumbstick : gPad.rightThumbstick;
        if (d && d.valueChangedHandler) d.valueChangedHandler(d, x, y);
        if (d) FirePad(d);
    }
}

static void PadSetButton(NSString *key, float v) {
    float o = SetState(key, v);
    FireKey(key, o, v);
    if ([@[@"DU", @"DD", @"DL", @"DR"] containsObject:key]) {
        float x = StateVal(@"DR") - StateVal(@"DL");
        float y = StateVal(@"DU") - StateVal(@"DD");
        float ox = SetState(@"DPX", x), oy = SetState(@"DPY", y);
        FireKey(@"DPX", ox, x);
        FireKey(@"DPY", oy, y);
        if (ox != x || oy != y) {
            GCControllerDirectionPad *d = gPad.dpad;
            if (d && d.valueChangedHandler) d.valueChangedHandler(d, x, y);
            if (d) FirePad(d);
        }
    }
}

#pragma mark - Данные раскладки

static NSArray<NSString *> *AllKeys(void) {
    return @[@"A", @"B", @"X", @"Y", @"L1", @"R1", @"L2", @"R2", @"L3", @"R3",
             @"MENU", @"OPT", @"DU", @"DD", @"DL", @"DR", @"LS", @"RS"];
}
static NSString *PadLabel(NSString *k) {
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        m = @{@"DU": @"▲", @"DD": @"▼", @"DL": @"◀", @"DR": @"▶", @"MENU": @"MENU", @"OPT": @"OPT"};
    });
    return m[k] ?: k;
}

#pragma mark - PadItem

@interface PadItem : UIView
@property (nonatomic, copy) NSString *key;
@property (nonatomic) CGFloat fx, fy, diameter, opac;
@property (nonatomic, strong) UITouch *activeTouch;
@property (nonatomic, strong) UIView *knob;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic) CGPoint grab;
- (instancetype)initWithKey:(NSString *)k fx:(CGFloat)fx fy:(CGFloat)fy size:(CGFloat)s alpha:(CGFloat)a;
- (BOOL)isStick;
- (void)applyStyle;
- (void)releaseInput;
- (void)setSel:(BOOL)s;
@end

@implementation PadItem

- (instancetype)initWithKey:(NSString *)k fx:(CGFloat)fx fy:(CGFloat)fy size:(CGFloat)s alpha:(CGFloat)a {
    self = [super initWithFrame:CGRectMake(0, 0, s, s)];
    if (!self) return nil;
    _key = [k copy]; _fx = fx; _fy = fy; _diameter = s; _opac = a;
    self.multipleTouchEnabled = YES;
    self.exclusiveTouch = NO;
    self.layer.borderWidth = 2;
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.7].CGColor;
    self.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
    if ([self isStick]) {
        _knob = [UIView new];
        _knob.userInteractionEnabled = NO;
        _knob.backgroundColor = [UIColor colorWithWhite:1 alpha:0.5];
        [self addSubview:_knob];
    } else {
        _label = [UILabel new];
        _label.userInteractionEnabled = NO;
        _label.textAlignment = NSTextAlignmentCenter;
        _label.textColor = [UIColor whiteColor];
        _label.text = PadLabel(k);
        _label.adjustsFontSizeToFitWidth = YES;
        _label.minimumScaleFactor = 0.5;
        [self addSubview:_label];
    }
    [self applyStyle];
    return self;
}

- (BOOL)isStick { return [_key isEqualToString:@"LS"] || [_key isEqualToString:@"RS"]; }

- (void)applyStyle {
    CGFloat d = _diameter;
    self.bounds = CGRectMake(0, 0, d, d);
    self.layer.cornerRadius = d / 2;
    self.alpha = MAX(0.1, MIN(1.0, _opac));
    if (_knob) {
        CGFloat kd = d * 0.42;
        _knob.bounds = CGRectMake(0, 0, kd, kd);
        _knob.layer.cornerRadius = kd / 2;
        _knob.center = CGPointMake(d / 2, d / 2);
    } else {
        _label.frame = CGRectInset(self.bounds, 4, 4);
        _label.font = [UIFont boldSystemFontOfSize:MAX(10, d * 0.3)];
    }
}

- (void)setSel:(BOOL)s {
    self.layer.borderWidth = s ? 3 : 2;
    self.layer.borderColor = (s ? [UIColor yellowColor] : [UIColor colorWithWhite:1 alpha:0.7]).CGColor;
}

- (void)setPressedUI:(BOOL)p {
    if (![self isStick]) self.backgroundColor = [UIColor colorWithWhite:1 alpha:p ? 0.5 : 0.15];
}

- (void)releaseInput {
    if (!_activeTouch && !gRegistered) return;
    _activeTouch = nil;
    if ([self isStick]) {
        _knob.center = CGPointMake(_diameter / 2, _diameter / 2);
        PadSetStick([_key isEqualToString:@"LS"], 0, 0);
    } else {
        [self setPressedUI:NO];
        PadSetButton(_key, 0);
    }
}

- (void)updateStick:(UITouch *)t {
    CGPoint p = [t locationInView:self];
    CGFloat r = self.bounds.size.width / 2;
    CGFloat dx = p.x - r, dy = p.y - r;
    CGFloat len = hypot(dx, dy);
    if (len > r) { dx *= r / len; dy *= r / len; }
    _knob.center = CGPointMake(r + dx, r + dy);
    float x = dx / r, y = -dy / r;
    if (hypotf(x, y) < 0.06f) { x = 0; y = 0; }
    PadSetStick([_key isEqualToString:@"LS"], x, y);
}

- (UITouch *)myTouch:(NSSet<UITouch *> *)touches {
    return (_activeTouch && [touches containsObject:_activeTouch]) ? _activeTouch : nil;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_activeTouch) return;
    UITouch *t = nil;
    for (UITouch *x in touches) { if (x.view == self) { t = x; break; } }
    if (!t) return;
    _activeTouch = t;
    if (gEdit) {
        gSel = self;
        CGPoint p = [t locationInView:self.superview];
        _grab = CGPointMake(p.x - self.center.x, p.y - self.center.y);
        [gRoot refreshSelection];
    } else if ([self isStick]) {
        [self updateStick:t];
    } else {
        [self setPressedUI:YES];
        PadSetButton(_key, 1.0f);
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = [self myTouch:touches];
    if (!t) return;
    if (gEdit) {
        UIView *sv = self.superview;
        CGPoint p = [t locationInView:sv];
        CGFloat cx = MAX(0, MIN(sv.bounds.size.width, p.x - _grab.x));
        CGFloat cy = MAX(0, MIN(sv.bounds.size.height, p.y - _grab.y));
        self.center = CGPointMake(cx, cy);
        _fx = cx / sv.bounds.size.width;
        _fy = cy / sv.bounds.size.height;
    } else if ([self isStick]) {
        [self updateStick:t];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (![self myTouch:touches]) return;
    if (gEdit) { _activeTouch = nil; return; }
    [self releaseInput];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchesEnded:touches withEvent:event];
}

@end

#pragma mark - PadPassView (корневой контейнер + панель настроек gPanel)

@interface PadPassView : UIView
@property (nonatomic, strong) NSMutableArray<PadItem *> *items;
@property (nonatomic, strong) UIButton *gear;
@property (nonatomic, strong) UISwitch *editSw;
@property (nonatomic, strong) UISlider *sizeSl, *alphaSl;
@property (nonatomic, strong) UIButton *typeBtn;
@property (nonatomic) NSInteger typeIdx;
- (void)refreshSelection;
@end

@implementation PadPassView

- (instancetype)initWithFrame:(CGRect)f {
    self = [super initWithFrame:f];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _items = [NSMutableArray new];
    [self buildGearAndPanel];
    [self loadLayout];
    return self;
}

- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];
    return (v == self) ? nil : v;   // всё мимо кнопок уходит игре
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    for (PadItem *it in _items) it.center = CGPointMake(it.fx * w, it.fy * h);
    _gear.center = CGPointMake(w / 2, self.safeAreaInsets.top + 24);
    gPanel.center = CGPointMake(w / 2, h / 2);
    [self bringSubviewToFront:_gear];
    [self bringSubviewToFront:gPanel];
}

#pragma mark panel

- (UILabel *)labelAt:(CGRect)r text:(NSString *)t {
    UILabel *l = [[UILabel alloc] initWithFrame:r];
    l.text = t; l.textColor = [UIColor whiteColor]; l.font = [UIFont systemFontOfSize:14];
    [gPanel addSubview:l];
    return l;
}

- (UIButton *)btnAt:(CGRect)r title:(NSString *)t action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = r;
    [b setTitle:t forState:UIControlStateNormal];
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.18];
    b.layer.cornerRadius = 8;
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    [gPanel addSubview:b];
    return b;
}

- (void)buildGearAndPanel {
    _gear = [UIButton buttonWithType:UIButtonTypeSystem];
    _gear.frame = CGRectMake(0, 0, 44, 44);
    [_gear setTitle:@"⚙︎" forState:UIControlStateNormal];
    _gear.titleLabel.font = [UIFont systemFontOfSize:22];
    [_gear setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _gear.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
    _gear.layer.cornerRadius = 22;
    _gear.alpha = 0.6;
    [_gear addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_gear];

    gPanel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 290, 305)];
    gPanel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.85];
    gPanel.layer.cornerRadius = 14;
    gPanel.hidden = YES;
    [self addSubview:gPanel];

    [self labelAt:CGRectMake(14, 10, 200, 24) text:@"Раскладка"];
    [self labelAt:CGRectMake(14, 44, 120, 28) text:@"Редактирование"];
    _editSw = [[UISwitch alloc] initWithFrame:CGRectMake(220, 42, 51, 31)];
    [_editSw addTarget:self action:@selector(editToggled:) forControlEvents:UIControlEventValueChanged];
    [gPanel addSubview:_editSw];

    [self labelAt:CGRectMake(14, 86, 50, 24) text:@"Размер"];
    _sizeSl = [[UISlider alloc] initWithFrame:CGRectMake(70, 86, 205, 24)];
    _sizeSl.minimumValue = 36; _sizeSl.maximumValue = 240; _sizeSl.value = 64;
    [_sizeSl addTarget:self action:@selector(sizeChanged) forControlEvents:UIControlEventValueChanged];
    [gPanel addSubview:_sizeSl];

    [self labelAt:CGRectMake(14, 124, 50, 24) text:@"Прозр."];
    _alphaSl = [[UISlider alloc] initWithFrame:CGRectMake(70, 124, 205, 24)];
    _alphaSl.minimumValue = 0.1; _alphaSl.maximumValue = 1.0; _alphaSl.value = 0.6;
    [_alphaSl addTarget:self action:@selector(alphaChanged) forControlEvents:UIControlEventValueChanged];
    [gPanel addSubview:_alphaSl];

    _typeBtn = [self btnAt:CGRectMake(14, 166, 125, 36) title:@"Тип: A" action:@selector(cycleType)];
    [self btnAt:CGRectMake(151, 166, 125, 36) title:@"Добавить" action:@selector(addTapped)];
    [self btnAt:CGRectMake(14, 212, 125, 36) title:@"Удалить" action:@selector(deleteTapped)];
    [self btnAt:CGRectMake(151, 212, 125, 36) title:@"Сброс" action:@selector(resetTapped)];
    [self btnAt:CGRectMake(14, 258, 125, 36) title:@"Сохранить" action:@selector(saveTapped)];
    [self btnAt:CGRectMake(151, 258, 125, 36) title:@"Закрыть" action:@selector(togglePanel)];
}

- (void)togglePanel { gPanel.hidden = !gPanel.hidden; [self bringSubviewToFront:gPanel]; }

- (void)editToggled:(UISwitch *)s {
    gEdit = s.on;
    for (PadItem *it in _items) [it releaseInput];
    [self refreshSelection];
}

- (void)refreshSelection {
    for (PadItem *it in _items) [it setSel:(gEdit && it == gSel)];
    if (gSel) { _sizeSl.value = gSel.diameter; _alphaSl.value = gSel.opac; }
}

- (void)sizeChanged  { if (!gSel) return; gSel.diameter = _sizeSl.value; [gSel applyStyle]; }
- (void)alphaChanged { if (!gSel) return; gSel.opac = _alphaSl.value;     [gSel applyStyle]; }

- (void)cycleType {
    _typeIdx = (_typeIdx + 1) % AllKeys().count;
    [_typeBtn setTitle:[NSString stringWithFormat:@"Тип: %@", AllKeys()[_typeIdx]] forState:UIControlStateNormal];
}

- (PadItem *)addKey:(NSString *)k fx:(CGFloat)fx fy:(CGFloat)fy size:(CGFloat)s alpha:(CGFloat)a {
    PadItem *it = [[PadItem alloc] initWithKey:k fx:fx fy:fy size:s alpha:a];
    [_items addObject:it];
    [self insertSubview:it belowSubview:_gear];
    [self setNeedsLayout];
    return it;
}

- (void)addTapped {
    NSString *k = AllKeys()[_typeIdx];
    BOOL stick = [k isEqualToString:@"LS"] || [k isEqualToString:@"RS"];
    gSel = [self addKey:k fx:0.5 fy:0.5 size:(stick ? 140 : 60) alpha:0.6];
    _editSw.on = YES; gEdit = YES;
    [self refreshSelection];
}

- (void)deleteTapped {
    if (!gSel) return;
    [gSel releaseInput];
    [_items removeObject:gSel];
    [gSel removeFromSuperview];
    gSel = nil;
    [self refreshSelection];
}

- (void)resetTapped {
    for (PadItem *it in _items) { [it releaseInput]; [it removeFromSuperview]; }
    [_items removeAllObjects];
    gSel = nil;
    [self buildDefault];
    [self refreshSelection];
}

- (void)saveTapped {
    NSMutableArray *arr = [NSMutableArray new];
    for (PadItem *it in _items)
        [arr addObject:@{@"k": it.key, @"x": @(it.fx), @"y": @(it.fy), @"s": @(it.diameter), @"a": @(it.opac)}];
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:kLayoutKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)buildDefault {
    [self addKey:@"LS"   fx:0.14 fy:0.70 size:150 alpha:0.5];
    [self addKey:@"RS"   fx:0.64 fy:0.76 size:130 alpha:0.5];
    [self addKey:@"A"    fx:0.88 fy:0.82 size:58 alpha:0.6];
    [self addKey:@"B"    fx:0.95 fy:0.68 size:58 alpha:0.6];
    [self addKey:@"X"    fx:0.81 fy:0.68 size:58 alpha:0.6];
    [self addKey:@"Y"    fx:0.88 fy:0.54 size:58 alpha:0.6];
    [self addKey:@"L2"   fx:0.06 fy:0.10 size:54 alpha:0.6];
    [self addKey:@"L1"   fx:0.06 fy:0.25 size:54 alpha:0.6];
    [self addKey:@"R2"   fx:0.94 fy:0.10 size:54 alpha:0.6];
    [self addKey:@"R1"   fx:0.94 fy:0.25 size:54 alpha:0.6];
    [self addKey:@"MENU" fx:0.40 fy:0.13 size:46 alpha:0.6];
    [self addKey:@"OPT"  fx:0.60 fy:0.13 size:46 alpha:0.6];
    [self addKey:@"L3"   fx:0.28 fy:0.88 size:44 alpha:0.5];
    [self addKey:@"R3"   fx:0.78 fy:0.88 size:44 alpha:0.5];
}

- (void)loadLayout {
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:kLayoutKey];
    if (!arr.count) { [self buildDefault]; return; }
    for (NSDictionary *d in arr) {
        NSString *k = d[@"k"];
        if (![AllKeys() containsObject:k]) continue;
        [self addKey:k fx:[d[@"x"] doubleValue] fy:[d[@"y"] doubleValue]
                size:[d[@"s"] doubleValue] alpha:[d[@"a"] doubleValue]];
    }
    if (!_items.count) [self buildDefault];
}

@end

#pragma mark - Системный GCVirtualController

static void SetupVC(void) {
    if (gVC || !NSClassFromString(@"GCVirtualController")) return;
    if (@available(iOS 15.0, *)) {
        NSSet *safe = [NSSet setWithObjects:GCInputLeftThumbstick, GCInputRightThumbstick,
                       GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY,
                       GCInputLeftShoulder, GCInputRightShoulder,
                       GCInputLeftTrigger, GCInputRightTrigger, nil];
        NSMutableArray<NSSet *> *variants = [NSMutableArray new];
#if TRY_EXTENDED_ELEMENTS
        NSMutableSet *ext = [safe mutableCopy];
        [ext addObjectsFromArray:@[GCInputButtonMenu, GCInputButtonOptions,
                                   GCInputLeftThumbstickButton, GCInputRightThumbstickButton]];
        [variants addObject:ext];
#endif
        [variants addObject:safe];

        GCVirtualController *vc = nil;
        for (NSSet *els in variants) {
            @try {
                GCVirtualControllerConfiguration *cfg = [GCVirtualControllerConfiguration new];
                cfg.elements = els;
                vc = [[GCVirtualController alloc] initWithConfiguration:cfg];
            } @catch (NSException *e) {
                NSLog(@"[Pad] GCVirtualController rejected config: %@", e.reason);
                vc = nil;
            }
            if (vc) break;
        }
        if (!vc) return;
        gVC = vc;
        [gVC connectWithReplyHandler:^(NSError *err) {
            if (err) NSLog(@"[Pad] connect error: %@", err);
        }];
    }
}

#pragma mark - Окна, оверлей, таймер

static UIWindowScene *ActiveScene(void) {
    UIWindowScene *fallback = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
        if (!fallback && s.activationState == UISceneActivationStateForegroundInactive)
            fallback = (UIWindowScene *)s;
    }
    return fallback;
}

static BOOL IsKeyboardWindow(UIWindow *w) {
    NSString *cn = NSStringFromClass([w class]);
    return [cn containsString:@"Keyboard"] || [cn containsString:@"TextEffects"];
}

static UIWindow *FindKeyWindow(void) {
    UIWindowScene *sc = ActiveScene();
    for (UIWindow *w in sc.windows)
        if (w.isKeyWindow && !w.hidden && !IsKeyboardWindow(w)) return w;
    for (UIWindow *w in sc.windows)
        if (!w.hidden && w.alpha > 0.01 && !IsKeyboardWindow(w)) return w;
    return UIApplication.sharedApplication.keyWindow;
}

static void HideSystemWindows(void) {
    UIWindowScene *sc = ActiveScene();
    for (UIWindow *w in sc.windows) {
        if (w.isKeyWindow) continue;
        if (w == gRoot.window) continue;
        if (IsKeyboardWindow(w)) continue;
        w.hidden = YES;
        w.alpha = 0.0f;
        w.userInteractionEnabled = NO;
    }
}

static void AttachOverlay(void) {
    UIWindow *kw = FindKeyWindow();
    if (!kw) return;
    if (!gRoot) gRoot = [[PadPassView alloc] initWithFrame:kw.bounds];
    if (gRoot.superview != kw) {
        [gRoot removeFromSuperview];
        gRoot.frame = kw.bounds;
        [kw addSubview:gRoot];
    }
    if (!CGRectEqualToRect(gRoot.frame, kw.bounds)) gRoot.frame = kw.bounds;
    [kw bringSubviewToFront:gRoot];
}

static void Tick(void) {
    SetupVC();
    TryRegister();
    AttachOverlay();
    HideSystemWindows();
}

__attribute__((constructor))
static void PadInit(void) {
    gLock = [NSObject new];
    gState = [NSMutableDictionary new];
    gElems = [NSMutableDictionary new];
    gElemKeys = [NSMapTable mapTableWithKeyOptions:(NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory)
                                      valueOptions:NSPointerFunctionsStrongMemory];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        Tick();
        NSTimer *t = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *tm) { Tick(); }];
        [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        void (^again)(NSNotification *) = ^(NSNotification *n) {
            Tick();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ Tick(); });
        };
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                         queue:[NSOperationQueue mainQueue] usingBlock:again];
        [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil
                         queue:[NSOperationQueue mainQueue] usingBlock:again];
        [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil
                         queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            for (PadItem *it in gRoot.items) [it releaseInput];   // отпустить всё при сворачивании
        }];
    });
}
