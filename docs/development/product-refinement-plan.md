# Scene 与主界面后续改造

<!-- document-role: active-plan -->

以 `codex/engine-refactor-program` 的合入点 `bd1ffbe2a` 及其后续提交为基线。这里记录用户提出的 20 项的方案与实施边界。Scene 的待修顺序和现有问题由[开放队列](../scene/roadmap/scene-open-breakpoint-queue.md)维护。每个子批复核最新 HEAD 及其实际消费者，修完后把稳定约束交回对应合同。本设计中的实验条件和界面布局为拟定验收，运行结果归原证据入口。

## 场景、输入和属性

1. **视差。** 在 3768724269 分开测全局相机视差、相机运动和图层深度 shader。原作者的 `cameraparallax` 绑定 `camerashake`，`camerashake` 绑定 `parallax`。先做两个真实属性的四种组合，分别用中心、四角、一步位移与静止停留，比较每层像素位移、视角、回中时间和点击落点。对照 Y 向上/向下的坐标和旋转 90° 材质后，再按差异所在层改 `SceneLayerParallax`、相机输入或作者材质的原职责。3211615441 和 3708363772 分别补深度视差与仅图层深度的真实对照。无输入、视差关闭和多显示器独立指针都应保持正确。

2. **光照形态。** 3766387484 的 Sun rays 是第 80 层的 `lightshafts` 二维效果。先固定亮度、时间、比例和开关，量光束起点、方向、半高宽、羽化和重叠强度。沿绑定、坐标、采样、混合查第一个差异，加 `DIRECTDRAW=0` 对照。用 3781757083/344 核无相机视差、3719111841/188+384 核多束，也验不经过这个材质的三维灯。

3. **主窗详情引起掉帧。** 工坊详情订阅宽泛的播放状态变动。重建短路只覆盖详情恰好也是当前 Scene 的路径。固定播放样本和帧率，交错比较无详情、只开同材质空壳、实际静态封面和启用动图，区分首次打开与稳态。分别量 Scene 实呈间隔、App/daemon/WindowServer 工作和控件重建频率。若命中重建，将现有值差量推广到不同作品的详情，原预览和滚动位置复用。若首断点是解码或窗口合成，分别沿缩略图队列或原生叠层修正。再测同作品、切换、关闭和连续浏览。 [主窗口设计](immersive-ui-design.md)

