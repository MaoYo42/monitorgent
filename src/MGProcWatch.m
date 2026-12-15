//
//  MGProcWatch.m
//  MonitorGent
//

#import "MGProcWatch.h"
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import "MGTheme.h"

@implementation MGProcAnomaly
@end

#pragma mark - 白名单

/// 系统必备 + 自己签名的自用 App。命中只是「扣 20 分」，不是完全排除
static NSSet<NSString *> *MGWhitelist(void) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[
            @"MonitorGent", @"Finder", @"Dock", @"SystemUIServer", @"WindowServer",
            @"loginwindow", @"ControlCenter", @"NotificationCenter", @"Spotlight",
            @"coreaudiod", @"UserEventAgent", @"launchd", @"mds", @"mds_stores",
            @"cloudd", @"bird", @"sharingd", @"rapportd", @"nsurlsessiond",
            @"Backup and Sync", @"Google Chrome Helper", @"Safari", @"DoubaoWork",
            @"Doubao", @"Terminal", @"iTerm2", @"sshd", @"tmux",
        ]];
    });
    return set;
}

BOOL MGProcWatchIsWhitelisted(NSString *name) {
    if (!name.length) return NO;
    if ([MGWhitelist() containsObject:name]) return YES;
    // 按前缀兜底：Safari Networking、Chrome Helper (Renderer) 这类子进程
    for (NSString *w in MGWhitelist()) {
        if ([name hasPrefix:w]) return YES;
    }
    return NO;
}

#pragma mark - 评分

double MGProcAnomalyScore(double watts, double baseline, double sustained,
                          BOOL background, double tempSlopeC, BOOL whitelisted) {
    // 噪声地板：实测空闲 App 的计费能耗在 0.02–0.07 W 量级，低于 0.20 W 的
    // 波动没有意义（乘个倍数也能「超基线 10 倍」），直接不参与判定
    if (!(watts >= 0.20)) return 0;

    double score = 0;

    // 有基线就按倍数判；基线只在极安静时才学，所以哪怕先验 0.08 W 也可靠
    if (baseline >= 0.05) {
        double r = watts / baseline;
        if (r >= 8.0)      score += 55;
        else if (r >= 4.0) score += 40;
        else if (r >= 2.0) score += 25;
    } else if (watts >= 1.5) {
        // 没基线（刚启动/刚装）时的绝对兜底：后台 1.5 W 已经不小声了
        score += 25;
    }

    if (sustained >= 60) score += 15;
    if (background) score += 20;
    if (!isnan(tempSlopeC) && tempSlopeC > 3.0) score += 15;
    if (whitelisted) score -= 20;

    if (score < 0) score = 0;
    if (score > 100) score = 100;
    return score;
}

#pragma mark - 可见窗口集合

/// 前台 App + 所有在屏、普通层（layer 0）窗口的属主。这些进程算「用户看得见」
static NSSet<NSNumber *> *MGVisiblePIDs(void) {
    NSMutableSet *set = [NSMutableSet set];

    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (front.processIdentifier > 0) [set addObject:@(front.processIdentifier)];

    CFArrayRef wins = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly |
                                                 kCGWindowListExcludeDesktopElements,
                                                 kCGNullWindowID);
    if (wins) {
        for (NSDictionary *w in (__bridge NSArray *)wins) {
            NSNumber *owner = w[(id)kCGWindowOwnerPID];
            NSNumber *layer = w[(id)kCGWindowLayer];
            if (!owner) continue;
            if (layer && layer.integerValue != 0) continue;   // 菜单栏/浮动窗/桌面不算
            [set addObject:owner];
        }
        CFRelease(wins);
    }
    return set;
}

#pragma mark - 实现

@implementation MGProcWatch {
    NSString *_path;

    NSMutableDictionary<NSString *, NSNumber *> *_baseline;    // 名称 → 基线瓦（EMA）
    NSMutableDictionary<NSString *, NSNumber *> *_sustained;   // 名称 → 已持续秒
    NSMutableDictionary<NSString *, NSNumber *> *_lastNotify;  // 名称 → 上次提醒墙钟
    NSTimeInterval _lastIngest;

    MGProcAnomaly *_top;
    NSMutableArray<NSString *> *_recentNames;                  // 今日触发过的进程名（去重展示）

    NSString *_day;
    NSInteger _flaggedToday;   // ≥70
    NSInteger _loggedToday;    // ≥50
    NSInteger _notifyToday;
}

