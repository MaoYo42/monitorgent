//
//  main.m
//  MonitorGent
//

#import <Cocoa/Cocoa.h>
#import "MGAppDelegate.h"
#import "MGSampler.h"
#import "MGSelfTest.h"
#import "MGStatusIcon.h"
#include <string.h>

static MGAppDelegate *gDelegate = nil;

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];

        gDelegate = [[MGAppDelegate alloc] init];
        app.delegate = gDelegate;

        // 冒烟自检：不启动 UI，直接把一帧数据打到标准输出，便于命令行验证
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--selftest") == 0) return MGMainSelfTest();
            if (strcmp(argv[i], "--battery-probe") == 0) { MGPrintBatteryProbe(); return 0; }
            if (strcmp(argv[i], "--hover-selftest") == 0) return MGMainHoverTest();
            if (strcmp(argv[i], "--history-selftest") == 0) return MGMainHistorySelfTest();
            if (strcmp(argv[i], "--history-dump") == 0) return MGMainHistoryDump();
            if ((strcmp(argv[i], "--export") == 0 || strcmp(argv[i], "--export-json") == 0)
                && i + 1 < argc) {
                return MGMainHistoryExport(argv[i + 1], strcmp(argv[i], "--export-json") == 0);
            }
            if ((strcmp(argv[i], "--render-toast") == 0 ||
                 strcmp(argv[i], "--render-toast-light") == 0) && i + 1 < argc) {
                return MGRenderToastToPNG(argv[i + 1], strcmp(argv[i], "--render-toast") == 0);
            }
            if ((strcmp(argv[i], "--render-fixture") == 0 ||
                 strcmp(argv[i], "--render-fixture-light") == 0) && i + 1 < argc) {
                BOOL dark = (strcmp(argv[i], "--render-fixture") == 0);
                NSInteger page = 0;
                if (i + 2 < argc) page = atoi(argv[i + 2]);
                return MGRenderFixtureToPNG(argv[i + 1], dark, page);
            }
            if ((strcmp(argv[i], "--render-panel") == 0 ||
                 strcmp(argv[i], "--render-panel-light") == 0) && i + 1 < argc) {
                BOOL dark = (strcmp(argv[i], "--render-panel") == 0);
                NSInteger page = 0;
                if (i + 2 < argc) page = atoi(argv[i + 2]);
                return MGRenderPanelToPNG(argv[i + 1], dark, page);
            }
            if (strcmp(argv[i], "--watch") == 0) {
                int secs = (i + 1 < argc) ? atoi(argv[i + 1]) : 12;
                return MGMainWatch(secs);
            }
            if (strcmp(argv[i], "--render-temps") == 0 && i + 1 < argc) {
                return MGRenderTempIconsToPNG(argv[i + 1]);
            }
            if (strcmp(argv[i], "--render-icons") == 0 && i + 1 < argc) {
                MGGaugeStyle sheetStyle = MGGaugeStylePill;
                if (i + 2 < argc && strcmp(argv[i + 2], "ring") == 0) sheetStyle = MGGaugeStyleRing;
                NSImage *sheet = MGPressureIconSheetStyle(110, sheetStyle);
                NSData *tiff = [sheet TIFFRepresentation];
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("图标对照图: %s (%s)\n", argv[i + 1], ok ? "ok" : "fail");
                return ok ? 0 : 1;
            }
            if (strcmp(argv[i], "--render-status") == 0 && i + 1 < argc) {
                // 模拟菜单栏组合：压力胶囊 压力数 ｜ 温度计 温度数（深/浅两行）
                CGFloat scale = 2.0, iconSize = 18;
                MGGaugeStyle gaugeStyle = MGGaugeStylePill;
                if (i + 2 < argc && strcmp(argv[i + 2], "ring") == 0) gaugeStyle = MGGaugeStyleRing;
                NSString *pct = @"54%", *temp = @"25.9°C";
                // 四行：深/浅 × 常态/降频红点，一眼对照红点有没有糊住数字
                NSImage *rows[4];
                rows[0] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, YES, 0, gaugeStyle);
                rows[1] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, YES, 1, gaugeStyle);
                rows[2] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, NO, 0, gaugeStyle);
                rows[3] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, NO, 1, gaugeStyle);
                CGFloat W = 0;
                for (int i = 0; i < 4; i++) W = MAX(W, rows[i].size.width);
                W += 32;
                CGFloat rowH = 34;
                NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(W, rowH * 4)];
                [canvas lockFocus];
                for (int r = 0; r < 4; r++) {
                    CGFloat y0 = (3 - r) * rowH;   // 第0行在最上（深色常态）
                    BOOL dark = (r < 2);
                    NSImage *icon = rows[r];
                    [[NSColor colorWithSRGBRed:(dark?0.11:0.93) green:(dark?0.11:0.93)
                                         blue:(dark?0.12:0.94) alpha:1] setFill];
                    NSRectFill(NSMakeRect(0, y0, W, rowH));
                    [icon drawInRect:NSMakeRect(16, y0 + (rowH - iconSize)/2,
                                                icon.size.width, iconSize)];
                }
                [canvas unlockFocus];
                NSData *tiff = [canvas TIFFRepresentation];
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("菜单栏组合图: %s (%s)\n", argv[i + 1], ok ? "ok" : "fail");
                return ok ? 0 : 1;
            }
        }

        [app run];
    }
    return 0;
}
