#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static uint32_t gBtn = 0;
static float gRX = 0, gRY = 0, gLX = 0, gLY = 0, gDX = 0, gDY = 0;
enum {
    BA = 1<<0, BB = 1<<1, BX = 1<<2, BY = 1<<3, BL1 = 1<<4, BR1 = 1<<5, BL2 = 1<<6, BR2 = 1<<7,
    BU = 1<<8, BD = 1<<9, BL = 1<<10, BR = 1<<11, BM = 1<<12, BO = 1<<13, BL3 = 1<<14, BR3 = 1<<15
};

static GCVirtualController *gVC = nil;
static BOOL (*origPress)(id, SEL);
static float (*origVal)(id, SEL);

static BOOL hookPress(id self, SEL _cmd) {
    GCExtendedGamepad *g = gVC.controller.extendedGamepad;
    if (g) {
        if (self == g.buttonA) return (gBtn & BA) != 0;
        if (self == g.buttonB) return (gBtn & BB) != 0;
        if (self == g.buttonX) return (gBtn & BX) != 0;
        if (self == g.buttonY) return (gBtn & BY) != 0;
        if (self == g.leftShoulder) return (gBtn & BL1) != 0;
        if (self == g.rightShoulder) return (gBtn & BR1) != 0;
        if (self == g.leftTrigger) return (gBtn & BL2) != 0;
        if (self == g.rightTrigger) return (gBtn & BR2) != 0;
        if (self == g.dpad.up) return (gBtn & BU) != 0;
        if (self == g.dpad.down) return (gBtn & BD) != 0;
        if (self == g.dpad.left) return (gBtn & BL) != 0;
        if (self == g.dpad.right) return (gBtn & BR) != 0;
        if (self == g.buttonMenu) return (gBtn & BM) != 0;
        if (self == g.buttonOptions) return (gBtn & BO) != 0;
        if (self == g.leftThumbstickButton) return (gBtn & BL3) != 0;
        if (self == g.rightThumbstickButton) return (gBtn & BR3) != 0;
    }
    return origPress ? origPress(self, _cmd) : NO;
}

static float hookVal(id self, SEL _cmd) {
    GCExtendedGamepad *g = gVC.controller.extendedGamepad;
    if (g) {
        if (self == g.buttonA) return (gBtn & BA) ? 1.0f : 0.0f;
        if (self == g.buttonB) return (gBtn & BB) ? 1.0f : 0.0f;
        if (self == g.buttonX) return (gBtn & BX) ? 1.0f : 0.0f;
        if (self == g.buttonY) return (gBtn & BY) ? 1.0f : 0.0f;
        if (self == g.leftShoulder) return (gBtn & BL1) ? 1.0f : 0.0f;
        if (self == g.rightShoulder) return (gBtn & BR1) ? 1.0f : 0.0f;
        if (self == g.leftTrigger) return (gBtn & BL2) ? 1.0f : 0.0f;
        if (self == g.rightTrigger) return (gBtn & BR2) ? 1.0f : 0.0f;
        if (self == g.dpad.up) return (gBtn & BU) ? 1.0f : 0.0f;
        if (self == g.dpad.down) return (gBtn & BD) ? 1.0f : 0.0f;
        if (self == g.dpad.left) return (gBtn & BL) ? 1.0f : 0.0f;
        if (self == g.dpad.right) return (gBtn & BR) ? 1.0f : 0.0f;
        if (self == g.buttonMenu) return (gBtn & BM) ? 1.0f : 0.0f;
        if (self == g.buttonOptions) return (gBtn & BO) ? 1.0f : 0.0f;
        if (self == g.leftThumbstickButton) return (gBtn & BL3) ? 1.0f : 0.0f;
        if (self == g.rightThumbstickButton) return (gBtn & BR3) ? 1.0f : 0.0f;
        if (self == g.dpad.xAxis) return gDX;
        if (self == g.dpad.yAxis) return gDY;
        if (self == g.leftThumbstick.xAxis) return gLX;
        if (self == g.leftThumbstick.yAxis) return gLY;
        if (self == g.rightThumbstick.xAxis) return gRX;
        if (self == g.rightThumbstick.yAxis) return gRY;
    }
    return origVal ? origVal(self, _cmd) : 0.0f;
}

