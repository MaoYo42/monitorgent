//
//  MGFanControl.m
//  MonitorGent
//

#import "MGFanControl.h"
#import "MGSMC.h"
#import <AppKit/AppKit.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <math.h>

static NSString *const kMGFanSocketPath   = @"/var/run/io.github.maoyo42.fangauge.helper.sock";
static NSString *const kMGFanModePref     = @"MGFanControlMode";
static NSString *const kMGFanManualPref   = @"MGFanManualPercent";
static NSString *const kMGFanCurvePref    = @"MGFanCurvePoints";

@implementation MGFanState
- (double)currentPercent {
    if (self.maxRPM <= self.minRPM) return 0;
    double pct = (self.currentRPM - self.minRPM) / (self.maxRPM - self.minRPM) * 100.0;
    return fmax(0.0, fmin(100.0, pct));
}
- (double)rpmForPercent:(double)pct {
    double c = fmax(0.0, fmin(100.0, pct));
    if (self.maxRPM <= self.minRPM) return 1000.0;
    return self.minRPM + (self.maxRPM - self.minRPM) * (c / 100.0);
}
@end

@implementation MGFanControl {
    dispatch_queue_t _ioQueue;
    MGFanState *_state;
    MGFanCurvePoint _curve[kMGFanCurvePoints];

    BOOL _boundsCached;
    NSInteger _cachedFanCount;
    NSString *_cachedFanName;
    double _cachedMinRPM;
    double _cachedMaxRPM;

    NSTimeInterval _lastTickAt;
    NSTimeInterval _lastHelperProbeAt;
    NSTimeInterval _lastTempSampleAt;
    NSTimeInterval _coolDownSince;
    BOOL _hasSmoothedTemp;
    double _smoothedTemp;
    double _controlTemp;
    NSInteger _highPeakStreak;

    // 仅在 _ioQueue 访问
    NSTimeInterval _lastRampAt;
    double _lastWrittenRPM;
    BOOL _hasWrittenRPM;
    BOOL _helperConnectedCached;
}

+ (instancetype)shared {
    static MGFanControl *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[MGFanControl alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _ioQueue = dispatch_queue_create("io.github.maoyo42.monitorgent.fan", DISPATCH_QUEUE_SERIAL);
        _state = [[MGFanState alloc] init];
        _state.fanName = @"Apple Silicon 风扇";
        _state.minRPM = 1000;
        _state.maxRPM = 4900;
        _state.socTemp = NAN;
        _state.controlTemp = NAN;
        _smoothedTemp = NAN;
        _controlTemp = NAN;

        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSInteger savedMode = [ud integerForKey:kMGFanModePref];
        _mode = (savedMode >= 0 && savedMode <= MGFanModeCurve) ? (MGFanMode)savedMode : MGFanModeAuto;
        if ([ud objectForKey:kMGFanManualPref]) {
            _manualPercent = fmax(0.0, fmin(100.0, [ud doubleForKey:kMGFanManualPref]));
        } else {
            _manualPercent = 40.0;
        }

        [self loadCurveFromDefaults];
    }
    return self;
}

- (void)loadCurveFromDefaults {
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:kMGFanCurvePref];
    if ([arr isKindOfClass:[NSArray class]] && arr.count == kMGFanCurvePoints) {
        BOOL valid = YES;
        for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
            NSDictionary *d = arr[i];
            if (![d isKindOfClass:[NSDictionary class]]) { valid = NO; break; }
            _curve[i].temperature = [d[@"t"] doubleValue];
            _curve[i].percent = [d[@"p"] doubleValue];
        }
        if (valid) return;
    }
    [self setDefaultPresetPoints:MGFanPresetBalanced];
}

- (void)saveCurveToDefaults {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:kMGFanCurvePoints];
    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
        [arr addObject:@{@"t": @(_curve[i].temperature), @"p": @(_curve[i].percent)}];
    }
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:kMGFanCurvePref];
}

static const MGFanCurvePoint kMGFanPresets[MGFanPresetCount][kMGFanCurvePoints] = {
    // 静音
    { {45, 0}, {62, 20}, {76, 50}, {88, 85}, {95, 100} },
    // 均衡
    { {42, 0}, {56, 25}, {70, 55}, {82, 85}, {92, 100} },
    // 游戏散热
    { {40, 15}, {52, 40}, {65, 70}, {78, 95}, {86, 100} },
    // 激进
    { {38, 30}, {50, 60}, {62, 85}, {74, 100}, {84, 100} },
};

