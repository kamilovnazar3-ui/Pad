#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <objc/runtime.h>
#import <math.h>
#import <dlfcn.h>
#import <stdint.h>
#import <stdbool.h>
#import <string.h>
#import <stdlib.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach/mach.h>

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

// The XInput bridge in librecomp_xinput reads SDL logical buttons 11..14
// for the D-pad. The Touch Controller is NOT an SDL virtual joystick, so we
// do not write into it. Instead, patch only librecomp_xinput's imported
// SDL_GetGamepadButton pointer and OR our overlay state into those four reads.
// SDL_GamepadButton: DPAD_UP=11, DOWN=12, LEFT=13, RIGHT=14.
typedef bool (*PadSDLGetGamepadButtonFn)(void *gamepad, int button);
static PadSDLGetGamepadButtonFn gOriginalSDLGetGamepadButton;
static volatile int32_t gDpadMask;
static volatile int32_t gL3Pressed;
static volatile int32_t gDpadHookInstalled;
static volatile int32_t gDpadHookLogOnce;
static volatile int32_t gDpadHookCallbackRegistered;

static bool PadHookSDLGetGamepadButton(void *gamepad, int button) {
    PadSDLGetGamepadButtonFn original = gOriginalSDLGetGamepadButton;
    bool realValue = original ? original(gamepad, button) : false;
    // SDL_GamepadButton: LEFT_STICK=7, DPAD_UP..RIGHT=11..14.
    if (button == 7) {
        return realValue || (__atomic_load_n(&gL3Pressed, __ATOMIC_RELAXED) != 0);
    }
    if (button < 11 || button > 14) return realValue;
    int32_t mask = __atomic_load_n(&gDpadMask, __ATOMIC_RELAXED);
    int32_t bit = 1 << (button - 11);
    return realValue || ((mask & bit) != 0);
}

// The game's GtaivTouchDriver hides its native touch layer whenever any
// enumerated controller is reported as non-virtual. This import is used by
// that driver to make that decision. Keep the native touch layer available.
typedef bool (*PadSDLIsJoystickVirtualFn)(uint32_t joystickID);
static volatile int32_t gTouchUIHookInstalled;
static volatile int32_t gTouchUIHookCalls;
static UIView *gNativeTouchView;
typedef void (*PadTouchDriverSetViewFn)(id, SEL, id);
typedef id (*PadTouchDriverGetViewFn)(id, SEL);
typedef void (*PadTouchDriverFrameFn)(id, SEL, id);
static PadTouchDriverSetViewFn gOriginalTouchDriverSetView;
static PadTouchDriverGetViewFn gOriginalTouchDriverGetView;
static PadTouchDriverFrameFn gOriginalTouchDriverFrame;
static volatile int32_t gTouchDriverViewHookInstalled;
static volatile int32_t gNativeTouchViewFoundLogged;
static volatile int32_t gNativeTouchViewRestoreLogged;
static volatile int32_t gNativeTouchFrameHookCalls;
static const struct mach_header *gTouchUIImageHeader;
static intptr_t gTouchUIImageSlide;
static UIWindow *FindKeyWindow(void);
static void PadInspectTouchUIImage(const struct mach_header *header, intptr_t slide);
static void PadHookTouchDriverFrame(id self, SEL _cmd, id link);

static bool PadHookSDLIsJoystickVirtual(uint32_t joystickID) {
    int32_t calls = __atomic_add_fetch(&gTouchUIHookCalls, 1, __ATOMIC_RELAXED);
    if (calls <= 8) {
        NSLog(@"[Pad-TOUCH] SDL_IsJoystickVirtual called (%d), id=%u -> YES", calls, joystickID);
    }
    return true;
}

static id PadHookTouchDriverGetView(id self, SEL _cmd) {
    id view = gOriginalTouchDriverGetView ? gOriginalTouchDriverGetView(self, _cmd) : nil;
    if ([view isKindOfClass:UIView.class]) {
        gNativeTouchView = (UIView *)view;
    }
    return view;
}