static void installHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method m1 = class_getInstanceMethod([GCControllerButtonInput class], @selector(isPressed));
        if (m1) origPress = (void *)method_setImplementation(m1, (IMP)hookPress);
        Method m2 = class_getInstanceMethod([GCControllerButtonInput class], @selector(value));
        if (m2) origVal = (void *)method_setImplementation(m2, (IMP)hookVal);
        Method m3 = class_getInstanceMethod([GCControllerAxisInput class], @selector(value));
        if (m3) method_setImplementation(m3, (IMP)hookVal);
    });
}

@interface PadPassView : UIView
@end
@implementation PadPassView
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e { UIView *h = [super hitTest:p withEvent:e]; return (h == self) ? nil : h; }
@end

@interface PadItem : UIView
@property (nonatomic, copy) NSString *cid;
@property (nonatomic, assign) uint32_t mask;
@property (nonatomic, assign) NSInteger stype;
@property (nonatomic, assign) BOOL edit;
@property (nonatomic, strong) UIView *knob;
@end

@implementation PadItem
- (instancetype)initWithId:(NSString *)cid name:(NSString *)nm frame:(CGRect)fr mask:(uint32_t)m stype:(NSInteger)st {
    if ((self = [super initWithFrame:fr])) {
        _cid = cid; _mask = m; _stype = st;
        self.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.65];
        self.layer.cornerRadius = MIN(fr.size.width, fr.size.height) / 2.0;
        self.layer.borderWidth = 2.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.6].CGColor;
        self.multipleTouchEnabled = YES;
        UILabel *lbl = [[UILabel alloc] initWithFrame:self.bounds];
        lbl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        lbl.text = nm; lbl.textColor = [UIColor whiteColor];
        lbl.textAlignment = NSTextAlignmentCenter; lbl.font = [UIFont boldSystemFontOfSize:14];
        [self addSubview:lbl];
        if (st == 1 || st == 2) {
            CGFloat ks = fr.size.width * 0.42;
            _knob = [[UIView alloc] initWithFrame:CGRectMake(0, 0, ks, ks)];
            _knob.center = CGPointMake(fr.size.width/2, fr.size.height/2);
            _knob.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.75];
            _knob.layer.cornerRadius = ks / 2.0; _knob.userInteractionEnabled = NO;
            [self addSubview:_knob];
        }
    }
    return self;
}
- (void)handleTouch:(UITouch *)t end:(BOOL)end {
    if (_edit) {
        if (!end) {
            CGPoint p = [t previousLocationInView:self.superview], c = [t locationInView:self.superview];
            self.center = CGPointMake(self.center.x + c.x - p.x, self.center.y + c.y - p.y);
        } else {
            [[NSUserDefaults standardUserDefaults] setObject:NSStringFromCGPoint(self.center) forKey:[@"vp_p_" stringByAppendingString:_cid]];
        }
        return;
    }
    if (_stype > 0) {
        if (end) {
            if (_stype == 1) { gLX = 0; gLY = 0; _knob.center = CGPointMake(self.bounds.size.width/2, self.bounds.size.height/2); }
            if (_stype == 2) { gRX = 0; gRY = 0; _knob.center = CGPointMake(self.bounds.size.width/2, self.bounds.size.height/2); }
            if (_stype == 3) { gDX = 0; gDY = 0; gBtn &= ~(BU|BD|BL|BR); }
            return;
        }
        CGPoint pt = [t locationInView:self];
        CGFloat r = self.bounds.size.width / 2.0, dx = (pt.x - r) / r, dy = (pt.y - r) / r, d = hypot(dx, dy);
        if (d > 1.0) { dx /= d; dy /= d; }
        if (_stype == 1) { gLX = dx; gLY = -dy; _knob.center = CGPointMake(r + dx*r*0.6, r + dy*r*0.6); }
        else if (_stype == 2) { gRX = dx; gRY = -dy; _knob.center = CGPointMake(r + dx*r*0.6, r + dy*r*0.6); }
        else {
            gBtn &= ~(BU|BD|BL|BR);
            gDX = (fabs(dx) > 0.35) ? (dx > 0 ? 1.0f : -1.0f) : 0.0f;
            gDY = (fabs(dy) > 0.35) ? (dy > 0 ? -1.0f : 1.0f) : 0.0f;
            if (dy < -0.35) gBtn |= BU; if (dy > 0.35) gBtn |= BD;
            if (dx < -0.35) gBtn |= BL; if (dx > 0.35) gBtn |= BR;
        }
    } else {
        if (end) { gBtn &= ~_mask; self.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.65]; }
        else { gBtn |= _mask; self.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.85]; }
    }
}
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self handleTouch:t.anyObject end:NO]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self handleTouch:t.anyObject end:NO]; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self handleTouch:t.anyObject end:YES]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self handleTouch:t.anyObject end:YES]; }
@end

