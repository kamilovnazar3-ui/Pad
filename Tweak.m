#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *const kLayoutKey = @"PadLayoutV2";

@class PadItem;

@interface PadPassView : UIView
@property (nonatomic, strong) NSMutableArray<PadItem *> *items;
@property (nonatomic, strong) UIButton *gear;
@property (nonatomic, strong) UISwitch *editSw;
@property (nonatomic, strong) UISlider *sizeSl, *alphaSl;
@property (nonatomic, strong) UIButton *typeBtn;
@property (nonatomic) NSInteger typeIdx;
- (void)refreshSelection;
@end

static PadPassView *gRoot;
static UIView *gPanel;
static BOOL gEdit;
static PadItem *gSel;

static GCVirtualController *gVC;       // основной контроллер: стики и кнопки
static GCVirtualController *gDpadVC;   // отдельный контроллер: только D-pad
static NSMutableDictionary<NSString *, NSHashTable<PadItem *> *> *gButtonOwners;
static NSMutableDictionary<NSString *, PadItem *> *gStickOwners;

#pragma mark - Ввод через публичный API GCVirtualController

static NSString *ButtonElementForKey(NSString *key) {
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"A": GCInputButtonA, @"B": GCInputButtonB,
            @"X": GCInputButtonX, @"Y": GCInputButtonY,
            @"L1": GCInputLeftShoulder, @"R1": GCInputRightShoulder,
            @"L2": GCInputLeftTrigger, @"R2": GCInputRightTrigger
        };
    });
    return map[key];
}

static BOOL PadIsDpadKey(NSString *key) {
    return [@[@"UP", @"DOWN", @"LEFT", @"RIGHT"] containsObject:key];
}

static void PadUpdateDpad(void) {
    if (!gDpadVC) return;
    float x = 0.0f, y = 0.0f;
    if ([gButtonOwners[@"LEFT"] allObjects].count)  x -= 1.0f;
    if ([gButtonOwners[@"RIGHT"] allObjects].count) x += 1.0f;
    if ([gButtonOwners[@"UP"] allObjects].count)    y += 1.0f;
    if ([gButtonOwners[@"DOWN"] allObjects].count)  y -= 1.0f;
    if (x != 0.0f && y != 0.0f) { const float inv = 0.70710678f; x *= inv; y *= inv; }
    [gDpadVC setPosition:CGPointMake(0.5f + x * 0.5f, 0.5f - y * 0.5f)
                    forDirectionPadElement:GCInputDirectionPad];
}

static void PadSetButtonForOwner(PadItem *owner, NSString *key, BOOL down) {
    if (!owner) return;
    if (PadIsDpadKey(key)) {
        NSHashTable<PadItem *> *dpadOwners = gButtonOwners[key];
        if (!dpadOwners) {
            dpadOwners = [NSHashTable hashTableWithOptions:
                          (NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory)];
            gButtonOwners[key] = dpadOwners;
        }
        if (down) [dpadOwners addObject:owner]; else [dpadOwners removeObject:owner];
        PadUpdateDpad();
        return;
    }

    NSString *element = ButtonElementForKey(key);
    if (!element || !gVC) return;

    NSHashTable<PadItem *> *owners = gButtonOwners[key];
    if (!owners) {
        owners = [NSHashTable hashTableWithOptions:
                  (NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory)];
        gButtonOwners[key] = owners;
    }

    if (down) [owners addObject:owner];
    else [owners removeObject:owner];

    [gVC setValue:(owners.allObjects.count ? 1.0 : 0.0) forButtonElement:element];
}

static void PadSetStickForOwner(PadItem *owner, BOOL left, float x, float y) {
    if (!gVC || !owner) return;
    NSString *key = left ? @"LS" : @"RS";
    NSString *element = left ? GCInputLeftThumbstick : GCInputRightThumbstick;
    gStickOwners[key] = owner;
    [gVC setPosition:CGPointMake(0.5 + (x * 0.5), 0.5 - (y * 0.5))
               forDirectionPadElement:element];
}

static void PadReleaseStickForOwner(PadItem *owner, BOOL left) {
    if (!gVC || !owner) return;
    NSString *key = left ? @"LS" : @"RS";
    if (gStickOwners[key] != owner) return;
    [gStickOwners removeObjectForKey:key];
    NSString *element = left ? GCInputLeftThumbstick : GCInputRightThumbstick;
    [gVC setPosition:CGPointMake(0.5, 0.5) forDirectionPadElement:element];
}

#pragma mark - Данные раскладки

static NSArray<NSString *> *AllKeys(void) {
    return @[@"A", @"B", @"X", @"Y", @"L1", @"R1", @"L2", @"R2",
             @"UP", @"DOWN", @"LEFT", @"RIGHT", @"LS", @"RS"];
}
static NSString *PadLabel(NSString *k) {
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        m = @{@"UP": @"▲", @"DOWN": @"▼", @"LEFT": @"◀", @"RIGHT": @"▶"};
    });
    return m[k] ?: k;
}

#pragma mark - PadItem

