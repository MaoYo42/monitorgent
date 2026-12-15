//
//  MGAppDelegate.m
//  MonitorGent
//

#import "MGAppDelegate.h"
#import "MGPanelView.h"
#import "MGStatusIcon.h"
#import "MGProcWatch.h"
#import "MGAnomalyToast.h"
#import "MGFanControl.h"
#import <ServiceManagement/ServiceManagement.h>
#include <unistd.h>
#include <math.h>

static NSString *const kMGModeKey     = @"MGStatusMode";
static NSString *const kMGExtraKey    = @"MGStatusExtra";     // 压力环右侧副读数
static NSString *const kMGIntervalKey = @"MGRefreshInterval";

typedef NS_ENUM(NSInteger, MGAppearance) {
    MGAppearanceSystem = 0,
    MGAppearanceLight,
    MGAppearanceDark,
};

typedef NS_ENUM(NSInteger, MGStyle) {
    MGStyleGlass = 0,
    MGStyleSolid,
};

typedef NS_ENUM(NSInteger, MGStatusMode) {
    MGStatusModeMemoryUsed = 0,   // 内存占用 %（默认，和压力胶囊图标同属内存语义）
    MGStatusModeMemoryPressure,   // 内存压力 %
    MGStatusModePower,
    MGStatusModeTemp,
    MGStatusModeIconOnly,
    MGStatusModeSystemCharge,   // 系统电量 %（CurrentCapacity，与系统设置一致）
    MGStatusModeHardwareCharge, // 硬件电量 %（电芯 raw 容量比）
};

/// 压力胶囊右侧的副读数：图标固定是压力胶囊，这里决定温度/电池温度是否并排显示
typedef NS_ENUM(NSInteger, MGStatusExtra) {
    MGStatusExtraNone = 0,        // 只有压力胶囊 + 原文字
    MGStatusExtraCPUTemp = 1,     // 压力胶囊 + 彩色温度计 + CPU 温度
    MGStatusExtraBatteryTemp = 2, // 压力胶囊 + 彩色温度计 + 电池温度（默认，用户重点关注）
};

static NSString *const kMGConfigVersionKey = @"MGConfigVersion";
static NSString *const kMGAppearanceKey = @"MGAppearance";     // 0 跟随系统 / 1 浅色 / 2 深色
static NSString *const kMGStyleKey      = @"MGStyle";          // 0 玻璃 / 1 实心
static NSString *const kMGIconStyleKey  = @"MGIconStyle";      // 0 胶囊液柱 / 1 空心圆环

// 趋势图固定覆盖约 90 秒；点数随刷新间隔换算，间隔慢就少存点、快就多存点，窗口时长保持一致。
static const NSTimeInterval kMGHistoryWindow = 90.0;
static NSUInteger MGHistoryCapacity(NSTimeInterval interval) {
    if (interval <= 0) interval = 1.0;
    return (NSUInteger)MAX(30.0, ceil(kMGHistoryWindow / interval));
}

@implementation MGAppDelegate {
    NSStatusItem *_statusItem;
    NSPopover *_popover;
    NSScrollView *_scrollView;
    MGPanelView *_panelView;

    MGSampler *_sampler;
    MGSnapshot *_lastSnapshot;

    NSMutableArray<NSNumber *> *_powerHistory;
    NSMutableArray<NSNumber *> *_tempHistory;
    NSMutableArray<NSNumber *> *_memoryHistory;
    NSMutableArray<NSNumber *> *_cpuUserHistory;
    NSMutableArray<NSNumber *> *_cpuSystemHistory;
    NSMutableArray<NSNumber *> *_netDownHistory;
    NSMutableArray<NSNumber *> *_netUpHistory;
    NSMutableArray<NSNumber *> *_diskReadHistory;
    NSMutableArray<NSNumber *> *_diskWriteHistory;
    NSMutableDictionary<NSNumber *, NSImage *> *_iconCache;

    // 新三条链路：历史落盘 / 降频判断 / 阈值告警
    MGHistory *_history;
    MGThrottle *_throttle;
    MGAlerts *_alerts;
    BOOL _historyFetching;
    NSTimeInterval _historyFetchedAt;
    NSTimeInterval _dailyBoardFetchedAt;   // 长期档案 5 分钟刷一次就够
    MGThrottleState *_lastThrottle;      // 每帧缓一份，菜单栏红标与面板共用，别各取一次

    // 后台异常程序检测
    MGProcWatch *_procWatch;
    MGAnomalyToast *_anomalyToast;
    NSMutableArray<NSArray<NSNumber *> *> *_tempTrail;   // (t, °C) 近 5 分钟，算整机升温

    MGStatusMode _mode;
    MGStatusExtra _extra;
    NSTimeInterval _interval;
    MGAppearance _appearance;
    MGStyle _style;
    MGGaugeStyle _iconStyle;
}

