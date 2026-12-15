//
//  MGTypes.h
//  MonitorGent
//
//  一次采样得到的所有指标。字段缺省用 NAN / -1 表示“读不到”，
//  界面据此隐藏对应行，而不是显示 0 误导用户。
//

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 功率

typedef struct {
    double wallW;        // 适配器实际输入功率（SMC PDTR，实时；遥测 SystemPowerIn 会冻住，只兜底）
    double systemLoadW;  // 系统侧功耗 = 输入 − 充入电池（不充不放时等于输入）
    double batteryW;     // 电池侧功率：充电为正、放电为负
    double cpuW;         // SoC 分解，来自 IOReport Energy Model
    double gpuW;
    double aneW;
    double dramW;
    double socW;         // 以上四项合计
    double adapterV;     // 适配器电压 V（SMC VD0R）
    double adapterA;     // 适配器电流 A（SMC ID0R）
    BOOL onAC;           // 是否接着电源
    BOOL hasIOReport;    // SoC 分解是否可用
} MGPower;

#pragma mark - 温度（摄氏度，NAN = 无此传感器）

typedef struct {
    double cpuP;      // 性能核最高温（SMC Tp*）
    double cpuE;      // 能效核最高温（SMC Te*）
    double gpu;       // GPU（SMC Tg*）
    double battery;   // 电池（SMC TB*）
    double ssd;       // SSD（SMC TH*）
    double memoryIO;  // 内存（SMC Tm*）
    double wifi;      // 无线（SMC TW*）
} MGTemps;

/// 单个温度分组的统计（面板「传感器」页用）
typedef struct {
    double min;
    double avg;
    double max;
    int count;
} MGTempStat;

typedef struct {
    MGTempStat group[7];   // 与 MGTemps 字段同序：CPU-P/CPU-E/GPU/电池/SSD/内存/无线
} MGTempStats;

#pragma mark - CPU

typedef struct {
    double total;      // 0…1
    double user;       // 0…1
    double system;     // 0…1
} MGCPULoad;

#pragma mark - 内存

typedef struct {
    uint64_t total;
    uint64_t used;       // app + wired + compressed
    uint64_t available;
    uint64_t app;        // 匿名页（≈ App 内存）
    uint64_t wired;
    uint64_t compressed;
    uint64_t cached;     // 文件缓存
    uint64_t swapUsed;
    uint64_t swapTotal;
    int pressure;        // 对外显示的压力等级 1 正常 / 2 偏紧 / 4 危急（已按活动监视器口径校正）
    int pressureRaw;     // 内核原始 kern.memorystatus_vm_pressure_level（1/2/4），仅排查用
    int freePct;         // 苹果自己的「系统可用内存百分比」kern.memorystatus_level，-1 = 取不到
    double pressurePct;  // (wired + compressed) / total —— 不可回收占比，不是苹果的压力值
} MGMemory;

#pragma mark - 分页

typedef struct {
    double pageInRate;    // 页/秒
    double pageOutRate;   // 页/秒
} MGPaging;

#pragma mark - 电池

typedef struct {
    int percent;              // -1 = 无电池（台式机）
    double voltage;           // V
    double amperage;          // A
    double watts;             // V × A（Apple Silicon 上 Amperage 常为 0，勿单独依赖）
    double chargeW;           // 电池净功率 W（PowerTelemetryData.BatteryPower，正=充入、负=放出）
    double inputW;            // 适配器实际输入功率 W（PowerTelemetryData.SystemPowerIn）
    double temperatureC;
    double healthPercent;     // 系统口径健康度（IOPowerSources Max Capacity）
    double hardwarePercent;   // 硬件电量：AppleRawCurrentCapacity / AppleRawMaxCapacity
    int cycleCount;
    int designCycleCount;
    int designCapacity;       // mAh
    int nominalCapacity;      // macOS 报告的标称满充容量 mAh
    int rawMaxCapacity;       // mAh
    int currentCapacity;      // mAh
    BOOL charging;
    BOOL external;            // 已接电源
    BOOL fullyCharged;
    int minutesRemaining;     // -1 = 未知
    int minutesToFull;        // -1 = 未知
} MGBattery;

#pragma mark - 磁盘 / 网络

typedef struct {
    double readBps;
    double writeBps;
    double readTotal;
    double writeTotal;
} MGDiskIO;

typedef struct {
    double downBps;
    double upBps;
    double downTotal;
    double upTotal;
} MGNetIO;

static inline BOOL MGHas(double v) { return !isnan(v); }

#pragma mark - 进程

@interface MGProcessInfo : NSObject
@property (nonatomic) int pid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint64_t footprint;      // 物理足迹（含框架共享映射，易虚高），字节
@property (nonatomic) uint64_t residentBytes;  // 驻留内存 RSS，字节（真实在物理内存中的部分）
@property (nonatomic) double cpuPercent;       // CPU 占用（可 >100，多核累加）
@property (nonatomic) double energyWatts;        // 能耗速率（瓦）。同为「烧电」的直接计量，-1 = 拿不到
@property (nonatomic) double ioBytesPerSec;      // 磁盘读+写 字节/秒
@property (nonatomic) BOOL hasEnergy;            // 是否拿到能耗（root 进程拿不到，会退化成只看 CPU）
@property (nonatomic, strong, nullable) NSImage *icon;
@end

