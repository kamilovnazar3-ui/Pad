#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <math.h>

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


@interface PadItem : UIView
@property (nonatomic, copy) NSString *key;
@property (nonatomic) CGFloat fx, fy, diameter, opac;
@property (nonatomic, strong) UITouch *activeTouch;
@property (nonatomic) BOOL inputActive;
@property (nonatomic, strong) UIView *knob;
@property (nonatomic, copy) NSString *activeInputKey;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic) CGPoint grab;
- (instancetype)initWithKey:(NSString *)k fx:(CGFloat)fx fy:(CGFloat)fy size:(CGFloat)s alpha:(CGFloat)a;
- (BOOL)isStick;
- (void)applyStyle;
- (void)releaseInput;
- (void)setSel:(BOOL)s;
- (void)setPressedUI:(BOOL)p;
- (void)updateStickAtPoint:(CGPoint)p;
- (UITouch *)myTouch:(NSSet<UITouch *> *)touches;
- (void)validateTouch;
@end

static PadPassView *gRoot;
static UIView *gPanel;
static BOOL gEdit;
static PadItem *gSel;

static GCVirtualController *gVC;
static BOOL gVCConnecting;
static BOOL gVCConnected;
static GCVirtualController *gDpadVC;
static BOOL gDpadVCConnecting;
static BOOL gDpadVCConnected;
static BOOL gDpadAttempted;
static GCControllerDirectionPad *gMergedDpadElement;
static BOOL gControllerMergeHooksInstalled;
static IMP gOriginalControllersIMP;
static IMP gOriginalCurrentIMP;
static IMP gOriginalExtendedDpadIMP;
static IMP gOriginalGamepadDpadIMP;
static NSMutableDictionary<NSString *, NSHashTable<PadItem *> *> *gButtonOwners;
static NSMutableDictionary<NSString *, PadItem *> *gStickOwners;
static NSMutableDictionary<NSString *, NSValue *> *gStickPositions;

// GCVirtualController input injection methods were introduced in iOS 17.
// The deployment target remains iOS 15, so guard every call at runtime.
static void PadVCSetPosition(GCVirtualController *vc, CGPoint position, NSString *element) {
    if (!vc || !element) return;
    if (@available(iOS 17.0, *)) {
        [vc setPosition:position forDirectionPadElement:element];
    }
}

static void PadVCSetButton(GCVirtualController *vc, CGFloat value, NSString *element) {
    if (!vc || !element) return;
    if (@available(iOS 17.0, *)) {
        [vc setValue:value forButtonElement:element];
    }
}

// The system cannot put GCInputDirectionPad and GCInputLeftThumbstick in one
// GCVirtualController configuration. We therefore keep two virtual devices,
// but expose only the main one to the game and forward its dpad accessor to
// the live D-pad element owned by the secondary device.
static NSArray<GCController *> *PadMergedControllers(id self, SEL _cmd) {
    NSArray<GCController *> *all = ((NSArray<GCController *> *(*)(id, SEL))gOriginalControllersIMP)(self, _cmd);
    GCController *dpadController = (gDpadVCConnected ? gDpadVC.controller : nil);
    if (!dpadController || all.count == 0) return all;
    NSMutableArray<GCController *> *visible = [NSMutableArray arrayWithCapacity:all.count];
    for (GCController *controller in all) {
        if (controller != dpadController) [visible addObject:controller];
    }
    return visible;
}

static GCController *PadMergedCurrent(id self, SEL _cmd) {
    if (gVCConnected && gVC.controller) return gVC.controller;
    return ((GCController *(*)(id, SEL))gOriginalCurrentIMP)(self, _cmd);
}

static GCControllerDirectionPad *PadMergedExtendedDpad(id self, SEL _cmd) {
    GCControllerDirectionPad *(*original)(id, SEL) = (GCControllerDirectionPad *(*)(id, SEL))gOriginalExtendedDpadIMP;
    GCControllerDirectionPad *own = original(self, _cmd);
    if (gVCConnected && gVC.controller && gDpadVCConnected && gMergedDpadElement &&
        (gVC.controller.extendedGamepad == self || gVC.controller.gamepad == self)) {
        return gMergedDpadElement;
    }
    return own;
}

static GCControllerDirectionPad *PadMergedGamepadDpad(id self, SEL _cmd) {
    GCControllerDirectionPad *(*original)(id, SEL) = (GCControllerDirectionPad *(*)(id, SEL))gOriginalGamepadDpadIMP;
    GCControllerDirectionPad *own = original(self, _cmd);
    if (gVCConnected && gVC.controller && gDpadVCConnected && gMergedDpadElement &&
        gVC.controller.gamepad == self) {
        return gMergedDpadElement;
    }
    return own;
}

