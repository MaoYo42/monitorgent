//
//  MGAlerts.h
//  MonitorGent
//
//  阈值告警（精简版 Rules）：内置 8 条，不做规则编辑器。
//  带滞回与冷却，避免 JSON 抖动把通知刷屏。所有告警都会在本机留一条记录，
//  即使系统通知没授权，面板「历史」页也照样能看到。
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGAlertRule) {
    MGAlertRuleCPU = 0,
    MGAlertRuleTemp,
    MGAlertRuleMemory,
    MGAlertRuleDisk,
    MGAlertRuleBattery,
    MGAlertRuleAdapter,
    MGAlertRulePublicIP,
    MGAlertRulePacketLoss,
    MGAlertRuleRunaway,   // 后台异常程序（由 MGProcWatch 多信号打分后投递，不走 activeRule）
    MGAlertRuleCount
};

NSString *MGAlertRuleTitle(MGAlertRule rule);

@interface MGAlertEvent : NSObject
@property (nonatomic) MGAlertRule rule;
@property (nonatomic) NSTimeInterval at;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *detail;
@end

@interface MGAlerts : NSObject

- (instancetype)initWithStatePath:(nullable NSString *)path NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

/// 记录开关（默认开）：关掉就完全静默
@property (nonatomic) BOOL recordEnabled;
/// 系统通知开关（默认关）：开了才请求授权并弹通知
@property (nonatomic) BOOL notifyEnabled;

/// 有新告警时回调（主线程），用于面板刷新
@property (nonatomic, copy, nullable) void (^onEvent)(MGAlertEvent *event);

/// 每个采样帧调用
- (void)evaluateSnapshot:(MGSnapshot *)s;

/// 外部判据投递（后台异常程序用）：跳过 activeRule 的阈值/保持逻辑，去重由调用方负责
- (void)emitExternalRule:(MGAlertRule)rule detail:(NSString *)detail;

/// 最近的告警（新→旧）
- (NSArray<MGAlertEvent *> *)recentEvents;
/// 今日告警条数
- (NSInteger)todayCount;
- (void)clearEvents;

/// 近 30 天每日告警条数（key = "yyyy-MM-dd"）。事件只留 2 天，跨天的量靠这张表。
- (NSDictionary<NSString *, NSNumber *> *)dailyCountMap;

/// 近 days 天（含今天）告警总条数
- (NSInteger)countInLastDays:(NSInteger)days;

/// 请求系统通知权限（用户打开「系统通知」时调）
- (void)requestNotificationAuthorization;

/// 右键菜单里的「发送测试通知」：不落记录，只验证通知链路
- (void)sendTestNotification;

/// 自检：持续高 CPU 应产生一条、且冷却期内不重复
+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END
