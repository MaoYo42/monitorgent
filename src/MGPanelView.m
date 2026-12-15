//
//  MGPanelView.m
//  MonitorGent
//
//  面板是手绘布局：一条自顶向下的游标走完，draw = NO 时只算高度。
//  五页：概览（功率/温度/CPU）、内存（环+分段+分页+进程）、电池、I/O（网络/磁盘）、传感器。
//  每张卡的高度在块首用常量算出，卡片底色必须先画，再画内容。
//

#import "MGPanelViewInternal.h"
#include <math.h>

@implementation MGPanelView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _powerHistory = @[];
        _tempHistory = @[];
        _memoryHistory = @[];
        _cpuUserHistory = @[];
        _cpuSystemHistory = @[];
        _netDownHistory = @[];
        _netUpHistory = @[];
        _diskReadHistory = @[];
        _diskWriteHistory = @[];
        _refreshText = @"1.0s";
        _page = MGPageOverview;
        _eased = [NSMutableDictionary dictionary];
        _cardRects = [NSMutableDictionary dictionary];
        _cardTints = [NSMutableDictionary dictionary];
        _hoverDetailT = 0;
        _reveal = 1;
        _pageReveal = 1;
        _hoverTab = -1;
        _hasMouse = NO;
        _scrollPhase = 1;
        _pillReady = NO;
        _heroT = 1;
        _refreshInterval = 1.0;
        _maxHeight = 0;
        _tempRowLimit = 20;
        _cpuRowLimit = 6;
        _glassEnabled = YES;
        _fanDragPointIndex = -1;
        self.wantsLayer = YES;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

+ (CGFloat)panelWidth { return kMGWidth; }

- (NSSize)fittingSizeForSnapshot:(MGSnapshot *)snapshot {
    _tempRowLimit = 20;
    _cpuRowLimit = 6;
    CGFloat h = [self layoutPanel:CGRectMake(0, 0, kMGWidth, 0) snapshot:snapshot draw:NO];
    // 面板太高时 AppKit 会把 popover 整体上移，顶部页签被菜单栏吃掉。
    // 先压缩「逐点温度」行数，再压缩「CPU 占用排行」行数，直到能放进屏幕可见区；页签永远留在最上面。
    if (self.maxHeight > 0) {
        while (h > self.maxHeight) {
            if (_tempRowLimit > 4) {
                _tempRowLimit -= 2;
            } else if (_cpuRowLimit > 1) {
                _cpuRowLimit -= 1;
            } else {
                break;
            }
            h = [self layoutPanel:CGRectMake(0, 0, kMGWidth, 0) snapshot:snapshot draw:NO];
        }
    }
    return NSMakeSize(kMGWidth, h);
}