#pragma mark - 生命周期

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // 0.9 起菜单栏组合固定为「压力胶囊 + 压力% + 电池温度计 + 温度°C」：
    // v3 强制迁移一次（v2 之前写入的值可能仍是「内存占用% + CPU 温度」，
    // 只判断 extra 是否为空不足以纠正，所以直接覆盖）。
    if ([defaults integerForKey:kMGConfigVersionKey] < 3) {
        [defaults setInteger:3 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStatusModeMemoryPressure forKey:kMGModeKey];
        [defaults setInteger:MGStatusExtraBatteryTemp forKey:kMGExtraKey];
    }
    if ([defaults integerForKey:kMGConfigVersionKey] < 1) {
        [defaults setInteger:1 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStatusModeMemoryUsed forKey:kMGModeKey];
    }
    // v4：面板默认改回「实心」。玻璃模式在真实壁纸下会被 popover 材质放大成斜向光斑，
    // 观感像渲染坏了，所以默认不再用它（右键菜单仍可切回）。
    if ([defaults integerForKey:kMGConfigVersionKey] < 4) {
        [defaults setInteger:4 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStyleSolid forKey:kMGStyleKey];
    }
    // v5：菜单栏工具默认开机自启，重启后不用手动再开
    BOOL enableAutostartOnLaunch = ([defaults integerForKey:kMGConfigVersionKey] < 5);
    if (enableAutostartOnLaunch) {
        [defaults setInteger:5 forKey:kMGConfigVersionKey];
    }
    // 0.7 起默认显示电池温度副读数；只在从未设置过时写入，尊重用户后续选择
    if (![defaults objectForKey:kMGExtraKey]) {
        [defaults setInteger:MGStatusExtraBatteryTemp forKey:kMGExtraKey];
    }
    _mode = (MGStatusMode)[defaults integerForKey:kMGModeKey];
    _extra = (MGStatusExtra)[defaults integerForKey:kMGExtraKey];
    _appearance = (MGAppearance)[defaults integerForKey:kMGAppearanceKey];
    _style = (MGStyle)[defaults integerForKey:kMGStyleKey];
    _iconStyle = (MGGaugeStyle)[defaults integerForKey:kMGIconStyleKey];
    _interval = [defaults doubleForKey:kMGIntervalKey];
    if (_interval < 0.5) _interval = 1.0;

    _powerHistory = [NSMutableArray array];
    _tempHistory = [NSMutableArray array];
    _memoryHistory = [NSMutableArray array];
    _cpuUserHistory = [NSMutableArray array];
    _cpuSystemHistory = [NSMutableArray array];
    _netDownHistory = [NSMutableArray array];
    _netUpHistory = [NSMutableArray array];
    _diskReadHistory = [NSMutableArray array];
    _diskWriteHistory = [NSMutableArray array];
    _iconCache = [NSMutableDictionary dictionary];

    [self buildStatusItem];
    [self buildPopover];

    [self applyAppearanceAndStyle];

    // 历史 / 降频 / 告警共用同一帧快照：先建好，首帧采样时一起喂。
    // 历史库第一次打开会建目录 + 建表，放在这里只做一次。
    _history = [MGHistory shared];
    [_history startWithInterval:_interval];
    _historyFetchedAt = 0;
    _throttle = [[MGThrottle alloc] init];

    __weak typeof(self) weakSelfInit = self;
    _alerts = [[MGAlerts alloc] init];
    [MGFanControl shared].onStateUpdated = ^{
        __strong typeof(weakSelfInit) self = weakSelfInit;
        if (!self) return;
        if (self->_popover.isShown && self->_panelView.page == MGPageFan) {
            [self->_panelView setNeedsDisplay:YES];
            [self resizePanelToFit];
        }
    };
    _procWatch = [[MGProcWatch alloc] init];
    _anomalyToast = [[MGAnomalyToast alloc] init];

    // 开发/预览钩子：--toast-demo 三秒后直接弹一次示例卡片，便于不制造真异常也能看位置与样式
    if (getenv("MG_TOAST_DEMO")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            NSDictionary *demo = @{@"count": @1, @"name": @"DemoProc", @"score": @82,
                                   @"ratio": @6.8, @"mins": @4.0, @"watts": @3.4, @"bg": @YES,
                                   @"reason": @"不在前台、无可见窗口 · 已持续 4 分钟 · 同期整机升温 +9.2°C"};
            __weak typeof(self) weakSelf = self;
            [self->_anomalyToast showWithSummary:demo
                                      anchorView:self->_statusItem.button
                                          onOpen:^{ [weakSelf openHistoryPage:nil]; }];
        });
    }
    _tempTrail = [NSMutableArray array];
    _alerts.onEvent = ^(MGAlertEvent *event) {
        __strong typeof(weakSelfInit) self = weakSelfInit;
        if (!self) return;
        self->_panelView.alertEvents = [self->_alerts recentEvents];
        if (self->_popover.isShown && self->_panelView.page == MGPageHistory) {
            [self resizePanelToFit];
        }
    };

    _sampler = [[MGSampler alloc] init];
    _sampler.delegate = self;
    _sampler.interval = _interval;
    [_sampler start];

    // 首次先同步采一帧，避免菜单栏空白一拍
    [self samplerDidUpdate:[_sampler sampleOnce]];

    // v5 迁移：默认开启开机自启。延迟一点，避免和首帧采样抢主线程。
    if (enableAutostartOnLaunch) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self setAutostartEnabled:YES];
        });
    }

    // 调试用：带这个环境变量启动会自动弹出面板，方便截图核对真机渲染
    if (getenv("MG_DEBUG_POPOVER")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self togglePopover];
        });
    }
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [[MGFanControl shared] restoreSystemAutoSync];
    [_sampler stop];
    [_history flush];   // 把最后一个不满 60 秒的窗口落盘，别丢掉退出前的数据
}

#pragma mark - 菜单栏

- (void)buildStatusItem {
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = _statusItem.button;
    button.target = self;
    button.action = @selector(statusItemClicked:);
    [button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];
    button.font = [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightMedium];

    // 图标固定是内存压力胶囊，颜色随压力等级实时变化
    button.image = [self pressureImageWithFraction:0 level:1];
    button.imagePosition = NSImageLeading;
    button.imageScaling = NSImageScaleProportionallyDown;
}

/// 菜单栏图标的点尺寸；比系统默认的 18 略小，给它旁边的文字留空间
static const CGFloat kMGStatusIconSize = 16;

- (NSImage *)pressureImageWithFraction:(double)fraction level:(int)level {
    CGFloat scale = _statusItem.button.window.backingScaleFactor;
    if (scale <= 0) scale = NSScreen.mainScreen.backingScaleFactor;
    if (scale <= 0) scale = 2.0;
    NSString *appMatch = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:
                          @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL dark = [appMatch isEqualToString:NSAppearanceNameDarkAqua];
    NSImage *img = MGPressureRingImage(fraction, level, kMGStatusIconSize, scale, dark);
    img.accessibilityDescription = [NSString stringWithFormat:@"内存压力 %@",
                                    level >= 4 ? @"危急" : (level >= 2 ? @"偏紧" : @"正常")];
    return img;
}

- (void)statusItemClicked:(id)sender {
    NSEvent *event = NSApp.currentEvent;
    if (event.type == NSEventTypeRightMouseUp ||
        (event.type == NSEventTypeLeftMouseUp && (event.modifierFlags & NSEventModifierFlagControl))) {
        [self showMenu];
        return;
    }
    [self togglePopover];
}

#pragma mark - 面板

