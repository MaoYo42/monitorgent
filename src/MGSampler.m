//
//  MGSampler.m
//  MonitorGent
//

#import "MGSampler.h"
#import "MGSpikeFilter.h"
#import "MGSMC.h"
#import "MGEnergy.h"
#import "MGFreqProbe.h"
#import "MGNetProbe.h"

#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <AppKit/AppKit.h>
#import <mach/mach_time.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/processor_info.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <libproc.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <math.h>
#include <string.h>

// 温度键分组
enum {
    MGGroupCPU_P = 0,
    MGGroupCPU_E,
    MGGroupGPU,
    MGGroupBattery,
    MGGroupSSD,
    MGGroupMemory,
    MGGroupWiFi,
    MGGroupCount
};

typedef struct {
    MGSMCKey key;
    int group;
} MGTempKey;

@implementation MGProcessInfo
- (instancetype)init {
    self = [super init];
    if (self) { _footprint = 0; _residentBytes = 0; }
    return self;
}
@end

@implementation MGVolumeInfo
@end

@implementation MGTempReading
@end

@implementation MGSnapshot
- (instancetype)init {
    self = [super init];
    if (self) {
        _temps = (MGTemps){NAN, NAN, NAN, NAN, NAN, NAN, NAN};
        _battery.percent = -1;
        _battery.healthPercent = NAN;
        _battery.hardwarePercent = NAN;
        _battery.temperatureC = NAN;
        _battery.minutesRemaining = -1;
        _battery.minutesToFull = -1;
        _gpuUtil = -1;
        _chipName = @"";
        _coreUsage = @[];
        _coreUser = @[];
        _coreSystem = @[];
        _topProcesses = @[];
    }
    return self;
}
@end

#pragma mark -

@implementation MGSampler {
    dispatch_queue_t _queue;
    dispatch_source_t _timer;

    MGTempKey *_tempKeys;
    int _tempKeyCount;
    MGSpikeFilter *_tempFilter;   // 逐传感器的单帧尖峰过滤

    // CPU 负载
    processor_info_array_t _prevCPUInfo;
    mach_msg_type_number_t _prevCPUCount;
    natural_t _prevCPUCountNatural;
    BOOL _hasPrevCPU;

    // 速率类指标共用的时间基准
    CFTimeInterval _prevIOTime;
    double _prevNetDown, _prevNetUp;
    double _prevDiskRead, _prevDiskWrite;
    uint64_t _prevPageIns, _prevPageOuts;
    BOOL _hasPrevIO;

    // 进程列表不必每秒全量扫，按 tick 降频
    NSUInteger _tick;
    NSArray<MGProcessInfo *> *_cachedProcesses;
    NSArray<MGProcessInfo *> *_cachedCPUProcesses;
    NSArray<MGVolumeInfo *> *_cachedVolumes;
    NSMutableDictionary<NSNumber *, NSNumber *> *_prevProcTimes;
    NSMutableDictionary<NSNumber *, NSNumber *> *_prevProcEnergy;   // 纳焦耳，算能耗速率用
    NSMutableDictionary<NSNumber *, NSNumber *> *_prevProcIO;       // 读+写字节
    NSArray<MGProcessInfo *> *_cachedEnergyProcesses;
    CFTimeInterval _prevProcSampleTime;

    MGFreqProbe *_freq;
    MGNetProbe *_netProbe;
    double _displayHz;

    MGEnergySampler *_energy;
    MGEnergySample _lastEnergy;
    BOOL _hasLastEnergy;

    // 电池 PowerTelemetryData 顺带读出的整机输入，供 readPower 使用
    // 注意：这组值在 macOS 26 / M4 上**更新极慢**（实测 8 秒内 SystemPowerIn、SystemLoad、
    // SystemVoltageIn、SystemCurrentIn 全部纹丝不动），只能当兜底，不能当实时值用。
    double _telemetryPowerIn;      // W
    double _telemetryVoltageIn;    // mV
    double _telemetryCurrentIn;    // mA
    double _telemetrySystemLoad;   // mW

    // SMC 实时功率：PDTR 适配器输入、VD0R/ID0R 适配器电压电流（三者完全自洽，
    // 实测 PDTR == VD0R × ID0R，误差 < 0.05 W）。
    // PSTR 看着像「系统侧功耗」，其实是上一个采样周期的适配器输入回声
    // （实测与 1 秒前的 PDTR 一位不差），只在 PDTR 读不到时兜底，别当独立量用。
    double _smcSystemW;            // PSTR，W，NAN = 不可用
    double _smcAdapterW;           // PDTR，W，NAN = 不可用
    double _smcAdapterV;           // VD0R，V，NAN = 不可用
    double _smcAdapterA;           // ID0R，A，NAN = 不可用

    uint64_t _gpuMemUsed;
    uint64_t _gpuMemAlloc;
    int _gpuCores;
    MGProcessInfo *_busiest;
    NSString *_serial;
    int _adapterWatts;
    int _adapterMaxWatts;
    NSString *_adapterDesc;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _interval = 1.0;
        _energyEnabled = YES;
        _queue = dispatch_queue_create("com.wilkins.monitorgent.sampler", DISPATCH_QUEUE_SERIAL);
        _chipName = [self readChipName];
        _smcAvailable = MGSMCOpen();
        if (_smcAvailable) [self loadTemperatureKeys];

        // NSScreen 只能在主线程访问，这里在 init（主线程）取一次刷新率
        _displayHz = [self readDisplayHz];

        _freq = [[MGFreqProbe alloc] init];
        _freqAvailable = [_freq start];

        _netProbe = [[MGNetProbe alloc] init];
        [_netProbe start];

        _energy = [[MGEnergySampler alloc] init];
        _energyAvailable = [_energy start];
        if (_energyAvailable) [_energy sample:&_lastEnergy];
    }
    return self;
}

- (void)dealloc {
    [self stop];
    if (_tempKeys) free(_tempKeys);
    if (_prevCPUInfo) {
        vm_deallocate(mach_task_self(), (vm_address_t)_prevCPUInfo,
                      _prevCPUCount * sizeof(integer_t));
    }
}

#pragma mark - 静态信息

- (NSString *)readChipName {
    char buf[256] = {0};
    size_t size = sizeof(buf);
    if (sysctlbyname("machdep.cpu.brand_string", buf, &size, NULL, 0) == 0 && buf[0]) {
        return [NSString stringWithUTF8String:buf];
    }
    size = sizeof(buf);
    if (sysctlbyname("hw.model", buf, &size, NULL, 0) == 0 && buf[0]) {
        return [NSString stringWithUTF8String:buf];
    }
    return @"Mac";
}