- (void)setDefaultPresetPoints:(MGFanPreset)preset {
    MGFanPreset p = (preset >= 0 && preset < MGFanPresetCount) ? preset : MGFanPresetBalanced;
    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
        _curve[i] = kMGFanPresets[p][i];
    }
}

- (NSInteger)matchedPresetIndex {
    for (NSInteger p = 0; p < MGFanPresetCount; p++) {
        BOOL match = YES;
        for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
            if (fabs(_curve[i].temperature - kMGFanPresets[p][i].temperature) > 0.5 ||
                fabs(_curve[i].percent - kMGFanPresets[p][i].percent) > 0.5) {
                match = NO;
                break;
            }
        }
        if (match) return p;
    }
    return -1;
}

+ (NSString *)titleForPreset:(MGFanPreset)preset {
    switch (preset) {
        case MGFanPresetSilent:   return @"静音";
        case MGFanPresetBalanced: return @"均衡";
        case MGFanPresetCooling:  return @"游戏散热";
        case MGFanPresetTurbo:    return @"激进";
        default: return @"均衡";
    }
}

- (MGFanCurvePoint)curvePointAtIndex:(NSInteger)index {
    if (index < 0 || index >= kMGFanCurvePoints) return (MGFanCurvePoint){50, 50};
    return _curve[index];
}

- (void)setCurvePoint:(MGFanCurvePoint)pt atIndex:(NSInteger)index commit:(BOOL)commit {
    if (index < 0 || index >= kMGFanCurvePoints) return;
    double loT = (index > 0) ? (_curve[index - 1].temperature + 2.0) : 35.0;
    double hiT = (index < kMGFanCurvePoints - 1) ? (_curve[index + 1].temperature - 2.0) : 100.0;
    _curve[index].temperature = fmax(loT, fmin(hiT, round(pt.temperature)));
    _curve[index].percent = fmax(0.0, fmin(100.0, round(pt.percent / 5.0) * 5.0));
    if (commit) {
        [self saveCurveToDefaults];
        if (_mode == MGFanModeCurve) {
            if (_hasSmoothedTemp) {
                _controlTemp = _smoothedTemp;
                _coolDownSince = 0;
            }
            [self applyControlAsync];
        }
    }
}

- (void)applyPreset:(MGFanPreset)preset {
    [self setDefaultPresetPoints:preset];
    [self saveCurveToDefaults];
    if (_mode == MGFanModeCurve) {
        if (_hasSmoothedTemp) {
            _controlTemp = _smoothedTemp;
            _coolDownSince = 0;
        }
        [self applyControlAsync];
    }
    if (self.onStateUpdated) self.onStateUpdated();
}

- (double)curvePercentForTemperature:(double)temp {
    if (isnan(temp)) return 0;
    if (temp <= _curve[0].temperature) return _curve[0].percent;
    if (temp >= _curve[kMGFanCurvePoints - 1].temperature) return _curve[kMGFanCurvePoints - 1].percent;
    for (NSInteger i = 0; i < kMGFanCurvePoints - 1; i++) {
        MGFanCurvePoint a = _curve[i], b = _curve[i + 1];
        if (temp >= a.temperature && temp <= b.temperature) {
            double span = b.temperature - a.temperature;
            if (span <= 0.001) return b.percent;
            double r = (temp - a.temperature) / span;
            return fmax(0.0, fmin(100.0, a.percent + (b.percent - a.percent) * r));
        }
    }
    return _curve[kMGFanCurvePoints - 1].percent;
}

- (void)setMode:(MGFanMode)mode {
    if (_mode == mode) return;
    _mode = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:kMGFanModePref];
    if (mode == MGFanModeCurve && _hasSmoothedTemp) {
        _controlTemp = _smoothedTemp;
        _coolDownSince = 0;
    }
    [self applyControlAsync];
}

- (void)applyManualPercent:(double)percent {
    _manualPercent = fmax(0.0, fmin(100.0, round(percent)));
    [[NSUserDefaults standardUserDefaults] setDouble:_manualPercent forKey:kMGFanManualPref];
    if (_mode == MGFanModeManual) {
        [self applyControlAsync];
    }
}

#pragma mark - Helper Unix Socket IPC