static void PadHookTouchDriverSetView(id self, SEL _cmd, id view) {
    if (gOriginalTouchDriverSetView) gOriginalTouchDriverSetView(self, _cmd, view);
    if ([view isKindOfClass:UIView.class]) {
        gNativeTouchView = (UIView *)view;
        UIView *v = (UIView *)view;
        NSLog(@"[Pad-TOUCH] driver setView: %@ hidden=%d alpha=%.2f interaction=%d parent=%@",
              NSStringFromClass(v.class), v.hidden, v.alpha, v.userInteractionEnabled,
              v.superview ? NSStringFromClass(v.superview.class) : @"(nil)");
    } else if (!view) {
        gNativeTouchView = nil;
        NSLog(@"[Pad-TOUCH] driver setView:nil");
    }
}

static void PadInstallTouchDriverViewHook(void) {
    if (__atomic_load_n(&gTouchDriverViewHookInstalled, __ATOMIC_ACQUIRE)) return;
    Class cls = objc_getClass("GtaivTouchDriver");
    if (!cls) return;

    Method getter = class_getInstanceMethod(cls, sel_registerName("view"));
    Method setter = class_getInstanceMethod(cls, sel_registerName("setView:"));
    Method frame = class_getInstanceMethod(cls, sel_registerName("frame:"));
    if (!getter || !setter || !frame) {
        NSLog(@"[Pad-TOUCH] driver methods missing: view=%d setView=%d frame=%d",
              getter != NULL, setter != NULL, frame != NULL);
        return; // Retry on the next SetupVC tick.
    }

    IMP current = method_getImplementation(getter);
    if (current != (IMP)PadHookTouchDriverGetView) {
        gOriginalTouchDriverGetView = (PadTouchDriverGetViewFn)method_setImplementation(
            getter, (IMP)PadHookTouchDriverGetView);
    }
    current = method_getImplementation(setter);
    if (current != (IMP)PadHookTouchDriverSetView) {
        gOriginalTouchDriverSetView = (PadTouchDriverSetViewFn)method_setImplementation(
            setter, (IMP)PadHookTouchDriverSetView);
    }
    current = method_getImplementation(frame);
    if (current != (IMP)PadHookTouchDriverFrame) {
        gOriginalTouchDriverFrame = (PadTouchDriverFrameFn)method_setImplementation(
            frame, (IMP)PadHookTouchDriverFrame);
    }
    __atomic_store_n(&gTouchDriverViewHookInstalled, 1, __ATOMIC_RELEASE);
    NSLog(@"[Pad-TOUCH] hooked GtaivTouchDriver view, setView: and frame:");
}

static UIView *PadFindNativeTouchView(UIView *root) {
    if (!root) return nil;
    if ([NSStringFromClass(root.class) isEqualToString:@"GtaivTouchView"]) return root;
    for (UIView *child in root.subviews) {
        UIView *found = PadFindNativeTouchView(child);
        if (found) return found;
    }
    return nil;
}

static UIView *PadNativeTouchHostView(void) {
    UIWindow *window = FindKeyWindow();
    UIViewController *root = window.rootViewController;
    return root.view;
}

static void PadRestoreNativeTouchView(void) {
    UIView *v = gNativeTouchView;
    if (!v) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                v = PadFindNativeTouchView(window);
                if (v) { gNativeTouchView = v; break; }
            }
            if (v) break;
        }
    }
    if (!v) {
        if (!__atomic_exchange_n(&gNativeTouchViewFoundLogged, 1, __ATOMIC_ACQ_REL))
            NSLog(@"[Pad-TOUCH] driver has not exposed GtaivTouchView yet");
        return;
    }

    UIView *host = PadNativeTouchHostView();
    if (!v.superview && host) {
        v.frame = host.bounds;
        v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [host addSubview:v];
        NSLog(@"[Pad-TOUCH] reattached native view to root controller view; frame=%@", NSStringFromCGRect(v.frame));
    }
    BOOL changed = v.hidden || v.alpha < 0.99 || !v.userInteractionEnabled;
    if (v.hidden) v.hidden = NO;
    if (v.alpha < 0.99) v.alpha = 1.0;
    if (!v.userInteractionEnabled) v.userInteractionEnabled = YES;
    if (changed && !__atomic_exchange_n(&gNativeTouchViewRestoreLogged, 1, __ATOMIC_ACQ_REL)) {
        NSLog(@"[Pad-TOUCH] restored native touch view visibility/input; parent=%@ frame=%@",
              v.superview ? NSStringFromClass(v.superview.class) : @"(nil)",
              NSStringFromCGRect(v.frame));
    }
}