- (void)loadTemperatureKeys {
    MGSMCKey *all = NULL;
    int n = MGSMCListKeys(&all);
    if (n <= 0 || !all) return;

    MGTempKey *picked = calloc(n, sizeof(MGTempKey));
    int m = 0;
    for (int i = 0; i < n; i++) {
        const char *name = all[i].name;
        if (name[0] != 'T' || strlen(name) < 2) continue;
        BOOL numeric = (strcmp(all[i].type, "flt") == 0 && all[i].size == 4) ||
                       (strcmp(all[i].type, "sp78") == 0 && all[i].size == 2);
        if (!numeric) continue;

        int group = -1;
        if (name[1] == 'p') group = MGGroupCPU_P;
        else if (name[1] == 'e') group = MGGroupCPU_E;
        else if (name[1] == 'g') group = MGGroupGPU;
        else if (name[1] == 'B') group = MGGroupBattery;
        else if (name[1] == 'H') group = MGGroupSSD;
        else if (name[1] == 'm') group = MGGroupMemory;
        else if (name[1] == 'W') group = MGGroupWiFi;
        if (group < 0) continue;

        picked[m].key = all[i];
        picked[m].group = group;
        m++;
    }
    free(all);
    _tempKeys = picked;
    _tempKeyCount = m;
    _tempFilter = [[MGSpikeFilter alloc] initWithCapacity:(NSUInteger)MAX(m, 1)];
}

#pragma mark - 定时

- (void)setInterval:(NSTimeInterval)interval {
    _interval = MAX(0.5, interval);
    if (_timer) [self start];
}

- (void)start {
    [self stop];
    if (!MGSMCIsOpen()) {
        _smcAvailable = MGSMCOpen();
        if (_smcAvailable && _tempKeyCount == 0) [self loadTemperatureKeys];
    }
    if (_energyEnabled && !_energy.available) {
        _energyAvailable = [_energy start];
        if (_energyAvailable) [_energy sample:&_lastEnergy];
    }

    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    uint64_t nanos = (uint64_t)(_interval * NSEC_PER_SEC);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, nanos),
                              nanos, (uint64_t)(0.1 * NSEC_PER_SEC));

    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        MGSnapshot *snap = [self buildSnapshot];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.delegate samplerDidUpdate:snap];
        });
    });
    dispatch_resume(_timer);
}

- (void)stop {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

- (MGSnapshot *)sampleOnce {
    __block MGSnapshot *snap = nil;
    dispatch_sync(_queue, ^{
        snap = [self buildSnapshot];
    });
    return snap;
}

#pragma mark - 采集

- (MGSnapshot *)buildSnapshot {
    MGSnapshot *snap = [[MGSnapshot alloc] init];
    snap.chipName = _chipName;
    snap.timestamp = CACurrentMediaTime();

    CFTimeInterval now = CACurrentMediaTime();
    double dt = _hasPrevIO ? now - _prevIOTime : 0;
    _prevIOTime = now;
    _hasPrevIO = YES;

    snap.temps = [self readTemperaturesInto:snap];
    snap.battery = [self readBattery];
    snap.hasBattery = snap.battery.percent >= 0;
    snap.batterySerial = _serial;
    snap.adapterWatts = _adapterWatts;
    snap.adapterMaxWatts = _adapterMaxWatts;
    snap.adapterDesc = _adapterDesc;
    snap.lowPowerMode = NSProcessInfo.processInfo.isLowPowerModeEnabled;
    snap.memory = [self readMemory];
    snap.cpu = [self readCPUInto:snap];
    snap.gpuUtil = [self readGPUUtil];
    snap.gpuCoreCount = _gpuCores;
    snap.gpuMemUsed = _gpuMemUsed;
    snap.gpuMemAllocated = _gpuMemAlloc;
    snap.power = [self readPowerWithBattery:snap.battery];

    if (dt > 0.05) {
        snap.net = [self readNetworkWithDelta:dt];
        snap.disk = [self readDiskWithDelta:dt];
        snap.paging = [self readPagingWithDelta:dt];
    } else {
        // 第一帧没有基准，只把累计值填上，速率留 0
        snap.net = [self readNetworkWithDelta:0];
        snap.disk = [self readDiskWithDelta:0];
        snap.paging = [self readPagingWithDelta:0];
    }

    // CPU 集群频率
    if (_freqAvailable && _freq.available) {
        MGFreqSample *fs = [[MGFreqSample alloc] init];
        if ([_freq sample:fs]) {
            snap.cpuFreqPMHz = fs.pMHz;
            snap.cpuFreqEMHz = fs.eMHz;
            snap.cpuFreqPMaxMHz = fs.pMaxMHz;
            snap.cpuFreqEMaxMHz = fs.eMaxMHz;
        }
    }

    // 网络：公网 IP 与延迟由 MGNetProbe 自己维护，这里只取快照
    if (_netProbe) {
        MGNetInfo *info = [_netProbe currentInfo];
        snap.publicIP = info.publicIP;
        snap.publicIPCountry = info.publicIPCountry;
        snap.wifiSSID = info.wifiSSID;
        snap.localIP = info.localIP;
        snap.pingMs = info.pingMs;
        snap.pingLoss = info.pingLoss;
    }
    _displayHz = [self readDisplayHz];
    snap.displayHz = _displayHz;

    [self fillSystemInfoInto:snap];
    [self fillDiskCapacityInto:snap];

    // 挂载卷变化很少，10 秒刷一次即可（默认采样间隔 1 秒）
    if (!_cachedVolumes || _tick % 10 == 0) _cachedVolumes = [self readVolumes];
    snap.volumes = _cachedVolumes ?: @[];

    // 进程列表 3 秒刷一次即可，全量扫一遍开销不小
    _tick++;
    if (!_cachedProcesses || _tick % 3 == 1) {
        _cachedProcesses = [self readTopProcesses];
    }
    snap.topProcesses = _cachedProcesses ?: @[];
    snap.topCPUProcesses = _cachedCPUProcesses ?: @[];
    snap.topEnergyProcesses = _cachedEnergyProcesses ?: @[];
    snap.busiestProcess = _busiest;
    return snap;
}

#pragma mark 温度

- (double)temperatureForKey:(const MGSMCKey *)key {
    double v = 0;
    if (!MGSMCValue(key, &v)) return NAN;
    if (v < -20 || v > 150) return NAN;
    return v;
}

/// SMC 温度 key → 可读名。SMC key 后缀并不总是规律编号，按组内出现顺序编号最稳。
static NSString *MGTempLabel(const char *key, int ordinal) {
    if (!key || strlen(key) < 2) return @"传感器";
    switch (key[1]) {
        case 'p': return [NSString stringWithFormat:@"CPU 性能核心 %d", ordinal + 1];
        case 'e': return [NSString stringWithFormat:@"CPU 能效核心 %d", ordinal + 1];
        case 'g': return @"GPU";
        case 'B': return @"电池";
        case 'H': return @"SSD";
        case 'm': return @"内存";
        case 'W': return @"无线";
        default:  return [NSString stringWithUTF8String:key] ?: @"传感器";
    }
}

- (MGTemps)readTemperaturesInto:(MGSnapshot *)snap {
    MGTemps t = {NAN, NAN, NAN, NAN, NAN, NAN, NAN};
    MGTempStats stats;
    memset(&stats, 0, sizeof(stats));
    if (!_tempKeyCount) {
        if (snap) { snap.tempStats = stats; snap.tempReadings = @[]; }
        return t;
    }

    double minv[MGGroupCount], maxv[MGGroupCount], sum[MGGroupCount];
    int cnt[MGGroupCount], seen[MGGroupCount];
    for (int i = 0; i < MGGroupCount; i++) {
        minv[i] = NAN; maxv[i] = NAN; sum[i] = 0; cnt[i] = 0; seen[i] = 0;
    }

    NSMutableArray<MGTempReading *> *readings = [NSMutableArray arrayWithCapacity:_tempKeyCount];
    for (int i = 0; i < _tempKeyCount; i++) {
        double v = [self temperatureForKey:&_tempKeys[i].key];
        if (_tempFilter) v = [_tempFilter acceptReading:v atIndex:(NSUInteger)i];
        if (isnan(v)) continue;
        int g = _tempKeys[i].group;
        if (isnan(maxv[g]) || v > maxv[g]) maxv[g] = v;
        if (isnan(minv[g]) || v < minv[g]) minv[g] = v;
        sum[g] += v;
        cnt[g]++;

        MGTempReading *r = [[MGTempReading alloc] init];
        r.key = [NSString stringWithUTF8String:_tempKeys[i].key.name] ?: @"—";
        r.label = MGTempLabel(_tempKeys[i].key.name, seen[g]++);
        r.group = g;
        r.value = v;
        [readings addObject:r];
    }

    for (int i = 0; i < MGGroupCount; i++) {
        stats.group[i].max = maxv[i];
        stats.group[i].min = minv[i];
        stats.group[i].avg = cnt[i] ? sum[i] / cnt[i] : NAN;
        stats.group[i].count = cnt[i];
    }
    if (snap) {
        snap.tempStats = stats;
        [readings sortUsingComparator:^NSComparisonResult(MGTempReading *a, MGTempReading *b) {
            if (a.group != b.group) return a.group < b.group ? NSOrderedAscending : NSOrderedDescending;
            return [a.label localizedStandardCompare:b.label];
        }];
        snap.tempReadings = readings;
    }

    t.cpuP = maxv[MGGroupCPU_P];
    t.cpuE = maxv[MGGroupCPU_E];
    t.gpu = maxv[MGGroupGPU];
    t.battery = maxv[MGGroupBattery];
    t.ssd = maxv[MGGroupSSD];
    t.memoryIO = maxv[MGGroupMemory];
    t.wifi = maxv[MGGroupWiFi];
    return t;
}

#pragma mark 电池

static int mg_cf_int(CFDictionaryRef dict, CFStringRef key) {
    if (!dict) return 0;
    CFTypeRef v = CFDictionaryGetValue(dict, key);
    if (!v) return 0;
    if (CFGetTypeID(v) == CFBooleanGetTypeID()) return CFBooleanGetValue((CFBooleanRef)v) ? 1 : 0;
    if (CFGetTypeID(v) != CFNumberGetTypeID()) return 0;
    int out = 0;
    CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &out);
    return out;
}

