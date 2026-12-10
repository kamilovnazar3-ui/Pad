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