- (void)buildPopover {
    CGFloat w = [MGPanelView panelWidth];
    NSRect frame = NSMakeRect(0, 0, w, 480);

    // 玻璃风格靠 NSPopover 自带的毛玻璃材质，面板本身不再铺不透明底
    NSView *container = [[NSView alloc] initWithFrame:frame];
    container.wantsLayer = YES;

    // 中间夹一层滚动视图：面板高度收敛到屏幕可见区内，内容超高时内部滚动，不再硬裁底部卡片
    _scrollView = [[NSScrollView alloc] initWithFrame:frame];
    _scrollView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _scrollView.hasVerticalScroller = NO;
    _scrollView.hasHorizontalScroller = NO;
    _scrollView.drawsBackground = NO;
    _scrollView.borderType = NSNoBorder;
    _scrollView.automaticallyAdjustsContentInsets = NO;
    _scrollView.contentView.contentInsets = NSEdgeInsetsZero;

    _panelView = [[MGPanelView alloc] initWithFrame:frame];
    _panelView.autoresizingMask = NSViewWidthSizable;   // 宽度随滚动区，高度保持自然全高
    _scrollView.documentView = _panelView;
    [container addSubview:_scrollView];

    NSViewController *vc = [[NSViewController alloc] init];
    vc.view = container;

    _popover = [[NSPopover alloc] init];
    _popover.contentViewController = vc;
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.animates = NO;
    _popover.contentSize = NSMakeSize([MGPanelView panelWidth], 480);

    // 面板关闭后停掉 60fps 动画循环，别让它在后台空转
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(popoverDidClose:)
                                                 name:NSPopoverDidCloseNotification
                                               object:_popover];

    // 切页后高度会变，交给宿主重设 popover 尺寸
    __weak typeof(self) weakSelf = self;
    _panelView.onLayoutChanged = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (self->_panelView.page == MGPageHistory) [self prefetchHistoryIfNeeded];
        [self resizePanelToFit];
    };

    // 「历史」页切范围：立即按新范围重查，不用等下一次定时刷新
    _panelView.onHistoryRangeChanged = ^(MGHistoryRange range) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_historyFetching = NO;
        self->_historyFetchedAt = 0;
        [self prefetchHistoryIfNeeded];
    };

    // 「历史」页「对比上周」：打开就把上周曲线补上，没预取过则立刻重查
    _panelView.onHistoryCompareChanged = ^(BOOL on) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (on && self->_history.previousSeriesCacheEmpty) {
            self->_historyFetchedAt = 0;
            [self prefetchHistoryIfNeeded];
            return;
        }
        [self applyHistorySeriesForRange:self->_panelView.historyRange];
    };

    // 「历史」页页脚：清空库。先问一句，避免误点把 7 天数据一次性扔了。
    _panelView.onClearHistory = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSAlert *ask = [[NSAlert alloc] init];
        ask.messageText = @"清空历史库？";
        ask.informativeText = @"会删除本机保存的全部采样与每日电量记录，操作不可撤销。"
                              @"曲线会立刻变成空的，之后按当前间隔重新积累。";
        [ask addButtonWithTitle:@"清空"];
        [ask addButtonWithTitle:@"取消"];
        ask.alertStyle = NSAlertStyleWarning;
        if ([ask runModal] != NSAlertFirstButtonReturn) return;

        [self->_history clearAll];
        self->_historyFetching = NO;
        self->_historyFetchedAt = 0;
        self->_dailyBoardFetchedAt = 0;
        self->_panelView.historyDailyBoard = @{};
        [self applyHistorySeriesForRange:self->_panelView.historyRange];
        [self resizePanelToFit];
    };
}

- (void)togglePopover {
    [_anomalyToast dismiss];
    if (_popover.isShown) {
        [_popover performClose:nil];
        return;
    }
    // 打开瞬间先用缓存刷新一次，并把尺寸算准，否则首帧会被旧的 contentSize 裁掉底部
    _historyFetchedAt = 0;
    [self samplerDidUpdate:[_sampler sampleOnce]];
    [self resizePanelToFit];

    NSStatusBarButton *button = _statusItem.button;

    if (getenv("MG_DEBUG_POPOVER")) {
        // 调试：无人点击时也要能稳定弹出，否则 transient 会立刻关掉
        _popover.behavior = NSPopoverBehaviorApplicationDefined;
        [NSApp activateIgnoringOtherApps:YES];
        fprintf(stderr, "[debug] button frame=%.0f,%.0f %.0fx%.0f window=%s title=%s\n",
                button.frame.origin.x, button.frame.origin.y,
                button.frame.size.width, button.frame.size.height,
                button.window ? "有" : "无", button.title.UTF8String);
    }

    [_popover showRelativeToRect:button.bounds ofView:button preferredEdge:NSRectEdgeMinY];
    [_panelView setAnimating:YES];   // 淡入 + 环形扫入

    if (getenv("MG_DEBUG_POPOVER")) {
        fprintf(stderr, "[debug] popover shown=%s at %s\n",
                _popover.isShown ? "是" : "否",
                NSStringFromRect(_popover.contentViewController.view.window.frame).UTF8String);
    }
}

- (void)applyAppearanceAndStyle {
    switch (_appearance) {
        case MGAppearanceLight:
            _popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
            break;
        case MGAppearanceDark:
            _popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
            break;
        default:
            _popover.appearance = nil;   // 跟随系统
            break;
    }
    _panelView.glassEnabled = (_style == MGStyleGlass);
    [_panelView setNeedsDisplay:YES];
}

- (void)changeAppearance:(NSMenuItem *)sender {
    _appearance = (MGAppearance)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_appearance forKey:kMGAppearanceKey];
    [self applyAppearanceAndStyle];
}

- (void)changeStyle:(NSMenuItem *)sender {
    _style = (MGStyle)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_style forKey:kMGStyleKey];
    [self applyAppearanceAndStyle];
}

- (void)popoverDidClose:(NSNotification *)note {
    [_panelView setAnimating:NO];
}

- (void)resizePanelToFit {
    // 屏幕可见区（已扣菜单栏和 Dock）再留 24pt 余量，保证 popover 顶部页签不被挤出去
    NSScreen *screen = _statusItem.button.window.screen ?: [NSScreen mainScreen];
    CGFloat maxH = screen.visibleFrame.size.height - 24.0;
    _panelView.maxHeight = maxH > 200 ? maxH : 0;

    // natural 是内容自然全高（行数已按上限做过收敛）；可视高度收敛到屏幕内，
    // 超出的部分留在 documentView 里由滚动视图承载，不再硬裁底部卡片。
    NSSize natural = [_panelView fittingSizeForSnapshot:_lastSnapshot];
    CGFloat visibleH = MIN(natural.height, _panelView.maxHeight > 0 ? _panelView.maxHeight : CGFLOAT_MAX);
    NSSize size = NSMakeSize(natural.width, visibleH);

    NSView *container = _scrollView.superview;
    if (container) {
        NSRect cf = container.frame;
        cf.size = size;
        container.frame = cf;
    }
    _scrollView.frame = container.bounds;

    _panelView.frame = NSMakeRect(0, 0, natural.width, natural.height);

    if (fabs(_popover.contentSize.height - size.height) > 0.5) {
        _popover.contentSize = size;
    }
}

#pragma mark - 采样回调

/// 角点优先级：降频红点 > 后台异常黄点
- (int)statusBadge {
    if (_lastThrottle.throttled) return 1;
    MGProcAnomaly *a = _procWatch.top;
    if (a && a.score >= 50) return 2;
    return 0;
}

