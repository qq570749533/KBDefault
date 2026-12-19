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

#pragma mark - 系统键盘圆角

// 系统键盘的背景是一层 backdrop（类名含 InputBackdrop / KeyboardBackdrop）。
// 只裁顶部两角：底部两角贴着屏幕底边，裁了会在屏幕最下方露出后面的内容。
// 圆角固定 11pt，用 continuous 曲线贴近系统观感。
static const CGFloat KDKeyboardCornerRadius = 11.0;
enum { KDMaxBackdropHooks = 16 };   // 数组长度要用编译期常量（-Werror 下 const int 不算）

typedef struct {
    Class cls;
    IMP original;
} KDBackdropHook;

static KDBackdropHook gBackdropHooks[KDMaxBackdropHooks];
static size_t gBackdropHookCount = 0;

static BOOL KDClassChainContains(Class cls, const char *needle) {
    for (Class current = cls; current && current != [NSObject class]; current = class_getSuperclass(current)) {
        const char *name = class_getName(current);
        if (name && strstr(name, needle)) return YES;
    }
    return NO;
}

static BOOL KDLooksLikeKeyboardBackdrop(Class cls) {
    return KDClassChainContains(cls, "InputBackdrop") || KDClassChainContains(cls, "KeyboardBackdrop");
}

static void KDApplyKeyboardCorner(UIView *view) {
    CALayer *layer = view.layer;
    if (!layer) return;

    // 已经是我们要的样子就不再写，避免每次布局重设圆角打断动画
    if (fabs(layer.cornerRadius - KDKeyboardCornerRadius) < 0.01
        && layer.maskedCorners == (kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner)
        && layer.masksToBounds) {
        return;
    }

    layer.cornerRadius = KDKeyboardCornerRadius;
    layer.cornerCurve = kCACornerCurveContinuous;
    layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    layer.masksToBounds = YES;
}

static IMP KDOriginalBackdropLayout(Class cls) {
    for (size_t i = 0; i < gBackdropHookCount; i++) {
        if (gBackdropHooks[i].cls == cls) return gBackdropHooks[i].original;
    }
    return NULL;
}

// 每次布局都重新贴一次圆角：框架在换肤 / 换行数 / 换键盘类型时会重建 backdrop 并清掉圆角
static void KDKeyboardBackdropLayoutSubviews(UIView *self, SEL _cmd) {
    IMP original = KDOriginalBackdropLayout(object_getClass(self));
    if (original) { ((void (*)(id, SEL))original)(self, _cmd); }
    KDApplyKeyboardCorner(self);
}

static BOOL KDClassImplementsSelector(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == sel) { found = YES; break; }
    }
    free(methods);
    return found;
}

// 只在类自身实现了 layoutSubviews 时才挂：否则会把方法加到子类上，破坏继承链的执行顺序
static void KDScanAndHookBackdrops(void) {
    SEL layoutSel = @selector(layoutSubviews);
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;

    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)count);
    if (!classes) return;
    count = objc_getClassList(classes, count);

    for (int i = 0; i < count; i++) {
        Class cls = classes[i];
        if (!KDLooksLikeKeyboardBackdrop(cls)) continue;
        if (!KDClassImplementsSelector(cls, layoutSel)) continue;
        if (KDOriginalBackdropLayout(cls)) continue;  // 已挂过
        if (gBackdropHookCount >= (size_t)KDMaxBackdropHooks) break;

        Method method = class_getInstanceMethod(cls, layoutSel);
        if (!method) continue;
        IMP original = method_setImplementation(method, (IMP)KDKeyboardBackdropLayoutSubviews);
        gBackdropHooks[gBackdropHookCount].cls = cls;
        gBackdropHooks[gBackdropHookCount].original = original;
        gBackdropHookCount++;
    }
    free(classes);
}

// 类可能晚于 dylib 加载：进程序列化时扫一次，首次弹出键盘时再补扫一次
static int gBackdropScanCount = 0;
static void KDEnsureBackdropHooks(void) {
    if (gBackdropScanCount >= 2) return;
    gBackdropScanCount++;
    KDScanAndHookBackdrops();
}

static void KDWalkAndRound(UIView *view) {
    if (!view) return;
    if (KDLooksLikeKeyboardBackdrop(object_getClass(view))) { KDApplyKeyboardCorner(view); }
    for (UIView *subview in view.subviews) { KDWalkAndRound(subview); }
}

// 兜底：类名万一不同，键盘出现后直接在窗口树里按 view 找一层
static void KDRoundKeyboardInWindows(void) {
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        KDWalkAndRound(window);
    }
}

#pragma mark - 入口

__attribute__((constructor)) static void KBDefaultInit(void) {
    @autoreleasepool {
        KDEnsureBackdropHooks();

        // 弹出时记录安全输入状态，收起时据此跳过；顺带给键盘上圆角
        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            @autoreleasepool {
                KDSecureKeyboardShowing = KDIsSecureInputActive();
                KDEnsureBackdropHooks();
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardDidShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            @autoreleasepool {
                KDEnsureBackdropHooks();
                KDRoundKeyboardInWindows();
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