static double mg_cf_double(CFDictionaryRef dict, CFStringRef key) {
    if (!dict) return NAN;
    CFTypeRef v = CFDictionaryGetValue(dict, key);
    if (!v || CFGetTypeID(v) != CFNumberGetTypeID()) return NAN;
    double out = 0;
    CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &out);
    return out;
}

// 系统口径的电池健康度。
// IOPowerSources 的 "Max Capacity" 是 Apple 官方定义的 "Full Charge Capacity"，
// 单位百分比（IOPSKeys.h: kIOPSMaxCapacityKey），与"系统信息 → 电池 → 最大容量"
// 同源。不要拿 AppleRawMaxCapacity / DesignCapacity 自己算：Apple Silicon 上
// raw 是电芯实时估算值，会低于系统平滑后的标称满充容量，典型偏差 2~3 个百分点。
static double mg_system_battery_health(void) {
    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    if (!blob) return NAN;
    CFArrayRef list = IOPSCopyPowerSourcesList(blob);
    double result = NAN;
    if (list) {
        for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
            CFTypeRef src = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, i));
            if (!src || CFGetTypeID(src) != CFDictionaryGetTypeID()) continue;
            // kIOPSMaxCapacityKey 是 C 字符串宏，必须转成 CFStringRef 才能查字典。
            CFTypeRef n = CFDictionaryGetValue((CFDictionaryRef)src, CFSTR("Max Capacity"));
            if (!n || CFGetTypeID(n) != CFNumberGetTypeID()) continue;
            int v = 0;
            if (CFNumberGetValue((CFNumberRef)n, kCFNumberIntType, &v) && v > 0 && v <= 100) {
                result = (double)v;
                break;
            }
        }
    }
    if (list) CFRelease(list);
    CFRelease(blob);
    return result;
}