@interface PadItem : UIView
@property (nonatomic, copy) NSString *key;
@property (nonatomic) CGFloat fx, fy, diameter, opac;
@property (nonatomic, strong) UITouch *activeTouch;
@property (nonatomic) BOOL inputActive;
@property (nonatomic, strong) UIView *knob;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic) CGPoint grab;
- (instancetype)initWithKey:(NSString *)k fx:(CGFloat)fx fy:(CGFloat)fy size:(CGFloat)s alpha:(CGFloat)a;
- (BOOL)isStick;
- (void)applyStyle;
- (void)releaseInput;
- (void)setSel:(BOOL)s;
- (void)setPressedUI:(BOOL)p;
- (void)updateStick:(UITouch *)t;
- (UITouch *)myTouch:(NSSet<UITouch *> *)touches;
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

- (void)didMoveToWindow {
    [super didMoveToWindow];
    // Если UIKit удалил контрол из окна, сбрасываем зажатую ось/кнопку.
    if (!self.window) [self releaseInput];
}

- (void)releaseInput {
    BOOL wasActive = _inputActive;
    _inputActive = NO;
    _activeTouch = nil;
    if (!wasActive) return;

    if ([self isStick]) {
        _knob.center = CGPointMake(_diameter / 2, _diameter / 2);
        PadReleaseStickForOwner(self, [_key isEqualToString:@"LS"]);
    } else {
        [self setPressedUI:NO];
        PadSetButtonForOwner(self, _key, NO);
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
    PadSetStickForOwner(self, [_key isEqualToString:@"LS"], x, y);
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
        _inputActive = YES;
        [self updateStick:t];
    } else {
        _inputActive = YES;
        [self setPressedUI:YES];
        PadSetButtonForOwner(self, _key, YES);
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
    UITouch *ended = [self myTouch:touches];
    if (!ended) return;
    if (gEdit) { _activeTouch = nil; return; }
    [self releaseInput];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchesEnded:touches withEvent:event];
}

@end

#pragma mark - PadPassView (корневой контейнер + панель настроек gPanel)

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
    if ([k isEqualToString:@"LS"] || [k isEqualToString:@"RS"]) {
        for (PadItem *existing in _items)
            if ([existing.key isEqualToString:k]) return existing;
    }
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

    // D-pad — отдельный крест для выбора оружия/предметов.
    [self addKey:@"UP"    fx:0.31 fy:0.61 size:48 alpha:0.62];
    [self addKey:@"LEFT"  fx:0.245 fy:0.75 size:48 alpha:0.62];
    [self addKey:@"RIGHT" fx:0.375 fy:0.75 size:48 alpha:0.62];
    [self addKey:@"DOWN"  fx:0.31 fy:0.89 size:48 alpha:0.62];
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
    if (!_items.count) {
        [self buildDefault];
    } else {
        // Сохраняем старую раскладку, но добавляем D-pad, если в ней его ещё нет.
        NSArray *dpad = @[@"UP", @"DOWN", @"LEFT", @"RIGHT"];
        BOOL hasDpad = NO;
        for (PadItem *it in _items) if ([dpad containsObject:it.key]) { hasDpad = YES; break; }
        if (!hasDpad) {
            [self addKey:@"UP"    fx:0.31 fy:0.61 size:48 alpha:0.62];
            [self addKey:@"LEFT"  fx:0.245 fy:0.75 size:48 alpha:0.62];
            [self addKey:@"RIGHT" fx:0.375 fy:0.75 size:48 alpha:0.62];
            [self addKey:@"DOWN"  fx:0.31 fy:0.89 size:48 alpha:0.62];
        }
    }
}

@end

#pragma mark - Системный GCVirtualController

static GCVirtualController *CreateVirtualController(NSSet<NSString *> *elements, NSString *tag) {
    if (!NSClassFromString(@"GCVirtualController")) return nil;
    if (@available(iOS 15.0, *)) {
        GCVirtualControllerConfiguration *cfg = [GCVirtualControllerConfiguration new];
        cfg.elements = elements;
        cfg.hidden = YES;
        GCVirtualController *vc = nil;
        @try { vc = [[GCVirtualController alloc] initWithConfiguration:cfg]; }
        @catch (NSException *e) { NSLog(@"[Pad] %@ init failed: %@", tag, e.reason); return nil; }
        if (vc) {
            [vc connectWithReplyHandler:^(NSError *err) {
                if (err) NSLog(@"[Pad] %@ connect error: %@", tag, err);
                else NSLog(@"[Pad] %@ connected", tag);
            }];
        }
        return vc;
    }
    return nil;
}

static void SetupVC(void) {
    if (!gVC) {
        gVC = CreateVirtualController(
            [NSSet setWithObjects:GCInputLeftThumbstick, GCInputRightThumbstick,
             GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY,
             GCInputLeftShoulder, GCInputRightShoulder,
             GCInputLeftTrigger, GCInputRightTrigger, nil], @"Main controller");
    }
    // Apple не допускает D-pad и Left Thumbstick в одной конфигурации:
    // при их совместном добавлении D-pad не создаётся. Поэтому D-pad — второй контроллер.
    if (!gDpadVC) {
        gDpadVC = CreateVirtualController([NSSet setWithObject:GCInputDirectionPad], @"D-pad controller");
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
    AttachOverlay();
}

__attribute__((constructor))
static void PadInit(void) {
    gButtonOwners = [NSMutableDictionary new];
    gStickOwners = [NSMutableDictionary new];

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
            for (NSString *key in @[@"UP", @"DOWN", @"LEFT", @"RIGHT"]) [gButtonOwners[key] removeAllObjects];
            PadUpdateDpad();
        }];
    });
}
