//
//  MGAlerts.m
//  MonitorGent
//

#import "MGAlerts.h"
#import <UserNotifications/UserNotifications.h>
#include <math.h>

NSString *MGAlertRuleTitle(MGAlertRule rule) {
    switch (rule) {
        case MGAlertRuleCPU:        return @"CPU 持续高占用";
        case MGAlertRuleTemp:       return @"温度过高";
        case MGAlertRuleMemory:     return @"内存压力危急";
        case MGAlertRuleDisk:       return @"磁盘空间不足";
        case MGAlertRuleBattery:    return @"电量偏低";
        case MGAlertRuleAdapter:    return @"适配器功率不足";
        case MGAlertRulePublicIP:   return @"公网 IP 变更";
        case MGAlertRulePacketLoss: return @"网络丢包";
        case MGAlertRuleRunaway:    return @"后台异常耗电";
        default: return @"告警";
    }
}

/// 每条规则的静默参数：保持时长 + 冷却时长
typedef struct {
    NSTimeInterval hold;
    NSTimeInterval cooldown;
    double threshold;
} MGRuleSpec;

static const MGRuleSpec kSpecs[MGAlertRuleCount] = {
    [MGAlertRuleCPU]        = {20,  900,  85.0},   // %
    [MGAlertRuleTemp]       = {10,  900,  95.0},   // °C
    [MGAlertRuleMemory]     = {5,   1800, 4.0},    // 压力等级
    [MGAlertRuleDisk]       = {0,   21600, 10.0},  // GB 可用
    [MGAlertRuleBattery]    = {0,   1800, 20.0},   // %
    [MGAlertRuleAdapter]    = {60,  1800, 0.5},    // W 差
    [MGAlertRulePublicIP]   = {0,   300,  0},
    [MGAlertRulePacketLoss] = {60,  900,  0.20},   // 丢包比例
    [MGAlertRuleRunaway]    = {0,   0,    0},      // 由 MGProcWatch 判定并去重
};

@implementation MGAlertEvent
@end

@implementation MGAlerts {
    NSString *_path;
    NSMutableArray<MGAlertEvent *> *_events;

    // 保持时长按采样帧累加（不是看墙钟）：这样休眠/卡顿后不会一醒来就连环触发
    double _holdSecs[MGAlertRuleCount];
    NSTimeInterval _lastFire[MGAlertRuleCount];
    double _lastSnapshotTick;

    NSMutableDictionary<NSString *, NSNumber *> *_dailyCount;   // day → 条数（保留 30 天）
    NSString *_prevPublicIP;
    BOOL _prevOnAC;
    BOOL _notificationAsked;
}

- (instancetype)init { return [self initWithStatePath:nil]; }

- (instancetype)initWithStatePath:(NSString *)path {
    self = [super init];
    if (self) {
        if (!path.length) {
            NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:
                             @"Library/Application Support/MonitorGent"];
            [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                     withIntermediateDirectories:YES attributes:nil error:NULL];
            path = [dir stringByAppendingPathComponent:@"alerts.json"];
        }
        _path = [path copy];
        _events = [NSMutableArray array];
        _dailyCount = [NSMutableDictionary dictionary];
        for (int i = 0; i < MGAlertRuleCount; i++) {
            _holdSecs[i] = 0;
            _lastFire[i] = 0;
        }
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        _recordEnabled = [d objectForKey:@"MGAlertsRecord"] ? [d boolForKey:@"MGAlertsRecord"] : YES;
        _notifyEnabled = [d boolForKey:@"MGAlertsNotify"];
        [self load];
    }
    return self;
}

- (void)setRecordEnabled:(BOOL)recordEnabled {
    _recordEnabled = recordEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:recordEnabled forKey:@"MGAlertsRecord"];
}

- (void)setNotifyEnabled:(BOOL)notifyEnabled {
    _notifyEnabled = notifyEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:notifyEnabled forKey:@"MGAlertsNotify"];
    if (notifyEnabled) [self requestNotificationAuthorization];
}

#pragma mark - 持久化