- (MGBattery)readBattery {
    MGBattery b;
    memset(&b, 0, sizeof(b));
    b.percent = -1;
    b.healthPercent = NAN;
    b.hardwarePercent = NAN;
    b.temperatureC = NAN;
    b.minutesRemaining = -1;
    b.minutesToFull = -1;

    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                      IOServiceMatching("AppleSmartBattery"));
    if (!service) return b;

    CFMutableDictionaryRef props = NULL;
    IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0);
    IOObjectRelease(service);
    if (!props) return b;

    b.percent           = mg_cf_int(props, CFSTR("CurrentCapacity"));
    b.voltage           = mg_cf_double(props, CFSTR("Voltage")) / 1000.0;
    b.amperage          = mg_cf_double(props, CFSTR("Amperage")) / 1000.0;
    b.cycleCount        = mg_cf_int(props, CFSTR("CycleCount"));
    b.designCycleCount  = mg_cf_int(props, CFSTR("DesignCycleCount9C"));
    b.designCapacity    = mg_cf_int(props, CFSTR("DesignCapacity"));
    b.nominalCapacity   = mg_cf_int(props, CFSTR("NominalChargeCapacity"));
    b.rawMaxCapacity    = mg_cf_int(props, CFSTR("AppleRawMaxCapacity"));
    b.currentCapacity   = mg_cf_int(props, CFSTR("AppleRawCurrentCapacity"));
    b.charging          = mg_cf_int(props, CFSTR("IsCharging")) != 0;
    b.external          = mg_cf_int(props, CFSTR("ExternalConnected")) != 0;
    b.fullyCharged      = mg_cf_int(props, CFSTR("FullyCharged")) != 0;

    // 电池内核给的是 0.1K
    double rawTemp = mg_cf_double(props, CFSTR("Temperature"));
    if (!isnan(rawTemp) && rawTemp > 0) b.temperatureC = rawTemp / 10.0 - 273.15;

    if (isnan(b.voltage)) b.voltage = 0;
    if (isnan(b.amperage)) b.amperage = 0;
    b.watts = b.voltage * b.amperage;

    // 优先用系统自己的百分比；拿不到时退回旧的 raw/design 估算，避免行为倒退。
    b.healthPercent = mg_system_battery_health();
    if (isnan(b.healthPercent) && b.designCapacity > 0 && b.rawMaxCapacity > 0) {
        double fallback = (double)b.rawMaxCapacity / (double)b.designCapacity * 100.0;
        b.healthPercent = MIN(fallback, 100.0);
    }

    // 硬件电量：电芯实测当前容量 / 电芯实测满充容量。
    // 与 percent（系统按 CurrentCapacity 报的电量）并列展示，二者不完全相同是正常的。
    if (b.rawMaxCapacity > 0 && b.currentCapacity > 0) {
        b.hardwarePercent = (double)b.currentCapacity / (double)b.rawMaxCapacity * 100.0;
    }

    int remaining = mg_cf_int(props, CFSTR("TimeRemaining"));
    if (remaining > 0 && remaining != 65535) b.minutesRemaining = remaining;
    int toFull = mg_cf_int(props, CFSTR("AvgTimeToFull"));
    if (toFull > 0 && toFull != 65535) b.minutesToFull = toFull;

    // 序列号
    CFTypeRef serial = CFDictionaryGetValue(props, CFSTR("Serial"));
    if (serial && CFGetTypeID(serial) == CFStringGetTypeID()) {
        char buf[64] = {0};
        if (CFStringGetCString((CFStringRef)serial, buf, sizeof(buf), kCFStringEncodingUTF8)) {
            _serial = [NSString stringWithUTF8String:buf];
        }
    }

    // 适配器额定功率 + PD 档位里支持的最大功率
    CFTypeRef ad = CFDictionaryGetValue(props, CFSTR("AdapterDetails"));
    if (ad && CFGetTypeID(ad) == CFDictionaryGetTypeID()) {
        CFDictionaryRef adDict = (CFDictionaryRef)ad;
        _adapterWatts = mg_cf_int(adDict, CFSTR("Watts"));
        _adapterMaxWatts = _adapterWatts;
        CFTypeRef desc = CFDictionaryGetValue(adDict, CFSTR("Description"));
        if (desc && CFGetTypeID(desc) == CFStringGetTypeID()) {
            _adapterDesc = (__bridge NSString *)desc;
        }
        // UsbHvcMenu: [{MaxCurrent=mA, MaxVoltage=mV}, ...]，取 V×I 的最大值
        CFTypeRef menu = CFDictionaryGetValue(adDict, CFSTR("UsbHvcMenu"));
        if (menu && CFGetTypeID(menu) == CFArrayGetTypeID()) {
            CFArrayRef arr = (CFArrayRef)menu;
            for (CFIndex i = 0; i < CFArrayGetCount(arr); i++) {
                CFTypeRef slot = CFArrayGetValueAtIndex(arr, i);
                if (!slot || CFGetTypeID(slot) != CFDictionaryGetTypeID()) continue;
                double mv = mg_cf_double((CFDictionaryRef)slot, CFSTR("MaxVoltage"));
                double ma = mg_cf_double((CFDictionaryRef)slot, CFSTR("MaxCurrent"));
                if (isnan(mv) || isnan(ma)) continue;
                int w = (int)round(mv * ma / 1000000.0);
                if (w > _adapterMaxWatts) _adapterMaxWatts = w;
            }
        }
    }

    CFTypeRef tele = CFDictionaryGetValue(props, CFSTR("PowerTelemetryData"));
    if (tele && CFGetTypeID(tele) == CFDictionaryGetTypeID()) {
        CFDictionaryRef t = (CFDictionaryRef)tele;
        double powerIn = mg_cf_double(t, CFSTR("SystemPowerIn"));
        _telemetryPowerIn = isnan(powerIn) ? NAN : powerIn / 1000.0;
        _telemetryVoltageIn = mg_cf_double(t, CFSTR("SystemVoltageIn"));
        _telemetryCurrentIn = mg_cf_double(t, CFSTR("SystemCurrentIn"));
        _telemetrySystemLoad = mg_cf_double(t, CFSTR("SystemLoad"));

        // 电池净功率（mW）：正=充入、负=放出。Apple Silicon 上 Amperage 常年为 0，
        // 这是唯一可靠的电池侧功率来源，V×A 只能兜底。
        double battP = mg_cf_double(t, CFSTR("BatteryPower"));
        b.chargeW = isnan(battP) ? NAN : battP / 1000.0;
        b.inputW  = _telemetryPowerIn;   // 适配器实际输入，已接电源时才有意义
    } else {
        _telemetryPowerIn = NAN;
        _telemetryVoltageIn = NAN;
        _telemetryCurrentIn = NAN;
        _telemetrySystemLoad = NAN;
        b.chargeW = NAN;
        b.inputW = NAN;
    }

    // V×A 兜底：只有当 Amperage 真读到非零时才可信（Intel / 少数机型）
    if (isnan(b.chargeW) || fabs(b.chargeW) < 0.001) {
        if (fabs(b.amperage) > 0.001) b.chargeW = b.watts;
    }

    // ---- SMC 实时功率 ----
    // 上面那组 PowerTelemetryData 会冻住（实测同一组值能停留几十秒，BatteryData 里的
    // AdapterPower / SystemPower 也一起冻），所以「适配器输入 / 电压 / 电流」一律取 SMC。
    _smcSystemW = NAN;
    _smcAdapterW = NAN;
    _smcAdapterV = NAN;
    _smcAdapterA = NAN;
    if (_smcAvailable) {
        double v = 0;
        if (MGSMCReadNamed("PDTR", &v) && v > 0.02 && v < 500) _smcAdapterW = v;
        v = 0;
        if (MGSMCReadNamed("PSTR", &v) && v > 0.02 && v < 500) _smcSystemW = v;
        v = 0;
        if (MGSMCReadNamed("VD0R", &v) && v > 1 && v < 60) _smcAdapterV = v;
        v = 0;
        if (MGSMCReadNamed("ID0R", &v) && v >= 0 && v < 20) _smcAdapterA = v;
    }
    if (!isnan(_smcAdapterW)) b.inputW = _smcAdapterW;

    CFRelease(props);
    return b;
}

