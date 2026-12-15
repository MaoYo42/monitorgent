//
//  MGStatusIcon.h
//  MonitorGent
//
//  菜单栏图标的绘制：一个竖排胶囊液柱，液柱高度 = 压力百分比，颜色 = 压力等级
//  （绿 正常 / 黄 偏紧 / 红 危急），与「活动监视器」的内存压力配色一致。
//
//  图标必须是彩色（isTemplate = NO），否则会被菜单栏统一染成单色。
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// 菜单栏压力标记的两种画法：竖排胶囊液柱（默认，与 0.9 起一致）/ 空心圆环进度弧
typedef NS_ENUM(NSInteger, MGGaugeStyle) {
    MGGaugeStylePill = 0,
    MGGaugeStyleRing = 1,
};

/// 压力等级配色：1/0 绿、2 黄、4 红（兼容更高的等级值）
NSColor *MGPressureRingColor(int level);

/// 空心圆环：淡轨道 + 从 12 点顺时针扫过的彩色进度弧，圆心留空（0% 时只剩轨道圈）
void MGDrawGaugeRing(NSRect box, double fraction, NSColor *color, BOOL dark);

/// 环 / 胶囊在给定边长里占的宽度，合成图排布用它算间距
CGFloat MGGaugeIconWidth(MGGaugeStyle style, CGFloat pointSize);

/// 生成菜单栏图标（胶囊液柱）。fraction 0…1，pointSize 通常 16，scale 取屏幕的 backingScaleFactor
/// dark=YES 用白色描边（深色菜单栏），NO 用深灰描边（浅色菜单栏）
NSImage *MGPressureRingImage(double fraction, int level, CGFloat pointSize, CGFloat scale,
                            BOOL dark);

/// 把三档颜色与液柱高度拼成一张对照图（自检用）
NSImage *MGPressureIconSheet(CGFloat cellSize);
NSImage *MGPressureIconSheetStyle(CGFloat cellSize, MGGaugeStyle style);

/// 菜单栏标记自检：环宽 / 0% 空环 / 50% 顺时针 / 100% 满环 / 合成图宽度（返回 NO 表示有失败项）
BOOL MGStatusIconRunSelfTest(void);

#pragma mark - 温度计（菜单栏副读数）

/// 温度分色：battery=YES 用电池阈值（蓝/绿/橙/红），否则用 SoC 阈值
NSColor *MGTempBandColor(double celsius, BOOL battery);

/// 带颜色的温度计图标：空心轮廓 + 分色液柱，贴近 macOS 菜单栏参考图
/// celsius 为 NAN 时画灰色空管；pointSize 为高度，scale 为屏幕 backing scale
/// dark=YES 用白色轮廓（深色菜单栏），NO 用深灰轮廓（浅色菜单栏）
NSImage *MGThermometerImage(double celsius, BOOL battery, CGFloat pointSize,
                            CGFloat scale, BOOL dark);

/// 菜单栏合成图：压力标记 压力数 ｜ 温度计 温度数（文字一并画进位图，精确控制排布）
/// ringText / tempText 传 nil 或空串则不占位；badge 在压力标记右上角点一个点：
/// 0=无，1=红（正在降频），2=黄（后台有异常进程）
/// gaugeStyle 决定第一个标记是胶囊液柱还是空心圆环，其余排布完全一致
NSImage *MGStatusCompositeImage(double ringFrac, int pressureLevel, NSString * _Nullable ringText,
                                BOOL showThermometer, double tempC, BOOL batteryTemp,
                                NSString * _Nullable tempText,
                                CGFloat ringSize, CGFloat scale, BOOL dark,
                                int badge, MGGaugeStyle gaugeStyle);

/// 温度计低/中/高对照图（自检用）
NSImage *MGTempIconSheet(CGFloat cellH);

NS_ASSUME_NONNULL_END
