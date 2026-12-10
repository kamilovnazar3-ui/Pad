#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static uint32_t gButtons = 0;
static float gRightX = 0, gRightY = 0, gLeftX = 0, gLeftY = 0, gDpadX = 0, gDpadY = 0;

enum {
    BTN_A = 1<<0, BTN_B = 1<<1, BTN_X = 1<<2, BTN_Y = 1<<3,
    BTN_L1 = 1<<4, BTN_R1 = 1<<5, BTN_L2 = 1<<6, BTN_R2 = 1<<7,
    BTN_UP = 1<<8, BTN_DOWN = 1<<9, BTN_LEFT = 1<<10, BTN_RIGHT = 1<<11,
    BTN_MENU = 1<<12, BTN_OPT = 1<<13, BTN_L3 = 1<<14, BTN_R3 = 1<<15
};

static GCVirtualController *gHostVC = nil;
static BOOL (*orig_isPressed)(id, SEL);
static float (*orig_value)(id, SEL);

static BOOL hook_isPressed(id self, SEL _cmd) {
    GCExtendedGamepad *gp = gHostVC.controller.extendedGamepad;
    if (gp) {
        if (self == gp.buttonA) return (gButtons & BTN_A) != 0;
        if (self == gp.buttonB) return (gButtons & BTN_B) != 0;
        if (self == gp.buttonX) return (gButtons & BTN_X) != 0;
        if (self == gp.buttonY) return (gButtons & BTN_Y) != 0;
        if (self == gp.leftShoulder) return (gButtons & BTN_L1) != 0;
        if (self == gp.rightShoulder) return (gButtons & BTN_R1) != 0;
        if (self == gp.leftTrigger) return (gButtons & BTN_L2) != 0;
        if (self == gp.rightTrigger) return (gButtons & BTN_R2) != 0;
        if (self == gp.dpad.up) return (gButtons & BTN_UP) != 0;
        if (self == gp.dpad.down) return (gButtons & BTN_DOWN) != 0;
        if (self == gp.dpad.left) return (gButtons & BTN_LEFT) != 0;
        if (self == gp.dpad.right) return (gButtons & BTN_RIGHT) != 0;
        if (self == gp.buttonMenu) return (gButtons & BTN_MENU) != 0;
        if (self == gp.buttonOptions) return (gButtons & BTN_OPT) != 0;
        if (self == gp.leftThumbstickButton) return (gButtons & BTN_L3) != 0;
        if (self == gp.rightThumbstickButton) return (gButtons & BTN_R3) != 0;
    }
    return orig_isPressed ? orig_isPressed(self, _cmd) : NO;
}

static float hook_value(id self, SEL _cmd) {
    GCExtendedGamepad *gp = gHostVC.controller.extendedGamepad;
    if (gp) {
        if (self == gp.buttonA) return (gButtons & BTN_A) ? 1.0f : 0.0f;
        if (self == gp.buttonB) return (gButtons & BTN_B) ? 1.0f : 0.0f;
        if (self == gp.buttonX) return (gButtons & BTN_X) ? 1.0f : 0.0f;
        if (self == gp.buttonY) return (gButtons & BTN_Y) ? 1.0f : 0.0f;
        if (self == gp.leftShoulder) return (gButtons & BTN_L1) ? 1.0f : 0.0f;
        if (self == gp.rightShoulder) return (gButtons & BTN_R1) ? 1.0f : 0.0f;
        if (self == gp.leftTrigger) return (gButtons & BTN_L2) ? 1.0f : 0.0f;
        if (self == gp.rightTrigger) return (gButtons & BTN_R2) ? 1.0f : 0.0f;
        if (self == gp.dpad.up) return (gButtons & BTN_UP) ? 1.0f : 0.0f;
        if (self == gp.dpad.down) return (gButtons & BTN_DOWN) ? 1.0f : 0.0f;
        if (self == gp.dpad.left) return (gButtons & BTN_LEFT) ? 1.0f : 0.0f;
        if (self == gp.dpad.right) return (gButtons & BTN_RIGHT) ? 1.0f : 0.0f;
        if (self == gp.buttonMenu) return (gButtons & BTN_MENU) ? 1.0f : 0.0f;
        if (self == gp.buttonOptions) return (gButtons & BTN_OPT) ? 1.0f : 0.0f;
        if (self == gp.leftThumbstickButton) return (gButtons & BTN_L3) ? 1.0f : 0.0f;
        if (self == gp.rightThumbstickButton) return (gButtons & BTN_R3) ? 1.0f : 0.0f;
        if (self == gp.dpad.xAxis) return gDpadX;
        if (self == gp.dpad.yAxis) return gDpadY;
        if (self == gp.leftThumbstick.xAxis) return gLeftX;
        if (self == gp.leftThumbstick.yAxis) return gLeftY;
        if (self == gp.rightThumbstick.xAxis) return gRightX;
        if (self == gp.rightThumbstick.yAxis) return gRightY;
    }
    return orig_value ? orig_value(self, _cmd) : 0.0f;
}

