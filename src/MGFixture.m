//
//  MGFixture.m
//  MonitorGent
//
//  测试专用：确定性快照 + 确定性历史曲线，供 --render-fixture 生成金标 PNG。
//  任何数值改动都会改变金标，改动前先确认是不是有意的。
//

#import "MGFixture.h"
#import "MGTheme.h"

static MGProcessInfo *FixtureProc(int pid, NSString *name, uint64_t footprint,
                                  uint64_t resident, double cpu) {
    MGProcessInfo *p = [[MGProcessInfo alloc] init];
    p.pid = pid;
    p.name = name;
    p.footprint = footprint;
    p.residentBytes = resident;
    p.cpuPercent = cpu;
    p.icon = nil;
    return p;
}

static MGVolumeInfo *FixtureVolume(NSString *name, uint64_t total, uint64_t freeB) {
    MGVolumeInfo *v = [[MGVolumeInfo alloc] init];
    v.name = name;
    v.totalBytes = total;
    v.freeBytes = freeB;
    return v;
}

static MGTempReading *FixtureTemp(NSString *key, NSString *label, int group, double value) {
    MGTempReading *t = [[MGTempReading alloc] init];
    t.key = key;
    t.label = label;
    t.group = group;
    t.value = value;
    return t;
}

MGSnapshot *MGFixtureSnapshot(void) {
    MGSnapshot *s = [[MGSnapshot alloc] init];

    // ---- 功率（结构体成员不能直接赋值，先填局部再整体写回）----
    MGPower pwr;
    memset(&pwr, 0, sizeof(pwr));
    pwr.wallW = 45.2;
    pwr.systemLoadW = 41.8;
    pwr.batteryW = 3.4;
    pwr.cpuW = 18.6;
    pwr.gpuW = 2.1;
    pwr.aneW = 0.4;
    pwr.dramW = 3.2;
    pwr.socW = 24.3;
    pwr.adapterV = 20.0;
    pwr.adapterA = 2.26;
    pwr.onAC = YES;
    pwr.hasIOReport = YES;
    s.power = pwr;

    // ---- 温度 ----
    MGTemps tmp;
    memset(&tmp, 0, sizeof(tmp));
    tmp.cpuP = 62.4;
    tmp.cpuE = 58.1;
    tmp.gpu = 55.7;
    tmp.battery = 30.5;
    tmp.ssd = 41.2;
    tmp.memoryIO = 48.9;
    tmp.wifi = 39.6;
    s.temps = tmp;

    MGTempStats stats;
    memset(&stats, 0, sizeof(stats));
    MGTempStat g[7] = {
        {58.2, 61.0, 62.4, 8},
        {55.0, 57.2, 58.1, 4},
        {53.8, 55.1, 55.7, 3},
        {30.1, 30.3, 30.5, 1},
        {40.6, 40.9, 41.2, 1},
        {47.5, 48.2, 48.9, 2},
        {39.1, 39.4, 39.6, 1},
    };
    for (int i = 0; i < 7; i++) stats.group[i] = g[i];
    s.tempStats = stats;

    // ---- 内存 ----
    MGMemory mem;
    memset(&mem, 0, sizeof(mem));
    mem.total = 17179869184ULL;
    mem.used = 9448928051ULL;
    mem.available = 7730941133ULL;
    mem.app = 6442450944ULL;
    mem.wired = 2147483648ULL;
    mem.compressed = 858993459ULL;
    mem.cached = 3221225472ULL;
    mem.swapUsed = 0;
    mem.swapTotal = 0;
    mem.pressure = 1;
    mem.pressureRaw = 1;
    mem.freePct = 45;
    mem.pressurePct = 0.175;
    s.memory = mem;

    // ---- 分页 ----
    MGPaging pg;
    pg.pageInRate = 1210.5;
    pg.pageOutRate = 640.2;
    s.paging = pg;

    // ---- 电池 ----
    MGBattery bat;
    memset(&bat, 0, sizeof(bat));
    bat.percent = 74;
    bat.voltage = 12.68;
    bat.amperage = 0.27;
    bat.watts = 3.42;
    bat.chargeW = 3.4;
    bat.inputW = 45.2;
    bat.temperatureC = 30.5;
    bat.healthPercent = 100.0;
    bat.hardwarePercent = 72.5;
    bat.cycleCount = 18;
    bat.designCycleCount = 1000;
    bat.designCapacity = 4629;
    bat.nominalCapacity = 4827;
    bat.rawMaxCapacity = 4700;
    bat.currentCapacity = 3406;
    bat.charging = YES;
    bat.external = YES;
    bat.fullyCharged = NO;
    bat.minutesRemaining = -1;
    bat.minutesToFull = 62;
    s.battery = bat;
    s.hasBattery = YES;

    // ---- 磁盘 / 网络 ----
    MGDiskIO dk;
    dk.readBps = 12.3e6;
    dk.writeBps = 4.8e6;
    dk.readTotal = 1.2e11;
    dk.writeTotal = 3.4e11;
    s.disk = dk;

    MGNetIO nw;
    nw.downBps = 2.4e6;
    nw.upBps = 0.36e6;
    nw.downTotal = 1.8e11;
    nw.upTotal = 2.2e10;
    s.net = nw;

    // ---- CPU / GPU ----
    MGCPULoad cpu;
    cpu.total = 0.34;
    cpu.user = 0.24;
    cpu.system = 0.10;
    s.cpu = cpu;

    s.gpuUtil = 0.35;
    s.gpuCoreCount = 10;
    s.gpuMemUsed = 1.2e9;
    s.gpuMemAllocated = 2.4e9;
    s.displayHz = 120.0;

    s.cpuFreqPMHz = 3200;
    s.cpuFreqPMaxMHz = 4400;
    s.cpuFreqEMHz = 2100;
    s.cpuFreqEMaxMHz = 2600;

    // ---- 网络信息 ----
    s.publicIP = @"203.0.113.42";
    s.publicIPCountry = @"CN";
    s.localIP = @"192.168.1.23";
    s.wifiSSID = @"Fixture-5G";
    s.pingMs = 12.4;
    s.pingLoss = 0.0;

    // ---- 每核 ----
    NSMutableArray *usage = [NSMutableArray array];
    NSMutableArray *userA = [NSMutableArray array];
    NSMutableArray *sysA = [NSMutableArray array];
    for (int i = 0; i < 10; i++) {
        double u = 0.12 + 0.06 * ((i * 7) % 5);
        double sy = 0.04 + 0.02 * ((i * 3) % 4);
        [usage addObject:@(MIN(1.0, u + sy))];
        [userA addObject:@(u)];
        [sysA addObject:@(sy)];
    }
    s.coreUsage = usage;
    s.coreUser = userA;
    s.coreSystem = sysA;

    // ---- 进程（固定名单，便于目视与金标）----
    s.topProcesses = @[
        FixtureProc(311, @"FixtureApp", 1.9e9, 1.6e9, 12.4),
        FixtureProc(418, @"WindowServer", 1.2e9, 0.9e9, 8.1),
        FixtureProc(902, @"fixture-helper", 0.8e9, 0.7e9, 4.6),
        FixtureProc(137, @"mds_stores", 0.5e9, 0.4e9, 1.2),
        FixtureProc(256, @"fixture-daemon", 0.4e9, 0.3e9, 0.8),
        FixtureProc(77, @"coreaudiod", 0.3e9, 0.3e9, 0.4),
    ];
    s.topCPUProcesses = s.topProcesses;
    s.busiestProcess = s.topProcesses.firstObject;

    // ---- 挂载卷 ----
    s.volumes = @[
        FixtureVolume(@"Macintosh HD", 245107195904ULL, 66472083456ULL),
        FixtureVolume(@"SSD", 477000000000ULL, 34000000000ULL),
    ];

    // ---- 逐点温度（20 项）----
    NSMutableArray *readings = [NSMutableArray array];
    NSString *labels[7] = {@"CPU 性能核心", @"CPU 能效核心", @"GPU", @"电池", @"SSD", @"内存", @"无线"};
    double base[7] = {60.0, 56.5, 55.0, 30.3, 40.9, 48.2, 39.4};
    NSString *keys[7] = {@"Tp", @"Te", @"Tg", @"TB", @"TH", @"Tm", @"TW"};
    for (int i = 0; i < 20; i++) {
        int grp = i % 7;
        NSString *key = [NSString stringWithFormat:@"%@%02d", keys[grp], i];
        NSString *label = [NSString stringWithFormat:@"%@ %d", labels[grp], (i / 7) + 1];
        [readings addObject:FixtureTemp(key, label, grp, base[grp] + 0.1 * (i % 5))];
    }
    s.tempReadings = readings;

    // ---- 系统 ----
    s.osVersion = @"15.6.0";
    s.uptimeSeconds = 82641;
    s.load1 = 2.64;
    s.load5 = 2.18;
    s.load15 = 1.97;
    s.processCount = 486;
    s.kernelVersion = @"24.6.0";
    s.modelIdentifier = @"Mac16,12";
    s.diskFree = 66472083456ULL;
    s.diskTotal = 245107195904ULL;

    s.timestamp = 1700000000.0;
    s.chipName = @"Apple M4";

    s.batterySerial = @"FIXTURE0001";
    s.adapterWatts = 60;
    s.adapterMaxWatts = 60;
    s.adapterDesc = @"pd charger";
    s.lowPowerMode = NO;

    return s;
}