static PadPassView *gOv = nil;
static NSMutableArray<PadItem *> *gItems = nil;
static UIView *gPanel = nil;
static BOOL gEdit = NO;

static void applyCfg(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    float sc = [ud objectForKey:@"vp_sc"] ? [ud floatForKey:@"vp_sc"] : 1.0f;
    float al = [ud objectForKey:@"vp_al"] ? [ud floatForKey:@"vp_al"] : 0.75f;
    for (PadItem *it in gItems) {
        NSString *vk = [@"vp_v_" stringByAppendingString:it.cid];
        it.hidden = [ud objectForKey:vk] ? ![ud boolForKey:vk] : NO;
        it.transform = CGAffineTransformMakeScale(sc, sc);
        it.alpha = al; it.edit = gEdit;
        it.layer.borderColor = gEdit ? [UIColor systemYellowColor].CGColor : [UIColor colorWithWhite:1.0 alpha:0.6].CGColor;
    }
}

static void buildUI(UIWindow *win) {
    if (!win || gOv) return;
    CGFloat w = MAX(win.bounds.size.width, win.bounds.size.height), h = MIN(win.bounds.size.width, win.bounds.size.height);
    gOv = [[PadPassView alloc] initWithFrame:win.bounds];
    gOv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gItems = [NSMutableArray array];

    void (^add)(NSString*, NSString*, CGRect, uint32_t, NSInteger, BOOL) = ^(NSString *c, NSString *n, CGRect r, uint32_t m, NSInteger st, BOOL v) {
        NSString *vk = [@"vp_v_" stringByAppendingString:c];
        if (![[NSUserDefaults standardUserDefaults] objectForKey:vk]) [[NSUserDefaults standardUserDefaults] setBool:v forKey:vk];
        PadItem *it = [[PadItem alloc] initWithId:c name:n frame:r mask:m stype:st];
        NSString *sv = [[NSUserDefaults standardUserDefaults] stringForKey:[@"vp_p_" stringByAppendingString:c]];
        if (sv) it.center = CGPointFromString(sv);
        [gOv addSubview:it]; [gItems addObject:it];
    };

    add(@"dpad", @"✚", CGRectMake(50, h-175, 120, 120), 0, 3, YES);
    add(@"lstk", @"L-Stk", CGRectMake(185, h-140, 95, 95), 0, 1, NO);
    add(@"rstk", @"", CGRectMake(w-260, h-135, 95, 95), 0, 2, YES);
    add(@"bA", @"A", CGRectMake(w-90, h-135, 54, 54), BA, 0, YES);
    add(@"bB", @"B", CGRectMake(w-150, h-85, 54, 54), BB, 0, YES);
    add(@"bX", @"X", CGRectMake(w-150, h-185, 54, 54), BX, 0, YES);
    add(@"bY", @"Y", CGRectMake(w-210, h-135, 54, 54), BY, 0, YES);
    add(@"bL1", @"L1", CGRectMake(45, 45, 64, 40), BL1, 0, YES);
    add(@"bL2", @"L2", CGRectMake(120, 45, 64, 40), BL2, 0, YES);
    add(@"bR1", @"R1", CGRectMake(w-109, 45, 64, 40), BR1, 0, YES);
    add(@"bR2", @"R2", CGRectMake(w-184, 45, 64, 40), BR2, 0, YES);
    add(@"bSt", @"Start", CGRectMake(w/2+30, 50, 64, 34), BM, 0, YES);
    add(@"bSl", @"Select", CGRectMake(w/2-94, 50, 64, 34), BO, 0, YES);
    add(@"bL3", @"L3", CGRectMake(195, 45, 46, 40), BL3, 0, NO);
    add(@"bR3", @"R3", CGRectMake(w-240, 45, 46, 40), BR3, 0, NO);

    UIButton *mb = [UIButton buttonWithType:UIButtonTypeSystem];
    mb.frame = CGRectMake((w-84)/2, 12, 84, 30);
    [mb setTitle:@"⚙️ Pad" forState:UIControlStateNormal]; [mb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    mb.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.75]; mb.layer.cornerRadius = 15; mb.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [mb addAction:[UIAction actionWithHandler:^(UIAction *a) { gPanel.hidden = !gPanel.hidden; }] forControlEvents:UIControlEventTouchUpInside];
    [gOv addSubview:mb];

    gPanel = [[UIView alloc] initWithFrame:CGRectMake((w-340)/2, 48, 340, 315)];
    gPanel.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.94]; gPanel.layer.cornerRadius = 16;
    gPanel.layer.borderWidth = 1; gPanel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor; gPanel.hidden = YES;

    UILabel *le = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, 210, 30)];
    le.text = @"Двигать кнопки (желтые)"; le.textColor = [UIColor whiteColor]; le.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [gPanel addSubview:le];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(270, 12, 51, 31)];
    [sw addAction:[UIAction actionWithHandler:^(UIAction *a) { gEdit = sw.isOn; applyCfg(); }] forControlEvents:UIControlEventValueChanged];
    [gPanel addSubview:sw];

    UILabel *ls = [[UILabel alloc] initWithFrame:CGRectMake(16, 48, 300, 18)];
    ls.text = @"Размер кнопок"; ls.textColor = [UIColor lightGrayColor]; ls.font = [UIFont systemFontOfSize:12]; [gPanel addSubview:ls];
    UISlider *sls = [[UISlider alloc] initWithFrame:CGRectMake(16, 68, 308, 26)];
    sls.minimumValue = 0.6f; sls.maximumValue = 1.6f;
    sls.value = [[NSUserDefaults standardUserDefaults] objectForKey:@"vp_sc"] ? [[NSUserDefaults standardUserDefaults] floatForKey:@"vp_sc"] : 1.0f;
    [sls addAction:[UIAction actionWithHandler:^(UIAction *a) { [[NSUserDefaults standardUserDefaults] setFloat:sls.value forKey:@"vp_sc"]; applyCfg(); }] forControlEvents:UIControlEventValueChanged];
    [gPanel addSubview:sls];

    UILabel *la = [[UILabel alloc] initWithFrame:CGRectMake(16, 98, 300, 18)];
    la.text = @"Прозрачность"; la.textColor = [UIColor lightGrayColor]; la.font = [UIFont systemFontOfSize:12]; [gPanel addSubview:la];
    UISlider *sla = [[UISlider alloc] initWithFrame:CGRectMake(16, 118, 308, 26)];
    sla.minimumValue = 0.1f; sla.maximumValue = 1.0f;
    sla.value = [[NSUserDefaults standardUserDefaults] objectForKey:@"vp_al"] ? [[NSUserDefaults standardUserDefaults] floatForKey:@"vp_al"] : 0.75f;
    [sla addAction:[UIAction actionWithHandler:^(UIAction *a) { [[NSUserDefaults standardUserDefaults] setFloat:sla.value forKey:@"vp_al"]; applyCfg(); }] forControlEvents:UIControlEventValueChanged];
    [gPanel addSubview:sla];

    UILabel *lt = [[UILabel alloc] initWithFrame:CGRectMake(16, 150, 300, 18)];
    lt.text = @"Включить / скрыть кнопки:"; lt.textColor = [UIColor lightGrayColor]; lt.font = [UIFont systemFontOfSize:12]; [gPanel addSubview:lt];

    NSArray *lbs = @[@"✚", @"L-Stk", @"R-Stk", @"A", @"B", @"X", @"Y", @"L1", @"L2", @"R1", @"R2", @"Start", @"Select", @"L3", @"R3"];
    for (NSInteger i = 0; i < gItems.count; i++) {
        PadItem *it = gItems[i];
        UIButton *tb = [UIButton buttonWithType:UIButtonTypeSystem];
        tb.frame = CGRectMake(16 + (i%5)*62, 172 + (i/5)*32, 58, 26);
        [tb setTitle:lbs[i] forState:UIControlStateNormal]; [tb setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        tb.titleLabel.font = [UIFont boldSystemFontOfSize:11]; tb.layer.cornerRadius = 6;
        BOOL vis = [[NSUserDefaults standardUserDefaults] boolForKey:[@"vp_v_" stringByAppendingString:it.cid]];
        tb.backgroundColor = vis ? [UIColor systemGreenColor] : [UIColor colorWithWhite:0.25 alpha:1.0];
        [tb addAction:[UIAction actionWithHandler:^(UIAction *a) {
            NSString *vk = [@"vp_v_" stringByAppendingString:it.cid];
            BOOL c = [[NSUserDefaults standardUserDefaults] boolForKey:vk];
            [[NSUserDefaults standardUserDefaults] setBool:!c forKey:vk];
            tb.backgroundColor = !c ? [UIColor systemGreenColor] : [UIColor colorWithWhite:0.25 alpha:1.0];
            applyCfg();
        }] forControlEvents:UIControlEventTouchUpInside];
        [gPanel addSubview:tb];
    }

    UIButton *br = [UIButton buttonWithType:UIButtonTypeSystem];
    br.frame = CGRectMake(16, 272, 308, 32);
    [br setTitle:@"Сбросить всё" forState:UIControlStateNormal]; [br setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
    br.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.1]; br.layer.cornerRadius = 8;
    [br addAction:[UIAction actionWithHandler:^(UIAction *a) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        for (PadItem *it in gItems) { [ud removeObjectForKey:[@"vp_p_" stringByAppendingString:it.cid]]; [ud removeObjectForKey:[@"vp_v_" stringByAppendingString:it.cid]]; }
        [ud removeObjectForKey:@"vp_sc"]; [ud removeObjectForKey:@"vp_al"];
        [gOv removeFromSuperview]; gOv = nil;
    }] forControlEvents:UIControlEventTouchUpInside];
    [gPanel addSubview:br];

    [gOv addSubview:gPanel]; [win addSubview:gOv]; applyCfg();
}