- (BOOL)sendHelperJSON:(NSDictionary *)req errorOut:(NSString **)errOut {
    if (access(kMGFanSocketPath.UTF8String, F_OK) != 0) {
        if (errOut) *errOut = @"未安装或未启动调速助手";
        return NO;
    }

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        if (errOut) *errOut = @"创建 Socket 失败";
        return NO;
    }

    struct timeval tv = { .tv_sec = 4, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, kMGFanSocketPath.UTF8String, sizeof(addr.sun_path) - 1);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        if (errOut) *errOut = @"无法连接调速助手";
        return NO;
    }

    NSError *jerr = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:req options:0 error:&jerr];
    if (!json) { close(fd); return NO; }
    NSMutableData *payload = [json mutableCopy];
    uint8_t nl = '\n';
    [payload appendBytes:&nl length:1];

    ssize_t w = write(fd, payload.bytes, payload.length);
    if (w != (ssize_t)payload.length) {
        close(fd);
        if (errOut) *errOut = @"发送调速指令失败";
        return NO;
    }

    NSMutableData *respData = [NSMutableData data];
    uint8_t buf[512];
    ssize_t n;
    while ((n = read(fd, buf, sizeof(buf))) > 0) {
        [respData appendBytes:buf length:(NSUInteger)n];
        if (memchr(buf, '\n', (size_t)n) || respData.length > 4096) break;
    }
    close(fd);

    if (respData.length == 0) {
        if (errOut) *errOut = @"调速助手无响应";
        return NO;
    }

    NSDictionary *resp = [NSJSONSerialization JSONObjectWithData:respData options:0 error:nil];
    if (![resp isKindOfClass:[NSDictionary class]] || ![resp[@"ok"] boolValue]) {
        if (errOut) *errOut = [resp[@"message"] isKindOfClass:[NSString class]] ? resp[@"message"] : @"调速助手拒绝执行";
        return NO;
    }
    return YES;
}

#pragma mark - SMC 采样与控制主循环

- (MGFanState *)readFanHardwareWithTemp:(double)socTemp controlTemp:(double)controlTemp {
    if (!MGSMCIsOpen()) MGSMCOpen();

    if (!_boundsCached) {
        double fnum = 0;
        if (MGSMCReadNamed("FNum", &fnum) && isfinite(fnum) && fnum >= 0) {
            _cachedFanCount = (NSInteger)fmin(8.0, fnum);
        } else {
            _cachedFanCount = 0;
        }
        double mn = 1000, mx = 4900;
        if (MGSMCReadNamed("F0Mn", &mn) && isfinite(mn) && mn > 0) _cachedMinRPM = mn;
        else _cachedMinRPM = 1000;
        if (MGSMCReadNamed("F0Mx", &mx) && isfinite(mx) && mx > _cachedMinRPM) _cachedMaxRPM = mx;
        else _cachedMaxRPM = 4900;

        _cachedFanName = @"主系统风扇";
        _boundsCached = YES;
    }

    MGFanState *st = [[MGFanState alloc] init];
    st.fanCount = _cachedFanCount;
    st.fanName = _cachedFanName ?: @"主系统风扇";
    st.minRPM = _cachedMinRPM;
    st.maxRPM = _cachedMaxRPM;
    st.socTemp = socTemp;
    st.controlTemp = controlTemp;

    if (_cachedFanCount > 0) {
        double ac = 0, tg = 0, md = 0;
        if (MGSMCReadNamed("F0Ac", &ac) && isfinite(ac)) st.currentRPM = ac;
        if (MGSMCReadNamed("F0Tg", &tg) && isfinite(tg)) st.targetRPM = tg;
        else st.targetRPM = st.currentRPM;
        if (MGSMCReadNamed("F0Md", &md) && isfinite(md)) st.hardwareMode = (NSInteger)llround(md);
    }
    return st;
}

/// 仅在 _ioQueue 上调用：按时间斜率限制转速步进，避免风扇骤升骤降
- (double)rampedRPMToward:(double)desiredRPM
                    state:(MGFanState *)st
              controlTemp:(double)controlTemp
                      now:(NSTimeInterval)now {
    double baseRPM = (_hasWrittenRPM && st.hardwareMode == 1)
        ? _lastWrittenRPM
        : (st.currentRPM > 0 ? st.currentRPM : desiredRPM);
    double rampDt = (_lastRampAt > 0) ? fmax(0.5, fmin(2.5, now - _lastRampAt)) : 1.5;

    // 常规加速 +140 RPM/s（>=80°C 高负载加快到 +280 RPM/s），减速更轻柔 -85 RPM/s
    double maxUpStep   = (controlTemp >= 80.0 ? 280.0 : 140.0) * rampDt;
    double maxDownStep = 85.0 * rampDt;

    double diff = desiredRPM - baseRPM;
    double cmdRPM = desiredRPM;
    if (diff > maxUpStep) {
        cmdRPM = baseRPM + maxUpStep;
    } else if (diff < -maxDownStep) {
        cmdRPM = baseRPM - maxDownStep;
    }
    return fmax(st.minRPM, fmin(st.maxRPM, round(cmdRPM)));
}