static void PadInstallControllerMergeHooks(void) {
    if (gControllerMergeHooksInstalled) return;
    Method controllersMethod = class_getClassMethod(GCController.class, @selector(controllers));
    Method currentMethod = class_getClassMethod(GCController.class, @selector(current));
    Method dpadMethod = class_getInstanceMethod(GCExtendedGamepad.class, @selector(dpad));
    Method gamepadDpadMethod = class_getInstanceMethod(GCGamepad.class, @selector(dpad));
    if (!controllersMethod || !currentMethod || !dpadMethod || !gamepadDpadMethod) {
        NSLog(@"[Pad] Controller merge hooks unavailable; keeping standard controller behavior");
        return;
    }
    gOriginalControllersIMP = method_setImplementation(controllersMethod, (IMP)PadMergedControllers);
    gOriginalCurrentIMP = method_setImplementation(currentMethod, (IMP)PadMergedCurrent);
    gOriginalExtendedDpadIMP = method_setImplementation(dpadMethod, (IMP)PadMergedExtendedDpad);
    if (gamepadDpadMethod == dpadMethod) {
        gOriginalGamepadDpadIMP = gOriginalExtendedDpadIMP;
    } else {
        gOriginalGamepadDpadIMP = method_setImplementation(gamepadDpadMethod, (IMP)PadMergedGamepadDpad);
    }
    gControllerMergeHooksInstalled = (gOriginalControllersIMP && gOriginalCurrentIMP &&
                                      gOriginalExtendedDpadIMP && gOriginalGamepadDpadIMP);
    NSLog(@"[Pad] Controller merge hooks %@", gControllerMergeHooksInstalled ? @"installed" : @"failed");
}

static NSString *ButtonElementForKey(NSString *key) {
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{@"START":GCInputButtonMenu, @"A":GCInputButtonA, @"B":GCInputButtonB,
               @"X":GCInputButtonX, @"Y":GCInputButtonY,
               @"L1":GCInputLeftShoulder, @"R1":GCInputRightShoulder,
               @"L2":GCInputLeftTrigger, @"R2":GCInputRightTrigger};
    });
    return map[key];
}

static BOOL PadIsDpadKey(NSString *key) {
    return [@[@"UP", @"DOWN", @"LEFT", @"RIGHT"] containsObject:key];
}

static NSHashTable<PadItem *> *PadOwnersForKey(NSString *key) {
    NSHashTable *owners = gButtonOwners[key];
    if (!owners) {
        owners = [NSHashTable hashTableWithOptions:
                  (NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory)];
        gButtonOwners[key] = owners;
    }
    return owners;
}

static void PadUpdateDpad(void) {
    if (!gDpadVC || !gDpadVCConnected || !gDpadVC.controller) return;
    float x = 0, y = 0;
    if (PadOwnersForKey(@"LEFT").allObjects.count) x -= 1;
    if (PadOwnersForKey(@"RIGHT").allObjects.count) x += 1;
    if (PadOwnersForKey(@"UP").allObjects.count) y += 1;
    if (PadOwnersForKey(@"DOWN").allObjects.count) y -= 1;
    // Keep full digital magnitude on both axes for reliable diagonal D-pad presses.
    PadVCSetPosition(gDpadVC, CGPointMake(0.5f + x * 0.5f, 0.5f - y * 0.5f), GCInputDirectionPad);
}

static void PadSetButtonForOwner(PadItem *owner, NSString *key, BOOL down) {
    if (!owner || !gButtonOwners) return;
    NSHashTable<PadItem *> *owners = PadOwnersForKey(key);
    if (down) [owners addObject:owner]; else [owners removeObject:owner];

    if (PadIsDpadKey(key)) {
        PadUpdateDpad();
        return;
    }
    NSString *element = ButtonElementForKey(key);
    if (element && gVC && gVCConnected && gVC.controller) {
        PadVCSetButton(gVC, (owners.allObjects.count ? 1.0 : 0.0), element);
    }
}

static void PadSetStickForOwner(PadItem *owner, BOOL left, float x, float y) {
    if (!owner) return;
    NSString *key = left ? @"LS" : @"RS";
    NSString *element = left ? GCInputLeftThumbstick : GCInputRightThumbstick;
    gStickOwners[key] = owner;
    // Apple’s custom-thumbstick example passes normalized axis values directly
    // in the -1...+1 range. CGPointZero is the neutral thumbstick position.
    // Do NOT convert stick axes to 0...1: that creates a permanent +0.5 drift.
    x = MAX(-1.0f, MIN(1.0f, x));
    y = MAX(-1.0f, MIN(1.0f, y));
    CGPoint p = CGPointMake(x, y);
    gStickPositions[key] = [NSValue valueWithCGPoint:p];
    if (gVC && gVCConnected && gVC.controller) {
        PadVCSetPosition(gVC, p, element);
    }
}

