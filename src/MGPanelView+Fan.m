//
//  MGPanelView+Fan.m
//  MonitorGent
//
//  风扇控制页：严格沿用 MonitorGent 原生 CoreGraphics + MGDraw 风格，
//  零 SwiftUI 运行时依赖；默认免 root 展示实时风扇转速，安装可选看门狗助手后解锁手动与曲线调速。
//

#import "MGPanelViewInternal.h"
#import "MGFanControl.h"
#include <math.h>

static const double kFanMinT = 35.0;
static const double kFanMaxT = 100.0;

@implementation MGPanelView (Fan)

- (CGFloat)layoutFanAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                     s:(MGSnapshot *)s draw:(BOOL)draw {
    MGFanControl *fc = [MGFanControl shared];
    MGFanState *fs = fc.state;
    NSColor *primary   = [NSColor labelColor];
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    // 每次布局重置命中区域
    for (int i = 0; i < 3; i++) _fanModeRects[i] = NSZeroRect;
    for (int i = 0; i < 4; i++) {
        _fanQuickRects[i] = NSZeroRect;
        _fanPresetRects[i] = NSZeroRect;
    }
    _fanSliderRect = NSZeroRect;
    _fanCurvePlotRect = NSZeroRect;
    _fanInstallRect = NSZeroRect;

    double fallbackAvg = (s && s.tempStats.group[0].count > 0)
        ? s.tempStats.group[0].avg
        : (s && !isnan(s.temps.cpuP) ? s.temps.cpuP : (s ? s.temps.cpuE : NAN));
    double liveTemp = !isnan(fs.socTemp) ? fs.socTemp : fallbackAvg;
    double ctrlTemp = !isnan(fs.controlTemp) ? fs.controlTemp : liveTemp;
    NSColor *tempCol = isnan(liveTemp) ? MGAccentSystem() : MGTempColor(liveTemp);

    // ================= 卡片 1：实时转速与温度 =================
    {
        const CGFloat cardH = 102;
        NSRect cardR = NSMakeRect(x0, y, cw, cardH);
        if (draw) {
            MGDrawCard(cardR);

            CGFloat cy = y + kMGCardPad;
            NSString *fanTitle = fs.fanCount > 0
                ? [NSString stringWithFormat:@"%@ · SoC 均温", fs.fanName]
                : @"未检测到物理风扇";
            MGDrawText(fanTitle,
                       NSMakeRect(x0 + kMGCardPad, cy, 220, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);

            // 右上角助手状态徽章
            NSString *badge = fs.helperConnected ? @"可调速" : @"仅监测";
            NSColor *bCol = fs.helperConnected ? MGAccentBatt() : MGAccentWarm();
            CGFloat bw = MGTextWidth(badge, 9.5, NSFontWeightSemibold, NO) + 18;
            NSRect br = NSMakeRect(x0 + cw - kMGCardPad - bw, cy - 1, bw, 16);
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:8 yRadius:8];
            [[bCol colorWithAlphaComponent:0.16] setFill];
            [bp fill];
            MGDrawDot(NSMakePoint(br.origin.x + 7, NSMidY(br)), 2.5, bCol);
            MGDrawText(badge, NSMakeRect(br.origin.x + 12, cy + 1, bw - 14, 13), 9.5, bCol,
                       NSFontWeightSemibold, NSTextAlignmentLeft, NO);

            cy += 21;
            // 左：大号转速；右：SoC 温度
            NSString *rpmStr = (fs.fanCount > 0)
                ? [NSString stringWithFormat:@"%.0f", fs.currentRPM] : @"—";
            MGDrawText(rpmStr, NSMakeRect(x0 + kMGCardPad, cy, 110, 28), 24, primary,
                       NSFontWeightBold, NSTextAlignmentLeft, YES);
            CGFloat rpmW = MGTextWidth(rpmStr, 24, NSFontWeightBold, YES);
            MGDrawText(@"RPM", NSMakeRect(x0 + kMGCardPad + rpmW + 4, cy + 11, 36, 13), 10, tertiary,
                       NSFontWeightMedium, NSTextAlignmentLeft, YES);

            NSString *tStr = isnan(liveTemp) ? @"— °C" : [NSString stringWithFormat:@"%.1f °C", liveTemp];
            MGDrawText(tStr, NSMakeRect(x0 + cw - kMGCardPad - 110, cy + 4, 110, 22), 18, tempCol,
                       NSFontWeightSemibold, NSTextAlignmentRight, YES);

            cy += 34;
            // 转速进度条
            double pct = fs.currentPercent / 100.0;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy, innerW, 6), pct, tempCol);

            cy += 11;
            NSString *rangeText = [NSString stringWithFormat:@"量程 %.0f – %.0f RPM · %.0f%%",
                                   fs.minRPM, fs.maxRPM, fs.currentPercent];
            MGDrawText(rangeText, NSMakeRect(x0 + kMGCardPad, cy, innerW * 0.65, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, YES);
            NSString *modeTag = (fs.hardwareMode == 1) ? @"硬件：手动托管" : @"硬件：系统自动";
            MGDrawText(modeTag, NSMakeRect(x0 + kMGCardPad + innerW * 0.55, cy, innerW * 0.45, 13), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        y += cardH + kMGGap;
    }

    // ================= 卡片 2：模式切换 + 控制面板 =================
    {
        MGFanMode mode = fc.mode;
        CGFloat detailH = (mode == MGFanModeAuto) ? 44 : ((mode == MGFanModeManual) ? 84 : 184);
        CGFloat cardH = kMGCardPad + 28 + 12 + detailH + kMGCardPad;
        NSRect cardR = NSMakeRect(x0, y, cw, cardH);

        CGFloat cy = y + kMGCardPad;
        // 3 段模式切换条
        NSRect segTrack = NSMakeRect(x0 + kMGCardPad, cy, innerW, 28);
        CGFloat segW = innerW / 3.0;
        NSArray<NSString *> *modeTitles = @[@"系统自动", @"手动定速", @"温控曲线"];
        for (int i = 0; i < 3; i++) {
            _fanModeRects[i] = NSMakeRect(segTrack.origin.x + segW * i, cy, segW, 28);
        }

        if (draw) {
            MGDrawCard(cardR);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:segTrack xRadius:8 yRadius:8];
            [MGTrackFill() setFill];
            [tp fill];

            NSRect activePill = NSInsetRect(_fanModeRects[(int)mode], 2.5, 2.5);
            NSBezierPath *ap = [NSBezierPath bezierPathWithRoundedRect:activePill xRadius:6.5 yRadius:6.5];
            [MGAccentSystemTint() setFill];
            [ap fill];

            for (int i = 0; i < 3; i++) {
                BOOL sel = (mode == (MGFanMode)i);
                MGDrawText(modeTitles[i], NSMakeRect(_fanModeRects[i].origin.x, cy + 6, segW, 15), 11,
                           sel ? primary : secondary,
                           sel ? NSFontWeightSemibold : NSFontWeightMedium,
                           NSTextAlignmentCenter, NO);
            }
        }
        cy += 28 + 12;

        if (mode == MGFanModeAuto) {
            if (draw) {
                NSRect box = NSMakeRect(x0 + kMGCardPad, cy, innerW, 42);
                NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:box xRadius:8 yRadius:8];
                [[MGAccentBatt() colorWithAlphaComponent:0.08] setFill];
                [bp fill];
                MGDrawDot(NSMakePoint(box.origin.x + 13, NSMidY(box)), 3.5, MGAccentBatt());
                MGDrawText(@"当前由 macOS 原生温控自动调节转速（每 5 秒极低功耗静默监测）",
                           NSMakeRect(box.origin.x + 24, cy + 13, innerW - 30, 16), 10.5, secondary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        } else if (mode == MGFanModeManual) {
            double pct = fc.manualPercent;
            double targetRPM = [fs rpmForPercent:pct];
            _fanSliderRect = NSMakeRect(x0 + kMGCardPad, cy + 20, innerW, 22);

            const double quicks[4] = {25, 50, 75, 100};
            CGFloat qGap = 6;
            CGFloat qW = (innerW - qGap * 3) / 4.0;
            for (int i = 0; i < 4; i++) {
                _fanQuickRects[i] = NSMakeRect(x0 + kMGCardPad + (qW + qGap) * i, cy + 52, qW, 24);
            }

            if (draw) {
                MGDrawText(@"目标转速", NSMakeRect(x0 + kMGCardPad, cy, 80, 14), 10.5, secondary,
                           NSFontWeightMedium, NSTextAlignmentLeft, NO);
                NSString *valStr = [NSString stringWithFormat:@"%.0f%% · %.0f RPM", pct, targetRPM];
                MGDrawText(valStr, NSMakeRect(x0 + kMGCardPad + 90, cy, innerW - 90, 14), 11,
                           MGAccentSystem(), NSFontWeightSemibold, NSTextAlignmentRight, YES);

                // 自定义平滑轨道滑块
                CGFloat trackY = cy + 29;
                NSRect tr = NSMakeRect(_fanSliderRect.origin.x, trackY, _fanSliderRect.size.width, 6);
                MGDrawBar(tr, pct / 100.0, MGAccentSystem());
                CGFloat knobX = tr.origin.x + tr.size.width * (pct / 100.0);
                NSRect knobR = NSMakeRect(knobX - 7, trackY - 4, 14, 14);
                NSBezierPath *kp = [NSBezierPath bezierPathWithOvalInRect:knobR];
                [[NSColor whiteColor] setFill];
                [kp fill];
                [MGAccentSystem() setStroke];
                kp.lineWidth = 2.0;
                [kp stroke];

                // 4 个快捷档位按钮
                for (int i = 0; i < 4; i++) {
                    BOOL active = fabs(pct - quicks[i]) < 1.0;
                    NSBezierPath *qp = [NSBezierPath bezierPathWithRoundedRect:_fanQuickRects[i] xRadius:6 yRadius:6];
                    [(active ? [MGAccentSystem() colorWithAlphaComponent:0.22] : MGTrackFill()) setFill];
                    [qp fill];
                    MGDrawText([NSString stringWithFormat:@"%.0f%%", quicks[i]],
                               NSMakeRect(_fanQuickRects[i].origin.x, _fanQuickRects[i].origin.y + 4, qW, 15),
                               10.5, active ? primary : secondary,
                               active ? NSFontWeightSemibold : NSFontWeightMedium,
                               NSTextAlignmentCenter, YES);
                }
            }
        } else {
            // 温控曲线模式
            CGFloat pGap = 6;
            CGFloat pW = (innerW - 76 - pGap * 3) / 4.0;
            for (int i = 0; i < 4; i++) {
                _fanPresetRects[i] = NSMakeRect(x0 + kMGCardPad + (pW + pGap) * i, cy, pW, 22);
            }

            NSRect plotBox = NSMakeRect(x0 + kMGCardPad, cy + 30, innerW, 134);
            CGFloat padL = 28, padR = 10, padT = 10, padB = 18;
            _fanCurvePlotRect = NSMakeRect(plotBox.origin.x + padL, plotBox.origin.y + padT,
                                           plotBox.size.width - padL - padR,
                                           plotBox.size.height - padT - padB);

            if (draw) {
                // 4 套预设按钮（选中态高亮，拖拽改曲线后自动取消高亮）
                NSInteger activePreset = [fc matchedPresetIndex];
                for (int i = 0; i < 4; i++) {
                    BOOL active = (activePreset == i);
                    NSBezierPath *pp = [NSBezierPath bezierPathWithRoundedRect:_fanPresetRects[i] xRadius:6 yRadius:6];
                    [(active ? [MGAccentSystem() colorWithAlphaComponent:0.22] : MGTrackFill()) setFill];
                    [pp fill];
                    if (active) {
                        [[MGAccentSystem() colorWithAlphaComponent:0.75] setStroke];
                        pp.lineWidth = 1.1;
                        [pp stroke];
                    }
                    MGDrawText([MGFanControl titleForPreset:(MGFanPreset)i],
                               NSMakeRect(_fanPresetRects[i].origin.x, _fanPresetRects[i].origin.y + 3, pW, 15),
                               10, active ? primary : secondary,
                               active ? NSFontWeightSemibold : NSFontWeightMedium,
                               NSTextAlignmentCenter, NO);
                }
                if (!isnan(ctrlTemp)) {
                    double tp = [fc curvePercentForTemperature:ctrlTemp];
                    MGDrawText([NSString stringWithFormat:@"目标 %.0f%%", tp],
                               NSMakeRect(x0 + kMGCardPad + innerW - 72, cy + 3, 72, 15), 10,
                               MGAccentSystem(), NSFontWeightSemibold, NSTextAlignmentRight, YES);
                }

                // 曲线背景框
                NSBezierPath *boxP = [NSBezierPath bezierPathWithRoundedRect:plotBox xRadius:8 yRadius:8];
                [MGTrackFill() setFill];
                [boxP fill];

                CGFloat px = _fanCurvePlotRect.origin.x;
                CGFloat py = _fanCurvePlotRect.origin.y;
                CGFloat pw = _fanCurvePlotRect.size.width;
                CGFloat ph = _fanCurvePlotRect.size.height;

                // 网格线与刻度
                NSColor *gridC = [MGDivider() colorWithAlphaComponent:0.55];
                for (int g = 0; g <= 4; g++) {
                    double pct = g * 25.0;
                    CGFloat gy = py + ph * (1.0 - pct / 100.0);
                    [gridC setFill];
                    NSRectFill(NSMakeRect(px, gy, pw, 0.7));
                    MGDrawText([NSString stringWithFormat:@"%.0f", pct],
                               NSMakeRect(plotBox.origin.x + 2, gy - 6, 22, 11), 8.5, tertiary,
                               NSFontWeightRegular, NSTextAlignmentRight, YES);
                }
                double ticksT[5] = {40, 55, 70, 85, 100};
                for (int g = 0; g < 5; g++) {
                    CGFloat gx = px + pw * ((ticksT[g] - kFanMinT) / (kFanMaxT - kFanMinT));
                    [gridC setFill];
                    NSRectFill(NSMakeRect(gx, py, 0.7, ph));
                    MGDrawText([NSString stringWithFormat:@"%.0f°", ticksT[g]],
                               NSMakeRect(gx - 14, py + ph + 3, 28, 11), 8.5, tertiary,
                               NSFontWeightRegular, NSTextAlignmentCenter, YES);
                }

                // 曲线填充与折线
                NSBezierPath *line = [NSBezierPath bezierPath];
                MGFanCurvePoint p0 = [fc curvePointAtIndex:0];
                [line moveToPoint:NSMakePoint(px, py + ph * (1.0 - p0.percent / 100.0))];
                for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
                    MGFanCurvePoint pt = [fc curvePointAtIndex:i];
                    CGFloat cx = px + pw * ((pt.temperature - kFanMinT) / (kFanMaxT - kFanMinT));
                    CGFloat cyPt = py + ph * (1.0 - pt.percent / 100.0);
                    [line lineToPoint:NSMakePoint(cx, cyPt)];
                }
                MGFanCurvePoint pLast = [fc curvePointAtIndex:kMGFanCurvePoints - 1];
                [line lineToPoint:NSMakePoint(px + pw, py + ph * (1.0 - pLast.percent / 100.0))];

                NSBezierPath *fill = [line copy];
                [fill lineToPoint:NSMakePoint(px + pw, py + ph)];
                [fill lineToPoint:NSMakePoint(px, py + ph)];
                [fill closePath];
                [[MGAccentSystem() colorWithAlphaComponent:0.18] setFill];
                [fill fill];

                [MGAccentSystem() setStroke];
                line.lineWidth = 2.0;
                line.lineJoinStyle = NSLineJoinStyleRound;
                [line stroke];

                // 实时温度竖线与圆点
                if (!isnan(ctrlTemp)) {
                    double ct = fmax(kFanMinT, fmin(kFanMaxT, ctrlTemp));
                    double cp = [fc curvePercentForTemperature:ctrlTemp];
                    CGFloat lx = px + pw * ((ct - kFanMinT) / (kFanMaxT - kFanMinT));
                    CGFloat ly = py + ph * (1.0 - cp / 100.0);
                    NSBezierPath *vl = [NSBezierPath bezierPath];
                    [vl moveToPoint:NSMakePoint(lx, py)];
                    [vl lineToPoint:NSMakePoint(lx, py + ph)];
                    CGFloat dash[2] = {3, 3};
                    [vl setLineDash:dash count:2 phase:0];
                    [[MGAccentWarm() colorWithAlphaComponent:0.75] setStroke];
                    vl.lineWidth = 1.0;
                    [vl stroke];
                    MGDrawDot(NSMakePoint(lx, ly), 3.8, MGAccentWarm());
                }

                // 5 个可拖拽控制节点
                for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
                    MGFanCurvePoint pt = [fc curvePointAtIndex:i];
                    CGFloat cx = px + pw * ((pt.temperature - kFanMinT) / (kFanMaxT - kFanMinT));
                    CGFloat cyPt = py + ph * (1.0 - pt.percent / 100.0);
                    BOOL active = (_fanDragPointIndex == i);
                    CGFloat rad = active ? 6.0 : 4.5;
                    NSBezierPath *np = [NSBezierPath bezierPathWithOvalInRect:
                                        NSMakeRect(cx - rad, cyPt - rad, rad * 2, rad * 2)];
                    [[NSColor windowBackgroundColor] setFill];
                    [np fill];
                    [MGAccentSystem() setStroke];
                    np.lineWidth = active ? 2.5 : 1.8;
                    [np stroke];

                    if (active) {
                        NSString *tip = [NSString stringWithFormat:@"%.0f°C → %.0f%%", pt.temperature, pt.percent];
                        CGFloat tw = MGTextWidth(tip, 9.5, NSFontWeightSemibold, YES) + 10;
                        CGFloat tx = fmax(px, fmin(px + pw - tw, cx - tw / 2));
                        CGFloat ty = fmax(py + 2, cyPt - 22);
                        NSRect tipR = NSMakeRect(tx, ty, tw, 16);
                        NSBezierPath *tipP = [NSBezierPath bezierPathWithRoundedRect:tipR xRadius:4 yRadius:4];
                        [[NSColor controlBackgroundColor] setFill];
                        [tipP fill];
                        MGDrawText(tip, NSMakeRect(tx, ty + 2, tw, 13), 9.5, primary,
                                   NSFontWeightSemibold, NSTextAlignmentCenter, YES);
                    }
                }

                MGDrawText(@"拖动圆点自定义曲线 · 平滑均温缓升缓降（≥ 95°C 系统接管）",
                           NSMakeRect(x0 + kMGCardPad, cy + 168, innerW, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        }

        y += cardH + kMGGap;
    }

    // ================= 卡片 3（按需）：助手未安装引导 / 状态提示 =================
    if (!fs.helperConnected || fs.statusMessage.length > 0) {
        const CGFloat cardH = fs.helperConnected ? 36 : 52;
        NSRect cardR = NSMakeRect(x0, y, cw, cardH);
        if (!fs.helperConnected) {
            _fanInstallRect = NSMakeRect(x0 + cw - kMGCardPad - 82, y + 13, 82, 26);
        }
        if (draw) {
            MGDrawCard(cardR);
            if (!fs.helperConnected) {
                MGDrawText(@"安装可选调速助手以解锁写入",
                           NSMakeRect(x0 + kMGCardPad, y + 9, innerW - 92, 15), 11, primary,
                           NSFontWeightSemibold, NSTextAlignmentLeft, NO);
                MGDrawText(@"读转速免权限；助手带 35 秒心跳看门狗与高温保护",
                           NSMakeRect(x0 + kMGCardPad, y + 27, innerW - 92, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);

                NSBezierPath *btn = [NSBezierPath bezierPathWithRoundedRect:_fanInstallRect xRadius:6 yRadius:6];
                [MGAccentSystem() setFill];
                [btn fill];
                MGDrawText(@"一键安装", NSMakeRect(_fanInstallRect.origin.x, _fanInstallRect.origin.y + 5,
                                                 _fanInstallRect.size.width, 15),
                           10.5, [NSColor whiteColor], NSFontWeightSemibold, NSTextAlignmentCenter, NO);
            } else {
                MGDrawText(fs.statusMessage, NSMakeRect(x0 + kMGCardPad, y + 11, innerW, 14), 10,
                           MGAccentWarm(), NSFontWeightMedium, NSTextAlignmentLeft, NO);
            }
        }
        y += cardH + kMGGap;
    }

    return y;
}

#pragma mark - 鼠标交互（点击与拖拽）

- (BOOL)handleFanMouseDown:(NSPoint)p {
    MGFanControl *fc = [MGFanControl shared];

    // 1. 模式切换
    for (int i = 0; i < 3; i++) {
        if (NSPointInRect(p, _fanModeRects[i])) {
            fc.mode = (MGFanMode)i;
            [self setNeedsDisplay:YES];
            if (self.onLayoutChanged) self.onLayoutChanged();
            return YES;
        }
    }

    // 2. 安装调速助手按钮
    if (!NSIsEmptyRect(_fanInstallRect) && NSPointInRect(p, _fanInstallRect)) {
        [fc openHelperInstaller];
        return YES;
    }

    // 3. 手动定速滑块 & 快捷档
    if (fc.mode == MGFanModeManual) {
        if (!NSIsEmptyRect(_fanSliderRect) && NSPointInRect(p, NSInsetRect(_fanSliderRect, -8, -6))) {
            _fanDraggingSlider = YES;
            [self updateFanSliderAtPoint:p commit:NO];
            return YES;
        }
        const double quicks[4] = {25, 50, 75, 100};
        for (int i = 0; i < 4; i++) {
            if (NSPointInRect(p, _fanQuickRects[i])) {
                [fc applyManualPercent:quicks[i]];
                [self setNeedsDisplay:YES];
                return YES;
            }
        }
    }

    // 4. 温控曲线预设 & 节点拖拽
    if (fc.mode == MGFanModeCurve) {
        for (int i = 0; i < 4; i++) {
            if (NSPointInRect(p, _fanPresetRects[i])) {
                [fc applyPreset:(MGFanPreset)i];
                [self setNeedsDisplay:YES];
                return YES;
            }
        }
        if (!NSIsEmptyRect(_fanCurvePlotRect) && NSPointInRect(p, NSInsetRect(_fanCurvePlotRect, -12, -12))) {
            CGFloat px = _fanCurvePlotRect.origin.x, py = _fanCurvePlotRect.origin.y;
            CGFloat pw = _fanCurvePlotRect.size.width, ph = _fanCurvePlotRect.size.height;
            NSInteger nearest = -1;
            CGFloat bestDist = 18.0;
            for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
                MGFanCurvePoint pt = [fc curvePointAtIndex:i];
                CGFloat cx = px + pw * ((pt.temperature - kFanMinT) / (kFanMaxT - kFanMinT));
                CGFloat cyPt = py + ph * (1.0 - pt.percent / 100.0);
                CGFloat d = hypot(p.x - cx, p.y - cyPt);
                if (d < bestDist) { bestDist = d; nearest = i; }
            }
            if (nearest >= 0) {
                _fanDragPointIndex = nearest;
                [self setNeedsDisplay:YES];
                return YES;
            }
        }
    }
    return NO;
}

- (void)handleFanMouseDragged:(NSPoint)p {
    if (_fanDraggingSlider) {
        [self updateFanSliderAtPoint:p commit:NO];
    } else if (_fanDragPointIndex >= 0 && !NSIsEmptyRect(_fanCurvePlotRect)) {
        CGFloat px = _fanCurvePlotRect.origin.x, py = _fanCurvePlotRect.origin.y;
        CGFloat pw = _fanCurvePlotRect.size.width, ph = _fanCurvePlotRect.size.height;
        double t = kFanMinT + ((p.x - px) / pw) * (kFanMaxT - kFanMinT);
        double pct = (1.0 - (p.y - py) / ph) * 100.0;
        [[MGFanControl shared] setCurvePoint:(MGFanCurvePoint){t, pct} atIndex:_fanDragPointIndex commit:NO];
        [self setNeedsDisplay:YES];
    }
}

- (void)handleFanMouseUp:(NSPoint)p {
    if (_fanDraggingSlider) {
        _fanDraggingSlider = NO;
        [self updateFanSliderAtPoint:p commit:YES];
    } else if (_fanDragPointIndex >= 0) {
        MGFanControl *fc = [MGFanControl shared];
        MGFanCurvePoint pt = [fc curvePointAtIndex:_fanDragPointIndex];
        [fc setCurvePoint:pt atIndex:_fanDragPointIndex commit:YES];
        _fanDragPointIndex = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)updateFanSliderAtPoint:(NSPoint)p commit:(BOOL)commit {
    if (NSIsEmptyRect(_fanSliderRect) || _fanSliderRect.size.width <= 1) return;
    double ratio = (p.x - _fanSliderRect.origin.x) / _fanSliderRect.size.width;
    double pct = fmax(0.0, fmin(100.0, round((ratio * 100.0) / 5.0) * 5.0));
    MGFanControl *fc = [MGFanControl shared];
    if (commit) {
        [fc applyManualPercent:pct];
    } else {
        fc.manualPercent = pct;
    }
    [self setNeedsDisplay:YES];
}

@end