- (void)samplerDidUpdate:(MGSnapshot *)snapshot {
    _lastSnapshot = snapshot;

    // 三条新链路都只吃这一帧，顺序无所谓但必须每帧都喂
    [_history recordSnapshot:snapshot];
    [_throttle observeSnapshot:snapshot];
    _lastThrottle = [_throttle state];
    [_alerts evaluateSnapshot:snapshot];

    // 后台异常程序检测：能耗榜 + 「近 5 分钟整机温度变化」一起喂进去打分
    {
        double cpuT = fmax(snapshot.temps.cpuP, snapshot.temps.cpuE);
        if (!isnan(cpuT)) {
            [_tempTrail addObject:@[@(snapshot.timestamp), @(cpuT)]];
            while (_tempTrail.count > 400) [_tempTrail removeObjectAtIndex:0];
        }
        double slope = NAN;
        if (_tempTrail.count > 2) {
            NSArray *last = _tempTrail.lastObject;
            for (NSArray *kv in _tempTrail) {
                if ([last[0] doubleValue] - [kv[0] doubleValue] <= 300.0) {
                    slope = [last[1] doubleValue] - [kv[1] doubleValue];
                    break;
                }
            }
        }
        [_procWatch ingest:snapshot.topEnergyProcesses
                    atTime:snapshot.timestamp
                 tempSlope:slope];

        if ([_procWatch shouldNotifyTop]) {
            MGProcAnomaly *a = _procWatch.top;
            [_alerts emitExternalRule:MGAlertRuleRunaway
                               detail:[NSString stringWithFormat:@"%@ · %@",
                                       a.name, a.reason]];
            if (!_popover.isShown) {
                __weak typeof(self) weakSelf = self;
                [_anomalyToast showWithSummary:_procWatch.summary
                                    anchorView:_statusItem.button
                                        onOpen:^{
                    [weakSelf openHistoryPage:nil];
                }];
            }
        }
    }

    // 趋势数据：缺值不补点，避免曲线被拉平
    if (!isnan(snapshot.power.wallW)) {
        [_powerHistory addObject:@(snapshot.power.wallW)];
    }
    double cpuT = fmax(snapshot.temps.cpuP, snapshot.temps.cpuE);
    if (!isnan(cpuT)) {
        [_tempHistory addObject:@(cpuT)];
    }
    if (snapshot.memory.total) {
        [_memoryHistory addObject:@((double)snapshot.memory.used / (double)snapshot.memory.total)];
    }
    if (!isnan(snapshot.cpu.user)) [_cpuUserHistory addObject:@(snapshot.cpu.user)];
    if (!isnan(snapshot.cpu.system)) [_cpuSystemHistory addObject:@(snapshot.cpu.system)];
    [_netDownHistory addObject:@(snapshot.net.downBps)];
    [_netUpHistory addObject:@(snapshot.net.upBps)];
    [_diskReadHistory addObject:@(snapshot.disk.readBps)];
    [_diskWriteHistory addObject:@(snapshot.disk.writeBps)];
    NSUInteger histCap = MGHistoryCapacity(_interval);
    while (_powerHistory.count > histCap)  [_powerHistory removeObjectAtIndex:0];
    while (_tempHistory.count > histCap)   [_tempHistory removeObjectAtIndex:0];
    while (_memoryHistory.count > histCap) [_memoryHistory removeObjectAtIndex:0];
    while (_cpuUserHistory.count > histCap)   [_cpuUserHistory removeObjectAtIndex:0];
    while (_cpuSystemHistory.count > histCap) [_cpuSystemHistory removeObjectAtIndex:0];
    while (_netDownHistory.count > histCap)  [_netDownHistory removeObjectAtIndex:0];
    while (_netUpHistory.count > histCap)    [_netUpHistory removeObjectAtIndex:0];
    while (_diskReadHistory.count > histCap) [_diskReadHistory removeObjectAtIndex:0];
    while (_diskWriteHistory.count > histCap)[_diskWriteHistory removeObjectAtIndex:0];

    [self attachProcessIcons:snapshot];

    [self updateStatusTitle:snapshot];

    _panelView.snapshot = snapshot;
    _panelView.procWatchSummary = _procWatch.summary;
    _panelView.powerHistory = _powerHistory;
    _panelView.tempHistory = _tempHistory;
    _panelView.memoryHistory = _memoryHistory;
    _panelView.cpuUserHistory = _cpuUserHistory;
    _panelView.cpuSystemHistory = _cpuSystemHistory;
    _panelView.netDownHistory = _netDownHistory;
    _panelView.netUpHistory = _netUpHistory;
    _panelView.diskReadHistory = _diskReadHistory;
    _panelView.diskWriteHistory = _diskWriteHistory;
    _panelView.refreshText = [NSString stringWithFormat:@"%.1fs", _interval];
    _panelView.refreshInterval = _interval;
    _panelView.throttleState = _lastThrottle;
    _panelView.historyThrottleDays = [_throttle dailySecondsMap];
    _panelView.alertEvents = [_alerts recentEvents];
    _panelView.historyAlertDays = [_alerts dailyCountMap];

    // 温控基准采用各传感器组平均值（与「概览」页口径一致），取 CPU-P / CPU-E / GPU 均温中的较高者，
    // 避免单核瞬时睿频峰值导致温度乱跳；单点最高温仅作为极端高温安全兜底传入。
    double pAvg = snapshot.tempStats.group[0].count > 0 ? snapshot.tempStats.group[0].avg : snapshot.temps.cpuP;
    double eAvg = snapshot.tempStats.group[1].count > 0 ? snapshot.tempStats.group[1].avg : snapshot.temps.cpuE;
    double gAvg = snapshot.tempStats.group[2].count > 0 ? snapshot.tempStats.group[2].avg : snapshot.temps.gpu;
    double fanAvgTemp = NAN;
    if (!isnan(pAvg)) fanAvgTemp = pAvg;
    if (!isnan(eAvg)) fanAvgTemp = isnan(fanAvgTemp) ? eAvg : fmax(fanAvgTemp, eAvg);
    if (!isnan(gAvg)) fanAvgTemp = isnan(fanAvgTemp) ? gAvg : fmax(fanAvgTemp, gAvg);

    double fanPeakTemp = NAN;
    if (!isnan(snapshot.temps.cpuP)) fanPeakTemp = snapshot.temps.cpuP;
    if (!isnan(snapshot.temps.cpuE)) fanPeakTemp = isnan(fanPeakTemp) ? snapshot.temps.cpuE : fmax(fanPeakTemp, snapshot.temps.cpuE);
    if (!isnan(snapshot.temps.gpu))  fanPeakTemp = isnan(fanPeakTemp) ? snapshot.temps.gpu  : fmax(fanPeakTemp, snapshot.temps.gpu);

    [[MGFanControl shared] tickWithSOCTemp:fanAvgTemp
                                  peakTemp:fanPeakTemp
                              panelVisible:(_popover.isShown && _panelView.page == MGPageFan)];

    if (_popover.isShown) {
        if (_panelView.page == MGPageHistory) [self prefetchHistoryIfNeeded];
        [self resizePanelToFit];
    }
}

#pragma mark - 历史页数据