- (instancetype)init { return [self initWithStatePath:nil]; }

- (instancetype)initWithStatePath:(NSString *)path {
    self = [super init];
    if (!self) return nil;

    if (!path.length) {
        NSString *base = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                              NSUserDomainMask, YES) firstObject];
        path = [[base stringByAppendingPathComponent:@"MonitorGent"] stringByAppendingPathComponent:@"procwatch.json"];
    }
    _path = [path copy];
    _baseline = [NSMutableDictionary dictionary];
    _sustained = [NSMutableDictionary dictionary];
    _lastNotify = [NSMutableDictionary dictionary];
    _recentNames = [NSMutableArray array];
    _day = [self todayKey];
    [self load];
    return self;
}

- (NSString *)todayKey {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    return [df stringFromDate:MGNowDate()];
}

- (void)load {
    NSData *d = [NSData dataWithContentsOfFile:_path];
    if (!d) return;
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    if (![root isKindOfClass:[NSDictionary class]]) return;

    NSDictionary *b = root[@"baseline"];
    if ([b isKindOfClass:[NSDictionary class]]) {
        for (NSString *k in b) {
            NSNumber *v = b[k];
            if ([v isKindOfClass:[NSNumber class]]) _baseline[k] = v;
        }
    }
    if ([root[@"day"] isEqual:_day]) {
        _flaggedToday = [root[@"flagged"] integerValue];
        _loggedToday = [root[@"logged"] integerValue];
        _notifyToday = [root[@"notified"] integerValue];
    }
}

- (void)persist {
    NSMutableDictionary *root = [NSMutableDictionary dictionary];
    root[@"baseline"] = _baseline ?: @{};
    root[@"day"] = _day ?: @"";
    root[@"flagged"] = @(_flaggedToday);
    root[@"logged"] = @(_loggedToday);
    root[@"notified"] = @(_notifyToday);
    // 便于事后排查：记下当前最高分那条的快照
    if (_top) {
        root[@"top"] = @{@"name": _top.name ?: @"",
                         @"score": @(_top.score),
                         @"sustained": @(_top.sustained),
                         @"watts": @(_top.watts),
                         @"bg": @(_top.background)};
    }

    NSString *dir = [_path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                                               attributes:nil error:NULL];
    NSData *d = [NSJSONSerialization dataWithJSONObject:root options:0 error:NULL];
    [d writeToFile:_path atomically:YES];
}

- (void)rollDayIfNeeded {
    NSString *today = [self todayKey];
    if ([today isEqualToString:_day]) return;
    _day = today;
    _flaggedToday = 0;
    _loggedToday = 0;
    _notifyToday = 0;
    [_recentNames removeAllObjects];
}

