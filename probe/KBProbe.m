#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// 只读取证探针：遍历键盘所在窗口的视图树，记录类名 / frame / 圆角 / 背景子视图，
// 不 hook、不 swizzle、不修改任何视图；每个视图处理都包在 @try 内。
// 日志按 pid+进程名分文件，避免多进程注入互相覆盖。

static NSMutableString *gLog;
static NSMutableSet *gKeyClasses;

static void PBLog(NSString *fmt, ...) {
    if (!gLog) gLog = [NSMutableString string];
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    [gLog appendString:line]; [gLog appendString:@"\n"];
}

static NSString *PBProcessName(void) {
    @try { return [[NSProcessInfo processInfo] processName] ?: @""; } @catch (__unused NSException *e) { return @""; }
}

static NSString *PBTag(void) {
    NSString *b = @"";
    @try { b = [[NSBundle mainBundle] bundleIdentifier] ?: @""; } @catch (__unused NSException *e) {}
    return [NSString stringWithFormat:@"%d_%@", [[NSProcessInfo processInfo] processIdentifier], b];
}

static NSArray *PBLogPaths(void) {
    NSString *tag = PBTag();
    return @[
        [NSString stringWithFormat:@"/var/mobile/Library/KBProbe_%@.txt", tag],
        [NSString stringWithFormat:@"/var/jb/var/mobile/Library/KBProbe_%@.txt", tag],
        [NSString stringWithFormat:@"/tmp/KBProbe_%@.txt", tag],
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
        PBLog(@"%@[%@] frame=%@ hidden=%d subs=%lu layers=%lu corner=%.2f mask=%d maskCorners=%lu curve=%@ bg=%@",
              pad, cn, NSStringFromCGRect(v.frame), v.hidden,
              (unsigned long)v.subviews.count,
              (unsigned long)v.layer.sublayers.count,
              v.layer.cornerRadius, v.layer.masksToBounds,
              (unsigned long)v.layer.maskedCorners, v.layer.cornerCurve,
              PBColorDesc(v.backgroundColor));
        if ([cn hasPrefix:@"UIKB"] || [cn hasPrefix:@"_UIKB"] ||
            [cn hasPrefix:@"UIKeyboard"] || [cn hasPrefix:@"TUI"] ||
            [cn containsString:@"Keyplane"] || [cn containsString:@"CompatInput"] ||
            [cn containsString:@"KeyView"] || [cn containsString:@"Candidate"]) {
            if (!gKeyClasses) gKeyClasses = [NSMutableSet set];
            [gKeyClasses addObject:cn];
        }
        for (UIView *s in v.subviews) PBWalk(s, depth + 1);
    } @catch (__unused NSException *e) {}
}

static void PBAddWindow(NSMutableArray *wins, id w) {
    @try {
        if (w && [w isKindOfClass:[UIWindow class]] && ![wins containsObject:w]) [wins addObject:w];
    } @catch (__unused NSException *e) {}
}

static NSMutableArray *PBWindows(void) {
    NSMutableArray *wins = [NSMutableArray array];
    @try {
        for (UIWindow *w in [UIApplication sharedApplication].windows) PBAddWindow(wins, w);
    } @catch (__unused NSException *e) {}
    @try {
        id app = [UIApplication sharedApplication];
        // 私有 _windows 兜底，避免主 windows 集合漏掉键盘窗口
        id priv = [app valueForKey:@"_windows"];
        if ([priv isKindOfClass:[NSArray class]]) {
            for (UIWindow *w in priv) PBAddWindow(wins, w);
        }
        if ([app respondsToSelector:@selector(connectedScenes)]) {
            NSSet *scenes = [app connectedScenes];
            for (id scene in scenes) {
                if ([scene respondsToSelector:@selector(windows)]) {
                    for (UIWindow *w in [scene windows]) PBAddWindow(wins, w);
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
        if (gKeyClasses.count) {
            PBLog(@"round %d KEY CLASSES SEEN: %@", round, [[gKeyClasses allObjects] componentsJoinedByString:@", "]);
        } else {
            PBLog(@"round %d KEY CLASSES SEEN: (none)", round);
        }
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
    PBLog(@"PROBE LOADED pid=%d bundle=%@ proc=%@", [[NSProcessInfo processInfo] processIdentifier], bid, PBProcessName());
    PBCheckClasses();

    // 非 UIKit 进程（守护进程等）没有 UIApplication 类：只记日志早退，不遍历窗口
    if (!objc_getClass("UIApplication")) {
        PBLog(@"skip: no UIApplication class");
        PBFlush();
        return;
    }

    // 同步对照：constructor 阶段 UIApplication / windows 是否可用
    @try {
        NSUInteger n = [UIApplication sharedApplication].windows.count;
        PBLog(@"ctor sync windows=%lu", (unsigned long)n);
    } @catch (__unused NSException *e) { PBLog(@"ctor sync UIApp EXC"); }
    PBFlush();

    if (PBIsSpringBoard()) {
        PBLog(@"skip walk in SpringBoard");
        PBFlush();
        return;
    }

    // 对照：主队列异步 block 在注入环境是否被调度
    dispatch_async(dispatch_get_main_queue(), ^{
        PBLog(@"MAIN_ASYNC_OK");
        PBFlush();
    });

    // 同步注册通知；回调在发通知线程（主线程），直接遍历，不再套主队列延迟
    [[NSNotificationCenter defaultCenter] addObserverForName:UIKeyboardDidShowNotification
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(__unused NSNotification *note) {
        PBLog(@"KEYBOARD SHOW NOTIFIED");
        PBProbe(99);
    }];

    // 兜底：全局队列延迟后切主队列遍历，三轮
    double delays[] = {0.8, 2.0, 3.5};
    for (int i = 0; i < 3; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_global_queue(0, 0), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ PBProbe(i + 1); });
        });
    }
}
