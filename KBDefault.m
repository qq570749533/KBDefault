#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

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

#pragma mark - 系统键盘按键圆角（无 swizzle 版）

// 教训：1.1.3 在 layoutSubviews 里现场 method_setImplementation，并且同时注入了 SpringBoard，
// 结果 SpringBoard 进安全模式。本版两条都避开：
//   · 完全不 swizzle，任何方法实现都不改，只在键盘出现的时机做一次性遍历；
//   · SpringBoard 进程直接不干活（见 KBDefaultInit 开头的判断）。
//
// 定位方式也不依赖容器：直接按"类名链里含 Key"+"尺寸像按键"找键视图
// （UIKBKeyView / UIKBKeyplaneKeyView 这些类名里都有 Key），
// 对键视图自身图层与和它等大、带可见填充的子层裁 11pt 圆角。
static const CGFloat KDKeyCornerRadius = 11.0;
static const int KDMaxViewsPerPass = 600;

static BOOL KDIsSpringBoardProcess(void) {
    static BOOL springBoard = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        springBoard = [[[NSProcessInfo processInfo] processName] isEqualToString:@"SpringBoard"];
    });
    return springBoard;
}

static BOOL KDClassNameContains(Class cls, const char *needle) {
    for (Class current = cls; current && current != [NSObject class]; current = class_getSuperclass(current)) {
        const char *name = class_getName(current);
        if (name && strstr(name, needle)) return YES;
    }
    return NO;
}

static BOOL KDLooksLikeKeyView(UIView *view) {
    if (!view) return NO;
    CGSize size = view.bounds.size;
    if (size.width < 18 || size.width > 320) return NO;
    if (size.height < 18 || size.height > 100) return NO;

    Class cls = object_getClass(view);
    if (!KDClassNameContains(cls, "Key")) return NO;      // 键视图类名都带 Key
    if (KDClassNameContains(cls, "Label")) return NO;
    if (KDClassNameContains(cls, "ImageView")) return NO;
    if (KDClassNameContains(cls, "Board")) return NO;     // UIKeyboard* 这类是整个键盘，不是键
    return YES;
}

static BOOL KDLayerHasFill(CALayer *layer) {
    return layer.backgroundColor != NULL && CGColorGetAlpha(layer.backgroundColor) > 0.05;
}

// 只裁"与键等大"的层，避免裁到键里面的小装饰（字母、图标都是更小的层）
static void KDRoundLayer(CALayer *layer, CGSize keySize) {
    if (!layer) return;
    CGSize layerSize = layer.bounds.size;
    if (fabs(layerSize.width - keySize.width) > 4 || fabs(layerSize.height - keySize.height) > 4) return;

    BOOL hasContent = (layer.contents != nil) || ([[layer sublayers] count] > 0);
    if (!KDLayerHasFill(layer) && layer.borderWidth < 0.5 && !hasContent) return;

    if (fabs(layer.cornerRadius - KDKeyCornerRadius) < 0.01 && layer.masksToBounds) return;

    layer.cornerRadius = KDKeyCornerRadius;
    layer.cornerCurve = kCACornerCurveContinuous;
    layer.masksToBounds = YES;
}

static void KDRoundKeyView(UIView *key) {
    CGSize size = key.bounds.size;
    if (size.width < 1 || size.height < 1) return;

    KDRoundLayer(key.layer, size);                              // 键帽可能由 contents / 背景图绘制
    for (UIView *subview in key.subviews) { KDRoundLayer(subview.layer, size); }
    for (CALayer *sublayer in key.layer.sublayers) { KDRoundLayer(sublayer, size); }
}

static void KDWalkAndRoundKeys(UIView *view, int *visited) {
    if (!view || *visited >= KDMaxViewsPerPass) return;
    (*visited)++;

    if (KDLooksLikeKeyView(view)) {
        @try { KDRoundKeyView(view); } @catch (__unused NSException *e) {}
    }
    for (UIView *subview in view.subviews) { KDWalkAndRoundKeys(subview, visited); }
}

// 键盘在 UITextEffectsWindow 里，个别系统上它不一定出现在 application.windows，
// 所以再加一份按 scene 取的窗口，按指针去重
static NSArray<UIWindow *> *KDAllWindows(void) {
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    UIApplication *application = [UIApplication sharedApplication];
    for (UIWindow *window in application.windows) { [windows addObject:window]; }
    for (UIScene *scene in application.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (![windows containsObject:window]) { [windows addObject:window]; }
        }
    }
    return windows;
}

static void KDRoundKeyboardKeys(void) {
    @autoreleasepool {
        int visited = 0;
        for (UIWindow *window in KDAllWindows()) {
            if (window.hidden || window.alpha < 0.01) continue;
            KDWalkAndRoundKeys(window, &visited);
        }
    }
}

#pragma mark - 入口

__attribute__((constructor)) static void KBDefaultInit(void) {
    // SpringBoard 里不做任何事：1.1.3 就是在这里连带把桌面搞进安全模式的
    if (KDIsSpringBoardProcess()) return;

    @autoreleasepool {
        // 弹出时记录安全输入状态，收起时据此跳过
        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            @autoreleasepool {
                KDSecureKeyboardShowing = KDIsSecureInputActive();
                KDRoundKeyboardKeys();
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardDidShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            @autoreleasepool {
                KDRoundKeyboardKeys();
                // 收尾布局可能晚一点，补一次（只多一次遍历，不挂任何回调）
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    KDRoundKeyboardKeys();
                });
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillChangeFrameNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            KDRoundKeyboardKeys();
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillHideNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            KDPresetPreferredInputMode();
        }];
    }
}