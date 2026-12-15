//
//  MGAnomalyToast.m
//  MonitorGent
//

#import "MGAnomalyToast.h"
#import "MGDraw.h"
#import "MGTheme.h"

const CGFloat kMGToastWidth = 300;
const CGFloat kMGToastDuration = 10;

#pragma mark - 文本裁剪

/// MGDrawText 不做截断，这里先按宽度把过长的理由剪掉再加省略号
static NSString *MGTruncate(NSString *text, CGFloat size, NSFontWeight weight, CGFloat maxW) {
    if (!text.length) return @"";
    if (MGTextWidth(text, size, weight, NO) <= maxW) return text;
    NSMutableString *s = [text mutableCopy];
    while (s.length > 1 &&
           MGTextWidth([s stringByAppendingString:@"…"], size, weight, NO) > maxW) {
        [s deleteCharactersInRange:NSMakeRange(s.length - 1, 1)];
    }
    return [s stringByAppendingString:@"…"];
}

#pragma mark - 卡片视图

@interface MGAnomalyToastView : NSView
@property (nonatomic, copy) NSDictionary<NSString *, id> *summary;
@property (nonatomic, copy, nullable) void (^onOpen)(void);
@end

@implementation MGAnomalyToastView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    NSDictionary *s = self.summary ?: @{};
    CGFloat w = NSWidth(self.bounds);
    double score = [s[@"score"] doubleValue];
    NSColor *accent = score >= 85 ? MGAccentDanger() : MGAccentWarm();

    // 卡片底：稍微抬高一点的圆角块 + 1px 描边
    NSRect card = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12];
    [[NSColor controlBackgroundColor] setFill];
    [bg fill];
    // 边框用强调色半透明：一眼能看出是「警告卡」，又不需要额外的色块
    [[accent colorWithAlphaComponent:0.45] setStroke];
    bg.lineWidth = 1;
    [bg stroke];

    CGFloat x0 = 14, innerW = w - x0 - 14, y = 12;

    // 头行：橙点 + 标题，右侧分数
    MGDrawDot(NSMakePoint(x0 + 3.5, y + 7), 3.5, accent);
    MGDrawText(@"后台异常耗电", NSMakeRect(x0 + 14, y, innerW - 80, 14), 11,
               [NSColor labelColor], NSFontWeightSemibold, NSTextAlignmentLeft, NO);
    NSString *scoreText = [NSString stringWithFormat:@"异常分 %.0f", score];
    MGDrawText(scoreText, NSMakeRect(x0 + innerW - 80, y, 80, 14), 9.5, accent,
               NSFontWeightMedium, NSTextAlignmentRight, NO);
    y += 20;

    // 进程 + 倍数
    NSString *name = s[@"name"] ?: @"—";
    double ratio = [s[@"ratio"] doubleValue];
    NSString *head = ratio >= 1.0
        ? [NSString stringWithFormat:@"%@ · 能耗 %.1f× 自身基线", name, ratio]
        : [NSString stringWithFormat:@"%@", name];
    MGDrawText(MGTruncate(head, 11, NSFontWeightMedium, innerW),
               NSMakeRect(x0, y, innerW, 15), 11, [NSColor labelColor],
               NSFontWeightMedium, NSTextAlignmentLeft, NO);
    y += 19;

    // 理由一行（去掉与上一行重复的「能耗是自身基线 N×」前缀）
    NSString *reason = s[@"reason"] ?: @"";
    NSRange dup = [reason rangeOfString:@"能耗是自身基线"];
    if (dup.location == 0) {
        NSRange bar = [reason rangeOfString:@" · " options:0
                                      range:NSMakeRange(dup.length, reason.length - dup.length)];
        if (bar.location != NSNotFound) {
            reason = [reason substringFromIndex:NSMaxRange(bar)];
        }
    }
    MGDrawText(MGTruncate(reason, 9.5, NSFontWeightRegular, innerW),
               NSMakeRect(x0, y, innerW, 13), 9.5, [NSColor secondaryLabelColor],
               NSFontWeightRegular, NSTextAlignmentLeft, NO);
    y += 17;

    // 页脚提示
    MGDrawText(@"点一下看详情 · 10 秒后自动收起",
               NSMakeRect(x0, y, innerW, 12), 8.5, [NSColor tertiaryLabelColor],
               NSFontWeightRegular, NSTextAlignmentLeft, NO);
}

