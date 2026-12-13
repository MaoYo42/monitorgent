//
//  MGTheme.m
//  MonitorGent
//

#import "MGTheme.h"

const CGFloat kMGWidth    = 360;   // 面板宽度
const CGFloat kMGPad      = 12;    // 面板外边距
const CGFloat kMGCardPad  = 14;    // 卡片内边距
const CGFloat kMGRadius   = 18;    // 卡片圆角
const CGFloat kMGGap      = 10;    // 卡片间距
const CGFloat kMGTabH     = 26;    // 页签高度

/// 入场/切页时让环形仪表的弧长从 0 扫到目标值（1 = 不限制）
CGFloat gMGRingSweep = 1.0;
/// 0…1 循环，驱动趋势图末端的呼吸光点
CGFloat gMGPulse = 1.0;
/// 0…1：新样本到达后趋势图从右向左滑入的进度（1 = 已就位）
CGFloat gMGScrollPhase = 1.0;

#pragma mark - 颜色
NSColor *MGRGB(double r, double g, double b) {
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
}

NSColor *MGAdaptive(double darkWhite, double darkAlpha,
                    double lightWhite, double lightAlpha) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        NSString *match = [appearance bestMatchFromAppearancesWithNames:
                           @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        BOOL dark = [match isEqualToString:NSAppearanceNameDarkAqua];
        return dark ? [NSColor colorWithWhite:darkWhite alpha:darkAlpha]
                    : [NSColor colorWithWhite:lightWhite alpha:lightAlpha];
    }];
}

/// 同上，但按 RGB 给值（压力三色这类彩色文字用；MGAdaptive 只能给灰度）
NSColor *MGAdaptiveRGB(double dr, double dg, double db,
                       double lr, double lg, double lb) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        NSString *match = [appearance bestMatchFromAppearancesWithNames:
                           @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        BOOL dark = [match isEqualToString:NSAppearanceNameDarkAqua];
        return dark ? [NSColor colorWithSRGBRed:dr green:dg blue:db alpha:1.0]
                    : [NSColor colorWithSRGBRed:lr green:lg blue:lb alpha:1.0];
    }];
}

// 这些颜色每帧要被调用几十次，必须复用实例：
// NSColor 的 dynamicProvider 每次调用都会新建对象，60/120fps 下就是明显的堆压力。
#define MG_CACHED_COLOR(name, expr) \
    NSColor *name(void) { \
        static NSColor *c; static dispatch_once_t once; \
 dispatch_once(&once, ^{ c = (expr); }); \
        return c; \
    }

MG_CACHED_COLOR(MGCardFill,    MGAdaptive(1.0, 0.09, 1.0, 0.55))
MG_CACHED_COLOR(MGCardBorder,  MGAdaptive(1.0, 0.11, 0.0, 0.05))
MG_CACHED_COLOR(MGTrackFill,   MGAdaptive(1.0, 0.10, 0.0, 0.07))
MG_CACHED_COLOR(MGSecondary,   MGAdaptive(1.0, 0.66, 0.0, 0.60))
MG_CACHED_COLOR(MGTertiary,    MGAdaptive(1.0, 0.44, 0.0, 0.44))
MG_CACHED_COLOR(MGSelHover,    MGAdaptive(1.0, 0.06, 0.0, 0.045))
MG_CACHED_COLOR(MGDivider,     MGAdaptive(1.0, 0.18, 0.0, 0.10))

#pragma mark - 语义色与字体

NSColor *MGAccentPower(void) { return MGRGB(0.30, 0.76, 0.88); }

NSColor *MGAccentMem(void)   { return MGRGB(0.45, 0.55, 0.98); }

NSColor *MGAccentSystem(void){ return MGRGB(0.93, 0.42, 0.62); }

NSColor *MGAccentBatt(void)  { return MGRGB(0.32, 0.78, 0.47); }

NSColor *MGAccentWarm(void)  { return MGRGB(0.98, 0.65, 0.24); }

NSColor *MGAccentDanger(void){ return MGRGB(0.95, 0.35, 0.36); }

NSColor *MGAccentViolet(void){ return MGRGB(0.66, 0.52, 0.95); }

/// 系统强调色：跟随 macOS「系统设置 → 外观 → 强调色」，dynamic 颜色深浅自动适配。
/// 只用于中性交互选中态；分类序列色与绿/橙/红语义色保持固定，保证曲线可区分、状态不失真。
NSColor *MGAccentSystemTint(void) {
    static NSColor *c; static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [NSColor controlAccentColor]; });
    return c;
}

// 内存构成四色（对齐活动监视器内存环的观感：蓝=App、粉=联动、黄=已压缩、灰=可用）
NSColor *MGMemApp(void)   { return MGRGB(0.31, 0.58, 1.00); }  // 蓝