- (void)load {
    NSData *data = [NSData dataWithContentsOfFile:_path];
    if (!data) return;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];

    // 老文件是「事件数组」，新文件是 {events, daily}；两种都认
    NSArray *rows = nil;
    if ([obj isKindOfClass:NSArray.class]) {
        rows = obj;
    } else if ([obj isKindOfClass:NSDictionary.class]) {
        rows = ((NSDictionary *)obj)[@"events"];
        NSDictionary *daily = ((NSDictionary *)obj)[@"daily"];
        if ([daily isKindOfClass:NSDictionary.class]) {
            for (NSString *k in daily) {
                NSNumber *v = daily[k];
                if ([k isKindOfClass:NSString.class] && [v isKindOfClass:NSNumber.class]) {
                    _dailyCount[k] = v;
                }
            }
        }
    }
    if (![rows isKindOfClass:NSArray.class]) return;

    NSTimeInterval cutoff = [NSDate timeIntervalSinceReferenceDate] - 2 * 86400.0;
    NSMutableDictionary<NSString *, NSNumber *> *fromEvents = [NSMutableDictionary dictionary];
    NSDateFormatter *dayFmt = [[NSDateFormatter alloc] init];
    dayFmt.dateFormat = @"yyyy-MM-dd";
    for (NSDictionary *d in rows) {
        if (![d isKindOfClass:NSDictionary.class]) continue;
        NSTimeInterval at = [d[@"at"] doubleValue];
        if (at < cutoff) continue;
        MGAlertEvent *e = [[MGAlertEvent alloc] init];
        e.rule = (MGAlertRule)[d[@"rule"] integerValue];
        e.at = at;
        e.title = [d[@"title"] description] ?: @"";
        e.detail = [d[@"detail"] description] ?: @"";
        [_events addObject:e];

        // 老文件（数组时代）没有 daily，用事件表补一份，免得升级后「本周」从 0 开始
        NSString *day = [dayFmt stringFromDate:
                         [NSDate dateWithTimeIntervalSinceReferenceDate:at]];
        fromEvents[day] = @([fromEvents[day] integerValue] + 1);
    }

    // 事件表补出来的每日计数：只在比现有值大时采纳，避免重复累加
    BOOL migrated = NO;
    for (NSString *day in fromEvents) {
        if ([fromEvents[day] integerValue] > [_dailyCount[day] integerValue]) {
            _dailyCount[day] = fromEvents[day];
            migrated = YES;
        }
    }
    // 升级后第一次读盘要有痕迹，否则不产生新告警就一直只是内存里的补数
    if (migrated) [self persist];
}

- (void)persist {
    // 每天的数量表只留 30 天；事件表还是 2 天（够「最近告警」用）
    NSDateFormatter *dayFmt = [[NSDateFormatter alloc] init];
    dayFmt.dateFormat = @"yyyy-MM-dd";
    NSString *cut = [dayFmt stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-30 * 86400.0]];
    for (NSString *k in [_dailyCount allKeys]) {
        if ([k compare:cut] == NSOrderedAscending) [_dailyCount removeObjectForKey:k];
    }

    NSTimeInterval cutoff = [NSDate timeIntervalSinceReferenceDate] - 2 * 86400.0;
    NSMutableArray *rows = [NSMutableArray array];
    for (MGAlertEvent *e in _events) {
        if (e.at < cutoff) continue;
        [rows addObject:@{@"rule": @(e.rule), @"at": @(e.at),
                          @"title": e.title ?: @"", @"detail": e.detail ?: @""}];
    }
    while (rows.count > 200) [rows removeObjectAtIndex:0];
    NSDictionary *box = @{@"events": rows, @"daily": [_dailyCount copy]};
    NSData *data = [NSJSONSerialization dataWithJSONObject:box options:0 error:NULL];
    [data writeToFile:_path atomically:YES];
}

#pragma mark - 判定

static NSString *MGBytesGB(uint64_t b) {
    return [NSString stringWithFormat:@"%.1f GB", b / 1073741824.0];
}

