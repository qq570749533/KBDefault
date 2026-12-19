#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// 运行时由 mobilesubstrate 提供，前向声明即可，不依赖本地 substrate 头
extern void MSHookMessageEx(Class _class, SEL _selector, IMP _replacement, IMP *_result);

// 第三方输入法优先 1.0.5
//
// 设计原则：只在“键盘收起之后”动一次性偏好，键盘显示期间完全不干预。
//   1) UIKeyboardWillHide → 把“下一次使用的输入法”预置为第三方输入法
//   2) 下次唤起键盘直接以第三方键盘构建，不走“弹出后切换”，因此没有重建白帧
//   3) 不接管任何 getter、不拦截 advanceToNextInputMode → 地球键切换不受影响
//   4) 密码 / 安全输入框不干预
//
// 代码要点：类与选择子只解析一次；输入法查找先走 activeInputModes（轻量），
//          取不到再退到 inputModeList；标识相同则跳过写入，避免无谓的偏好刷新。

#pragma mark - 运行时缓存

static Class KDInputModeClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = objc_getClass("UITextInputMode"); });
    return cls;
}

static Class KDInputModeControllerClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = objc_getClass("UIKeyboardInputModeController"); });
    return cls;
}

static SEL KDSelector(const char *name) {
    return sel_registerName(name);
}

#pragma mark - 输入法工具

static BOOL KDIsThirdPartyInputMode(id mode) {
    if (!mode) return NO;
    @try {
        return [NSStringFromClass(object_getClass(mode)) containsString:@"Extension"];
    } @catch (__unused NSException *e) {
        return NO;
    }
}

static NSString *KDInputModeIdentifier(id mode) {
    if (!mode || ![mode respondsToSelector:KDSelector("identifier")]) return nil;
    @try {
        id identifier = ((id (*)(id, SEL))objc_msgSend)(mode, KDSelector("identifier"));
        return [identifier isKindOfClass:[NSString class]] ? identifier : nil;
    } @catch (__unused NSException *e) {
        return nil;
    }
}

// 轻量优先：activeInputModes 只含当前可用输入法，通常一次就能命中
static id KDThirdPartyInputMode(void) {
    Class inputModeClass = KDInputModeClass();
    if (inputModeClass) {
        SEL selActive = KDSelector("activeInputModes");
        if ([inputModeClass respondsToSelector:selActive]) {
            id modes = ((id (*)(id, SEL))objc_msgSend)((id)inputModeClass, selActive);
            if ([modes isKindOfClass:[NSArray class]]) {
                for (id mode in (NSArray *)modes) {
                    if (KDIsThirdPartyInputMode(mode)) return mode;
                }
            }
        }
    }

    Class controllerClass = KDInputModeControllerClass();
    if (!controllerClass) return nil;
    SEL selShared = KDSelector("sharedInputModeController");
    if (![controllerClass respondsToSelector:selShared]) return nil;

    id controller = ((id (*)(id, SEL))objc_msgSend)((id)controllerClass, selShared);
    if (!controller) return nil;

    SEL selList = KDSelector("inputModeList");
    if (![controller respondsToSelector:selList]) return nil;
    id list = ((id (*)(id, SEL))objc_msgSend)(controller, selList);
    if (![list isKindOfClass:[NSArray class]]) return nil;

    for (id mode in (NSArray *)list) {
        if (KDIsThirdPartyInputMode(mode)) return mode;
    }
    return nil;
}

static id KDSharedInputModeController(void) {
    Class controllerClass = KDInputModeControllerClass();
    if (!controllerClass) return nil;
    SEL selShared = KDSelector("sharedInputModeController");
    if (![controllerClass respondsToSelector:selShared]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)((id)controllerClass, selShared);
}

#pragma mark - 安全输入框判定

static UIView *KDFirstResponderInView(UIView *view) {
    if (!view) return nil;
    if (view.isFirstResponder) return view;
    for (UIView *subview in view.subviews) {
        UIView *found = KDFirstResponderInView(subview);
        if (found) return found;
    }
    return nil;
}

static BOOL KDIsSecureInputActive(void) {
    UIApplication *application = [UIApplication sharedApplication];
    if (!application) return NO;

    for (UIWindow *window in application.windows) {
        UIView *responder = KDFirstResponderInView(window);
        if (!responder) continue;
        @try {
            if ([responder respondsToSelector:KDSelector("isSecureTextEntry")]) {
                return ((BOOL (*)(id, SEL))objc_msgSend)(responder, KDSelector("isSecureTextEntry"));
            }
        } @catch (__unused NSException *e) {
            return NO;
        }
        return NO;
    }
    return NO;
}