static void reconnectPad(void) {
    if (@available(iOS 15.0, *)) {
        installHooks();
        if (!gVC) {
            GCVirtualControllerConfiguration *cfg = [[GCVirtualControllerConfiguration alloc] init];
            cfg.elements = [NSSet setWithObjects:GCInputDirectionPad, GCInputRightThumbstick, GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY, GCInputLeftShoulder, GCInputRightShoulder, GCInputLeftTrigger, GCInputRightTrigger, nil];
            gVC = [[GCVirtualController alloc] initWithConfiguration:cfg];
            [gVC connectWithReplyHandler:^(NSError *e) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
                        if ([s isKindOfClass:[UIWindowScene class]]) {
                            for (UIWindow *w in ((UIWindowScene *)s).windows) {
                                if ([NSStringFromClass([w class]) containsString:@"GCController"]) { w.hidden = YES; w.userInteractionEnabled = NO; }
                            }
                        }
                    }
                });
            }];
        }
        UIWindow *tw = nil;
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive) {
                for (UIWindow *w in ((UIWindowScene *)s).windows) {
                    if (!w.hidden && ![NSStringFromClass([w class]) containsString:@"GCController"]) { tw = w; break; }
                }
            }
        }
        if (tw) {
            if (gOv && gOv.superview != tw) { [gOv removeFromSuperview]; gOv = nil; }
            buildUI(tw); [tw bringSubviewToFront:gOv];
        }
    }
}