- (BOOL)activeRule:(MGAlertRule)rule snapshot:(MGSnapshot *)s extra:(NSString *_Nullable *_Nullable)extra {
    switch (rule) {
        case MGAlertRuleCPU: {
            double pct = s.cpu.total * 100.0;
            if (isnan(pct) || pct < kSpecs[rule].threshold) return NO;
            if (extra) *extra = [NSString stringWithFormat:@"CPU %.0f%% · 已持续 %d 秒",
                                 pct, (int)kSpecs[rule].hold];
            return YES;
        }
        case MGAlertRuleTemp: {
            double p = s.tempStats.group[0].count ? s.tempStats.group[0].max : s.temps.cpuP;
            if (isnan(p) || p < kSpecs[rule].threshold) return NO;
            if (extra) *extra = [NSString stringWithFormat:@"CPU 温度 %.1f °C", p];
            return YES;
        }
        case MGAlertRuleMemory: {
            if (s.memory.pressure < (int)kSpecs[rule].threshold) return NO;
            double pct = s.memory.total ? (double)s.memory.used / s.memory.total * 100.0 : 0;
            if (extra) *extra = [NSString stringWithFormat:@"内存压力：危急 · 已用 %.0f%%", pct];
            return YES;
        }
        case MGAlertRuleDisk: {
            double gb = s.diskFree / 1073741824.0;
            if (gb <= 0 || gb >= kSpecs[rule].threshold) return NO;
            if (extra) *extra = [NSString stringWithFormat:@"系统盘可用 %@", MGBytesGB(s.diskFree)];
            return YES;
        }
        case MGAlertRuleBattery: {
            if (s.battery.external || s.battery.percent < 0) return NO;
            if (s.battery.percent > (int)kSpecs[rule].threshold) return NO;
            if (extra) *extra = [NSString stringWithFormat:@"电量 %d%%，建议接上电源", s.battery.percent];
            return YES;
        }
        case MGAlertRuleAdapter: {
            if (!s.power.onAC || !s.battery.charging) return NO;
            if (isnan(s.battery.inputW) || isnan(s.power.systemLoadW)) return NO;
            double gap = s.power.systemLoadW - s.battery.inputW;
            if (gap <= kSpecs[rule].threshold) return NO;
            if (extra) *extra = [NSString stringWithFormat:
                                 @"输入 %.1f W < 负载 %.1f W",
                                 s.battery.inputW, s.power.systemLoadW];
            return YES;
        }
        case MGAlertRulePublicIP: {
            if (!s.publicIP.length) return NO;
            if (!_prevPublicIP.length || [s.publicIP isEqualToString:_prevPublicIP]) return NO;
            if (extra) *extra = [NSString stringWithFormat:@"%@ → %@", _prevPublicIP, s.publicIP];
            return YES;
        }
        case MGAlertRulePacketLoss: {
            if (isnan(s.pingLoss) || s.pingLoss < kSpecs[rule].threshold) return NO;
            if (extra) *extra = [NSString stringWithFormat:@"丢包 %.0f%% · 时延 %.0f ms",
                                 s.pingLoss * 100.0, s.pingMs];
            return YES;
        }
        default:
            return NO;
    }
}

- (void)evaluateSnapshot:(MGSnapshot *)s {
    if (!s) return;

    // 帧间隔：用快照时间戳（CACurrentMediaTime 基准）算，和面板趋势图同一套时间
    double tick = s.timestamp;
    double dt = 1.0;
    if (_lastSnapshotTick > 0 && tick > _lastSnapshotTick) {
        dt = MIN(10.0, tick - _lastSnapshotTick);
    }
    _lastSnapshotTick = tick;

    // 冷却与事件时间戳用墙钟，用户看到的「12:03」才对得上
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

    if (_recordEnabled) {
        for (int i = 0; i < MGAlertRuleCount; i++) {
            MGAlertRule rule = (MGAlertRule)i;
            NSString *extra = nil;
            BOOL active = [self activeRule:rule snapshot:s extra:&extra];

            if (!active) { _holdSecs[rule] = 0; continue; }

            _holdSecs[rule] += dt;
            if (_holdSecs[rule] < kSpecs[rule].hold) continue;
            if (_lastFire[rule] > 0 && now - _lastFire[rule] < kSpecs[rule].cooldown) continue;

            _lastFire[rule] = now;
            _holdSecs[rule] = 0;

            MGAlertEvent *e = [[MGAlertEvent alloc] init];
            e.rule = rule;
            e.at = now;
            e.title = MGAlertRuleTitle(rule);
            e.detail = extra ?: @"";
            [self emit:e];
        }
    }

    _prevPublicIP = s.publicIP;
    _prevOnAC = s.power.onAC;
}