- (void)setSnapshot:(MGSnapshot *)snapshot {
    _snapshot = snapshot;
    _scrollPhase = 0;   // 新样本到达：趋势图重新从右往左滑

    if (snapshot && !isnan(snapshot.power.wallW)) {
        double v = snapshot.power.wallW;
        if (!_heroReady) {
            _heroPrev = v;
            _heroCur = v;
            _heroT = 1;
            _heroReady = YES;
        } else if (fabs(v - _heroCur) > 0.02) {
            _heroPrev = _heroCur;
            _heroCur = v;
            _heroT = 0;
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)setPowerHistory:(NSArray<NSNumber *> *)v     { _powerHistory = [v copy];      [self setNeedsDisplay:YES]; }
- (void)setTempHistory:(NSArray<NSNumber *> *)v      { _tempHistory = [v copy];       [self setNeedsDisplay:YES]; }
- (void)setMemoryHistory:(NSArray<NSNumber *> *)v    { _memoryHistory = [v copy];     [self setNeedsDisplay:YES]; }
- (void)setCpuUserHistory:(NSArray<NSNumber *> *)v    { _cpuUserHistory = [v copy];    [self setNeedsDisplay:YES]; }
- (void)setCpuSystemHistory:(NSArray<NSNumber *> *)v  { _cpuSystemHistory = [v copy];  [self setNeedsDisplay:YES]; }
- (void)setNetDownHistory:(NSArray<NSNumber *> *)v   { _netDownHistory = [v copy];    [self setNeedsDisplay:YES]; }
- (void)setNetUpHistory:(NSArray<NSNumber *> *)v     { _netUpHistory = [v copy];      [self setNeedsDisplay:YES]; }
- (void)setDiskReadHistory:(NSArray<NSNumber *> *)v  { _diskReadHistory = [v copy];   [self setNeedsDisplay:YES]; }
- (void)setDiskWriteHistory:(NSArray<NSNumber *> *)v { _diskWriteHistory = [v copy];  [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    if (_glassEnabled) {
        // 玻璃：底色交给 NSPopover 的毛玻璃材质，这里叠一整层液态玻璃光效。
        // 离屏预览没有真实毛玻璃，用 renderBackdrop 铺一层与 solid 同款的不透明渐变，
        // 保证底色正确（直接 setFill + NSRectFill 在翻转离屏上下文里不生效）。
        if (_renderBackdrop) {
            static NSGradient *fakeDark, *fakeLight;
            static dispatch_once_t fakeOnce;
            dispatch_once(&fakeOnce, ^{
                fakeDark = [[NSGradient alloc] initWithStartingColor:
                            [NSColor colorWithSRGBRed:0.16 green:0.16 blue:0.19 alpha:1.0]
                                                        endingColor:
                            [NSColor colorWithSRGBRed:0.22 green:0.22 blue:0.26 alpha:1.0]];
                fakeLight = [[NSGradient alloc] initWithStartingColor:
                             [NSColor colorWithSRGBRed:0.94 green:0.94 blue:0.97 alpha:1.0]
                                                          endingColor:
                             [NSColor colorWithSRGBRed:0.90 green:0.90 blue:0.94 alpha:1.0]];
            });
            NSColor *rgb = [_renderBackdrop colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
            BOOL d = (rgb.redComponent * 0.299 + rgb.greenComponent * 0.587
                      + rgb.blueComponent * 0.114) < 0.5;
            [(d ? fakeDark : fakeLight) drawInRect:self.bounds angle:-90];
        }

        BOOL dark = NO;
        if (_renderBackdrop) {
            // 离屏：按假底亮度推断，避免白色高光叠在深色底上变成一片白
            NSColor *rgb = [_renderBackdrop colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
            CGFloat lum = rgb.redComponent * 0.299 + rgb.greenComponent * 0.587
                        + rgb.blueComponent * 0.114;
            dark = lum < 0.5;
        } else {
            NSString *match = [self.effectiveAppearance bestMatchFromAppearancesWithNames:
                               @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
            dark = [match isEqualToString:NSAppearanceNameDarkAqua];
        }
        MGDrawLiquidGlass(self.bounds, _specPoint, _hasMouse, _pulse, dark);
    } else {
        // 实心：铺不透明底色。深色走接近纯黑（卡片 #1C1C1E 才能立起来），
        // 浅色走系统 grouped 背景。不用半透明材质，避免壁纸亮部透上来形成脏斑。
        static NSColor *top, *bottom;
        static NSGradient *bg;
        static dispatch_once_t bgOnce;
        dispatch_once(&bgOnce, ^{
            top = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
                BOOL dark = [[a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
                             isEqualToString:NSAppearanceNameDarkAqua];
                return dark ? [NSColor colorWithSRGBRed:0.070 green:0.070 blue:0.075 alpha:1.0]
                            : [NSColor colorWithSRGBRed:0.949 green:0.949 blue:0.961 alpha:1.0];
            }];
            bottom = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
                BOOL dark = [[a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
                             isEqualToString:NSAppearanceNameDarkAqua];
                return dark ? [NSColor colorWithSRGBRed:0.043 green:0.043 blue:0.047 alpha:1.0]
                            : [NSColor colorWithSRGBRed:0.929 green:0.929 blue:0.945 alpha:1.0];
            }];
            bg = [[NSGradient alloc] initWithStartingColor:top endingColor:bottom];
        });
        [bg drawInRect:self.bounds angle:-90];
    }

    MGSnapshot *eased = [self easedSnapshot];
    // 缓出曲线：开头快、收尾稳，比线性更有质感
    CGFloat rv = 1 - powf(1 - _reveal, 3);
    CGFloat pv = 1 - powf(1 - _pageReveal, 3);
    CGFloat alpha = _animating ? (rv * pv) : 1.0;
    CGFloat dy = _animating ? ((1 - rv) * 9 + (1 - pv) * 7) : 0;


    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(ctx);
    CGContextSetAlpha(ctx, MAX(0.02, alpha));
    if (fabs(dy) > 0.01) CGContextTranslateCTM(ctx, 0, dy);

    gMGRingSweep = _animating ? pv : 1.0;
    // 诊断用：离屏渲染时可用 MG_RENDER_PULSE / MG_RENDER_SCROLL 固定相位，
    // 便于把「随脉冲变化」的像素与「随数据变化」的像素区分开。
    const char *dbgPulse = getenv("MG_RENDER_PULSE");
    const char *dbgScroll = getenv("MG_RENDER_SCROLL");
    gMGPulse = dbgPulse ? atof(dbgPulse) : (_animating ? _pulse : 1.0);
    gMGScrollPhase = dbgScroll ? atof(dbgScroll) : (_animating ? _scrollPhase : 1.0);
    [self layoutPanel:self.bounds snapshot:eased draw:YES];
    gMGRingSweep = 1.0;
    gMGScrollPhase = 1.0;

    CGContextRestoreGState(ctx);
}

#pragma mark - 动效

/// 指数缓动：每帧向目标靠拢 k，差值足够小时直接吸附，避免永远逼近
static double MGEaseTo(NSMutableDictionary *store, NSString *key, double target, double k) {
    if (isnan(target)) return target;
    NSNumber *cur = store[key];
    if (!cur) { store[key] = @(target); return target; }
    double v = cur.doubleValue;
    double next = v + (target - v) * k;
    if (fabs(target - next) < 1e-3 * MAX(1.0, fabs(target)) * 0.01) next = target;
    store[key] = @(next);
    return next;
}

#define MG_EASE(field, expr) MGEaseTo(_eased, field, (expr), 0.22)

/// 把数值缓动后的副本交给绘制，避免每处 layout 都写一遍插值
- (MGSnapshot *)easedSnapshot {
    MGSnapshot *src = _snapshot;
    if (!src || !_animating) return src;

    MGSnapshot *d = [[MGSnapshot alloc] init];
    d.chipName = src.chipName;
    d.hasBattery = src.hasBattery;
    d.coreUsage = src.coreUsage;
    d.coreUser = src.coreUser;
    d.coreSystem = src.coreSystem;
    d.topProcesses = src.topProcesses;
    d.topCPUProcesses = src.topCPUProcesses;
    d.volumes = src.volumes;
    d.tempReadings = src.tempReadings;
    d.tempStats = src.tempStats;
    d.osVersion = src.osVersion;
    d.uptimeSeconds = src.uptimeSeconds;
    d.load1 = src.load1;
    d.load5 = src.load5;
    d.load15 = src.load15;
    d.processCount = src.processCount;
    d.kernelVersion = src.kernelVersion;
    d.modelIdentifier = src.modelIdentifier;
    d.adapterWatts = src.adapterWatts;
    d.adapterMaxWatts = src.adapterMaxWatts;
    d.adapterDesc = src.adapterDesc;
    d.publicIP = src.publicIP;
    d.publicIPCountry = src.publicIPCountry;
    d.wifiSSID = src.wifiSSID;
    d.localIP = src.localIP;
    d.pingLoss = src.pingLoss;
    d.gpuCoreCount = src.gpuCoreCount;
    d.displayHz = src.displayHz;
    d.diskTotal = src.diskTotal;
    d.diskFree = src.diskFree;
    d.gpuMemUsed = src.gpuMemUsed;
    d.gpuMemAllocated = src.gpuMemAllocated;

    MGPower p = src.power;
    p.wallW       = MG_EASE(@"wallW", p.wallW);
    p.systemLoadW = MG_EASE(@"systemLoad", p.systemLoadW);
    p.batteryW    = MG_EASE(@"batteryW", p.batteryW);
    p.cpuW        = MG_EASE(@"cpuW", p.cpuW);
    p.gpuW        = MG_EASE(@"gpuW", p.gpuW);
    p.aneW        = MG_EASE(@"aneW", p.aneW);
    p.dramW       = MG_EASE(@"dramW", p.dramW);
    p.socW        = MG_EASE(@"socW", p.socW);
    p.adapterV    = MG_EASE(@"adapterV", p.adapterV);
    p.adapterA    = MG_EASE(@"adapterA", p.adapterA);
    d.power = p;

    MGTemps t = src.temps;
    t.cpuP     = MG_EASE(@"tempP", t.cpuP);
    t.cpuE     = MG_EASE(@"tempE", t.cpuE);
    t.gpu      = MG_EASE(@"tempG", t.gpu);
    t.battery  = MG_EASE(@"tempB", t.battery);
    t.ssd      = MG_EASE(@"tempS", t.ssd);
    t.memoryIO = MG_EASE(@"tempM", t.memoryIO);
    d.temps = t;

    MGMemory m = src.memory;
    if (m.total > 0) {
        double used = MG_EASE(@"memUsed", (double)m.used);
        m.used = (uint64_t)MAX(0.0, used);
        m.available = m.total > m.used ? m.total - m.used : 0;
    }
    m.pressurePct = MG_EASE(@"memPressure", m.pressurePct);
    d.memory = m;

    MGBattery b = src.battery;
    b.percent      = (int)lround(MG_EASE(@"battPct", (double)b.percent));
    b.temperatureC = MG_EASE(@"battTemp", b.temperatureC);
    b.healthPercent = MG_EASE(@"battHealth", b.healthPercent);
    b.watts        = MG_EASE(@"battW", b.watts);
    b.voltage      = MG_EASE(@"battV", b.voltage);
    d.battery = b;

    MGCPULoad c = src.cpu;
    c.total  = MG_EASE(@"cpuTotal", c.total);
    c.user   = MG_EASE(@"cpuUser", c.user);
    c.system = MG_EASE(@"cpuSystem", c.system);
    d.cpu = c;

    d.gpuUtil = MG_EASE(@"gpuUtil", src.gpuUtil);
    d.cpuFreqPMHz = MG_EASE(@"freqP", src.cpuFreqPMHz);
    d.cpuFreqEMHz = MG_EASE(@"freqE", src.cpuFreqEMHz);
    d.cpuFreqPMaxMHz = src.cpuFreqPMaxMHz;
    d.cpuFreqEMaxMHz = src.cpuFreqEMaxMHz;

    MGNetIO n = src.net;
    n.downBps = MG_EASE(@"netDown", n.downBps);
    n.upBps   = MG_EASE(@"netUp", n.upBps);
    d.net = n;

    MGDiskIO k = src.disk;
    k.readBps  = MG_EASE(@"diskRead", k.readBps);
    k.writeBps = MG_EASE(@"diskWrite", k.writeBps);
    d.disk = k;

    d.paging = src.paging;
    d.pingMs = MG_EASE(@"ping", src.pingMs);
    return d;
}

- (void)setAnimating:(BOOL)animating {
    if (getenv("MG_DEBUG_ANIM")) fprintf(stderr, "[anim] setAnimating %d\n", (int)animating);
    _animating = animating;
    if (animating) {
        _reveal = 0;
        _pageReveal = 1;
        _lastTick = 0;
        // 每次弹出都从「没有悬停」开始：上一次关窗时鼠标可能停在某张卡上，
        // 不清理的话重开面板会看到一张凭空展开的卡。
        BOOL hadHover = (_hoverCardKey != nil);
        _hoverCardKey = nil;
        _hoverDetailT = 0;
        [_eased removeAllObjects];   // 首帧直接对齐真实值，只做淡入不做数字滚动
        [self startAnimDriver];
        if (hadHover && self.onLayoutChanged) self.onLayoutChanged();
    } else {
        [self stopAnimDriver];
        _reveal = 1;
        _pageReveal = 1;
        [self setNeedsDisplay:YES];
    }
}

/// 显示器真实刷新率。NSScreen.maximumFramesPerSecond 在部分场景返回 0，
/// 所以以主显示器的实际显示模式为准。
static NSInteger MGMaxFPS(void) {
    CGDirectDisplayID did = CGMainDisplayID();
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
    if (mode) {
        double hz = CGDisplayModeGetRefreshRate(mode);
        CFRelease(mode);
        if (hz > 30) return (NSInteger)lround(hz);
    }
    NSInteger f = (NSInteger)NSScreen.mainScreen.maximumFramesPerSecond;
    return f > 30 ? f : 60;
}

/// 动画驱动：优先 CADisplayLink（跟着屏幕刷新走，不会像 NSTimer 那样抖），
/// 老系统退回 60fps 定时器。
- (void)startAnimDriver {
    if (_displayLink || _animTimer) return;

    if (@available(macOS 14.0, *)) {
        if ([self respondsToSelector:@selector(displayLinkWithTarget:selector:)]) {
            CADisplayLink *link = [self displayLinkWithTarget:self selector:@selector(displayLinkFired:)];
            // 上限跟着显示器来：120Hz 屏就跑到 120，但常驻动效只给 60
            NSInteger maxFPS = MGMaxFPS();
            link.preferredFrameRateRange = CAFrameRateRangeMake(30, (float)maxFPS, (float)maxFPS);
            [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            _displayLink = link;
            return;
        }
    }

    _animTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0
                                         target:self
                                       selector:@selector(animTick)
                                       userInfo:nil
                                        repeats:YES];
    _animTimer.tolerance = 0.001;
    [NSRunLoop.mainRunLoop addTimer:_animTimer forMode:NSRunLoopCommonModes];
}

- (void)stopAnimDriver {
    if (_displayLink) {
        id link = _displayLink;
        [link invalidate];      // 用 id 发消息，避开 14.0 可用性标注
        _displayLink = nil;
    }
    if (_animTimer) {
        [_animTimer invalidate];
        _animTimer = nil;
    }
}

- (void)displayLinkFired:(id)sender {
    if (@available(macOS 14.0, *)) {
        CADisplayLink *link = (CADisplayLink *)sender;
        // 面板可见时跟满显示器刷新率，入场与常驻都不降帧
        NSInteger maxFPS = MGMaxFPS();
        float target = (float)maxFPS;   // 先测满帧是否稳，稳就一直跑满
        if (fabs(link.preferredFrameRateRange.maximum - target) > 0.5) {
            link.preferredFrameRateRange = CAFrameRateRangeMake(30, (float)maxFPS, target);
        }
    }
    [self animTick];
}

- (void)animTick {
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat dt = (_lastTick > 0) ? (CGFloat)(now - _lastTick) : (CGFloat)(1.0 / 60.0);
    _lastTick = now;
    if (dt > 0.1) dt = 0.1;
    if (dt < 0.001) dt = 0.001;

    BOOL entering = (_reveal < 1 || _pageReveal < 1 || _heroT < 1 || fabs(_slideDir) > 0);

    // 趋势图：一个刷新周期内从右滑到左，几乎全程都在动
    CGFloat cycle = MAX(0.3, _refreshInterval);
    if (_scrollPhase < 1) _scrollPhase = MIN(1, _scrollPhase + dt / cycle);

    // 页签指示器：弹簧带一点过冲，切页更有手感
    if (_pillReady) {
        CGFloat target = _tabRects[_page].origin.x + 3;
        CGFloat k = 520, damp = 30;
        _pillV += (target - _pillX) * k * dt - _pillV * damp * dt;
        _pillX += _pillV * dt;
        if (fabs(target - _pillX) < 0.15 && fabs(_pillV) < 1.5) {
            _pillX = target;
            _pillV = 0;
        }
    }

    if (_hasMouse) {
        _specPoint.x += (_mousePoint.x - _specPoint.x) * MIN(1.0, dt * 12);
        _specPoint.y += (_mousePoint.y - _specPoint.y) * MIN(1.0, dt * 12);
    }

    if (_heroT < 1) _heroT = MIN(1, _heroT + dt / 0.26);
    // 悬停详情淡入（高度是瞬间变的，只有内容做淡入，避免 popover 逐帧改尺寸发抖）
    if (_hoverCardKey && _hoverDetailT < 1) {
        _hoverDetailT = MIN(1, _hoverDetailT + dt / 0.12);
        entering = YES;
    }
    if (_reveal < 1) _reveal = MIN(1, _reveal + dt / 0.42);
    if (_pageReveal < 1) _pageReveal = MIN(1, _pageReveal + dt / 0.22);
    _pulse = fmodf(_pulse + (CGFloat)(dt / 1.4), 1.0f);
    if (_pillReady && (_pillV != 0 || fabs(_pillX - (_tabRects[_page].origin.x + 3)) > 0.3)) entering = YES;

    static int dbgOn = -1;
    if (dbgOn < 0) dbgOn = (getenv("MG_DEBUG_ANIM") != NULL) ? 1 : 0;
    if (dbgOn) {
        static int dbg = 0;
        static double sumDt = 0, maxDt = 0;
        static int longFrames = 0;
        sumDt += dt; if (dt > maxDt) maxDt = dt;
        if (dt > 0.034) longFrames++;          // 超过 34ms 视为掉帧（低于 30fps）
        if (++dbg % 120 == 0) {
            fprintf(stderr, "[anim] 帧率≈%.0ffps  最大间隔%.1fms  掉帧%d/%d\n",
                    sumDt > 0 ? 120.0 / sumDt : 0, maxDt * 1000, longFrames, 120);
            sumDt = 0; maxDt = 0; longFrames = 0;
        }
    }

    // 入场/切页/弹簧阶段跑 60fps；常驻的流光与滚动 30fps 足够，省一半重绘
    if (!entering) {
        _idleTick++;
        if (_idleTick % 2) return;
    } else {
        _idleTick = 0;
    }
    [self setNeedsDisplay:YES];
}

#pragma mark - 悬停

#pragma mark 卡片悬停展开

/// 详情行高与间距。行数固定（每张卡自己定），所以展开高度是常量，
/// 布局两次（draw:NO/YES）结果一致，popover 尺寸不会抖。
static const CGFloat kMGDetailRowH = 17;
static const CGFloat kMGDetailPad  = 9;     // 分隔线以上的留白

- (BOOL)isCardHovered:(NSString *)key {
    return _hoverCardKey && [_hoverCardKey isEqualToString:key];
}

/// 悬停时要给卡片多加的高度；未悬停返回 0。rows = 详情单元格数（2 列排布）
- (CGFloat)hoverExtraForCard:(NSString *)key cells:(NSInteger)cells {
    if (cells <= 0 || ![self isCardHovered:key]) return 0;
    NSInteger lines = (cells + 1) / 2;
    return kMGDetailPad + lines * kMGDetailRowH;
}

/// 记下卡片真实矩形，mouseMoved 用它做命中测试
- (void)registerCard:(NSString *)key rect:(NSRect)rect tint:(NSColor *)tint {
    _cardRects[key] = [NSValue valueWithRect:rect];
    _cardTints[key] = tint;
}

/// 2 列 × N 行的详情表：左 label 灰、右 value 亮；上面一条细分隔线
- (void)drawDetailCells:(NSArray<NSArray *> *)cells
                 bottom:(CGFloat)bottom
                    x0:(CGFloat)x0
                 width:(CGFloat)w
                 alpha:(CGFloat)alpha {
    if (cells.count == 0 || alpha <= 0.01) return;
    NSInteger lines = (cells.count + 1) / 2;
    CGFloat top = bottom - lines * kMGDetailRowH;

    // 分隔线：给展开内容一个明确的起点，不然像卡片里凭空多了一行字
    NSColor *sep = [MGDivider() colorWithAlphaComponent:0.9 * alpha];
    [sep setFill];
    NSRectFill(NSMakeRect(x0, top - kMGDetailPad + 2, w, 1));

    CGFloat halfW = w / 2;
    NSColor *labelC = [MGTertiary() colorWithAlphaComponent:alpha];
    NSColor *valueC = [MGSecondary() colorWithAlphaComponent:alpha];
    const CGFloat labelW = 62;     // 标签独占的宽度，值再长也只会被截断，不会压到标签上
    for (NSUInteger i = 0; i < cells.count; i++) {
        NSArray *cell = cells[i];
        NSInteger col = (NSInteger)(i % 2), line = (NSInteger)(i / 2);
        CGFloat cx = x0 + halfW * col;
        CGFloat cy = top + line * kMGDetailRowH;
        CGFloat cellW = halfW - 12;
        MGDrawText(cell[0], NSMakeRect(cx, cy + 3, labelW, 12), 9.0, labelC,
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
        NSColor *vc = cell.count > 2 ? cell[2] : valueC;
        vc = [vc colorWithAlphaComponent:alpha];
        MGDrawText(cell[1], NSMakeRect(cx + labelW, cy + 1, cellW - labelW, 15), 10.5, vc,
                   NSFontWeightSemibold, NSTextAlignmentRight, YES);
    }
}

/// 悬停卡片描边：一圈 1.3pt 彩色细边 + 很淡的底色，模仿系统「焦点卡片」
static void MGDrawCardHoverRing(NSRect rect, NSColor *tint, CGFloat t) {
    if (t <= 0.01) return;
    NSRect r = NSInsetRect(rect, 0.6, 0.6);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r
                                                     xRadius:kMGRadius - 0.6
                                                      yRadius:kMGRadius - 0.6];
    [[tint colorWithAlphaComponent:0.06 * t] setFill];
    [p fill];
    // 描边对比度按「本色」很难统一：青色/橙色够亮，靛蓝在深色卡片上几乎看不见，
    // 所以统一提亮到 0.62 并且用 1.4pt，浅色主题下也不会过重。
    [[tint colorWithAlphaComponent:0.62 * t] setStroke];
    p.lineWidth = 1.4;
    [p stroke];
}

- (NSString *)cardKeyAtPoint:(NSPoint)p {
    for (NSString *key in _cardRects) {
        if (NSPointInRect(p, _cardRects[key].rectValue)) return key;
    }
    return nil;
}

/// 切换悬停卡片。卡片高度会变，必须通知宿主重设 popover 尺寸（一次性，不逐帧改）。
- (void)setHoverCardKey:(NSString *)key {
    if (key == _hoverCardKey || [key isEqualToString:_hoverCardKey ?: @""]) return;
    _hoverCardKey = [key copy];
    _hoverDetailT = 0;
    if (getenv("MG_DEBUG_HOVER")) {
        NSRect wf = self.window ? self.window.frame : NSZeroRect;
        fprintf(stderr, "[hover] %s  view=(%.0f,%.0f %.0fx%.0f) win=(%.0f,%.0f)\n",
                key ? key.UTF8String : "(none)", self.frame.origin.x, self.frame.origin.y,
                self.frame.size.width, self.frame.size.height, wf.origin.x, wf.origin.y);
    }
    if (key) [[NSCursor pointingHandCursor] set];
    else [[NSCursor arrowCursor] set];
    if (self.onLayoutChanged) self.onLayoutChanged();
    [self setNeedsDisplay:YES];
}

- (void)forceHoverCard:(NSString *)key {
    _hoverCardKey = [key copy];
    _hoverDetailT = 1;
    [self setNeedsDisplay:YES];
}

- (NSRect)cardRectForKey:(NSString *)key {
    NSValue *v = _cardRects[key];
    return v ? v.rectValue : NSZeroRect;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:(NSTrackingMouseMoved |
                                                      NSTrackingMouseEnteredAndExited |
                                                      NSTrackingActiveAlways |
                                                      NSTrackingInVisibleRect)
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _mousePoint = p;
    if (!_hasMouse) { _specPoint = p; _hasMouse = YES; }
    NSInteger tab = -1;
    for (int i = 0; i < MGPageCount; i++) {
        if (NSPointInRect(p, _tabRects[i])) { tab = i; break; }
    }
    if (tab != _hoverTab) {
        _hoverTab = tab;
    }

    // 卡片悬停：命中就摊开详情。矩形来自上一帧布局，坐标与当前帧一致。
    NSString *card = (tab >= 0) ? nil : [self cardKeyAtPoint:p];
    [self setHoverCardKey:card];

    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    _hasMouse = NO;
    if (_hoverTab != -1) {
        _hoverTab = -1;
    }
    // 面板因为展开卡片而改尺寸时，AppKit 有时会在光标其实还落在视图里的时候
    // 补发一次 mouseExited；照着清悬停会出现「展开一下就自己收回去」的闪动。
    // 只有真正离开视图才收。
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p, self.bounds)) {
        [self setHoverCardKey:nil];
    }
    [self setNeedsDisplay:YES];
}

#pragma mark - 交互

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    for (int i = 0; i < MGPageCount; i++) {
        if (NSPointInRect(p, _tabRects[i]) && _page != (MGPage)i) {
            _page = (MGPage)i;
            // 换页后旧卡片的矩形全部失效，别再拿它做命中
            [_cardRects removeAllObjects];
            _hoverCardKey = nil;
            _hoverDetailT = 0;
            [self setNeedsDisplay:YES];
            if (self.onLayoutChanged) self.onLayoutChanged();
            return;
        }
    }

    // 「风扇」页交互
    if (_page == MGPageFan) {
        if ([self handleFanMouseDown:p]) return;
    }

    // 「历史」页的时间范围 chip
    if (_page == MGPageHistory) {
        for (int i = 0; i < MGHistoryRangeCount; i++) {
            if (NSPointInRect(p, _rangeRects[i]) && _historyRange != (MGHistoryRange)i) {
                _historyRange = (MGHistoryRange)i;
                [_cardRects removeAllObjects];
                _hoverCardKey = nil;
                _hoverDetailT = 0;
                [self setNeedsDisplay:YES];
                if (self.onHistoryRangeChanged) self.onHistoryRangeChanged(_historyRange);
                if (self.onLayoutChanged) self.onLayoutChanged();
                return;
            }
        }

        // 「对比上周」开关（只有 7 天档有这一行）
        if (!NSIsEmptyRect(_compareRect) && NSPointInRect(p, _compareRect)) {
            _compareOn = !_compareOn;
            [self setNeedsDisplay:YES];
            if (self.onHistoryCompareChanged) self.onHistoryCompareChanged(_compareOn);
            return;
        }

        // 点曲线卡：在同类指标之间轮换（功率↔CPU 占用、下行↔上行……）
        for (int i = 0; i < 6; i++) {
            if (!NSPointInRect(p, _metricRects[i])) continue;
            int len = 0;
            while (len < 3 && MGHistorySlotMetric(i, len) != MGMetricCount) len++;
            if (len <= 1) return;

            // 找到当前指标在链上的位置，取下一个
            int cur = 0;
            for (int k = 0; k < len; k++) {
                if (MGHistorySlotMetric(i, k) == _slotMetric[i]) { cur = k; break; }
            }
            _slotMetric[i] = MGHistorySlotMetric(i, (cur + 1) % len);
            [self setNeedsDisplay:YES];
            return;
        }

        // 页脚「清空历史」
        if (NSPointInRect(p, _clearRect)) {
            if (self.onClearHistory) self.onClearHistory();
            return;
        }
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (_page == MGPageFan) {
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        [self handleFanMouseDragged:p];
        return;
    }
    [super mouseDragged:event];
}

- (void)mouseUp:(NSEvent *)event {
    if (_page == MGPageFan) {
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        [self handleFanMouseUp:p];
        return;
    }
    [super mouseUp:event];
}

#pragma mark - 布局

- (CGFloat)layoutPanel:(NSRect)bounds snapshot:(MGSnapshot *)s draw:(BOOL)draw {
    const CGFloat x0 = kMGPad;
    const CGFloat cw = bounds.size.width - kMGPad * 2;
    const CGFloat innerW = cw - kMGCardPad * 2;
    CGFloat y = kMGPad;

    // 每帧重建卡片矩形表（悬停命中用）。draw:NO 的那次也要建，否则首帧鼠标没有命中区。
    [_cardRects removeAllObjects];
    [_cardTints removeAllObjects];

    NSColor *primary   = [NSColor labelColor];
    NSColor *tertiary  = MGTertiary();

    // ================= 表头 =================
    {
        CGFloat iconSize = 20;
        if (draw) {
            NSImage *icon = [[NSBundle mainBundle] imageForResource:@"AppIcon"];
            NSRect iconRect = NSMakeRect(x0, y, iconSize, iconSize);
            if (icon) {
                [NSGraphicsContext saveGraphicsState];
                NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:iconRect
                                                                    xRadius:6 yRadius:6];
                [clip addClip];
                [icon drawInRect:iconRect fromRect:NSZeroRect
                       operation:NSCompositingOperationSourceOver fraction:1.0];
                [NSGraphicsContext restoreGraphicsState];
                [MGCardBorder() setStroke];
                clip.lineWidth = 1;
                [clip stroke];
            } else {
                NSBezierPath *block = [NSBezierPath bezierPathWithRoundedRect:iconRect
                                                                     xRadius:5 yRadius:5];
                [MGAccentPower() setFill];
                [block fill];
            }

            MGDrawText(@"MonitorGent", NSMakeRect(x0 + iconSize + 9, y + 2, 200, 17), 13,
                       primary, NSFontWeightSemibold, NSTextAlignmentLeft, NO);

            NSString *chip = s.chipName.length ? s.chipName : @"Mac";
            if (s.memory.total) {
                chip = [NSString stringWithFormat:@"%@ · %.0f GB", chip,
                        s.memory.total / 1073741824.0];
            }
            MGDrawText(chip, NSMakeRect(x0 + cw - 200, y + 4, 200, 15), 10, tertiary,
                       NSFontWeightMedium, NSTextAlignmentRight, NO);
        }
        y += iconSize + 9;
    }

    // ================= 页签 =================
    {
        NSRect track = NSMakeRect(x0, y, cw, kMGTabH);
        if (draw) {
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track xRadius:10 yRadius:10];
            [MGTrackFill() setFill];
            [tp fill];
        }

        NSArray<NSString *> *titles = @[@"概览", @"内存", @"电池", @"I/O", @"传感器", @"风扇", @"历史"];
        CGFloat segW = cw / titles.count;
        for (NSUInteger i = 0; i < titles.count; i++) {
            _tabRects[i] = NSMakeRect(x0 + segW * i, y, segW, kMGTabH);
        }

        if (draw) {
            // 选中指示器用弹簧定位，切页时在几个页签之间滑过去
            CGFloat targetX = _tabRects[_page].origin.x + 3;
            if (!_pillReady) { _pillX = targetX; _pillReady = YES; }

            for (NSUInteger i = 0; i < titles.count; i++) {
                BOOL selected = (_page == (MGPage)i);
                BOOL hovered = (_hoverTab == (NSInteger)i);
                if (!hovered || selected) continue;
                NSRect pill = NSInsetRect(_tabRects[i], 3, 3);
                NSBezierPath *pp = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:8 yRadius:8];
                [MGSelHover() setFill];
                [pp fill];
            }

            NSRect selPill = NSMakeRect(_pillX, y + 3, segW - 6, kMGTabH - 6);
            NSBezierPath *sp = [NSBezierPath bezierPathWithRoundedRect:selPill xRadius:8 yRadius:8];
            NSShadow *shadow = [[NSShadow alloc] init];
            shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.28];
            shadow.shadowBlurRadius = 3;
            shadow.shadowOffset = NSMakeSize(0, 1);
            [NSGraphicsContext saveGraphicsState];
            [shadow set];
            [MGAccentSystemTint() setFill];
            [sp fill];
            [NSGraphicsContext restoreGraphicsState];

            for (NSUInteger i = 0; i < titles.count; i++) {
                BOOL selected = (_page == (MGPage)i);
                NSRect seg = _tabRects[i];
                MGDrawText(titles[i], NSMakeRect(seg.origin.x, y + 6, seg.size.width, 15), 11,
                           selected ? [NSColor labelColor] : MGSecondary(),
                           selected ? NSFontWeightSemibold : NSFontWeightMedium,
                           NSTextAlignmentCenter, NO);
            }
        }
        y = NSMaxY(track) + kMGGap;
    }

    // ================= 各页内容 =================
    // 内容区动效：入场时从上往下铺开；切页时横向滑入 + 淡入。
    // 表头与页签保持不动，只让内容动，才像“换了一页”而不是“整个窗口在晃”。
    BOOL wiping = (draw && _animating && (_reveal < 1 || _pageReveal < 1));
    CGFloat contentTop = y;
    if (wiping) {
        CGFloat rv2 = 1 - powf(1 - _reveal, 3);
        CGFloat pv2 = 1 - powf(1 - _pageReveal, 3);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRect:
          NSMakeRect(-70, contentTop, bounds.size.width + 140,
                     (bounds.size.height - contentTop) * rv2)] addClip];
        CGFloat pdx = (1 - pv2) * 30 * _slideDir;
        if (fabs(pdx) > 0.05) {
            CGContextTranslateCTM(NSGraphicsContext.currentContext.CGContext, pdx, 0);
        }
    }

    switch (_page) {
        case MGPageOverview: y = [self layoutOverviewAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageMemory:   y = [self layoutMemoryAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageBattery:  y = [self layoutBatteryAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageIO:       y = [self layoutIOAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageSensors:  y = [self layoutSensorsAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageFan:      y = [self layoutFanAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageHistory:  y = [self layoutHistoryAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        default: break;
    }

    // ================= 页脚 =================
    y += 2;
    if (draw) {
        NSString *left = [NSString stringWithFormat:@"刷新 %@", self.refreshText ?: @"1.0s"];
        MGDrawText(left, NSMakeRect(x0 + 2, y, 180, 13), 9.5, tertiary,
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
        // 兜底写 dev：直接用裸二进制离屏渲染时没有 bundle Info.plist，
        // 写死版本号会随发版过期、误导排查
        NSString *ver = [NSString stringWithFormat:@"v%@ · 右键更多",
                         [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev"];
        MGDrawText(ver, NSMakeRect(x0 + cw - 182, y, 180, 13), 9.5, tertiary,
                   NSFontWeightRegular, NSTextAlignmentRight, NO);
    }
    y += 13 + kMGPad;

    // 悬停描边画在最后：盖在卡片内容上，才不会被后续卡片底色压住
    if (draw && _hoverCardKey) {
        NSValue *v = _cardRects[_hoverCardKey];
        if (v) {
            NSColor *tint = _cardTints[_hoverCardKey] ?: MGAccentPower();
            MGDrawCardHoverRing(v.rectValue, tint, MAX(0.45, _hoverDetailT));
        }
    }

    if (wiping) [NSGraphicsContext restoreGraphicsState];

    return y;
}

@end
