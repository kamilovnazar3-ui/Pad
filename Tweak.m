// Tweak.m
// Сенсорное управление GTA 4: кастомные кнопки/стики поверх игры + подмена GCVirtualController.
// Сборка: arm64, -fobjc-arc, -miphoneos-version-min=15.0, -weak_framework GameController

#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <math.h>

static NSString *const kLayoutKey = @"GTA4PadLayoutV2";
static const float kPressTh = 0.25f;

typedef NS_ENUM(NSInteger, PadKind) {
    PadKindButton = 0,
    PadKindStick  = 1,
    PadKindDpad   = 2
};

@class PadItem, PadPassView, PadCtl;

static GCVirtualController *gVC;
static PadPassView *gRoot;
static UIView *gPanel;
static UIButton *gGear;
static PadCtl *gCtl;
static PadItem *gSelected;
static BOOL gEditMode;
static NSMutableDictionary<NSString *, NSNumber *> *gState;
static NSMutableDictionary<NSString *, NSNumber *> *gLastPressed;

static void SelectItem(PadItem *it);

#pragma mark - Состояние виртуального геймпада

// Ключи состояния:
//  кнопки: A B X Y L1 R1 L2 R2 L3 R3 Menu Opt
//  оси:    LX LY (левый стик), RX RY (правый стик), DX DY (D-Pad)
// Производные (считаются из осей): LU LD LL LR, RU RD RL RR, DU DD DL DR

static float StateGet(NSString *k) {
    if (!k) return 0;
    @synchronized (gState) {
        return gState[k].floatValue;
    }
}

static BOOL StateSet(NSString *k, float v) {
    if (!k) return NO;
    @synchronized (gState) {
        float old = gState[k].floatValue;
        gState[k] = @(v);
        return old != v;
    }
}

static float ElementValue(NSString *k) {
    if (k.length == 2) {
        unichar p = [k characterAtIndex:0];
        unichar s = [k characterAtIndex:1];
        if (p == 'L' || p == 'R' || p == 'D') {
            NSString *pre = [k substringToIndex:1];
            switch (s) {
                case 'X': return StateGet([pre stringByAppendingString:@"X"]);
                case 'Y': return StateGet([pre stringByAppendingString:@"Y"]);
                case 'U': return MAX(0.0f, StateGet([pre stringByAppendingString:@"Y"]));
                case 'D': return MAX(0.0f, -StateGet([pre stringByAppendingString:@"Y"]));
                case 'L': return MAX(0.0f, -StateGet([pre stringByAppendingString:@"X"]));
                case 'R': return MAX(0.0f, StateGet([pre stringByAppendingString:@"X"]));
                default: break;
            }
        }
    }
    return StateGet(k);
}

#pragma mark - Сопоставление элементов GCExtendedGamepad с ключами

static NSString *PadKey(GCControllerDirectionPad *p, id el, NSString *pre) {
    if (!p || !el) return nil;
    if (el == p.xAxis) return [pre stringByAppendingString:@"X"];
    if (el == p.yAxis) return [pre stringByAppendingString:@"Y"];
    if (el == p.up)    return [pre stringByAppendingString:@"U"];
    if (el == p.down)  return [pre stringByAppendingString:@"D"];
    if (el == p.left)  return [pre stringByAppendingString:@"L"];
    if (el == p.right) return [pre stringByAppendingString:@"R"];
    return nil;
}

static NSString *KeyForElement(id el) {
    GCVirtualController *vc = gVC;
    if (!vc || !el) return nil;
    GCExtendedGamepad *g = vc.controller.extendedGamepad;
    if (!g) return nil;
    if (el == g.buttonA) return @"A";
    if (el == g.buttonB) return @"B";
    if (el == g.buttonX) return @"X";
    if (el == g.buttonY) return @"Y";
    if (el == g.leftShoulder) return @"L1";
    if (el == g.rightShoulder) return @"R1";
    if (el == g.leftTrigger) return @"L2";
    if (el == g.rightTrigger) return @"R2";
    if (el == g.buttonMenu) return @"Menu";
    if (el == g.buttonOptions) return @"Opt";
    if (el == g.leftThumbstickButton) return @"L3";
    if (el == g.rightThumbstickButton) return @"R3";
    NSString *r = PadKey(g.leftThumbstick, el, @"L");
    if (r) return r;
    r = PadKey(g.rightThumbstick, el, @"R");
    if (r) return r;
    return PadKey(g.dpad, el, @"D");
}