- (void)emitExternalRule:(MGAlertRule)rule detail:(NSString *)detail {
    if (!_recordEnabled) return;
    MGAlertEvent *e = [[MGAlertEvent alloc] init];
    e.rule = rule;
    e.at = [NSDate timeIntervalSinceReferenceDate];
    e.title = MGAlertRuleTitle(rule);
    e.detail = detail ?: @"";
    [self emit:e];
}

- (void)emit:(MGAlertEvent *)e {
    [_events addObject:e];

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSString *day = [df stringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:e.at]];
    _dailyCount[day] = @([_dailyCount[day] integerValue] + 1);

    while (_events.count > 200) [_events removeObjectAtIndex:0];
    [self persist];

    if (_notifyEnabled) [self postNotification:e];
    if (self.onEvent) self.onEvent(e);
}

#pragma mark - 系统通知

- (BOOL)canUseUserNotifications {
    // 裸二进制（--selftest）没有 bundle，碰 UNUserNotificationCenter 会抛异常
    NSString *bid = [NSBundle mainBundle].bundleIdentifier;
    NSString *exe = [[NSBundle mainBundle] executablePath] ?: @"";
    return bid.length > 0 && [exe containsString:@".app/"];
}

- (void)requestNotificationAuthorization {
    if (![self canUseUserNotifications]) return;
    if (_notificationAsked) return;
    _notificationAsked = YES;

    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert |
                                            UNAuthorizationOptionSound |
                                            UNAuthorizationOptionBadge)
                          completionHandler:^(BOOL granted, NSError *error) {
        NSLog(@"[MG] 通知授权：%@%@", granted ? @"已允许" : @"被拒绝",
              error ? [@" · " stringByAppendingString:error.localizedDescription] : @"");
    }];
}

- (void)sendTestNotification {
    if (!_notifyEnabled) self.notifyEnabled = YES;
    if (![self canUseUserNotifications]) {
        NSLog(@"[MG] 测试通知：当前不是 .app 进程，通知中心不可用");
        return;
    }
    MGAlertEvent *e = [[MGAlertEvent alloc] init];
    e.rule = MGAlertRuleCPU;
    e.at = [NSDate timeIntervalSinceReferenceDate];
    e.title = @"MonitorGent 通知测试";
    e.detail = @"能看到这条，说明告警通知链路正常";
    [self postNotification:e];
}

- (void)postNotification:(MGAlertEvent *)e {    if (![self canUseUserNotifications]) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = e.title;
    content.body = e.detail.length ? e.detail : @"";
    content.sound = [UNNotificationSound defaultSound];

    NSString *ident = [NSString stringWithFormat:@"mg-alert-%d-%.0f", (int)e.rule, e.at];
    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:ident
                                                                     content:content trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:req
                                                           withCompletionHandler:^(NSError *error) {
        if (error) NSLog(@"[MG] 通知投递失败：%@", error.localizedDescription);
    }];
}

#pragma mark - 查询

- (NSArray<MGAlertEvent *> *)recentEvents {
    return [[_events reverseObjectEnumerator] allObjects];
}

- (NSInteger)todayCount {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSString *today = [df stringFromDate:[NSDate date]];
    NSInteger n = 0;
    for (MGAlertEvent *e in _events) {
        NSString *day = [df stringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:e.at]];
        if ([day isEqualToString:today]) n++;
    }
    return n;
}

- (NSDictionary<NSString *, NSNumber *> *)dailyCountMap {
    return [_dailyCount copy] ?: @{};
}

