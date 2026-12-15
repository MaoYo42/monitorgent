<p align="center">
  <img src="assets/icon.png" width="120" alt="MonitorGent 图标">
</p>

# MonitorGent

macOS 菜单栏硬件监测：整机功率、SoC 分解、温度、内存压力、电池健康、存储与 I/O。Objective-C / ARC，无第三方依赖，数据全部来自本机 IOKit / sysctl / SMC，不联网。

<p>
  <img alt="platform" src="https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey">
  <img alt="version" src="https://img.shields.io/badge/version-0.18.0-blue">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-brightgreen">
</p>

> 无第三方依赖，数据全部来自本机 IOKit / sysctl / SMC，不联网、不上传。

---

## 功能

**菜单栏**
- 压力标记两种画法，右键「菜单栏标记」切换：**胶囊液柱（默认）** 或 **空心圆环**（12 点起顺时针扫过的进度弧，圆心留空，0% 只剩淡轨道）
- 右边跟温度，例如 `◯ 47% ｜ 🌡 29.7°C`；两种画法读数、间距、降频红点位置一致，只换标记本身
- 数字用中性色，彩色只留给压力标记和温度计
- 右上角小点：**红**=正在降频，**黄**=后台有异常进程（红点优先）

**概览**
- 整机功率曲线，标注适配器电压 / 电流；CPU 用户 / 系统双色波形
- SoC 功率分解：CPU / GPU / ANE / DRAM / 其他
- CPU-P / CPU-E / GPU / 电池 / SSD / 内存温度，逐点标注
- P 核 / E 核频率与占用、GPU 占用与显存

**内存**
- 压力环 + 已用环；四段构成条（App / 联动 / 已压缩 / 可用）
- 多卷存储：内置盘与外接卷分列
- 进程排行双列：CPU 占比 + 驻留内存（RSS，与 `ps` 口径一致）
- 「不可回收」按 `(wired + compressed) / total` 计算，压力等级直接读 `kern.memorystatus_vm_pressure_level`

**电池**
- 电量与健康度双环；适配器输入功率与额定功率
- 设计 / 最大 / 当前容量、循环次数、电压、电流、充电状态

**网络与 I/O**
- Wi-Fi SSID、本机地址、公网 IP 与国家码徽章
- 上下行实时速率、磁盘读写速率

**传感器**
- CPU-P / CPU-E / GPU / 电池 / SSD / 内存 / 无线温度，显示最低–最高–均值

**历史**
- 本机 SQLite 落盘（`~/Library/Application Support/MonitorGent/history.db`），保留 14 天（7 天档 + 对比上周要用到「7–14 天前」那一段）
- 1 小时 / 24 小时 / 7 天三档回看：2×3 六张曲线，点卡片可在同类指标间轮换，13 个指标都能看
- 「近 7 天」柱子 hover 读数：停在某天就报那天日期与最高温，标题行平时报本周最热的一刻
- 曲线 hover 读数：鼠标停在图上就报这一点的时刻和数值，并画出竖线与圆点（`screenshots/panel-history-hover.png`）
- 今日小结带「与昨日同时段同比」：温度、平均功率各一句涨跌，红涨绿落
- 温度读数带单帧尖峰过滤：一帧读错不会污染曲线、最高温和告警
- 7 天档可开「对比上周」：每张卡再叠一条上周同期虚线，两条线共用坐标，直接比趋势；值那一行同时给出「较上周 ±x%」的均值结论并按下红绿
- 今日小结（最高温 / 最高功率 / 平均功率 / 当日电量变化）与库体积/行数页脚，支持一键清空
- 近 7 天热力卡（每日最高温上色，压过的日子垫红条并给出本周累计）+ 电池长期卡（健康度 / 循环 / 30 天趋势）
- 右键「历史与告警」可直接打开历史文件夹、把历史 CSV 复制到剪贴板
- 降频判断：负载 > 45% 且 P 核频率低于峰值 88% 且温度 ≥ 88°C 才判定，带迟滞与当日累计
- 阈值告警 9 条（CPU / 温度 / 内存压力 / 磁盘 / 电量 / 适配器功率 / 公网 IP / 丢包 / 后台异常耗电），按天留痕
  记录常开、系统通知可在右键「历史与告警」里单独开

**后台异常程序**
- 目的：抓「莫名在后台跑、把机器烧热」的进程，而不是只看瞬时 CPU 排名
- 每个进程读能耗（`rusage_info_v6.ri_billed_energy` 差分，瓦）、磁盘读写速率、有没有可见窗口
- 多信号加权成 0–100 **异常分**：能耗超自身基线 2/4/8 倍 +25/+40/+55，不在前台且无可见窗口 +20，
  持续 ≥60 秒 +15，同期整机温度 5 分钟涨 >3 °C +15，白名单进程 −20