static GCControllerButtonInput *ButtonForKey(GCExtendedGamepad *g, NSString *k) {
    if ([k isEqualToString:@"A"]) return g.buttonA;
    if ([k isEqualToString:@"B"]) return g.buttonB;
    if ([k isEqualToString:@"X"]) return g.buttonX;
    if ([k isEqualToString:@"Y"]) return g.buttonY;
    if ([k isEqualToString:@"L1"]) return g.leftShoulder;
    if ([k isEqualToString:@"R1"]) return g.rightShoulder;
    if ([k isEqualToString:@"L2"]) return g.leftTrigger;
    if ([k isEqualToString:@"R2"]) return g.rightTrigger;
    if ([k isEqualToString:@"Menu"]) return g.buttonMenu;
    if ([k isEqualToString:@"Opt"]) return g.buttonOptions;
    if ([k isEqualToString:@"L3"]) return g.leftThumbstickButton;
    if ([k isEqualToString:@"R3"]) return g.rightThumbstickButton;
    return nil;
}

#pragma mark - Перехват isPressed / value (method_setImplementation)

static IMP oBtnValue, oBtnPressed, oAxisValue;

static float hkBtnValue(id self, SEL _cmd) {
    float orig = ((float (*)(id, SEL))oBtnValue)(self, _cmd);
    NSString *k = KeyForElement(self);
    if (!k) return orig;
    float v = ElementValue(k);
    return v > orig ? v : orig;
}

static BOOL hkBtnPressed(id self, SEL _cmd) {
    BOOL orig = ((BOOL (*)(id, SEL))oBtnPressed)(self, _cmd);
    if (orig) return YES;
    NSString *k = KeyForElement(self);
    if (!k) return NO;
    return ElementValue(k) > kPressTh;
}

static float hkAxisValue(id self, SEL _cmd) {
    float orig = ((float (*)(id, SEL))oAxisValue)(self, _cmd);
    NSString *k = KeyForElement(self);
    if (!k) return orig;
    float v = ElementValue(k);
    return fabsf(v) > fabsf(orig) ? v : orig;
}

static void InstallHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method m = class_getInstanceMethod([GCControllerButtonInput class], @selector(value));
        if (m) oBtnValue = method_setImplementation(m, (IMP)hkBtnValue);
        m = class_getInstanceMethod([GCControllerButtonInput class], @selector(isPressed));
        if (m) oBtnPressed = method_setImplementation(m, (IMP)hkBtnPressed);
        m = class_getInstanceMethod([GCControllerAxisInput class], @selector(value));
        if (m) oAxisValue = method_setImplementation(m, (IMP)hkAxisValue);
    });
}

#pragma mark - Принудительные коллбэки valueChangedHandler / pressedChangedHandler

static void FireButtonElement(GCControllerButtonInput *b, NSString *k) {
    if (!b || !k) return;
    float v = ElementValue(k);
    BOOL p = v > kPressTh;
    BOOL last = [gLastPressed[k] boolValue];
    gLastPressed[k] = @(p);
    GCControllerButtonValueChangedHandler vh = b.valueChangedHandler;
    if (vh) vh(b, v, p);
    if (p != last) {
        GCControllerButtonValueChangedHandler ph = b.pressedChangedHandler;
        if (ph) ph(b, v, p);
    }
}

static void FireButton(NSString *k) {
    GCExtendedGamepad *g = gVC.controller.extendedGamepad;
    if (!g || !k) return;
    GCControllerButtonInput *b = ButtonForKey(g, k);
    if (!b) return;
    FireButtonElement(b, k);
    GCExtendedGamepadValueChangedHandler gh = g.valueChangedHandler;
    if (gh) gh(g, b);
}

// pre: @"L" (левый стик), @"R" (правый стик), @"D" (D-Pad)
static void FirePad(NSString *pre) {
    GCExtendedGamepad *g = gVC.controller.extendedGamepad;
    if (!g || !pre) return;
    GCControllerDirectionPad *pad = nil;
    if ([pre isEqualToString:@"L"]) pad = g.leftThumbstick;
    else if ([pre isEqualToString:@"R"]) pad = g.rightThumbstick;
    else pad = g.dpad;
    if (!pad) return;

    float x = StateGet([pre stringByAppendingString:@"X"]);
    float y = StateGet([pre stringByAppendingString:@"Y"]);

    FireButtonElement(pad.up,    [pre stringByAppendingString:@"U"]);
    FireButtonElement(pad.down,  [pre stringByAppendingString:@"D"]);
    FireButtonElement(pad.left,  [pre stringByAppendingString:@"L"]);
    FireButtonElement(pad.right, [pre stringByAppendingString:@"R"]);

    GCControllerAxisValueChangedHandler xh = pad.xAxis.valueChangedHandler;
    if (xh) xh(pad.xAxis, x);
    GCControllerAxisValueChangedHandler yh = pad.yAxis.valueChangedHandler;
    if (yh) yh(pad.yAxis, y);

    GCControllerDirectionPadValueChangedHandler dh = pad.valueChangedHandler;
    if (dh) dh(pad, x, y);

    GCExtendedGamepadValueChangedHandler gh = g.valueChangedHandler;
    if (gh) gh(g, pad);
}