- (NSInteger)countInLastDays:(NSInteger)days {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *today = [cal startOfDayForDate:[NSDate date]];
    NSInteger n = 0;
    for (NSInteger i = 0; i < days; i++) {
        NSDate *d = [cal dateByAddingUnit:NSCalendarUnitDay value:-i toDate:today options:0];
        NSString *key = [df stringFromDate:d ?: today];
        n += [_dailyCount[key] integerValue];
    }
    return n;
}

- (void)clearEvents {
    [_events removeAllObjects];
    [_dailyCount removeAllObjects];
    [self persist];
}

#pragma mark - 自检

static MGSnapshot *MGAlertFake(double cpuPct, NSTimeInterval ts) {
    MGSnapshot *s = [[MGSnapshot alloc] init];
    s.timestamp = ts;
    MGCPULoad c;
    memset(&c, 0, sizeof(c));
    c.total = cpuPct;
    c.user = cpuPct;
    s.cpu = c;

    MGTemps t;
    memset(&t, 0, sizeof(t));
    t.cpuP = 50;
    t.cpuE = 48;
    s.temps = t;

    MGTempStats st;
    memset(&st, 0, sizeof(st));
    st.group[0] = (MGTempStat){49, 50, 51, 8};
    st.group[1] = (MGTempStat){47, 48, 49, 4};
    s.tempStats = st;

    MGMemory mem;
    memset(&mem, 0, sizeof(mem));
    mem.pressure = 1;
    s.memory = mem;

    s.diskFree = 100ULL * 1073741824ULL;

    MGBattery bat;
    memset(&bat, 0, sizeof(bat));
    bat.percent = -1;
    bat.external = YES;
    s.battery = bat;

    MGPower pwr;
    memset(&pwr, 0, sizeof(pwr));
    pwr.onAC = YES;
    s.power = pwr;
    return s;
}

+ (BOOL)runSelfTest {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"mg-alerts-%d.json", getpid()]];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

    MGAlerts *a = [[MGAlerts alloc] initWithStatePath:tmp];
    a.recordEnabled = YES;
    a.notifyEnabled = NO;

    BOOL ok = YES;
    NSTimeInterval base = [NSDate timeIntervalSinceReferenceDate];
    // 25 帧持续 95% CPU：第 20 秒后应触发一次
    for (int i = 0; i < 25; i++) {
        [a evaluateSnapshot:MGAlertFake(0.95, base + i)];
    }
    NSInteger fired = (NSInteger)a.recentEvents.count;
    if (fired < 1) {
        printf("告警自检: ✗ 持续高 CPU 没有触发\n");
        ok = NO;
    }
    // 冷却期内继续高 CPU，不应再发
    for (int i = 25; i < 60; i++) {
        [a evaluateSnapshot:MGAlertFake(0.95, base + i)];
    }
    if ((NSInteger)a.recentEvents.count != fired) {
        printf("告警自检: ✗ 冷却期重复触发（%ld → %ld）\n",
               (long)fired, (long)a.recentEvents.count);
        ok = NO;
    }
    // 温度降下来、CPU 正常：不触发
    for (int i = 60; i < 70; i++) {
        [a evaluateSnapshot:MGAlertFake(0.10, base + i)];
    }
    if ((NSInteger)a.recentEvents.count != fired) {
        printf("告警自检: ✗ 低负载误报\n");
        ok = NO;
    }

    // 每日条数表：内存里要有今天这条，重启后从 json 也要读回来
    if ([a countInLastDays:7] <= 0 || a.dailyCountMap.count == 0) {
        printf("告警自检: ✗ 每日告警条数未记录\n");
        ok = NO;
    }

    // 重启后记录还在
    MGAlerts *a2 = [[MGAlerts alloc] initWithStatePath:tmp];
    if ((NSInteger)a2.recentEvents.count != fired) {
        printf("告警自检: ✗ 重启后记录丢失\n");
        ok = NO;
    }
    if ([a2 countInLastDays:7] <= 0) {
        printf("告警自检: ✗ 重启后每日告警条数丢失\n");
        ok = NO;
    }

    printf("告警自检: %s  触发 %ld 条（冷却内不重复）\n",
           ok ? "✓ 通过" : "✗ 失败", (long)fired);
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    return ok;
}

@end