static void installHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method mPress = class_getInstanceMethod([GCControllerButtonInput class], @selector(isPressed));
        if (mPress) orig_isPressed = (void *)method_setImplementation(mPress, (IMP)hook_isPressed);
        Method mVal = class_getInstanceMethod([GCControllerButtonInput class], @selector(value));
        if (mVal) orig_value = (void *)method_setImplementation(mVal, (IMP)hook_value);
        Method mAxisVal = class_getInstanceMethod([GCControllerAxisInput class], @selector(value));
        if (mAxisVal) method_setImplementation(mAxisVal, (IMP)hook_value);
    });
}
@interface PadPassThroughView : UIView
@end
@implementation PadPassThroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self) ? nil : hit;
}
@end

@interface PadControlItem : UIView
@property (nonatomic, copy) NSString *ctrlId;
@property (nonatomic, assign) uint32_t mask;
@property (nonatomic, assign) NSInteger stickType;
@property (nonatomic, assign) BOOL editMode;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIView *knobView;
@end

@implementation PadControlItem
- (instancetype)initWithId:(NSString *)cid name:(NSString *)name frame:(CGRect)frame mask:(uint32_t)mask {
    self = [super initWithFrame:frame];
    if (self) {
        _ctrlId = cid; _mask = mask;
        self.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.65];
        self.layer.cornerRadius = MIN(frame.size.width, frame.size.height) / 2.0;
        self.layer.borderWidth = 2.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.6].CGColor;
        self.multipleTouchEnabled = YES;
        _titleLabel = [[UILabel alloc] initWithFrame:self.bounds];
        _titleLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _titleLabel.text = name; _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter; _titleLabel.font = [UIFont boldSystemFontOfSize:14];
        [self addSubview:_titleLabel];
    }
    return self;
}

- (void)setupStickKnob {
    CGFloat ks = self.bounds.size.width * 0.42;
    _knobView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ks, ks)];
    _knobView.center = CGPointMake(self.bounds.size.width/2, self.bounds.size.height/2);
    _knobView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    _knobView.layer.cornerRadius = ks / 2.0;
    _knobView.userInteractionEnabled = NO;
    [self addSubview:_knobView];
}

