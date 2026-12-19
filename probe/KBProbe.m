#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// 只读取证探针：遍历键盘所在窗口的视图树，记录类名 / frame / 圆角 / 背景子视图，
// 不 hook、不 swizzle、不修改任何视图；每个视图处理都包在 @try 内。
// 日志写到多路径兜底，真机回传 KBProbe.txt 即可。

static NSMutableString *gLog;

static void PBLog(NSString *fmt, ...) {
    if (!gLog) gLog = [NSMutableString string];
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    [gLog appendString:line]; [gLog appendString:@"\n"];
}

static NSArray *PBLogPaths(void) {
    return @[
        @"/var/mobile/Library/KBProbe.txt",
        @"/var/jb/var/mobile/Library/KBProbe.txt",
        @"/tmp/KBProbe.txt",
    ];
}

static void PBFlush(void) {
    if (!gLog) return;
    for (NSString *p in PBLogPaths()) {
        @try { [gLog writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil]; }
        @catch (__unused NSException *e) {}
    }
}

static void PBCheckClasses(void) {
    NSArray *names = @[
        @"UIKBKeyView", @"UIKBKeyplaneView", @"UIKBTree", @"UIKBKey",
        @"UIKBKeyContainerView", @"UIKBRenderGeometry", @"UIKeyboardLayoutStar",
        @"UIInputSetHostView", @"UIKeyboard", @"TUICandidateCell",
    ];
    for (NSString *n in names) {
        Class c = objc_getClass(n.UTF8String);
        PBLog(@"  class %-22s = %@", n.UTF8String, c ? @"EXISTS" : @"nil");
    }
}

static NSString *PBColorDesc(id color) {
    if (!color) return @"nil";
    @try {
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if ([color getRed:&r green:&g blue:&b alpha:&a])
            return [NSString stringWithFormat:@"rgba(%.2f,%.2f,%.2f,%.2f)", r, g, b, a];
    } @catch (__unused NSException *e) {}
    return @"(?)";
}

static void PBWalk(UIView *v, int depth) {
    if (depth > 14) return;
    @try {
        NSString *cn = NSStringFromClass([v class]);
        NSString *pad = [@"" stringByPaddingToLength:depth * 2 withString:@" " startingAtIndex:0];
        PBLog(@"%@[%@] frame=%@ hidden=%d subs=%lu layers=%lu corner=%.2f mask=%d bg=%@",
              pad, cn, NSStringFromCGRect(v.frame), v.hidden,
              (unsigned long)v.subviews.count,
              (unsigned long)v.layer.sublayers.count,
              v.layer.cornerRadius, v.layer.masksToBounds,
              PBColorDesc(v.backgroundColor));
        for (UIView *s in v.subviews) PBWalk(s, depth + 1);
    } @catch (__unused NSException *e) {}
}

static NSMutableArray *PBWindows(void) {
    NSMutableArray *wins = [NSMutableArray array];
    @try {
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w && ![wins containsObject:w]) [wins addObject:w];
        }
    } @catch (__unused NSException *e) {}
    @try {
        id app = [UIApplication sharedApplication];
        if ([app respondsToSelector:@selector(connectedScenes)]) {
            NSSet *scenes = [app connectedScenes];
            for (id scene in scenes) {
                if ([scene respondsToSelector:@selector(windows)]) {
                    for (UIWindow *w in [scene windows]) {
                        if (w && ![wins containsObject:w]) [wins addObject:w];
                    }
                }
            }
        }
    } @catch (__unused NSException *e) {}
    return wins;
}

static void PBProbe(int round) {
    @try {
        PBLog(@"===== PROBE DUMP round %d =====", round);
        NSArray *wins = PBWindows();
        PBLog(@"round %d windows=%lu", round, (unsigned long)wins.count);
        for (UIWindow *w in wins) PBWalk(w, 0);
        PBFlush();
    } @catch (__unused NSException *e) {
        PBLog(@"round %d EXC: %@", round, e.reason);
        PBFlush();
    }
}

// 探针目标是前台 App 里的系统键盘；SpringBoard 被统一注入后只记一行，不遍历其私有视图树。
static BOOL PBIsSpringBoard(void) {
    @try {
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        return [bid isEqualToString:@"com.apple.springboard"];
    } @catch (__unused NSException *e) { return NO; }
}

__attribute__((constructor)) static void KBProbeInit(void) {
    if (!gLog) gLog = [NSMutableString string];
    NSString *bid = @"";
    @try { bid = [[NSBundle mainBundle] bundleIdentifier] ?: @""; } @catch (__unused NSException *e) {}
    PBLog(@"PROBE LOADED pid=%d bundle=%@", [[NSProcessInfo processInfo] processIdentifier], bid);
    PBCheckClasses();
    PBFlush();

    if (PBIsSpringBoard()) {
        PBLog(@"skip walk in SpringBoard");
        PBFlush();
        return;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardDidShowNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ PBProbe(99); });
        }];
        // 不依赖通知：主动排三轮延迟遍历，覆盖键盘早于注入弹出的情况
        double delays[] = {0.8, 2.0, 3.5};
        for (int i = 0; i < 3; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ PBProbe(i + 1); });
        }
    });
}