- (void)mouseDown:(NSEvent *)event {
    if (self.onOpen) self.onOpen();
}

@end

#pragma mark - 窗口管理

@implementation MGAnomalyToast {
    NSPanel *_panel;
    MGAnomalyToastView *_view;
    NSTimer *_timer;
}

- (void)showWithSummary:(NSDictionary<NSString *, id> *)summary
             anchorView:(NSView *)anchor
                 onOpen:(void (^)(void))onOpen {
    [self dismiss];

    CGFloat h = [MGAnomalyToast heightForSummary:summary];
    NSSize size = NSMakeSize(kMGToastWidth, h);

    if (!_panel) {
        _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                                            styleMask:(NSWindowStyleMaskBorderless |
                                                       NSWindowStyleMaskNonactivatingPanel)
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
        _panel.opaque = NO;
        _panel.backgroundColor = [NSColor clearColor];
        _panel.hasShadow = YES;
        _panel.level = NSStatusWindowLevel;
        _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                    NSWindowCollectionBehaviorFullScreenAuxiliary |
                                    NSWindowCollectionBehaviorTransient;
        _panel.movable = NO;
        _panel.ignoresMouseEvents = NO;
    }
    [_panel setFrame:NSMakeRect(0, 0, size.width, size.height) display:NO];

    if (!_view) {
        _view = [[MGAnomalyToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
        _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _panel.contentView = _view;
    }
    _view.frame = NSMakeRect(0, 0, size.width, size.height);
    _view.summary = summary;

    __weak typeof(self) weakSelf = self;
    _view.onOpen = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        [self2 dismiss];
        if (onOpen) onOpen();
    };

    // 贴着菜单栏图标下方：右边缘对齐图标右边缘，再夹进屏幕可见区
    NSRect target = NSMakeRect(0, 0, size.width, size.height);
    NSRect anchorScreenRect = NSZeroRect;
    if (anchor && anchor.window) {
        NSRect anchorScreen = [anchor.window convertRectToScreen:
                               [anchor convertRect:anchor.bounds toView:nil]];
        anchorScreenRect = anchorScreen;
        NSScreen *screen = anchor.window.screen ?: [NSScreen mainScreen];
        NSRect vis = screen.visibleFrame;
        CGFloat right = MIN(NSMaxX(anchorScreen) + 4, NSMaxX(vis) - 8);
        CGFloat x = right - size.width;
        if (x < NSMinX(vis) + 8) x = NSMinX(vis) + 8;
        CGFloat top = NSMinY(anchorScreen) - 6;      // 菜单栏下沿
        // AppKit 坐标系原点在左下：窗口的 y 是底边
        CGFloat yPos = top - size.height;
        if (yPos + size.height > NSMaxY(vis)) yPos = NSMaxY(vis) - size.height;
        if (yPos < NSMinY(vis) + 8) yPos = NSMinY(vis) + 8;
        target.origin = NSMakePoint(x, yPos);
    } else if (NSScreen.mainScreen) {
        NSRect vis = NSScreen.mainScreen.visibleFrame;
        target.origin = NSMakePoint(NSMaxX(vis) - size.width - 12, NSMaxY(vis) - size.height - 8);
    }
    [_panel setFrame:target display:NO];

    if (getenv("MG_TOAST_DEBUG")) {
        NSString *dump = [NSString stringWithFormat:
            @"screen=%@\nvisible=%@\nanchorScreen=%@\ntarget=%@\n",
            NSStringFromRect((anchor.window.screen ?: NSScreen.mainScreen).frame),
            NSStringFromRect((anchor.window.screen ?: NSScreen.mainScreen).visibleFrame),
            NSStringFromRect(anchorScreenRect),
            NSStringFromRect(target)];
        [dump writeToFile:@"/tmp/mg-toast-geom.txt" atomically:YES
                 encoding:NSUTF8StringEncoding error:nil];
    }

    _panel.alphaValue = 0;
    [_panel orderFrontRegardless];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.16;
        _panel.animator.alphaValue = 1;
    } completionHandler:nil];

    _timer = [NSTimer scheduledTimerWithTimeInterval:kMGToastDuration
                                              target:self
                                            selector:@selector(dismiss)
                                            userInfo:nil
                                             repeats:NO];
}