NSColor *MGMemWired(void) { return MGRGB(1.00, 0.38, 0.64); }  // 粉

NSColor *MGMemComp(void)  { return MGRGB(1.00, 0.82, 0.10); }  // 黄

NSColor *MGMemAvail(void) { return MGRGB(0.46, 0.46, 0.49); }  // 灰

NSColor *MGTempColor(double t) {
    if (isnan(t)) return MGTertiary();
    struct { double t, r, g, b; } stops[] = {
        {30, 0.32, 0.64, 0.95},
        {55, 0.32, 0.78, 0.47},
        {75, 0.98, 0.65, 0.24},
        {95, 0.95, 0.35, 0.36},
    };
    int n = 4;
    if (t <= stops[0].t) return MGRGB(stops[0].r, stops[0].g, stops[0].b);
    if (t >= stops[n - 1].t) return MGRGB(stops[n - 1].r, stops[n - 1].g, stops[n - 1].b);
    for (int i = 0; i < n - 1; i++) {
 if (t <= stops[i + 1].t) {
            double k = (t - stops[i].t) / (stops[i + 1].t - stops[i].t);
     return MGRGB(stops[i].r + (stops[i + 1].r - stops[i].r) * k,
                  stops[i].g + (stops[i + 1].g - stops[i].g) * k,
                         stops[i].b + (stops[i + 1].b - stops[i].b) * k);
        }
    }
    return MGRGB(0.5, 0.5, 0.5);
}

// 内存压力三色：与菜单栏压力胶囊、系统语义完全一致（苹果原生 systemGreen/Yellow/Red）。
// 环是大色块，直接用纯色；文字要另走 MGPressureTextColor，纯黄在浅色底上读不清。
// 两者都缓存实例——这三个色每帧都会被取用，逐帧 new NSColor 会积堆压力。
NSColor *MGPressureColor(int level) {
    static NSColor *ok, *warn, *crit;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
 ok   = MGRGB(0.204, 0.780, 0.349);   // #34C759
 warn = MGRGB(1.000, 0.800, 0.000);   // #FFCC00
 crit = MGRGB(1.000, 0.231, 0.188);   // #FF3B30
    });
    if (level >= 4) return crit;
    if (level >= 2) return warn;
    return ok;
}

// 同一套语义的「文字版」：浅色外观下换成苹果的深色变体，保证对比度
NSColor *MGPressureTextColor(int level) {
    static NSColor *ok, *warn, *crit;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
 ok   = MGAdaptiveRGB(0.204, 0.780, 0.349,  0.141, 0.541, 0.239);  // #34C759 / #248A3D
 warn = MGAdaptiveRGB(1.000, 0.800, 0.000,  0.749, 0.596, 0.000);  // #FFCC00 / #BF9800
 crit = MGAdaptiveRGB(1.000, 0.231, 0.188,  0.843, 0.082, 0.082);  // #FF3B30 / #D70015
    });
    if (level >= 4) return crit;
    if (level >= 2) return warn;
    return ok;
}

#pragma mark - 文字
NSFont *MGFont(CGFloat size, NSFontWeight weight, BOOL mono) {
    static NSMutableDictionary<NSString *, NSFont *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });

    NSString *key = [NSString stringWithFormat:@"%.1f|%.0f|%d", size, (double)weight, (int)mono];
    NSFont *font = cache[key];
    if (!font) {
        font = mono ? [NSFont monospacedDigitSystemFontOfSize:size weight:weight]
                    : [NSFont systemFontOfSize:size weight:weight];
        if (font) cache[key] = font;
    }
    return font;
}

/// 渐变也按 (种类, 颜色) 缓存：每帧每张图新建 NSGradient 是纯浪费
NSGradient *MGGradient(NSColor *color, NSArray<NSColor *> *stops, int kind) {
    static NSMutableDictionary<NSString *, NSGradient *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });

    NSString *key = [NSString stringWithFormat:@"%d|%p", kind, (__bridge void *)color];
    NSGradient *g = cache[key];
    if (!g) {
        g = [[NSGradient alloc] initWithColors:stops];
        if (g) cache[key] = g;
    }
    return g;
}

#pragma mark - 渲染时钟

static NSTimeInterval gMGNowOverride = 0;

NSDate *MGNowDate(void) {
    return gMGNowOverride > 0 ? [NSDate dateWithTimeIntervalSince1970:gMGNowOverride]
                              : [NSDate date];
}

void MGSetNowOverride(NSTimeInterval ts) {
    gMGNowOverride = (ts > 0) ? ts : 0;
}
