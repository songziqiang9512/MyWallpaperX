# 视频库与逐屏播放

开发前先区分来源状态、派生资源和桌面事务。判断一项能力归谁，可以让它们各自变化一次。换一份媒体、清一次缓存、切一次壁纸，哪些数据必须保留，哪些工作应当终止？按[视频库与公共播放](../../../../docs/architecture/technology-stack-boundaries.md#playback-boundary)选职责，沿[源码地图](../../../../docs/architecture/repository-map.md#product-flow)核对现有接线。

## 库记录与持久化

新增字段先确定它由谁产生、能否从媒体恢复、用户能否修改。需要跨启动保留的事实沿已有写入者走完初载、修改、保存和重启。只影响展示的派生值按需重建。分别看磁盘记录、内存发布、文件可用性、目录投影与页面筛选，避免让下游缺项产生上游删除。

- [视频索引](../../../../MyWallpaperX/Modules/VideoLibrary/Core/VideoLibraryIndex.swift)负责列表发布与保存。从初载来源查到首个写入点。完整保存失败快照可以是 `[]`，它仍能覆盖旧 SQLite。读取失败、尚未完成、已确认空库要分开验证。不能把读取错误转成空数组覆盖原库。
- 初载期间发生的导入、移除、标签等操作，沿[启动增量](../../../../MyWallpaperX/Modules/VideoLibrary/Core/WallpaperIndexStartupChanges.swift)核对回放顺序。用慢读取夹住一次修改，再等旧结果返回、保存并重开。未读完的旧库不能复活已删除项或吞掉新增项。检查保存失败时恢复材料是否仍可用。
- 查[索引保存和恢复测试](../../../../script/tests/ui/test_video_index_ordered_save.py)中的隔离库和重启断言。涉及页面或播放时，再核同一引用是否到达实际消费者。

## 目录更新与选择

新增来源或重构 Manager 时，用现有目录交付能力与可用性。沿[目录更新](../../../../MyWallpaperX/App/Library/WallpaperLibraryWorkspace.swift)中的 `refreshPlaybackAvailability` 区分更新原队列与发起新选择。前者保留原成员与顺序，后者才有新的播放意图。核对待选和已提交票据、[轮换期限](../../../../MyWallpaperX/Modules/VideoLibrary/Core/WallpaperManager%2BPlaybackSettings.swift)与[启动恢复](../../../../MyWallpaperX/App/Playback/WallpaperLibraryPlaybackRestoration.swift)各自的修改范围。

一个有区分度的反例是混合列表正在播放 Web 时重扫视频库。核对当前桌面、候选和队列。若发生切换，按票据查定时轮换、失败恢复或新选择的来源，不能仅凭时间相邻归因。

## 入库、预览与自动播放

从来源逐项回执判断是否入库，不能靠列表计数变化推断。对同路径换版，按实际资源版本检查旧任务能否覆盖新预览。缩略图和静态帧可以重新派生，失败只影响该结果。清缓存要撤掉旧任务的发布资格，保留仍有消费者的资源，不能据此重建用户索引、清除关系或停止播放。

[导入自动播放](../../../../MyWallpaperX/Core/PlaybackControl/ImportedVideoAutoplayGate.swift)与入库有不同的决定点。让 A 的导入或下载晚于用户选择 B 完成。A 可合法入库，不能因此覆盖 B 或清除 B 的加载状态。按问题选同源重复、同路径换版或逆序完成，不为普通导入新增全局代次。

## 播放执行与跨进程交接

沿一次操作读[执行端](../../../../MyWallpaperX/Core/Playback/WallpaperEngine%2BSwitchExecution.swift)、[回执处理](../../../../MyWallpaperX/Core/Playback/WallpaperEngine%2BDaemonEvents.swift)和[可见确认](../../../../WallpaperDaemonSources/Daemon/Playback/WallpaperDaemon%2BVideoVisibility.swift)。主进程决定选择与交接，helper 管每屏实际窗口、播放器和图层。候选准备时保留旧画面，核对[暂停首帧与音频交接](../../../../docs/architecture/playback-lifecycle-transaction-design.md#video-paused-first-frame)。联查两端时区分以下结果。

| 观测 | 接下来核对 |
|---|---|
| 已发命令或进程存活 | 目标屏、会话和请求是否一致，helper 是否真正接纳 |
| 单屏 `prepared` | 候选是否仍有效，其他目标屏是否尚未准备，暂停时能否准备首帧 |
| `ready` | 是否属于本次激活与准备代次，目标屏集合是否满足事务条件，最终由谁提交 |
| 已提交 | 若用户报告黑屏、闪回或无声，在同一显示器核实际帧、运动或音轨，区分取消、静音和无音轨 |

定位迟到回执时优先复用已有票据与会话关联。旧进程退出回调、旧播放器播放结束、迟到的就绪消息都可能发生在新候选准备期间。不要到回调时才拿当前选择给旧消息补身份。改 IPC 时对照协议、两端编解码、未知输入和请求相关性。

按改动挑反例。准备失败要看旧画面和恢复资格，切换中拔屏要看受影响的目标集合，单屏进程重启要看新会话和其余屏，释放要看观察者、图层与媒体租约。不要预设所有故障都只影响单屏，也不能因单屏回执就宣告整组切换成功。暂停和恢复从共享策略的当前原因查起。

[端点测试](../../../../script/tests/ui/test_playback_switch_endpoints.py)能验证交接规则。实窗、热插拔和实际可见性按[隔离运行](verification-and-handoff.md#首次隔离运行)单独取证。
