//
//  MGPanelView.h
//  MonitorGent
//

#import <Cocoa/Cocoa.h>
#import "MGTypes.h"
#import "MGHistory.h"
#import "MGThrottle.h"
#import "MGAlerts.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGPage) {
    MGPageOverview = 0,   // 功率 / 温度 / CPU
    MGPageMemory,         // 内存环 / 分段 / 分页 / 进程
    MGPageBattery,        // 电池环 / 详情
    MGPageIO,             // 网络 / 磁盘
    MGPageSensors,        // 传感器分组统计 / 系统信息
    MGPageFan,            // 风扇转速 / 手动定速 / 温控曲线
    MGPageHistory,        // 历史回看 / 降频 / 告警
    MGPageCount
};

@interface MGPanelView : NSView

@property (nonatomic, strong, nullable) MGSnapshot *snapshot;

/// 迷你趋势图数据（最近 N 个采样，NAN 表示该点缺失）
@property (nonatomic, copy) NSArray<NSNumber *> *powerHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *tempHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *memoryHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *cpuUserHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *cpuSystemHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *netDownHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *netUpHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *diskReadHistory;
@property (nonatomic, copy) NSArray<NSNumber *> *diskWriteHistory;

@property (nonatomic, copy) NSString *refreshText;

/// 「历史」页：已按当前范围查好的曲线，key = MGMetric（NSNumber），value = 等距时间轴上的值（NAN = 缺）
@property (nonatomic, copy) NSDictionary<NSNumber *, NSArray<NSNumber *> *> *historySeries;

/// 当前档位每个点对应的时间戳（unix 秒，点数与曲线一致）；曲线 hover 读数用它翻译时刻。
/// 没给（比如离屏 fixture）时面板按档位自己推算，读数照样有。
@property (nonatomic, copy) NSArray<NSNumber *> *historyTimestamps;

/// 「历史」页：当前选中的时间范围
@property (nonatomic) MGHistoryRange historyRange;

/// 「历史」页：降频状态（nil = 还没开始判断）
@property (nonatomic, strong, nullable) MGThrottleState *throttleState;

/// 「历史」页：最近的告警（新→旧）
@property (nonatomic, copy) NSArray<MGAlertEvent *> *alertEvents;

/// 用户点了范围 chip；宿主据此重新预取数据后回灌 historySeries
@property (nonatomic, copy, nullable) void (^onHistoryRangeChanged)(MGHistoryRange range);

/// 「历史」页：今日小结原始数值（tempMax/powerMax/powerAvg/batteryFirst/batteryLast/sampleWindows）
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *historyTodaySummary;

/// 「历史」页：后台异常程序摘要
/// count（0/1）/ name / score / watts / cpu / mins / bg / reason / today / logged
@property (nonatomic, copy) NSDictionary<NSString *, id> *procWatchSummary;

/// 「历史」页长期档案：tempMax(7 天每日最高温) / health(30 天电池健康度) / cycle / rawMax
@property (nonatomic, copy) NSDictionary<NSString *, id> *historyDailyBoard;

/// 「历史」页：近 30 天每日降频秒数（key = "yyyy-MM-dd"），给 7 天热力卡标红
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *historyThrottleDays;

/// 「历史」页：是否打开「对比上周」（只在 7 天档显示开关）
@property (nonatomic, readonly) BOOL historyCompareEnabled;

/// 「历史」页：上周同期曲线（key = MGMetric），对比关闭时可为空
@property (nonatomic, copy) NSDictionary<NSNumber *, NSArray<NSNumber *> *> *historyPreviousSeries;

/// 用户切了「对比上周」；宿主据此重新预取上周曲线并回灌 historyPreviousSeries
@property (nonatomic, copy, nullable) void (^onHistoryCompareChanged)(BOOL on);

/// 「历史」页：近 30 天每日告警条数（key = "yyyy-MM-dd"）
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *historyAlertDays;

/// 「历史」页页脚：库体积与样本行数
@property (nonatomic, copy) NSString *historyStorageText;

/// 用户点了「清空历史」；宿主负责真正清库并回灌空数据
@property (nonatomic, copy, nullable) void (^onClearHistory)(void);

/// 玻璃风格：YES 让系统毛玻璃透上来，NO 由面板自己铺不透明底
@property (nonatomic) BOOL glassEnabled;

/// 仅离屏渲染使用：玻璃风格下没有真实毛玻璃可透，用这层假底代替（运行时不设置）
@property (nonatomic, strong, nullable) NSColor *renderBackdrop;

/// 采样间隔（秒）。趋势图的滚动速度按它来，保证两次采样之间一直在滑。
@property (nonatomic) NSTimeInterval refreshInterval;

/// 宿主给的最大可用高度（屏幕可见区减边距）。0 = 不限制（离屏渲染用）。
/// 超限时自动减少「逐点温度」行数，避免面板过高把顶部页签挤出屏幕。
@property (nonatomic) CGFloat maxHeight;

/// 当前页；切换后视图高度会变，通过 onLayoutChanged 通知宿主重设 popover 尺寸
@property (nonatomic) MGPage page;
@property (nonatomic, copy, nullable) void (^onLayoutChanged)(void);

/// 开启/关闭动效（面板可见时开，关闭时停，避免后台空转）
- (void)setAnimating:(BOOL)animating;

/// 强制某张卡片进入「悬停展开」态（离屏渲染截图用；运行时由鼠标驱动）
- (void)forceHoverCard:(nullable NSString *)key;

/// 测试用：返回某张卡片最近一帧的矩形（key 见实现里的 ov.power / mem.main 等）
- (NSRect)cardRectForKey:(NSString *)key;

+ (CGFloat)panelWidth;

- (NSSize)fittingSizeForSnapshot:(nullable MGSnapshot *)snapshot;

@end

NS_ASSUME_NONNULL_END
