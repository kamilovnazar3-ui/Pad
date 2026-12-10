#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <math.h>
#import <dlfcn.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>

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

// The game's XInput bridge reads SDL logical gamepad buttons 11..14 for D-pad.
// Route our overlay into the already-open Touch Controller's SDL virtual joystick.
typedef int32_t SDLJoystickID;
typedef void *SDLGamepadRef;
typedef void *SDLJoystickRef;
typedef SDLJoystickID *(*SDLGetGamepadsFn)(int *);
typedef SDLGamepadRef (*SDLGetGamepadFromIDFn)(SDLJoystickID);
typedef SDLJoystickRef (*SDLGetGamepadJoystickFn)(SDLGamepadRef);
typedef char *(*SDLGetGamepadMappingFn)(SDLGamepadRef);
typedef const char *(*SDLGetGamepadNameFn)(SDLGamepadRef);
typedef bool (*SDLIsJoystickVirtualFn)(SDLJoystickID);
typedef int (*SDLGetNumJoystickButtonsFn)(SDLJoystickRef);
typedef int (*SDLGetNumJoystickHatsFn)(SDLJoystickRef);
typedef bool (*SDLSetJoystickVirtualButtonFn)(SDLJoystickRef, int, bool);
typedef bool (*SDLSetJoystickVirtualHatFn)(SDLJoystickRef, int, uint8_t);
typedef void (*SDLUpdateJoysticksFn)(void);
typedef void (*SDLFreeFn)(void *);

typedef struct {
    int type; // 0=unmapped, 1=button, 2=hat
    int index;
    uint8_t mask;
} PadSDLBinding;

static void *gSDLHandle;
static SDLGetGamepadsFn gSDLGetGamepads;
static SDLGetGamepadFromIDFn gSDLGetGamepadFromID;
static SDLGetGamepadJoystickFn gSDLGetGamepadJoystick;
static SDLGetGamepadMappingFn gSDLGetGamepadMapping;
static SDLGetGamepadNameFn gSDLGetGamepadName;
static SDLIsJoystickVirtualFn gSDLIsJoystickVirtual;
static SDLGetNumJoystickButtonsFn gSDLGetNumJoystickButtons;
static SDLGetNumJoystickHatsFn gSDLGetNumJoystickHats;
static SDLSetJoystickVirtualButtonFn gSDLSetJoystickVirtualButton;
static SDLSetJoystickVirtualHatFn gSDLSetJoystickVirtualHat;
static SDLUpdateJoysticksFn gSDLUpdateJoysticks;
static SDLFreeFn gSDLFree;
static SDLJoystickRef gDpadSDLJoystick;
static PadSDLBinding gDpadSDLBindings[4]; // UP, DOWN, LEFT, RIGHT
static BOOL gDpadSDLReady;
static BOOL gDpadSDLUnavailable;
static BOOL gDpadSDLResolveLogged;
static BOOL gDpadSDLDeviceLogged;
static BOOL gDpadSDLApplyErrorLogged;

static void *PadSDLFindSymbol(const char *name) {
    void *symbol = dlsym(RTLD_DEFAULT, name);
    if (symbol) return symbol;
    if (!gSDLHandle) {
        NSString *path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/libSDL3.0.dylib"];
        gSDLHandle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    }
    return gSDLHandle ? dlsym(gSDLHandle, name) : NULL;
}