static void PadReleaseStickForOwner(PadItem *owner, BOOL left) {
    if (!owner) return;
    NSString *key = left ? @"LS" : @"RS";
    if (gStickOwners[key] != owner) return;
    [gStickOwners removeObjectForKey:key];
    [gStickPositions removeObjectForKey:key];
    NSString *element = left ? GCInputLeftThumbstick : GCInputRightThumbstick;
    if (gVC && gVCConnected && gVC.controller) {
        PadVCSetPosition(gVC, CGPointZero, element);
    }
}

static void PadResendInputs(void) {
    if (gVC && gVCConnected && gVC.controller) {
        for (NSString *key in @[@"START", @"A", @"B", @"X", @"Y", @"L1", @"R1", @"L2", @"R2"]) {
            NSString *element = ButtonElementForKey(key);
            BOOL down = PadOwnersForKey(key).allObjects.count > 0;
            if (element) PadVCSetButton(gVC, (down ? 1.0 : 0.0), element);
        }
        if (gStickPositions[@"LS"])
            PadVCSetPosition(gVC, gStickPositions[@"LS"].CGPointValue, GCInputLeftThumbstick);
        else
            PadVCSetPosition(gVC, CGPointZero, GCInputLeftThumbstick);
        if (gStickPositions[@"RS"])
            PadVCSetPosition(gVC, gStickPositions[@"RS"].CGPointValue, GCInputRightThumbstick);
        else
            PadVCSetPosition(gVC, CGPointZero, GCInputRightThumbstick);
    }
    PadUpdateDpad();
}

static void PadForceReleaseAll(void) {
    if (gRoot) for (PadItem *it in [gRoot.items copy]) [it releaseInput];
    [gButtonOwners removeAllObjects];
    [gStickOwners removeAllObjects];
    [gStickPositions removeAllObjects];
    if (gVC && gVCConnected && gVC.controller) {
        PadVCSetPosition(gVC, CGPointZero, GCInputLeftThumbstick);
        PadVCSetPosition(gVC, CGPointZero, GCInputRightThumbstick);
        for (NSString *key in @[@"START", @"A", @"B", @"X", @"Y", @"L1", @"R1", @"L2", @"R2"]) {
            NSString *element = ButtonElementForKey(key);
            if (element) PadVCSetButton(gVC, 0, element);
        }
    }
    if (gDpadVC && gDpadVCConnected && gDpadVC.controller)
        PadVCSetPosition(gDpadVC, CGPointMake(0.5, 0.5), GCInputDirectionPad);
}

static NSArray<NSString *> *AllKeys(void) {
    return @[@"A", @"B", @"X", @"Y", @"L1", @"R1", @"L2", @"R2",
             @"UP", @"DOWN", @"LEFT", @"RIGHT", @"LS", @"RS", @"START"];
}

static NSString *PadLabel(NSString *k) {
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = @{@"START":@"START", @"UP":@"▲", @"DOWN":@"▼", @"LEFT":@"◀", @"RIGHT":@"▶"}; });
    return m[k] ?: k;
}



