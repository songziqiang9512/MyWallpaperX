# Scene 与主界面后续改造

<!-- document-role: active-plan -->

以 `codex/engine-refactor-program` 的合入点 `bd1ffbe2a` 及其后续提交为基线。这里记录用户提出的 20 项的方案与实施边界。Scene 的待修顺序和现有问题由[开放队列](../scene/roadmap/scene-open-breakpoint-queue.md)维护。每个子批复核最新 HEAD 及其实际消费者，修完后把稳定约束交回对应合同。本设计中的实验条件和界面布局为拟定验收，运行结果归原证据入口。

## 场景、输入和属性

1. **视差。** 在 3768724269 分开测全局相机视差、相机运动和图层深度 shader。原作者的 `cameraparallax` 绑定 `camerashake`，`camerashake` 绑定 `parallax`。先做两个真实属性的四种组合，分别用中心、四角、一步位移与静止停留，比较每层像素位移、视角、回中时间和点击落点。对照 Y 向上/向下的坐标和旋转 90° 材质后，再按差异所在层改 `SceneLayerParallax`、相机输入或作者材质的原职责。3211615441 和 3708363772 分别补深度视差与仅图层深度的真实对照。无输入、视差关闭和多显示器独立指针都应保持正确。

2. **光照形态。** 3766387484 的 Sun rays 是第 80 层的 `lightshafts` 二维效果。先固定亮度、时间、比例和开关，量光束起点、方向、半高宽、羽化和重叠强度。沿绑定、坐标、采样、混合查第一个差异，加 `DIRECTDRAW=0` 对照。用 3781757083/344 核无相机视差、3719111841/188+384 核多束，也验不经过这个材质的三维灯。

