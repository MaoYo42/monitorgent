//
//  MGPanelView+History.m
//  MonitorGent
//
//  「历史」页：范围 chips、今日小结、降频判断、六张可切换的回看曲线、最近告警、库页脚。
//  数据不由本页采集——宿主（MGAppDelegate）负责从 MGHistory 预取后回灌，
//  这样面板只做展示，离屏渲染时也能用 fixture 数据出图。
//

#import "MGPanelViewInternal.h"
#import "MGRegistry.h"

@implementation MGPanelView (History)
/// 曲线第 idx 个点对应的时刻文本。有时刻数组就用真的（预取时按桶对齐算好的），
/// 没有（离屏 fixture / 还没预取）就按档位与点数推算，读数不会是空的。
- (NSString *)historyTimestampTextAtIndex:(NSUInteger)idx count:(NSUInteger)count {
    double t = NAN;
    NSArray<NSNumber *> *stamps = self.historyTimestamps;
    if (idx < stamps.count) t = stamps[idx].doubleValue;
    if (!MGHas(t) && count > 0) {
        // 没拿到宿主回灌的时间轴（离屏 fixture / 还没预取）：按同一条规则自己推
        NSTimeInterval bucket = MGHistoryRangeBucket(_historyRange);
        if (bucket <= 0) bucket = 60;
        time_t from = time(NULL) - (time_t)MGHistoryRangeDuration(_historyRange);
        NSArray<NSNumber *> *derived = MGHistoryTimestampArray(from, bucket, (NSInteger)count);
        if (idx < derived.count) t = derived[idx].doubleValue;
    }
    if (!MGHas(t)) return @"—";

    static NSDateFormatter *shortFmt, *weekFmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shortFmt = [[NSDateFormatter alloc] init];
        shortFmt.dateFormat = @"HH:mm";
        weekFmt = [[NSDateFormatter alloc] init];
        weekFmt.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        weekFmt.dateFormat = @"EEE HH:mm";
    });
    NSDate *d = [NSDate dateWithTimeIntervalSince1970:t];
    return [(_historyRange == MGHistoryRange7D ? weekFmt : shortFmt) stringFromDate:d];
}


/// 六个槽位各自能在哪几个指标之间轮换。
/// 13 个指标全部覆盖：2+2+2+2+2+3 = 13，库里存的东西一条都不浪费。
static const MGMetric kMGSlots[6][3] = {
    {MGMetricPower,      MGMetricCPULoad,        MGMetricCount},
    {MGMetricCPUTemp,    MGMetricBatteryTemp,    MGMetricCount},
    {MGMetricMemoryUsed, MGMetricMemoryPressure, MGMetricCount},
    {MGMetricNetDown,    MGMetricNetUp,          MGMetricCount},
    {MGMetricDiskRead,   MGMetricDiskWrite,      MGMetricCount},
    {MGMetricGPU,        MGMetricBattery,        MGMetricBatteryHealth},
};

/// 槽位里能轮换的指标个数
static int MGSlotLength(int slot) {
    int n = 0;
    while (n < 3 && kMGSlots[slot][n] != MGMetricCount) n++;
    return n;
}

MGMetric MGHistorySlotMetric(int slot, int idx) {
    if (slot < 0 || slot > 5 || idx < 0 || idx > 2) return MGMetricCount;
    return kMGSlots[slot][idx];
}

/// 序列均值（跳过 NaN），顺带返回有效点数
static double MGSeriesMean(NSArray<NSNumber *> *arr, NSUInteger *valid) {
    double sum = 0;
    NSUInteger n = 0;
    for (NSNumber *num in arr) {
        double v = num.doubleValue;
        if (isnan(v)) continue;
        sum += v;
        n++;
    }
    if (valid) *valid = n;
    return n ? sum / (double)n : NAN;
}

/// 这个指标「变高」是好事还是坏事——只用来给对比数字定色，不参与任何判定
static NSInteger MGHistoryMetricLowerIsBetter(MGMetric m) {
    switch (m) {
        case MGMetricPower:
        case MGMetricCPULoad:
        case MGMetricCPUTemp:
        case MGMetricBatteryTemp:
        case MGMetricMemoryUsed:
        case MGMetricMemoryPressure:
            return 1;    // 越低越省
        case MGMetricBatteryHealth:
            return -1;   // 越高越好
        default:
            return 0;    // 中性：网速、磁盘读写、GPU 占用、电量
    }
}

static NSColor *MGHistoryMetricColor(MGMetric m) {
    switch (m) {
        case MGMetricPower:
        case MGMetricCPULoad:        return MGAccentPower();
        case MGMetricCPUTemp:
        case MGMetricBatteryTemp:    return MGAccentWarm();
        case MGMetricMemoryUsed:
        case MGMetricMemoryPressure: return MGAccentMem();
        case MGMetricNetDown:
        case MGMetricNetUp:          return MGAccentViolet();
        case MGMetricDiskRead:
        case MGMetricDiskWrite:      return MGAccentBatt();
        case MGMetricGPU:
        case MGMetricBattery:
        case MGMetricBatteryHealth:  return MGAccentSystem();
        default:                     return MGAccentPower();
    }
}

/// 告警时间：今天只给 HH:mm，跨天补上 MM-dd，否则「昨天 21:18」会被看成今天
static NSString *MGAlertTimeText(NSTimeInterval at) {
    static NSDateFormatter *hm, *md, *key;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        hm = [[NSDateFormatter alloc] init];  hm.dateFormat = @"HH:mm";
        md = [[NSDateFormatter alloc] init];  md.dateFormat = @"MM-dd HH:mm";
        key = [[NSDateFormatter alloc] init]; key.dateFormat = @"yyyy-MM-dd";
    });
    NSDate *d = [NSDate dateWithTimeIntervalSinceReferenceDate:at];
    NSString *todayKey = [key stringFromDate:MGNowDate()];
    return [[key stringFromDate:d] isEqualToString:todayKey]
        ? [hm stringFromDate:d] : [md stringFromDate:d];
}

