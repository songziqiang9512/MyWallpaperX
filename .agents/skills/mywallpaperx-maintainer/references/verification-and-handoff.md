# 验证、调试与交接

按任务选一节。[选择测试](#选择测试) · [失败分诊](#失败分诊) · [首次隔离运行](#首次隔离运行) · [AppKit 与窗口](#appkit-与窗口) · [运行隔离](#运行隔离) · [日志与签名](#日志与签名) · [提交范围与文档](#提交范围与文档) · [Git 交接](#git-交接)

## 选择测试

只读审查沿源码和既有证据走，写明什么实验能推翻判断。允许实际验证时，从[仓库工作流](../../../../docs/development/repository-workflow.md#并行与验证)选阶段。`verify_scene_change.py` 也覆盖 App、Video、Web 和仓库治理。下面是可独立使用的例子，从仓库根执行，换成涉及的真实路径或模块。

```sh
# 预览某路径的影响，即使文件还没改
python3.12 -B script/verify_scene_change.py --phase inner --path MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift
# 文件在本地已有改动时才用。多文件重复传 --owned-path，改名含旧、新路径
python3.12 -B script/verify_scene_change.py --phase inner --base HEAD --owned-path MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift
# 仅在需要重现这个行为时运行对应模块
python3.12 -B -m unittest script.tests.ui.test_wallpaper_library_query
```

前两条默认只预览。`--base HEAD` 比较当前工作区和 HEAD，已经拉取并提交的变更不会入选。查一批已提交改动时以更新前的提交作为 `--base`，确保检出版本对应目标终点。若提示没有变更文件，先核基线和路径。核对选中和排除的路径、未映射源码、实际模块与断言，确认计划适用再加 `--run`。路径筛选不会隔离其他会话的源码或构建输入。命中测试组、编译了目标、执行了目标行为需要分别确认。

- Swift 产品改动做 checkpoint Debug 构建。GPU、VM、生命周期或实际可见变化按影响面补隔离运行。只改说明文字时核相关链接、索引与文档合同。
- 共享目录发生 `input file … was modified during the build` 时先查写入者和真实输入。必要时固定相同版本、依赖和本批改动到独立检出复验。性能测量时排除同时运行的构建、测试和分析器。
- 只补验证记录且源码、测试选择、构建输入和运行身份没变时，只复核改动的证据与文档。运行结果按实际验证的版本报告。

## 失败分诊

先保留首个有区分度的错误，原样复现。把可疑变量逐一换掉，让两种解释产生不同结果。

| 症状 | 最有用的区分 |
|---|---|
| 源码移动后编译、链接或脚本失败 | 对照 App target 和独立 Swift 夹具的实际编译输入、隔离参数、模块及资源。先修过时的文件清单或替身，不能为满足旧的源码形状断言而恢复重复实现。 |
| 单跑通过，连跑偶发读到旧值 | 先证明动作或发布已到消费者，再查回执和最终状态。例如 [Steam 网格](../../../../script/tests/fixtures/SteamBrowserContainerHarness.swift) 在主队列还没交付输入时也显得空闲。先等已排队的输入，再等快照、布局和预期内容。保留超时失败，避免延长固定睡眠或放宽断言。 |
| 本地化结果只在独立测试中错 | 核对测试包实际载入的字符串目录、语言和查找表。[来源搜索](../../../../script/tests/ui/test_wallpaper_library_query.py)编译产品目录后指定简体中文运行。不要把译文复制进夹具或改产品匹配规则迁就缺资源的测试。 |
| 怀疑回归或已有失败 | 在变更前后用相同输入、启动方式和断言比较。只改夹具时用同一版产品复验，保留能让错误实现失败的反例。基线也失败仅说明它能重现，仍要检查新改动是否扩大影响。 |
| 已启动但没画面、没声音或没退出 | 对齐实际进程、请求、屏幕和资源，沿准备、提交、消费、释放定位首个缺失结果。崩溃查实际堆栈，GPU 错误查对应 command buffer。 |

## 首次隔离运行

- Scene 内部资源或 GPU 问题可从直接 Host 入口开始。IPC、崩溃恢复经过 client 和 daemon。普通选择、改设置、跨引擎切换还需从真实 App 分发，核对同一请求到达对应屏幕。Web 与 Video 同理，实际经过哪段就报告哪段。
- [checkpoint](../../../../script/build/run_checkpoint_build.sh) 默认禁签名且退出清理临时构建。需要启动时用独立 DerivedData 和项目的 Debug 签名配置生成候选，核对真实 App 路径、运行参数和 DEBUG 入口。注意 [build_and_run.sh](../../../../script/build/build_and_run.sh) 会按名称终止 App，不能用它打断用户或并行会话。
- 从所需入口的 `--help` 取得参数。[Scene 样本副本](../../../../script/scene/scene_sample_snapshot.py)、[Scene 运行](../../../../script/scene/scene_wallpaper_benchmark.py)、[Web 运行](../../../../script/web/web_wallpaper_benchmark.py)沿用现有准备、验签和隔离方式。真实媒体只读。核对输入、候选 App、请求和本轮输出，按[产物规则](artifact-governance.md)收尾。

## AppKit 与窗口

沿[现有 AppKit 分工](../../../../docs/architecture/appkit-migration.md)查窗口、响应链和实际接收命令的对象。UI 投影产品结果，不能因页面换绑或关闭而改写已提交的桌面。窗口定位和输入使用目标屏幕当前几何。

| 观察 | 容易混淆的因素 |
|---|---|
| 点击、悬停或复用后操作错对象 | 在动作发生时核当前绑定。[hitTest](https://developer.apple.com/documentation/appkit/nsview/hittest%28_%3A%29) 使用父视图坐标。合成事件不会移动系统指针，同时读取 `mouseLocationOutsideOfEventStream` 的夹具需保持两者一致。让事件泵送达 mouseUp，不能假定 mouseDown 一定进入嵌套循环。 |
| 旧卡片没释放 | [visibleItems](https://developer.apple.com/documentation/appkit/nscollectionview/visibleitems%28%29) 与实际视口相交分开查。按动作划分 `autoreleasepool`，让弱引用或值跨阶段，排除夹具自己强持视图。保留产品的 Swift 隔离设置，局部 UI 函数按需标 `@MainActor`。 |
| 滚动、点击性能 | 把预热、等待前台和实际动作分开计时。核 active/key、输入到达与实际位移。遍历 AX 树可能创建单元格，AX 动作可能先滚动。`performClick` 含模拟按压，`sendAction` 只测分发，不能直接比较。缓存压力看排队、解码和淘汰。 |
| 内存状态正确但用户看到旧画面 | 布局、图片属性和同一事务内的 `CALayer.presentation()` 读值都不能代替真实画面。强制刷新会干扰测量。ScreenCaptureKit 查询自身窗口尺寸为零时，对照实际 NSWindow 和最终像素宽高。核同一画面中的身份、位置和内容。 |

## 运行隔离

导出源码运行测试时，为导出目录提供独立 `.git`，不要让测试进程继承指向真实工作树的 `GIT_DIR`、`GIT_WORK_TREE` 或 `GIT_INDEX_FILE`。测试夹具会初始化仓库、切换分支和创建提交；refs、index、config必须独立，只读对象缓存可以共享。

- 普通 GUI 副本要核对 Foundation 实际目录与偏好域。临时 HOME 或新 bundle ID 未必隔离 Keychain、App Group、固定 IPC 和真实用户目录。只操作本次测试域，不能按名称删除身份不明的运行点。
- xctrace 先等实际 started 通知，按动作时间戳核对跟踪范围。调试器附加时确认断点已解析到目标模块。父进程返回或调试器退出后，仍须核实目标 PID 已退出再释放运行点。Darwin 通知注册的文件描述符由 `notify_cancel` 关闭，不重复关闭。

共享 App、helper、GPU 和 DerivedData 的运行串行安排。检查 `run_native_app` 等入口是否已经取得会话锁，避免父进程持有同一文件锁并等待子进程。最后一个验证命令也可能产生进程和输出，结束后只回收本任务创建且已确认身份的资源。

## 日志与签名

用现有诊断记录和实际进程的 subsystem、category 关联请求、屏幕、会话和撤销原因。避免输出凭据、书签、私人路径、原始作者内容或逐帧大载荷。日志只能证明对应代码执行。

查错版本或签名时核 staged App 及实际 helper 的路径、可执行文件摘要、Team ID、CDHash 和签名。Debug 实现可能在 `*.debug.dylib`，只比对启动桩会漏掉变化。发行时再按[发布流程](../../../../docs/release/release-signing.md)核最终包、嵌套代码、权限、架构、公证和 Gatekeeper。构建通过、本地签名和正式发布分别说明。

## 提交范围与文档

- 查整批提交时先固定起点、终点与分叉点。`git log A..B` 不含 A。明确包含起点时，从其相应父提交比较，合并提交先确认主线。逐项看关键提交，再用净差异和现存调用确认哪些变化仍有效，排除撤回、迁移中间态和别人的工作区修改。
- 从实际差异判断改变的是哪条行为、哪个写入者、何时失效或如何验证。用旧说法、旧入口和链接反查现役专题。修正会让下一次判断出错的内容，保留历史实验适用范围。无需逐提交写日志或改历史快照。
- 对照[文档角色索引](../../../../docs/document-role-index.json)和[开发工作流](../../../../docs/development/repository-workflow.md#代码与知识交付)。已有 `navigation-audit` 的正文变化时，实际复核后再同步该项日期、摘要、范围与限制。不要批量刷新无关记录或提高篇幅上限。

```sh
python3.12 -B script/governance/document_registry.py --audit
python3.12 -B script/governance/document_health.py --check
python3.12 -B -m unittest script.tests.scene.test_scene_semantics_coverage.SceneSemanticsCoverageTests.test_relative_markdown_links_and_fragments_in_documentation_exist
```

最后一条检查真实受管文档的相对链接和锚点。链接工具自身的单元测试只测检查器。

## Git 交接

- 先分开看工作区、暂存区和未跟踪文件。空的 `git diff` 不包含后两类。新文件逐个核内容，生成物改源头。相同文件有人并行写入时先分清具体改动，不能整文件替换或代交。
- 已获提交授权时逐路径暂存，核对 `git diff --cached --name-status` 和本批 `git diff --cached --check -- <路径>`。可用 `python3.12 -B script/governance/commit_preflight.py --strict --owned-path <路径>`，多路径重复传参。若暂存区混有他人工作，保留原状，隔离本次提交内容。仅当整个文件均属本批时才能用 `git commit --only` 按路径提交，它也会带入该文件未暂存的改动。提交后以实际提交差异和状态核对。
- 已获推送授权且分支分叉时，先获取目标分支。用 `git log --left-right --oneline HEAD...@{upstream}` 区分两端独有提交，确认上游就是目标。处理冲突时对照共同基线和两端语义，验证合并结果相对两端的差异。正常推送后核对远端引用，远端再次推进就重新评估，不用强推覆盖新提交。