- (void)dismiss {
    [_timer invalidate];
    _timer = nil;
    if (!_panel.isVisible) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.14;
        _panel.animator.alphaValue = 0;
    } completionHandler:^{
        [self->_panel orderOut:nil];
    }];
}

/// 12（上内边距）+ 20（头行）+ 19（进程行）+ 17（理由行）+ 12（页脚）+ 12（下内边距）
+ (CGFloat)heightForSummary:(NSDictionary<NSString *, id> *)summary {
    return 92;
}

+ (NSImage *)renderImageWithSummary:(NSDictionary<NSString *, id> *)summary dark:(BOOL)dark {
    CGFloat h = [self heightForSummary:summary];
    NSSize size = NSMakeSize(kMGToastWidth, h);
    MGAnomalyToastView *view = [[MGAnomalyToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    view.summary = summary;
    view.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];

    // 弹窗底下通常是壁纸，给个中性底色方便看清阴影边界
    NSImage *canvas = [[NSImage alloc] initWithSize:NSInsetRect(NSMakeRect(0, 0, size.width, size.height), -12, -12).size];
    NSSize big = canvas.size;
    view.frame = NSMakeRect(12, 12, size.width, size.height);
    [view.appearance performAsCurrentDrawingAppearance:^{
        [canvas lockFocusFlipped:YES];
        NSColor *back = dark ? [NSColor colorWithSRGBRed:0.16 green:0.16 blue:0.18 alpha:1.0]
                             : [NSColor colorWithSRGBRed:0.86 green:0.86 blue:0.88 alpha:1.0];
        [back setFill];
        NSRectFill(NSMakeRect(0, 0, big.width, big.height));
        [view drawRect:view.bounds];
        [canvas unlockFocus];
    }];
    return canvas;
}

+ (BOOL)runSelfTest {
    NSMutableString *log = [NSMutableString stringWithString:@"[后台异常弹窗]\n"];
    BOOL ok = YES;

    NSDictionary *summary = @{@"count": @1, @"name": @"MGHeatTest", @"score": @100,
                              @"ratio": @65.0, @"mins": @1.0, @"watts": @5.2,
                              @"bg": @YES,
                              @"reason": @"能耗是自身基线 65.0 倍 · 不在前台、无可见窗口 · 已持续 1 分钟 · 同期整机升温 +9.2°C"};

    CGFloat h = [MGAnomalyToast heightForSummary:summary];
    BOOL sizeOK = (fabs(h - 92) < 0.5 && kMGToastWidth >= 260 && kMGToastWidth <= 380);
    if (!sizeOK) ok = NO;
    [log appendFormat:@"  %@ 尺寸 %.0f × %.0f\n", sizeOK ? @"✓" : @"✗", kMGToastWidth, h];

    // 长理由要能收进一行：渲染出来不能超出卡片宽度
    NSString *reason = summary[@"reason"];
    NSString *cut = MGTruncate(reason, 9.5, NSFontWeightRegular, kMGToastWidth - 28);
    BOOL truncOK = MGTextWidth(cut, 9.5, NSFontWeightRegular, NO) <= kMGToastWidth - 28 + 0.5;
    if (!truncOK) ok = NO;
    [log appendFormat:@"  %@ 长理由截断到 %.0f pt（上限 %.0f）\n",
                      truncOK ? @"✓" : @"✗",
                      MGTextWidth(cut, 9.5, NSFontWeightRegular, NO), kMGToastWidth - 28];

    NSImage *img = [MGAnomalyToast renderImageWithSummary:summary dark:YES];
    BOOL imgOK = img.size.width > kMGToastWidth && img.size.height > h;
    if (!imgOK) ok = NO;
    [log appendFormat:@"  %@ 离屏出图 %.0f × %.0f\n", imgOK ? @"✓" : @"✗", img.size.width, img.size.height];

    printf("%s", log.UTF8String);
    printf("%s\n", ok ? "[后台异常弹窗] 自检通过" : "[后台异常弹窗] 自检失败");
    return ok;
}

@end