#pragma mark 内存

- (MGMemory)readMemory {
    MGMemory m;
    memset(&m, 0, sizeof(m));

    uint64_t total = 0, pageSize = 0;
    size_t s = sizeof(total);
    sysctlbyname("hw.memsize", &total, &s, NULL, 0);
    s = sizeof(pageSize);
    sysctlbyname("hw.pagesize", &pageSize, &s, NULL, 0);
    m.total = total;
    if (!total || !pageSize) return m;

    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS) {
        return m;
    }

    m.wired      = (uint64_t)vm.wire_count * pageSize;
    m.compressed = (uint64_t)vm.compressor_page_count * pageSize;
    m.app        = (uint64_t)vm.internal_page_count * pageSize;
    m.cached     = (uint64_t)vm.external_page_count * pageSize;
    m.used       = m.app + m.wired + m.compressed;
    m.available  = total > m.used ? total - m.used : 0;
    m.pressurePct = (double)(m.wired + m.compressed) / (double)total;

    // 内核压力等级：1 正常 / 2 警告 / 4 危急
    int raw = 0;
    size_t ls = sizeof(raw);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &raw, &ls, NULL, 0) != 0 || raw <= 0) {
        raw = 1;
    }
    m.pressureRaw = raw;

    // 苹果自己的「系统可用内存百分比」，活动监视器内存压力曲线就是按它画的
    int msl = -1;
    size_t ms = sizeof(msl);
    if (sysctlbyname("kern.memorystatus_level", &msl, &ms, NULL, 0) != 0) msl = -1;
    m.freePct = (msl >= 0 && msl <= 100) ? msl : -1;

    // 对外显示的等级直接跟内核走，与活动监视器一致：
    // 1 正常（绿）/ 2 警告（黄）/ 4 危急（红）。
    // 曾试过「内核告警 + 可用内存低」双条件，结果是活动监视器已经黄色、
    // 我们却显示绿色——因为活动监视器的黄是暗橄榄黄，肉眼容易误判成"图表是空的"。
    // 内核这个值就是苹果 UI 用的信号，别再叠加自定义阈值。
    m.pressure = raw;

    struct xsw_usage swap;
    memset(&swap, 0, sizeof(swap));
    size_t ss = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &ss, NULL, 0) == 0) {
        m.swapUsed = swap.xsu_used;
        m.swapTotal = swap.xsu_total;
    }
    return m;
}

#pragma mark CPU

- (MGCPULoad)readCPUInto:(MGSnapshot *)snap {
    MGCPULoad load = {0, 0, 0};

    natural_t cpuCount = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t infoCount = 0;
    kern_return_t kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
                                           &cpuCount, &info, &infoCount);
    if (kr != KERN_SUCCESS || !info) return load;

    NSMutableArray<NSNumber *> *perCore = [NSMutableArray arrayWithCapacity:cpuCount];
    NSMutableArray<NSNumber *> *perUser = [NSMutableArray arrayWithCapacity:cpuCount];
    NSMutableArray<NSNumber *> *perSys  = [NSMutableArray arrayWithCapacity:cpuCount];

    double totalBusy = 0, totalUser = 0, totalSys = 0, totalAll = 0;

    BOOL comparable = _hasPrevCPU && _prevCPUInfo && _prevCPUCountNatural == cpuCount;

    for (natural_t i = 0; i < cpuCount; i++) {
        double coreUser = 0, coreSys = 0, coreAll = 0;
        if (comparable) {
            processor_cpu_load_info_t cur = (processor_cpu_load_info_t)info + i;
            processor_cpu_load_info_t prev = (processor_cpu_load_info_t)_prevCPUInfo + i;
            uint64_t user = 0, sys = 0, nice = 0, idle = 0;
            for (int s = 0; s < CPU_STATE_MAX; s++) {
                uint32_t nowTicks = cur->cpu_ticks[s];
                if (nowTicks < prev->cpu_ticks[s]) continue;   // 计数器回绕
                uint32_t d = nowTicks - prev->cpu_ticks[s];
                if (s == CPU_STATE_USER) user = d;
                else if (s == CPU_STATE_SYSTEM) sys = d;
                else if (s == CPU_STATE_NICE) nice = d;
                else if (s == CPU_STATE_IDLE) idle = d;
            }
            coreUser = (double)(user + nice);
            coreSys = (double)sys;
            coreAll = coreUser + coreSys + (double)idle;
        }
        double rate = coreAll > 0 ? (coreUser + coreSys) / coreAll : 0;
        [perCore addObject:@(rate)];
        [perUser addObject:@(coreAll > 0 ? coreUser / coreAll : 0)];
        [perSys  addObject:@(coreAll > 0 ? coreSys / coreAll : 0)];

        totalBusy += coreUser + coreSys;
        totalUser += coreUser;
        totalSys  += coreSys;
        totalAll  += coreAll;
    }

    if (_prevCPUInfo) {
        vm_deallocate(mach_task_self(), (vm_address_t)_prevCPUInfo,
                      _prevCPUCount * sizeof(integer_t));
    }
    _prevCPUInfo = info;
    _prevCPUCount = infoCount;
    _prevCPUCountNatural = cpuCount;
    _hasPrevCPU = YES;

    if (totalAll > 0) {
        load.total = MIN(1.0, totalBusy / totalAll);
        load.user = MIN(1.0, totalUser / totalAll);
        load.system = MIN(1.0, totalSys / totalAll);
    }
    snap.coreUsage = perCore;
    snap.coreUser = perUser;
    snap.coreSystem = perSys;
    return load;
}

#pragma mark GPU

- (double)readGPUUtil {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                     IOServiceMatching("IOAccelerator"), &iter) != KERN_SUCCESS) {
        return -1;
    }

    double best = -1;
    io_object_t entry;
    while ((entry = IOIteratorNext(iter))) {
        CFTypeRef stats = IORegistryEntryCreateCFProperty(entry, CFSTR("PerformanceStatistics"),
                                                          kCFAllocatorDefault, 0);
        if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
            CFDictionaryRef d = (CFDictionaryRef)stats;
            double util = mg_cf_double(d, CFSTR("Device Utilization %"));
            if (!isnan(util) && util > best) best = util;
            double used = mg_cf_double(d, CFSTR("In use system memory"));
            if (!isnan(used)) _gpuMemUsed = (uint64_t)used;
            double alloc = mg_cf_double(d, CFSTR("Alloc system memory"));
            if (!isnan(alloc)) _gpuMemAlloc = (uint64_t)alloc;
        }
        if (stats) CFRelease(stats);

        CFTypeRef cores = IORegistryEntryCreateCFProperty(entry, CFSTR("gpu-core-count"),
                                                          kCFAllocatorDefault, 0);
        if (cores && CFGetTypeID(cores) == CFNumberGetTypeID()) {
            int n = 0;
            CFNumberGetValue((CFNumberRef)cores, kCFNumberIntType, &n);
            if (n > 0) _gpuCores = n;
        }
        if (cores) CFRelease(cores);
        IOObjectRelease(entry);
    }
    IOObjectRelease(iter);

    if (best < 0) return -1;
    return MIN(1.0, best / 100.0);
}