void MGFixtureHistories(NSArray<NSNumber *> *_Nullable *_Nonnull power,
                        NSArray<NSNumber *> *_Nullable *_Nonnull temp,
                        NSArray<NSNumber *> *_Nullable *_Nonnull mem,
                        NSArray<NSNumber *> *_Nullable *_Nonnull cpuUser,
                        NSArray<NSNumber *> *_Nullable *_Nonnull cpuSystem,
                        NSArray<NSNumber *> *_Nullable *_Nonnull netDown,
                        NSArray<NSNumber *> *_Nullable *_Nonnull netUp,
                        NSArray<NSNumber *> *_Nullable *_Nonnull diskRead,
                        NSArray<NSNumber *> *_Nullable *_Nonnull diskWrite) {
    NSMutableArray *pw = [NSMutableArray array];
    NSMutableArray *tp = [NSMutableArray array];
    NSMutableArray *mm = [NSMutableArray array];
    NSMutableArray *cu = [NSMutableArray array];
    NSMutableArray *cs = [NSMutableArray array];
    NSMutableArray *nd = [NSMutableArray array];
    NSMutableArray *nu = [NSMutableArray array];
    NSMutableArray *dr = [NSMutableArray array];
    NSMutableArray *dw = [NSMutableArray array];

    for (int i = 0; i < 60; i++) {
        [pw addObject:@(MAX(0.4, 45.2 + sin(i * 0.42) * 0.9 + sin(i * 0.13) * 1.6))];
        [tp addObject:@(62.4 - (60 - i) * 0.12 + sin(i * 0.3) * 1.4)];
        [mm addObject:@(0.55 - (60 - i) * 0.0009)];
        [cu addObject:@(0.18 + 0.12 * fabs(sin(i * 0.19)))];
        [cs addObject:@(0.05 + 0.06 * fabs(sin(i * 0.31 + 1.0)))];
        double burst = (i % 17 < 3) ? 2.4 : 1.0;
        [nd addObject:@(2.4e6 * burst * (0.55 + 0.45 * fabs(sin(i * 0.17))))];
        [nu addObject:@(0.36e6 * (0.4 + 0.6 * fabs(sin(i * 0.21 + 1.0))))];
        [dr addObject:@(12.3e6 * burst * (0.3 + 0.7 * fabs(sin(i * 0.13 + 2.0))))];
        [dw addObject:@(4.8e6 * (0.25 + 0.75 * fabs(sin(i * 0.19 + 0.4))))];
    }

    *power = pw;
    *temp = tp;
    *mem = mm;
    *cpuUser = cu;
    *cpuSystem = cs;
    *netDown = nd;
    *netUp = nu;
    *diskRead = dr;
    *diskWrite = dw;
}