/// 历史查询是异步的：面板只读缓存，这里负责「缓存该有什么」。
/// 15 秒节流，避免 0.5 秒一帧把 SQLite 打满。
- (void)prefetchHistoryIfNeeded {
    if (!_history || _historyFetching) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (_historyFetchedAt > 0 && now - _historyFetchedAt < 15.0) {
        [self applyHistorySeriesForRange:_panelView.historyRange];
        return;
    }
    _historyFetchedAt = now;
    _historyFetching = YES;

    MGHistoryRange range = _panelView.historyRange;
    __weak typeof(self) weakSelf = self;

    // 长期档案（7 天温度 / 30 天电池）跟历史查询一起刷，但它一天才变一次，5 分钟足够
    if (now - _dailyBoardFetchedAt > 300.0) {
        _dailyBoardFetchedAt = now;
        [_history prefetchDailyBoardWithCompletion:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_panelView.historyDailyBoard = [self->_history cachedDailyBoard];
        }];
    }

    [_history prefetchRange:range completion:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_historyFetching = NO;
        [self applyHistorySeriesForRange:self->_panelView.historyRange];
    }];
}

- (void)applyHistorySeriesForRange:(MGHistoryRange)range {
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *series = [NSMutableDictionary dictionary];
    for (int i = 0; i < MGMetricCount; i++) {
        NSArray<NSNumber *> *values = [_history cachedSeriesForMetric:(MGMetric)i range:range];
        if (values.count) series[@(i)] = values;
    }
    _panelView.historySeries = series;
    _panelView.historyTimestamps = [_history cachedTimestampsForRange:range] ?: @[];

    // 7 天档 + 对比开关：把上周同期一起回灌（只在面板真要画时才拷）
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *prev = nil;
    if (range == MGHistoryRange7D && _panelView.historyCompareEnabled) {
        prev = [NSMutableDictionary dictionary];
        for (int i = 0; i < MGMetricCount; i++) {
            NSArray<NSNumber *> *values = [_history cachedPreviousSeriesForMetric:(MGMetric)i range:range];
            if (values.count) prev[@(i)] = values;
        }
    }
    _panelView.historyPreviousSeries = prev ?: @{};
    _panelView.historyTodaySummary = [_history cachedTodaySummary] ?: @{};
    _panelView.procWatchSummary = _procWatch.summary;
    _panelView.historyStorageText = [_history storageSummaryText];
}

/// 进程图标只能在主线程碰 AppKit，采样线程只给出 pid
- (void)attachProcessIcons:(MGSnapshot *)snapshot {
    MGPage page = _panelView.page;
    if (_popover.isShown && page != MGPageMemory && page != MGPageOverview) return; // 不在这两页就别花开销
    NSArray<MGProcessInfo *> *targets = (page == MGPageOverview)
        ? snapshot.topCPUProcesses : snapshot.topProcesses;
    for (MGProcessInfo *p in targets) {
        if (p.icon) continue;
        NSNumber *key = @(p.pid);
        NSImage *cached = _iconCache[key];
        if (cached) { p.icon = cached; continue; }
        NSRunningApplication *app =
            [NSRunningApplication runningApplicationWithProcessIdentifier:p.pid];
        NSImage *icon = app.icon;
        if (icon) {
            _iconCache[key] = icon;
            p.icon = icon;
        }
    }
}

- (void)updateStatusTitle:(MGSnapshot *)s {
    // 图标固定是内存压力胶囊：液柱高度跟「当前显示的内存指标」，颜色跟压力等级。
    // 副读数可选在环右侧并排一个彩色温度计（CPU 或电池），颜色随温度分档。
    double usedFrac = s.memory.total ? (double)s.memory.used / (double)s.memory.total : 0;
    double pressurePct = isnan(s.memory.pressurePct) ? 0 : s.memory.pressurePct;
    double ringFrac = (_mode == MGStatusModeMemoryPressure) ? pressurePct : usedFrac;
    int level = s.memory.pressure > 0 ? s.memory.pressure : 1;

    BOOL showThermo = (_extra == MGStatusExtraCPUTemp || _extra == MGStatusExtraBatteryTemp);
    BOOL batteryTemp = (_extra == MGStatusExtraBatteryTemp);

    // 副读数要显示的温度值（NAN 表示拿不到）
    double extraTemp = NAN;
    if (_extra == MGStatusExtraCPUTemp) {
        MGTempStat p = s.tempStats.group[0], e = s.tempStats.group[1];
        double t = p.count ? p.avg : s.temps.cpuP;
        if (e.count && (isnan(t) || e.avg > t)) t = e.avg;
        extraTemp = t;
    } else if (_extra == MGStatusExtraBatteryTemp) {
        extraTemp = s.battery.temperatureC;
        if (isnan(extraTemp)) extraTemp = s.temps.battery;
    }

    CGFloat scale = _statusItem.button.window.backingScaleFactor;
    if (scale <= 0) scale = NSScreen.mainScreen.backingScaleFactor;
    if (scale <= 0) scale = 2.0;
    // 菜单栏深浅：决定温度计轮廓用白还是深灰，避免浅色菜单栏上"看不见"
    NSString *appMatch = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:
                          @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL menuDark = [appMatch isEqualToString:NSAppearanceNameDarkAqua];

    // 第一段数字：跟胶囊液柱同义（压力% / 占用% / 功率 / 温度）
    NSString *ringText = @"";
    switch (_mode) {
        case MGStatusModePower:
            ringText = isnan(s.power.wallW) ? @"—W"
                     : [NSString stringWithFormat:@"%.1fW", s.power.wallW];
            break;
        case MGStatusModeTemp: {
            MGTempStat p = s.tempStats.group[0], e = s.tempStats.group[1];
            double t = p.count ? p.avg : s.temps.cpuP;
            if (e.count && (isnan(t) || e.avg > t)) t = e.avg;
            ringText = isnan(t) ? @"—°" : [NSString stringWithFormat:@"%.0f°", t];
            break;
        }
        case MGStatusModeMemoryUsed: {
            double pct = s.memory.total ? (double)s.memory.used / (double)s.memory.total * 100.0 : 0;
            ringText = [NSString stringWithFormat:@"%.0f%%", pct];
            break;
        }
        case MGStatusModeMemoryPressure: {
            double pct = isnan(s.memory.pressurePct) ? 0 : s.memory.pressurePct * 100.0;
            ringText = [NSString stringWithFormat:@"%.0f%%", pct];
            break;
        }
        case MGStatusModeIconOnly:
            ringText = @"";
            break;
        case MGStatusModeSystemCharge:
            ringText = s.battery.percent < 0 ? @"—"
                     : [NSString stringWithFormat:@"%d%%", s.battery.percent];
            break;
        case MGStatusModeHardwareCharge:
            ringText = isnan(s.battery.hardwarePercent) ? @"—"
                     : [NSString stringWithFormat:@"%.0f%%", s.battery.hardwarePercent];
            break;
    }

    // 第二段数字：温度计读数
    NSString *tempText = nil;
    if (showThermo) {
        tempText = isnan(extraTemp) ? @"—°C" : [NSString stringWithFormat:@"%.1f°C", extraTemp];
    }

    // 胶囊 胶囊数 ｜ 温度计 温度数 —— 全部画进一张图，状态项不再放文字
    NSImage *img = MGStatusCompositeImage(ringFrac, level, ringText,
                                          showThermo, extraTemp, batteryTemp, tempText,
                                          kMGStatusIconSize, scale, menuDark,
                                          [self statusBadge], _iconStyle);
    NSMutableArray *desc = [NSMutableArray array];
    [desc addObject:[NSString stringWithFormat:@"内存压力 %@",
                     level >= 4 ? @"危急" : (level >= 2 ? @"偏紧" : @"正常")]];
    if (ringText.length) {
        NSString *label = (_mode == MGStatusModeSystemCharge) ? @"系统电量"
                        : (_mode == MGStatusModeHardwareCharge) ? @"硬件电量" : nil;
        [desc addObject:label ? [NSString stringWithFormat:@"%@ %@", label, ringText] : ringText];
    }
    if (tempText.length) [desc addObject:[NSString stringWithFormat:@"温度 %@", tempText]];
    img.accessibilityDescription = [desc componentsJoinedByString:@"，"];

    _statusItem.button.image = img;
    _statusItem.button.attributedTitle = [[NSAttributedString alloc] initWithString:@""];
    _statusItem.button.imagePosition = NSImageOnly;

    // 调试用：MG_DEBUG_STATUS=1 启动时打印状态项真实状态，排查「菜单栏只剩图标」类问题
    if (getenv("MG_DEBUG_STATUS")) {
        NSButton *b = _statusItem.button;
        NSLog(@"[MG] mode=%ld extra=%ld text='%@ | %@' img=%.1fx%.1f btn=%@ win=%@ visible=%d",
              (long)_mode, (long)_extra, ringText, tempText ?: @"",
              b.image.size.width, b.image.size.height,
              NSStringFromRect(b.frame),
              b.window ? NSStringFromRect(b.window.frame) : @"(nil)",
              (int)_statusItem.visible);
    }
}