3. **主窗详情引起掉帧。** 已移除旧式下载详情在缓存内容相同时的同步重读，保留实际元数据变化的持久化和资料库投影。剩余呈现波动按[开放队列](../scene/roadmap/scene-open-breakpoint-queue.md#user-feedback)取证。 [详情缓存合同](../architecture/steam-workshop-acquisition-contract.md#downloaded-detail-cache-reuse) · [实呈对照](../scene/capabilities/runtime-evidence-current.md#workshop-inspector-heavy-scene)

8. **完整显示的位置和自由模式底色。** 完整显示和可清色作品的自由留边色已交付。签名 Debug 在同一 3024×1964 屏上确认 3174321827 仅水平移动约 881 px，3750813609 仅垂直移动 263 px，均保持画幅大小。真实色井把 3174321827 灰边 RGB (182,182,188) 改为 (86,181,149)，恢复默认回到原值；3750813609 重开采用保存的颜色。证据归 `.artifacts/scene-fit-position-20261204/manifest.json` 和 `.artifacts/scene-free-backdrop-20261204/manifest.json`。 [作品取景合同](../scene/architecture/runtime-architecture.md#scene-work-presentation)

9. **通用调节折叠。** 已交付和作者分组一致的原生展开控件及五语文字。3174321827 的签名 Debug 面板实测辅助树从收起变为展开，135% 播放速度在收起后保留；原生夹具验证主题配色重排时收回焦点，并通过 Tab、Shift-Tab 往返。 [作品属性合同](../scene/architecture/runtime-architecture.md#scene-work-presentation)

10. **恢复默认。** 已交付居中的原生胶囊按钮。3174321827 实际面板从 135% 恢复至 100%，324 点原生夹具验证居中、作品独立及同时复位作者值。共同证据归 `.artifacts/scene-common-disclosure-20261204/manifest.json`。

11. **作者组件拖动。** 复用现有作者控件、热更新、指针和 SceneScript 存储。3601964477 的 `clock2/date2/day2` 是独立 Bool，音响另有条件项；3460973721 的 Combo 用字符串 `1/2`，3541394124 用 `0/1`。保留作者键、条件和选项值。3786330502 的标准拖动词条已随媒体开关显隐。3601964477 的星期实拖后禁用，原位保留；签名 Debug 中恢复默认清除旧位置，同进程交接完成首帧，再打开仍回到作者布局。旧写者退出、冷态清除、相邻作品与重新发布走现有事务门。 [存储复位合同](../scene/architecture/scene-launch-responsiveness-contract.md#scene-script-storage-reset)。原拖动证据归 `.artifacts/scene-authored-drag-20261204/manifest.json`，复位证据归 `.artifacts/scene-author-storage-reset-20261204/manifest.json`。

16. **可见画面。** 3846577366 归第 6 项。3847276426 的二维深度退化已修复，3847242475 原包视频已实呈，3453144799 原包在优化签名构建冷启动 4.59 秒出图。复用原验证。 [零深度与独立视频](../scene/capabilities/runtime-evidence-current.md#flat-depth-scene-playback) · [优化构建冷启动](../scene/capabilities/runtime-evidence-current.md#scene-3453144799-optimized-start)

17. **四件作者内容。** 3848480845 的[Web 毛玻璃](../web/current-state.md#canvas-2d-filters)已接入原生 Canvas 2D 滤镜。3025906564 的[尾焰](../scene/capabilities/runtime-evidence-current.md#static-sprite-physical-extent)已修正静态 Sprite 的物理尺寸。3244900931 的[作者拖动回弹](../scene/capabilities/model-runtime-evidence.md#puppet-translation-with-rotation)已恢复混合约束下的平移。3815236471 已恢复[悬停缩放](../scene/capabilities/runtime-evidence-current.md#numeric-layer-scale)，会话内容和隐藏层的命中待按[开放队列](../scene/roadmap/scene-open-breakpoint-queue.md#user-feedback)复核。

## 播放控件、关于和资源

4. **主窗播放条。** 已交付确认效果图的紧凑状态胶囊与完整玻璃条，以及「界面」中的总开关和两个独立显隐条件。对照签名 Debug 的短名、长名和 900 pt 窄窗画面，绿黄点和无后缀标题分别落在收起态，完整条保留作品命令及尾部音量。最终版按住播放键 2.15 秒后释放，视频仍处于当前会话；普通单击可暂停。三档模式、收藏、作品菜单、音量及固定预览各按原命令验证。设计与结果归 `.artifacts/main-window-playback-disclosure-20261204/manifest.json`。播放提交、9 张视频网格正反滚动与惯性反例见 `.artifacts/main-window-playback-bar-20261204/manifest.json`。 [播放条合同](immersive-ui-design.md#focus-and-playback)

12. **菜单栏长按停止。** 已交付短按播放或暂停、0.5 秒停止方块和环、2 秒沿原事务停播。3174321827 签名 Debug 实测短按暂停与恢复，0.93 秒、1.84 秒松手及拖出均维持播放，按满时鼠标抬起前会话已退场。换票据取消和辅助功能动作由原生夹具覆盖。证据归 `.artifacts/status-panel-hold-stop-20261204/manifest.json`。 [状态栏面板](status-bar-panel-redesign.md)

13. **菜单栏标题。** 已交付默认应用名和「界面」中的可选标题。隔离签名 Debug 实测回车去首尾空白、直接关窗保存、重启读取、清空后按 Tab 回到默认。原生夹具核旧快照和长标题的辅助功能全文。证据归 `.artifacts/status-panel-title-20261204/manifest.json`。 [状态栏面板](status-bar-panel-redesign.md)

18. **关于页。** 已交付居中 App 图标、名称、简介及赞助支持、加群反馈、GitHub 三个入口。赞助 sheet 显示两张原图、感谢及自愿留名说明。已核 600 × 480 五语布局、群号复制与赞助双图的辅助功能。App 菜单沿系统标准关于面板。 [About 职责](../architecture/appkit-migration.md)

19. **更新设置。** 已合并自动检查与「立即检查」。隔离签名 Release 实测默认开启、关闭及重启保持关闭、可手动进入 Sparkle 检查状态，重新开启后自动下载控件恢复。Debug 保留手动入口。 [更新职责](../architecture/appkit-migration.md)

20. **关主窗后的内存。** 已交付单次 30 秒延时释放静态图解码缓存，重开前取消。保留已交付位图、磁盘派生、在途读取、错误状态与播放。签名 Debug 运行 3750813609 并浏览原图副本的隔离网格，主 App 从关窗时 315.4 MiB 降至 35 秒时 212.6 MiB。快速重开跨过原截止点仍维持 315.2 MiB，180 个磁盘派生保留，Scene daemon 连续，超时重开恢复原区段和封面。证据归 `.artifacts/main-window-retention-product-20261204/manifest.json`。仅清卡片的归因无净收益。其它缓存待取得独立归因后同入口复用。 [缩略图](thumbnail-delivery-design.md)

## 工坊、筛选和选择

5. **搜索和排序。** 公开关键词采用远端相关度并与原浏览排序各自保存，选择排序时一次消费当前草稿。搜索、分页、清空和远端查询验收见[关键词排序合同](../architecture/steam-workshop-acquisition-contract.md#keyword-search-order)。

6. **Other 的实际 Scene。** 3846577366 的 1,406,374 字节 `project.json` 超过入库分类读取的 1 MiB，已发布为 Other。实际 `scene.pkg` 让资料库认作 Scene，但播放入口及来源 DTO 旧规则都把物理分类当作 Scene 资格。第一批改两个消费点，让原目录、generation、marker 和租约继续有效。有效播放由实际作者包准备决定，旧代际和删除时沿原事务拒绝。后续是否细化未来入库分类，视跨目录更新、退役成本和实际可见价值决定。 [存储与播放合同](../architecture/steam-workshop-acquisition-contract.md#storage-class-and-playback)

7. **下载完成即时投影。** 下载卡片曾在落盘后等待整库发现。以当次提交返回的记录完成保存反馈，后续维护与验收见[下载完成回显](../architecture/steam-workshop-acquisition-contract.md#published-download-feedback)。

14. **下载/自建列表筛选。** 两个入口使用同一原生复选面板，来源、类型、分级、分辨率各自可多选。类别内取并集，类别间取交集。沿库投影读取已有的分级和尺寸。两种方向都按精确像素尺寸匹配工坊已有的五档，其他已知尺寸和缺失尺寸各有入口。分级沿现有工坊标签和来源元数据；缺失分级显示「未知」。查询只在选择了分辨率时解析发布好的尺寸，不在筛选时打开媒体或补查远端。

    从库查询及保存字段移除状态筛选，旧 v4 的状态值被忽略。只有旧下载页的成人隐藏偏好迁移为大众、家长指导、未知。新增分面默认不筛选，独立保存每页选择并保留其搜索、排序、密度和滚动位置。清除筛选复用同一查询入口。三类直接播放入口与 Web 依赖壳复用已通过的[入库与播放验证](../architecture/steam-workshop-acquisition-contract.md#storage-class-and-playback)。本批验证真实下载和自建列表的多项组合、清除、回页及旧保存数据。工坊原查询继续发送其已有的分辨率和分级标签。 [Steam 工坊筛选](https://steamcommunity.com/app/431960/workshop/?l=english) · [作者分级定义](https://docs.wallpaperengine.io/en/scene/first/publishing.html)

    签名 Debug 使用 3601964477 和 3750813609 的隔离副本及实存分级、尺寸。下载页组合选择 Steam、Scene、大众级、3840 × 2160 时命中两项，单选 1440 × 2560 为零，清空恢复两项。将同两项加入自建列表后，单选竖版为零，追加横版回到两项，切页再返回仍保留列表条件。原生近门覆盖两入口、溢出、组合、空结果与清除；恢复播放门覆盖旧下载偏好和自建列表反例。证据归 `.artifacts/library-four-facets-20261204/manifest.json`。

15. **Shift 范围多选。** 按当前排序和筛选后的作品顺序计算包含两端的连续范围。固定首个有效锚点，重复 Shift 点击或 Shift 加方向键可扩展和缩回。普通选择与选择模式的其他动作结束原范围，换页或外部复位也撤销原锚点。锚点被过滤时从当前有效焦点或选中项接续。Shift 按下时保留原选择，原生识别为完成点击后一次提交集合、焦点和多选模式；原生开始拖放时沿现有单卡租约提交来源。屏保视频选择器仍只接受单个视频。首批把本地共用网格和多选作品选择器接入。随后接入四个在线来源的卡片状态和工具栏，范围可跨同一查询已载入的分页。批量命令只按当前来源实际支持的操作呈现，多选时停用单项播放。验证用已有 AppKit 鼠标、键盘、工具栏夹具和真实壁纸路径，覆盖端点、缩回、排序筛选、焦点撤销和普通交互。

    本地交付签名 Debug 用五个真实 Scene 下载验证，Shift 点击从第 1 张扩选到第 4 张，工具栏显示「已选 4 项」并进入「完成」，Shift 加左方向键缩回到 3 项，回车保持选择，按「完成」恢复常态。随后保留现有拖放与取消验收，原生夹具覆盖选择只提交一次、活动锚点保留、失效回退、原生 Shift 单卡拖放、无拖源时释放鼠标后继续记录滚动位置，以及屏保选择器保持单选。播放列表页头两项旧断言与添加选择器夹具的生命周期前置失败在基线复现。验证范围与构建标识见 `.artifacts/library-local-shift-range-20261204/manifest.json`。

    Wallhaven 与 Pixiv 共用第一阶段的选择手势。网页结果及分页仍由各浏览会话维护，选择集合、焦点和模式由主窗口 Presenter 提交。追加页接续原锚点，同查询刷新只剔除消失条目。切换作者、查询或账号作用域撤销旧选择及其操作。工具栏沿现有选择和完成入口，全部已下载且可组织时复用收藏、添加到播放列表的事务。范围模式统一关闭详情、临时预览和单项播放的焦点入口。测试覆盖匿名来源的真实分页、相邻单项操作、条件不满足的关系操作，以及从多选缩到一个时仍处多选模式。Steam 和 Pixabay 的独立分页网格随后接入同一选择合同。

    在线图片交付已用签名 Debug 验证 Wallhaven 实际追加页后从首页锚点选中 36 项，Pixiv 实选 4 项后 Esc 退出，搜索更新时撤销旧范围。Wallhaven 两张公开原图经原下载流程保存，批量收藏后显示「取消特别喜爱」，加到隔离列表后实际有两张。修正慢速搜索在退出多选时失焦，复测两次输入从 `fore` 到 `forest` 保持原搜索框。范围、来源切换与验证限制归 `.artifacts/online-image-shift-range-20261204/manifest.json`。

    Steam 与 Pixabay 的分页集合视图保留各源现有布局、滚动、缩略图和单项下载。两个来源把已载入顺序交给同一范围计算，Presentation 负责选择回执；工坊默认焦点和详情身份沿原语义。工坊按导航代次及作者内搜索切换范围，Pixabay 按首搜参数的发布切换范围，续页保留锚点。两种卡片复用现有勾选样式，工具栏接前述通用命令。实际验证包括跨页、切换排序或查询、退回单项、单卡操作以及两来源独立选择；批量关系仍要求所选作品均已下载且可组织。

    Steam 已用签名 Debug 的实际公开列表从首屏扩选到下一页，共 46 项，方向键缩回和回车隔离均通过。在更新构建中，打开实际详情再按工具栏「选择」会关闭详情，原卡片的详情动作在多选中无效。真实 AppKit 夹具覆盖分页、查询撤销、旧菜单回执、就绪条目组织和保存进度。Pixabay API Key 在隔离环境不可用，用产品原生网格夹具验证 Shift 扩选、缩回、Esc、相邻单项以及详情按钮禁用。证据归 `.artifacts/paged-browser-shift-range-20261204/manifest.json`。