NSDictionary<NSNumber *, NSArray<NSNumber *> *> *MGFixtureHistorySeries(MGHistoryRange range) {
    NSUInteger n = MGHistoryRangePoints(range);

    // 越长的范围起伏越大，看起来才像真的历史，而不是同一段曲线的缩放
    double amp = (range == MGHistoryRange1H) ? 1.0 : (range == MGHistoryRange24H ? 1.8 : 2.6);

    NSMutableDictionary<NSNumber *, NSMutableArray<NSNumber *> *> *all = [NSMutableDictionary dictionary];
    for (int m = 0; m < MGMetricCount; m++) {
        all[@(m)] = [NSMutableArray arrayWithCapacity:n];
    }

    for (NSUInteger i = 0; i < n; i++) {
        double t = (double)i;
        double s1 = sin(t * 0.21), s2 = sin(t * 0.57 + 1.2), s3 = sin(t * 0.17 + 0.4);
        double s4 = sin(t * 0.63), s5 = sin(t * 0.11 + 2.0), s6 = sin(t * 0.41);
        double burst = (i % 29 < 4) ? 2.6 : 1.0;

        double power = MAX(0.4, 42.0 + amp * (1.4 * s1 + 0.9 * s2));
        double cpuLoad = 26.0 + amp * (9.0 * sin(t * 0.23 + 0.8) + 4.0 * sin(t * 0.79));
        cpuLoad = MAX(2.0, MIN(96.0, cpuLoad));
        double cpuTemp = 58.0 + amp * (2.2 * s3 + 1.1 * s4);
        double battTemp = 34.0 + amp * 1.1 * sin(t * 0.13 + 1.0);
        double memUsed = 52.0 + amp * (0.8 * s5 + 0.4 * s6);
        double memPressure = MAX(1.0, 1.4 + amp * 0.6 * sin(t * 0.09 + 2.4));
        double netDown = 2.4e6 * burst * (0.5 + 0.5 * fabs(sin(t * 0.19 + 0.7)));
        double netUp = 5.6e4 * (0.4 + 0.6 * fabs(sin(t * 0.31 + 2.1)));
        double diskRead = 1.1e6 * burst * (0.3 + 0.7 * fabs(sin(t * 0.27 + 1.6)));
        double diskWrite = 3.4e5 * (0.25 + 0.75 * fabs(sin(t * 0.35 + 0.5)));
        double battery = MAX(18.0, 74.0 - t * 0.08 + amp * 0.7 * sin(t * 0.07));
        double health = 97.0 + amp * 0.2 * sin(t * 0.05);
        double gpu = MAX(1.0, 18.0 + amp * (7.0 * sin(t * 0.15 + 2.6) + 3.0 * sin(t * 0.6)));

        [all[@(MGMetricPower)]          addObject:@(power)];
        [all[@(MGMetricCPULoad)]        addObject:@(cpuLoad)];
        [all[@(MGMetricCPUTemp)]        addObject:@(cpuTemp)];
        [all[@(MGMetricBatteryTemp)]    addObject:@(battTemp)];
        [all[@(MGMetricMemoryUsed)]     addObject:@(memUsed)];
        [all[@(MGMetricMemoryPressure)] addObject:@(memPressure)];
        [all[@(MGMetricNetDown)]        addObject:@(netDown)];
        [all[@(MGMetricNetUp)]          addObject:@(netUp)];
        [all[@(MGMetricDiskRead)]       addObject:@(diskRead)];
        [all[@(MGMetricDiskWrite)]      addObject:@(diskWrite)];
        [all[@(MGMetricBattery)]        addObject:@(battery)];
        [all[@(MGMetricBatteryHealth)]  addObject:@(health)];
        [all[@(MGMetricGPU)]            addObject:@(gpu)];
    }

    // 留一段空洞：核对断线而不是被拉平（整机功率 + CPU 温度各一段）
    NSUInteger gapStart = n / 3, gapLen = MAX((NSUInteger)4, n / 20);
    for (NSUInteger i = gapStart; i < MIN(n - 2, gapStart + gapLen); i++) {
        all[@(MGMetricPower)][i] = @(NAN);
        all[@(MGMetricCPUTemp)][i] = @(NAN);
    }

    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *out = [NSMutableDictionary dictionary];
    for (int m = 0; m < MGMetricCount; m++) out[@(m)] = [all[@(m)] copy];
    return out;
}