- (void)updateTouch:(UITouch *)touch ended:(BOOL)ended {
    if (_editMode) {
        if (!ended) {
            CGPoint prev = [touch previousLocationInView:self.superview];
            CGPoint curr = [touch locationInView:self.superview];
            self.center = CGPointMake(self.center.x + (curr.x - prev.x), self.center.y + (curr.y - prev.y));
        } else {
            [[NSUserDefaults standardUserDefaults] setObject:NSStringFromCGPoint(self.center) forKey:[@"vpad_pos_" stringByAppendingString:_ctrlId]];
        }
        return;
    }
    if (_stickType > 0) {
        if (ended) {
            if (_stickType == 1) { gLeftX = 0; gLeftY = 0; _knobView.center = CGPointMake(self.bounds.size.width/2, self.bounds.size.height/2); }
            if (_stickType == 2) { gRightX = 0; gRightY = 0; _knobView.center = CGPointMake(self.bounds.size.width/2, self.bounds.size.height/2); }
            if (_stickType == 3) { gDpadX = 0; gDpadY = 0; gButtons &= ~(BTN_UP|BTN_DOWN|BTN_LEFT|BTN_RIGHT); }
            return;
        }
        CGPoint pt = [touch locationInView:self];
        CGFloat r = self.bounds.size.width / 2.0;
        CGFloat dx = (pt.x - r) / r, dy = (pt.y - r) / r;
        CGFloat dist = hypotf(dx, dy);
        if (dist > 1.0f) { dx /= dist; dy /= dist; }
        if (_stickType == 1) { gLeftX = dx; gLeftY = -dy; _knobView.center = CGPointMake(r + dx * (r * 0.6), r + dy * (r * 0.6)); }
        else if (_stickType == 2) { gRightX = dx; gRightY = -dy; _knobView.center = CGPointMake(r + dx * (r * 0.6), r + dy * (r * 0.6)); }
        else if (_stickType == 3) {
            gButtons &= ~(BTN_UP|BTN_DOWN|BTN_LEFT|BTN_RIGHT);
            gDpadX = (fabsf(dx) > 0.35f) ? (dx > 0 ? 1.0f : -1.0f) : 0.0f;
            gDpadY = (fabsf(dy) > 0.35f) ? (dy > 0 ? -1.0f : 1.0f) : 0.0f;
            if (dy < -0.35f) gButtons |= BTN_UP;
            if (dy >  0.35f) gButtons |= BTN_DOWN;
            if (dx < -0.35f) gButtons |= BTN_LEFT;
            if (dx >  0.35f) gButtons |= BTN_RIGHT;
        }
    } else {
        if (ended) { gButtons &= ~_mask; self.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.65]; }
        else { gButtons |= _mask; self.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.85]; }
    }
}
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self updateTouch:t.anyObject ended:NO]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self updateTouch:t.anyObject ended:NO]; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self updateTouch:t.anyObject ended:YES]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self updateTouch:t.anyObject ended:YES]; }
@end

static PadPassThroughView *gOverlay = nil;
static NSMutableArray<PadControlItem *> *gItems = nil;
static UIView *gSettingsPanel = nil;
static BOOL gIsEditing = NO;

static void applyVisualSettings(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    float scale = [ud objectForKey:@"vpad_scale"] ? [ud floatForKey:@"vpad_scale"] : 1.0f;
    float alpha = [ud objectForKey:@"vpad_alpha"] ? [ud floatForKey:@"vpad_alpha"] : 0.75f;
    for (PadControlItem *item in gItems) {
        NSString *visKey = [@"vpad_vis_" stringByAppendingString:item.ctrlId];
        BOOL visible = [ud objectForKey:visKey] ? [ud boolForKey:visKey] : YES;
        item.hidden = !visible;
        item.transform = CGAffineTransformMakeScale(scale, scale);
        item.alpha = alpha;
        item.editMode = gIsEditing;
        item.layer.borderColor = gIsEditing ? [UIColor systemYellowColor].CGColor : [UIColor colorWithWhite:1.0 alpha:0.6].CGColor;
    }
}

@interface PadMenuHandler : NSObject
@end
@implementation PadMenuHandler
+ (void)toggleMenu { gSettingsPanel.hidden = !gSettingsPanel.hidden; }
+ (void)toggleEdit:(UISwitch *)sw { gIsEditing = sw.isOn; applyVisualSettings(); }
+ (void)scaleChanged:(UISlider *)sl { [[NSUserDefaults standardUserDefaults] setFloat:sl.value forKey:@"vpad_scale"]; applyVisualSettings(); }
+ (void)alphaChanged:(UISlider *)sl { [[NSUserDefaults standardUserDefaults] setFloat:sl.value forKey:@"vpad_alpha"]; applyVisualSettings(); }
+ (void)toggleBtnVis:(UIButton *)btn {
    NSString *cid = btn.accessibilityIdentifier;
    NSString *visKey = [@"vpad_vis_" stringByAppendingString:cid];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL cur = [ud objectForKey:visKey] ? [ud boolForKey:visKey] : YES;
    [ud setBool:!cur forKey:visKey];
    btn.backgroundColor = !cur ? [UIColor systemGreenColor] : [UIColor colorWithWhite:0.25 alpha:1.0];
    applyVisualSettings();
}
+ (void)resetLayout {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    for (PadControlItem *item in gItems) {
        [ud removeObjectForKey:[@"vpad_pos_" stringByAppendingString:item.ctrlId]];
        [ud removeObjectForKey:[@"vpad_vis_" stringByAppendingString:item.ctrlId]];
    }
    [ud removeObjectForKey:@"vpad_scale"]; [ud removeObjectForKey:@"vpad_alpha"];
    [gOverlay removeFromSuperview]; gOverlay = nil;
}
@end

