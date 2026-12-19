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

// 不依赖具体类名（上一版按 "InputBackdrop" 找背景层，在 16.5 上没命中或不是可见层）。
// 现在的判定有两条，命中任一即认为是键盘那一块：
//   a) 类名链里含 InputSetHost / Backdrop / KeyboardPlatter（宿主的类名多年稳定）
//   b) 该视图在窗口坐标里的矩形与键盘最终矩形等大
// 命中后对整块容器设 masksToBounds + 顶部两角 11pt：背景层、模糊层、按键一起被裁，
// 所以一定看得见。只裁顶部——底部两角贴着屏幕底边，裁了会在屏幕最下方露出后面的内容。
static const CGFloat KDKeyboardCornerRadius = 11.0;
enum { KDMaxLayoutHooks = 12 };

typedef struct {
    Class cls;
    IMP original;
} KDLayoutHook;

static KDLayoutHook gLayoutHooks[KDMaxLayoutHooks];
static size_t gLayoutHookCount = 0;
static CGRect gKeyboardFrame;   // 静态变量默认零值，等于 CGRectZero
static BOOL gHasKeyboardFrame = NO;

static void KDKeyboardLayoutSubviews(UIView *self, SEL _cmd);

static BOOL KDRectsAlmostEqual(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) < 1.5
        && fabs(a.origin.y - b.origin.y) < 1.5
        && fabs(a.size.width - b.size.width) < 1.5
        && fabs(a.size.height - b.size.height) < 1.5;
}

static BOOL KDClassChainContains(Class cls, const char *needle) {
    for (Class current = cls; current && current != [NSObject class]; current = class_getSuperclass(current)) {
        const char *name = class_getName(current);
        if (name && strstr(name, needle)) return YES;
    }
    return NO;
}

static BOOL KDLooksLikeKeyboardSurface(Class cls) {
    return KDClassChainContains(cls, "InputSetHost")
        || KDClassChainContains(cls, "Backdrop")
        || KDClassChainContains(cls, "KeyboardPlatter");
}

static BOOL KDIsKeyboardLike(UIView *view) {
    if (!view) return NO;
    if (KDLooksLikeKeyboardSurface(object_getClass(view))) return YES;
    if (!gHasKeyboardFrame) return NO;
    CGRect frameInWindow = [view convertRect:view.bounds toView:nil];
    return KDRectsAlmostEqual(frameInWindow, gKeyboardFrame);
}

static void KDApplyKeyboardCorner(UIView *view) {
    CALayer *layer = view.layer;
    if (!layer) return;

    // 已经是目标状态就不重复写，避免每次布局重设圆角
    if (fabs(layer.cornerRadius - KDKeyboardCornerRadius) < 0.01
        && layer.masksToBounds
        && layer.maskedCorners == (kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner)) {
        return;
    }

    layer.cornerRadius = KDKeyboardCornerRadius;
    layer.cornerCurve = kCACornerCurveContinuous;
    layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    layer.masksToBounds = YES;
}

static IMP KDOriginalLayout(Class cls) {
    for (size_t i = 0; i < gLayoutHookCount; i++) {
        if (gLayoutHooks[i].cls == cls) return gLayoutHooks[i].original;
    }
    return NULL;
}

// 容器每次重新布局后补一次圆角（框架会清掉）
static void KDKeyboardLayoutSubviews(UIView *self, SEL _cmd) {
    IMP original = KDOriginalLayout(object_getClass(self));
    if (original) { ((void (*)(id, SEL))original)(self, _cmd); }
    if (KDIsKeyboardLike(self)) { KDApplyKeyboardCorner(self); }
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

// 键盘换行数 / 换肤 / 切输入法时会重建内部视图并清掉圆角，所以对容器类挂一次布局回调
static void KDHookLayoutIfNeeded(Class cls) {
    if (!cls || KDOriginalLayout(cls)) return;
    SEL sel = @selector(layoutSubviews);
    if (!KDClassImplementsSelector(cls, sel)) return;   // 只挂自身实现的类，避免打乱继承链
    if (gLayoutHookCount >= (size_t)KDMaxLayoutHooks) return;

    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    gLayoutHooks[gLayoutHookCount].cls = cls;
    gLayoutHooks[gLayoutHookCount].original = method_setImplementation(method, (IMP)KDKeyboardLayoutSubviews);
    gLayoutHookCount++;
}

static void KDWalkViews(UIView *view, void (^body)(UIView *)) {
    if (!view) return;
    body(view);
    for (UIView *subview in view.subviews) { KDWalkViews(subview, body); }
}

static void KDRoundKeyboard(void) {
    if (!gHasKeyboardFrame) return;
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        if (window.hidden || window.alpha < 0.01) continue;
        KDWalkViews(window, ^(UIView *view) {
            if (!KDIsKeyboardLike(view)) return;
            KDApplyKeyboardCorner(view);
            KDHookLayoutIfNeeded(object_getClass(view));
        });
    }
}

static void KDRecordKeyboardFrame(NSNotification *note) {
    NSValue *value = note.userInfo[UIKeyboardFrameEndUserInfoKey];
    if (!value) return;
    // 通知里的矩形是屏幕坐标，窗口铺满屏幕时与窗口坐标一致
    gKeyboardFrame = value.CGRectValue;
    gHasKeyboardFrame = YES;
}

#pragma mark - 入口

__attribute__((constructor)) static void KBDefaultInit(void) {
    @autoreleasepool {
        // 弹出时记录安全输入状态，收起时据此跳过
        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            @autoreleasepool {
                KDSecureKeyboardShowing = KDIsSecureInputActive();
                KDRecordKeyboardFrame(note);
                KDRoundKeyboard();
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardDidShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            @autoreleasepool {
                KDRecordKeyboardFrame(note);
                KDRoundKeyboard();
                // 动画收尾后视图可能刚完成一次布局，再贴一次
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    KDRoundKeyboard();
                });
            }
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillChangeFrameNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            KDRecordKeyboardFrame(note);
            KDRoundKeyboard();
        }];

        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardWillHideNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            gHasKeyboardFrame = NO;
            KDPresetPreferredInputMode();
        }];
    }
}