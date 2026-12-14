# 视频库与逐屏播放

先判断哪件事出错。列表缺项从索引读取查起。导入后抢播查自动播放资格。显示器留在旧画面查跨进程切换。职责边界见[视频库与公共播放](../../../../docs/architecture/technology-stack-boundaries.md#playback-boundary)，实际入口沿[源码地图](../../../../docs/architecture/repository-map.md#product-flow)核对。

## 启动少了记录，重启后又出现

先区分磁盘记录、内存发布、当前文件可用性、目录投影和筛选后的页面。找出同一引用在哪一步首次消失，再看有没有实际写盘。没有显示、文件暂时不可用、用户移除是三种不同事实。

- [视频索引](../../../../MyWallpaperX/Modules/VideoLibrary/Core/VideoLibraryIndex.swift)负责列表发布与保存。从初载来源查到首个写入点。完整保存失败快照可以是 `[]`，它仍能覆盖旧 SQLite。读取失败、尚未完成、已确认空库要分开验证。不能把读取错误转成空数组覆盖原库。
- 初载期间发生的导入、移除、标签等操作，沿[启动增量](../../../../MyWallpaperX/Models/WallpaperIndexStartupChanges.swift)核对回放顺序。用慢读取夹住一次修改，再等旧结果返回、保存并重开。未读完的旧库不能复活已删除项或吞掉新增项。检查保存失败时恢复材料是否仍可用。
- 只有页面不对时，先对照目录收到的版本、可用性与关系查询。来源换版或目录重扫不能替用户重新选择桌面。混合列表播放 Web 时重扫视频库，是区分这两种职责的有效反例。

查[索引保存和恢复测试](../../../../script/tests/ui/test_video_index_ordered_save.py)的影子库和重启断言。只查磁盘行数无法证明界面与当前桌面正确。

## 重扫后切到了另一张壁纸

先查 Web 是否已经提交，还是新候选失败后保留了原视频。沿[目录更新](../../../../MyWallpaperX/App/WallpaperLibraryWorkspace.swift)中的 `refreshPlaybackAvailability` 对照原队列和待更新的票据，查刷新前后成员、可用性和[轮换期限](../../../../MyWallpaperX/Modules/VideoLibrary/Core/WallpaperManager%2BPlaybackSettings.swift)。

若出现新票据，按触发原因区分定时轮换、输出丢失后的恢复与[启动恢复](../../../../MyWallpaperX/App/WallpaperLibraryPlaybackRestoration.swift)。若没有新提交，核对原票据和实际窗口。重扫和切换时间相邻只能提示到哪里查，不能证明是谁发起了切换。

## 入库、预览与自动播放

从来源逐项回执判断是否入库，不能靠列表计数变化推断。对同路径换版，按实际资源版本检查旧任务能否覆盖新预览。缩略图和静态帧可以重新派生，失败只影响该结果。清缓存要撤掉旧任务的发布资格，保留仍有消费者的资源，不能据此重建用户索引、清除关系或停止播放。

[导入自动播放](../../../../MyWallpaperX/Core/PlaybackControl/ImportedVideoAutoplayGate.swift)与入库有不同的决定点。让 A 的导入或下载晚于用户选择 B 完成。A 可合法入库，不能因此覆盖 B 或清除 B 的加载状态。按问题选同源重复、同路径换版或逆序完成，不为普通导入新增全局代次。

## 候选就绪却没有切换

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
