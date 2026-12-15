//
//  MGSelfTest.m
//  MonitorGent
//

#import "MGSelfTest.h"
#import "MGFixture.h"
#import "MGPanelViewInternal.h"
#import "MGSampler.h"
#import "MGPanelView.h"
#import "MGStatusIcon.h"
#import "MGTheme.h"
#import "MGSpikeFilter.h"
#import "MGProcWatch.h"
#import "MGAnomalyToast.h"
#include <math.h>
#include <stdio.h>

static void MGPrint(double value, const char *unit, const char *label, int decimals) {
    if (isnan(value)) {
        printf("  %-14s %s\n", label, "—（该机型无此传感器/接口）");
        return;
    }
    printf("  %-14s %.*f %s\n", label, decimals, value, unit);
}

int MGMainSelfTest(void) {
    @autoreleasepool {
        MGSampler *sampler = [[MGSampler alloc] init];

        printf("MonitorGent 自检\n");
        printf("  芯片           %s\n", sampler.chipName.UTF8String);
        printf("  SMC            %s\n", sampler.smcAvailable ? "可用" : "不可用");
        printf("  IOReport       %s\n", sampler.energyAvailable ? "可用" : "不可用");

        [sampler sampleOnce];
        [NSThread sleepForTimeInterval:1.05];
        [sampler sampleOnce];
        // 再走两轮：进程能耗/IO 是差分算的，要两轮全量扫描才有值
        [NSThread sleepForTimeInterval:0.55];
        [sampler sampleOnce];
        [NSThread sleepForTimeInterval:0.55];
        MGSnapshot *s = [sampler sampleOnce];

        printf("\n[功率]\n");
        MGPrint(s.power.wallW, "W", "整机输入", 2);
        MGPrint(s.power.systemLoadW, "W", "系统负载", 2);
        MGPrint(s.power.cpuW, "W", "CPU", 3);
        MGPrint(s.power.gpuW, "W", "GPU", 3);
        MGPrint(s.power.aneW, "W", "ANE", 3);
        MGPrint(s.power.dramW, "W", "DRAM", 3);
        MGPrint(s.power.socW, "W", "SoC 合计", 3);
        MGPrint(s.power.adapterV, "V", "适配器电压", 2);
        MGPrint(s.power.adapterA, "A", "适配器电流", 3);
        MGPrint(s.power.batteryW, "W", "电池侧功率", 2);

        printf("\n[温度 °C]\n");
        MGPrint(s.temps.cpuP, "C", "CPU 性能核", 1);
        MGPrint(s.temps.cpuE, "C", "CPU 能效核", 1);
        MGPrint(s.temps.gpu, "C", "GPU", 1);
        MGPrint(s.temps.battery, "C", "电池", 1);
        MGPrint(s.temps.ssd, "C", "SSD", 1);
        MGPrint(s.temps.memoryIO, "C", "内存", 1);
        MGPrint(s.temps.wifi, "C", "无线", 1);

        printf("\n[温度分组 min/avg/max]\n");
        const char *gnames[7] = {"CPU-P", "CPU-E", "GPU", "电池", "SSD", "内存", "无线"};
        for (int g = 0; g < 7; g++) {
            MGTempStat st = s.tempStats.group[g];
            if (st.count == 0 || isnan(st.avg)) {
                printf("  %-8s —\n", gnames[g]);
            } else {
                printf("  %-8s n=%-3d %.1f / %.1f / %.1f °C\n", gnames[g], st.count,
                       st.min, st.avg, st.max);
            }
        }

        printf("\n[CPU]\n");
        printf("  合计           %.1f%%（用户 %.1f%% / 系统 %.1f%%）\n",
               s.cpu.total * 100, s.cpu.user * 100, s.cpu.system * 100);
        printf("  核心数         %lu\n", (unsigned long)s.coreUsage.count);
        printf("  每核           ");
        for (NSNumber *n in s.coreUsage) printf("%.0f%% ", n.doubleValue * 100);
        printf("\n");
        MGPrint(s.gpuUtil < 0 ? NAN : s.gpuUtil * 100, "%", "GPU 利用率", 1);
        printf("  GPU 核心       %d\n", s.gpuCoreCount);
        printf("  GPU 显存       %.0f MB 在用 / %.0f MB 已分配\n",
               s.gpuMemUsed / 1048576.0, s.gpuMemAllocated / 1048576.0);
        MGPrint(s.displayHz, "Hz", "刷新率", 0);
        MGPrint(s.cpuFreqPMHz, "MHz", "P 核频率", 0);
        MGPrint(s.cpuFreqEMHz, "MHz", "E 核频率", 0);
        MGPrint(s.cpuFreqPMaxMHz, "MHz", "P 核最高", 0);

        printf("\n[内存]\n");
        printf("  总量           %.2f GB\n", s.memory.total / 1073741824.0);
        printf("  已用           %.2f GB (%.0f%%)\n", s.memory.used / 1073741824.0,
               s.memory.total ? (double)s.memory.used / (double)s.memory.total * 100.0 : 0);
        printf("  压力           %d 级（显示）/ 内核 %d 级 / 苹果可用 %d%% / 不可回收 %.0f%%\n",
               s.memory.pressure, s.memory.pressureRaw, s.memory.freePct,
               s.memory.pressurePct * 100);
        printf("  组成           App %.2f / 联动 %.2f / 压缩 %.2f / 缓存 %.2f GB\n",
               s.memory.app / 1073741824.0, s.memory.wired / 1073741824.0,
               s.memory.compressed / 1073741824.0, s.memory.cached / 1073741824.0);
        printf("  交换区         %.2f / %.2f GB\n",
               s.memory.swapUsed / 1073741824.0, s.memory.swapTotal / 1073741824.0);
        printf("  分页           读入 %.0f / 写出 %.0f 页/秒\n",
               s.paging.pageInRate, s.paging.pageOutRate);

        printf("\n[电池]\n");
        if (!s.hasBattery) {
            printf("  无电池（台式机或检测失败）\n");
        } else {
            printf("  电量           %d%%\n", s.battery.percent);
            MGPrint(s.battery.temperatureC, "C", "温度", 2);
            MGPrint(s.battery.voltage, "V", "电压", 3);
            MGPrint(s.battery.amperage, "A", "电流", 3);
            MGPrint(s.battery.watts, "W", "功率(V×A)", 2);
            MGPrint(s.battery.chargeW, "W", "电池净功率", 2);
            MGPrint(s.battery.inputW, "W", "适配器输入", 2);
            MGPrint(s.battery.healthPercent, "%", "健康度", 1);
            printf("  循环           %d / %d\n", s.battery.cycleCount, s.battery.designCycleCount);
        }

        printf("\n[网络 / 磁盘]\n");
        printf("  本地 IP        %s\n", s.localIP.length ? s.localIP.UTF8String : "—");
        printf("  公网 IP        %s %s\n",
               s.publicIP.length ? s.publicIP.UTF8String : "（未取到）",
               s.publicIPCountry.length ? s.publicIPCountry.UTF8String : "");
        printf("  Wi-Fi          %s\n", s.wifiSSID.length ? s.wifiSSID.UTF8String : "—");
        MGPrint(s.pingMs, "ms", "延迟", 1);
        printf("  网络           下载 %.1f KB/s  上传 %.1f KB/s\n",
               s.net.downBps / 1024.0, s.net.upBps / 1024.0);
        printf("  累计           下行 %.2f GB  上行 %.2f GB\n",
               s.net.downTotal / 1073741824.0, s.net.upTotal / 1073741824.0);
        printf("  磁盘           读 %.1f KB/s  写 %.1f KB/s\n",
               s.disk.readBps / 1024.0, s.disk.writeBps / 1024.0);

        printf("\n[系统 / 存储]\n");
        printf("  macOS          %s\n", s.osVersion.UTF8String);
        printf("  运行时长       %.1f 小时\n", s.uptimeSeconds / 3600.0);
        printf("  负载均值       %.2f / %.2f / %.2f\n", s.load1, s.load5, s.load15);
        printf("  进程数         %d\n", s.processCount);
        printf("  系统盘         %.1f GB 可用 / 共 %.1f GB\n",
               s.diskFree / 1073741824.0, s.diskTotal / 1073741824.0);
        printf("  挂载卷         %lu 个（逐点温度 %lu 个）\n",
               (unsigned long)s.volumes.count, (unsigned long)s.tempReadings.count);
        for (MGVolumeInfo *v in s.volumes) {
            printf("    %-20s %.1f GB 可用 / %.1f GB\n", v.name.UTF8String ?: "—",
                   v.freeBytes / 1073741824.0, v.totalBytes / 1073741824.0);
        }

        printf("\n[进程 Top 5（内存）]\n");
        NSUInteger shown = MIN((NSUInteger)5, s.topProcesses.count);
        for (NSUInteger i = 0; i < shown; i++) {
            MGProcessInfo *p = s.topProcesses[i];
            printf("  %-30s 驻留%7.1f MB 足迹%7.1f MB  %5.1f%%\n", p.name.UTF8String,
                   p.residentBytes / 1048576.0, p.footprint / 1048576.0, p.cpuPercent);
        }

        printf("\n[进程 Top 5（CPU）]\n");
        NSUInteger cpuShown = MIN((NSUInteger)5, s.topCPUProcesses.count);
        for (NSUInteger i = 0; i < cpuShown; i++) {
            MGProcessInfo *p = s.topCPUProcesses[i];
            printf("  %-30s 驻留%7.1f MB 足迹%7.1f MB  %5.1f%%\n", p.name.UTF8String,
                   p.residentBytes / 1048576.0, p.footprint / 1048576.0, p.cpuPercent);
        }

        printf("\n[进程能耗 Top 5（瓦）]\n");
        if (!s.topEnergyProcesses.count) {
            printf("  还没有能耗样本（需要至少两轮全量扫描，且该进程对本用户可见）\n");
        }
        NSUInteger eShown = MIN((NSUInteger)5, s.topEnergyProcesses.count);
        for (NSUInteger i = 0; i < eShown; i++) {
            MGProcessInfo *p = s.topEnergyProcesses[i];
            printf("  %-30s 能耗%7.2f W   CPU%6.1f%%   盘读写%8.1f KB/s\n",
                   p.name.UTF8String, p.energyWatts, p.cpuPercent, p.ioBytesPerSec / 1024.0);
        }

        BOOL iconOK = MGStatusIconRunSelfTest();
        printf("\n");
        BOOL procOK = [MGProcWatch runSelfTest];
        printf("\n");
        BOOL toastOK = [MGAnomalyToast runSelfTest];

        printf("\n");
        return (iconOK && procOK && toastOK) ? 0 : 1;
    }
}