static BOOL PadResolveSDL(void) {
    if (!gSDLGetGamepads) gSDLGetGamepads = (SDLGetGamepadsFn)PadSDLFindSymbol("SDL_GetGamepads");
    if (!gSDLGetGamepadFromID) gSDLGetGamepadFromID = (SDLGetGamepadFromIDFn)PadSDLFindSymbol("SDL_GetGamepadFromID");
    if (!gSDLGetGamepadJoystick) gSDLGetGamepadJoystick = (SDLGetGamepadJoystickFn)PadSDLFindSymbol("SDL_GetGamepadJoystick");
    if (!gSDLGetGamepadMapping) gSDLGetGamepadMapping = (SDLGetGamepadMappingFn)PadSDLFindSymbol("SDL_GetGamepadMapping");
    if (!gSDLGetGamepadName) gSDLGetGamepadName = (SDLGetGamepadNameFn)PadSDLFindSymbol("SDL_GetGamepadName");
    if (!gSDLIsJoystickVirtual) gSDLIsJoystickVirtual = (SDLIsJoystickVirtualFn)PadSDLFindSymbol("SDL_IsJoystickVirtual");
    if (!gSDLGetNumJoystickButtons) gSDLGetNumJoystickButtons = (SDLGetNumJoystickButtonsFn)PadSDLFindSymbol("SDL_GetNumJoystickButtons");
    if (!gSDLGetNumJoystickHats) gSDLGetNumJoystickHats = (SDLGetNumJoystickHatsFn)PadSDLFindSymbol("SDL_GetNumJoystickHats");
    if (!gSDLSetJoystickVirtualButton) gSDLSetJoystickVirtualButton = (SDLSetJoystickVirtualButtonFn)PadSDLFindSymbol("SDL_SetJoystickVirtualButton");
    if (!gSDLSetJoystickVirtualHat) gSDLSetJoystickVirtualHat = (SDLSetJoystickVirtualHatFn)PadSDLFindSymbol("SDL_SetJoystickVirtualHat");
    if (!gSDLUpdateJoysticks) gSDLUpdateJoysticks = (SDLUpdateJoysticksFn)PadSDLFindSymbol("SDL_UpdateJoysticks");
    if (!gSDLFree) gSDLFree = (SDLFreeFn)PadSDLFindSymbol("SDL_free");

    BOOL ok = gSDLGetGamepads && gSDLGetGamepadFromID && gSDLGetGamepadJoystick &&
              gSDLGetGamepadMapping && gSDLGetGamepadName && gSDLIsJoystickVirtual &&
              gSDLSetJoystickVirtualButton && gSDLSetJoystickVirtualHat && gSDLFree;
    if (!ok && !gDpadSDLResolveLogged) {
        NSLog(@"[Pad-SDL] required SDL3 symbols unavailable; waiting");
        gDpadSDLResolveLogged = YES;
    }
    if (ok) gDpadSDLResolveLogged = NO;
    return ok;
}

static PadSDLBinding PadParseSDLBinding(NSString *mapping, NSString *name) {
    PadSDLBinding result = {0, 0, 0};
    NSString *prefix = [name stringByAppendingString:@":"];
    for (NSString *part in [mapping componentsSeparatedByString:@","]) {
        if (![part hasPrefix:prefix]) continue;
        NSString *value = [part substringFromIndex:prefix.length];
        if ([value hasPrefix:@"b"]) {
            result.type = 1;
            result.index = [[value substringFromIndex:1] intValue];
            return result;
        }
        if ([value hasPrefix:@"h"]) {
            NSArray *bits = [[value substringFromIndex:1] componentsSeparatedByString:@"."];
            if (bits.count == 2) {
                result.type = 2;
                result.index = [bits[0] intValue];
                result.mask = (uint8_t)[bits[1] intValue];
                return result;
            }
        }
    }
    return result;
}

static BOOL PadEnsureSDLJoystick(void) {
    if (gDpadSDLReady) return YES;
    if (gDpadSDLUnavailable || !PadResolveSDL()) return NO;

    int count = 0;
    SDLJoystickID *ids = gSDLGetGamepads(&count);
    if (!ids || count <= 0) {
        if (ids) gSDLFree(ids);
        return NO; // SDL/XInput has not opened the gamepad yet; retry next tick.
    }

    SDLGamepadRef gamepad = NULL;
    SDLJoystickID chosenID = 0;
    for (int i = 0; i < count; i++) {
        SDLGamepadRef candidate = gSDLGetGamepadFromID(ids[i]);
        if (!candidate) continue;
        const char *name = gSDLGetGamepadName(candidate);
        // XInput pad 0 is the first enumerated gamepad in this app.
        if (!gamepad || (name && strstr(name, "Touch Controller"))) {
            gamepad = candidate;
            chosenID = ids[i];
            if (name && strstr(name, "Touch Controller")) break;
        }
    }
    gSDLFree(ids);
    if (!gamepad) return NO;

    const char *rawName = gSDLGetGamepadName(gamepad);
    SDLJoystickRef joystick = gSDLGetGamepadJoystick(gamepad);
    if (!joystick) return NO;

    if (!gSDLIsJoystickVirtual(chosenID)) {
        NSLog(@"[Pad-SDL] %@ is not an SDL virtual joystick; refusing unsafe virtual-button writes",
              rawName ? [NSString stringWithUTF8String:rawName] : @"gamepad");
        gDpadSDLUnavailable = YES;
        return NO;
    }

    char *rawMapping = gSDLGetGamepadMapping(gamepad);
    if (!rawMapping) {
        NSLog(@"[Pad-SDL] gamepad mapping unavailable; refusing guessed button indexes");
        gDpadSDLUnavailable = YES;
        return NO;
    }
    NSString *mapping = [NSString stringWithUTF8String:rawMapping] ?: @"";
    gSDLFree(rawMapping);

    gDpadSDLBindings[0] = PadParseSDLBinding(mapping, @"dpup");
    gDpadSDLBindings[1] = PadParseSDLBinding(mapping, @"dpdown");
    gDpadSDLBindings[2] = PadParseSDLBinding(mapping, @"dpleft");
    gDpadSDLBindings[3] = PadParseSDLBinding(mapping, @"dpright");

    BOOL any = NO;
    for (int i = 0; i < 4; i++) if (gDpadSDLBindings[i].type) any = YES;
    if (!any) {
        NSLog(@"[Pad-SDL] no D-pad bindings in Touch Controller mapping: %@", mapping);
        gDpadSDLUnavailable = YES;
        return NO;
    }

    gDpadSDLJoystick = joystick; // owned by the already-open SDL_Gamepad; do not close it.
    gDpadSDLReady = YES;
    if (!gDpadSDLDeviceLogged) {
        int buttons = gSDLGetNumJoystickButtons ? gSDLGetNumJoystickButtons(joystick) : -1;
        int hats = gSDLGetNumJoystickHats ? gSDLGetNumJoystickHats(joystick) : -1;
        NSLog(@"[Pad-SDL] using %@ virtual joystick; buttons=%d hats=%d mapping=%@",
              rawName ? [NSString stringWithUTF8String:rawName] : @"Touch Controller",
              buttons, hats, mapping);
        gDpadSDLDeviceLogged = YES;
    }
    return YES;
}