// Replace an imported function pointer without changing the page's original
// protection. __DATA pages may be writable; forcing them to READ-only can
// break unrelated runtime writes after the hook is installed.
static BOOL PadReplaceImportPointer(uintptr_t *slot, uintptr_t replacement, NSString *tag) {
    if (!slot || !replacement) return NO;

    vm_size_t pageSize = (vm_size_t)vm_page_size;
    vm_address_t page = ((vm_address_t)slot) & ~((vm_address_t)pageSize - 1);
    vm_address_t regionAddress = page;
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t regionInfo;
    mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;

    kern_return_t kr = vm_region_64(mach_task_self(), &regionAddress, &regionSize,
                                    VM_REGION_BASIC_INFO_64,
                                    (vm_region_info_64_t)&regionInfo,
                                    &infoCount, &objectName);
    if (objectName != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), objectName);
    if (kr != KERN_SUCCESS || page < regionAddress ||
        page + pageSize > regionAddress + regionSize) {
        NSLog(@"[Pad-HOOK] %@ vm_region failed/invalid: %d", tag, kr);
        return NO;
    }

    vm_prot_t originalProtection = regionInfo.protection;
    kr = vm_protect(mach_task_self(), page, pageSize, FALSE,
                    originalProtection | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[Pad-HOOK] %@ vm_protect writable failed: %d", tag, kr);
        return NO;
    }

    *slot = replacement;
    __sync_synchronize();

    kr = vm_protect(mach_task_self(), page, pageSize, FALSE, originalProtection);
    if (kr != KERN_SUCCESS) {
        NSLog(@"[Pad-HOOK] %@ restore protection failed: %d", tag, kr);
        return NO;
    }
    return YES;
}

static BOOL PadPatchImportSection(const struct mach_header_64 *mh, intptr_t slide,
                                  const struct segment_command_64 *seg,
                                  const struct section_64 *sect,
                                  const struct symtab_command *symtab,
                                  const struct dysymtab_command *dysymtab,
                                  uintptr_t linkeditBase) {
    uint32_t type = sect->flags & SECTION_TYPE;
    if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS &&
        type != S_LAZY_DYLIB_SYMBOL_POINTERS && strcmp(sect->sectname, "__got") != 0) return NO;
    if (!symtab || !dysymtab || !dysymtab->nindirectsyms) return NO;

    uint32_t *indirect = (uint32_t *)(linkeditBase + dysymtab->indirectsymoff);
    struct nlist_64 *symbols = (struct nlist_64 *)(linkeditBase + symtab->symoff);
    const char *strings = (const char *)(linkeditBase + symtab->stroff);
    uintptr_t *slots = (uintptr_t *)(slide + sect->addr);
    uint32_t count = (uint32_t)(sect->size / sizeof(uintptr_t));
    BOOL patched = NO;

    for (uint32_t i = 0; i < count; i++) {
        uint32_t symIndex = indirect[sect->reserved1 + i];
        if (symIndex == INDIRECT_SYMBOL_LOCAL || symIndex == INDIRECT_SYMBOL_ABS ||
            (symIndex & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) != 0 ||
            symIndex >= symtab->nsyms) continue;
        uint32_t strIndex = symbols[symIndex].n_un.n_strx;
        if (!strIndex || strIndex >= symtab->strsize) continue;
        const char *symbolName = strings + strIndex;
        if (strcmp(symbolName, "_SDL_GetGamepadButton") != 0) continue;

        uintptr_t *slot = &slots[i];
        if (*slot == (uintptr_t)&PadHookSDLGetGamepadButton) {
            __atomic_store_n(&gDpadHookInstalled, 1, __ATOMIC_RELEASE);
            continue;
        }
        if (!gOriginalSDLGetGamepadButton) {
            gOriginalSDLGetGamepadButton = (PadSDLGetGamepadButtonFn)(*slot);
        }
        if (!gOriginalSDLGetGamepadButton) continue;

        if (!PadReplaceImportPointer(slot, (uintptr_t)&PadHookSDLGetGamepadButton, @"SDL_GetGamepadButton"))
            continue;
        __atomic_store_n(&gDpadHookInstalled, 1, __ATOMIC_RELEASE);
        patched = YES;
        NSLog(@"[Pad-HOOK] patched SDL_GetGamepadButton import in XInput bridge");
    }
    return patched;
}