#pragma mark - 离屏渲染

/// 离屏渲染用的背板：面板在玻璃风格下是透明的，必须有一层真实绘制的底色，
/// 否则 cacheDisplay 出来的图会是白底 + 白字。
@interface MGRenderBackdrop : NSView
@property (nonatomic, strong) NSColor *fill;
@end

@implementation MGRenderBackdrop
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    [self.fill setFill];
    NSRectFill(self.bounds);
}
@end

static int MGRenderPanelCommon(MGSnapshot *snap,
                             NSArray<NSNumber *> *power, NSArray<NSNumber *> *temp,
                             NSArray<NSNumber *> *mem, NSArray<NSNumber *> *cpuUser,
                             NSArray<NSNumber *> *cpuSystem, NSArray<NSNumber *> *netDown,
                             NSArray<NSNumber *> *netUp, NSArray<NSNumber *> *diskRead,
                             NSArray<NSNumber *> *diskWrite, NSInteger page,
                             BOOL dark, const char *path);

int MGRenderToastToPNG(const char *path, BOOL dark) {
    @autoreleasepool {
        NSDictionary *summary = @{@"count": @1, @"name": @"MGHeatTest", @"score": @100,
                                  @"ratio": @65.0, @"mins": @1.0, @"watts": @5.2, @"bg": @YES,
                                  @"reason": @"能耗是自身基线 65.0 倍 · 不在前台、无可见窗口 · 已持续 1 分钟 · 同期整机升温 +9.2°C"};
        NSImage *img = [MGAnomalyToast renderImageWithSummary:summary dark:dark];
        NSBitmapImageRep *rep = nil;
        for (NSImageRep *r in img.representations) {
            if ([r isKindOfClass:NSBitmapImageRep.class]) { rep = (NSBitmapImageRep *)r; break; }
        }
        if (!rep) {
            NSData *tiff = [img TIFFRepresentation];
            rep = [NSBitmapImageRep imageRepWithData:tiff];
        }
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (![png writeToFile:[NSString stringWithUTF8String:path] atomically:YES]) return 2;
        printf("弹窗已渲染: %s  (%.0f × %.0f)\n", path, img.size.width, img.size.height);
        return 0;
    }
}

