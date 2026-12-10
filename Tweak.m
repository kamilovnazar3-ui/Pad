static void emitGamepadSignal(GCControllerElement *elem, float xVal, float yVal, BOOL isDown) {
    GCExtendedGamepad *pad = gVC.controller.extendedGamepad;
    if (!pad || !elem) return;
    if ([elem isKindOfClass:[GCControllerDirectionPad class]]) {
        GCControllerDirectionPad *stick = (GCControllerDirectionPad *)elem;
        if (stick.valueChangedHandler) stick.valueChangedHandler(stick, xVal, yVal);
    } else if ([elem isKindOfClass:[GCControllerButtonInput class]]) {
        GCControllerButtonInput *btn = (GCControllerButtonInput *)elem;
        if (btn.pressedChangedHandler) btn.pressedChangedHandler(btn, isDown ? 1.0f : 0.0f, isDown);
        if (btn.valueChangedHandler) btn.valueChangedHandler(btn, isDown ? 1.0f : 0.0f, isDown);
    }
    if (pad.valueChangedHandler) pad.valueChangedHandler(pad, elem);
}
- (void)touchesBegan:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)ev {
    if (!self.activeFinger) { self.activeFinger = ts.anyObject; [self updateFinger:self.activeFinger released:NO]; }
}
- (void)touchesMoved:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)ev {
    if (self.activeFinger && [ts containsObject:self.activeFinger]) [self updateFinger:self.activeFinger released:NO];
}
- (void)touchesEnded:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)ev {
    if (self.activeFinger && [ts containsObject:self.activeFinger]) { [self updateFinger:self.activeFinger released:YES]; self.activeFinger = nil; }
}