8. **完整显示的位置和自由模式底色。** 完整显示和可清色作品的自由留边色已交付。签名 Debug 在同一 3024×1964 屏上确认 3174321827 仅水平移动约 881 px，3750813609 仅垂直移动 263 px，均保持画幅大小。真实色井把 3174321827 灰边 RGB (182,182,188) 改为 (86,181,149)，恢复默认回到原值；3750813609 重开采用保存的颜色。证据归 `.artifacts/scene-fit-position-20261204/manifest.json` 和 `.artifacts/scene-free-backdrop-20261204/manifest.json`。 [作品取景合同](../scene/architecture/runtime-architecture.md#scene-work-presentation)

9. **通用调节折叠。** 已交付和作者分组一致的原生展开控件及五语文字。3174321827 的签名 Debug 面板实测辅助树从收起变为展开，135% 播放速度在收起后保留；原生夹具验证主题配色重排时收回焦点，并通过 Tab、Shift-Tab 往返。 [作品属性合同](../scene/architecture/runtime-architecture.md#scene-work-presentation)

10. **恢复默认。** 已交付居中的原生胶囊按钮。3174321827 实际面板从 135% 恢复至 100%，324 点原生夹具验证居中、作品独立及同时复位作者值。共同证据归 `.artifacts/scene-common-disclosure-20261204/manifest.json`。

11. **作者组件拖动。** 复用现有作者控件、热更新、指针和 SceneScript 存储。3601964477 的 `clock2/date2/day2` 是独立 Bool，音响另有条件项；3460973721 的 Combo 用字符串 `1/2`，3541394124 用 `0/1`。保原键、条件和选项值。3786330502 已补标准拖动词条并实测随媒体开关显隐。3601964477 的星期实拖后禁用，原位保留。复位作者位置尚待修，见[开放队列](../scene/roadmap/scene-open-breakpoint-queue.md#author-drag-reset)。筛查、实帧及存储证据归 `.artifacts/scene-authored-drag-20261204/manifest.json`。

16. **可见画面。** 3846577366 归第 6 项。3847276426 的二维深度退化已修复，3847242475 原包视频已实呈，3453144799 原包在优化签名构建冷启动 4.59 秒出图。复用原验证。 [零深度与独立视频](../scene/capabilities/runtime-evidence-current.md#flat-depth-scene-playback) · [优化构建冷启动](../scene/capabilities/runtime-evidence-current.md#scene-3453144799-optimized-start)

17. **四件作者内容。** 3848480845 属于 Web，毛玻璃先比较属性热投递后 WebGL 取帧与 Canvas2D 的 blur/brightness/saturate，小板和实作互为正反例。3025906564 将摩托尾部粒子和独立摇摆层分开，控制时间、速度和背景，量尾焰出生、自身宽度和速度。3244900931 分开作者拖动与单击触发的回弹，以真实按下、移动、释放追输入及木偶写回寿命。3815236471 选独立按钮、带文本标签和带父显隐的控件，核顶层命中、事件、脚本写回和画面，验遮挡或关闭时不误触。只在同条件官方实机对照定位后改通用能力。

## 播放控件、关于和资源

4. **主窗播放条。** 主窗内容底部用一块 AppKit `NSGlassEffectView`。左侧封面和两行作品/状态，中间上一张、播放或暂停、下一张，右侧音量或属性。可见宽度收窄时优先放播放 controls 与名称。共享已提交壁纸状态、序列和命令，列表中被选中条目仅用于现有多选工具。设置提供总开关和两个独立自动条件：有活动壁纸时显示，以及用户向下滚动收起、反向上滚升起。暂停中的活动壁纸仍可恢复。两个条件同时开启时，保持有活动壁纸并尊重滚动显隐。短滑、惯性尾、边缘回弹、程序切页不翻转。底部留统一安全间距，动画只移动玻璃本身，不重排网格。过渡从当前位置续接，键盘正在操作或拖动时暂缓隐藏，减少动态效果采用简短淡入淡出。多选只共享工具栏状态入口。 [主界面已有设计](immersive-ui-design.md#focus-and-playback) · [Apple 原生玻璃](https://developer.apple.com/documentation/appkit/nsglasseffectview)

12. **菜单栏长按停止。** 已交付短按播放或暂停、0.5 秒停止方块和环、2 秒沿原事务停播。3174321827 签名 Debug 实测短按暂停与恢复，0.93 秒、1.84 秒松手及拖出均维持播放，按满时鼠标抬起前会话已退场。换票据取消和辅助功能动作由原生夹具覆盖。证据归 `.artifacts/status-panel-hold-stop-20261204/manifest.json`。 [状态栏面板](status-bar-panel-redesign.md)

13. **菜单栏标题。** 已交付默认应用名和「界面」中的可选标题。隔离签名 Debug 实测回车去首尾空白、直接关窗保存、重启读取、清空后按 Tab 回到默认。原生夹具核旧快照和长标题的辅助功能全文。证据归 `.artifacts/status-panel-title-20261204/manifest.json`。 [状态栏面板](status-bar-panel-redesign.md)

18. **关于页。** 已交付居中 App 图标、名称、简介及赞助支持、加群反馈、GitHub 三个入口。赞助 sheet 显示两张原图、感谢及自愿留名说明。已核 600 × 480 五语布局、群号复制与赞助双图的辅助功能。App 菜单沿系统标准关于面板。 [About 职责](../architecture/appkit-migration.md)

19. **更新设置。** 已合并自动检查与「立即检查」。隔离签名 Release 实测默认开启、关闭及重启保持关闭、可手动进入 Sparkle 检查状态，重新开启后自动下载控件恢复。Debug 保留手动入口。 [更新职责](../architecture/appkit-migration.md)

20. **关主窗后的内存。** 已交付单次 30 秒延时释放静态图解码缓存，重开前取消。保留已交付位图、磁盘派生、在途读取、错误状态与播放。签名 Debug 运行 3750813609 并浏览原图副本的隔离网格，主 App 从关窗时 315.4 MiB 降至 35 秒时 212.6 MiB。快速重开跨过原截止点仍维持 315.2 MiB，180 个磁盘派生保留，Scene daemon 连续，超时重开恢复原区段和封面。证据归 `.artifacts/main-window-retention-product-20261204/manifest.json`。仅清卡片的归因无净收益。其它缓存待取得独立归因后同入口复用。 [缩略图](thumbnail-delivery-design.md)

## 工坊、筛选和选择

5. **搜索和排序。** 公开关键词采用远端相关度并与原浏览排序各自保存，选择排序时一次消费当前草稿。搜索、分页、清空和远端查询验收见[关键词排序合同](../architecture/steam-workshop-acquisition-contract.md#keyword-search-order)。

6. **Other 的实际 Scene。** 3846577366 的 1,406,374 字节 `project.json` 超过入库分类读取的 1 MiB，已发布为 Other。实际 `scene.pkg` 让资料库认作 Scene，但播放入口及来源 DTO 旧规则都把物理分类当作 Scene 资格。第一批改两个消费点，让原目录、generation、marker 和租约继续有效。有效播放由实际作者包准备决定，旧代际和删除时沿原事务拒绝。后续是否细化未来入库分类，视跨目录更新、退役成本和实际可见价值决定。 [存储与播放合同](../architecture/steam-workshop-acquisition-contract.md#storage-class-and-playback)

7. **下载完成即时投影。** 下载卡片曾在落盘后等待整库发现。以当次提交返回的记录完成保存反馈，后续维护与验收见[下载完成回显](../architecture/steam-workshop-acquisition-contract.md#published-download-feedback)。

14. **下载/自建列表筛选。** 复用工坊分级词表，按类别内 OR、类别间 AND 投影来源、类型、分级、分辨率。无元数据显示「未知」，移除保存的状态分面，筛选复用库元数据。三类直接入口与 Web 依赖壳已实测，见[入库与播放合同](../architecture/steam-workshop-acquisition-contract.md#storage-class-and-playback)。筛选与旧偏好迁移仍开放。

15. **Shift 范围多选。** 按当前排序和筛选后的作品顺序计算包含两端的连续范围。固定首个有效锚点，重复 Shift 点击或 Shift 加方向键可扩展和缩回。普通选择与选择模式的其他动作结束原范围，换页或外部复位也撤销原锚点。锚点被过滤时从当前有效焦点或选中项接续。Shift 按下时保留原选择，原生识别为完成点击后一次提交集合、焦点和多选模式；原生开始拖放时沿现有单卡租约提交来源。屏保视频选择器仍只接受单个视频。首批把本地共用网格和多选作品选择器接入。随后接入四个在线来源的卡片状态和工具栏，范围可跨同一查询已载入的分页。批量命令只按当前来源实际支持的操作呈现，多选时停用单项播放。验证用已有 AppKit 鼠标、键盘、工具栏夹具和真实壁纸路径，覆盖端点、缩回、排序筛选、焦点撤销和普通交互。

    本地交付签名 Debug 用五个真实 Scene 下载验证，Shift 点击从第 1 张扩选到第 4 张，工具栏显示「已选 4 项」并进入「完成」，Shift 加左方向键缩回到 3 项，回车保持选择，按「完成」恢复常态。随后保留现有拖放与取消验收，原生夹具覆盖选择只提交一次、活动锚点保留、失效回退、原生 Shift 单卡拖放、无拖源时释放鼠标后继续记录滚动位置，以及屏保选择器保持单选。播放列表页头两项旧断言与添加选择器夹具的生命周期前置失败在基线复现。验证范围与构建标识见 `.artifacts/library-local-shift-range-20261204/manifest.json`。