- (void)tickWithSOCTemp:(double)socTemp peakTemp:(double)peakTemp panelVisible:(BOOL)panelVisible {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

    // 每帧都在主线程更新热惯性 EMA 与降温滞回（极低开销），保证平滑与面板开关状态无关
    if (!isnan(socTemp) && isfinite(socTemp)) {
        if (!_hasSmoothedTemp) {
            _smoothedTemp = socTemp;
            _controlTemp = socTemp;
            _hasSmoothedTemp = YES;
            _coolDownSince = 0;
        } else {
            double dt = (_lastTempSampleAt > 0) ? fmax(0.2, fmin(10.0, now - _lastTempSampleAt)) : 1.0;
            // 单帧跳变限幅，过滤瞬时传感器毛刺
            double rawDelta = socTemp - _smoothedTemp;
            double clampedDelta = fmax(-6.0, fmin(8.0, rawDelta));
            double targetT = _smoothedTemp + clampedDelta;
            // 非对称一阶低通（EMA）：升温时间常数 6s，降温时间常数 14s
            double tau = (targetT >= _smoothedTemp) ? 6.0 : 14.0;
            double alpha = 1.0 - exp(-dt / tau);
            _smoothedTemp += alpha * (targetT - _smoothedTemp);

            // 非对称降温滞回：升温紧跟平滑温度；降温需持续低 >= 1.5°C 满 4 秒后缓慢跟降
            if (_smoothedTemp >= _controlTemp) {
                _controlTemp = _smoothedTemp;
                _coolDownSince = 0;
            } else if ((_controlTemp - _smoothedTemp) >= 1.5) {
                if (_coolDownSince <= 0) {
                    _coolDownSince = now;
                } else if ((now - _coolDownSince) >= 4.0) {
                    double stepAlpha = 1.0 - exp(-dt / 8.0);
                    _controlTemp += stepAlpha * (_smoothedTemp - _controlTemp);
                }
            } else {
                _coolDownSince = 0;
            }
        }
        _lastTempSampleAt = now;
    }

    if (!isnan(peakTemp) && isfinite(peakTemp) && peakTemp >= 98.0) {
        _highPeakStreak++;
    } else {
        _highPeakStreak = 0;
    }

    // 节流：面板未打开且处于自动模式时 5s 采一次；曲线模式 2.5s；面板可见 1.5s
    NSTimeInterval minGap = panelVisible ? 1.5 : ((_mode == MGFanModeCurve) ? 2.5 : 5.0);
    if (_lastTickAt > 0 && (now - _lastTickAt) < minGap) {
        return;
    }
    _lastTickAt = now;

    MGFanMode curMode = _mode;
    double curManualPct = _manualPercent;
    double displayTemp = _hasSmoothedTemp ? _smoothedTemp : socTemp;
    double effTemp = _hasSmoothedTemp ? _controlTemp : socTemp;
    double curvePct = !isnan(effTemp) ? [self curvePercentForTemperature:effTemp] : 0.0;
    BOOL isEmergency = (curMode != MGFanModeAuto) &&
                       ((!isnan(effTemp) && effTemp >= 95.0) || _highPeakStreak >= 2);

    BOOL shouldProbe = panelVisible || (curMode != MGFanModeAuto) || (now - _lastHelperProbeAt > 25.0);
    if (shouldProbe) _lastHelperProbeAt = now;

    dispatch_async(_ioQueue, ^{
        MGFanState *st = [self readFanHardwareWithTemp:displayTemp controlTemp:effTemp];
        NSString *errMsg = nil;
        BOOL helperOK = self->_helperConnectedCached;

        if (shouldProbe) {
            helperOK = [self sendHelperJSON:@{@"action": @"heartbeat"} errorOut:nil];
            self->_helperConnectedCached = helperOK;
        }
        st.helperConnected = helperOK;

        if (helperOK && st.fanCount > 0) {
            if (isEmergency) {
                [self sendHelperJSON:@{@"action": @"setAuto"} errorOut:nil];
                self->_hasWrittenRPM = NO;
                self->_lastRampAt = 0;
                st.emergencyOverride = YES;
                st.statusMessage = @"SoC 温度 ≥ 95°C，已交还系统满速保护";
            } else if (curMode == MGFanModeManual) {
                double target = [st rpmForPercent:curManualPct];
                if (!self->_hasWrittenRPM || fabs(self->_lastWrittenRPM - target) >= 50.0 || st.hardwareMode != 1) {
                    if ([self sendHelperJSON:@{@"action": @"setTargetRPM", @"targetRPM": @(target)} errorOut:&errMsg]) {
                        self->_lastWrittenRPM = target;
                        self->_hasWrittenRPM = YES;
                        self->_lastRampAt = now;
                    } else {
                        st.statusMessage = errMsg;
                    }
                }
            } else if (curMode == MGFanModeCurve && !isnan(effTemp)) {
                double desiredRPM = [st rpmForPercent:curvePct];
                double cmdRPM = [self rampedRPMToward:desiredRPM state:st controlTemp:effTemp now:now];
                BOOL reachedGoal = fabs(cmdRPM - desiredRPM) < 1.0 &&
                                   (!self->_hasWrittenRPM || fabs(desiredRPM - self->_lastWrittenRPM) >= 40.0);
                BOOL shouldWrite = !self->_hasWrittenRPM || st.hardwareMode != 1 ||
                                   fabs(cmdRPM - self->_lastWrittenRPM) >= 50.0 || reachedGoal;
                if (shouldWrite) {
                    if ([self sendHelperJSON:@{@"action": @"setTargetRPM", @"targetRPM": @(cmdRPM)} errorOut:&errMsg]) {
                        self->_lastWrittenRPM = cmdRPM;
                        self->_hasWrittenRPM = YES;
                        self->_lastRampAt = now;
                    } else {
                        st.statusMessage = errMsg;
                    }
                }
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_state = st;
            if (self.onStateUpdated) self.onStateUpdated();
        });
    });
}

