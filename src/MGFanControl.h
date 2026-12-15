//
//  MGFanControl.h
//  MonitorGent
//
//  纯 Objective-C / ARC 风扇监测与控制模块：
//  - 读取转速 / 范围 / 模式直接复用 MGSMC，免 root；
//  - 写入目标转速通过本地 Unix Socket 发给可选 root 看门狗助手（MGFanHelper）。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGFanMode) {
    MGFanModeAuto = 0,
    MGFanModeManual = 1,
    MGFanModeCurve = 2,
};

typedef NS_ENUM(NSInteger, MGFanPreset) {
    MGFanPresetSilent = 0,
    MGFanPresetBalanced = 1,
    MGFanPresetCooling = 2,
    MGFanPresetTurbo = 3,
    MGFanPresetCount
};

typedef struct {
    double temperature; // 35 ... 100 °C
    double percent;     // 0 ... 100 %
} MGFanCurvePoint;

#define kMGFanCurvePoints 5

@interface MGFanState : NSObject
@property (nonatomic) NSInteger fanCount;
@property (nonatomic, copy) NSString *fanName;
@property (nonatomic) double currentRPM;
@property (nonatomic) double minRPM;
@property (nonatomic) double maxRPM;
@property (nonatomic) double targetRPM;
@property (nonatomic) NSInteger hardwareMode; // 0 = auto, 1 = manual
@property (nonatomic) double socTemp;         // 平滑后的 SoC 均温 °C (NAN if unavailable)
@property (nonatomic) double controlTemp;     // 经滞回滤波后驱动曲线的温度 °C (NAN if unavailable)
@property (nonatomic) BOOL helperConnected;
@property (nonatomic) BOOL emergencyOverride;
@property (nonatomic, copy, nullable) NSString *statusMessage;
- (double)currentPercent;
- (double)rpmForPercent:(double)pct;
@end

@interface MGFanControl : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) MGFanState *state;
@property (nonatomic) MGFanMode mode;
@property (nonatomic) double manualPercent; // 0 ... 100
@property (nonatomic, copy, nullable) void (^onStateUpdated)(void);

/// 每次采样周期由宿主喂入当前 SoC 组均温与单点峰值温；内部做热惯性平滑、降温滞回与转速缓升缓降
- (void)tickWithSOCTemp:(double)socTemp peakTemp:(double)peakTemp panelVisible:(BOOL)panelVisible;

/// 曲线节点访问（5 个单调递增温度节点）
- (MGFanCurvePoint)curvePointAtIndex:(NSInteger)index;
- (void)setCurvePoint:(MGFanCurvePoint)pt atIndex:(NSInteger)index commit:(BOOL)commit;
- (double)curvePercentForTemperature:(double)temp;
- (void)applyPreset:(MGFanPreset)preset;
/// 若当前曲线与某预设完全一致则返回对应枚举值，已手动修改则返回 -1
- (NSInteger)matchedPresetIndex;
+ (NSString *)titleForPreset:(MGFanPreset)preset;

/// 立即应用手动转速（用户松开滑块或点击快捷档时）
- (void)applyManualPercent:(double)percent;

/// 退出前把风扇还原为系统自动控制
- (void)restoreSystemAutoSync;

/// 打开内置的一键安装调速助手脚本
- (void)openHelperInstaller;

@end

NS_ASSUME_NONNULL_END
