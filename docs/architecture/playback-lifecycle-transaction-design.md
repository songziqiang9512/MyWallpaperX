<!-- document-role: active-plan -->
<!-- retirementCondition: 三引擎退出、可见交接与唯一产品事务实施并完成有界验证，稳定合同接管后归档。 -->

# 播放进程退出与统一切换事务

状态：2026-10-18 已按退出闭环、可见确认、产品事务顺序实施；冻结源码的有界验证和用户测试分别记录，不表示所有作品、设备或长期运行已验收。

## 目标与取舍

保留 Video、Web、Scene 的独立播放进程和作者样式，改善正常退出、异常父死亡和跨类型交接。最小结果是所有播放进程有独立退出兜底、旧输出保留到新输出可交接、所有产品提交经同一意图事务；快速撤销和失败仍恢复此前已提交内容。无需主 App 每帧许可。

参考评估只提供结构依据。先补现役 DaemonKit 和执行端，不新增完整进程平台、精简 executable 或 Scene 渲染线程迁移。每屏异类作品、全作品兼容、物理 Space 零停顿、长期能耗与官方像素一致不属于本片验收。

## 一、退出闭环

- DaemonKit 是进程物理生命周期的唯一公共实现；引擎保留请求、重试和资源租约。播放 transport 明确登记，物理清单覆盖 active、candidate、空宿主和 retiring，不能以字典移除冒充进程退出。非播放 Steam/编译服务不受播放退出登记影响。
- 子进程在 AppKit/内容初始化前安装父进程退出事件，入口及注册完成时核实际父进程，覆盖安装竞态，不常驻轮询。正常 EOF、父死亡和握手期间失联进入同一有界退出路径：子主循环撤输入、音频、窗口并回收 GPU，主线程堵塞仍有独立后台硬截止期。只作用于自身进程，不能按名字终止其他实例。
- 退出先结清资料库；视频索引仅保存初载、待写/在途或失败快照，无改动不重写。随后关闭播放准入、撤销意图/异步任务，停止三引擎。登记进程共享墙钟上限并行回收，按正常停止、TERM、KILL分级；terminateLater 在真实退出后回复，超时明确失败。
- 资源租约保持到实际退出或既有 CPU/GPU 释放确认。已登记退休的执行映射同样保留至最后退出回执，通用 Stop 不提前移除；退出回调、取消和升级终止均幂等，旧 PID/transport/完成不能影响新实例。
- Web worker 若后续采用退休复用，只允许在原事务已退休 endpoint、该 execution 的 producers/授权撤销且任务 drain 后，用精确 instance/request/session/reset 身份 ACK 结清资源；ACK 不冒充进程退出。空闲 worker 仍登记于原进程 registry，App 退出继续等待实际退出；协议未迁移前保留原一次性进程合同。 当前未采用 WebView 退休复用；原成本 STOP 与设计依据见[完成记录](../history/cross-topic/wallpaper-startup-optimization-completed-2026-10-25.md)，不由历史设计自动重开。