@implementation PadItem
- (instancetype)initWithKey:(NSString *)k fx:(CGFloat)fx fy:(CGFloat)fy size:(CGFloat)s alpha:(CGFloat)a {
    self = [super initWithFrame:CGRectMake(0, 0, s, s)];
    if (!self) return nil;
    _key = [k copy]; _fx = fx; _fy = fy; _diameter = s; _opac = a;
    self.multipleTouchEnabled = YES; self.exclusiveTouch = NO;
    self.layer.borderWidth = 2;
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.7].CGColor;
    self.backgroundColor = [UIColor colorWithWhite:1 alpha:0.15];
    if ([self isStick]) {
        _knob = [UIView new]; _knob.userInteractionEnabled = NO;
        _knob.backgroundColor = [UIColor colorWithWhite:1 alpha:0.5];
        [self addSubview:_knob];

    } else {
        _label = [UILabel new]; _label.userInteractionEnabled = NO;
        _label.textAlignment = NSTextAlignmentCenter; _label.textColor = UIColor.whiteColor;
        _label.text = PadLabel(k); _label.adjustsFontSizeToFitWidth = YES; _label.minimumScaleFactor = 0.5;
        [self addSubview:_label];
    }
    [self applyStyle];
    return self;
}
- (BOOL)isStick { return [_key isEqualToString:@"LS"] || [_key isEqualToString:@"RS"]; }
- (void)applyStyle {
    CGFloat d = _diameter; self.bounds = CGRectMake(0, 0, d, d); self.layer.cornerRadius = d / 2;
    self.alpha = MAX(0.1, MIN(1.0, _opac));
    if (_knob) { CGFloat kd = d * 0.42; _knob.bounds = CGRectMake(0, 0, kd, kd); _knob.layer.cornerRadius = kd / 2; _knob.center = CGPointMake(d/2, d/2); }
    else { _label.frame = CGRectInset(self.bounds, 4, 4); _label.font = [UIFont boldSystemFontOfSize:MAX(10, d * 0.3)]; }
}
- (void)setSel:(BOOL)s { self.layer.borderWidth = s ? 3 : 2; self.layer.borderColor = (s ? UIColor.yellowColor : [UIColor colorWithWhite:1 alpha:0.7]).CGColor; }
- (void)setPressedUI:(BOOL)p { if (![self isStick]) self.backgroundColor = [UIColor colorWithWhite:1 alpha:(p ? 0.5 : 0.15)]; }
- (void)didMoveToWindow { [super didMoveToWindow]; if (!self.window) [self releaseInput]; }
- (void)releaseInput {
    _inputActive = NO;
    _activeTouch = nil;
    if ([self isStick]) {
        if (_knob) _knob.center = CGPointMake(_diameter/2, _diameter/2);
        PadReleaseStickForOwner(self, [_key isEqualToString:@"LS"]);
    } else {
        NSString *pressedKey = _activeInputKey ?: _key;
        if (pressedKey.length) PadSetButtonForOwner(self, pressedKey, NO);
        _activeInputKey = nil;
        [self setPressedUI:NO];
    }
}
- (void)validateTouch {
    if (!_activeTouch || !_inputActive) return;
    UITouchPhase phase = _activeTouch.phase;
    if (phase == UITouchPhaseEnded || phase == UITouchPhaseCancelled) [self releaseInput];
}
- (void)updateStickAtPoint:(CGPoint)p {
    CGFloat r = self.bounds.size.width / 2;
    if (r < 1) return;
    CGFloat dx = p.x-r, dy = p.y-r, len = hypot(dx,dy);
    if (len > r && len > 0) { dx *= r/len; dy *= r/len; }
    _knob.center = CGPointMake(r+dx, r+dy);
    float x = dx/r, y = -dy/r;
    if (hypotf(x,y) < 0.06f) x = y = 0;
    PadSetStickForOwner(self, [_key isEqualToString:@"LS"], x, y);
}
- (UITouch *)myTouch:(NSSet<UITouch *> *)touches {
    return (_activeTouch && [touches containsObject:_activeTouch]) ? _activeTouch : nil;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_activeTouch) return;
    UITouch *t = nil;
    for (UITouch *x in touches) {
        if (x.view == self) { t = x; break; }
    }
    if (!t) return;

    _activeTouch = t;
    if (gEdit) {
        gSel = self;
        CGPoint p = [t locationInView:self.superview];
        _grab = CGPointMake(p.x-self.center.x, p.y-self.center.y);
        [gRoot refreshSelection];
        return;
    }

    _inputActive = YES;
    if ([self isStick]) {
        [self updateStickAtPoint:[t locationInView:self]];
    } else {
        _activeInputKey = _key;
        [self setPressedUI:YES];
        PadSetButtonForOwner(self, _activeInputKey, YES);
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = [self myTouch:touches];
    if (!t) return;

    if (gEdit) {
        UIView *sv = self.superview;
        CGPoint p = [t locationInView:sv];
        CGFloat w = MAX(1, sv.bounds.size.width), h = MAX(1, sv.bounds.size.height);
        CGFloat cx = MAX(0, MIN(w, p.x-_grab.x));
        CGFloat cy = MAX(0, MIN(h, p.y-_grab.y));
        self.center = CGPointMake(cx,cy);
        _fx = cx/w; _fy = cy/h;
        return;
    }

    if ([self isStick]) {
        [self updateStickAtPoint:[t locationInView:self]];
        return;
    }

    if (PadIsDpadKey(_key)) {
        CGPoint p = [t locationInView:self.superview];
        UIView *hit = [self.superview hitTest:p withEvent:nil];
        NSString *nextKey = ([hit isKindOfClass:PadItem.class] &&
                             PadIsDpadKey(((PadItem *)hit).key))
                            ? ((PadItem *)hit).key : nil;
        if (![(nextKey ?: @"") isEqualToString:(_activeInputKey ?: @"")]) {
            if (_activeInputKey) PadSetButtonForOwner(self, _activeInputKey, NO);
            _activeInputKey = [nextKey copy];
            if (_activeInputKey) PadSetButtonForOwner(self, _activeInputKey, YES);
            [self setPressedUI:(_activeInputKey != nil)];
        }
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (![self myTouch:touches]) return;
    if (gEdit) {
        _activeTouch = nil;
        return;
    }
    [self releaseInput];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (![self myTouch:touches]) return;
    if (gEdit) _activeTouch = nil;
    else [self releaseInput];
}
@end

@implementation PadPassView
- (instancetype)initWithFrame:(CGRect)f {
    self = [super initWithFrame:f]; if (!self) return nil;
    self.backgroundColor = UIColor.clearColor; self.multipleTouchEnabled = YES;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _items = [NSMutableArray new]; [self buildGearAndPanel]; [self loadLayout]; return self;
}
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e]; return (v == self) ? nil : v;
}
- (void)layoutSubviews {
    [super layoutSubviews]; CGFloat w=self.bounds.size.width, h=self.bounds.size.height;
    for (PadItem *it in _items) it.center=CGPointMake(it.fx*w,it.fy*h);
    _gear.center=CGPointMake(w/2,self.safeAreaInsets.top+24); gPanel.center=CGPointMake(w/2,h/2);
    [self bringSubviewToFront:_gear]; [self bringSubviewToFront:gPanel];
}
- (UILabel *)labelAt:(CGRect)r text:(NSString *)t {
    UILabel *l=[[UILabel alloc] initWithFrame:r]; l.text=t; l.textColor=UIColor.whiteColor; l.font=[UIFont systemFontOfSize:14]; [gPanel addSubview:l]; return l;
}
- (UIButton *)btnAt:(CGRect)r title:(NSString *)t action:(SEL)a {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem]; b.frame=r; [b setTitle:t forState:UIControlStateNormal];
    b.backgroundColor=[UIColor colorWithWhite:1 alpha:0.18]; b.layer.cornerRadius=8; [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside]; [gPanel addSubview:b]; return b;
}
- (void)buildGearAndPanel {
    _gear=[UIButton buttonWithType:UIButtonTypeSystem]; _gear.frame=CGRectMake(0,0,44,44); [_gear setTitle:@"⚙︎" forState:UIControlStateNormal];
    _gear.titleLabel.font=[UIFont systemFontOfSize:22]; [_gear setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _gear.backgroundColor=[UIColor colorWithWhite:0 alpha:0.35]; _gear.layer.cornerRadius=22; _gear.alpha=0.6;
    [_gear addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside]; [self addSubview:_gear];
    gPanel=[[UIView alloc] initWithFrame:CGRectMake(0,0,290,305)]; gPanel.backgroundColor=[UIColor colorWithWhite:0 alpha:0.85]; gPanel.layer.cornerRadius=14; gPanel.hidden=YES; [self addSubview:gPanel];
    [self labelAt:CGRectMake(14,10,200,24) text:@"Раскладка"];
    [self labelAt:CGRectMake(14,44,120,28) text:@"Редактирование"];
    _editSw=[[UISwitch alloc] initWithFrame:CGRectMake(220,42,51,31)]; [_editSw addTarget:self action:@selector(editToggled:) forControlEvents:UIControlEventValueChanged]; [gPanel addSubview:_editSw];
    [self labelAt:CGRectMake(14,86,50,24) text:@"Размер"];
    _sizeSl=[[UISlider alloc] initWithFrame:CGRectMake(70,86,205,24)]; _sizeSl.minimumValue=36; _sizeSl.maximumValue=240; _sizeSl.value=64; [_sizeSl addTarget:self action:@selector(sizeChanged) forControlEvents:UIControlEventValueChanged]; [gPanel addSubview:_sizeSl];
    [self labelAt:CGRectMake(14,124,50,24) text:@"Прозр."];
    _alphaSl=[[UISlider alloc] initWithFrame:CGRectMake(70,124,205,24)]; _alphaSl.minimumValue=0.1; _alphaSl.maximumValue=1; _alphaSl.value=0.6; [_alphaSl addTarget:self action:@selector(alphaChanged) forControlEvents:UIControlEventValueChanged]; [gPanel addSubview:_alphaSl];
    _typeBtn=[self btnAt:CGRectMake(14,166,125,36) title:@"Тип: A" action:@selector(cycleType)];
    [self btnAt:CGRectMake(151,166,125,36) title:@"Добавить" action:@selector(addTapped)];
    [self btnAt:CGRectMake(14,212,125,36) title:@"Удалить" action:@selector(deleteTapped)];
    [self btnAt:CGRectMake(151,212,125,36) title:@"Сброс" action:@selector(resetTapped)];
    [self btnAt:CGRectMake(14,258,125,36) title:@"Сохранить" action:@selector(saveTapped)];
    [self btnAt:CGRectMake(151,258,125,36) title:@"Закрыть" action:@selector(togglePanel)];
}
- (void)togglePanel { gPanel.hidden=!gPanel.hidden; [self bringSubviewToFront:gPanel]; }
- (void)editToggled:(UISwitch *)s {
    gEdit=s.on;
    for (PadItem *it in _items) {
        [it releaseInput];
    }
    [self refreshSelection];
}
- (void)refreshSelection { for (PadItem *it in _items) [it setSel:(gEdit && it==gSel)]; if (gSel) { _sizeSl.value=gSel.diameter; _alphaSl.value=gSel.opac; } }
- (void)sizeChanged { if (!gSel) return; gSel.diameter=_sizeSl.value; [gSel applyStyle]; }
- (void)alphaChanged { if (!gSel) return; gSel.opac=_alphaSl.value; [gSel applyStyle]; }
- (void)cycleType { _typeIdx=(_typeIdx+1)%AllKeys().count; [_typeBtn setTitle:[NSString stringWithFormat:@"Тип: %@",AllKeys()[_typeIdx]] forState:UIControlStateNormal]; }
- (PadItem *)addKey:(NSString *)k fx:(CGFloat)fx fy:(CGFloat)fy size:(CGFloat)s alpha:(CGFloat)a {
    if ([k isEqualToString:@"LS"] || [k isEqualToString:@"RS"]) for (PadItem *old in _items) if ([old.key isEqualToString:k]) return old;
    PadItem *it=[[PadItem alloc] initWithKey:k fx:fx fy:fy size:s alpha:a]; [_items addObject:it]; [self insertSubview:it belowSubview:_gear]; [self setNeedsLayout]; return it;
}
- (void)addTapped { NSString *k=AllKeys()[_typeIdx]; BOOL stick=[k isEqualToString:@"LS"]||[k isEqualToString:@"RS"]; gSel=[self addKey:k fx:0.5 fy:0.5 size:(stick?140:60) alpha:0.6]; _editSw.on=YES; gEdit=YES; [self refreshSelection]; }
- (void)deleteTapped { if (!gSel) return; [gSel releaseInput]; [_items removeObject:gSel]; [gSel removeFromSuperview]; gSel=nil; [self refreshSelection]; }
- (void)resetTapped { for (PadItem *it in [_items copy]) { [it releaseInput]; [it removeFromSuperview]; } [_items removeAllObjects]; gSel=nil; [self buildDefault]; [self refreshSelection]; }
- (void)saveTapped {
    NSMutableArray *arr=[NSMutableArray new];
    for (PadItem *it in _items) [arr addObject:@{@"k":it.key,@"x":@(it.fx),@"y":@(it.fy),@"s":@(it.diameter),@"a":@(it.opac)}];
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:kLayoutKey]; [[NSUserDefaults standardUserDefaults] synchronize];
}
- (void)buildDefault {
    [self addKey:@"LS" fx:0.14 fy:0.70 size:150 alpha:0.5]; [self addKey:@"RS" fx:0.64 fy:0.76 size:130 alpha:0.5];
    [self addKey:@"A" fx:0.88 fy:0.82 size:58 alpha:0.6]; [self addKey:@"B" fx:0.95 fy:0.68 size:58 alpha:0.6];
    [self addKey:@"X" fx:0.81 fy:0.68 size:58 alpha:0.6]; [self addKey:@"Y" fx:0.88 fy:0.54 size:58 alpha:0.6];
    [self addKey:@"L2" fx:0.06 fy:0.10 size:54 alpha:0.6]; [self addKey:@"L1" fx:0.06 fy:0.25 size:54 alpha:0.6];
    [self addKey:@"R2" fx:0.94 fy:0.10 size:54 alpha:0.6]; [self addKey:@"R1" fx:0.94 fy:0.25 size:54 alpha:0.6];
    [self addKey:@"START" fx:0.50 fy:0.10 size:58 alpha:0.72];
    [self addKey:@"UP" fx:0.31 fy:0.61 size:48 alpha:0.62]; [self addKey:@"LEFT" fx:0.245 fy:0.75 size:48 alpha:0.62];
    [self addKey:@"RIGHT" fx:0.375 fy:0.75 size:48 alpha:0.62]; [self addKey:@"DOWN" fx:0.31 fy:0.89 size:48 alpha:0.62];
}
- (void)loadLayout {
    NSArray *arr=[[NSUserDefaults standardUserDefaults] arrayForKey:kLayoutKey];
    if (!arr.count) { [self buildDefault]; return; }
    for (NSDictionary *d in arr) { NSString *k=d[@"k"]; if (![AllKeys() containsObject:k]) continue;
        [self addKey:k fx:[d[@"x"] doubleValue] fy:[d[@"y"] doubleValue] size:[d[@"s"] doubleValue] alpha:[d[@"a"] doubleValue]]; }
    if (!_items.count) { [self buildDefault]; return; }
    BOOL hasStart=NO; for (PadItem *it in _items) if ([it.key isEqualToString:@"START"]) { hasStart=YES; break; }
    if (!hasStart) [self addKey:@"START" fx:0.50 fy:0.10 size:58 alpha:0.72];
    BOOL hasDpad=NO; for (PadItem *it in _items) if (PadIsDpadKey(it.key)) { hasDpad=YES; break; }
    if (!hasDpad) {
        [self addKey:@"UP" fx:0.31 fy:0.61 size:48 alpha:0.62]; [self addKey:@"LEFT" fx:0.245 fy:0.75 size:48 alpha:0.62];
        [self addKey:@"RIGHT" fx:0.375 fy:0.75 size:48 alpha:0.62]; [self addKey:@"DOWN" fx:0.31 fy:0.89 size:48 alpha:0.62];
    }
}
@end