#pragma mark - 核心：收起键盘时预置下一次使用的输入法

// 键盘弹出时刻的“是否安全输入框”：那一刻输入框一定是第一响应者，判定最准；
// 等到 willHide 时输入框往往已经 resign，现场再读会读空，密码框就会被误预置。
static BOOL KDSecureKeyboardShowing = NO;

static void KDPresetPreferredInputMode(void) {
    @autoreleasepool {
        // 密码 / 安全输入框：保持系统键盘（用弹出时记录的判定结果）
        if (KDSecureKeyboardShowing) { KDSecureKeyboardShowing = NO; return; }

        id controller = KDSharedInputModeController();
        if (!controller) return;

        SEL selSet = KDSelector("setCurrentInputModeInPreference:");
        if (![controller respondsToSelector:selSet]) return;

        id thirdParty = KDThirdPartyInputMode();
        if (!thirdParty) return;

        // 已经是第三方输入法就不写，避免多余的偏好刷新
        SEL selGet = KDSelector("currentInputModeInPreference");
        if ([controller respondsToSelector:selGet]) {
            @try {
                id current = ((id (*)(id, SEL))objc_msgSend)(controller, selGet);
                NSString *currentIdentifier = KDInputModeIdentifier(current);
                NSString *targetIdentifier = KDInputModeIdentifier(thirdParty);
                if (currentIdentifier && targetIdentifier && [currentIdentifier isEqualToString:targetIdentifier]) {
                    return;
                }
                if (KDIsThirdPartyInputMode(current)) return;
            } @catch (__unused NSException *e) {
            }
        }

        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(controller, selSet, thirdParty);
        } @catch (__unused NSException *e) {
        }
    }
}

#pragma mark - 键帽静态圆角

// 参照 Hang KeyboardEffects：圆角作用在按键平面视图自身的 layer（cornerRadius /
// cornerCurve / maskedCorners / masksToBounds），静态贴角，不做点击脉冲/波浪特效。
// 目标类只解析一次；类在当前系统不存在时跳过，空跑安全。
// 半径为静态常量：Hang 允许范围 0~24pt，原生键帽约 4~10pt，首包取 6.0pt，便于真机微调。

static const CGFloat KDKeyCornerRadius = 6.0;

static void (*origKeyplaneLayoutSubviews)(UIView *, SEL);
static void (*origKeyplaneDidMoveToWindow)(UIView *, SEL);

// 对单个按键平面视图的 layer 贴静态圆角；调用方已先走系统原实现。
static void KDApplyKeyplaneCorner(UIView *self) {
    @try {
        CALayer *layer = self.layer;
        layer.masksToBounds = YES;
        layer.cornerRadius = KDKeyCornerRadius;

        if ([layer respondsToSelector:@selector(setCornerCurve:)]) {
            layer.cornerCurve = kCACornerCurveContinuous;
        }
        if ([layer respondsToSelector:@selector(setMaskedCorners:)]) {
            layer.maskedCorners =
                kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner |
                kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
        }
    } @catch (__unused NSException *e) {
    }
}

static void hookKeyplaneLayoutSubviews(UIView *self, SEL _cmd) {
    origKeyplaneLayoutSubviews(self, _cmd);
    KDApplyKeyplaneCorner(self);
}

static void hookKeyplaneDidMoveToWindow(UIView *self, SEL _cmd) {
    origKeyplaneDidMoveToWindow(self, _cmd);
    KDApplyKeyplaneCorner(self);
}

static void KDInstallKeyplaneHooks(void) {
    Class keyplaneClass = objc_getClass("UIKBKeyplaneView");
    if (!keyplaneClass) return;
    MSHookMessageEx(keyplaneClass, sel_registerName("layoutSubviews"),
                    (IMP)hookKeyplaneLayoutSubviews,
                    (IMP *)&origKeyplaneLayoutSubviews);
    MSHookMessageEx(keyplaneClass, sel_registerName("didMoveToWindow"),
                    (IMP)hookKeyplaneDidMoveToWindow,
                    (IMP *)&origKeyplaneDidMoveToWindow);
}

#pragma mark - 入口

__attribute__((constructor)) static void KBDefaultInit(void) {
    @autoreleasepool {
        KDInstallKeyplaneHooks();

        // 弹出时记录安全输入状态，收起时据此跳过
        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            @autoreleasepool {
                KDSecureKeyboardShowing = KDIsSecureInputActive();
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillHideNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            KDPresetPreferredInputMode();
        }];
    }
}