Scene进程保留服务于已提交Web/Video后的短时重入：只有真实handoff提供后继ticket，普通retire/Stop不授保留。原Host的CPU/任务/GPU终态、窗口撤回、空owner与能力协商共同授权有界空闲，控制屏障和source lease在成功或真实退出后结清。新Scene取得当前来源租约与新请求，旧ACK/timer不操作后继。下一非Scene意图撤销空闲保留；仍有回滚职责的active Scene保持。原App装配用这些状态协调Web可选空预热，普通quit仍等待物理进程退出。详见[Scene daemon](../scene/architecture/scene-runtime-daemon-contract.md#replay)。

## 二、可交接确认

<a id="video-paused-first-frame"></a>
**Video 的零点首帧。** 本地新片入原候选队列后保暂停，媒体项就绪时仅装配原显示几何。沿当前 `AVPlayerLayer.isReadyForDisplay` 等该项首帧实际可供显示，交由原票据确认。可见提交才按最新暂停意图启动播放和音量。比较过先隐身播放再精确归零、另调播放器预缓冲、让原原生显示层直接准备首帧。第三种沿原 item、图层和队列初始状态，退隐身推进、精确 seek 和专为 seek 保留的候选子状态。保原首帧超时、同窗旧片／空窗海报、错代撤销及图层可见确认。观察包含初值和变化，沿主线程检查当前票据及实际首帧状态。 [AVPlayerLayer 首帧](https://developer.apple.com/documentation/avfoundation/avplayerlayer/isreadyfordisplay) · [精确 seek 成本](https://developer.apple.com/documentation/avfoundation/avplayer/seek(to:tolerancebefore:toleranceafter:completionhandler:)) <a id="video-selected-item-mute"></a> **Video 单项静音。** 启动和活动项音量由 helper 的同一边界应用。用户的有效音量为零、项已就绪、目标仍获输出权，且现有观察器会在该项播毕后通知轮换时，关闭唯一且原本启用的音频轨。恢复非零增益前启用原轨。音轨索引只持有当前被收起的项和轨，提交或撤单交接，丢弃 slot 与关闭进程时释放。候选预热、暂失声权、无音轨、已有关闭的轨、多个音轨与两类循环各沿原音量和 AV 时间轴。播放请求、可见面、媒体位置和源文件继续由现役播放事务接管。 [源码](../../WallpaperDaemonSources/Daemon/Playback/WallpaperDaemon%2BVideoSupport.swift) · [实测](../development/wallpaper-quality-work-card.md#video-selected-item-mute-result)

签名 M4 单内屏以 2974010050 与独立 3821981384 作两组 ABBA，同一窗口每次执行 A→B→A。两臂各 12 次冷暖准备均在媒体时间零点保持到提交，旧槽在待准备期间保留，首帧窗口 RGB 逐像素一致，恢复后实际出画。原候选速率均为 0→1→0，本次均保持 0。独立 AAC 原片 3768236556 同样通过。首个视频 PTS 为 200 ms、AAC 从零开始的变体在两臂暂停于零时都保原暗帧，恢复后采到视频内容。原生交接门另验短片、失效取消、损坏输入和票据撤销。减少的是准备时的播放、暂停和精确 seek；两部原作各臂另作 8 次冷准备，旧版／本次中位数分别为 105／108 ms、108／107 ms，复跑范围重叠。原交错组的暖准备中位数为 49／34 ms、43／40 ms，每臂 4 次。准备时长未形成稳定提速结论。实际出声、GPU 负载及整机能耗未测。签名与原始收据归 `.artifacts/wallpaper-quality-video-zero-point-20261204`。

- 新 Web 保留每屏 snapshot preparation；新 Video 保留 AVPlayerItem/AVPlayerLayer readiness。激活后逐目标屏核对窗口身份、目标几何、alpha、层级和 WindowServer onscreen 状态；有界重试绑定 request、surface/preparation generation。不能把 onscreen 叫物理视频帧呈现。
- Web/Video 激活临时使用 desktop + 2（仍低于桌面图标），确保新输出不会被旧 Web 窗口覆盖；旧端点退休后 finalize 恢复原层。当前不在活动 Space 的表面不冒充上屏成功：激活有界退出并保留旧壁纸，不持续轮询；用户重新选择可重试。
- Video 的 `activationDeferred` 表示该屏已撤销本次激活，不会在切回 Space 后自行继续。父端只接受当前候选尚未确认的屏幕，核对会话、请求、批次、准备代次和激活标识后立即撤销整组，不再等 8 秒超时。仍须等各屏撤销回执或实际退出，再按最新意图决定是否恢复旧输出。
- Web 原生媒体恢复 completion 也属于激活代际，失败、超时、拓扑改变或导航替换撤销该确认。只有所有目标窗口和媒体状态就绪才发可交接事件。
- Video helper 仅为空窗口准备候选静帧。同一 helper 已有当前视频时，准备下一部期间保原 AVPlayerLayer、原几何与留黑区，候选静帧直接跳过读取。按活动槽的媒体身份作决定。待交接的媒体身份随候选保存，旧身份保留至 finalize；可见切换或回滚只切活动槽，不复制旧媒体的路径、请求和批次。海报在首次可见提交时与首帧换入同一事务释放，或随候选撤销释放。空窗海报和解码画面共用等比填充布局，使用各自的呈现尺寸。热改时直接调整现有海报图层与已提交视频，海报沿原生命周期释放。同窗提交把新层放在全亮度旧层之上淡入，作者 alpha 以播放器层黑底合成。画幅变化时每槽沿自身宽高比移动。新片起点收在旧片内，旧片终点收在新片内。途中热改从各槽呈现位置续接，按剩余淡入时间收进新片目标，保原切换票据。提交先查窗口和 Space，现有过渡完成后隐藏旧层并立即复查。此时确实未就绪才短周期等待，沿原确认截止。成功确认后收到 finalize 才释放旧媒体；确认前后的未提交取消仍可恢复上一部。频谱在两层上方。 [窗口采样](../development/wallpaper-quality-settings-plan.md#video-crossfade-luminance)
- 候选准备期间静音且不拥有输入。统一事务在旧输出撤音频/输入与新输出启用之间安排有序交接；旧画面可继续保留。激活失败恢复旧策略，沿当前暂停、音量、显示和属性。Video 在同窗交接中先停止旧槽的媒体时钟，再按最新意图启动新槽，旧槽保最后画面供淡入。同一 helper 撤销从未激活的 Video 候选时不改变旧槽的输出授权：未撤权的旧片继续播，已撤权的旧片仍等父端确认复权。已激活候选在回滚旧画面前先撤掉自身输出。暂停期间的倍速修改保存至当前意图，正常恢复采用最新倍速。 循环策略按已接纳的 Video 执行投递，覆盖旧 Web、Scene 或静态图仍在显示时的 Video 候选和延后准备；未接纳 Video 之前无须更新引擎镜像，首次准备直接取当前设置。 [双向实测](../development/wallpaper-quality-work-card.md#video-playback-rate-transition-result)
- Scene 保留真实 drawable presented，不降为一般窗口 ready；既有本地呈现截止期与父端 finalize、GPU drain/版本租约合同继续成立。

## 三、唯一产品事务

唯一产品意图/提交 owner 仍为 WallpaperManager，其拥有一个 typed 切换事务状态；App 只装配端点和入口，不通过 Shell 通知另存 Scene handoff 身份。Core 的事务状态只描述 epoch、runtime、执行请求/目标显示集和阶段，不接管作者资源、graph、窗口或播放器。

数据流：用户选择 → Manager 新意图/事务 → 引擎准备 → 同请求全部目标 prepared → 旧输出撤音频/输入 → 事务授权激活 → 引擎专属可见确认 → 事务提交产品投影 → 旧端点退休完成 → finalize 新端点。失败或新意图按精确身份撤候选、恢复旧输出；旧终态不能提交新选择。端点提供准备、激活、回滚、确认和退役事实，不能自行改变跨引擎产品真值。

- Video 多屏 cohort、Web surface generation、Scene wire UUID/实际呈现保持各自权威，由事务绑定，不使用路径或 recordID 单独作为完成身份。
- 已提交内容的崩溃恢复、同内容属性重建和拓扑重建沿同一用户选择权威更新执行代际，待准备的新意图仍由原事务管理。Video 保持健康且连续在场的同一目标集合时，原 helper 原位更新窗口和已解码图层。全组首次可见确认前，候选目标或确认几何变化、旧执行目标变化仍沿原撤单和恢复。全组确认后，已经出画的新 Video 继续等旧端点退休与 finalize。交接期间仅记录该组目标离线，最后用当前目标核对该组，换目标、曾离线或 helper 实际退出才以同一票据启动一次恢复。退出的 helper 不发送 finalize。原执行结清退役时清掉精确旧活动引用，即使另有尚未可见的候选；全组已实呈的 Video 后继仍在其 finalize 一次性切换原投影。旧目标不能成为后续候选的屏参否决条件。较新的候选优先，目标全失时等现有拓扑通知。连续在场的同一屏由 helper 原位重排。 [同一目标的布局](../development/wallpaper-quality-settings-plan.md#video-display-geometry-continuity) <a id="shared-display-scope-settlement"></a> **切换期间的显示范围。**「所有显示器」分别投递到 Scene、实际运行或待接管的 Web 和 Video 候选。Video 候选与延迟启动保最新意图，实际显示集合继续取其 helper 成员。已实呈组先沿原屏障接管，随后用同票据按最终显示集合恢复。新选择失败或撤销后，原 Video 在既有事务排空并恢复输出后采用最后偏好。等效目标集合只改意图；Video 的屏参恢复从当前 Video 投影与执行取得原媒体、票据和显示范围，不另存媒体或范围镜像；Web 只更新自己的请求。用现有双屏端点门验证 Web 回滚、反向接管仍服从最新偏好、快速往返和无需重建的单屏，画面或传输失败保原已确认执行与失败处理。
- 异步导入新视频期间，原 Video 的同票据恢复可能先准备好，暂存在事务里。如果引擎撤销该恢复，事务只按票据和执行 ID 同时匹配的暂存项撤回，沿原取消屏障等各屏确认或实际退出。新视频失败时不能再激活已退休的恢复端点，也不能误撤同票据的后继执行。
- Video 的取消或撤权超时会关闭对应 helper 的输入，但进程尚未退出不等于还能接纳播放。同目标的最新准备沿原延期槽等该 helper 实际退出；已关输入的晚 ACK 不提前解锁。没有被关闭的 helper 仍可提前准备，最终激活继续受原事务屏障约束。显示范围排除关闭目标后，剩余屏沿原策略继续；停止或新意图撤旧延期项。
- 已提交 Video 的旧 helper 全部实际退出、同票据重建在报 prepared 前又失败时，等待精确退场和取消屏障后，沿原输出丢失入口一次结算。仍有旧屏存活、没有目标屏或已有更新的 Video 准备时不抢结算；更晚准备成功或 Stop 不会被旧失败补报。显式新选择继续归原事务；不增加 Video 重试次数。
- Settings 直接改变 Scene 的冷准备向量时复用同源重载。仅撤回同一次自动重载的精确 pending 票据，沿原取消确认和活动恢复，保已提交选择。后续编辑可在该确认后继续原快照。普通 Scene 选片端点已登记时，最后一次有效直接冷编辑在该执行 finalize 后交给同一入口。新的选择、停止或真实失败撤销自动意图。改变冷向量的便携导入清除等待中的直接意图，保存到原导入偏好。 [设置入口和回退](../development/wallpaper-quality-settings-plan.md#scene-cold-auto-adoption)
- 候选失败与已提交输出最终丢失分别报告。后者仅结算匹配的已提交票据，保留更新选择；退休屏障未完成时保留一次性可见证明，等待后再提交，不能丢证明或越过退出屏障。
- 同内容健康复用也结算事务；已结束 Video 必须建立新播放身份。暂停、自动切换、ended、失败回退、删除/停止及启动恢复仍沿同一选择权威。 Video 播毕状态沿已完成 finalize 的原执行身份去重；同票据重建也仅在新执行 finalize 后换代，各屏继续核对自身的 helper 请求。暂停或系统休眠期间到达的 Video 播毕不消耗结算机会；有效恢复后，仍须是同一已提交执行且原输出已恢复，才将播毕交给当前轮换策略一次。
- 静态图片应用纳入同一提交出口；先收集每屏实际成功结果。全部失败不退休动态输出，部分失败必须明确保留/恢复政策，不能用 try? 后无条件提交。
- 迁移时撤销 MainWindowCoordinator 的播放状态与 Scene handoff 字段；原 runtime 切换通知只投影已提交事实，不再触发另一个隐藏的退休决策。引擎内部的 slot、候选与 drain 仍是执行事实，不能演变为第二产品切换 owner。
- 系统音频采集按执行端存活的真实需求聚合。配置在恢复播放前沿原 Manager seed 一次，后续只投影真实设置差分；新 helper 的 play 载荷完整，不靠每次播放重推或延迟补配 timer。Web 准备无需等待产品 ID 提交，旧端点退休不能撤销后继需求；最后一个未提交候选取消也必须发布需求归零，空宿主不申请采集。

## 失败、退出与验收

先做退出故障注入：正常退出含候选/预热/retiring、父 SIGKILL、子主线程阻塞、初始化期父退出、重复停止及新实例隔离。再验证 Web/Video 错屏/不可见/低alpha/旧代际、媒体 completion 延迟/失败、激活超时与旧输出恢复。最后以相同事务测试六方向、同类型、A→B→C、取消/失败、恢复/拓扑、静态图失败、同路径重选及结束事件。

Swift 产品变更做签名 Debug 构建；所有测试从固定 HEAD 加 owned diff 的隔离源运行。真实音乐、代表 Web/Scene 只读副本和生成 Video 通过正式产品入口验证画面、音频/输入归属、进程真实退出和无焦点/Dock回退。独立子代理对最终冻结差异和证据做对抗审查，有问题直接修并复验；最终启动新版正常实例供用户测试。本轮不提交、不推送。