#pragma mark 网络 / 磁盘 / 分页

- (MGNetIO)readNetworkWithDelta:(double)dt {
    MGNetIO io;
    memset(&io, 0, sizeof(io));

    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0 || !list) return io;

    double down = 0, up = 0;
    for (struct ifaddrs *ifa = list; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK) continue;
        if ((ifa->ifa_flags & IFF_LOOPBACK) || !(ifa->ifa_flags & IFF_UP)) continue;
        struct if_data *data = (struct if_data *)ifa->ifa_data;
        if (!data) continue;
        down += (double)data->ifi_ibytes;
        up   += (double)data->ifi_obytes;
    }
    freeifaddrs(list);

    io.downTotal = down;
    io.upTotal = up;
    if (dt > 0 && _prevNetDown > 0) {
        double dDown = down - _prevNetDown;
        double dUp = up - _prevNetUp;
        if (dDown >= 0) io.downBps = dDown / dt;
        if (dUp >= 0) io.upBps = dUp / dt;
    }
    _prevNetDown = down;
    _prevNetUp = up;
    return io;
}

- (MGDiskIO)readDiskWithDelta:(double)dt {
    MGDiskIO io;
    memset(&io, 0, sizeof(io));

    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                     IOServiceMatching("IOBlockStorageDriver"), &iter) != KERN_SUCCESS) {
        return io;
    }

    double read = 0, written = 0;
    io_object_t entry;
    while ((entry = IOIteratorNext(iter))) {
        CFTypeRef stats = IORegistryEntryCreateCFProperty(entry, CFSTR("Statistics"),
                                                          kCFAllocatorDefault, 0);
        if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
            double r = mg_cf_double((CFDictionaryRef)stats, CFSTR("Bytes (Read)"));
            double w = mg_cf_double((CFDictionaryRef)stats, CFSTR("Bytes (Write)"));
            if (!isnan(r)) read += r;
            if (!isnan(w)) written += w;
        }
        if (stats) CFRelease(stats);
        IOObjectRelease(entry);
    }
    IOObjectRelease(iter);

    io.readTotal = read;
    io.writeTotal = written;
    if (dt > 0 && _prevDiskRead > 0) {
        double dr = read - _prevDiskRead;
        double dw = written - _prevDiskWrite;
        if (dr >= 0) io.readBps = dr / dt;
        if (dw >= 0) io.writeBps = dw / dt;
    }
    _prevDiskRead = read;
    _prevDiskWrite = written;
    return io;
}

- (MGPaging)readPagingWithDelta:(double)dt {
    MGPaging p;
    memset(&p, 0, sizeof(p));

    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS) {
        return p;
    }
    uint64_t ins = vm.pageins;
    uint64_t outs = vm.pageouts;

    if (dt > 0 && _prevPageIns > 0 && ins >= _prevPageIns) {
        p.pageInRate = (double)(ins - _prevPageIns) / dt;
        p.pageOutRate = (double)(outs - _prevPageOuts) / dt;
    }
    _prevPageIns = ins;
    _prevPageOuts = outs;
    return p;
}

#pragma mark 系统信息

/// 屏幕当前刷新率。NSScreen.maximumFramesPerSecond 在无窗口进程里会返回 0，
/// 而多显示器时 mainScreen 也不稳定，所以以主显示器（菜单栏所在那块）的实际模式为准。
- (double)readDisplayHz {
    double hz = NAN;
    CGDirectDisplayID did = CGMainDisplayID();
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
    if (mode) {
        double r = CGDisplayModeGetRefreshRate(mode);
        if (r > 1) hz = r;
        CFRelease(mode);
    }
    if (isnan(hz)) {
        NSScreen *screen = [NSScreen mainScreen];
        if ([screen respondsToSelector:@selector(maximumFramesPerSecond)]) {
            NSInteger max = screen.maximumFramesPerSecond;
            if (max > 0) hz = max;
        }
    }
    return hz;
}

- (void)fillSystemInfoInto:(MGSnapshot *)snap {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    snap.osVersion = [NSString stringWithFormat:@"%ld.%ld.%ld",
                      (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion];
    snap.uptimeSeconds = NSProcessInfo.processInfo.systemUptime;

    char infoBuf[256] = {0};
    size_t infoLen = sizeof(infoBuf);
    if (sysctlbyname("kern.osrelease", infoBuf, &infoLen, NULL, 0) == 0) {
        snap.kernelVersion = [NSString stringWithUTF8String:infoBuf] ?: @"—";
    }
    memset(infoBuf, 0, sizeof(infoBuf));
    infoLen = sizeof(infoBuf);
    if (sysctlbyname("hw.model", infoBuf, &infoLen, NULL, 0) == 0) {
        snap.modelIdentifier = [NSString stringWithUTF8String:infoBuf] ?: @"—";
    }

    double loads[3] = {0, 0, 0};
    if (getloadavg(loads, 3) == 3) {
        snap.load1 = loads[0];
        snap.load5 = loads[1];
        snap.load15 = loads[2];
    } else {
        snap.load1 = snap.load5 = snap.load15 = NAN;
    }

    int capacity = proc_listallpids(NULL, 0);
    if (capacity > 0) {
        pid_t *pids = calloc((size_t)capacity + 16, sizeof(pid_t));
        if (pids) {
            int n = proc_listallpids(pids, (int)((capacity + 16) * sizeof(pid_t)));
            if (n > 0) snap.processCount = n;
            free(pids);
        }
    }
}

- (void)fillDiskCapacityInto:(MGSnapshot *)snap {
    NSDictionary *attrs = [[NSFileManager defaultManager]
                           attributesOfFileSystemForPath:@"/" error:NULL];
    if (!attrs) return;
    snap.diskTotal = [attrs[NSFileSystemSize] unsignedLongLongValue];
    snap.diskFree  = [attrs[NSFileSystemFreeSize] unsignedLongLongValue];
}

#pragma mark 挂载卷

/// 枚举已挂载卷；同名（如 / 与 /System/Volumes/Data 都叫 Macintosh HD）只保留一个。
static NSSet<NSString *> *MGHiddenVolumeNames(void) {
    static NSSet *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[@"System", @"Preboot", @"Recovery", @"VM",
                                      @"Update", @"iSCPreboot", @"Hardware"]];
    });
    return names;
}