#pragma mark - Интерфейсы

@interface PadItem : UIView
@property (nonatomic, copy) NSString *key;          // ключ кнопки или префикс стика: L / R / D
@property (nonatomic, assign) PadKind kind;
@property (nonatomic, assign) CGFloat nx;           // центр, нормализованный 0..1
@property (nonatomic, assign) CGFloat ny;
@property (nonatomic, assign) CGFloat size;         // диаметр, pt
@property (nonatomic, assign) CGFloat itemAlpha;    // 0.1..1
@property (nonatomic, strong) UITouch *activeTouch; // свой палец для каждого элемента (мультитач)
@property (nonatomic, assign) BOOL editSelected;
- (instancetype)initWithKind:(PadKind)kind key:(NSString *)key;
- (void)refreshStyle;
- (void)releaseState;
- (NSString *)displayName;
@end

@interface PadPassView : UIView
- (PadItem *)addKind:(NSInteger)kind key:(NSString *)key x:(CGFloat)x y:(CGFloat)y size:(CGFloat)size alpha:(CGFloat)alpha;
- (void)loadLayout;
- (void)saveLayout;
- (void)buildDefaults;
- (void)removeAllItems;
- (void)chromeToFront;
@end

@interface PadCtl : NSObject
@property (nonatomic, strong) UISwitch *editSwitch;
@property (nonatomic, strong) UISlider *sizeSlider;
@property (nonatomic, strong) UISlider *alphaSlider;
@property (nonatomic, strong) UILabel *selLabel;
- (void)buildChrome;
- (void)syncSliders;
- (void)setEdit:(BOOL)on;
@end

static void ReleaseAllItems(void) {
    for (UIView *v in [gRoot.subviews copy]) {
        if ([v isKindOfClass:[PadItem class]]) [(PadItem *)v releaseState];
    }
}

static NSArray *AddSpecs(void) {
    static NSArray *a;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        a = @[ @[@"A", @0, @"A"],  @[@"B", @0, @"B"],  @[@"X", @0, @"X"],  @[@"Y", @0, @"Y"],
               @[@"L1", @0, @"L1"], @[@"R1", @0, @"R1"], @[@"L2", @0, @"L2"], @[@"R2", @0, @"R2"],
               @[@"L3", @0, @"L3"], @[@"R3", @0, @"R3"], @[@"Menu", @0, @"Menu"], @[@"Options", @0, @"Opt"],
               @[@"Стик L", @1, @"L"], @[@"Стик R", @1, @"R"], @[@"D-Pad", @2, @"D"] ];
    });
    return a;
}

#pragma mark - PadItem

@implementation PadItem {
    UILabel *_label;
    UIView *_knob;
    CGPoint _stickVal;
}

- (instancetype)initWithKind:(PadKind)kind key:(NSString *)key {
    self = [super initWithFrame:CGRectMake(0, 0, 64, 64)];
    if (self) {
        _kind = kind;
        _key = [key copy];
        _size = 64;
        _itemAlpha = 0.6;
        _nx = 0.5;
        _ny = 0.5;
        self.multipleTouchEnabled = YES;
        self.userInteractionEnabled = YES;
        self.clipsToBounds = NO;

        _label = [[UILabel alloc] initWithFrame:CGRectZero];
        _label.textAlignment = NSTextAlignmentCenter;
        _label.textColor = [UIColor whiteColor];
        _label.userInteractionEnabled = NO;
        _label.adjustsFontSizeToFitWidth = YES;
        _label.minimumScaleFactor = 0.5;
        [self addSubview:_label];

        if (kind != PadKindButton) {
            _knob = [[UIView alloc] initWithFrame:CGRectZero];
            _knob.userInteractionEnabled = NO;
            _knob.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.55];
            [self addSubview:_knob];
        }
        [self refreshStyle];
    }
    return self;
}

- (NSString *)displayName {
    if (self.kind == PadKindButton) return self.key;
    if (self.kind == PadKindDpad) return @"D-Pad";
    return [self.key isEqualToString:@"L"] ? @"Стик L" : @"Стик R";
}