/// 只在 7 天档有意义；切到别的档位时开关自动失效（但保留用户的选择，切回来还在）
- (BOOL)historyCompareEnabled {
    return _compareOn && _historyRange == MGHistoryRange7D;
}

- (CGFloat)layoutHistoryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    // 六个槽位首次进场各自取链上的默认指标（之后由点击轮换）
    if (!_slotReady) {
        _slotReady = YES;
        for (int i = 0; i < 6; i++) _slotMetric[i] = kMGSlots[i][0];
    }

    // ---------- 范围 chips ----------
    {
        const CGFloat chipH = 24;
        const CGFloat chipGap = 6;
        CGFloat segW = (innerW - chipGap * 2) / 3.0;

        for (int i = 0; i < MGHistoryRangeCount; i++) {
            _rangeRects[i] = NSMakeRect(x0 + kMGCardPad + (segW + chipGap) * i, y, segW, chipH);
        }
        if (draw) {
            for (int i = 0; i < MGHistoryRangeCount; i++) {
                NSRect r = NSInsetRect(_rangeRects[i], 0, 1);
                BOOL sel = (_historyRange == (MGHistoryRange)i);
                NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
                if (sel) {
                    NSShadow *sh = [[NSShadow alloc] init];
                    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.22];
                    sh.shadowBlurRadius = 3;
                    sh.shadowOffset = NSMakeSize(0, 1);
                    [NSGraphicsContext saveGraphicsState];
                    [sh set];
                    [MGAccentSystemTint() setFill];
                    [p fill];
                    [NSGraphicsContext restoreGraphicsState];
                } else {
                    [MGTrackFill() setFill];
                    [p fill];
                }
                MGDrawText(MGHistoryRangeTitle((MGHistoryRange)i),
                           NSMakeRect(r.origin.x, r.origin.y + 4, r.size.width, 14), 10.5,
                           sel ? [NSColor labelColor] : secondary,
                           sel ? NSFontWeightSemibold : NSFontWeightMedium,
                           NSTextAlignmentCenter, NO);
            }
        }
        y += chipH + kMGGap;
    }

    // ---------- 对比上周（只有 7 天档才有） ----------
    if (_historyRange == MGHistoryRange7D) {
        const CGFloat rowH = 22;
        const CGFloat pillW = 40, pillH = 18;

        if (draw) {
            MGDrawText(@"对比上周（同指标虚线）", NSMakeRect(x0 + kMGCardPad, y + 4, innerW - pillW - 12, 14),
                       9, tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }

        NSRect pill = NSMakeRect(x0 + cw - kMGCardPad - pillW, y + 2, pillW, pillH);
        _compareRect = NSInsetRect(pill, -4, -2);   // 点击热区比视觉稍大
        if (draw) {
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:pill
                                                              xRadius:pillH / 2.0
                                                              yRadius:pillH / 2.0];
            [_compareOn ? MGAccentSystemTint() : MGTrackFill() setFill];
            [p fill];
            CGFloat knobD = pillH - 4;
            CGFloat knobX = _compareOn ? NSMaxX(pill) - knobD - 2 : NSMinX(pill) + 2;
            NSRect knob = NSMakeRect(knobX, y + 4, knobD, knobD);
            [( _compareOn ? [NSColor whiteColor]
                          : [NSColor colorWithWhite:0.62 alpha:1.0]) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:knob] fill];
        }
        y += rowH + kMGGap;
    } else {
        _compareRect = NSZeroRect;
    }

    // ---------- 今日小结 ----------
    {
        const CGFloat headH = 15, statH = 30, cmpH = 14;
        CGFloat cardH = kMGCardPad + headH + statH + cmpH + kMGCardPad;
        CGFloat cardTop = y;

        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        CGFloat cy = cardTop + kMGCardPad;

        NSDictionary<NSString *, NSNumber *> *sum = self.historyTodaySummary ?: @{};
        double tempMax = sum[@"tempMax"] ? sum[@"tempMax"].doubleValue : NAN;
        double powerMax = sum[@"powerMax"] ? sum[@"powerMax"].doubleValue : NAN;
        double powerAvg = sum[@"powerAvg"] ? sum[@"powerAvg"].doubleValue : NAN;
        double battFirst = sum[@"batteryFirst"] ? sum[@"batteryFirst"].doubleValue : NAN;
        double battLast = sum[@"batteryLast"] ? sum[@"batteryLast"].doubleValue : NAN;
        NSInteger windows = sum[@"sampleWindows"] ? sum[@"sampleWindows"].integerValue : 0;

        if (draw) {
            MGDrawText(@"今日小结", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(windows > 0 ? [NSString stringWithFormat:@"自 00:00 · %ld 个样本",
                                      (long)windows] : @"自 00:00 · 还没有样本",
                       NSMakeRect(x0 + cw - kMGCardPad - 160, cy, 160, 14), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += headH;

        if (draw) {
            CGFloat colW = innerW / 4.0;
            NSString *peakTemp  = MGHas(tempMax)  ? [NSString stringWithFormat:@"%.1f °C", tempMax]  : @"—";
            NSString *peakPower = MGHas(powerMax) ? [NSString stringWithFormat:@"%.1f W", powerMax] : @"—";
            NSString *avgPower  = MGHas(powerAvg) ? [NSString stringWithFormat:@"%.1f W", powerAvg] : @"—";
            NSString *battDelta = @"—";
            if (MGHas(battFirst) && MGHas(battLast)) {
                double d = battLast - battFirst;
                battDelta = (fabs(d) < 0.5) ? @"±0%"
                          : [NSString stringWithFormat:@"%@%.0f%%", d > 0 ? @"+" : @"", d];
            }

            NSArray *stats = @[
                @[@"最高温",   peakTemp,  MGHas(tempMax) ? MGAccentWarm() : tertiary],
                @[@"最高功率", peakPower, secondary],
                @[@"平均功率", avgPower,  secondary],
                @[@"电量变化", battDelta, secondary],
            ];
            for (int i = 0; i < (int)stats.count; i++) {
                NSArray *item = stats[i];
                CGFloat sx = x0 + kMGCardPad + colW * i;
                MGDrawText(item[1], NSMakeRect(sx, cy, colW - 6, 18), 14, item[2],
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);
                MGDrawText(item[0], NSMakeRect(sx, cy + 17, colW - 6, 12), 9, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }

            // ---- 与昨日同时段同比：一句话给结论，曲线/柱子看形状，这里看方向 ----
            // 只比「00:00 → 此刻」这一段钟点，昨天也取同一段，避免拿半天对整天。
            double prevTemp = sum[@"prevTempMax"] ? sum[@"prevTempMax"].doubleValue : NAN;
            double prevPower = sum[@"prevPowerAvg"] ? sum[@"prevPowerAvg"].doubleValue : NAN;
            double cover = sum[@"prevCoverage"] ? sum[@"prevCoverage"].doubleValue : 0.0;
            CGFloat lnY = cardTop + kMGCardPad + headH + statH + 1;
            BOOL usable = cover >= 0.6 && MGHas(prevTemp) && MGHas(prevPower) && prevPower > 0;

            if (!usable) {
                MGDrawText(@"昨日同时段数据不足，暂不比较",
                           NSMakeRect(x0 + kMGCardPad, lnY, innerW, 12), 8.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            } else {
                CGFloat cx2 = x0 + kMGCardPad;
                NSString *lead = @"较昨日同时段";
                MGDrawText(lead, NSMakeRect(cx2, lnY, MGTextWidth(lead, 8.5, NSFontWeightRegular, NO) + 2, 12),
                           8.5, tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                cx2 += MGTextWidth(lead, 8.5, NSFontWeightRegular, NO) + 8;

                NSString *dot = @"·";
                CGFloat dotW = MGTextWidth(dot, 8.5, NSFontWeightRegular, NO);

                // 温度：最高温之差，用绝对度数（温度说百分比没意义）
                if (MGHas(tempMax)) {
                    double d = tempMax - prevTemp;
                    NSString *t;
                    NSColor *tc = tertiary;
                    if (fabs(d) < 0.5) {
                        t = @"温度 持平";
                    } else {
                        t = [NSString stringWithFormat:@"温度 %@%.1f°C", d > 0 ? @"+" : @"−", fabs(d)];
                        tc = d > 0 ? MGAccentDanger() : MGAccentBatt();
                    }
                    CGFloat w2 = MGTextWidth(t, 8.5, NSFontWeightMedium, NO) + 2;
                    MGDrawText(t, NSMakeRect(cx2, lnY, w2, 12), 8.5, tc,
                               NSFontWeightMedium, NSTextAlignmentLeft, NO);
                    cx2 += w2;

                    if (MGHas(powerAvg)) {
                        MGDrawText(dot, NSMakeRect(cx2 + 2, lnY, dotW + 2, 12), 8.5, tertiary,
                                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
                        cx2 += dotW + 8;
                    }
                }

                // 功率：平均功率之百分比差（功率有单位和量级，百分比更好读）
                if (MGHas(powerAvg)) {
                    double pct = (powerAvg - prevPower) / prevPower * 100.0;
                    NSString *t;
                    NSColor *tc = tertiary;
                    if (fabs(pct) < 1.0) {
                        t = @"功率 持平";
                    } else {
                        t = [NSString stringWithFormat:@"功率 %@%.1f%%", pct > 0 ? @"+" : @"−", fabs(pct)];
                        tc = pct > 0 ? MGAccentDanger() : MGAccentBatt();
                    }
                    MGDrawText(t, NSMakeRect(cx2, lnY, innerW - (cx2 - x0 - kMGCardPad), 12), 8.5, tc,
                               NSFontWeightMedium, NSTextAlignmentLeft, NO);
                }
            }
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 后台异常 ----------
    {
        NSDictionary<NSString *, id> *pw = self.procWatchSummary ?: @{};
        BOOL hit = [pw[@"count"] integerValue] == 1;
        const CGFloat headH = 15, lineH = 15, subH = 12;
        CGFloat cardH = kMGCardPad + headH + lineH + subH + kMGCardPad;
        CGFloat cardTop = y;

        if (draw) {
            MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
            CGFloat cy = cardTop + kMGCardPad;

            MGDrawText(@"后台异常", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);

            // 右侧：今日次数 / 分数
            NSString *right = nil;
            NSColor *rc = tertiary;
            if (hit) {
                right = [NSString stringWithFormat:@"异常分 %.0f", [pw[@"score"] doubleValue]];
                rc = [pw[@"score"] doubleValue] >= 70 ? MGAccentDanger() : MGAccentWarm();
            } else {
                right = [NSString stringWithFormat:@"今日 %ld 次",
                         (long)[pw[@"today"] integerValue]];
            }
            MGDrawText(right, NSMakeRect(x0 + cw - kMGCardPad - 160, cy, 160, 14), 9, rc,
                       NSFontWeightMedium, NSTextAlignmentRight, NO);

            cy += headH;

            if (hit) {
                NSString *nm = pw[@"name"] ?: @"—";
                double ratio = [pw[@"ratio"] doubleValue];
                double mins = [pw[@"mins"] doubleValue];
                NSString *l1 = ratio >= 1.0
                    ? [NSString stringWithFormat:@"%@ · 能耗 %.1f× 自身基线 · 已持续 %.0f 分钟",
                       nm, ratio, MAX(0.0, mins)]
                    : [NSString stringWithFormat:@"%@ · 已持续 %.0f 分钟", nm, MAX(0.0, mins)];
                NSColor *l1c = [pw[@"score"] doubleValue] >= 70 ? MGAccentDanger() : secondary;
                MGDrawText(l1, NSMakeRect(x0 + kMGCardPad, cy, innerW, 14), 9.5, l1c,
                           NSFontWeightMedium, NSTextAlignmentLeft, NO);
                cy += lineH;

                NSString *why = pw[@"reason"] ?: @"";
                MGDrawText(why, NSMakeRect(x0 + kMGCardPad, cy, innerW, 12), 8.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            } else {
                MGDrawText(@"后台没有可疑进程：没有谁在你看不见的地方持续烧电",
                           NSMakeRect(x0 + kMGCardPad, cy, innerW, 14), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                cy += lineH;
                MGDrawText(@"判据：能耗超自身基线 × 持续时长 × 是否在前台 × 整机升温",
                           NSMakeRect(x0 + kMGCardPad, cy, innerW, 12), 8.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 降频判断 ----------
    {
        NSString *key = @"hist.throttle";
        const CGFloat headH = 17, statH = 30, barH = 5;
        CGFloat cardH = kMGCardPad + headH + statH + 8 + barH + 6 + 13 + kMGCardPad;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        MGThrottleState *th = self.throttleState;
        BOOL throttled = th.throttled;

        if (draw) {
            MGDrawText(@"降频判断", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);

            NSString *status = throttled ? @"正在降频" : @"正常";
            NSColor *statusColor = throttled ? MGAccentDanger()
                                             : (th ? MGAccentBatt() : tertiary);
            CGFloat sw = MGTextWidth(status, 9.5, NSFontWeightSemibold, NO) + 16;
            NSRect pill = NSMakeRect(x0 + cw - kMGCardPad - sw, cy - 2, sw, 17);
            [[statusColor colorWithAlphaComponent:0.16] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:8 yRadius:8] fill];
            MGDrawText(status, NSMakeRect(pill.origin.x, pill.origin.y + 2, pill.size.width, 13),
                       9.5, statusColor, NSFontWeightSemibold, NSTextAlignmentCenter, NO);
        }
        cy += headH;

        if (draw) {
            CGFloat colW = innerW / 3.0;

            NSString *todayText = th ? [NSString stringWithFormat:@"%.0f 分钟",
                                        th.secondsToday / 60.0] : @"—";
            NSString *peakText = (th && MGHas(th.peakTempToday))
                ? [NSString stringWithFormat:@"%.1f °C", th.peakTempToday] : @"—";
            NSString *ratioText = @"—";
            if (th && MGHas(th.freqRatio)) {
                ratioText = [NSString stringWithFormat:@"%.0f%%", th.freqRatio * 100];
            }

            NSArray *stats = @[
                @[@"今日累计", todayText, throttled ? MGAccentDanger() : [NSColor labelColor]],
                @[@"今日峰值", peakText, secondary],
                @[@"P 核频率", ratioText, secondary],
            ];
            for (int i = 0; i < 3; i++) {
                NSArray *item = stats[i];
                CGFloat sx = x0 + kMGCardPad + colW * i;
                MGDrawText(item[1], NSMakeRect(sx, cy, colW - 8, 18), 15, item[2],
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);
                MGDrawText(item[0], NSMakeRect(sx, cy + 17, colW - 8, 12), 9, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        }
        cy += statH + 8;

        if (draw) {
            double frac = (th && MGHas(th.freqRatio)) ? th.freqRatio : 0;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy, innerW, barH), frac,
                      throttled ? MGAccentDanger() : MGAccentBatt());
        }
        cy += barH + 6;

        if (draw) {
            NSString *note = nil;
            if (throttled && th.reason.length) {
                note = [NSString stringWithFormat:@"%@ · 本次已持续 %.0f 秒",
                        th.reason, th.currentRun];
            } else if (th) {
                note = @"负载 > 45% 且 P 核降频、温度 ≥ 88°C 时判定";
            } else {
                note = @"等待采样…";
            }
            MGDrawText(note, NSMakeRect(x0 + kMGCardPad, cy, innerW, 13), 9,
                       throttled ? MGAccentDanger() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 六张回看曲线（2×3，点卡片轮换指标） ----------
    {
        const CGFloat cardW = (cw - kMGGap) / 2.0;
        const CGFloat headH = 15, valueH = 14, chartH = 28;
        CGFloat cardH = kMGCardPad + headH + valueH + 4 + chartH + kMGCardPad;

        for (int i = 0; i < 6; i++) {
            MGMetric m = _slotMetric[i];
            int col = i % 2, row = i / 2;
            CGFloat cardX = x0 + (cardW + kMGGap) * col;
            CGFloat cardTop = y + (cardH + kMGGap) * row;
            CGFloat cardInnerW = cardW - kMGCardPad * 2;

            NSString *key = [NSString stringWithFormat:@"hist.chart.%d", i];
            NSRect rect = NSMakeRect(cardX, cardTop, cardW, cardH);
            _metricRects[i] = rect;
            // 曲线矩形：只量高度那一遍也要记下来，hover 命中与离屏核对都靠它
            _curveRects[i] = NSMakeRect(cardX + kMGCardPad,
                                        cardTop + kMGCardPad + headH + valueH + 4,
                                        cardInnerW, chartH);

            if (draw) MGDrawCard(rect);
            [self registerCard:key rect:rect tint:MGHistoryMetricColor(m)];

            if (!draw) continue;

            CGFloat cy = cardTop + kMGCardPad;
            NSColor *tint = MGHistoryMetricColor(m);
            BOOL hovered = [self isCardHovered:key];
            BOOL rotatable = MGSlotLength(i) > 1;

            // 标题行：左标题，右侧平时给区间极值；停在卡片上换「⇄ 切换」；
            // 停在曲线上则换成这个点的「时刻 · 数值」——鼠标指着哪就报哪个数。
            CGFloat titleW = MGTextWidth(MGMetricTitle(m), 9.5, NSFontWeightMedium, NO) + 4;
            MGDrawText(MGMetricTitle(m), NSMakeRect(cardX + kMGCardPad, cy, titleW, 13), 9.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);

            NSArray<NSNumber *> *series = self.historySeries[@(m)];

            // 读数要画在标题行右侧，所以先拿到曲线矩形判断鼠标在不在图上
            NSRect chartRect = _curveRects[i];

            NSUInteger probeIdx = 0;
            double probeValue = NAN;
            NSString *probeText = nil;
            if (_hasMouse && series.count >= 2 && NSPointInRect(_mousePoint, chartRect)) {
                CGFloat frac = (_mousePoint.x - NSMinX(chartRect)) / MAX(1.0, chartRect.size.width);
                NSInteger idx = (NSInteger)lround(frac * (double)(series.count - 1));
                if (idx < 0) idx = 0;
                if (idx >= (NSInteger)series.count) idx = (NSInteger)series.count - 1;
                // 刚好落在空桶上时，左右各看两个点，别让「明明指在线上」却报无样本
                for (NSInteger d = 0; d <= 2 && isnan(probeValue); d++) {
                    for (int sgn = -1; sgn <= 1; sgn += 2) {
                        NSInteger k = idx + sgn * d;
                        if (k < 0 || k >= (NSInteger)series.count) continue;
                        double v = series[(NSUInteger)k].doubleValue;
                        if (!isnan(v)) { probeIdx = (NSUInteger)k; probeValue = v; break; }
                    }
                }
                if (MGHas(probeValue)) {
                    probeText = [NSString stringWithFormat:@"%@ · %@",
                                 [self historyTimestampTextAtIndex:probeIdx count:series.count],
                                 MGMetricFormat(m, probeValue)];
                }
            }

            double lo = NAN, hi = NAN;
            for (NSNumber *num in series) {
                double v = num.doubleValue;
                if (isnan(v)) continue;
                if (isnan(lo) || v < lo) lo = v;
                if (isnan(hi) || v > hi) hi = v;
            }
            if (probeText) {
                MGDrawText(probeText, NSMakeRect(cardX + kMGCardPad + titleW, cy,
                                                 cardInnerW - titleW, 12), 8.5,
                           tint, NSFontWeightMedium, NSTextAlignmentRight, YES);
            } else if (hovered && rotatable) {
                MGDrawText(@"⇄ 切换", NSMakeRect(cardX + kMGCardPad + titleW, cy + 1,
                                                cardInnerW - titleW, 12), 8.5,
                           tint, NSFontWeightMedium, NSTextAlignmentRight, NO);
            } else if (MGHas(lo)) {
                NSString *range = [NSString stringWithFormat:@"%@ ~ %@",
                                   MGMetricFormat(m, lo), MGMetricFormat(m, hi)];
                MGDrawText(range, NSMakeRect(cardX + kMGCardPad + titleW, cy + 1,
                                            cardInnerW - titleW, 12), 8.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, YES);
            }
            cy += headH;

            double current = MGMetricValue(m, s);
            NSString *currentText = MGHas(current) ? MGMetricFormat(m, current) : @"—";

            NSArray<NSNumber *> *prev = self.historyCompareEnabled
                ? self.historyPreviousSeries[@(m)] : nil;

            // 开着对比时，值这一行右侧补一句「均值与上周比」（曲线看形状，这行看结论）
            NSUInteger curN = 0, prevN = 0;
            double curAvg = MGSeriesMean(series, &curN);
            double prevAvg = MGSeriesMean(prev, &prevN);
            NSString *deltaText = nil;
            NSColor *deltaColor = tertiary;
            if (MGHas(curAvg) && MGHas(prevAvg) && prevN >= 24 && curN >= 24) {
                double pct = prevAvg != 0 ? (curAvg - prevAvg) / fabs(prevAvg) * 100.0 : 0.0;
                if (prevAvg == 0 || fabs(pct) < 1.0) {
                    deltaText = @"较上周 持平";
                } else {
                    deltaText = [NSString stringWithFormat:@"较上周 %@%.1f%%",
                                 pct > 0 ? @"+" : @"−", fabs(pct)];
                    NSInteger lower = MGHistoryMetricLowerIsBetter(m);
                    if (lower != 0) {
                        BOOL worse = (lower > 0) ? (pct > 0) : (pct < 0);
                        deltaColor = worse ? MGAccentDanger() : MGAccentBatt();
                    }
                }
            }
            CGFloat deltaW = deltaText ? MGTextWidth(deltaText, 8.5, NSFontWeightMedium, NO) + 2 : 0;
            MGDrawText(currentText,
                       NSMakeRect(cardX + kMGCardPad, cy,
                                  cardInnerW - (deltaW > 0 ? deltaW + 6 : 0), 13), 12,
                       MGHas(current) ? [NSColor labelColor] : tertiary,
                       NSFontWeightSemibold, NSTextAlignmentLeft, YES);
            if (deltaText) {
                MGDrawText(deltaText,
                           NSMakeRect(cardX + kMGCardPad + cardInnerW - deltaW, cy + 2, deltaW, 12),
                           8.5, deltaColor, NSFontWeightMedium, NSTextAlignmentRight, YES);
            }
            cy += valueH + 4;
            MGDrawHistoryCurve(series ?: @[], prev, chartRect, tint, MGMetricFixedMax(m));
            // 探针画在曲线之后：竖线 + 圆点，位置与曲线共用同一套纵轴换算
            if (MGHas(probeValue)) {
                MGDrawCurveProbe(series, prev, chartRect, probeIdx, MGMetricFixedMax(m), tint);
            }
        }

        y += cardH * 3 + kMGGap * 2;
    }

    // ---------- 最近告警 ----------
    {
        NSString *key = @"hist.alerts";
        NSArray<MGAlertEvent *> *events = self.alertEvents ?: @[];
        NSUInteger shown = MIN(events.count, (NSUInteger)3);
        const CGFloat headH = 17, rowH = 22;
        CGFloat cardH = kMGCardPad + headH + (shown ? rowH * shown : 16) + kMGCardPad;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentDanger()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"最近告警", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            // 事件只留 2 天，「本周」要从每日条数表里加，否则跨天后数会归零
            NSInteger week = 0;
            {
                NSDateFormatter *df = [[NSDateFormatter alloc] init];
                df.dateFormat = @"yyyy-MM-dd";
                NSCalendar *cal = [NSCalendar currentCalendar];
                NSDate *today = [cal startOfDayForDate:MGNowDate()];
                NSDictionary<NSString *, NSNumber *> *days = self.historyAlertDays ?: @{};
                for (NSInteger i = 0; i < 7; i++) {
                    NSDate *d = [cal dateByAddingUnit:NSCalendarUnitDay value:-i
                                                toDate:today options:0];
                    week += [days[[df stringFromDate:d ?: today]] integerValue];
                }
            }
            NSString *countText = week > 0
                ? [NSString stringWithFormat:@"本周 %ld 条", (long)week]
                : @"本周暂无";
            MGDrawText(countText, NSMakeRect(x0 + cw - kMGCardPad - 120, cy, 120, 14), 9.5,
                       week > 0 ? MGAccentDanger() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += headH;

        if (draw) {
            if (!shown) {
                MGDrawText(@"还没有触发过告警", NSMakeRect(x0 + kMGCardPad, cy, innerW, 14), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            for (NSUInteger i = 0; i < shown; i++) {
                MGAlertEvent *e = events[i];
                CGFloat ry = cy + rowH * i;
                BOOL danger = (e.rule == MGAlertRuleTemp || e.rule == MGAlertRuleMemory);
                NSColor *dotColor = danger ? MGAccentDanger() : MGAccentWarm();

                MGDrawDot(NSMakePoint(x0 + kMGCardPad + 3, ry + 8), 2.6, dotColor);

                NSString *time = MGAlertTimeText(e.at);
                MGDrawText(time, NSMakeRect(x0 + cw - kMGCardPad - 62, ry + 1, 62, 12), 8.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, YES);

                // 标题 + 详情同一行，超出裁剪，避免压到右侧时间
                [NSGraphicsContext saveGraphicsState];
                [[NSBezierPath bezierPathWithRect:
                  NSMakeRect(x0 + kMGCardPad + 11, ry, innerW - 80, rowH)] addClip];
                NSString *line = e.detail.length
                    ? [NSString stringWithFormat:@"%@  %@", e.title, e.detail] : e.title;
                MGDrawText(line, NSMakeRect(x0 + kMGCardPad + 11, ry + 1, innerW - 80, 13), 9.5,
                           secondary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                [NSGraphicsContext restoreGraphicsState];
            }
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 近 7 天热力 + 电池长期 ----------
    {
        const CGFloat cardW = (cw - kMGGap) / 2.0;
        const CGFloat cardH = 107;
        NSDictionary<NSString *, id> *board = self.historyDailyBoard ?: @{};
        CGFloat leftX = x0, rightX = x0 + cardW + kMGGap;

        // 左：近 7 天每日最高 CPU 温度，按热度上色
        {
            NSRect rect = NSMakeRect(leftX, y, cardW, cardH);
            if (draw) MGDrawCard(rect);
            [self registerCard:@"hist.weekly" rect:rect tint:MGAccentWarm()];

            // 七根柱子的几何与是否绘制无关，两遍布局都记下来（离屏核对 hover 要它）
            _heatBarsRect = NSMakeRect(leftX + kMGCardPad, y + kMGCardPad + 15,
                                       cardW - kMGCardPad * 2, 30);
            _heatCellW = (_heatBarsRect.size.width - 3 * 6) / 7.0;

            if (draw) {
                CGFloat inner = cardW - kMGCardPad * 2;
                CGFloat cy = y + kMGCardPad;
                MGDrawText(@"近 7 天", NSMakeRect(leftX + kMGCardPad, cy, 90, 14), 10.5,
                           secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);

                // 每日降频秒数按 yyyy-MM-dd 查；顺便算出本周有几天在压、累计多少分钟
                NSDateFormatter *dayFmt = [[NSDateFormatter alloc] init];
                dayFmt.dateFormat = @"yyyy-MM-dd";
                NSDictionary<NSString *, NSNumber *> *thr = self.historyThrottleDays ?: @{};

                NSArray<NSNumber *> *temps = board[@"tempMax"];
                double peak = NAN;
                for (NSNumber *n in temps) {
                    if (isnan(n.doubleValue)) continue;
                    if (isnan(peak) || n.doubleValue > peak) peak = n.doubleValue;
                }

                // 柱子几何先算出来：标题行要按「鼠标停在哪根柱子上」换读数
                const CGFloat barH = 30;
                const CGFloat gapX = 3;
                CGFloat cellW = _heatCellW;
                NSRect barsRect = _heatBarsRect;

                int heatHover = -1;
                if (_hasMouse && NSPointInRect(_mousePoint, barsRect)) {
                    heatHover = (int)floor((_mousePoint.x - NSMinX(barsRect)) / (cellW + gapX));
                    if (heatHover < 0) heatHover = 0;
                    if (heatHover > 6) heatHover = 6;
                }

                // 标题行右侧：停在某根柱子上就报那天的日期与最高温；
                // 平时报「本周最热的一刻」——峰值发生在哪个时刻，比光给个数字有用
                NSString *headText = nil;
                NSColor *headColor = tertiary;
                if (heatHover >= 0) {
                    NSDate *day = [[NSCalendar currentCalendar]
                                   dateByAddingUnit:NSCalendarUnitDay value:(heatHover - 6)
                                   toDate:MGNowDate() options:0];
                    NSInteger wd = [[NSCalendar currentCalendar]
                                    component:NSCalendarUnitWeekday fromDate:day ?: MGNowDate()];
                    NSString *wdName = @[@"日", @"一", @"二", @"三", @"四", @"五", @"六"][(wd - 1) % 7];
                    double v = (heatHover < (int)temps.count) ? temps[heatHover].doubleValue : NAN;
                    // 这一行只有 96pt，日期用 MM-dd（yyyy-MM-dd 会顶到标题）
                    static NSDateFormatter *shortDayFmt;
                    static dispatch_once_t shortOnce;
                    dispatch_once(&shortOnce, ^{
                        shortDayFmt = [[NSDateFormatter alloc] init];
                        shortDayFmt.dateFormat = @"MM-dd";
                    });
                    NSString *dayStr = [shortDayFmt stringFromDate:day ?: MGNowDate()];
                    headText = MGHas(v) ? [NSString stringWithFormat:@"%@ 周%@ · %.0f°C",
                                           dayStr, wdName, v]
                                        : [NSString stringWithFormat:@"%@ 周%@ · 无样本",
                                           dayStr, wdName];
                    headColor = MGAccentWarm();
                } else {
                    double peakTs = board[@"tempPeakTs"] ? [board[@"tempPeakTs"] doubleValue] : NAN;
                    if (MGHas(peak) && MGHas(peakTs)) {
                        static NSDateFormatter *peakFmt;
                        static dispatch_once_t peakOnce;
                        dispatch_once(&peakOnce, ^{
                            peakFmt = [[NSDateFormatter alloc] init];
                            peakFmt.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
                            peakFmt.dateFormat = @"EEE HH:mm";
                        });
                        NSString *when = [peakFmt stringFromDate:
                                          [NSDate dateWithTimeIntervalSince1970:peakTs]];
                        headText = [NSString stringWithFormat:@"%@ · %.0f°C", when, peak];
                    } else if (MGHas(peak)) {
                        headText = [NSString stringWithFormat:@"最高 %.0f°C", peak];
                    } else {
                        headText = @"—";
                    }
                }
                MGDrawText(headText, NSMakeRect(leftX + cardW - kMGCardPad - 96, cy, 96, 14), 8.5,
                           headColor, NSFontWeightRegular, NSTextAlignmentRight, YES);
                cy += 15;
                int thrDays = 0;
                double thrTotal = 0;
                NSDate *today = MGNowDate();
                NSCalendar *cal = [NSCalendar currentCalendar];
                for (int i = 0; i < 7; i++) {
                    double v = (i < (int)temps.count) ? temps[i].doubleValue : NAN;
                    CGFloat bx = leftX + kMGCardPad + (cellW + gapX) * i;

                    NSDate *day = [cal dateByAddingUnit:NSCalendarUnitDay
                                                  value:(i - 6) toDate:today options:0];
                    NSInteger wd = [cal component:NSCalendarUnitWeekday fromDate:day];
                    NSString *label = @[@"日", @"一", @"二", @"三", @"四", @"五", @"六"][(wd - 1) % 7];
                    NSString *dayStr = [dayFmt stringFromDate:day ?: today];

                    if (MGHas(v)) {
                        // 50°C 以下都按最低色，100°C 满格
                        double t = MIN(1.0, MAX(0.0, (v - 50.0) / 50.0));
                        CGFloat hh = MAX(4, barH * (0.25 + 0.75 * t));
                        NSColor *c = (v >= 85) ? MGAccentDanger()
                                  : (v >= 70) ? MGAccentWarm() : MGAccentBatt();
                        NSRect bar = NSMakeRect(bx, cy + barH - hh, cellW, hh);
                        [[c colorWithAlphaComponent:0.22] setFill];
                        [[NSBezierPath bezierPathWithRoundedRect:
                          NSMakeRect(bx, cy, cellW, barH) xRadius:4 yRadius:4] fill];
                        [c setFill];
                        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:4 yRadius:4] fill];
                    } else {
                        [[MGTrackFill() colorWithAlphaComponent:0.5] setFill];
                        [[NSBezierPath bezierPathWithRoundedRect:
                          NSMakeRect(bx, cy, cellW, barH) xRadius:4 yRadius:4] fill];
                    }

                    // 这天有降频就垫一条红条，一眼看出热力高还伴随被压
                    double throttledSec = [thr[dayStr] doubleValue];
                    if (throttledSec > 0) {
                        thrDays++;
                        thrTotal += throttledSec;
                        [MGAccentDanger() setFill];
                        NSRectFill(NSMakeRect(bx, cy + barH + 1, cellW, 2));
                    }

                    if (i == heatHover) {
                        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:
                                             NSMakeRect(bx, cy, cellW, barH) xRadius:4 yRadius:4];
                        [[MGAccentWarm() colorWithAlphaComponent:0.85] setStroke];
                        ring.lineWidth = 1.2;
                        [ring stroke];
                    }

                    MGDrawText(label, NSMakeRect(bx, cy + barH + 4, cellW, 11), 8.5,
                               (i == 6 || i == heatHover) ? secondary : tertiary,
                               (i == 6 || i == heatHover) ? NSFontWeightSemibold : NSFontWeightRegular,
                               NSTextAlignmentCenter, NO);
                }

                // 页脚一句：把这周压了多久说清楚（红条只表示「有」，这里给量）
                NSString *foot;
                NSColor *footColor = tertiary;
                if (thrDays > 0) {
                    foot = [NSString stringWithFormat:@"本周 %d 天降频 · 累计 %.0f 分钟",
                            thrDays, thrTotal / 60.0];
                    footColor = MGAccentDanger();
                } else {
                    foot = @"本周没有降频";
                }
                MGDrawText(foot, NSMakeRect(leftX + kMGCardPad, cy + barH + 17, inner, 12), 8.5,
                           footColor, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        }

        // 右：电池长期（健康度 + 循环次数 + 30 天趋势）
        {
            NSRect rect = NSMakeRect(rightX, y, cardW, cardH);
            if (draw) MGDrawCard(rect);
            [self registerCard:@"hist.battery" rect:rect tint:MGAccentBatt()];

            if (draw) {
                CGFloat inner = cardW - kMGCardPad * 2;
                CGFloat cy = y + kMGCardPad;
                MGDrawText(@"电池长期", NSMakeRect(rightX + kMGCardPad, cy, 90, 14), 10.5,
                           secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
                MGDrawText(@"30 天", NSMakeRect(rightX + cardW - kMGCardPad - 60, cy, 60, 14),
                           9, tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
                cy += 15;

                double health = s.battery.healthPercent;
                NSString *healthText = MGHas(health)
                    ? [NSString stringWithFormat:@"%.0f%%", health] : @"—";
                MGDrawText(healthText, NSMakeRect(rightX + kMGCardPad, cy, 100, 20), 16,
                           MGHas(health) ? [NSColor labelColor] : tertiary,
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);

                NSString *side = @"健康度";
                NSNumber *cycle = board[@"cycle"];
                if (cycle && cycle.integerValue > 0) {
                    side = [NSString stringWithFormat:@"健康度 · 循环 %ld 次",
                            (long)cycle.integerValue];
                }
                MGDrawText(side, NSMakeRect(rightX + kMGCardPad, cy + 18, inner, 11), 8.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                cy += 34;

                NSArray<NSNumber *> *series = board[@"health"];
                int valid = 0;
                for (NSNumber *n in series) if (!isnan(n.doubleValue)) valid++;
                if (valid >= 3) {
                    MGDrawHistoryCurve(series, nil, NSMakeRect(rightX + kMGCardPad, cy, inner, 26),
                                       MGAccentBatt(), 0);
                } else {
                    MGDrawText(valid ? @"已记 1 天 · 满 3 天出趋势" : @"每天记一次 · 满 3 天出趋势",
                               NSMakeRect(rightX + kMGCardPad, cy, inner, 12), 8.5,
                               tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                }
            }
        }

        y += cardH + kMGGap;
    }

    // ---------- 库页脚：体积/行数 + 清空 ----------
    {
        const CGFloat rowH = 18;
        _clearRect = NSMakeRect(x0 + cw - kMGCardPad - 62, y - 2, 62, rowH);

        if (draw) {
            NSString *storage = self.historyStorageText;
            MGDrawText(storage.length ? storage : @"历史库未打开",
                       NSMakeRect(x0 + kMGCardPad, y, innerW - 70, 14), 8.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);

            NSRect pill = _clearRect;
            [[[NSColor labelColor] colorWithAlphaComponent:0.06] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:7 yRadius:7] fill];
            MGDrawText(@"清空历史", NSMakeRect(pill.origin.x, pill.origin.y + 2, pill.size.width, 13),
                       8.5, secondary, NSFontWeightMedium, NSTextAlignmentCenter, NO);
        }
        y += rowH;
    }

    return y;
}

@end

@implementation MGPanelView (HistoryFixture)

- (void)hoverFixtureChartInSlot:(int)slot {
    if (slot < 0 || slot > 5) return;
    NSRect r = _curveRects[slot];
    if (NSIsEmptyRect(r)) return;
    _mousePoint = NSMakePoint(NSMidX(r) - 5, NSMidY(r));
    _hasMouse = YES;
    [self setNeedsDisplay:YES];
}

- (void)hoverFixtureHeatBar:(int)idx {
    if (idx < 0 || idx > 6) return;
    if (NSIsEmptyRect(_heatBarsRect) || _heatCellW <= 0) return;
    _mousePoint = NSMakePoint(NSMinX(_heatBarsRect) + (_heatCellW + 3) * idx + _heatCellW / 2,
                              NSMidY(_heatBarsRect));
    _hasMouse = YES;
    [self setNeedsDisplay:YES];
}

- (void)setCompareEnabledForFixture:(BOOL)on {
    _compareOn = on;
}

@end