- 三级反应：≥50 菜单栏黄点；≥70 系统通知（同进程 1 小时 1 次、每天最多 5 条）**+ 菜单栏图标下方弹窗卡片**；≥85 进「最近告警」
- 弹窗卡片（`MGAnomalyToast`）：非激活、不抢焦点，贴着图标下滑出，10 秒自动收，点一下直接跳历史页
- 历史页「后台异常」卡展示：进程名 · 能耗是自身基线的多少倍 · 已持续分钟，加一句人话理由
- 能耗读的是 `rusage_info_v6.ri_energy_nj`（纳焦耳，实测单核满载约 2.4 W）；判定用「相对自己基线的倍数」，不用绝对阈值
- 真机自测方法：写个无窗口（`LSUIElement`）、主动 `beginActivity` 禁掉 App Nap 的小 App 烧满两个核，
  约 60 秒后会看到菜单栏黄点 + 一条「后台异常耗电」通知 + 图标下方一张弹窗卡片
- 边界：root 与其他用户的进程读不到 rusage，**只覆盖当前用户自己的进程**；GPU 也无法按进程归因

**其他**
- 面板高度按屏幕可见区收敛，内容超高时面板内滚动，页签不会被挤出屏幕
- 开机自启（`SMAppService`，失败自动回退 LaunchAgent）；无 Dock 图标

## 截图

| 概览 | 内存 |
|---|---|
| ![概览](screenshots/panel-overview.png) | ![内存](screenshots/panel-memory.png) |

| 电池 | 传感器 |
|---|---|
| ![电池](screenshots/panel-battery.png) | ![传感器](screenshots/panel-sensors.png) |

| 历史 |
|---|
| ![历史](screenshots/panel-history.png) |

| 菜单栏（胶囊，默认） | 菜单栏（圆环） |
|---|---|
| ![菜单栏](screenshots/menu-bar-pill.png) | ![菜单栏圆环](screenshots/menu-bar-ring.png) |

| 菜单栏实机 | 功率分流 |
|---|---|
| ![实机](screenshots/statusbar-live.png) | ![功率分流](screenshots/power-flow.png) |

> 只截取应用面板，不含桌面；进程名已打码。菜单栏两图为离屏对照（`--render-status <png> [ring]`）。

金标渲染有一个固定基准日（2026-12-09 23:00），「近 7 天」的星期标签才不会随真实日期漂。

## 宣传片

40 秒 · 1080p60 · 带配乐，纯本机渲染（无 ffmpeg、无外部素材）：

- `promo/MonitorGent-promo-1080p.mp4`（1080p60，64 MB）
- `promo/MonitorGent-promo-720p30.mp4`（720p30，24 MB，发朋友圈/微信够用）
- `promo/index.html` 是分镜本体，`window.__seek(t)` 纯时间函数驱动，改文案/节奏都在这里
- `cd promo && ./build-promo.sh` 一条命令重出成片（配乐 → 抓帧 → 编码 → 混音）

## 下载

到 [Releases](https://github.com/baikaylyn/monitorgent/releases/latest) 下 `MonitorGent-0.18.0.dmg`，打开后把 App 拖进「应用程序」。首次打开会被 Gatekeeper 拦一下：右键点 App →「打开」，或到「系统设置 → 隐私与安全性」里点「仍要打开」。

## 构建

```bash
./build.sh                  # 编译 MonitorGent.app
./make-dmg.sh               # 打包 build/MonitorGent-<版本>.dmg
./build/MonitorGent --selftest
./build/MonitorGent --render-panel out.png 0   # 离屏渲染某一页（0 概览 1 内存 2 电池 3 I/O 4 传感器 5 历史）
./build/MonitorGent --history-selftest        # 历史库 / 降频 / 告警三条链路自检
./build/MonitorGent --history-dump            # 看真实历史库里有多少样本
./build/MonitorGent --export /tmp/mg.csv      # 导出历史库为长表 CSV（--export-json 出 JSON）
```

当前版本 **0.18.0（build 37）**，Bundle ID `com.wilkins.monitorgent`。

> 签名：默认使用 ad-hoc（`codesign -s -`）。想固定签名身份让自启与授权在重建后保留，
> `export MONSIGN_ID="你的证书名"` 后再构建。

## 目录

```
src/                  Objective-C 源码（采样 / 面板绘制 / 网络探针 / 自检）
Resources/            Info.plist、AppIcon.icns
assets/               README 用图标
screenshots/          面板与菜单栏截图
build/                编译产物与历史 DMG（不入库）
```

## 隐私

只读取本机传感器与系统计数器，不上传任何数据；公网 IP 走系统 DNS 解析。

## 许可

[MIT](LICENSE)。可以自由使用、修改、分发，包括商用；保留版权声明即可。

## 反馈

- Bug / 建议：GitHub Issues
- 作者：[@baikaylyn](https://github.com/baikaylyn)