#pragma mark - Virtual controllers

static GCVirtualController *CreateVirtualController(NSSet<NSString *> *elements, NSString *tag) {
    if (@available(iOS 15.0, *)) {
        GCVirtualControllerConfiguration *cfg=[GCVirtualControllerConfiguration new];
        cfg.elements=elements;
        if (@available(iOS 17.0, *)) cfg.hidden=YES;
        @try { return [[GCVirtualController alloc] initWithConfiguration:cfg]; }
        @catch (NSException *e) { NSLog(@"[Pad] %@ init failed: %@",tag,e.reason); return nil; }
    }
    return nil;
}

static void ConnectMainVirtualController(void) {
    if (gVC || gVCConnecting) return;

    // Main controller: thumbsticks and action buttons only.
    // Apple omits the D-pad if it shares a configuration with the left stick.
    GCVirtualController *candidate=CreateVirtualController(
        [NSSet setWithObjects:GCInputLeftThumbstick, GCInputRightThumbstick,
         GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY,
         GCInputLeftShoulder, GCInputRightShoulder,
         GCInputLeftTrigger, GCInputRightTrigger, GCInputButtonMenu, nil], @"Main controller");
    if (!candidate) return;

    gVC=candidate;
    gVCConnecting=YES;
    [candidate connectWithReplyHandler:^(NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            gVCConnecting=NO;
            if (gVC != candidate) return;
            gVCConnected=(err==nil && candidate.controller!=nil);
            if (gVCConnected) candidate.controller.playerIndex = GCControllerPlayerIndex1;
            if (gDpadVCConnected && gDpadVC.controller) gDpadVC.controller.playerIndex = GCControllerPlayerIndex1;
            if (!gVCConnected) {
                NSLog(@"[Pad] Main controller connect failed: %@", err);
                [candidate disconnect];
                gVC=nil;
            } else {
                NSLog(@"[Pad] Main controller connected; controllers=%lu",
                      (unsigned long)GCController.controllers.count);
                PadResendInputs();
            }
        });
    }];
}