NSDictionary<NSString *, NSNumber *> *MGFixtureTodaySummary(void) {
    return @{
        @"tempMax":        @(96.4),
        @"powerMax":       @(48.7),
        @"powerMin":       @(4.2),
        @"powerAvg":       @(38.1),
        @"batteryFirst":   @(86.0),
        @"batteryLast":    @(72.0),
        @"sampleWindows":  @(1043),
        // 昨日同时段：温度与功率都更低一档，展示「这一刻比昨天更烫/更费」的红色结论
        @"prevTempMax":    @(90.1),
        @"prevPowerAvg":   @(34.8),
        @"prevCoverage":   @(0.86),
        @"prevTempCount":  @(980),
        @"prevPowerCount": @(980),
    };
}

NSDictionary<NSString *, NSNumber *> *MGFixtureAlertDays(void) {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *today = [cal startOfDayForDate:MGNowDate()];

    // 固定在「今天 -2 / -4 / -6」三天各 1 条，保证金标里的「本周 N 条」不随日期变
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    NSArray<NSNumber *> *offsets = @[@0, @0, @0, @1, @0, @1, @0];
    for (int i = 0; i < 7; i++) {
        if (offsets[i].doubleValue <= 0) continue;
        NSDate *d = [cal dateByAddingUnit:NSCalendarUnitDay value:(i - 6) toDate:today options:0];
        out[[df stringFromDate:d ?: today]] = offsets[i];
    }
    return out;
}