- (NSString *)titleText {
    if (self.kind == PadKindButton) return self.key;
    if (self.kind == PadKindDpad) return @"✛";
    if (gEditMode) return [self.key isEqualToString:@"L"] ? @"LS" : @"RS";
    return @"";
}

- (void)updateKnob {
    if (!_knob) return;
    CGFloat s = self.size;
    CGFloat ks = s * 0.42;
    CGFloat maxOff = s / 2.0 - ks / 2.0;
    _knob.bounds = CGRectMake(0, 0, ks, ks);
    _knob.layer.cornerRadius = ks / 2.0;
    _knob.center = CGPointMake(s / 2.0 + _stickVal.x * maxOff, s / 2.0 - _stickVal.y * maxOff);
}

- (void)refreshStyle {
    CGFloat s = MAX(30.0, self.size);
    self.bounds = CGRectMake(0, 0, s, s);
    self.layer.cornerRadius = s / 2.0;
    self.alpha = MAX(0.1, MIN(1.0, self.itemAlpha));
    BOOL pressed = (self.activeTouch != nil) && !gEditMode;
    self.backgroundColor = [UIColor colorWithWhite:(pressed ? 1.0 : 0.1) alpha:(pressed ? 0.45 : 0.35)];
    self.layer.borderWidth = gEditMode ? 2.0 : 1.5;
    UIColor *bc;
    if (gEditMode) bc = self.editSelected ? [UIColor yellowColor] : [UIColor cyanColor];
    else bc = [UIColor colorWithWhite:1.0 alpha:0.7];
    self.layer.borderColor = bc.CGColor;
    _label.frame = self.bounds;
    _label.font = [UIFont boldSystemFontOfSize:MAX(10.0, s * (self.kind == PadKindButton ? 0.32 : 0.16))];
    _label.text = [self titleText];
    [self updateKnob];
}

- (void)updateStickFromTouch:(UITouch *)t {
    CGPoint p = [t locationInView:self];
    CGFloat r = self.size / 2.0;
    if (r < 1) return;
    CGFloat dx = p.x - r, dy = p.y - r;
    CGFloat nx = dx / r, ny = -dy / r;
    CGFloat mag = sqrt(nx * nx + ny * ny);
    if (mag > 1.0) { nx /= mag; ny /= mag; mag = 1.0; }
    if (mag < 0.12) { nx = 0; ny = 0; }

    float ox = (float)nx, oy = (float)ny;
    if (self.kind == PadKindDpad) {
        ox = nx > 0.4 ? 1.0f : (nx < -0.4 ? -1.0f : 0.0f);
        oy = ny > 0.4 ? 1.0f : (ny < -0.4 ? -1.0f : 0.0f);
    }
    _stickVal = CGPointMake(ox, oy);
    BOOL cx = StateSet([self.key stringByAppendingString:@"X"], ox);
    BOOL cy = StateSet([self.key stringByAppendingString:@"Y"], oy);
    [self updateKnob];
    if (cx || cy) FirePad(self.key);
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.activeTouch) return;           // этот элемент уже занят своим пальцем
    UITouch *t = touches.anyObject;
    if (!t) return;
    self.activeTouch = t;
    if (gEditMode) {
        SelectItem(self);
        return;
    }
    if (self.kind == PadKindButton) {
        if (StateSet(self.key, 1.0f)) FireButton(self.key);
    } else {
        [self updateStickFromTouch:t];
    }
    [self refreshStyle];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = self.activeTouch;
    if (!t || ![touches containsObject:t]) return;
    if (gEditMode) {
        UIView *sv = self.superview;
        if (!sv) return;
        CGSize W = sv.bounds.size;
        if (W.width < 1 || W.height < 1) return;
        CGPoint a = [t locationInView:sv];
        CGPoint b = [t previousLocationInView:sv];
        self.nx = MIN(1.0, MAX(0.0, self.nx + (a.x - b.x) / W.width));
        self.ny = MIN(1.0, MAX(0.0, self.ny + (a.y - b.y) / W.height));
        [sv setNeedsLayout];
        return;
    }
    if (self.kind != PadKindButton) [self updateStickFromTouch:t];
}

- (void)finishTouches:(NSSet<UITouch *> *)touches {
    UITouch *t = self.activeTouch;
    if (!t || ![touches containsObject:t]) return;
    if (gEditMode) {
        self.activeTouch = nil;
        [gRoot saveLayout];
        [self refreshStyle];
        return;
    }
    [self releaseState];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self finishTouches:touches];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self finishTouches:touches];
}