int MGRenderPanelToPNG(const char *path, BOOL dark, NSInteger page) {
    @autoreleasepool {
        MGSampler *sampler = [[MGSampler alloc] init];
        // 采 4 次：功率需要两帧差值，进程 CPU 占比需要两次全量扫描（每 3 个 tick 一次）
        [sampler sampleOnce];
        [NSThread sleepForTimeInterval:1.05];
        [sampler sampleOnce];
        [NSThread sleepForTimeInterval:0.45];
        [sampler sampleOnce];
        [NSThread sleepForTimeInterval:0.45];
        MGSnapshot *snap = [sampler sampleOnce];

        // 造最近 60 个点的趋势，让迷你曲线有形状可看
        NSMutableArray<NSNumber *> *power = [NSMutableArray array];
        NSMutableArray<NSNumber *> *temp = [NSMutableArray array];
        NSMutableArray<NSNumber *> *mem = [NSMutableArray array];
        NSMutableArray<NSNumber *> *cpuUser = [NSMutableArray array];
        NSMutableArray<NSNumber *> *cpuSystem = [NSMutableArray array];
        NSMutableArray<NSNumber *> *netDown = [NSMutableArray array];
        NSMutableArray<NSNumber *> *netUp = [NSMutableArray array];
        NSMutableArray<NSNumber *> *diskRead = [NSMutableArray array];
        NSMutableArray<NSNumber *> *diskWrite = [NSMutableArray array];

        double wall = isnan(snap.power.wallW) ? 8.0 : snap.power.wallW;
        double cpuT = fmax(snap.temps.cpuP, snap.temps.cpuE);
        if (isnan(cpuT)) cpuT = 55;
        double usedPct = snap.memory.total
            ? (double)snap.memory.used / (double)snap.memory.total : 0.5;

        double netBase = MAX(snap.net.downBps, 240 * 1024.0);
        double upBase = MAX(snap.net.upBps, 36 * 1024.0);
        double readBase = MAX(snap.disk.readBps, 120 * 1024.0);
        double writeBase = MAX(snap.disk.writeBps, 64 * 1024.0);

        for (int i = 0; i < 60; i++) {
            double w = wall + sin(i * 0.42) * 0.9 + sin(i * 0.13) * 1.6;
            [power addObject:@(MAX(0.4, w))];
            [temp addObject:@(cpuT - (60 - i) * 0.12 + sin(i * 0.3) * 1.4)];
            [mem addObject:@(usedPct - (60 - i) * 0.0009)];
            [cpuUser addObject:@(0.18 + 0.12 * fabs(sin(i * 0.19)))];
            [cpuSystem addObject:@(0.05 + 0.06 * fabs(sin(i * 0.31 + 1.0)))];

            double burst = (i % 17 < 3) ? 2.4 : 1.0;
            [netDown addObject:@(netBase * burst * (0.55 + 0.45 * fabs(sin(i * 0.17))))];
            [netUp addObject:@(upBase * (0.4 + 0.6 * fabs(sin(i * 0.21 + 1.0))))];
            [diskRead addObject:@(readBase * burst * (0.3 + 0.7 * fabs(sin(i * 0.13 + 2.0))))];
            [diskWrite addObject:@(writeBase * (0.25 + 0.75 * fabs(sin(i * 0.19 + 0.4))))];
        }

        return MGRenderPanelCommon(snap, power, temp, mem, cpuUser, cpuSystem,
                                   netDown, netUp, diskRead, diskWrite,
                                   page, dark, path);
    }
}