#pragma mark - 右键菜单

- (void)showMenu {
    NSMenu *menu = [[NSMenu alloc] init];
    menu.autoenablesItems = NO;

    [menu addItem:[self headerItem]];

    // 菜单栏显示内容
    NSMenuItem *displayRoot = [[NSMenuItem alloc] initWithTitle:@"菜单栏文字（左侧图标固定为内存压力胶囊）"
                                                         action:nil keyEquivalent:@""];
    NSMenu *displayMenu = [[NSMenu alloc] init];
    NSArray *modes = @[
        @[@"内存占用 %", @(MGStatusModeMemoryUsed)],
        @[@"内存压力 %", @(MGStatusModeMemoryPressure)],
        @[@"整机功率",   @(MGStatusModePower)],
        @[@"CPU 温度",   @(MGStatusModeTemp)],
        @[@"仅图标",     @(MGStatusModeIconOnly)],
        @[@"系统电量 %（推荐·与系统设置一致）", @(MGStatusModeSystemCharge)],
        @[@"硬件电量 %（电芯 raw 读数）",       @(MGStatusModeHardwareCharge)],
    ];
    for (NSArray *pair in modes) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:pair[0]
                                                     action:@selector(changeMode:)
                                              keyEquivalent:@""];
        item.target = self;
        item.tag = [pair[1] integerValue];
        item.state = (_mode == item.tag) ? NSControlStateValueOn : NSControlStateValueOff;
        if (item.tag == MGStatusModeSystemCharge) {
            item.toolTip = @"取系统报告的当前电量，与「系统设置 → 电池」显示一致。推荐。";
        } else if (item.tag == MGStatusModeHardwareCharge) {
            item.toolTip = @"取电芯 raw 容量比（AppleRawCurrentCapacity / AppleRawMaxCapacity），是硬件实测口径，可能与系统电量差 1–3 个百分点。";
        }
        [displayMenu addItem:item];
    }
    displayRoot.submenu = displayMenu;
    [menu addItem:displayRoot];

    // 副读数：压力胶囊右侧的彩色温度计
    NSMenuItem *extraRoot = [[NSMenuItem alloc] initWithTitle:@"副读数（压力胶囊右侧）"
                                                        action:nil keyEquivalent:@""];
    NSMenu *extraMenu = [[NSMenu alloc] init];
    NSArray *extras = @[
        @[@"无",         @(MGStatusExtraNone)],
        @[@"CPU 温度",   @(MGStatusExtraCPUTemp)],
        @[@"电池温度",   @(MGStatusExtraBatteryTemp)],
    ];
    for (NSArray *pair in extras) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:pair[0]
                                                     action:@selector(changeExtra:)
                                              keyEquivalent:@""];
        item.target = self;
        item.tag = [pair[1] integerValue];
        item.state = (_extra == item.tag) ? NSControlStateValueOn : NSControlStateValueOff;
        [extraMenu addItem:item];
    }
    extraRoot.submenu = extraMenu;
    [menu addItem:extraRoot];

    // 刷新间隔
    NSMenuItem *intervalRoot = [[NSMenuItem alloc] initWithTitle:@"刷新间隔" action:nil keyEquivalent:@""];
    NSMenu *intervalMenu = [[NSMenu alloc] init];
    for (NSNumber *sec in @[@0.5, @1.0, @2.0, @5.0]) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%.1f 秒", sec.doubleValue]
                                                     action:@selector(changeInterval:)
                                              keyEquivalent:@""];
        item.target = self;
        item.representedObject = sec;
        item.state = (fabs(_interval - sec.doubleValue) < 0.01) ? NSControlStateValueOn : NSControlStateValueOff;
        [intervalMenu addItem:item];
    }
    intervalRoot.submenu = intervalMenu;
    [menu addItem:intervalRoot];

    // 菜单栏标记：胶囊液柱 / 空心圆环（同一份压力数据，只换画法）
    NSMenuItem *gaugeRoot = [[NSMenuItem alloc] initWithTitle:@"菜单栏标记" action:nil keyEquivalent:@""];
    NSMenu *gaugeMenu = [[NSMenu alloc] init];
    NSArray *gauges = @[
        @[@"胶囊液柱（默认）", @(MGGaugeStylePill)],
        @[@"空心圆环",         @(MGGaugeStyleRing)],
    ];
    for (NSArray *pair in gauges) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:pair[0]
                                                     action:@selector(changeIconStyle:)
                                              keyEquivalent:@""];
        item.target = self;
        item.tag = [pair[1] integerValue];
        item.state = (_iconStyle == item.tag) ? NSControlStateValueOn : NSControlStateValueOff;
        if (item.tag == MGGaugeStyleRing) {
            item.toolTip = @"从 12 点顺时针扫过的进度弧，圆心留空；0% 时只剩一圈淡轨道。";
        }
        [gaugeMenu addItem:item];
    }
    gaugeRoot.submenu = gaugeMenu;
    [menu addItem:gaugeRoot];

    // 外观
    NSMenuItem *appearanceRoot = [[NSMenuItem alloc] initWithTitle:@"外观" action:nil keyEquivalent:@""];
    NSMenu *appearanceMenu = [[NSMenu alloc] init];
    NSArray *appearances = @[
        @[@"跟随系统", @(MGAppearanceSystem)],
        @[@"浅色",     @(MGAppearanceLight)],
        @[@"深色",     @(MGAppearanceDark)],
    ];
    for (NSArray *pair in appearances) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:pair[0]
                                                     action:@selector(changeAppearance:)
                                              keyEquivalent:@""];
        item.target = self;
        item.tag = [pair[1] integerValue];
        item.state = (_appearance == item.tag) ? NSControlStateValueOn : NSControlStateValueOff;
        [appearanceMenu addItem:item];
    }
    appearanceRoot.submenu = appearanceMenu;
    [menu addItem:appearanceRoot];

    // 面板风格
    NSMenuItem *styleRoot = [[NSMenuItem alloc] initWithTitle:@"面板风格" action:nil keyEquivalent:@""];
    NSMenu *styleMenu = [[NSMenu alloc] init];
    NSArray *styles = @[
        @[@"玻璃（半透明）", @(MGStyleGlass)],
        @[@"实心（不透明）", @(MGStyleSolid)],
    ];
    for (NSArray *pair in styles) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:pair[0]
                                                     action:@selector(changeStyle:)
                                              keyEquivalent:@""];
        item.target = self;
        item.tag = [pair[1] integerValue];
        item.state = (_style == item.tag) ? NSControlStateValueOn : NSControlStateValueOff;
        [styleMenu addItem:item];
    }
    styleRoot.submenu = styleMenu;
    [menu addItem:styleRoot];

    // 历史与告警
    NSMenuItem *histRoot = [[NSMenuItem alloc] initWithTitle:@"历史与告警" action:nil keyEquivalent:@""];
    NSMenu *histMenu = [[NSMenu alloc] init];

    NSMenuItem *openHist = [[NSMenuItem alloc] initWithTitle:@"打开「历史」页"
                                                      action:@selector(openHistoryPage:)
                                               keyEquivalent:@""];
    openHist.target = self;
    [histMenu addItem:openHist];

    [histMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *alertRecord = [[NSMenuItem alloc] initWithTitle:@"记录告警"
                                                         action:@selector(toggleAlertRecord:)
                                                  keyEquivalent:@""];
    alertRecord.target = self;
    alertRecord.state = _alerts.recordEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    alertRecord.toolTip = @"关掉后不再记录也不再弹通知，等于整体静音。";
    [histMenu addItem:alertRecord];

    NSMenuItem *alertNotify = [[NSMenuItem alloc] initWithTitle:@"系统通知"
                                                         action:@selector(toggleAlertNotify:)
                                                  keyEquivalent:@""];
    alertNotify.target = self;
    alertNotify.state = _alerts.notifyEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    alertNotify.toolTip = @"首次开启会请求通知权限；即使关掉，告警仍会记录在「历史」页。";
    [histMenu addItem:alertNotify];

    NSMenuItem *alertTest = [[NSMenuItem alloc] initWithTitle:@"发送测试通知"
                                                       action:@selector(sendTestNotification:)
                                                keyEquivalent:@""];
    alertTest.target = self;
    [histMenu addItem:alertTest];

    NSMenuItem *alertClear = [[NSMenuItem alloc] initWithTitle:@"清空告警记录"
                                                        action:@selector(clearAlertEvents:)
                                                 keyEquivalent:@""];
    alertClear.target = self;
    [histMenu addItem:alertClear];

    [histMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *openFolder = [[NSMenuItem alloc] initWithTitle:@"打开历史文件夹"
                                                        action:@selector(openHistoryFolder:)
                                                 keyEquivalent:@""];
    openFolder.target = self;
    openFolder.toolTip = @"history.db 所在目录，可以整个拷走或备份。";
    [histMenu addItem:openFolder];

    NSMenuItem *copyCsv = [[NSMenuItem alloc] initWithTitle:@"复制历史 CSV 到剪贴板"
                                                     action:@selector(copyHistoryCSV:)
                                              keyEquivalent:@""];
    copyCsv.target = self;
    copyCsv.toolTip = @"长表「时间,指标,数值」，直接粘进 Excel / Numbers 就能透视。";
    [histMenu addItem:copyCsv];

    histRoot.submenu = histMenu;
    [menu addItem:histRoot];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *autostart = [[NSMenuItem alloc] initWithTitle:@"开机自启"
                                                       action:@selector(toggleAutostart:)
                                                keyEquivalent:@""];
    autostart.target = self;
    autostart.state = [self autostartEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:autostart];

    NSMenuItem *reveal = [[NSMenuItem alloc] initWithTitle:@"在 Finder 中显示"
                                                   action:@selector(revealInFinder:)
                                            keyEquivalent:@""];
    reveal.target = self;
    [menu addItem:reveal];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"退出 MonitorGent"
                                                 action:@selector(quit:)
                                          keyEquivalent:@"q"];
    quit.target = self;
    [menu addItem:quit];

    // 手动弹菜单：左键留给面板，只有右键/Control 才走这里
    NSEvent *event = NSApp.currentEvent;
    if (event) {
        [NSMenu popUpContextMenu:menu withEvent:event forView:_statusItem.button];
    } else {
        [_statusItem popUpStatusItemMenu:menu];
    }
}