static void PadUpdateDpad(void) {
    if (!PadEnsureSDLJoystick()) return;

    BOOL active[4] = {
        PadOwnersForKey(@"UP").allObjects.count > 0,
        PadOwnersForKey(@"DOWN").allObjects.count > 0,
        PadOwnersForKey(@"LEFT").allObjects.count > 0,
        PadOwnersForKey(@"RIGHT").allObjects.count > 0
    };
    uint8_t hatValues[4] = {0, 0, 0, 0};
    BOOL hatUsed[4] = {NO, NO, NO, NO};

    for (int i = 0; i < 4; i++) {
        PadSDLBinding b = gDpadSDLBindings[i];
        if (b.type == 1) {
            if (!gSDLSetJoystickVirtualButton(gDpadSDLJoystick, b.index, active[i]) && !gDpadSDLApplyErrorLogged) {
                NSLog(@"[Pad-SDL] SDL_SetJoystickVirtualButton failed for direction %d button %d", i, b.index);
                gDpadSDLApplyErrorLogged = YES;
            }
        } else if (b.type == 2 && b.index >= 0 && b.index < 4) {
            hatUsed[b.index] = YES;
            if (active[i]) hatValues[b.index] |= b.mask;
        }
    }
    for (int h = 0; h < 4; h++) {
        if (hatUsed[h] && !gSDLSetJoystickVirtualHat(gDpadSDLJoystick, h, hatValues[h]) && !gDpadSDLApplyErrorLogged) {
            NSLog(@"[Pad-SDL] SDL_SetJoystickVirtualHat failed for hat %d", h);
            gDpadSDLApplyErrorLogged = YES;
        }
    }
    if (gSDLUpdateJoysticks) gSDLUpdateJoysticks();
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
    PadUpdateDpad();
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

    // Main controller: preserve the confirmed working sticks and action buttons.
    // D-pad is injected separately into the existing SDL gamepad mapping.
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

static void SetupVC(void) {
    ConnectMainVirtualController();
    BOOL wasReady = gDpadSDLReady;
    if (PadEnsureSDLJoystick() && !wasReady) PadUpdateDpad();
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
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            Tick();
            NSTimer *timer=[NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *t){ Tick(); }];
            [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
            NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
            void (^again)(NSNotification *)=^(NSNotification *n){ Tick(); dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.3*NSEC_PER_SEC)),dispatch_get_main_queue(),^{Tick();}); };
            [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:again];
            [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:again];
            [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){ PadForceReleaseAll(); }];
            [nc addObserverForName:GCControllerDidDisconnectNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
                GCController *gone=n.object;
                if (gVC && gone==gVC.controller) {
                    gVCConnected=NO; gVC=nil; gVCConnecting=NO;
                }
                gDpadSDLReady=NO; gDpadSDLJoystick=NULL; gDpadSDLUnavailable=NO;
                gDpadSDLDeviceLogged=NO; gDpadSDLApplyErrorLogged=NO;
                PadForceReleaseAll(); SetupVC();
            }];
        });
    });
}