int MGRenderTempIconsToPNG(const char *path) {
    @autoreleasepool {
        NSImage *sheet = MGTempIconSheet(120);
        NSData *tiff = [sheet TIFFRepresentation];
        NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
        if (!rep) return 1;
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!png) return 2;
        BOOL ok = [png writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
        if (ok) printf("温度计对照图: %s\n", path);
        return ok ? 0 : 3;
    }
}

int MGMainWatch(int seconds) {
    @autoreleasepool {
        if (seconds <= 0) seconds = 12;
        MGSampler *sampler = [[MGSampler alloc] init];
        [sampler sampleOnce];               // 先出一帧建立差分基准（网络/磁盘速率需要）
        [NSThread sleepForTimeInterval:1.0];

        printf("  t     输入W  系统W   SoC   CPU   GPU   ANE  DRAM | 电池A   电池W | 电量  CPU%%  内存%%  电池°C\n");
        for (int i = 0; i < seconds; i++) {
            MGSnapshot *s = [sampler sampleOnce];
            double memPct = s.memory.total ? (double)s.memory.used / (double)s.memory.total * 100.0 : NAN;
            printf("%4ds  %6.2f %6.2f %5.2f %5.2f %5.2f %5.2f %5.2f | %5.2f %7.2f | %3d%%  %5.1f  %5.1f   %5.1f\n",
                   i,
                   s.power.wallW, s.power.systemLoadW, s.power.socW,
                   s.power.cpuW, s.power.gpuW, s.power.aneW, s.power.dramW,
                   s.battery.amperage, s.battery.chargeW,
                   s.battery.percent, s.cpu.total * 100.0, memPct, s.battery.temperatureC);
            fflush(stdout);
            [NSThread sleepForTimeInterval:1.0];
        }
        return 0;
    }
}