static void ConnectDpadVirtualController(void) {
    if (gDpadVC || gDpadVCConnecting || gDpadAttempted) return;

    // D-pad plus RIGHT stick forces an extended-gamepad profile. The right
    // stick on this secondary device is unused; the main controller owns both
    // real sticks. Do not add GCInputLeftThumbstick here: Apple drops the D-pad.
    GCVirtualController *candidate=CreateVirtualController(
        [NSSet setWithObjects:GCInputDirectionPad, GCInputRightThumbstick, nil], @"D-pad controller");
    if (!candidate) {
        gDpadAttempted=YES;
        ConnectMainVirtualController();
        return;
    }

    gDpadVC=candidate;
    gDpadVCConnecting=YES;
    [candidate connectWithReplyHandler:^(NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            gDpadVCConnecting=NO;
            gDpadAttempted=YES;
            if (gDpadVC != candidate) return;
            gDpadVCConnected=(err==nil && candidate.controller!=nil);
            if (gDpadVCConnected) {
                candidate.controller.playerIndex = GCControllerPlayerIndex1;
                gMergedDpadElement = candidate.controller.extendedGamepad.dpad;
                if (!gMergedDpadElement && candidate.controller.microGamepad)
                    gMergedDpadElement = candidate.controller.microGamepad.dpad;
            }
            if (gVCConnected && gVC.controller) gVC.controller.playerIndex = GCControllerPlayerIndex1;
            if (!gDpadVCConnected) {
                NSLog(@"[Pad] D-pad controller connect failed: %@", err);
                [candidate disconnect];
                gDpadVC=nil;
            } else {
                NSLog(@"[Pad] D-pad controller connected; extendedDpad=%@ mergedElement=%@",
                      candidate.controller.extendedGamepad.dpad ? @"YES" : @"NO",
                      gMergedDpadElement ? @"YES" : @"NO");
                PadUpdateDpad();
            }
            // D-pad must exist before the main controller is exposed to the game,
            // otherwise the game may cache the main controller's unused D-pad.
            ConnectMainVirtualController();
        });
    }];
}

