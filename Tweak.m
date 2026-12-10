#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

static GCVirtualController *virtualController = nil;

static void setupVirtualController(void) {
    if (@available(iOS 15.0, *)) {
        if (virtualController != nil) {
            return;
        }
        
        GCVirtualControllerConfiguration *config = [[GCVirtualControllerConfiguration alloc] init];
        config.elements = [NSSet setWithObjects:
                           GCInputLeftThumbstick,
                           GCInputRightThumbstick,
                           GCInputDirectionPad,
                           GCInputButtonA,
                           GCInputButtonB,
                           GCInputButtonX,
                           GCInputButtonY,
                           GCInputLeftShoulder,
                           GCInputRightShoulder,
                           nil];
        
        virtualController = [[GCVirtualController alloc] initWithConfiguration:config];
        [virtualController connectWithReplyHandler:^(NSError * _Nullable error) {
            if (error) {
                NSLog(@"[VirtualPad] Ошибка подключения: %@", error.localizedDescription);
            } else {
                NSLog(@"[VirtualPad] Геймпад успешно подключен");
            }
        }];
    }
}

__attribute__((constructor))
static void initVirtualPad(void) {
    // Ждём 3 секунды после старта игры, чтобы UIKit и окно игры успели загрузиться
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        setupVirtualController();
    });
    
    // Повторно подключаем при возврате игры из фонового режима
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification * _Nonnull note) {
        setupVirtualController();
    }];
}