NSDictionary<NSString *, NSNumber *> *MGFixtureThrottleDays(void) {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *today = [cal startOfDayForDate:MGNowDate()];

    // 与 MGFixtureDailyBoard 的高温日对应：第 4 天 88°C、第 6 天 93°C 各有降频
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    NSArray<NSNumber *> *secs = @[@0, @0, @0, @360, @0, @1260, @0];
    for (int i = 0; i < 7; i++) {
        double v = secs[i].doubleValue;
        if (v <= 0) continue;
        NSDate *d = [cal dateByAddingUnit:NSCalendarUnitDay value:(i - 6) toDate:today options:0];
        out[[df stringFromDate:d ?: today]] = @(v);
    }
    return out;
}

NSDictionary<NSString *, id> *MGFixtureDailyBoard(void) {
    NSMutableArray<NSNumber *> *temps = [NSMutableArray arrayWithCapacity:7];
    double t[] = {68, 72, 81, 88, 76, 93, 84};
    for (int i = 0; i < 7; i++) [temps addObject:@(t[i])];

    // 30 天健康度：与快照的 100% 对齐，缓降到 98.4，带一点噪声
    NSMutableArray<NSNumber *> *health = [NSMutableArray arrayWithCapacity:30];
    for (int i = 0; i < 30; i++) {
        [health addObject:@(100.0 - i * 0.055 + 0.18 * sin(i * 1.7))];
    }

    // 峰值时刻：跟 93°C 那根柱子（昨天）对齐，取昨天 14:30
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *yday = [cal dateByAddingUnit:NSCalendarUnitDay value:-1 toDate:MGNowDate() options:0];
    NSDate *midnight = [cal startOfDayForDate:yday ?: MGNowDate()];
    NSDate *peakDay = [cal dateByAddingUnit:NSCalendarUnitHour value:14 toDate:midnight options:0];
    NSDate *peakAt = [cal dateByAddingUnit:NSCalendarUnitMinute value:30 toDate:peakDay ?: midnight options:0];

    return @{
        @"tempMax": temps,
        @"health": health,
        @"cycle": @(128),
        @"rawMax": @(5240),
        @"tempPeakTs": @([(peakAt ?: midnight) timeIntervalSince1970]),
        @"tempPeakValue": @(93),
    };
}