- (void)releaseState {
    self.activeTouch = nil;
    if (self.kind == PadKindButton) {
        if (StateSet(self.key, 0.0f)) FireButton(self.key);
    } else {
        BOOL a = StateSet([self.key stringByAppendingString:@"X"], 0.0f);
        BOOL b = StateSet([self.key stringByAppendingString:@"Y"], 0.0f);
        _stickVal = CGPointZero;
        if (a || b) FirePad(self.key);
    }
    [self refreshStyle];
}

@end

#pragma mark - Окна: поиск активной сцены / key-окна / скрытие системного оверлея

static BOOL IsKeyboardWindow(UIWindow *w) {
    NSString *cn = NSStringFromClass([w class]);
    return [cn containsString:@"Keyboard"] || [cn containsString:@"TextEffects"];
}

static UIWindowScene *ActiveScene(void) {
    UIWindowScene *fallback = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
        if (!fallback && s.activationState == UISceneActivationStateForegroundInactive) fallback = (UIWindowScene *)s;
    }
    return fallback;
}

static UIWindow *FindKeyWindow(void) {
    UIWindowScene *sc = ActiveScene();
    for (UIWindow *w in sc.windows) {
        if (w.isKeyWindow && !IsKeyboardWindow(w)) return w;
    }
    id<UIApplicationDelegate> d = UIApplication.sharedApplication.delegate;
    if ([d respondsToSelector:@selector(window)]) {
        UIWindow *w = [(id)d window];
        if (w) return w;
    }
    for (UIWindow *w in sc.windows) {
        if (!w.hidden && w.windowLevel == UIWindowLevelNormal && !IsKeyboardWindow(w)) return w;
    }
    return nil;
}

// Прячем все неключевые окна активной сцены (системный оверлей GCVirtualController), кроме клавиатуры.
static void HideSystemWindows(void) {
    UIWindowScene *sc = ActiveScene();
    if (!sc) return;
    UIWindow *keep = gRoot.window;
    BOOL hasKey = NO;
    for (UIWindow *w in sc.windows) {
        if (w.isKeyWindow) { hasKey = YES; break; }
    }
    if (!hasKey && !keep) return;   // не прячем всё подряд, если игровое окно не определено
    for (UIWindow *w in sc.windows) {
        if (w.isKeyWindow || w == keep) continue;
        if (IsKeyboardWindow(w)) continue;
        w.hidden = YES;
        w.alpha = 0.0f;
        w.userInteractionEnabled = NO;
    }
}

#pragma mark - PadPassView

@implementation PadPassView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;   // всё мимо кнопок уходит в игру
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize W = self.bounds.size;
    for (UIView *v in self.subviews) {
        if ([v isKindOfClass:[PadItem class]]) {
            PadItem *it = (PadItem *)v;
            it.center = CGPointMake(it.nx * W.width, it.ny * W.height);
        }
    }
    UIEdgeInsets in = self.safeAreaInsets;
    gGear.frame = CGRectMake(MAX(in.left, 8.0), MAX(in.top, 6.0), 34, 34);
    if (gPanel) {
        CGFloat pw = MIN(340.0, W.width - 16.0);
        CGFloat ph = MIN(330.0, W.height - 16.0);
        gPanel.bounds = CGRectMake(0, 0, MAX(100.0, pw), MAX(100.0, ph));
        gPanel.center = CGPointMake(W.width / 2.0, W.height / 2.0);
    }
}

- (void)chromeToFront {
    if (gGear) [self bringSubviewToFront:gGear];
    if (gPanel) [self bringSubviewToFront:gPanel];
}

- (PadItem *)addKind:(NSInteger)kind key:(NSString *)key x:(CGFloat)x y:(CGFloat)y size:(CGFloat)size alpha:(CGFloat)alpha {
    PadItem *it = [[PadItem alloc] initWithKind:(PadKind)kind key:key];
    it.nx = MIN(1.0, MAX(0.0, x));
    it.ny = MIN(1.0, MAX(0.0, y));
    if (size < 30) size = (kind == PadKindButton) ? 64 : 130;
    it.size = MIN(260.0, size);
    it.itemAlpha = (alpha < 0.1) ? 0.6 : MIN(1.0, alpha);
    [self addSubview:it];
    [it refreshStyle];
    [self chromeToFront];
    [self setNeedsLayout];
    return it;
}