- (NSArray<MGVolumeInfo *> *)readVolumes {
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager]
        mountedVolumeURLsIncludingResourceValuesForKeys:@[
            NSURLVolumeNameKey, NSURLVolumeAvailableCapacityKey,
            NSURLVolumeTotalCapacityKey, NSURLVolumeIsReadOnlyKey]
        options:0];
    if (!urls.count) return @[];

    NSMutableArray<MGVolumeInfo *> *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSSet<NSString *> *hidden = MGHiddenVolumeNames();
    for (NSURL *url in urls) {
        NSDictionary *vals = [url resourceValuesForKeys:@[
            NSURLVolumeNameKey, NSURLVolumeAvailableCapacityKey,
            NSURLVolumeTotalCapacityKey, NSURLVolumeIsReadOnlyKey] error:nil];
        if ([vals[NSURLVolumeIsReadOnlyKey] boolValue]) continue;
        NSString *name = vals[NSURLVolumeNameKey] ?: url.lastPathComponent;
        if (!name.length || [hidden containsObject:name] || [seen containsObject:name]) continue;
        uint64_t total = [vals[NSURLVolumeTotalCapacityKey] unsignedLongLongValue];
        if (!total) continue;
        MGVolumeInfo *v = [[MGVolumeInfo alloc] init];
        v.name = name;
        v.totalBytes = total;
        v.freeBytes = [vals[NSURLVolumeAvailableCapacityKey] unsignedLongLongValue];
        [list addObject:v];
        [seen addObject:name];
    }
    [list sortUsingComparator:^NSComparisonResult(MGVolumeInfo *a, MGVolumeInfo *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    return list;
}

#pragma mark 进程

/// libproc 的 ri_user_time / ri_system_time 单位是 mach absolute time 的 tick，
/// 不是纳秒。Apple Silicon 上 1 tick = 41.667 ns，直接当纳秒用会把占用率算小 24 倍。
static double MGProcTicksToSeconds(uint64_t ticks) {
    static mach_timebase_info_data_t tb;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&tb); });
    double ns = (double)ticks * (double)tb.numer / (double)tb.denom;
    return ns / 1e9;
}

