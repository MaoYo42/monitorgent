//
//  MGSelfTest.h
//  MonitorGent
//
//  命令行工具集：不开窗口，直接采集 / 渲染面板。
//
//      ./MonitorGent --selftest                    打印一帧全部指标
//      ./MonitorGent --render-panel out.png [页码]  把面板离屏渲染成 PNG
//      ./MonitorGent --render-panel-light out.png [页码]
//      ./MonitorGent --render-fixture out.png [页码]        固定数据渲染（金标用）
//      ./MonitorGent --render-fixture-light out.png [页码]
//
//  页码：0 概览 / 1 内存 / 2 电池 / 3 I/O / 4 传感器 / 5 历史，默认 0。
//  离屏渲染走的是与线上完全相同的绘制代码，用于核对排版和出文档截图。
//

#import <Foundation/Foundation.h>

int MGMainSelfTest(void);

/// dark = YES 按深色外观渲染。成功返回 0。
int MGRenderPanelToPNG(const char *path, BOOL dark, NSInteger page);

/// 测试专用：用固定 fixture 快照渲染，输出逐字节稳定，供金标比对。
int MGRenderFixtureToPNG(const char *path, BOOL dark, NSInteger page);

/// 离屏渲染「后台异常弹窗」（--render-toast 用）
int MGRenderToastToPNG(const char *path, BOOL dark);

/// 把温度计低/中/高/临界对照图渲染成 PNG
int MGRenderTempIconsToPNG(const char *path);

/// 连续采样 N 秒，每帧打印一行关键指标，用来核对「数据是不是实时的」。
/// 每一列都要能在两帧之间自由变化，任何一列连续多帧完全相同就要怀疑取数来源被冻住。
int MGMainWatch(int seconds);

/// 卡片悬停展开的自检：模拟鼠标进入/退出，核对高度变化与「视图内 mouseExited 不收卡」。
int MGMainHoverTest(void);

/// 历史库 / 降频判断 / 告警三条新链路的自检（用临时库，不碰真实数据）。全部通过返回 0。
int MGMainHistorySelfTest(void);

/// 打一行真实历史库的摘要（样本数、时间跨度），排查「到底有没有在落盘」。
int MGMainHistoryDump(void);

/// 导出历史库：json=NO 出 CSV（长表：时间,指标,数值），YES 出 JSON。成功返回 0。
int MGMainHistoryExport(const char *path, BOOL json);