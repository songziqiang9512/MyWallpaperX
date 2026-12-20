# MyWallpaperX 技术栈与架构路线边界

<!-- document-role: stable-contract -->

本文决定各模块能修改什么、如何协作以及何时结束工作。实际接线与尚存的偏差见[源码地图](repository-map.md)，变更方法见[开发工作流](../development/repository-workflow.md)。下列边界约束新增和替换的代码，不代表存量实现已经全部符合。

<a id="product-architecture"></a>
## 全仓架构与依赖方向

从用户动作看三条相交的路径。下载完成可以更新资料库，播放提交可以更新最近使用，两个结果都不能代替一次新的播放选择。

- 入库时，来源确认具体内容版本，再向目录发布可用项。
- 浏览时，目录查询把来源记录和用户关系组合成页面。列表顺序可供轮换，当前视图的生命周期不约束桌面。
- 播放时，选择发起事务，来源准备输入，执行端产生每屏结果，事务依据回执决定提交或恢复。

| 边界 | 有权决定 | 传给其他模块的最小结果 |
|---|---|---|
| App 装配、AppKit 窗口与 Shell | 装配依赖，处理焦点、选择、可见范围与交互 | 带来源的用户动作和可见项需求。窗口关闭撤销预览，已提交桌面继续运行 |
| 本地视频、图片、Steam、Pixabay、Wallhaven、Pixiv | 各自负责发现、导入或获取、版本发布与撤销。获取服务交付暂存文件和下载回执，Swift 完成入库 | 来源引用、能力、可用性与当前版本。只有实际使用文件的消费者取得对应访问权和使用期 |
| 用户关系与目录 | 关系存储拥有收藏、列表和最近使用。目录把来源事实与关系组合成只读项 | 视图和轮换消费相同身份与顺序。筛选、临时离线和缓存丢失不能作为删除关系的依据 |
| 选择、切换与公共策略 | 播放序列决定下一项，WallpaperManager 持有唯一切换事务。暂停策略、质量偏好与系统采集各自独立 | 执行端获得目标、请求和实际用到的参数。界面分别显示选择中、已提交和实际执行结果 |
| 播放执行与系统输出 | Video 管解码与图层，Web 管文档和媒体，Scene 管场景与合成。静态图和动态截帧交给同一[系统桌面写入者](../development/main-window-playlists-redesign.md#system-desktop-writes) | 各自报告带请求和目标屏身份的结果。屏保扩展另消费已发布媒体，不参与桌面切换 |

### 新代码归属

- `App/` 装配窗口、来源和执行端。跨模块选择在此连接，状态转换由负责该状态的类型执行。`Shell/` 管交互，`Shared/` 只接收展示所需的值与动作。关闭窗口后仍要成立的业务规则不能由视图或观察者持有。
- `Modules/` 解释各自的内容、账号和入库语义。接入一个新的图片来源时，它提供来源身份、下载和本地发布，复用目录查询、用户关系和静态桌面应用。无需在播放器里识别来源名称。
- `Core/` 承接跨来源规则和独立的执行能力。执行端消费准备输入，不反查来源服务、界面或设置单例。新增一个 Scene 效果先找已有材质、资源和合成能力，缺哪种通用语义就补到对应阶段，不增加一条按效果名分发的渲染链。
- 只有语义、变化原因与寿命一致的逻辑才共享。首先把状态与修改它的操作放在一起。已有类型足够就直接传值，有独立行为和真实消费方时才增加接口。目录表达依赖方向，不要求为每层建立 target、协议或转发对象。

<a id="playback-boundary"></a>
### 从 WallpaperManager 分离来源职责

保留一个接纳选择、驱动切换和提交桌面的入口。按以下依赖顺序拆开视频库与公共播放，沿用现有序列、切换事务和来源分发，不再新建总协调器。

1. 先把派生任务交还视频库。缩略图和静态帧的生成、去重与失效一起迁移。清理派生文件只影响相应资源，不能撤销桌面选择。当前桌面仍需使用的文件等实际消费者释放。
2. 视频列表只有一个写入者。`VideoLibraryIndex` 接收导入、派生信息、个人设置和重置，合并启动增量，沿原串行 SQLite 存储保存。目录与页面读同一份发布结果。Manager 只把已有视频选择绑定到结算后的稳定身份，不因加载、探测或重试改变已提交的播放。
3. 跨类型选择只消费目录给出的顺序、引用和可用性。序列提出下一项，Manager 接纳并分发，来源按票据准备，事务决定何时交接。公共逻辑不读视频数组、缩略图队列或工坊下载记录。新增来源只需接入目录和准备分发，复用已有执行端时不改切换事务。

App/Playback 中的 Manager 扩展接收用户意图、驱动切换和回写产品状态。Core/PlaybackControl 决定序列和事务迁移，视频导入资格与执行参数由 VideoLibrary 处理。停止与后继交接共用同一退休回执，只有无后继的退出才补发空播放投影。

每步随状态迁走修改它的操作，删除旧写入口。用混合列表中播放 Web 时重扫视频库、候选视频准备时移除它、切换失败后继续轮换，分别验证当前桌面、候选和已提交顺序互不覆盖。具体存量入口见[源码地图](repository-map.md#deviations)。

<a id="handoff"></a>
### 请求、回执与失效

- **选择与提交分开。** 一次选择沿用原票据。来源准备返回带类型的播放输入，保留请求关联和资源使用期。必需字段由发起方提供，接收方不补造身份。一次性命令直接交给负责方，多个观察者只订阅已发生的事实。调试入口复用同一接纳和提交路径。
- **变化只传播到受影响者。** 同路径换版只使依赖该版本的派生资产失效。选择 B 后又选 C，迟到的 B 可以完成独立入库，但不能提交桌面、清掉 C 的加载态或覆盖其错误。目录版本、选择票据和设备资源寿命分别解决不同问题，不串成全局版本锁。
- **释放跟着最后一次真实使用。** 取消选择立即撤销提交资格。窗口、解码器、GPU 或系统宿主仍在使用的资源，由实际使用方完成后释放。移除显示器时只撤销该屏需求。切换、失败和回滚顺序以[播放事务](playback-lifecycle-transaction-design.md#三唯一产品事务)为准。

## 1. 产品基线与迁移目标

**产品平台：macOS 26 及以上，仅支持 Apple Silicon（arm64），不承担 Intel／Rosetta 产品兼容。** 自有 App、helper、compiler/VM worker 的发行构建统一 arm64；第三方嵌套二进制必须具备可原生执行的 arm64 slice，不为减包盲目修改供应商签名。覆盖 M1 及更新目标设备，具体 Metal 能力按 device/pipeline 查询，不把最新芯片能力作为全机型前提。构建与发布配置保持同一最低系统声明，系统版本调整是独立验证事项。优化边界见[顶层设计](../scene/architecture/runtime-architecture.md)，设备与性能验收归[性能卡](../scene/roadmap/performance-convergence-card.md)。

产品基线是 Swift-first 的原生 macOS 工程：AppKit 承担 App 生命周期、主界面、窗口和桌面宿主，界面职责见 [AppKit 合同](appkit-migration.md)；Swift 承担产品模型、播放生命周期与 Scene host/runtime 所有权，Metal 承担 Scene GPU 执行，Python 承担测试、矩阵和开发自动化。Scene使用QuickJS-NG执行脚本、包内shader编译工具生成MSL、同二进制daemon承载播放；具体支持范围由能力表和运行证据说明。

Scene执行链为 `authored data → prepared Program/graph/resources → typed frame update → Metal encode → unique compositor/output`。Swift管理作者identity、顺序、资源与生命周期；QuickJS-NG执行脚本语言，glslang/SPIRV-Cross处理通用shader编译，数据驱动粒子解释器推进模拟，Metal完成编码和合成。当前能力边界查[Scene能力](../scene/capabilities/README.md)，职责及源码入口查[运行架构](../scene/architecture/runtime-architecture.md)。

## 2. 长期技术职责

| 技术 | 长期职责 | 不得承担的职责 |
|---|---|---|
| Swift + AppKit | App、窗口、设置、桌面宿主、Scene 格式/typed IR、资源、属性、生命周期、host bridge、Metal 调度、诊断与 IPC 合同 | 不重复实现完整 ECMAScript VM 或通用 HLSL/GLSL 编译器；不新增 SwiftUI 产品面 |
| SwiftUI | 产品界面统一用 AppKit | 不引入 SwiftUI 界面或 hosting bridge |
| Metal + MSL | GPU 渲染、合成、effect、粒子和经性能证据选择的 compute kernel | 不按样本、路径、hash 或资产名决定产品算法 |
| C | ECMAScript VM 嵌入 API、稳定跨语言 ABI、opaque handle、buffer 与销毁合同 | 不承载第二套资源/属性/RenderGraph 模型 |
| C++ | 第三方 shader compiler、IR/reflection 转换及必要的 compiler worker 内部实现 | 不接管 App、窗口、资源生命周期、用户属性或 compositor |
| C# + .NET（限定获取服务） | 独立 SteamService 的 Steam 网络认证、结构化浏览/订阅查询与 CDN 传输；单一获取职责已生效，按 [Steam 获取合同](steam-workshop-acquisition-contract.md)维护 | 不进入播放 multiplexer，不接管 UI、用户意图、库记录、Scene 状态、graph 或 compositor；不得扩成通用后台平台 |
| JavaScript | Workshop SceneScript 内容及项目自有脚本 fixture | 不作为主 App UI、产品服务或构建系统语言 |
| Python 3.12 | 测试、fixture、benchmark、矩阵、证据聚合和开发工具 | 不进入 App 帧循环或成为发布产品的 Scene runtime 依赖 |
| Objective-C / Objective-C++ | Apple 或第三方 API 没有可维护 Swift/C 入口时的薄适配层 | 不作为新模块默认实现语言 |

新增 Rust、Vulkan/MoltenVK、Electron、另一套 UI runtime 或完整 C++ renderer 不属于默认路线。只有当前栈存在可复现且无法通过较小边界解决的缺口，并完成维护成本、发布体积、签名、公证、arm64 原生依赖和退出方案评估后，才能单独提案。MirageWallpaper 等项目只提供 clean-room 结构线索，不是复制实现或引入第二套 renderer 的依据。

## 3. 不可破坏的架构不变量

### 3.1 Swift 拥有产品状态，语言运行时拥有语言语义

壁纸质量由 App 保存用户请求，各执行端只接实际消费字段。Scene 的原调度、资源、材质和终端生产者给出实际执行事实，Web 由 WK 宿主按内容合同投递帧率建议，Video 画质跟随实际轨道。新启动和拓扑重建取当前设置种子，播放差分沿现役命令交付。设置回显和逐档交付见[画质执行合同](wallpaper-quality-execution-contract.md#quality-feedback)，渲染职责见 [Scene 合同](../scene/architecture/runtime-architecture.md#effective-quality-policy)，代码定位见 [源码地图](repository-map.md#wallpaper-quality)。

以下事实必须由 Swift typed contract 统一表达，不能藏入 sample dispatch、VM 全局状态、C++ backend 或 IPC 文本协议：

- project / scene / object / layer / effect / pass / resource / target identity；
- 作者声明的 source order、effect order、pass order 和 graph dependency；
- immutable value/event snapshot 中用户属性、Timeline、pointer/audio event/value 与系统输入的提交顺序；
- resource/provider publication 中 generation、readiness、surface identity、history 与 teardown；
- topology/VM mutation transaction 中动态对象/层/effect/graph 变化、handle identity 与 mutation 顺序；
- Program ABI、reflection、资源绑定、render state、诊断和产品 fallback 状态。

作者 shader 的词法、语法、类型和代码生成由通用 compiler backend 承担；ECMAScript 语言行为由真实 VM 承担；粒子组合由 component interpreter 承担。Swift host 负责输入规范化、能力/资源边界、调用预算、结果校验和生命周期，不再把这些完整语言逐项重写成 Swift 专用 parser/compiler。

所有 Scene effect 共用实际编译、活跃接口/表示、资源依赖和执行合同。效果名、固定源码形状、pass/target数量或kernel/方向/scale组合不能成为播放许可白名单；准备 owner 已接纳的事实不由另一效果 owner 重判。拒绝须落到确实未实现的语言/操作/组件、实际接口或资源不相容、越界/预算及生命周期错误，并限于受影响单元。现有按源码形状工作的兼容补偿属于待通用化债务，应由原编译器/typed ABI边界替代，不能持续扩大模式名单或变成永久规范。

上述三类动态输入由同一个 frame commit 决定 producer 优先级、同帧/下一帧可见性和冲突，但保持不同 typed channel；resource generation 或 topology mutation 不得为复用普通 property 代码而伪装成 value-only 更新。

sample ID、layer ID、路径、hash 和资产名称可以用于装载作者声明、选择共享 component/API primitive、identity、缓存、provenance、诊断和回归定位；不能选择样本专用可见算法或固定输出。definition/material/shader path 选择对应作者数据，以及 particle/API name 选择共享 registry 项，属于正常数据驱动执行。

### 3.2 失败按风险分级

- 路径逃逸、越界 GPU range、实际在用资源或执行超过硬预算、target hazard、stale handle、生命周期破坏、VM/compiler timeout 或 OOM 等安全与状态完整性问题拒绝最小不安全单元。可选缓存满、缺失或损坏只跳过缓存并沿原读取链重建，不成为壁纸播放许可。
- shader/pipeline、optional provider、单个 effect/pass/script binding/particle system 等局部视觉问题默认 fail soft：停用失败单元，保持可安全执行的 base layer 和其他对象，并输出 typed status。
- optional 输入使用作者默认、关闭 combo 或保持原始输入；未知且未被消费的非关键 metadata 保真并告警。
- 不得伪造资源、target、history 或 binding，也不得静默切换到语义不同的算法。

### 3.3 Metal 是 macOS Scene 的唯一 GPU 主后端

Scene renderer 保持 Metal-first。引入 shader compiler 只改变作者 shader 到 MSL/metallib 的编译路径，不引入并行 Vulkan renderer，也不改变 RenderGraph、资源身份和 compositor 的所有权。

CPU 热点先用 Instruments、Metal System Trace 或同等可复现证据定位；能用 Swift 数据布局、缓存、批处理或 Metal compute 解决时，不为单点性能猜测扩大 C++ 所有权。

### 3.4 跨语言接口必须窄、typed、可销毁

跨 Swift / C / C++ 边界只传递版本化 plain data、不可变 byte buffer 或 opaque handle，并明确长度、编码、线程、取消、所有权和销毁规则；编译结果返回结构化 diagnostics、reflection、稳定错误码和显式 ABI version。

不得把编译器 AST、C++ 模板容器、裸引用、Swift 对象图或 renderer 内部对象作为长期公共 ABI。长期跨模块或可替换依赖优先使用 C ABI 或进程协议；Swift C++ interoperability 只用于同一受控模块内的有界实现。[Swift C++ interoperability](https://www.swift.org/documentation/cxx-interop/)

### 3.5 进程边界服务于故障隔离

XPC 或 bundled helper 只有在需要隔离不可信代码、编译器崩溃、权限或可重启资源时才引入。允许跨进程的消息是场景启动/停止、属性或输入批次、编译请求、缓存结果、surface/resource handle 和 diagnostics；禁止把 draw、pass、uniform、JS property access 或每帧小对象调用拆成 XPC 往返。[Apple XPC](https://developer.apple.com/documentation/xpc)

作者shader由包内固定的glslang/SPIRV-Cross工具在可终止子进程中编译。Swift准备owner持有输入、超时/输出预算、取消、产物接纳及失败归因；作者内容不能选择可执行文件或任意启动参数。

Video、Web、Scene 采用一致的控制面/播放面隔离：主 App 管用户意图、设置、唯一共享采集与异步会话控制；独立后台 AppKit 播放进程管桌面窗口、时钟、输入和渲染，不依赖主界面逐帧驱动。高频音频经后台有界单向投递，控制和目标身份变化仍由各会话 owner 串行裁决；新输出就绪后才退休旧输出。普通 XPC service 不承担桌面窗口或 WindowServer UI 所有权，窗口 renderer 使用 App 包内的独立 AppKit 入口。[Designing Daemons and Services](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/DesigningDaemons.html)

[共享管道分帧](../../MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift)只在新到字节中查找换行符（LF）。完整行按原顺序交付，忽略空行，仅暂存未完成的尾部。分帧不解码、不裁剪，也不决定是否接收；各端点仍负责帧大小、内容、身份校验和撤销。见[跨块与空行回归](../../script/tests/scene/test_daemon_line_framing.py)。

产品切换事务由 WallpaperManager 的唯一意图权威持有；引擎只报告身份化准备/可交接事实并执行授权的激活、回滚和退休。正常退出等待三类型精确播放进程的实际退出，父死亡兜底独立于子主循环；Web/Video窗口可见确认与Scene实际presented保持不同证据等级。迁移职责与旧分支退出见[播放生命周期设计](playback-lifecycle-transaction-design.md)。

系统锁屏与屏保仅支持Video，使用单一MyWallpaperXSystemWallpaper.appex；App唯一publisher发布视频与静帧，扩展独立用AVFoundation播放，macOS管理远程surface、认证和退出。系统目录只提供screenSaver，desktop为空，不捕获、覆盖或恢复桌面；不依赖主App存活/逐帧驱动。私有协议局限ScreenSaverSources/Native，不改系统Index、不重启服务、不编入Scene/Web。旧.saver源码及target退役，已安装旧组件保留同根别名，确认后按已知ID移除；活动socket只用于桌面暂停。主动即时锁屏尚未实现，自动屏保、锁定及预览按[专项](../development/lock-screen-screensaver-design.md)分别验证。

<a id="owner-migration"></a>
### 3.6 替换和分期迁移

能一次替换就沿原入口切换所有调用者，删除旧代码和中转状态。普通提取、合并或删除不引入迁移开关。跨批迁移按能独立交付的用户结果切分，每批让一种职责完整转移，说明仍由旧实现承担的范围、回滚位置与退出条件。

仅在通用执行器分期替换旧执行器时，沿用单一选择处，显式登记以下路由。两条路径不能同时决定产品输出。

| route state | 约束 |
|---|---|
| `observe-only` | 新路径只观察/诊断，不发布产品输出 |
| `prefer-generic` | 新路径优先，旧 owner 只处理带 typed reason 的已验证 bounded fallback |
| `generic-only` | 新路径独占产品执行；旧实现至多为离线 oracle |
| `disable-generic` | 显式故障回滚；必须记录触发、影响面与退出条件 |

在路由决定处保留身份、原因和计数，诊断按需读取。进入 `generic-only` 前必须有纵向正证、局部失败反例、新组合/未见 fixture、fallback 审计和原子回滚演练；旧 owner 只有在产品引用撤销并同步权威文档后才可删除。长期双执行或长期 `disable-generic` 都是未完成迁移。

## 4. Scene 运行单元

[Scene 播放进程](../scene/architecture/scene-runtime-daemon-contract.md)内，Session 持有场景时钟，脚本消费者共用同一 QuickJS 域。Surface 持有本屏模拟实例、冻结帧和图形资源。多屏共享准备结果和脚本采样，各屏按实际尺寸执行与呈现。数据分期及合成顺序见[运行架构](../scene/architecture/runtime-architecture.md#data-phases)。

## 5. SceneScript

QuickJS-NG core和本地维护补丁位于`Systems/Script/QuickJSNG`，固定上游与许可证由其README和LICENSE记录。Swift bridge负责host API、typed mutation、事件/计时、属性优先级和销毁；JS heap与typed提交有不同的撤回边界。运行域不提供DOM、Node、文件、网络或任意native module，执行、heap、stack和任务预算由现有runtime管理。

具体API、clone、shared/localStorage、暂停及失败范围查[SceneScript能力](../scene/capabilities/scenescript-api-coverage.md)。VM可运行不表示全部作者API已实现。

## 6. Shader编译

包内`SceneShaderCompilerTools`提供glslang与SPIRV-Cross，来源和许可证由`SceneShaderCompilerLicenses.bundle`中的manifest记录。Swift负责作者预处理、source provenance、variant/资源需求、host uniform、Program ABI和生命周期；通用后端生成MSL及reflection。现有Swift frontend仍为有界fallback，按typed route决定是否使用，不能让两条路径各自发布输出。

编译与PSO准备发生在加载或实际失效边界；普通帧消费准备产物。编译失败局限到受影响的pass/effect，资源/提交身份错误仍拒绝对应无效单元。执行范围查[材质与shader能力](../scene/capabilities/render-graph-shader-coverage.md)，缓存与准备查[启动合同](../scene/architecture/scene-launch-responsiveness-contract.md)。

## 7. 各引擎的扩展入口

Video 的准备与交接看[播放事务](playback-lifecycle-transaction-design.md)。Web 的文档、媒体与导航看[宿主合同](../web/dedicated-host-process-design.md)和[现役状态](../web/current-state.md)。Scene 从[问题队列](../scene/roadmap/scene-open-breakpoint-queue.md)与[开发工作流](../scene/development/development-workflow.md)定位消费者。

## 8. 性能与效率合同

按触发工作量的因素决定数据归属。先让不需要的工作消失，再考虑把它挪到后台或缓存结果。

| 触发点 | 正常工作 | 应移出的成本 |
|---|---|---|
| 启动、恢复和选择 | 读取目标项及必需依赖，保留旧画面到交接 | 整库补扫、可选缓存写入、非当前内容的探测。重复刷新在枚举和解码前合并 |
| 浏览、滚动和预览 | 来源变化时更新索引，视口变化只交付可见项差异 | 每次可见性探测重建全库 ID、每次进度变化重排整个历史、在主线程做批量文件操作 |
| 属性、显示与资源变化 | 区分实时值、准备产物失效和拓扑变化，按最小范围更新 | 只为改值重启进程，重复解析作者声明，重新验证无关资源 |
| 连续播放 | 复用准备结果，仅为活跃消费者推进时钟、采样、生成快照和编码 | 没有脚本消费者仍发布脚本专用快照，为关闭的预览解码，按屏重复采集同一系统输入 |
| 隐藏、暂停、退出 | 停止失去需求的生产者，保留恢复和在途释放所需状态 | 空轮询、无人消费的历史队列、无期限保留的候选和预热实例 |

只有可被新值完整替代的采样才能合并。保留顺序会影响结果的输入、命令和完成事件，避免丢掉点击、终态或最后一次资源释放。详情收起只撤销预览需求，桌面仍在使用的音频或媒体继续工作。

性能工作先分辨瓶颈属于 CPU、GPU、编译、资源、IPC、窗口合成还是环境；没有 profile 不进行 Swift 到 C/C++ 的性能型迁移，也不以参考项目的语言或代码行数推断瓶颈。

默认优化顺序为：减少无效工作和同步 -> 修正资源生命周期与数据布局 -> 缓存/批处理 -> Metal pass/带宽/shader 优化 -> 经证据选择局部 Metal compute 或 C/C++ kernel。

- 项目自有固定 MSL 使用 `.metal` 构建期编译；Workshop 作者 shader 才运行期编译。
- 作者 shader 在 preparation/variant 阶段完成 normalization、digest cache、reflection 和 pipeline preflight，不在 draw/pass encode 热路径首次同步编译。
- 运行期编译有稳定 cache key、并发合并、取消、超时、内存预算、失败缓存和 compiler/OS/GPU 失效条件；缓存命中不得绕过 Program ABI、resource/state 和 lifecycle 校验。
- `MTLBinaryArchive` 等持久化只有在目标系统和冷启动测量证明收益后采用，损坏或升级时安全回落。[Metal shader libraries](https://developer.apple.com/documentation/metal/shader-libraries)、[MTLBinaryArchive](https://developer.apple.com/documentation/metal/mtlbinaryarchive)

性能测量只选能区分本次方案的指标。启动看冷热首帧与交接，滚动看主线程停顿和工作量随库规模的变化，持续播放看帧时分布与功耗，退出看资源和唤醒是否回落。首次建立基线时记录硬件、OS、显示器、构建、App 身份、fixture/corpus 和采集工具；不凭主观体验预写阈值。[Analyzing Metal performance](https://developer.apple.com/documentation/xcode/analyzing-the-performance-of-your-metal-app)

## 9. 第三方依赖的开发门与发布门

新增 native runtime/compiler 进入受控开发 target 前必须完成：

- 使用场景、替代方案和退出条件；
- 官方上游、固定 revision、获取方式、项目 patch、toolchain、架构、构建参数、产物哈希和可重复构建；
- license 与已知分发义务；
- 当前开发架构、最低系统和链接方式；
- 输入大小、timeout/OOM、取消或 interrupt、失败隔离；
- CI 无私有 Workshop corpus 时仍可运行的项目 fixture；
- 不在运行时下载或执行未固定的 compiler、VM、module 或脚本依赖。

进入发行构建前再完成：

- NOTICE/third-party notices 和全部分发义务；
- binary、dependency manifest、固定源码 revision、项目 patch 与构建产物哈希的一一对应；
- 完整 corresponding-source/source archive；若使用 submodule，必须验证归档包含实际源码而非只有 gitlink；
- arm64 原生架构、最低系统和动态库解析（不要求 x86_64）；
- Developer ID、hardened runtime、notarization、stapling 与 Gatekeeper；
- sandbox/entitlement、文件和网络权限最小化；
- crash、timeout、OOM、取消、更新、损坏缓存恢复和长稳；
- release package 中的版本、校验和可追溯清单。

依赖升级重新执行其保护风险相关的合同门，不能只因包管理器解析成功就合入。

这些规则适用于 glslang、SPIRV-Cross、QuickJS-NG 及以后确有必要的 compiler/VM 依赖；采用通用语言库不等于授权引入第二套 renderer，也不改变 MirageWallpaper 的 clean-room 边界。开发门只保护第一次受控执行所需的来源、预算和故障隔离，完整 source archive、发行架构核验、签名和公证不阻塞首个可运行画面。

## 10. 工具链与语言模式

- 仓库 Python 工具链固定为 Python 3.12.x；本地入口和 CI 显式选择解释器，不依赖裸 `python3` 默认值。
- 产品 target 的实际 Swift language mode 以 Xcode project 为准。Swift 6 迁移是独立工具链工作，不与 Scene 能力扩展混交。
- 新隔离 module/target 和并发风险高的 provider/resource/compiler worker 边界可优先启用 Swift 6 strict concurrency；不得用批量 `@unchecked Sendable`、`nonisolated(unsafe)` 或关闭检查制造通过。[Swift version compatibility](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/compatibility/)
- Xcode、deployment target 或 Metal API 大版本升级独立验证源码、运行、签名发布和性能基线。

## 11. 变更本文的门

只有语言、GPU backend、VM、compiler、service、跨语言/跨进程 owner、生命周期、安全边界或现役架构路线改变时修改本文。单个 capability 完成度、样本数字、一次性能结果和实验日志进入专项覆盖表、运行证据索引或对应批次记录。

修改本文时必须同时检查 `AGENTS.md`、[文档入口](../README.md)、[Scene 专题入口](../scene/README.md)、[兼容运行时架构](../scene/architecture/runtime-architecture.md)、[语义手册](../scene/capabilities/README.md)和链接门，避免产生第二份技术栈真相。