static void PadInspectImage(const struct mach_header *header, intptr_t slide) {
    if (!header || header->magic != MH_MAGIC_64) return;
    const struct mach_header_64 *mh = (const struct mach_header_64 *)header;
    const struct load_command *cmd = (const struct load_command *)((const uint8_t *)mh + sizeof(*mh));
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const struct segment_command_64 *linkedit = NULL;
    const struct segment_command_64 *segments[128];
    uint32_t segmentCount = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        if (cmd->cmd == LC_SYMTAB) symtab = (const struct symtab_command *)cmd;
        else if (cmd->cmd == LC_DYSYMTAB) dysymtab = (const struct dysymtab_command *)cmd;
        else if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)cmd;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) linkedit = seg;
            if (segmentCount < 128) segments[segmentCount++] = seg;
        }
        cmd = (const struct load_command *)((const uint8_t *)cmd + cmd->cmdsize);
    }
    if (!symtab || !dysymtab || !linkedit) return;
    uintptr_t linkeditBase = (uintptr_t)(slide + linkedit->vmaddr - linkedit->fileoff);

    for (uint32_t s = 0; s < segmentCount; s++) {
        const struct segment_command_64 *seg = segments[s];
        if (strcmp(seg->segname, "__DATA_CONST") != 0 && strcmp(seg->segname, "__DATA") != 0) continue;
        const struct section_64 *sect = (const struct section_64 *)((const uint8_t *)seg + sizeof(*seg));
        for (uint32_t j = 0; j < seg->nsects; j++) {
            // Restrict patching to the XInput bridge's import table.
            if (strcmp(seg->segname, "__DATA_CONST") == 0 || strcmp(seg->segname, "__DATA") == 0)
                PadPatchImportSection(mh, slide, seg, &sect[j], symtab, dysymtab, linkeditBase);
        }
    }
}

static BOOL PadPatchTouchUIImportSection(intptr_t slide,
                                         const struct section_64 *sect,
                                         const struct symtab_command *symtab,
                                         const struct dysymtab_command *dysymtab,
                                         uintptr_t linkeditBase) {
    uint32_t type = sect->flags & SECTION_TYPE;
    if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS &&
        type != S_LAZY_DYLIB_SYMBOL_POINTERS && strcmp(sect->sectname, "__got") != 0) return NO;
    if (!symtab || !dysymtab || !dysymtab->nindirectsyms) return NO;

    uint32_t *indirect = (uint32_t *)(linkeditBase + dysymtab->indirectsymoff);
    struct nlist_64 *symbols = (struct nlist_64 *)(linkeditBase + symtab->symoff);
    const char *strings = (const char *)(linkeditBase + symtab->stroff);
    uintptr_t *slots = (uintptr_t *)(slide + sect->addr);
    uint32_t count = (uint32_t)(sect->size / sizeof(uintptr_t));

    for (uint32_t i = 0; i < count; i++) {
        uint32_t symIndex = indirect[sect->reserved1 + i];
        if (symIndex == INDIRECT_SYMBOL_LOCAL || symIndex == INDIRECT_SYMBOL_ABS ||
            (symIndex & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) != 0 ||
            symIndex >= symtab->nsyms) continue;
        uint32_t strIndex = symbols[symIndex].n_un.n_strx;
        if (!strIndex || strIndex >= symtab->strsize) continue;
        if (strcmp(strings + strIndex, "_SDL_IsJoystickVirtual") != 0) continue;

        uintptr_t *slot = &slots[i];
        if (*slot == (uintptr_t)&PadHookSDLIsJoystickVirtual) {
            __atomic_store_n(&gTouchUIHookInstalled, 1, __ATOMIC_RELEASE);
            return YES;
        }
        if (!PadReplaceImportPointer(slot, (uintptr_t)&PadHookSDLIsJoystickVirtual, @"SDL_IsJoystickVirtual"))
            continue;
        __atomic_store_n(&gTouchUIHookInstalled, 1, __ATOMIC_RELEASE);
        NSLog(@"[Pad-TOUCH] patched gtaiv SDL_IsJoystickVirtual; native touch UI will stay visible");
        return YES;
    }
    return NO;
}

