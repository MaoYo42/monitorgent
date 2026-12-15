//
//  MGProcWatch.h
//  MonitorGent
//
//  后台异常程序检测：把「莫名在后台跑、还在烧电」的进程判出来。
//
//  判据是多信号加权的异常分（0–100），不是单看 CPU 一刀切：
//    能耗超自身基线 2/4/8 倍   +25/+40/+55   ← 最贴近「发热」，权重最高
//    持续 ≥ 60 秒              +15           ← 无风扇机怕持续功耗，短峰值不烫
//    不在前台 / 无可见窗口      +20           ← 关键：你在用 vs 它在偷跑
//    同期整机温度 5 分钟涨 >3°C  +15           ← 把「发热」变成证据
//    白名单（系统必备 / 自己签名）−20
//
//  能力边界（硬限制，文档里也要写）：root 与其他用户进程拿不到 rusage，既不进
//  能耗榜也不参与打分；GPU 无法按进程归因，只能靠「整机 GPU 利用率 + 能耗榜」间接判。
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"

NS_ASSUME_NONNULL_BEGIN

/// 一条异常判定结果
@interface MGProcAnomaly : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic) int pid;
@property (nonatomic) double score;         // 0…100
@property (nonatomic) double watts;         // 能耗速率
@property (nonatomic) double cpuPercent;
@property (nonatomic) double sustained;     // 已持续秒数
@property (nonatomic) double baseline;      // 自身基线（瓦）
@property (nonatomic) BOOL background;      // 不在前台 / 无可见窗口
@property (nonatomic, copy) NSString *reason;   // 一句话理由，卡片与通知共用
@end

/// 纯函数评分：抽出来是为了能在 --selftest 里对着定值断言
double MGProcAnomalyScore(double watts, double baseline, double sustained,
                          BOOL background, double tempSlopeC, BOOL whitelisted);

/// 白名单（系统必备 + 自己签名的自用 App），命中扣分
BOOL MGProcWatchIsWhitelisted(NSString *name);

@interface MGProcWatch : NSObject

- (instancetype)initWithStatePath:(nullable NSString *)path;

/// 每轮采样喂一次：procs 传能耗榜（已含 energyWatts / cpuPercent / ioBytesPerSec）
- (void)ingest:(NSArray<MGProcessInfo *> *)procs
        atTime:(NSTimeInterval)now
     tempSlope:(double)tempSlopeC;

/// 当前最高分的那条（score < 40 时返回 nil）
@property (nonatomic, readonly, nullable) MGProcAnomaly *top;
/// 今日达到「通知级」（≥70）的次数
@property (nonatomic, readonly) NSInteger flaggedToday;
/// 今日已记录（≥50）的次数
@property (nonatomic, readonly) NSInteger loggedToday;

/// 分数 ≥70 且该进程 1 小时内没提醒过时返回 YES（同时记账），限每天 5 条
- (BOOL)shouldNotifyTop;

/// 面板历史页「后台异常」卡要的字典：@{count, name, watts, cpu, score, mins, bg, reason, today}
@property (nonatomic, readonly) NSDictionary<NSString *, id> *summary;

+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END