NSString *MGFixtureStorageText(void) {
    return @"库 1.2 MB · 样本 1.0 万行 · 保留 14 天";
}

NSDictionary<NSNumber *, NSArray<NSNumber *> *> *MGFixturePreviousSeries(void) {
    const NSUInteger n = (NSUInteger)MGHistoryRangePoints(MGHistoryRange7D);

    NSMutableDictionary<NSNumber *, NSMutableArray<NSNumber *> *> *all = [NSMutableDictionary dictionary];
    for (int m = 0; m < MGMetricCount; m++) all[@(m)] = [NSMutableArray arrayWithCapacity:n];

    // 上周：整体低一点、起伏更平，方便看出「本周 vs 上周」的方向差别
    for (NSUInteger i = 0; i < n; i++) {
        double t = (double)i;
        // 低频起伏：虚线是「上周的整体走势」，不该画成高频噪声
        double base = 1.0 + 0.55 * sin(t * 0.022 + 1.1) + 0.26 * sin(t * 0.061 + 0.4);
        [all[@(MGMetricPower)]          addObject:@(MAX(0.4, 36.0 * base))];
        [all[@(MGMetricCPULoad)]        addObject:@(MAX(2.0, MIN(96.0, 22.0 * base)))];
        [all[@(MGMetricCPUTemp)]        addObject:@(54.0 + 4.0 * base)];
        [all[@(MGMetricBatteryTemp)]    addObject:@(32.0 + 2.0 * base)];
        [all[@(MGMetricMemoryUsed)]     addObject:@(49.0 + 3.0 * base)];
        [all[@(MGMetricMemoryPressure)] addObject:@(MAX(1.0, 1.3 * base))];
        [all[@(MGMetricNetDown)]        addObject:@(1.6e6 * base)];
        [all[@(MGMetricNetUp)]          addObject:@(4.4e4 * base)];
        [all[@(MGMetricDiskRead)]       addObject:@(7.0e5 * base)];
        [all[@(MGMetricDiskWrite)]      addObject:@(2.4e5 * base)];
        [all[@(MGMetricBattery)]        addObject:@(MAX(18.0, 72.0 - t * 0.05))];
        [all[@(MGMetricBatteryHealth)]  addObject:@(98.0 + 0.3 * sin(t * 0.05))];
        [all[@(MGMetricGPU)]            addObject:@(MAX(1.0, 13.0 * base))];
    }

    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *out = [NSMutableDictionary dictionary];
    for (int m = 0; m < MGMetricCount; m++) out[@(m)] = [all[@(m)] copy];
    return out;
}

MGThrottleState *MGFixtureThrottle(void) {
    MGThrottleState *t = [[MGThrottleState alloc] init];
    t.throttled = YES;
    t.secondsToday = 1320;      // 22 分钟
    t.peakTempToday = 96.4;
    t.currentTemp = 92.1;
    t.freqRatio = 0.71;
    t.currentRun = 184;
    t.reason = @"92°C · P 核 3.12 / 4.40 GHz";
    return t;
}

NSArray<MGAlertEvent *> *MGFixtureAlerts(void) {
    NSTimeInterval base = 800000000.0;   // 固定基准，避免金标随运行时间变化

    MGAlertEvent *a = [[MGAlertEvent alloc] init];
    a.rule = MGAlertRuleTemp;
    a.at = base + 3 * 3600 + 12 * 60;
    a.title = @"温度过高";
    a.detail = @"CPU 温度 96.4 °C";

    MGAlertEvent *b = [[MGAlertEvent alloc] init];
    b.rule = MGAlertRuleAdapter;
    b.at = base + 5 * 3600 + 41 * 60;
    b.title = @"适配器功率不足";
    b.detail = @"输入 28.4 W < 负载 41.8 W";

    MGAlertEvent *c = [[MGAlertEvent alloc] init];
    c.rule = MGAlertRuleMemory;
    c.at = base + 7 * 3600 + 5 * 60;
    c.title = @"内存压力危急";
    c.detail = @"内存压力：危急 · 已用 88%";

    return @[c, b, a];   // 新→旧
}