- (void)ingest:(NSArray<MGProcessInfo *> *)procs atTime:(NSTimeInterval)now tempSlope:(double)tempSlopeC {
    [self rollDayIfNeeded];

    double dt = (_lastIngest > 0 && now > _lastIngest) ? MIN(10.0, now - _lastIngest) : 3.0;
    _lastIngest = now;

    NSSet<NSNumber *> *visible = MGVisiblePIDs();
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    MGProcAnomaly *best = nil;

    for (MGProcessInfo *p in procs) {
        if (!p.name.length) continue;
        [seen addObject:p.name];

        double watts = p.hasEnergy ? p.energyWatts : -1;
        if (watts < 0) continue;                 // 拿不到能耗的（root/他人）不参与打分

        BOOL bg = ![visible containsObject:@(p.pid)];
        BOOL wl = MGProcWatchIsWhitelisted(p.name);

        NSNumber *bn = _baseline[p.name];
        double baseline = bn ? bn.doubleValue : NAN;
        // 从没见过这个进程时：你在用的（前台/有窗口）就按它的当前水平学基线，
        // 免得你一打开 Xcode 编译就被判异常；看不见的则给一个「安静」低先验，
        // 否则一个刚起来的偷跑进程会把自己第一帧的高能耗当成常态。
        if (isnan(baseline)) baseline = bg ? 0.08 : watts;

        // 先算不加「持续」分的部分，用来决定要不要累计持续时长
        double preScore = MGProcAnomalyScore(watts, baseline, 0, bg, tempSlopeC, wl);
        double sus = _sustained[p.name] ? _sustained[p.name].doubleValue : 0;
        if (preScore >= 40) {
            sus += dt;
        } else {
            // 掉下去的帧不清零，只按时间衰减：能耗是抖的，一次低谷不该把攒下的持续时长全归零
            sus = MAX(0.0, sus - dt);
        }
        if (sus > 0) _sustained[p.name] = @(sus);
        else [_sustained removeObjectForKey:p.name];

        double score = MGProcAnomalyScore(watts, baseline, sus, bg, tempSlopeC, wl);

        // 基线只学「正常时」的样子：异常期间学习会把基线养胖，以后就判不出来了
        if (score < 25) {
            double learned = baseline * 0.8 + watts * 0.2;
            _baseline[p.name] = @(MAX(0.08, learned));
        }

        if (score >= 40 && (!best || score > best.score)) {
            MGProcAnomaly *a = [[MGProcAnomaly alloc] init];
            a.name = p.name;
            a.pid = p.pid;
            a.score = score;
            a.watts = watts;
            a.cpuPercent = p.cpuPercent;
            a.sustained = sus;
            a.baseline = baseline;
            a.background = bg;

            NSMutableArray *bits = [NSMutableArray array];
            if (!isnan(baseline) && baseline > 0) {
                [bits addObject:[NSString stringWithFormat:@"能耗是自身基线 %.1f 倍",
                                 watts / baseline]];
            } else {
                [bits addObject:@"能耗偏高（基线学习中）"];
            }
            if (bg) [bits addObject:@"不在前台、无可见窗口"];
            if (sus >= 60) [bits addObject:[NSString stringWithFormat:@"已持续 %ld 分钟",
                                            (long)(sus / 60)]];
            if (!isnan(tempSlopeC) && tempSlopeC > 3.0) {
                [bits addObject:[NSString stringWithFormat:@"同期整机升温 +%.1f°C", tempSlopeC]];
            }
            a.reason = [bits componentsJoinedByString:@" · "];
            best = a;
        }
    }

    // 进程消失了就把持续计时清掉
    for (NSString *n in _sustained.allKeys) {
        if (![seen containsObject:n]) [_sustained removeObjectForKey:n];
    }

    _top = best;

    // 按「事件」计数而不是按采样帧：同一进程持续异常只算一次，直到它掉下阈值
    if (best) {
        BOOL isNew = ![_recentNames containsObject:best.name];
        if (isNew) {
            [_recentNames insertObject:best.name atIndex:0];
            if (_recentNames.count > 5) [_recentNames removeLastObject];
            if (best.score >= 50) _loggedToday++;
        }
        // 刚好跨过 60 秒那一刻才算一次「提醒级」
        if (best.score >= 70 && best.sustained >= 60 && best.sustained - dt < 60) _flaggedToday++;
    }

    [self persist];
}

- (BOOL)shouldNotifyTop {
    if (!_top || _top.score < 70) return NO;
    if (_top.sustained < 60) return NO;              // 短峰值不打扰
    if (_notifyToday >= 5) return NO;                // 一天最多 5 条

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSNumber *last = _lastNotify[_top.name];
    if (last && now - last.doubleValue < 3600) return NO;   // 同一进程 1 小时一次

    _lastNotify[_top.name] = @(now);
    _notifyToday++;
    [self persist];
    return YES;
}

- (NSInteger)flaggedToday { return _flaggedToday; }
- (NSInteger)loggedToday { return _loggedToday; }

- (NSDictionary<NSString *, id> *)summary {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"today"] = @(_flaggedToday);
    d[@"logged"] = @(_loggedToday);
    d[@"names"] = [_recentNames copy];

    if (!_top) {
        d[@"count"] = @0;
        return d;
    }
    d[@"count"] = @1;
    d[@"name"] = _top.name ?: @"";
    d[@"score"] = @(_top.score);
    d[@"watts"] = @(_top.watts);
    d[@"ratio"] = @(_top.baseline > 0 ? _top.watts / _top.baseline : 0);
    d[@"cpu"] = @(_top.cpuPercent);
    d[@"mins"] = @(_top.sustained / 60.0);
    d[@"bg"] = @(_top.background);
    d[@"reason"] = _top.reason ?: @"";
    return d;
}