- (NSMenuItem *)headerItem {
    MGSnapshot *s = _lastSnapshot;
    NSString *subtitle = @"正在采集…";
    if (s) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        if (!isnan(s.power.wallW)) [parts addObject:[NSString stringWithFormat:@"%.1f W", s.power.wallW]];
        MGTempStat ps = s.tempStats.group[0], es = s.tempStats.group[1];
        double t = ps.count ? ps.avg : NAN;
        if (es.count && (isnan(t) || es.avg > t)) t = es.avg;
        if (!isnan(t)) [parts addObject:[NSString stringWithFormat:@"CPU %.0f°", t]];
        if (s.memory.total) {
            [parts addObject:[NSString stringWithFormat:@"内存 %.0f%%",
                              (double)s.memory.used / (double)s.memory.total * 100.0]];
        }
        if (parts.count) subtitle = [parts componentsJoinedByString:@"  ·  "];
    }
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:subtitle action:nil keyEquivalent:@""];
    item.enabled = NO;
    return item;
}

- (void)changeMode:(NSMenuItem *)sender {
    _mode = (MGStatusMode)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_mode forKey:kMGModeKey];
    if (_lastSnapshot) [self updateStatusTitle:_lastSnapshot];
}

- (void)changeExtra:(NSMenuItem *)sender {
    _extra = (MGStatusExtra)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_extra forKey:kMGExtraKey];
    if (_lastSnapshot) [self updateStatusTitle:_lastSnapshot];
}