@interface PadLoader : NSObject
@end
@implementation PadLoader
+(void)load {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ reconnectPad(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ reconnectPad(); });
    [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reconnectPad(); }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reconnectPad(); }];
}
@end
static void reconnectPad(void) {
    if (@available(iOS 15.0, *)) {
        installHooks();
        if (!gVC) {
            GCVirtualControllerConfiguration *cfg = [[GCVirtualControllerConfiguration alloc] init];
            cfg.elements = [NSSet setWithObjects:GCInputDirectionPad, GCInputRightThumbstick, GCInputButtonA, GCInputButtonB, GCInputButtonX, GCInputButtonY, GCInputLeftShoulder, GCInputRightShoulder, GCInputLeftTrigger, GCInputRightTrigger, nil];
            gVC = [[GCVirtualController alloc] initWithConfiguration:cfg];
            [gVC connectWithReplyHandler:nil];
        }
        UIWindow *tw = nil;
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive) {
                UIWindowScene *ws = (UIWindowScene *)s;
                for (UIWindow *w in ws.windows) {
                    NSString *cls = NSStringFromClass([w class]);
                    if ([cls containsString:@"GCController"] || [cls containsString:@"VirtualGameController"]) {
                        w.alpha = 0.0f;
                        w.userInteractionEnabled = NO;
                    } else if (!w.hidden && w.bounds.size.width > 100) {
                        tw = w;
                    }
                }
            }
        }
        if (tw) {
            if (!gOv) {
                buildUI(tw);
            } else if (gOv.superview != tw) {
                [gOv removeFromSuperview];
                gOv.frame = tw.bounds;
                [tw addSubview:gOv];
            }
            [tw bringSubviewToFront:gOv];
        }
    }
}

@interface PadLoader : NSObject
@end
@implementation PadLoader
+(void)load {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        reconnectPad();
        [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *t) { reconnectPad(); }];
    });
}
@end