- (void)applyControlAsync {
    MGFanMode curMode = _mode;
    double curManualPct = _manualPercent;
    double displayTemp = _hasSmoothedTemp ? _smoothedTemp : _state.socTemp;
    double effTemp = _hasSmoothedTemp ? _controlTemp : _state.controlTemp;
    double tForCurve = isnan(effTemp) ? 50.0 : effTemp;
    double curvePct = [self curvePercentForTemperature:tForCurve];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

    dispatch_async(_ioQueue, ^{
        MGFanState *st = [self readFanHardwareWithTemp:displayTemp controlTemp:effTemp];
        NSString *errMsg = nil;
        BOOL ok = NO;
        if (curMode == MGFanModeAuto) {
            ok = [self sendHelperJSON:@{@"action": @"setAuto"} errorOut:&errMsg];
            self->_hasWrittenRPM = NO;
            self->_lastRampAt = 0;
        } else if (curMode == MGFanModeManual) {
            double target = [st rpmForPercent:curManualPct];
            ok = [self sendHelperJSON:@{@"action": @"setTargetRPM", @"targetRPM": @(target)} errorOut:&errMsg];
            if (ok) {
                self->_lastWrittenRPM = target;
                self->_hasWrittenRPM = YES;
                self->_lastRampAt = now;
            }
        } else if (curMode == MGFanModeCurve) {
            // 切换预设或改曲线时先走出第一步平滑斜坡，后续周期继续缓升/缓降到位
            double desiredRPM = [st rpmForPercent:curvePct];
            self->_lastRampAt = 0;
            double cmdRPM = [self rampedRPMToward:desiredRPM state:st controlTemp:tForCurve now:now];
            ok = [self sendHelperJSON:@{@"action": @"setTargetRPM", @"targetRPM": @(cmdRPM)} errorOut:&errMsg];
            if (ok) {
                self->_lastWrittenRPM = cmdRPM;
                self->_hasWrittenRPM = YES;
                self->_lastRampAt = now;
            }
        }
        self->_helperConnectedCached = ok;
        st = [self readFanHardwareWithTemp:displayTemp controlTemp:effTemp];
        st.helperConnected = ok;
        if (!ok) st.statusMessage = errMsg;

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_state = st;
            if (self.onStateUpdated) self.onStateUpdated();
        });
    });
}

- (void)restoreSystemAutoSync {
    if (_mode == MGFanModeAuto) return;
    [self sendHelperJSON:@{@"action": @"setAuto"} errorOut:nil];
}

- (void)openHelperInstaller {
    NSURL *url = [[NSBundle mainBundle] URLForResource:@"install_fan_helper" withExtension:@"command"];
    if (url) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

@end