- (void)changeIconStyle:(NSMenuItem *)sender {
    _iconStyle = (MGGaugeStyle)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_iconStyle forKey:kMGIconStyleKey];
    if (_lastSnapshot) [self updateStatusTitle:_lastSnapshot];
}

- (void)changeInterval:(NSMenuItem *)sender {
    _interval = [sender.representedObject doubleValue];
    [[NSUserDefaults standardUserDefaults] setDouble:_interval forKey:kMGIntervalKey];
    _sampler.interval = _interval;
    _panelView.refreshText = [NSString stringWithFormat:@"%.1fs", _interval];
    _panelView.refreshInterval = _interval;
}

- (void)openHistoryPage:(id)sender {
    _panelView.page = MGPageHistory;
    _historyFetchedAt = 0;
    if (!_popover.isShown) {
        [self togglePopover];
    } else {
        [self prefetchHistoryIfNeeded];
        [self resizePanelToFit];
    }
}

- (void)toggleAlertRecord:(NSMenuItem *)sender {
    _alerts.recordEnabled = !_alerts.recordEnabled;
}

- (void)toggleAlertNotify:(NSMenuItem *)sender {
    _alerts.notifyEnabled = !_alerts.notifyEnabled;
}

- (void)sendTestNotification:(id)sender {
    [_alerts sendTestNotification];
}

- (void)openHistoryFolder:(id)sender {
    NSString *dir = [_history.databasePath stringByDeletingLastPathComponent];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:dir]];
}

- (void)copyHistoryCSV:(id)sender {
    // 导出成临时 CSV 再读回字符串：避免再写一套「只拼字符串不落盘」的分支
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mg-history-copy.csv"];
    NSError *err = nil;
    if (![_history exportToPath:tmp json:NO error:&err]) {
        NSLog(@"[MG] 复制历史 CSV 失败：%@", err.localizedDescription ?: @"未知错误");
        NSBeep();
        return;
    }
    NSString *csv = [NSString stringWithContentsOfFile:tmp encoding:NSUTF8StringEncoding error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    if (!csv.length) {
        NSLog(@"[MG] 复制历史 CSV：导出为空，库里还没有样本");
        NSBeep();
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:csv forType:NSPasteboardTypeString];
    NSInteger lines = [[csv componentsSeparatedByString:@"\n"] count] - 1;
    NSLog(@"[MG] 已复制历史 CSV 到剪贴板：%ld 行", (long)lines);
}

- (void)clearAlertEvents:(id)sender {
    [_alerts clearEvents];
    _panelView.alertEvents = @[];
    if (_popover.isShown) [self resizePanelToFit];
}

- (void)revealInFinder:(id)sender {
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[NSBundle.mainBundle.bundleURL]];
}

- (void)quit:(id)sender {
    [NSApp terminate:nil];
}

#pragma mark - 开机自启

/// 优先用 macOS 13+ 的 SMAppService（在系统设置里可见、可关）；
/// 本机是自签证书，注册可能失败或落到「需要批准」，那就退回 LaunchAgent 保证真能自启。
- (BOOL)autostartEnabled {
    if (@available(macOS 13.0, *)) {
        if (SMAppService.mainAppService.status == SMAppServiceStatusEnabled) return YES;
    }
    return [[NSFileManager defaultManager] fileExistsAtPath:[self legacyLaunchAgentPath]];
}

- (void)toggleAutostart:(id)sender {
    [self setAutostartEnabled:![self autostartEnabled]];
}

- (void)setAutostartEnabled:(BOOL)on {
    if (@available(macOS 13.0, *)) {
        NSError *err = nil;
        BOOL ok = on ? [SMAppService.mainAppService registerAndReturnError:&err]
                     : [SMAppService.mainAppService unregisterAndReturnError:&err];
        // 注册「成功」但状态不是 Enabled（比如 RequiresApproval）时不能算数：
        // 那样用户还得去系统设置里手动批准，谈不上"开机自启"。
        if (ok && (!on || SMAppService.mainAppService.status == SMAppServiceStatusEnabled)) {
            [self removeLegacyLaunchAgent];   // 防止两套机制叠加、双重启动
            NSLog(@"[MG] 自启已通过 SMAppService 设为 %@", on ? @"开" : @"关");
            return;
        }
        NSLog(@"[MG] SMAppService %@ 未生效：%@ → 退回 LaunchAgent",
              on ? @"注册" : @"注销", err.localizedDescription ?: @"状态非 Enabled");
    }
    [self setLegacyLaunchAgentEnabled:on];
}

#pragma mark - LaunchAgent 兜底

- (NSString *)legacyLaunchAgentPath {
    return [NSHomeDirectory() stringByAppendingPathComponent:
            @"Library/LaunchAgents/com.wilkins.monitorgent.plist"];
}

- (void)removeLegacyLaunchAgent {
    NSString *path = [self legacyLaunchAgentPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) return;
    [self runLaunchctl:@[@"bootout", [NSString stringWithFormat:@"gui/%u", (unsigned)getuid()], path]];
    [fm removeItemAtPath:path error:NULL];
}

- (void)setLegacyLaunchAgentEnabled:(BOOL)on {
    NSString *path = [self legacyLaunchAgentPath];
    NSFileManager *fm = [NSFileManager defaultManager];

    if (!on) {
        [self removeLegacyLaunchAgent];
        return;
    }
    if ([fm fileExistsAtPath:path]) return;

    NSString *bundle = NSBundle.mainBundle.bundlePath;
    if (!bundle) return;

    // 用 open -a 而不是直接跑二进制：保证走 bundle 的 LSUIElement 配置
    NSDictionary *plist = @{
        @"Label": @"com.wilkins.monitorgent",
        @"ProgramArguments": @[@"/usr/bin/open", @"-a", bundle],
        @"RunAtLoad": @YES,
        @"KeepAlive": @NO,
        @"ProcessType": @"Interactive",
    };
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:plist
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (!data) return;

    NSString *dir = [path stringByDeletingLastPathComponent];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    if (![data writeToFile:path atomically:YES]) return;

    [self runLaunchctl:@[@"bootstrap", [NSString stringWithFormat:@"gui/%u", (unsigned)getuid()], path]];
    NSLog(@"[MG] 自启已通过 LaunchAgent 设为开：%@", path);
}

- (void)runLaunchctl:(NSArray<NSString *> *)args {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/launchctl"];
    task.arguments = args;
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [task launchAndReturnError:NULL];
        [task waitUntilExit];
    } @catch (NSException *e) {
        // launchctl 失败不影响主流程，文件已写入即可在下次登录生效
    }
}

@end
