//
//  MGAnomalyToast.h
//  MonitorGent
//
//  后台异常「弹窗型」警告：贴着菜单栏图标下方滑出的一张小卡片。
//  非激活面板（不抢焦点、不切桌面），10 秒自动收起，点一下打开面板的「历史」页。
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kMGToastWidth;
extern const CGFloat kMGToastDuration;   // 自动收起秒数

@interface MGAnomalyToast : NSObject

/// summary 用 MGProcWatch.summary 的字段：name / ratio / mins / score / reason / watts
- (void)showWithSummary:(NSDictionary<NSString *, id> *)summary
             anchorView:(nullable NSView *)anchor
                 onOpen:(nullable void (^)(void))onOpen;

- (void)dismiss;

/// 离屏出图（--render-toast 用），行为和线上同一套绘制代码
+ (NSImage *)renderImageWithSummary:(NSDictionary<NSString *, id> *)summary dark:(BOOL)dark;

+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END