#pragma mark - 悬停自检

/// 造一个鼠标事件。视图是翻转坐标系，窗口坐标 y 需要翻一次。
static NSEvent *MGMouseEvent(NSEventType type, NSPoint viewPoint, NSWindow *win, CGFloat viewH) {
    NSPoint where = NSMakePoint(viewPoint.x, viewH - viewPoint.y);
    // exited/entered 只能用 enterExitEventWithType: 造，mouseEventWithType: 会抛异常
    if (type == NSEventTypeMouseExited || type == NSEventTypeMouseEntered) {
        return [NSEvent enterExitEventWithType:type
                                      location:where
                                 modifierFlags:0
                                     timestamp:0
                                  windowNumber:win.windowNumber
                                       context:nil
                                   eventNumber:0
                                trackingNumber:0
                                      userData:NULL];
    }
    return [NSEvent mouseEventWithType:type
                              location:where
                         modifierFlags:0
                             timestamp:0
                          windowNumber:win.windowNumber
                               context:nil
                           eventNumber:0
                            clickCount:0
                              pressure:0];
}

int MGMainHoverTest(void) {
    @autoreleasepool {
        MGSampler *sampler = [[MGSampler alloc] init];
        [sampler sampleOnce];
        [NSThread sleepForTimeInterval:1.0];
        MGSnapshot *snap = [sampler sampleOnce];

        MGPanelView *panel = [[MGPanelView alloc] initWithFrame:
                              NSMakeRect(0, 0, [MGPanelView panelWidth], 900)];
        panel.glassEnabled = NO;
        panel.snapshot = snap;

        NSSize base = [panel fittingSizeForSnapshot:snap];
        NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, base.width, base.height)
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        [win.contentView addSubview:panel];
        panel.frame = win.contentView.bounds;
        [panel fittingSizeForSnapshot:snap];

        int fails = 0;
#define MGCHECK(name, cond) do { \
        BOOL ok_ = (cond); \
        printf("  %-26s %s\n", name, ok_ ? "OK" : "FAIL"); \
        if (!ok_) fails++; \
    } while (0)

        printf("基础高度 %.0f\n", base.height);

        NSRect power = [panel cardRectForKey:@"ov.power"];
        printf("功率卡 %.0f,%.0f %.0fx%.0f\n", power.origin.x, power.origin.y,
               power.size.width, power.size.height);
        MGCHECK("功率卡已登记", power.size.height > 100);

        NSPoint inPower = NSMakePoint(NSMidX(power), NSMidY(power));
        [panel mouseMoved:MGMouseEvent(NSEventTypeMouseMoved, inPower, win, base.height)];
        NSSize hovered = [panel fittingSizeForSnapshot:snap];
        MGCHECK("悬停功率卡 +60pt", fabs((hovered.height - base.height) - 60) < 0.6);

        NSRect powerExpanded = [panel cardRectForKey:@"ov.power"];
        MGCHECK("卡片矩形同步变高", fabs(powerExpanded.size.height - power.size.height - 60) < 0.6);

        // 面板改尺寸时 AppKit 可能补发一次「位置还在视图内」的 mouseExited。
        [panel mouseExited:MGMouseEvent(NSEventTypeMouseExited, inPower, win, base.height)];
        MGCHECK("视图内 mouseExited 不收卡", fabs([panel fittingSizeForSnapshot:snap].height
                                             - hovered.height) < 0.6);

        // 换到温度卡：功率卡必须收回，温度卡展开（两张卡详情都是 3 行 = 60pt）
        NSRect temp = [panel cardRectForKey:@"ov.temp"];
        NSPoint inTemp = NSMakePoint(NSMidX(temp), NSMinY(temp) + 20);
        [panel mouseMoved:MGMouseEvent(NSEventTypeMouseMoved, inTemp, win, base.height)];
        NSSize tempHovered = [panel fittingSizeForSnapshot:snap];
        MGCHECK("换卡后高度=基础+60", fabs((tempHovered.height - base.height) - 60) < 0.6);
        MGCHECK("原来的功率卡已收回",
                fabs([panel cardRectForKey:@"ov.power"].size.height - power.size.height) < 0.6);
        MGCHECK("温度卡已展开",
                [panel cardRectForKey:@"ov.temp"].size.height > temp.size.height + 10);

        // 真离开：退出视图
        [panel mouseExited:MGMouseEvent(NSEventTypeMouseExited,
                                        NSMakePoint(-40, inTemp.y), win, base.height)];
        MGCHECK("离开视图后恢复原高度",
                fabs([panel fittingSizeForSnapshot:snap].height - base.height) < 0.6);

        // 页签区域不该触发展开
        [panel mouseMoved:MGMouseEvent(NSEventTypeMouseMoved,
                                       NSMakePoint(60, 60), win, base.height)];
        MGCHECK("页签行不展开",
                fabs([panel fittingSizeForSnapshot:snap].height - base.height) < 0.6);

        printf(fails == 0 ? "悬停自检全部通过\n" : "悬停自检失败 %d 项\n", fails);
        return fails ? 1 : 0;
    }
}

