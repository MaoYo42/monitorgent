//
//  MGPanelViewInternal.h
//  MonitorGent
//
//  只在实现文件之间共享：实例变量、跨页复用的辅助方法。
//  对外接口仍在 MGPanelView.h；五个页面各自在 +Page.m 里实现，都导入本文件。
//

#import "MGPanelView.h"
#import "MGTheme.h"
#import "MGDraw.h"

NS_ASSUME_NONNULL_BEGIN

@interface MGPanelView () {
    NSRect _tabRects[MGPageCount];

    // 动效
    NSTimer *_animTimer;
    id _displayLink;          // macOS 14+ 的 CADisplayLink，和屏幕刷新同步
    BOOL _animating;
    CGFloat _reveal;        // 弹出时 0→1
    CGFloat _pageReveal;    // 切页时 0→1
    CGFloat _pulse;         // 0…1 循环，用于末端呼吸点
    NSMutableDictionary<NSString *, NSNumber *> *_eased;   // 数值缓动缓存

    // 悬停
    NSTrackingArea *_tracking;
    NSInteger _hoverTab;
    NSInteger _hoverRow;
    NSUInteger _idleTick;
    NSUInteger _tempRowLimit;   // 逐点温度最多显示几行；由 maxHeight 动态收敛
    NSUInteger _cpuRowLimit;   // CPU 占用排行最多显示几行；由 maxHeight 动态收敛

    // 卡片悬停展开：鼠标停在哪张卡上，就把那张卡的详情行摊开。
    // _cardRects/_cardTints 每帧布局时重建，命中测试用的就是上一帧的真实坐标。
    NSMutableDictionary<NSString *, NSValue *> *_cardRects;
    NSMutableDictionary<NSString *, NSColor *> *_cardTints;
    NSString *_hoverCardKey;
    CGFloat _hoverDetailT;      // 详情行的淡入进度 0→1（只影响透明度，不参与布局）

    // 「历史」页的时间范围 chip（每帧登记，mouseDown 命中用）
    MGHistoryRange _historyRange;
    NSRect _rangeRects[MGHistoryRangeCount];

    // 「历史」页六张曲线卡各自的指标槽位（点卡片轮换，只在内存里记，不写配置）
    MGMetric _slotMetric[6];
    BOOL _slotReady;
    NSRect _metricRects[6];
    NSRect _curveRects[6];          // 六张曲线卡的绘图区（hover 读数命中用）
    NSRect _heatBarsRect;           // 「近 7 天」七根柱子的总区域
    CGFloat _heatCellW;             // 单根柱宽（含间距计算用）
    NSRect _clearRect;              // 页脚「清空历史」按钮
    NSRect _compareRect;            // 「对比上周」开关（仅 7 天档）
    BOOL _compareOn;

    // 「风扇」页交互命中区与拖拽态
    NSRect _fanModeRects[3];
    NSRect _fanQuickRects[4];
    NSRect _fanPresetRects[4];
    NSRect _fanSliderRect;
    NSRect _fanCurvePlotRect;
    NSRect _fanInstallRect;
    BOOL _fanDraggingSlider;
    NSInteger _fanDragPointIndex;

    // 连续动效
    CGFloat _scrollPhase;      // 趋势图滚动
    CGFloat _pillX, _pillV;    // 页签指示器弹簧
    BOOL _pillReady;
    CGFloat _heroPrev, _heroCur, _heroT;   // 主数值上下滑动
    CGFloat _slideDir;                     // 切页方向：+1 向右、-1 向左
    NSPoint _mousePoint;                   // 鼠标位置（镜面高光跟随）
    NSPoint _specPoint;                    // 高光当前位置（缓动跟随鼠标）
    BOOL _hasMouse;
    BOOL _heroReady;
    CFTimeInterval _lastTick;
}

// 卡片悬停：页面布局时登记矩形、取展开高度、画详情单元格（实现都在 MGPanelView.m）
- (BOOL)isCardHovered:(NSString *)key;
- (CGFloat)hoverExtraForCard:(NSString *)key cells:(NSInteger)cells;
- (void)registerCard:(NSString *)key rect:(NSRect)rect tint:(NSColor *)tint;
- (void)drawDetailCells:(NSArray<NSArray *> *)cells
                 bottom:(CGFloat)bottom
                    x0:(CGFloat)x0
                 width:(CGFloat)w
                 alpha:(CGFloat)alpha;

@end

/// 「历史」页曲线卡的指标槽位：slot 内第 idx 个候选指标；越界返回 MGMetricCount。
/// 实现在 MGPanelView+History.m（mouseDown 点击轮换要用）。
MGMetric MGHistorySlotMetric(int slot, int idx);

/// 只给离屏渲染用：把「对比上周」开关摆到指定状态（线上靠点击切）
@interface MGPanelView (HistoryFixture)
- (void)setCompareEnabledForFixture:(BOOL)on;
/// 只给离屏渲染用：把鼠标摆到第 slot 张曲线卡图上，好在截图里看到 hover 读数
- (void)hoverFixtureChartInSlot:(int)slot;
/// 只给离屏渲染用：把鼠标摆到「近 7 天」第 idx 根柱子上
- (void)hoverFixtureHeatBar:(int)idx;
@end

/// 五页布局：各自从 y 往下排，返回排完后的 y；draw=NO 只量高度不画。
/// 声明放在分类接口里而不是类扩展，是为了让「实现写在 +Page.m」不触发
/// 主实现缺方法 / 分类重复实现两条告警。
@interface MGPanelView (MGPageLayout)

- (CGFloat)layoutOverviewAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                          s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutMemoryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                        s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutBatteryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutIOAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                    s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutSensorsAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutFanAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                     s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutHistoryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw;

- (BOOL)handleFanMouseDown:(NSPoint)p;
- (void)handleFanMouseDragged:(NSPoint)p;
- (void)handleFanMouseUp:(NSPoint)p;

@end

NS_ASSUME_NONNULL_END