- (void)buildDefaults {
    [self addKind:PadKindStick  key:@"L"    x:0.13  y:0.70 size:150 alpha:0.6];
    [self addKind:PadKindStick  key:@"R"    x:0.62  y:0.72 size:120 alpha:0.45];
    [self addKind:PadKindButton key:@"A"    x:0.90  y:0.84 size:64  alpha:0.6];
    [self addKind:PadKindButton key:@"B"    x:0.945 y:0.68 size:64  alpha:0.6];
    [self addKind:PadKindButton key:@"X"    x:0.855 y:0.68 size:64  alpha:0.6];
    [self addKind:PadKindButton key:@"Y"    x:0.90  y:0.52 size:64  alpha:0.6];
    [self addKind:PadKindButton key:@"L1"   x:0.08  y:0.28 size:56  alpha:0.6];
    [self addKind:PadKindButton key:@"R1"   x:0.93  y:0.28 size:56  alpha:0.6];
    [self addKind:PadKindButton key:@"L2"   x:0.08  y:0.12 size:56  alpha:0.6];
    [self addKind:PadKindButton key:@"R2"   x:0.93  y:0.12 size:56  alpha:0.6];
    [self addKind:PadKindButton key:@"Opt"  x:0.40  y:0.08 size:44  alpha:0.6];
    [self addKind:PadKindButton key:@"Menu" x:0.60  y:0.08 size:44  alpha:0.6];
    [self addKind:PadKindButton key:@"L3"   x:0.28  y:0.88 size:44  alpha:0.5];
    [self addKind:PadKindButton key:@"R3"   x:0.72  y:0.88 size:44  alpha:0.5];
}

- (void)removeAllItems {
    for (UIView *v in [self.subviews copy]) {
        if ([v isKindOfClass:[PadItem class]]) {
            [(PadItem *)v releaseState];
            [v removeFromSuperview];
        }
    }
    gSelected = nil;
}

- (void)saveLayout {
    NSMutableArray *arr = [NSMutableArray array];
    for (UIView *v in self.subviews) {
        if (![v isKindOfClass:[PadItem class]]) continue;
        PadItem *it = (PadItem *)v;
        [arr addObject:@{ @"k": it.key ?: @"", @"t": @(it.kind),
                          @"x": @(it.nx), @"y": @(it.ny),
                          @"s": @(it.size), @"a": @(it.itemAlpha) }];
    }
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:kLayoutKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)loadLayout {
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:kLayoutKey];
    NSInteger n = 0;
    for (id o in arr) {
        if (![o isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = o;
        NSString *k = d[@"k"];
        if (![k isKindOfClass:[NSString class]] || k.length == 0) continue;
        NSInteger t = [d[@"t"] integerValue];
        if (t < 0 || t > 2) continue;
        [self addKind:t key:k
                    x:[d[@"x"] doubleValue] y:[d[@"y"] doubleValue]
                 size:[d[@"s"] doubleValue] alpha:[d[@"a"] doubleValue]];
        n++;
    }
    if (n == 0) [self buildDefaults];
}

@end

static void SelectItem(PadItem *it) {
    PadItem *old = gSelected;
    gSelected = it;
    old.editSelected = NO;
    it.editSelected = YES;
    [old refreshStyle];
    [it refreshStyle];
    [gCtl syncSliders];
}

#pragma mark - Панель настроек (gPanel)

static UILabel *MkLabel(NSString *text, CGRect f) {
    UILabel *l = [[UILabel alloc] initWithFrame:f];
    l.text = text;
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:13];
    return l;
}