static void buildOverlayInWindow(UIWindow *win) {
    if (!win || gOverlay) return;
    CGFloat w = win.bounds.size.width, h = win.bounds.size.height;
    if (w < h) { CGFloat t = w; w = h; h = t; }
    gOverlay = [[PadPassThroughView alloc] initWithFrame:win.bounds];
    gOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gItems = [NSMutableArray array];

    void (^addCtrl)(NSString*, NSString*, CGRect, uint32_t, NSInteger, BOOL) = ^(NSString *cid, NSString *name, CGRect rect, uint32_t mask, NSInteger stype, BOOL defVis) {
        NSString *visKey = [@"vpad_vis_" stringByAppendingString:cid];
        if (![[NSUserDefaults standardUserDefaults] objectForKey:visKey]) [[NSUserDefaults standardUserDefaults] setBool:defVis forKey:visKey];
        PadControlItem *it = [[PadControlItem alloc] initWithId:cid name:name frame:rect mask:mask];
        it.stickType = stype;
        if (stype == 1 || stype == 2) [it setupStickKnob];
        NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:[@"vpad_pos_" stringByAppendingString:cid]];
        if (saved) it.center = CGPointFromString(saved);
        [gOverlay addSubview:it]; [gItems addObject:it];
    };

    addCtrl(@"dpad", @"✚", CGRectMake(50, h - 175, 120, 120), 0, 3, YES);
    addCtrl(@"lstick", @"L-Stk", CGRectMake(185, h - 140, 95, 95), 0, 1, NO);
    addCtrl(@"rstick", @"", CGRectMake(w - 260, h - 135, 95, 95), 0, 2, YES);
    addCtrl(@"btnA", @"A", CGRectMake(w - 90, h - 135, 54, 54), BTN_A, 0, YES);
    addCtrl(@"btnB", @"B", CGRectMake(w - 150, h - 85, 54, 54), BTN_B, 0, YES);
    addCtrl(@"btnX", @"X", CGRectMake(w - 150, h - 185, 54, 54), BTN_X, 0, YES);
    addCtrl(@"btnY", @"Y", CGRectMake(w - 210, h - 135, 54, 54), BTN_Y, 0, YES);
    addCtrl(@"btnL1", @"L1", CGRectMake(45, 45, 64, 40), BTN_L1, 0, YES);
    addCtrl(@"btnL2", @"L2", CGRectMake(120, 45, 64, 40), BTN_L2, 0, YES);
    addCtrl(@"btnR1", @"R1", CGRectMake(w - 109, 45, 64, 40), BTN_R1, 0, YES);
    addCtrl(@"btnR2", @"R2", CGRectMake(w - 184, 45, 64, 40), BTN_R2, 0, YES);
    addCtrl(@"btnStart", @"Start", CGRectMake(w/2.0 + 30, 50, 64, 34), BTN_MENU, 0, YES);
    addCtrl(@"btnSel", @"Select", CGRectMake(w/2.0 - 94, 50, 64, 34), BTN_OPT, 0, YES);
    addCtrl(@"btnL3", @"L3", CGRectMake(195, 45, 46, 40), BTN_L3, 0, NO);
    addCtrl(@"btnR3", @"R3", CGRectMake(w - 240, 45, 46, 40), BTN_R3, 0, NO);

    UIButton *menuBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    menuBtn.frame = CGRectMake((w - 84)/2.0, 12, 84, 30);
    [menuBtn setTitle:@"⚙️ Pad" forState:UIControlStateNormal];
    [menuBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    menuBtn.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.75];
    menuBtn.layer.cornerRadius = 15; menuBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
@interface PadBootLoader : NSObject
@end
@implementation PadBootLoader
+ (void)load {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ reconnectPad(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ reconnectPad(); });
    [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reconnectPad(); }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reconnectPad(); }];
}
@end