- (NSArray<MGProcessInfo *> *)readTopProcesses {
    int capacity = proc_listallpids(NULL, 0);
    if (capacity <= 0) return @[];

    pid_t *pids = calloc((size_t)capacity + 16, sizeof(pid_t));
    if (!pids) return @[];
    int n = proc_listallpids(pids, (int)((capacity + 16) * sizeof(pid_t)));
    if (n <= 0) { free(pids); return @[]; }

    NSMutableArray<MGProcessInfo *> *list = [NSMutableArray arrayWithCapacity:n];
    NSMutableArray<MGProcessInfo *> *cpuList = [NSMutableArray array];
    NSMutableArray<MGProcessInfo *> *energyList = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSNumber *> *times = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSNumber *> *energies = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSNumber *> *ios = [NSMutableDictionary dictionary];

    CFTimeInterval nowT = CACurrentMediaTime();
    double dt = (_prevProcTimes && _prevProcSampleTime > 0) ? nowT - _prevProcSampleTime : 0;

    for (int i = 0; i < n; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        // V6 拿能耗与磁盘 IO；老系统退回 V2（那时只有 CPU 时间，能耗留 -1）
        struct rusage_info_v6 ri;
        memset(&ri, 0, sizeof(ri));
        BOOL v6 = (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&ri) == 0);
        struct rusage_info_v2 ri2;
        memset(&ri2, 0, sizeof(ri2));
        if (!v6 && proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&ri2) != 0) continue;
        uint64_t footprint = v6 ? ri.ri_phys_footprint : ri2.ri_phys_footprint;
        uint64_t resident = v6 ? ri.ri_resident_size : ri2.ri_resident_size;
        uint64_t userT = v6 ? ri.ri_user_time : ri2.ri_user_time;
        uint64_t sysT  = v6 ? ri.ri_system_time : ri2.ri_system_time;

        // 先算 CPU 占比：最高 CPU 的进程不一定是内存大户，不能只在内存前几名里挑
        uint64_t totalTime = userT + sysT;
        times[@(pid)] = @(totalTime);
        double watts = -1;
        uint64_t ioTotal = 0;
        if (v6) {
            // 纳焦耳。实测本机 ri_billed_energy 恒为 0，真正在跑的是 ri_energy_nj
            uint64_t e = ri.ri_energy_nj ? ri.ri_energy_nj : ri.ri_billed_energy;
            energies[@(pid)] = @(e);
            ioTotal = ri.ri_diskio_bytesread + ri.ri_diskio_byteswritten;
            ios[@(pid)] = @(ioTotal);
            // 能耗速率（瓦）：累计焦耳差 / 墙钟时间。root 进程拿不到（proc_pid_rusage 直接失败）
            if (dt > 0.2) {
                NSNumber *pe = _prevProcEnergy[@(pid)];
                if (pe && e >= pe.unsignedLongLongValue) {
                    watts = (double)(e - pe.unsignedLongLongValue) / 1e9 / dt;
                }
            }
        }
        double pct = 0;
        if (dt > 0.2) {
            NSNumber *prev = _prevProcTimes[@(pid)];
            if (prev) {
                uint64_t pt = prev.unsignedLongLongValue;
                if (totalTime >= pt) {
                    pct = MGProcTicksToSeconds(totalTime - pt) / dt * 100.0;
                    if (pct < 0 || pct >= 10000) pct = 0;
                }
            }
        }

        char nameBuf[256] = {0};
        proc_name(pid, nameBuf, sizeof(nameBuf));
        NSString *name = nameBuf[0] ? [NSString stringWithUTF8String:nameBuf] : nil;
        if (!name.length) continue;

        MGProcessInfo *info = [[MGProcessInfo alloc] init];
        info.pid = pid;
        info.name = name;
        info.footprint = footprint;
        info.residentBytes = resident;
        info.cpuPercent = pct;
        info.hasEnergy = (watts >= 0);
        info.energyWatts = watts;
        if (ioTotal && dt > 0.2) {
            NSNumber *pi = _prevProcIO[@(pid)];
            if (pi && ioTotal >= pi.unsignedLongLongValue) {
                info.ioBytesPerSec = (double)(ioTotal - pi.unsignedLongLongValue) / dt;
            }
        }

        // 能耗榜：真正在烧电的进程。GPU 负载也算在能耗里，比 CPU 榜更贴近「发热」
        if (watts > 0.05) [energyList addObject:info];

        // CPU 榜不受 20 MB 内存门槛影响：iStat 那种轻量高占用进程不能被漏掉
        if (pct > 0.05) {
            [cpuList addObject:info];
            if (!_busiest || pct > _busiest.cpuPercent) _busiest = info;
        }

        if (footprint < 20 * 1024 * 1024) continue;   // 20 MB 以下不进内存榜
        [list addObject:info];
    }
    free(pids);

    [list sortUsingComparator:^NSComparisonResult(MGProcessInfo *a, MGProcessInfo *b) {
        if (a.residentBytes > b.residentBytes) return NSOrderedAscending;
        if (a.residentBytes < b.residentBytes) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    [cpuList sortUsingComparator:^NSComparisonResult(MGProcessInfo *a, MGProcessInfo *b) {
        if (a.cpuPercent > b.cpuPercent) return NSOrderedAscending;
        if (a.cpuPercent < b.cpuPercent) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSUInteger cpuKeep = MIN((NSUInteger)6, cpuList.count);
    _cachedCPUProcesses = [cpuList subarrayWithRange:NSMakeRange(0, cpuKeep)];

    [energyList sortUsingComparator:^NSComparisonResult(MGProcessInfo *a, MGProcessInfo *b) {
        if (a.energyWatts > b.energyWatts) return NSOrderedAscending;
        if (a.energyWatts < b.energyWatts) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSUInteger energyKeep = MIN((NSUInteger)6, energyList.count);
    _cachedEnergyProcesses = [energyList subarrayWithRange:NSMakeRange(0, energyKeep)];

    _prevProcTimes = times;
    _prevProcEnergy = energies;
    _prevProcIO = ios;
    _prevProcSampleTime = nowT;

    NSUInteger keep = MIN((NSUInteger)8, list.count);
    return [list subarrayWithRange:NSMakeRange(0, keep)];
}

#pragma mark 汇总功率

- (MGPower)readPowerWithBattery:(MGBattery)battery {
    MGPower p;
    memset(&p, 0, sizeof(p));
    p.wallW = NAN;
    p.systemLoadW = NAN;
    p.adapterV = NAN;
    p.adapterA = NAN;
    p.onAC = battery.external;
    p.batteryW = battery.watts;

    if (!isnan(_telemetryPowerIn)) p.wallW = _telemetryPowerIn;
    if (!isnan(_telemetrySystemLoad)) p.systemLoadW = _telemetrySystemLoad / 1000.0;
    if (!isnan(_telemetryVoltageIn)) p.adapterV = _telemetryVoltageIn / 1000.0;
    if (!isnan(_telemetryCurrentIn)) p.adapterA = _telemetryCurrentIn / 1000.0;

    // SMC 优先：PDTR = 适配器实际输入，VD0R/ID0R = 适配器电压电流（都是实时的）
    if (!isnan(_smcAdapterV)) p.adapterV = _smcAdapterV;
    if (!isnan(_smcAdapterA)) p.adapterA = _smcAdapterA;
    if (!isnan(_smcAdapterW)) p.wallW = _smcAdapterW;

    // 系统侧功耗 = 适配器输入 − 充进电池的那部分。
    // 不用 PSTR：它是上一个周期的输入回声；不充不放时系统负载本来就等于输入。
    if (!isnan(p.wallW)) {
        double chargeIn = (!isnan(battery.chargeW) && battery.chargeW > 0) ? battery.chargeW : 0;
        p.systemLoadW = p.wallW - chargeIn;
    } else if (!isnan(_smcSystemW)) {
        p.systemLoadW = _smcSystemW;
    }

    if (isnan(p.wallW) && !isnan(_smcSystemW)) p.wallW = _smcSystemW;

    if (_energyEnabled && _energy.available) {
        MGEnergySample s;
        if ([_energy sample:&s]) {
            _lastEnergy = s;
            _hasLastEnergy = YES;
        }
        if (_hasLastEnergy) {
            p.cpuW = _lastEnergy.cpu;
            p.gpuW = _lastEnergy.gpu;
            p.aneW = _lastEnergy.ane;
            p.dramW = _lastEnergy.dram;
            p.socW = _lastEnergy.soc;
            p.hasIOReport = YES;
        }
    }
    return p;
}

@end

// 命令行诊断：把系统口径与三个容量字段并排列出来，便于跨机核对。
void MGPrintBatteryProbe(void) {
    printf("=== MonitorGent 电池读数诊断 ===\n");
    MGSampler *sampler = [[MGSampler alloc] init];
    MGSnapshot *snap = [sampler sampleOnce];
    MGBattery b = snap.battery;

    printf("App 采用健康度 : %s\n",
           isnan(b.healthPercent) ? "—" : [[NSString stringWithFormat:@"%.1f%%", b.healthPercent] UTF8String]);
    printf("设计容量       : %d mAh\n", b.designCapacity);
    printf("最大容量(raw)  : %d mAh  → %s\n", b.rawMaxCapacity,
           (b.designCapacity > 0 && b.rawMaxCapacity > 0)
               ? [[NSString stringWithFormat:@"%.1f%%",
                   (double)b.rawMaxCapacity / b.designCapacity * 100.0] UTF8String] : "—");
    printf("macOS 容量     : %d mAh  → %s\n", b.nominalCapacity,
           (b.designCapacity > 0 && b.nominalCapacity > 0)
               ? [[NSString stringWithFormat:@"%.1f%%",
                   (double)b.nominalCapacity / b.designCapacity * 100.0] UTF8String] : "—");
    printf("循环次数       : %d\n", b.cycleCount);
    printf("系统电量       : %d%%\n", b.percent);
    printf("硬件电量       : %s\n",
           isnan(b.hardwarePercent) ? "—"
               : [[NSString stringWithFormat:@"%.1f%% (%d/%d mAh)",
                   b.hardwarePercent, b.currentCapacity, b.rawMaxCapacity] UTF8String]);

    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    if (blob) {
        CFArrayRef list = IOPSCopyPowerSourcesList(blob);
        for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
            CFTypeRef src = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, i));
            if (!src || CFGetTypeID(src) != CFDictionaryGetTypeID()) continue;
            CFTypeRef cap = CFDictionaryGetValue((CFDictionaryRef)src, CFSTR("Max Capacity"));
            CFTypeRef health = CFDictionaryGetValue((CFDictionaryRef)src, CFSTR("BatteryHealth"));
            printf("IOPS Max Capacity: %s\n", cap ? [[NSString stringWithFormat:@"%@", (__bridge id)cap] UTF8String] : "—");
            printf("IOPS BatteryHealth: %s\n", health ? [[NSString stringWithFormat:@"%@", (__bridge id)health] UTF8String] : "—");
        }
        if (list) CFRelease(list);
        CFRelease(blob);
    }
    printf("适配器额定   : %d W\n", snap.adapterWatts);
    printf("适配器 PD 上限: %d W (%s)\n", snap.adapterMaxWatts,
           snap.adapterDesc.length ? [snap.adapterDesc UTF8String] : "—");
    printf("============================\n");
}