static int MGRenderPanelCommon(MGSnapshot *snap,
                             NSArray<NSNumber *> *power, NSArray<NSNumber *> *temp,
                             NSArray<NSNumber *> *mem, NSArray<NSNumber *> *cpuUser,
                             NSArray<NSNumber *> *cpuSystem, NSArray<NSNumber *> *netDown,
                             NSArray<NSNumber *> *netUp, NSArray<NSNumber *> *diskRead,
                             NSArray<NSNumber *> *diskWrite, NSInteger page,
                             BOOL dark, const char *path) {
    @autoreleasepool {
        MGPanelView *panel = [[MGPanelView alloc] initWithFrame:NSMakeRect(0, 0, [MGPanelView panelWidth], 100)];
        panel.snapshot = snap;
        panel.powerHistory = power;
        panel.tempHistory = temp;
        panel.memoryHistory = mem;
        panel.cpuUserHistory = cpuUser;
        panel.cpuSystemHistory = cpuSystem;
        panel.netDownHistory = netDown;
        panel.netUpHistory = netUp;
        panel.diskReadHistory = diskRead;
        panel.diskWriteHistory = diskWrite;
        panel.refreshText = @"1.0s";
        panel.page = (MGPage)page;

        // 「历史」页的数据由宿主回灌，离屏渲染时用 fixture 顶上
        if (page == MGPageHistory) {
            // 金标固定用 7 天档 + 打开对比：这样第 5 页同时能看到三档 chip、对比开关和虚线
            panel.historyRange = MGHistoryRange7D;
            panel.historySeries = MGFixtureHistorySeries(MGHistoryRange7D);
            panel.throttleState = MGFixtureThrottle();
            panel.alertEvents = MGFixtureAlerts();
            panel.historyTodaySummary = MGFixtureTodaySummary();
            panel.historyStorageText = MGFixtureStorageText();
            panel.historyDailyBoard = MGFixtureDailyBoard();
            panel.historyThrottleDays = MGFixtureThrottleDays();
            panel.historyAlertDays = MGFixtureAlertDays();
            panel.historyPreviousSeries = MGFixturePreviousSeries();
            [panel setCompareEnabledForFixture:YES];
        }
        // 离屏核对「后台异常」命中态：MG_RENDER_PROCWATCH=WorkGent,82,3.4,120
        const char *pwEnv = getenv("MG_RENDER_PROCWATCH");
        if (!pwEnv) {
            panel.procWatchSummary = @{@"count": @0, @"today": @0, @"logged": @0};
        } else {
            NSArray *f = [[NSString stringWithUTF8String:pwEnv] componentsSeparatedByString:@","];
            panel.procWatchSummary = @{
                @"count": @1,
                @"name": f.count > 0 ? f[0] : @"WorkGent",
                @"score": @(f.count > 1 ? [f[1] doubleValue] : 82),
                @"watts": @(f.count > 2 ? [f[2] doubleValue] : 3.4),
                @"mins": @(f.count > 3 ? [f[3] doubleValue] : 4),
                @"bg": @YES,
                @"ratio": @(f.count > 5 ? [f[5] doubleValue] : 6.8),
                @"today": @(f.count > 4 ? [f[4] integerValue] : 2),
                @"reason": @"能耗是自身基线 6.8 倍 · 不在前台、无可见窗口 · 已持续 4 分钟",
            };
        }

        const char *maxH = getenv("MG_MAX_HEIGHT");   // 验证高度收敛：MG_MAX_HEIGHT=900
        if (maxH && atof(maxH) > 0) panel.maxHeight = atof(maxH);

        // 离屏核对「悬停展开」：MG_HOVER_CARD=ov.power 之类
        const char *hoverKey = getenv("MG_HOVER_CARD");
        if (hoverKey && *hoverKey) {
            [panel forceHoverCard:[NSString stringWithUTF8String:hoverKey]];
        }

        NSSize size = [panel fittingSizeForSnapshot:snap];
        panel.frame = NSMakeRect(0, 0, size.width, size.height);

        // 离屏核对曲线读数：MG_RENDER_HOVER=0 表示把鼠标摆到第 0 张曲线卡上
        const char *hoverSlot = getenv("MG_RENDER_HOVER");
        if (hoverSlot && *hoverSlot) [panel hoverFixtureChartInSlot:atoi(hoverSlot)];
        const char *hoverHeat = getenv("MG_RENDER_HEAT");
        if (hoverHeat && *hoverHeat) [panel hoverFixtureHeatBar:atoi(hoverHeat)];

        // 容器负责模拟 popover 的底色，方便看深浅两种外观
        // 离屏视图既不在窗口里、又没被 display，cacheDisplay 不会触发 drawRect。
        // 干脆建好 2x 位图上下文后直接调用 drawRect:，绘制代码本身与线上完全一致。
        panel.appearance = [NSAppearance appearanceNamed:
                            dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        NSColor *backdrop = dark
            ? [NSColor colorWithSRGBRed:0.20 green:0.20 blue:0.23 alpha:1.0]
            : [NSColor colorWithSRGBRed:0.93 green:0.93 blue:0.95 alpha:1.0];
        panel.renderBackdrop = backdrop;
        // 离屏没有真实毛玻璃。默认按线上默认的「实心」渲染，才能核对真机观感；
        // 想单独看玻璃光效时设 MG_RENDER_GLASS=1。
        panel.glassEnabled = getenv("MG_RENDER_GLASS") ? YES : NO;

        // 面板是翻转坐标系。手写 CTM 翻转绕不过 AppKit 的文字绘制（文字会倒过来），
        // 必须用 lockFocusFlipped:，让 NSGraphicsContext 自己知道这是翻转环境。
        // 同时用 performAsCurrentDrawingAppearance 让 dynamicProvider 颜色按 panel 的
        // appearance 解析，否则浅色模式会把本该是深色的文字渲染成白色（白底白字）。
        NSImage *canvas = [[NSImage alloc] initWithSize:size];
        [panel.appearance performAsCurrentDrawingAppearance:^{
            [canvas lockFocusFlipped:YES];
            [backdrop setFill];
            NSRectFill(NSMakeRect(0, 0, size.width, size.height));
            [panel drawRect:panel.bounds];
            [canvas unlockFocus];
        }];

        NSBitmapImageRep *rep = nil;
        for (NSImageRep *r in canvas.representations) {
            if ([r isKindOfClass:NSBitmapImageRep.class]) { rep = (NSBitmapImageRep *)r; break; }
        }
        if (!rep) {
            NSData *tiff = [canvas TIFFRepresentation];
            rep = [NSBitmapImageRep imageRepWithData:tiff];
        }
        if (!rep) return 2;

        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!png) return 3;
        BOOL ok = [png writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
        if (ok) {
            printf("面板已渲染: %s  (%.0f × %.0f, 第 %ld 页)\n", path, size.width, size.height,
                   (long)page);
        }
        return ok ? 0 : 4;
    }
}

int MGRenderFixtureToPNG(const char *path, BOOL dark, NSInteger page) {
    @autoreleasepool {
        // 金标基准日：2026-12-09（周三）23:00（跟现存金标一致）。fixture 里的「今天/昨天」「近 7 天」标签都以它为基准，
        // 否则每过一天星期标签就转一格，金标必然对不上（之前的 0.15.1 金标就是这么漂掉的）。
        NSDateComponents *fixed = [[NSDateComponents alloc] init];
        fixed.year = 2026; fixed.month = 12; fixed.day = 9; fixed.hour = 23;
        NSDate *fixedDate = [[NSCalendar currentCalendar] dateFromComponents:fixed];
        MGSetNowOverride(fixedDate ? [fixedDate timeIntervalSince1970] : 0);
        NSArray<NSNumber *> *power, *temp, *mem, *cu, *cs, *nd, *nu, *dr, *dw;
        MGFixtureHistories(&power, &temp, &mem, &cu, &cs, &nd, &nu, &dr, &dw);
        return MGRenderPanelCommon(MGFixtureSnapshot(), power, temp, mem, cu, cs,
                                   nd, nu, dr, dw, page, dark, path);
    }
}

int MGMainHistorySelfTest(void) {
    @autoreleasepool {
        BOOL history = [MGHistory runSelfTest];
        BOOL throttle = [MGThrottle runSelfTest];
        BOOL alerts = [MGAlerts runSelfTest];
        BOOL spike = [MGSpikeFilter runSelfTest];

        if (history && throttle && alerts && spike) {
            printf("四大模块自检: ✓ 全部通过\n");
            return 0;
        }
        printf("四大模块自检: ✗ 历史=%s 降频=%s 告警=%s 尖峰=%s\n",
               history ? "ok" : "fail", throttle ? "ok" : "fail",
               alerts ? "ok" : "fail", spike ? "ok" : "fail");
        return 1;
    }
}

int MGMainHistoryDump(void) {
    @autoreleasepool {
        MGHistory *h = [MGHistory shared];
        printf("%s\n", h.debugSummary.UTF8String);

        // 顺带验一下 hover 读数依赖的时间轴：预取 7 天档，等后台块回来，打印首尾时刻
        __block BOOL done = NO;
        [h prefetchRange:MGHistoryRange7D completion:^{ done = YES; }];
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:2.0];
        while (!done && [limit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        NSArray<NSNumber *> *ts = [h cachedTimestampsForRange:MGHistoryRange7D];
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"MM-dd HH:mm";
        if (ts.count >= 2) {
            NSString *line = [NSString stringWithFormat:@"7 天档时间轴 %lu 点  %@ → %@  步长 %.0f 秒",
                              (unsigned long)ts.count,
                              [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:ts.firstObject.doubleValue]],
                              [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:ts.lastObject.doubleValue]],
                              ts[1].doubleValue - ts[0].doubleValue];
            printf("%s\n", line.UTF8String);
        } else {
            printf("7 天档时间轴：空（预取未完成）\n");
        }

        // 再验「本周最热的一刻」：柱子标题行现在报的就是这两个值
        __block BOOL boardDone = NO;
        [h prefetchDailyBoardWithCompletion:^{ boardDone = YES; }];
        NSDate *boardLimit = [NSDate dateWithTimeIntervalSinceNow:2.0];
        while (!boardDone && [boardLimit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        NSDictionary<NSString *, id> *board = [h cachedDailyBoard] ?: @{};
        if (board[@"tempPeakTs"]) {
            NSDateFormatter *pf = [[NSDateFormatter alloc] init];
            pf.dateFormat = @"MM-dd HH:mm";
            NSString *line = [NSString stringWithFormat:@"近 7 天峰值 %@ · %.1f°C",
                              [pf stringFromDate:[NSDate dateWithTimeIntervalSince1970:
                                                  [board[@"tempPeakTs"] doubleValue]]],
                              [board[@"tempPeakValue"] doubleValue]];
            printf("%s\n", line.UTF8String);
        } else {
            printf("近 7 天峰值：无数据\n");
        }
        return 0;
    }
}

int MGMainHistoryExport(const char *path, BOOL json) {
    @autoreleasepool {
        NSError *err = nil;
        BOOL ok = [[MGHistory shared] exportToPath:[NSString stringWithUTF8String:path]
                                              json:json error:&err];
        if (!ok) {
            printf("导出失败：%s\n", err.localizedDescription.UTF8String ?: "未知原因");
            return 1;
        }
        printf("已导出：%s\n", path);
        return 0;
    }
}