#pragma mark - 挂载卷 / 单个温度读数

@interface MGVolumeInfo : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint64_t freeBytes;
@property (nonatomic) uint64_t totalBytes;
@end

@interface MGTempReading : NSObject
@property (nonatomic, copy) NSString *key;      // SMC key，如 Tp01
@property (nonatomic, copy) NSString *label;    // 可读名，如「CPU 性能核心 1」
@property (nonatomic) int group;                // 与 MGTemps 同序
@property (nonatomic) double value;             // °C，NAN = 读不到
@end

#pragma mark - 快照

@interface MGSnapshot : NSObject

@property (nonatomic) MGPower power;
@property (nonatomic) MGTemps temps;
@property (nonatomic) MGMemory memory;
@property (nonatomic) MGBattery battery;
@property (nonatomic) MGCPULoad cpu;
@property (nonatomic) MGDiskIO disk;
@property (nonatomic) MGNetIO net;
@property (nonatomic) MGPaging paging;
@property (nonatomic) double gpuUtil;                 // 0…1，-1 表示读不到
@property (nonatomic) int gpuCoreCount;                  // GPU 核心数
@property (nonatomic) uint64_t gpuMemUsed;               // 驱动在用显存
@property (nonatomic) uint64_t gpuMemAllocated;          // 已分配显存
@property (nonatomic) double displayHz;                  // 屏幕刷新上限（即 GPU FPS 上限）

/// CPU 集群频率（MHz），来自 IOReport DVFS 驻留加权
@property (nonatomic) double cpuFreqPMHz;
@property (nonatomic) double cpuFreqEMHz;
@property (nonatomic) double cpuFreqPMaxMHz;
@property (nonatomic) double cpuFreqEMaxMHz;

/// 网络
@property (nonatomic, copy, nullable) NSString *publicIP;
@property (nonatomic, copy, nullable) NSString *publicIPCountry;  // 两位码，用于国旗
@property (nonatomic, copy, nullable) NSString *localIP;
@property (nonatomic, copy, nullable) NSString *wifiSSID;
@property (nonatomic) double pingMs;                     // 平滑后的延迟
@property (nonatomic) double pingLoss;                   // 0…1

/// 每核占用率（0…1）与其中用户态占比
@property (nonatomic, copy) NSArray<NSNumber *> *coreUsage;
@property (nonatomic, copy) NSArray<NSNumber *> *coreUser;
@property (nonatomic, copy) NSArray<NSNumber *> *coreSystem;

/// 按物理内存排序的进程
@property (nonatomic, copy) NSArray<MGProcessInfo *> *topProcesses;

/// 按 CPU 占用排序的进程（不受 20 MB 内存门槛影响）
@property (nonatomic, copy) NSArray<MGProcessInfo *> *topCPUProcesses;

/// 按能耗（瓦）排序的进程：谁在真正烧电。root 进程读不到能耗，不会出现在这里
@property (nonatomic, copy) NSArray<MGProcessInfo *> *topEnergyProcesses;

/// 挂载卷（系统盘 + 外置盘），每项含可用 / 总容量
@property (nonatomic, copy) NSArray<MGVolumeInfo *> *volumes;

/// 逐个 SMC 温度 key 的读数（面板「逐点温度」用，分组统计不丢）
@property (nonatomic, copy) NSArray<MGTempReading *> *tempReadings;

/// CPU 占用最高的进程（系统不开放每进程能耗，用它当功耗代理）
@property (nonatomic, strong, nullable) MGProcessInfo *busiestProcess;

/// 各温度分组的 min/avg/max，供「传感器」页展示
@property (nonatomic) MGTempStats tempStats;

/// 系统信息
@property (nonatomic, copy) NSString *osVersion;
@property (nonatomic) double uptimeSeconds;
@property (nonatomic) double load1;
@property (nonatomic) double load5;
@property (nonatomic) double load15;
@property (nonatomic) int processCount;
@property (nonatomic, copy) NSString *kernelVersion;
@property (nonatomic, copy) NSString *modelIdentifier;

/// 系统盘容量
@property (nonatomic) uint64_t diskFree;
@property (nonatomic) uint64_t diskTotal;

@property (nonatomic) CFTimeInterval timestamp;
@property (nonatomic, copy) NSString *chipName;
@property (nonatomic) BOOL hasBattery;

/// 电池序列号、适配器额定功率、低电量模式
@property (nonatomic, copy, nullable) NSString *batterySerial;
@property (nonatomic) int adapterWatts;
/// 适配器支持的最大功率（从 AdapterDetails.UsbHvcMenu 的 V×I 推导）
@property (nonatomic) int adapterMaxWatts;
@property (nonatomic, copy) NSString *adapterDesc;
@property (nonatomic) BOOL lowPowerMode;

@end

NS_ASSUME_NONNULL_END