static void PadInspectTouchUIImage(const struct mach_header *header, intptr_t slide) {
    if (!header || header->magic != MH_MAGIC_64) return;
    const struct mach_header_64 *mh = (const struct mach_header_64 *)header;
    const struct load_command *cmd = (const struct load_command *)((const uint8_t *)mh + sizeof(*mh));
    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const struct segment_command_64 *linkedit = NULL;
    const struct segment_command_64 *segments[128];
    uint32_t segmentCount = 0;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        if (cmd->cmd == LC_SYMTAB) symtab = (const struct symtab_command *)cmd;
        else if (cmd->cmd == LC_DYSYMTAB) dysymtab = (const struct dysymtab_command *)cmd;
        else if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)cmd;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) linkedit = seg;
            if (segmentCount < 128) segments[segmentCount++] = seg;
        }
        cmd = (const struct load_command *)((const uint8_t *)cmd + cmd->cmdsize);
    }
    if (!symtab || !dysymtab || !linkedit) return;
    uintptr_t linkeditBase = (uintptr_t)(slide + linkedit->vmaddr - linkedit->fileoff);
    for (uint32_t s = 0; s < segmentCount; s++) {
        const struct segment_command_64 *seg = segments[s];
        if (strcmp(seg->segname, "__DATA_CONST") != 0 && strcmp(seg->segname, "__DATA") != 0) continue;
        const struct section_64 *sect = (const struct section_64 *)((const uint8_t *)seg + sizeof(*seg));
        for (uint32_t j = 0; j < seg->nsects; j++)
            PadPatchTouchUIImportSection(slide, &sect[j], symtab, dysymtab, linkeditBase);
    }
}

static void PadHookTouchDriverFrame(id self, SEL _cmd, id link) {
    PadTouchDriverFrameFn original = gOriginalTouchDriverFrame;
    if (original) original(self, _cmd, link);

    // Refresh the import slot after the game frame. If the runtime or another
    // loader path rewrote it since setup, restore our hook for the next frame.
    const struct mach_header *header = gTouchUIImageHeader;
    if (header) PadInspectTouchUIImage(header, gTouchUIImageSlide);

    // The game can hide or detach GtaivTouchView in the same frame. Capture
    // the driver's actual retained view and restore it after the game update.
    PadTouchDriverGetViewFn getView = gOriginalTouchDriverGetView;
    UIView *view = getView ? getView(self, sel_registerName("view")) : nil;
    if (view) {
        gNativeTouchView = view;
        UIView *host = PadNativeTouchHostView();
        if (!view.superview && host) {
            view.frame = host.bounds;
            view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [host addSubview:view];
            NSLog(@"[Pad-TOUCH] frame hook reattached GtaivTouchView to host");
        }
        if (view.hidden) view.hidden = NO;
        if (view.alpha < 0.99) view.alpha = 1.0;
        if (!view.userInteractionEnabled) view.userInteractionEnabled = YES;
    }

    int32_t calls = __atomic_add_fetch(&gNativeTouchFrameHookCalls, 1, __ATOMIC_RELAXED);
    if (calls <= 4) {
        NSLog(@"[Pad-TOUCH] frame hook #%d; view=%@; SDL hook calls=%d",
              calls, view ? NSStringFromClass(view.class) : @"nil",
              __atomic_load_n(&gTouchUIHookCalls, __ATOMIC_RELAXED));
    }
}

static void PadImageAdded(const struct mach_header *header, intptr_t slide) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (_dyld_get_image_header(i) != header) continue;
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "librecomp_xinput.dylib")) {
            PadInspectImage(header, slide);
        } else if (name) {
            const char *base = strrchr(name, '/');
            base = base ? base + 1 : name;
            if (strcmp(base, "gtaiv") == 0) {
                gTouchUIImageHeader = header;
                gTouchUIImageSlide = slide;
                PadInspectTouchUIImage(header, slide);
            }
        }
        return;
    }
}