static UIButton *MkBtn(NSString *title, CGRect f, id target, SEL sel, NSInteger tag) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = f;
    b.tag = tag;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
    b.layer.cornerRadius = 8;
    [b addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

@implementation PadCtl

- (void)buildChrome {
    // Кнопка-шестерёнка
    gGear = [UIButton buttonWithType:UIButtonTypeCustom];
    gGear.frame = CGRectMake(8, 6, 34, 34);
    [gGear setTitle:@"⚙︎" forState:UIControlStateNormal];
    [gGear setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    gGear.titleLabel.font = [UIFont systemFontOfSize:20];
    gGear.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    gGear.layer.cornerRadius = 17;
    gGear.alpha = 0.55;
    [gGear addTarget:self action:@selector(gearTapped) forControlEvents:UIControlEventTouchUpInside];
    [gRoot addSubview:gGear];

    // Панель
    gPanel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 340, 330)];
    gPanel.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.93];
    gPanel.layer.cornerRadius = 14;
    gPanel.clipsToBounds = YES;
    gPanel.hidden = YES;

    UIScrollView *sv = [[UIScrollView alloc] initWithFrame:gPanel.bounds];
    sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [gPanel addSubview:sv];

    CGFloat y = 10;
    UILabel *title = MkLabel(@"Раскладка GTA 4", CGRectMake(12, y, 316, 22));
    title.font = [UIFont boldSystemFontOfSize:16];
    [sv addSubview:title];
    y += 30;

    [sv addSubview:MkLabel(@"Редактор (двигать / менять)", CGRectMake(12, y, 230, 30))];
    self.editSwitch = [[UISwitch alloc] initWithFrame:CGRectMake(270, y, 51, 31)];
    [self.editSwitch addTarget:self action:@selector(editChanged:) forControlEvents:UIControlEventValueChanged];
    [sv addSubview:self.editSwitch];
    y += 38;

    self.selLabel = MkLabel(@"", CGRectMake(12, y, 316, 20));
    self.selLabel.textColor = [UIColor yellowColor];
    [sv addSubview:self.selLabel];
    y += 24;

    [sv addSubview:MkLabel(@"Размер", CGRectMake(12, y, 70, 28))];
    self.sizeSlider = [[UISlider alloc] initWithFrame:CGRectMake(84, y, 240, 28)];
    self.sizeSlider.minimumValue = 36;
    self.sizeSlider.maximumValue = 240;
    [self.sizeSlider addTarget:self action:@selector(sizeChanged:) forControlEvents:UIControlEventValueChanged];
    [sv addSubview:self.sizeSlider];
    y += 34;

    [sv addSubview:MkLabel(@"Прозрачн.", CGRectMake(12, y, 70, 28))];
    self.alphaSlider = [[UISlider alloc] initWithFrame:CGRectMake(84, y, 240, 28)];
    self.alphaSlider.minimumValue = 0.1;
    self.alphaSlider.maximumValue = 1.0;
    [self.alphaSlider addTarget:self action:@selector(alphaChanged:) forControlEvents:UIControlEventValueChanged];
    [sv addSubview:self.alphaSlider];
    y += 40;

    CGFloat bw = 74, gap = 6;
    [sv addSubview:MkBtn(@"Сохр.",  CGRectMake(12, y, bw, 32), self, @selector(saveTapped), 0)];
    [sv addSubview:MkBtn(@"Сброс",  CGRectMake(12 + (bw + gap), y, bw, 32), self, @selector(resetTapped), 0)];
    [sv addSubview:MkBtn(@"Удалить", CGRectMake(12 + 2 * (bw + gap), y, bw, 32), self, @selector(deleteTapped), 0)];
    [sv addSubview:MkBtn(@"Закрыть", CGRectMake(12 + 3 * (bw + gap), y, bw, 32), self, @selector(closeTapped), 0)];
    y += 42;

    [sv addSubview:MkLabel(@"Добавить элемент:", CGRectMake(12, y, 316, 20))];
    y += 24;

    NSArray *specs = AddSpecs();
    CGFloat cw = 100, ch = 32;
    for (NSUInteger i = 0; i < specs.count; i++) {
        NSUInteger col = i % 3, row = i / 3;
        CGRect f = CGRectMake(12 + col * (cw + 8), y + row * (ch + 6), cw, ch);
        [sv addSubview:MkBtn(specs[i][0], f, self, @selector(addTapped:), (NSInteger)i)];
    }
    NSUInteger rows = (specs.count + 2) / 3;
    y += rows * (ch + 6) + 10;
    sv.contentSize = CGSizeMake(340, y);

    [gRoot addSubview:gPanel];
    [self syncSliders];
}

- (void)syncSliders {
    PadItem *s = gSelected;
    self.selLabel.text = s ? [NSString stringWithFormat:@"Выбран: %@", [s displayName]]
                           : @"Выбран: — (включи редактор и тапни по элементу)";
    self.sizeSlider.enabled = (s != nil);
    self.alphaSlider.enabled = (s != nil);
    if (s) {
        self.sizeSlider.value = (float)s.size;
        self.alphaSlider.value = (float)s.itemAlpha;
    }
}

- (void)setEdit:(BOOL)on {
    ReleaseAllItems();
    gEditMode = on;
    self.editSwitch.on = on;
    for (UIView *v in gRoot.subviews) {
        if ([v isKindOfClass:[PadItem class]]) [(PadItem *)v refreshStyle];
    }
    [gRoot setNeedsLayout];
}

- (void)editChanged:(UISwitch *)sw { [self setEdit:sw.on]; }

- (void)sizeChanged:(UISlider *)s {
    if (!gSelected) return;
    gSelected.size = s.value;
    [gSelected refreshStyle];
    [gRoot saveLayout];
}

- (void)alphaChanged:(UISlider *)s {
    if (!gSelected) return;
    gSelected.itemAlpha = s.value;
    [gSelected refreshStyle];
    [gRoot saveLayout];
}