#pragma mark - 自检

+ (BOOL)runSelfTest {
    BOOL ok = YES;
    NSMutableString *log = [NSMutableString stringWithString:@"[后台异常评分]\n"];

    struct { double w, b, sus, slope; BOOL bg, wl; double expect; NSString *what; } cases[] = {
        {0.10, 0.50, 0,   NAN, NO,  NO,  0, @"安静进程：低于基线，0 分"},
        {0.15, 0.05, 300, NAN, YES, NO,  0, @"低于 0.20 W 噪声地板，再久也不判"},
        {1.00, 0.40, 0,   NAN, NO,  NO,  25, @"2.5 倍基线，前台 → 25"},
        {1.00, 0.40, 0,   NAN, YES, NO,  45, @"同上但后台 → 45"},
        {2.00, 0.40, 120, NAN, YES, NO,  75, @"5 倍基线 + 后台 + 持续 2 分钟 → 75"},
        {4.00, 0.40, 120, 5.0, YES, NO,  100, @"10 倍 + 后台 + 持续 + 升温，封顶 100"},
        {2.00, 0.40, 120, NAN, YES, YES, 55, @"同上但白名单 → 扣 20"},
        {1.60, NAN,  0,   NAN, YES, NO,  45, @"没基线：1.6 W 绝对兜底 25 + 后台 20"},
    };

    for (unsigned i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        double got = MGProcAnomalyScore(cases[i].w, cases[i].b, cases[i].sus,
                                        cases[i].bg, cases[i].slope, cases[i].wl);
        BOOL pass = fabs(got - cases[i].expect) < 0.51;
        if (!pass) ok = NO;
        [log appendFormat:@"  %@ %3.0f（期望 %3.0f）— %@\n",
                          pass ? @"✓" : @"✗", got, cases[i].expect, cases[i].what];
    }

    // 白名单前缀匹配
    BOOL wl1 = MGProcWatchIsWhitelisted(@"Safari Networking");
    BOOL wl2 = MGProcWatchIsWhitelisted(@"SuspiciousAgent");
    if (!wl1 || wl2) ok = NO;
    [log appendFormat:@"  %@ 白名单前缀匹配 Safari Networking=%@ / SuspiciousAgent=%@\n",
                      (wl1 && !wl2) ? @"✓" : @"✗", wl1 ? @"是" : @"否", wl2 ? @"是" : @"否"];

    // 集成：喂三段假的能耗序列，第三段应该被判出来并进入 summary
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mgprocwatch-selftest.json"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    MGProcWatch *w = [[MGProcWatch alloc] initWithStatePath:tmp];

    MGProcessInfo *seed = [[MGProcessInfo alloc] init];
    seed.pid = 999001;
    seed.name = @"FakeRunaway";
    seed.hasEnergy = YES;

    double t = 1000;
    for (int i = 0; i < 4; i++) {           // 先学基线：0.3 W 左右
        seed.energyWatts = 0.30 + 0.01 * i;
        [w ingest:@[seed] atTime:(t += 3) tempSlope:NAN];
    }
    for (int i = 0; i < 25; i++) {           // 突然飙到 3 W，持续 75 秒
        seed.energyWatts = 3.0;
        [w ingest:@[seed] atTime:(t += 3) tempSlope:4.5];
    }
    NSDictionary *sum = w.summary;
    BOOL detected = [sum[@"count"] integerValue] == 1 &&
                    [sum[@"name"] isEqual:@"FakeRunaway"] &&
                    [sum[@"score"] doubleValue] >= 70;
    if (!detected) ok = NO;
    [log appendFormat:@"  %@ 集成：FakeRunaway 被判出（分数 %.0f，今日 %ld 次）\n",
                      detected ? @"✓" : @"✗", [sum[@"score"] doubleValue], (long)w.flaggedToday];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

    printf("%s", log.UTF8String);
    printf("%s\n", ok ? "[后台异常] 自检通过" : "[后台异常] 自检失败");
    return ok;
}

@end