static void SetupVC(void) {
    if (!gDpadVC && !gDpadVCConnecting && !gDpadAttempted) {
        ConnectDpadVirtualController();
        return;
    }
    if (gDpadAttempted && !gVC && !gVCConnecting) ConnectMainVirtualController();
}

#pragma mark - Overlay
static UIWindowScene *ActiveScene(void) {
    UIWindowScene *fallback=nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) {
        if (s.activationState==UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
        if (!fallback && s.activationState==UISceneActivationStateForegroundInactive) fallback=(UIWindowScene *)s;
    }
    return fallback;
}
static BOOL IsKeyboardWindow(UIWindow *w) {
    NSString *cn=NSStringFromClass(w.class); return [cn containsString:@"Keyboard"] || [cn containsString:@"TextEffects"];
}
static UIWindow *FindKeyWindow(void) {
    UIWindowScene *sc=ActiveScene();
    for (UIWindow *w in sc.windows) if (w.isKeyWindow && !w.hidden && !IsKeyboardWindow(w)) return w;
    for (UIWindow *w in sc.windows) if (!w.hidden && w.alpha>0.01 && !IsKeyboardWindow(w)) return w;
    return UIApplication.sharedApplication.keyWindow;
}
static void AttachOverlay(void) {
    UIWindow *kw=FindKeyWindow(); if (!kw) return;
    if (!gRoot) gRoot=[[PadPassView alloc] initWithFrame:kw.bounds];
    if (gRoot.superview!=kw) { [gRoot removeFromSuperview]; gRoot.frame=kw.bounds; [kw addSubview:gRoot]; }
    if (!CGRectEqualToRect(gRoot.frame,kw.bounds)) gRoot.frame=kw.bounds;
    [kw bringSubviewToFront:gRoot];
}
static void Tick(void) {
    SetupVC(); AttachOverlay();
    if (UIApplication.sharedApplication.applicationState==UIApplicationStateActive && gRoot)
        for (PadItem *it in [gRoot.items copy]) [it validateTouch];
}