static void PadInstallSDLButtonHook(void) {
    PadInstallTouchDriverViewHook();
    // Registering this callback also visits images already loaded by dyld.
    if (!__atomic_exchange_n(&gDpadHookCallbackRegistered, 1, __ATOMIC_ACQ_REL))
        _dyld_register_func_for_add_image(PadImageAdded);
    if (!__atomic_load_n(&gDpadHookLogOnce, __ATOMIC_RELAXED)) {
        if (!__atomic_load_n(&gDpadHookInstalled, __ATOMIC_ACQUIRE))
            NSLog(@"[Pad-HOOK] waiting for librecomp_xinput SDL_GetGamepadButton import");
        if (!__atomic_load_n(&gTouchUIHookInstalled, __ATOMIC_ACQUIRE))
            NSLog(@"[Pad-TOUCH] waiting for gtaiv SDL_IsJoystickVirtual import");
        __atomic_store_n(&gDpadHookLogOnce, 1, __ATOMIC_RELAXED);
    }
}

static void PadUpdateDpad(void) {
    int32_t mask = 0;
    if (PadOwnersForKey(@"UP").allObjects.count) mask |= 1 << 0;
    if (PadOwnersForKey(@"DOWN").allObjects.count) mask |= 1 << 1;
    if (PadOwnersForKey(@"LEFT").allObjects.count) mask |= 1 << 2;
    if (PadOwnersForKey(@"RIGHT").allObjects.count) mask |= 1 << 3;
    __atomic_store_n(&gDpadMask, mask, __ATOMIC_RELEASE);
}

static void PadSetButtonForOwner(PadItem *owner, NSString *key, BOOL down) {
    if (!owner || !gButtonOwners) return;
    NSHashTable<PadItem *> *owners = PadOwnersForKey(key);
    if (down) [owners addObject:owner]; else [owners removeObject:owner];

    if (PadIsDpadKey(key)) {
        PadUpdateDpad();
        return;
    }
    if ([key isEqualToString:@"L"]) {
        __atomic_store_n(&gL3Pressed, (owners.allObjects.count ? 1 : 0), __ATOMIC_RELEASE);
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
    // L3 is supplied by the SDL_GetGamepadButton hook, not GCVirtualController.
    __atomic_store_n(&gL3Pressed, (PadOwnersForKey(@"L").allObjects.count ? 1 : 0), __ATOMIC_RELEASE);
    PadUpdateDpad();
}

static void PadForceReleaseAll(void) {
    if (gRoot) for (PadItem *it in [gRoot.items copy]) [it releaseInput];
    [gButtonOwners removeAllObjects];
    [gStickOwners removeAllObjects];
    [gStickPositions removeAllObjects];
    __atomic_store_n(&gL3Pressed, 0, __ATOMIC_RELEASE);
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
    return @[@"A", @"B", @"X", @"Y", @"L1", @"R1", @"L2", @"R2", @"L",
             @"UP", @"DOWN", @"LEFT", @"RIGHT", @"LS", @"RS", @"START"];
}

static NSString *PadLabel(NSString *k) {
    static NSDictionary *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = @{@"START":@"START", @"L":@"L3", @"UP":@"▲", @"DOWN":@"▼", @"LEFT":@"◀", @"RIGHT":@"▶"}; });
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
    [self addKey:@"L" fx:0.50 fy:0.90 size:54 alpha:0.62];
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
    BOOL hasL3=NO; for (PadItem *it in _items) if ([it.key isEqualToString:@"L"]) { hasL3=YES; break; }
    if (!hasL3) [self addKey:@"L" fx:0.50 fy:0.90 size:54 alpha:0.62];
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
    PadInstallSDLButtonHook();
    PadUpdateDpad();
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
    PadRestoreNativeTouchView();
    if (gRoot.superview) [gRoot.superview bringSubviewToFront:gRoot];
    if (UIApplication.sharedApplication.applicationState==UIApplicationStateActive && gRoot)
        for (PadItem *it in [gRoot.items copy]) [it validateTouch];
}

__attribute__((constructor)) static void PadInit(void) {
    // The game checks GTAIV_TOUCH inside GtaivTouchStart during startup.
    // Set it before the game's main startup path runs so the native touch
    // driver and its own virtual joystick are created normally.
    int touchEnvResult = setenv("GTAIV_TOUCH", "1", 1);
    const char *touchEnv = getenv("GTAIV_TOUCH");
    NSLog(@"[Pad-TOUCH] GTAIV_TOUCH forced to 1 (setenv=%d, current=%@)",
          touchEnvResult,
          touchEnv ? [NSString stringWithUTF8String:touchEnv] : @"(unset)");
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
                PadForceReleaseAll(); SetupVC();
            }];
        });
    });
}