- (void)addTapped:(UIButton *)b {
    NSArray *specs = AddSpecs();
    if (b.tag < 0 || (NSUInteger)b.tag >= specs.count) return;
    NSArray *sp = specs[b.tag];
    NSInteger kind = [sp[1] integerValue];
    CGFloat size = (kind == PadKindButton) ? 64 : 130;
    PadItem *it = [gRoot addKind:kind key:sp[2] x:0.5 y:0.5 size:size alpha:0.6];
    if (!gEditMode) [self setEdit:YES];
    SelectItem(it);
    [gRoot saveLayout];
}

- (void)saveTapped { [gRoot saveLayout]; }

- (void)resetTapped {
    ReleaseAllItems();
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kLayoutKey];
    [gRoot removeAllItems];
    [gRoot buildDefaults];
    [gRoot chromeToFront];
    [self syncSliders];
    [gRoot saveLayout];
}

- (void)deleteTapped {
    PadItem *s = gSelected;
    if (!s) return;
    [s releaseState];
    [s removeFromSuperview];
    gSelected = nil;
    [gRoot saveLayout];
    [self syncSliders];
}

- (void)closeTapped {
    [self setEdit:NO];
    gPanel.hidden = YES;
    [gRoot saveLayout];
}

- (void)gearTapped {
    gPanel.hidden = !gPanel.hidden;
    [gRoot chromeToFront];
    if (!gPanel.hidden) [self syncSliders];
}

@end

#pragma mark - Виртуальный контроллер и привязка оверлея

static void SetupVirtualController(void) {
    if (gVC) return;
    if (!ActiveScene()) return;

    GCVirtualControllerConfiguration *cfg = [[GCVirtualControllerConfiguration alloc] init];
    NSMutableSet *els = [NSMutableSet set];
    NSArray *names = @[
        GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY,
        GCInputLeftShoulder, GCInputRightShoulder,
        GCInputLeftTrigger, GCInputRightTrigger,
        GCInputDirectionPad,
        GCInputLeftThumbstick, GCInputRightThumbstick,
        GCInputButtonMenu, GCInputButtonOptions,
        GCInputLeftThumbstickButton, GCInputRightThumbstickButton
    ];
    for (id n in names) {
        if (n) [els addObject:n];
    }
    cfg.elements = els;

    gVC = [[GCVirtualController alloc] initWithConfiguration:cfg];
    [gVC connectWithReplyHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            HideSystemWindows();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ HideSystemWindows(); });
        });
    }];
}

static void AttachOverlay(void) {
    UIWindow *kw = FindKeyWindow();
    if (!kw) return;

    if (!gRoot) {
        gRoot = [[PadPassView alloc] initWithFrame:CGRectZero];
        gRoot.backgroundColor = [UIColor clearColor];
        gRoot.multipleTouchEnabled = YES;
        gCtl = [[PadCtl alloc] init];
        [gRoot loadLayout];
        [gCtl buildChrome];
    }

    if (gRoot.superview != kw) {
        [gRoot removeFromSuperview];
        gRoot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        gRoot.frame = kw.bounds;
        [kw addSubview:gRoot];
    } else if (!CGRectEqualToRect(gRoot.frame, kw.bounds)) {
        gRoot.frame = kw.bounds;
    }

    if (kw.subviews.lastObject != gRoot) [kw bringSubviewToFront:gRoot];
    [gRoot chromeToFront];

    HideSystemWindows();
}

static void RefreshOverlay(void) {
    if (!UIApplication.sharedApplication) return;
    SetupVirtualController();
    AttachOverlay();
}

__attribute__((constructor))
static void TweakInit(void) {
    @autoreleasepool {
        gState = [NSMutableDictionary dictionary];
        gLastPressed = [NSMutableDictionary dictionary];
        InstallHooks();

        dispatch_async(dispatch_get_main_queue(), ^{
            NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
            NSOperationQueue *mq = [NSOperationQueue mainQueue];

            void (^onActive)(NSNotification *) = ^(NSNotification *n) {
                RefreshOverlay();
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ RefreshOverlay(); });
            };
            [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:mq usingBlock:onActive];
            [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:mq usingBlock:onActive];
            [nc addObserverForName:UISceneDidActivateNotification object:nil queue:mq usingBlock:onActive];

            NSTimer *timer = [NSTimer timerWithTimeInterval:0.3 repeats:YES block:^(NSTimer *t) {
                RefreshOverlay();
            }];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];

            RefreshOverlay();
        });
    }
}