__attribute__((constructor)) static void PadInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gButtonOwners=[NSMutableDictionary new]; gStickOwners=[NSMutableDictionary new]; gStickPositions=[NSMutableDictionary new];
        PadInstallControllerMergeHooks();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            Tick();
            NSTimer *timer=[NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *t){ Tick(); }];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
            NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
            void (^again)(NSNotification *)=^(NSNotification *n){ if (!gDpadVCConnected && !gDpadVCConnecting) gDpadAttempted=NO; Tick(); dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{Tick();}); };
            [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:again];
            [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:again];
            [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){ PadForceReleaseAll(); }];
            [nc addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                GCController *gone=n.object;
                if (gVC && gone==gVC.controller) {
                    gVCConnected=NO; gVC=nil; gVCConnecting=NO;
                }
                if (gDpadVC && gone==gDpadVC.controller) {
                    gDpadVCConnected=NO; gDpadVC=nil; gDpadVCConnecting=NO; gDpadAttempted=NO; gMergedDpadElement=nil;
                    if (gVC) {
                        GCVirtualController *oldMain=gVC;
                        gVC=nil; gVCConnected=NO; gVCConnecting=NO;
                        [oldMain disconnect];
                    }
                }
                PadForceReleaseAll(); SetupVC();
            }];
        });
    });
}
