# Scene 当前架构与源码地图

<!-- document-role: current-state -->

本文描述当前 Scene 的执行结构、数据所有权和修改边界。领域语义与支持范围归[能力入口](../capabilities/README.md)，当前缺口归[开放队列](../roadmap/scene-open-breakpoint-queue.md)。源码路径以 `MyWallpaperX/Core/SteamWorkshopScene/` 为根；路径是定位信息，不是必须维持的类名或目录模板。

当前产品与状态由 Swift/AppKit 管理，GPU 使用 Metal；SceneScript 通过 C ABI 执行 QuickJS-NG。作者 Shader 沿现有 normalization、随 App 的 glslang / SPIRV-Cross 工具、MSL 与设备准备链进入 Metal，不在 Swift 中另写语言解释器。

<a id="execution-chain"></a>
## 播放主链

```text
App 用户意图 / 属性 / 显示与系统输入
  → SceneDaemonClient → DaemonProcessTransport
  → 同二进制 --mwx-scene-daemon → SceneDaemonRuntime
  → SceneDesktopWallpaperHost.requestLaunch
  → RuntimeModelBuilder / ResourceView / prepareLaunch
  → prepared graph、Program、资源、Timeline、QuickJS
  → 候选 Session → Surface / View / Renderer → 首帧 GPU 完成
  → 父端 commit → 实际 presented → 父端 finalize → 旧 Session 退役

Session cadence
  → 时间与输入快照 → Timeline / VM / typed mutation
  → 各 Surface 的投影、模拟和冻结帧
  → 资源发布 → graph encode → 作者顺序合成 → 场景后处理
  → 每个 View 的唯一 CAMetalLayer 输出
```

产品意图、跨引擎选择和持久设置在 App；Scene daemon 持有播放窗口、VM、资源和 Metal。普通帧不经 IPC 传节点或 draw call。启动、属性准备与可选缓存细节归[启动合同](scene-launch-responsiveness-contract.md)，进程交接归[daemon 合同](scene-runtime-daemon-contract.md)。

源码入口：[应用分支](../../../MyWallpaperX/App/MyWallpaperXApplication.swift)、[client](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonClient.swift)、[endpoint](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonRuntime.swift)、[Host 准备](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Launch.swift)、[模型构造](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRuntimeModel.swift)、[候选激活](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Activation.swift)。

<a id="owners"></a>
## 唯一所有权

| 职责 | 当前 owner | 消费与退出 |
|---|---|---|
| 活动、候选和退役会话 | `SceneDesktopWallpaperHost` | 请求 newer-wins；失败保旧输出；finalize 后退旧 Session |
| 时间、VM、输入与共享模拟 | `SceneDesktopWallpaperSession` | 一次 cadence 消费一次；暂停不追补模拟债务 |
| 实例属性 | `LaunchContext.liveState`、原 BindingProgram | Program 持验证和索引，LiveState 持当前值/revision；发布 typed snapshot |
| 脚本 heap 与模块 | 同场景 QuickJS domain、各 property owner | Swift typed mutation 可拒绝；JS heap 不复制回滚；owner 退出撤事件/timer/job |
| 本屏模拟与冻结帧 | `Session.Surface` | 粒子/Puppet 实例保本屏输入；View 只消费已形成的 SimulationFrame |
| 动态文字、媒体封面 | Session 的唯一 Text Store / Media Store | 各屏共享同一次就绪快照；重建不关 producer；会话结束排空。封面串行队列只借用尚有效的待解码请求；较新输入替换后，未开始的旧请求立即放开压缩字节，在途仍由原排空屏障等待。 封面快照只持一份按用途限定的 provider 状态表和就绪／待处理代次；就绪纹理覆盖替换等待，mask 与保留原通道共用纹理。暂停或已提交帧仍可借旧快照直到自己的释放边界。 暂停中增屏加入已消费 cadence 的封面代次；尚未由任一屏提交的输入沿原待提交回执，已提交的输入沿 Store 待处理或终态代次。较新的 Inbox 输入等下一次实际 cadence，不阻塞旧帧合法的迟到封面，也不重跑脚本。 |
| 视频与声音 | Session 的 Video/Sound registry 及原 source | source/voice 状态独立；stop 与 AV borrower 最终释放分别判断 |
| 来源与资源 identity | `SceneResourceView`、typed lookup identity、各 producer | 路径解析、来源租约、purpose、publication 分开；不另造资源注册中心 |
| 资源总额 | `SceneResourceBudget.shared` | 只管字节租约；cache/pool 子额度和真实对象使用期仍归原 owner |
| 每屏资源发布 | Renderer 的 `SceneFrameTextureRegistry` | 当前帧同时使用同一 typed lookup 表做读取、选择摘要和快照；不可变纹理发布首次写入归类，快照无需整表转换，原持有、代次、提交/丢弃仍属本 Surface；安装时合并基础材质和 Graph 的系统纹理需求，每帧原样发布媒体／内置纹理的精确状态，只为当帧未供给的需求补 unavailable，不再次写入已有缺省状态 |
| 每屏图、history 与 GPU 完成 | Bridge 的 `SceneResolvedMaterialSubmissionCoordinator` | ledger、target、pin 和 terminal 回执使用原身份 |
| 最终输出 | `SceneMetalRenderer` / `SceneMetalView` | 作者顺序合成与唯一 drawable 输出 |

[Session](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession.swift)与[LaunchContext](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperLaunchContext.swift)持有实际运行引用。PreparedLaunch 是后台准备到 Session 的短期交接；同一 Context 被接管，不是第二执行器。 系统封面尚未就绪时，冷模型只分类一次原作者 effect owner。同一份「图层 ID、effect 索引」结果既投影初始不可见的 effect，也供启动准备将这些 effect 排除在脚本逐帧可见性候选之外；不加入活动 Context，不改变脚本资格或首次媒体事件。Context 只接管最终准备后的渲染描述、准入材质目录和运行状态；完整的 `SceneRuntimeInput` 只留在准备及明确需要完整模型的诊断链。普通 daemon 请求继续使用原启动状态与首帧通知，不请求完整模型；交给主线程的只有已准备状态、属性定义和来源证据。未消费的原始 shader 合同、图计划和首轮属性值在投递后由原准备队列释放，不再随首帧回执或活动 Session 延长持有期；呈现不等待这次释放。条件图层读取 liveState 的同一个不可变 BindingProgram；运行材质、增量加屏与原撤退屏障不变。用户选择纹理的活动结果只在 Session，View 保存绘制快照。手动换图、覆盖不足时重试和 Auto 原图升档只把设备、上传队列、解码额度与私有媒体目录交给异步准备，不借用完整 LaunchContext。退掉旧场景可先放开该作业不使用的已准备图；已进入解码的作业仍由原退休屏障等到实际结束，文件作用域、代次和发布身份不变。 初始多 Surface 的根预热完成值由同一准备批次持有，沿已准备的轨迹快照策略恢复到各屏独立模拟器。增量加屏仍沿当前已提交输入准备。 [粒子预热](../capabilities/particle-component-coverage.md#prewarm-work)

<a id="data-phases"></a>
## 数据分期与依赖

| 层 | 当前内容 | 代码落点 |
|---|---|---|
| 作者事实 | 原始顺序、缺席、资源引用、脚本、材质声明 | `Format/`、`SceneRuntimeModelBuilder`、资源解析 |
| 准备结果 | typed definitions、Program、graph、binding、需求、静态 uniform / sampler / compile identity | `Compilation/`、`Runtime/Frame/` 的值与能力声明 |
| 活动状态 | 属性 current、Timeline、VM、动态层、实例 RNG/pose、provider generation | `Systems/`、Session / Surface |
| 帧产物 | typed snapshot、相机/世界矩阵、冻结模拟结果、当前纹理与 GPU 参数 | `Runtime/Frame/`、`Rendering/` |
| GPU 使用期 | allocation、reservation、prepared pass、submitted ledger、history pin | `Resources/Textures/`、`Rendering/Targets/`、`Rendering/Graph/` |

普通帧不重读作者 JSON、编译、整图序列化/哈希或构造完整诊断。准备计算和运行载体分开；不能为清目录依赖把混合 namespace 全部公开，也不必把真实 Template/Variant 准备消费者伪装成纯值。

SceneScript 首次启动资格只收可见性和粒子目标，沿原作者绑定规则拒绝重复写入；不先准备一份待丢弃的材质或作者脚本资源计划。加载状态准备好后，最终候选仍用原完整投影决定脚本种子、材质消费者与实际资源需求。
完整候选在同一目录以 typed target 索引唯一脚本，重复目标全部不准入；计划按作者顺序取候选，直接用户属性按同一目标核对 key 和值类型。后续采纳材质证明沿原候选目录更新，不重算脚本准入。

Cursor 的现有 Vector、Scalar 与 String owner 在冷准入时合并生成借入绑定和缺失几何回执。只有当前 descriptor 与 VM 已安装的作者图层为同一份经验证的值时才借用已有 ID 索引；复制或替换图层仍从本次请求读取，即使 native catalog signature 一致。重复 typed target 仍全部拒绝，作者顺序、其他回调、失败域和逐帧状态不变。

BindingProgram 在构造/解码入口验证并建立索引；普通属性求值只处理当前输入。自然尺寸回填只改 descriptor 几何，不重算既有准备计划。动态 topology 与 frame schema 分别按实际 revision 更新，同 revision 不回填完整活动树。parent、update 顺序和 render 依赖是三种关系，不能互相替代。

Surface 按已提交拓扑 revision 复用有投影或无差异的结果，退休已有动态层后回到作者索引。普通帧不重复比较作者顺序。相机、视差和粒子读取该阶段的同一 typed 相机输入；预览不推进平滑器，暂停尺寸重绘沿原冻结输入，只重新几何取景。

帧 schema 按已提交的作者定义 revision 一次准备快照索引、目标集合、动态文字字段和 Swift/C 运行字段范围。静态定义先于拓扑追加；待提交层不刷新准备结果，已经取走的快照索引保留原代的定义。文字出生只取本次目标集合，不再重扫定义。

Direct model 的冷 MaterialPlan 从 descriptor 已准备材料链接固定首个 pass0，一次投影材质并合并原 Catalog 资产需求；原 DeviceResourcesTask 在 geometry 发布后的唯一 resource-planning 交接接收计划、最小 readiness 和 Script 动态 image 需求。两个 Task 的实现归 `Runtime/Session/ScenePreparedDeviceResourcesTask.swift`，无第二等待。模型Entry持可选asset/named缺省与typed用户slot0身份；用户ready优先、only absent回缺省，未选named/video不阻反射或呈现，从当前FrameTextureRegistry取当帧texture/UV/sampler/content，颜色和阴影复用冻结draw，退出 slot0 冷加载与纹理驻留。视频只索引实际 preparedVideo 消费者，复用原 decoder、初供资格和暂停重试。详细边界归[模型资产合同](../capabilities/advanced-object-coverage.md#model-albedo-frames)。

<a id="default-2d-general-zoom"></a>
### Default2D 的 general.zoom 输入合同

本节约定普通二维画布的 `general.zoom` 输入合同；产品支持和固定官方控制的观察范围由[运行证据](../capabilities/runtime-evidence-current.md#general-zoom)维护。官方普通2D控制在 General=3 的有效大尺度画面同时读到 `getCameraTransforms().zoom=1`，因此 General 基准与 CameraTransforms 相对倍率必须保留独立身份；不能因二者均影响 cover 而合并 target。保存的 editor eye/center 不因此成为普通画布的运行变换。不扩大到 native perspective、source/UV 算法或未获资格的混合相机语义。

`authored general.zoom → 原 GeneralDescriptor / Timeline IR → CameraDescriptor.generalZoom / 原 prepared definition、BindingProgram、ScalarProgram → .camera(.generalZoom) → typed snapshot → 原 CameraFrame factory`。`.camera(.zoom)` 保留 CameraTransforms / 原 path 的相对倍率、fallback1和原命令事务；General 不进入 `staticTransformFields`、C getter/setter 或持久 setter map。解析和来源选择只在冷准备做一次，不新增 zoom store、clock、缓存、来源仲裁表、C ABI 或样本派发。

| 输入 | 原 owner 与准备结果 |
|---|---|
| 静态数值与 wrapper fallback | GeneralDescriptor 保原作者数值；原 CameraInputProfile / launch definition merger 形成 generalZoom 的唯一 fallback，缺省保1 |
| Animation | 原 general Timeline 解析与 TargetCompiler 保作者 lanes/options/身份，交唯一 PlaybackRuntime / SceneClock；linked 与 Script 组合仍须原 owner 的真实消费，不能剥关系后静默改成静态或独立轨 |
| 直接 user property | 外部 general.zoom 归原 `.scene(field: "zoom")` 路径分类，再映射 typed General target；原 BindingProgram、liveState 和 prepared live consumer 负责热更，不暴露内部 generalZoom 为顶层 camera 字段 |
| return-only Scalar Script | 原 ScalarProgram / ValueOwner 读取真实 exports并发布 General target；不新增 side-effect 权限 |
| CameraTransforms setter | 只写原 eye/center/up/zoom；完整 getter record 改 eye/center 后回写不再夺取 General target。原 command/admission/回滚、当帧覆盖及 play 归还原 Timeline 的事务保持 |

已选择的 default2D camera path 保原 zoom 来源、缺省、显隐、命名和播放时钟；General 不作为新增 writer 加入该分支，也不能反过来使健康 path 被拒。有作者camera声明的输入（含原拒绝路径）继续原route；仅无该声明的普通default2D分支接General。原 CameraFrame factory 在普通2D将 General 基准乘既有相对倍率一次，再按原数学将 cover 世界范围除以该倍率；source/main 不另乘相机。此组合来自相对倍率/default1语义与既有数学，官方显式相对倍率2的组合公式及晚段尚未获资格，不能记为官方精确公式已证。General/path混合、native场景仍未支持。HDR条件只约束bloom消费者。

输入沿原 typed 数值与 target 局部失败合同处理；坏属性热更、Script 异常及拒绝的组合保合法 fallback/current 和健康 peer。General只映射独立generalZoom，不暴露内部字段为顶层camera输入；原ortho live consumer接纳General热更，CameraTransforms fallback1与path边界保持。来源已拒绝时不得拿1伪装作者 zoom 已消费，也不在普通帧补解析、补 VM 或重复验证。

当前 SourceFacts 每次 launch 重新解析，property inspection 只保进程内准备快照，没有独立解析磁盘 schema 可升级；launch definitions/index 继续按原 authoredDefinitionRevision 失效。持久编译缓存由构建生成的 SceneShaderCacheIdentity 语义指纹区分，Format 已属于其输入；本次解析变更必须随构建生成新指纹，不手改生成资源、不为未改的 shader wire 格式加版本。若实际改到持久 envelope，才在其原 owner 升级对应 schema；暖帧不扫描源码或重算指纹。

验收先沿真实 parser → 原 producers → typed generalZoom/zoom 各自 source → CameraFrame 验静态、缺省、原 single 曲线、合法属性/Script 与失败/回滚；必须覆盖同帧 General3与getter1，以及普通作者完整record只改eye/center的往返回写不锁住General轨。保旧 path 的显隐、命名、暂停与 setter/play/rollback 反例，以及 HDR 开启仍消费 General。真实 LaunchFrameSchema/FrameDriver 消费不能仅由手工 Fixture merge替代。再核宽窄viewport、非零origin、parallax与同帧cursor/particle，普通image/effect、local composition和fullscreen仍只消费原camera结果。Swift变更须Debug build与隔离首段/终段画面；接线或粗尺度控制不关闭黑纹问题。需要新camera owner、未定混合规则或第二输出时停止扩张。

<a id="dynamic-layers"></a>
动态层沿 `SceneScriptDynamicLayerRuntime`、原 C handle/journal、typed mutation 和原 compositor 接入。Layer 保存出生资源、尺寸、根关系和 seed；完整 upsert 更新当前值。资源在出生准备，值变化不伪造 topology revision。C authored/dynamic 共享总 layer slots，Swift owner 工作界限是另一种输入预算；具体常量以 [C 头](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneQuickJS.h)与[Runtime](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptDynamicLayerRuntime.swift)为准。槽位只在原事务/快照寿命结束后回收，旧 handle 不能提前复用；journal 按需增长，不给所有 owner 预分配最大 payload。 空脚本域不采样媒体/TEX 的脚本观测。普通图层复用 C 快照已写入的粒子缺省值，粒子层、实例或播放消费者仍接收原字段。 值修改不重验未改的图层顺序；原事务拥有无重复顺序及动态成员完整性，改成员或 VM 候选顺序才校验一次。退休从已不存在的 creator 层追踪其后代，仅此时移除实际相关定义与值。 帧的 owner 准入在无外部拒绝时直接复用原 bundle 顺序；无需粒子播放指令时不建立全 owner 分组。发生拒绝时仍沿旧 fixed point 扩张，粒子非空时预算仍包含同一 owner 的其他操作。已退休 ID 和文字出生回执只在同次准入的顺序或动态成员确有变化时收集；普通值写不重扫原成员和已准备文字。等量替换仍读取真实 ID 差异，净零创建供其他资源消费的出生记录继续保留；VM 顺序检查及回滚均保持原调用位置。 `enumerateLayers()` 与 `getChildren()` 按原活动图层顺序返回新数组；宿主直接定义常规自有元素，不执行作者在数组原型上的索引写入逻辑。句柄身份、未准备层或已销毁层的原边界、拓扑提交与数组返回后的普通脚本操作均不变。 大目录的 `getChildren()` 只在当次读取建立有界的顺序到物理槽位映射，即使没有子层也不逐排序位重复扫描；小目录及临时分配失败仍走原查找。不把该索引写回拓扑、快照或 owner。

Swift 动态层 owner 只借 LaunchContext 同一份不可变作者行缓冲，以可复用的 ID → 原行号定位和校验成员。行号不是绘制顺序；后继描述符／重排采用原值语义，销毁仍保留已预留作者 ID，防止当代动态层复用。C 目录、快照和回滚各自保原 owner。

媒体事件和普通更新的帧协调只汇合有顺序的 owner bundles。图层、Timeline、材质函数与视频指令仍在所属 owner 的事务内，经原准入、命令排序、提交或回滚；协调结果不另存这些跨 owner 数组。每种值程序的帧报告及 transform overlay 保持原路径。

Scene 冷准备仅在已准入的 Sound 层实际消费命名音量时读取当前作者键，匹配后才核对唯一滑块和同一准备值。同一准备调用只建一次被用到的键表和值表；无声音、普通数值音量或未匹配不建无关的表。原首个匹配绑定、属性与数值校验及活期播放器仍各归原 owner。

同一帧准备给 Surface 的最终动态值没有已准入的 Timeline 或 SceneScript 增量时，复用同一已准备索引解析出的 preliminary snapshot；诊断、变换成员和原快照不变，仍由评估事务分配最终代次。有增量仍按原优先级、类型与候选定义合同执行合并，粒子/QuickJS 读取原初步快照及已有生命周期不改。

<a id="script-model-data"></a>
### SceneScript 模型数据

脚本注册的单 shape 三角形网格可使用索引或连续顶点，支持位置与颜色，以及位置、法线、UV 和可选顶点颜色的交错流。准备期沿 VFS 和材质解析器读取实际注册资源，载入纯顶点色或单纹理材质。单纹理作者程序复用源码图、预处理与通用编译器，按着色器和组合复用程序。可供给模型投影视图矩阵、颜色与透明度。超出该接口的程序保留纹理基础绘制。多 shape、额外纹理与三角形命中仍未接入。

QuickJS 句柄关联 owner 和实际模型对象。图层保留模型引用。销毁提交后结束句柄的调用资格并归还 VM 侧流缓冲，仍在场的图层沿已提交几何继续绘制。出生随原图层事务发布，更新只导出有图层引用、在本次回调写过的流。鼠标事件和帧准入均按模型合并最新写入。输入验证和字节复制在 TypedArray 有效期内完成。多个图层共用一份提交数据，网格修改不占图层变更预算。材质准备失败、超额或无效数据局限于对应模型。在途 GPU 保留已提交输入，暂停帧使用冻结的几何。

原 Surface 按每次提交准备顶点缓冲和可选索引缓冲，所需流全部就绪才更新，暂缺容量时保留上次绘制数据。静态流复用，动态流从最多三个缓冲复用空闲位，GPU 完成或提交撤销后释放读引用。普通帧不为共享层重复准备。管线随有效附件样式准备，模型局部坐标复用作者几何与相机的轴向转换。图层编码交现有主合成器。同时保留原原生鼠标轮询和 cursor callback 事件路由，依据实际输入行为修正投影或失效。验收覆盖两个脚本和共享模型、创建/更新/销毁及失败反例、等价材质改名、同路径不同内容、完成帧中颜色与几何变化，以及原实包桌面交互与邻接样本。

<a id="authored-source-image-inputs"></a>
### 作者图像材质的输入和失败范围

`usershadervalues` 进入原属性 Program，以层、pass、材质和 uniform 定位。只有 Program 的实际接口消费输入；直接属性声明若没有可用项目 producer，在准备阶段使用可编码的 shader 默认，缺合法默认时局部拒绝。无光照的透明源材质复用同一 Program 与层颜色所有权，移除无关光照许可。辅助纹理依据资源与活动采样的通道合同准备，函数位置与资源拼写不改变采样 ABI。作者源材质一旦被实际准备，原解析图像持续作为该材质的输入。 冷准备仅在存在同模型的逐层材质实例或 named 参与者时拒绝共享，不复制匹配图层表；同模型匹配仍沿原路径正规化，属性和脚本生产者仍先完成原准入。已有局部失败和底图回退保持原合同，曝光、alpha、LOD 和切换事务仍归原 owner。 冷模型默认材质只在有模型链接时构建 pass 分组；无链接只能保留独立已核的普通深度状态，不借材质补出模型资格。模型别名仍用原空白、locale 小写与反斜线规则；无反斜线时不调用替换。用独立作者输入、改名、等价表达式和材质失败验证，再比较活动层、普通底图与终端结果。

<a id="script-screen-resize"></a>
### SceneScript 屏幕尺寸事件

`resizeScreen(Vec2)` 由已有 owner 求值在初始化后、普通 update 前分派。脚本状态由会话的 Surface 共享，事件采用其中的主屏 Surface，主屏缺席时采用显示 ID 最小的 Surface。此回调的 `engine.screenResolution` 使用事件的像素尺寸。光标仍按原输入 Surface 路由。首次有效尺寸建立基线。尺寸改变才产生事件，即使 owner 没有 update。事件对图层、模型和存储的写入沿现有事务，失败不推进尺寸提交。暂停重绘复用冻结帧。验收包括首次、光标换屏、同尺寸、宽窄往返、事件型 owner、失败后重试及实际频谱与时钟布局。

<a id="frame-order"></a>
## 一帧与可见时间

1. Session 固定单调时间、wall date、音频、媒体和输入，读取已提交 topology，并求得属性/Timeline 的前置值。
2. 在 VM 前同步 Puppet 成员。推进动画时每个片段采样一次，动画快照与可见姿态共用结果。隐藏片段仍提供快照，不参与姿态混合。各 Surface 推进骨骼 physics 并准备 pose、attachment/world；只有实际 Puppet owner 按屏保存本帧姿态。光标直接借用该屏的非空 world；无准备结果时才按同屏 attachment 解析并缓存回退。粒子按发射屏读取同一份附件快照，不生成第二张附件或世界矩阵表。本帧 [光标路由](../capabilities/runtime-input-property-coverage.md#cursor-puppet-surface)确定共享骨查询和 `input` 的来源。随后一次发布共享脚本快照。 [共享骨骼查询派发](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperLaunchContext%2BPuppetBones.swift)按 vector、scalar、string、cursor 的原次序遍历已快照的现役绑定；只向同层的不同 VM owner 各交一份，不生成合并 owner 列表。只在首个 VM 消费者命中时把同帧 pose 转成查询和渲染矩阵，供该层其他 VM 共用；无接收者不做转换，附件和本屏姿态照常准备。第一项失败仍中止后续派发，原先完成的接收者不倒带。
3. SceneScript 按原阶段执行回调，收集 owner effects、typed 值和骨骼等命令。模块 heap、副作用与 typed mutation 不是同一种事务。 [光标帧的副作用](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Script/SceneScriptCursorProgram.swift)按当前 owner 归集，不为每个绑定重扫整批命令。仍按绑定顺序交付；媒体、Puppet 等命令保留原序号，失败只丢该 owner。作者图层及模型合并、按回调先后读取的兼容结果、C 待提交拓扑身份继续走原边界，不跨帧持有归集表。
4. 形成准入后的最终 typed snapshot；各 Surface 先应用骨骼写入，再完成 skinning/attachment、当前 world/camera 和粒子模拟，冻结 SimulationFrame。没有 drawable 仍推进一次模拟。
5. 每个 Surface 独立准备资源、编码和提交。未提交候选取消自身资源，不撤销另一屏已提交工作。
6. 任一屏提交后，Session 消费唯一 pending provider 输入，文字与封面各请求一次；一个 attempt 的所有屏仍消费循环前固定的 publication。全未提交保留到重试或下一 cadence 覆盖。
7. 原 commit/finalize 接纳 typed mutation、动画/媒体命令、storage 与 topology；下一 cadence 不重放已消费的 VM 或事件。

同一个输入样本内，SceneScript 的全局光标和实际图层命中共用同一份相机投影，而不是在卡片命中时再解析一次相机和抖动。全局光标仍按原生远平面或正交平面求点；图层仍使用自己的透视回放准入、文字栅格位置和原平滑视差预览。全屏 owner 使用原全局点，缺 drawable 原结果仍空；保留跨屏离开、捕获外拖和失败的原输入身份，不跨样本、屏幕或帧留缓存。

粒子参与资格在当前 VM 准备阶段按已发布屏集合与脚本代次检查一次，取全部当前屏已准备粒子层的交集。同帧 instance 字段、直接显隐与父容器资源检查共用该交集，不跨帧保存；播放观察仍只发布全部屏根实例意图、版本一致的层。Surface 保实际粒子实例，粒子 Runtime 以同一个层索引服务资格、播放观察、命令和显隐；索引只在构造与实际退休后跟随有序模拟数组重建，不改绘制顺序或跨屏共享状态。

SceneScript 图层已发布的 effect 显隐按作者索引保留。Swift 仅在本次确实投影时借同步临时字节，C 仍先校验全部值；省略或等值的部分继续由已提交图层持有，不为该层建回滚字节。不同值才复制到待提交；重复写的最后一次、失败撤销与同帧读取顺序不变，不跨帧加入缓存。

SceneScript 世界矩阵仅在原有快照需要更新时，按原列序转换为固定 16 个 Double，并借用同一次同步 C 调用的临时缓冲；C 校验后拷入原 staged snapshot。缺失、非有限、提交与撤销条件不变。Puppet 骨骼配置仍取得可持有的矩阵值，不借用临时缓冲。

SceneScript 粒子命令预检只为实际发出粒子命令的 owner 汇总预算，不再复制其它 owner 的整份回调集合；同一 owner 的其它回调仍计入原总预算。最多暂存 64 条粒子命令，超预算时保留原拒绝 owner 次序。有效命令仍按原 callback epoch 与序号推进，观察代次、退役与固定点重验不变。

作者显式 emit 读取同一回调前缀的原点、缩放和角度。经验证的作者槽位只作同步 C 读取提示，实际 ID 或槽状态不符仍按原目录查找，所有局部值经一个固定数值回执交给 Swift，不再为每个祖先分配三份临时数组。Alpha、变换继承、预算、排序和事务提交仍由原 owner 决定；无显式发射不进入这条路径。

SceneScript 非图层命令预检只对同次有序 owner bundles 汇总一次 Puppet、TEX 与媒体预算，并记录实际发出的命令类别。跳过未出现的类别，不复制各类别的 owner 数组；原 Puppet 动画、骨骼、Timeline、TEX、媒体的拒绝顺序、各类别内 owner 顺序、预算和视频优先于音频的局部校验不变。Puppet 注册正负可抵消，不能用总数判断是否需校验。该分类是每次固定点调用的临时值，不改变原暂停入口、接受后的提交及回滚。 帧内 Timeline 只在本次固定点回合为已准入 owner 排序并预览一次。粒子发射检查只有该回合没有新外部拒绝时才能读取同一预览，最终提交则使用最后成功回合的同一指令序列；动态层、粒子或存储新增拒绝仍触发原完整重验。预览仍不改变播放位置或观察水位，提交仍由原 Timeline owner 处理。

String 程序的逐帧回执只回滚仍拥有 binding 的拒绝 owner；无拒绝时无需扫描或重建 String 的媒体代次、属性回执。已接纳 owner 和输入观察水位不回退；完整恢复仍清理早已退役的动态 owner 回执，计时器及原生句柄寿命不变。

前置与最终 snapshot 有不同消费者，不能合成一个阶段来省调用。camera、visibility、particle、texture command 的当帧/next-frame 边界由各自实际语义决定，不能统一改为立即或下一帧。

`SceneDesktopWallpaperSession` 只在 Debug 汇总日志用的图层修改数和诊断明细。Release 仍合并光标与脚本执行失败的目标，并排除请求显示但资源尚未准备好的图层，避免它们的修改进入当前帧。

General基准与CameraTransforms相对倍率共用此值求解顺序但保独立target；最终准入后的generalZoom与zoom只由原CameraFrame factory组合一次并转成本Surface的camera/cover，world、cursor、particle及source/回绘消费同阶段结果。普通帧不读取general，setCameraTransforms的当帧命令和失败回滚仍归原事务，不能通过重跑Timeline或另乘source/main矩阵补相位。

[可见性遍历](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Geometry/SceneLayerVisibility.swift)在启动与各屏帧准备中共享同一个父链算法，只在本次调用复用父级结果。无父级图层走直接判定，父级已决策时直接落最终可见性；仅未决父链标记待定以阻断环。启动使用作者及脚本所有权种子，帧内使用本屏冻结的 typed snapshot 与索引；隐藏父级和环继续阻断，不把结果跨屏、跨帧缓存。此优化不改变资源准入、提交门或实际呈现时间的验收。光标、相机与粒子查单层时沿同一帧输入逐父级检查，以倍增锚点识别小环、索引键数界截断长环，不为正常查询分配身份集合；索引键和行身份不一致仍走原逐身份判决。启动的脚本种子、实际发布优先及 alpha 所有权拒绝共用同一判定。

暂停重绘只消费冻结帧。已提交的作者泛光用户值可按冻结的较高优先级投影到终端，在原 Surface 重新输出，容量预约与合成共用同一配置。暂失输出资格的可见旧面保待重绘状态，恢复输出后仍按暂停处理。媒体只在 generation、terminal publication 和完整同帧 cohort 匹配时刷新；不采新 Inbox 或重跑 VM。候选首呈现有独立 cohort，稳态不等待所有屏幕。原暂停重试窗口、异步失败恢复与 stale completion 都归 [FrameDriver](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+FrameDriver.swift)、[pre-script骨骼](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfacePuppetBones.swift)、[SurfaceSimulation](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfaceSimulation.swift)、[SurfaceSubmission](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfaceSubmission.swift)。

稳态 tick 到期若各屏均等待材质 GPU 提交，FrameDriver 延后模拟，每个名义间隔复查准入。原 Coordinator 释放历史后，首个恢复准入的当前屏唤醒一次性计时器，延后帧按实际起帧时刻排下一帧。任一屏可用即照常前进，媒体、drawable 和编码失败沿原路径。暂停、换屏、退役凭原计时器与 Surface 身份取消。以原包实呈间隔、CPU 每秒成本及独立样本核验。

<a id="rendering"></a>
## 材质、图与输出

`GraphAdmission → Template / Variant → PreparedAssembly → ExecutionCapabilityCatalog → bindFrame → PassEncoder / GraphExecutor` 是材质主链。Compilation 构造能力；`Runtime/Frame/SceneResolvedMaterialExecutionCapabilityCatalog`持运行声明、私有 identity/map 和 claim。Bridge 只取得实际资源 demands，不持整份 compiler catalog。

PreparedAssembly 唯一持静态 uniform 计划、layout 与 shader/render-state identity；帧只附当前资源、值和设备/附件事实。HostUniformSchema 做准备分类，UniformEncoder 编码已分类输入。 作者指针 uniform 沿同一帧的屏幕输入发布；内置图层采样/合成不消费局部指针，不另求逆，原 Metal 布局的该槽保留为零。图 TextureIdentity 自带 layer-source 与 input-role 值语义，准备和实际 target/transition 共用。

普通底图 Store 在安装时确认其同层直接发布资格；未改变的已安装资源随帧读取同一份值。帧只处理实际覆盖的动态图像、文字、视频及 source material；原子发布仍须与本批纹理和图层匹配，不把未完整视频发布伪装成 typed ready。被拒绝的替换不得借原候选复活；原 snapshot、Geometry/Sprite 路由和 GPU 生命周期不改。

同一次 Graph prepare 固定本帧 named 预留输入及其底层快照。首个实际执行的 stage 沿原作者顺序完整验证并叠入 named 资源；后续执行 stage 只借这份纹理视图。空、跳过和首次无效输入保留原路径，独立准备／另屏不共享此视图。每个 material 节点仍在该值上分别叠自己的 graph/current/history 资源；命令、接受失败的型别和 GPU pin 不改。

终端 Compositor 从原 DrawRequest 取得尚未被 Program 消费的依赖，不另传同一依赖的单数投影。正常绘制与延后复用共用最终合成；延后复用沿原 ticket 记账已消费的输入，即使当前 request 的依赖向量为空。

原 `SceneMainPassEncoder` 保首次附件操作（clear 或 load）。首个 encoder 成功创建后，读取前景前先关闭实际写入的 encoder，封口也只关闭当前 encoder。两处都复用已存储的同一附件，不创建空 load/store pass。首次附件操作失败仍交原失败链；保深度 store、组背景、已填历史颜色与后续真实 draw。验证主合成 pass 数和实际颜色等价，再用同条件呈现与 GPU 帧时判断收益。

MTLLibrary/PSO 在 graph/source 准备入口 warmup；PassEncoder 是其正/负缓存 owner。帧只查询，缺准备结果作 effect-local typed failure；reset 撤旧 command 代次而保不可变 PSO。可选 archive 发布不阻挡 ready。执行期仍检查当前 extent、publication、generation、target/hazard 与 GPU 使用期，不重新做静态资格证明。

Coordinator 在原锁内提交 state/history/pin，GPU terminal 才提升完成版本。Surface 实际采用 destroyed 成员时清其 committed 与 pending final tails；在途 pin 沿原 terminal 释放，晚 completion 不能复活 dead tail。跨层 named 是独立 reservation/copy/publication，不连带清健康 consumer 自有 history。隐藏活 provider 仍可因真实 demand 执行。

<a id="effective-quality-policy"></a>
### 默认能力与质量策略

默认播放以完整作者能力为基准；水滴所需的官方后处理超高发光属于当前兼容目标，不等待档位UI。作者General HDR/Bloom开关、各自strength与材质声明继续控制实际贡献，默认不能覆盖关闭或零贡献。材质语义及验收归[HDR发光合同](../capabilities/advanced-object-coverage.md#model-hdr-emissive-gain)，未验证效果仍由开放队列维护，不把目标写成已获官方画面资格。

需冷准备的档由原 Scene 候选读取。直接 AppKit 编辑按冷档差分、显式重试按保存请求进入 [同源重载](../../../MyWallpaperX/App/Playback/WallpaperManager+PlaybackSettings.swift)，两种入口登记同一类候选，复用已提交库票据的作品和播放快照。同源重载准备期间的下一次直接编辑按原候选票据撤销过时请求。普通选片的 load 已送出且尚未登记端点时，直接冷档编辑沿同一票据、来源租约和原截止时刻重准备。替换时留同一加载标记，按新 request 身份接受端点和实呈。新会话实际接管后开始新作者时钟，继承最新暂停意图。便携导入将冷档留给下一次准备或显式重试，原活动会话只消费已有的热更字段。 [入口与画面验收](../../development/wallpaper-quality-work-card.md#quality-reapply-current-scene)

候选冻结的冷准备请求随原 `candidatePrepared` 回执交给 [原切换执行](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonClient+SwitchEndpoint.swift)，只有对应请求完成实呈与接管后才供设置比较。两个超高后处理共用一个准备值。若活动回执与已保存冷档有差分，「重新应用」显示待应用，可用于恢复尝试。帧率与同域显示 HDR 热更沿原回路。已准备普通泛光的原位资格经同一回执发布，要求清屏 SDR、无已准入的泛光标量 owner，并且每个初始 Surface 已有管线且因其他用途保持 drawable 可读。根域完成解析后由普通终端消费现有主色。准备匹配仍校验请求的 AA 档。回执接受启用准备后的禁用。<a id="scene-no-authored-bloom-quality"></a> 普通两档确认结构上无作者泛光时，同一类型化准备回执允许双向原位采用。用冷准备前的 [General、属性、脚本、时间轴](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRuntimeModel.swift) 排除潜在普通泛光。HDR 工作域按准备值单独匹配。未按画质删减的来源可区别冷禁用与结构缺席。场景只保存意图，保留完成帧；设置组合资格与实际工作域、终端映射回执。该资格不跨到超高或放宽其它冷字段。Session 的完整画质入口先采用所有原位字段，再遍历 Surface 处理失效及资源，最后唤醒一次暂停驱动。反射新快照完成回调保留必要补呈，显示余量变化继续沿独立屏幕事件。提示对应准备的请求，实际每帧及每屏的回退仍由消费者决定。 [接管验收](../../development/wallpaper-quality-work-card.md#scene-cold-quality-receipt)

后处理的「超高」和「超高（显示 HDR）」共用作者工作域、资源与终端映射执行器。App 保存选择，Scene daemon 将同一意愿交给活动、候选及以后安装的 Surface；Metal View 只消费显示意愿和当前屏有效 headroom。普通超高始终使用 SDR 范围，显示 HDR 按屏申请 EDR。普通泛光由 [Surface 提交](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession%2BSurfaceSubmission.swift)以当帧档位投影并沿冻结帧重绘。实际呈现的禁用帧完成后，[泛光 owner](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneBloomPostProcess.swift)释放私有中间纹理；快速复开撤退役许可，以同一对纹理继续编码。切换这两档不重建 Program、附件、作者时钟或 raw history。已暂停的活动 Surface 用原冻结帧刷新，候选继续按原接管状态。当前余量若在开启后变化，原屏幕参数通知进入同一 Surface 的暂停输出失效。这条类型化路径接管后退出独立 HDR 偏好通知及跨进程强制同步。终端实际回执随当前呈现候选携带，保存已完成 raw 的颜色链只保合成前事实。复用 raw 导出时按本次 Bloom 与显示映射确认，回拷原色时舍弃未到 drawable 的泛光结果。实际工作域、泛光类别与显示能力限制共用现有逐屏完成回执和去重。 [单内屏暂停热切验收](../../development/wallpaper-quality-work-card.md#scene-paused-display-hdr-live)

<a id="scene-hdr-bloom-reconstruction"></a>
超高工作域的 [HDR Bloom](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneBloomPostProcess.swift) 在 Apple 支持的单采样 RGBA16Float 路径冷选颜色附件输入。先下采样，再逆序在当前细级附件重建。附件 PSO 失败用分离纹理。变级按首级尺寸复用前段。有效 HDR 的作者纯黑跳过预约与泛光编码，独立显示映射仍执行一次，暖链供恢复。附件路径的有限散射归零只预约和编码首级及合成，沿原逻辑级数倍率。回到正值补齐尾级，回零释放尾级暖引用。追加失败保完整旧链。换尺释放缓存，在途由提交持有。编码失败保主色。显示热切复用。作者启用 Bloom 且迭代 0–<2 时无空间泛光，SDR 显示由同帧配置控制[现有终端](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneDisplayMappingPostProcess.swift)对完成主色按线性输入做一次 sRGB 显示。纹理与颜色附件共享参数，保 alpha 与原 raw。清屏 HDR 已完成的 drawable 可沿同一附件映射。有 Bloom 时复用最后加回；反射快照先读未映射主色。提前预约的独立作者源只用可省独占副本的容量，仍需保护晚到颜色资源的阴影路径沿原纹理输入。实际申请 EDR 时保常规转换。 [低迭代验收](../../development/wallpaper-quality-work-card.md#scene-hdr-low-iterations-result) · [真实尺寸与验收](../../development/wallpaper-quality-work-card.md#scene-hdr-bloom-attachment)

<a id="scene-standard-bloom"></a> 普通 Bloom 提亮、纵向、横向、加法合成，复用 1/4、1/8 纹理。物理源宽整除 8 时横向以两相位 7 次线性采样保原核、步距与 clamp。余宽及纵向用原 13。中间规格变时释暖链，在途由提交持有。配额恢复后按当前规格恢复。归一 BGRA8 的纯黑着色或达到 1 的阈值在亮部乘法保持有限时省预约及四步。归一目标的静态零贡献配置共享此判定并跳过冷 PSO 准备。已准备的贡献参数定义继续支持热改，终图回执按实际编码。已有多样本目标仍可消费原可读主色。 [卷积实测](../../development/wallpaper-quality-work-card.md#scene-bloom-horizontal-pairing-check) · [零贡献实测](../../development/wallpaper-quality-work-card.md#scene-bloom-normalized-ceiling-result)

兼容降低 HDR 工作域时，带 `clear=false` 的作者场景继续通过原 `sceneColor` 保存跨帧 raw。用当前 SDR 附件描述建立资源，终端把完成 raw 复制到当前 drawable，普通 Bloom 在显示副本上执行。暂停重导出及 GPU 完成保持原身份规则。普通作者 SDR 的 `clear=false` 仍沿其原合成路径。

<a id="scene-shadow-quality-policy"></a> 质量请求在 [Scene 冷准备](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Launch.swift)决定是否准备投影材质与管线。会话将当前档的实际规格随每次帧提交交给原模型影图。有模型但没有启用投影的潜在定向、聚光或模型点光时，模型资源沿禁用的阴影路径准备，避开阴影管线和逐帧阴影列表。初始隐藏的作者灯仍是潜在生产者。全部作者灯继续供直接受光、体积及几何消费者读取。已确认无原生影图资格沿同一个准备回执。描述符从来没有原生静态模型时，在现有空资源返回处给出该事实，图像、实色及合成动态层不会引入模型。模型存在时，只有准备成功且没有潜在投影光才给出同样回执。缺件、模型或管线准备失败仍是未知，隐藏的作者模型和灯仍参与资格。设置回显与冷准备比较共享回执，任意阴影档保该帧与原定时。相比新增否定扫描或把全部空准备视为无投影，本分支只复用已遍历的模型层和既有回执，直接光和点／聚光体积消费者继续使用作者输入。验收用无灯原作 3828798871 和有四盏投影标志、实际体积锥的无模型原作 3768903841，核原窗口、请求、冻结画面与可比切档时延。定向影图原作 3589454154 保实际写图与恢复。定向阴影的低／中／高／超高实际封顶分别为 512／1024／2048／4096。低档点光和聚光用 512 单面，其余档用 1024 单面。沿原 PCF、受光域拟合、影图租约和预算回退。三类影图已备齐、清屏且没有潜在历史读色时，四个启用档可在原会话互换。原材质目录的潜在环境采样、实际反射准备、具名上一输出与局部颜色历史都会要求完整候选。原位禁用和恢复要求模型底色维持同一物理绑定。高质量和自动直接满足。高性能下，[模型材质计划](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/ScenePreparedStaticModelResources.swift)区分仅因投影 alpha 保留的底色，[纹理目录](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneMaterialAssetTextureCatalog.swift)按同源的直色底色表示合并。仍有精确底色消费者的源保原级。其余只在已解析静态 TEX 上复用同一 mip 选择器，无备用上传或逐帧检查。可能改变基级时跨禁用走完整候选。会话和候选比较复用同一无资格／仅启用／全档准备回执。原位切档沿实际绑定报告原准备的纹理分类和规格。首启禁用跳过影图 PSO，首次开启走原准备。下调时原 Surface 按现有投影布局给目标池平方图及点光 atlas 的实际宽度上限。池按资源角色和宽度退役，禁用的两个上限为零，GPU 在途租约继续到终态。把尺寸推导放在 Surface，缓存无需依赖投影算法，池的独立原生门直接验证真实回收。暂停编辑复用同屏 Metal 队列的单个异步顺序屏障，排空先前投影工作后用当前档重绘原冻结模拟帧。重新应用、属性重载和 daemon 恢复会采用新意图。阴影实际值及该次提交采用的档位沿原 Surface 完成观察与 MSAA 合并发送。以当前帧真实受光绑定为依据，每屏保留已使用规格、确定的限制和未获准的影图。 相机族和零透明接收者的原生帧门与生产相同，从本次档位显式提供影图上限。相机深度反例保留缺省无影图。重呈保留色时从同一完成主色取得画质回执，按该次呈现完成发布。 [阴影密度合同](../capabilities/advanced-object-coverage.md#model-directional-shadow-density)

<a id="scene-model-inline-light-slots"></a>
**模型灯槽的定向筛查。** 将阴影绑定前移到影图发布需把颜色接收上下文引入生产端，保留当前实际接收端的灯序与提交校验。另比较四组临时数组与直接四槽值，预先要求两部独立原作的原编码段收益均超过同档波动。保持 Metal 布局、直接光和影图的实际绑定、零槽默认值与 HDR 亮度。

M4 的 3024×1964 签名窗口用同相位中档量 A/A/B/B/A。土星 3589454154 在首个核准提交保 25 次定向影图接收，独立 3455121165 保聚光和点光各 20 次，全部交错捕获的 alpha 一致。土星逐层编码中位基线为 2.658／2.633／2.553 ms，候选 2.605／2.536 ms。太阳系基线为 3.113／3.090／3.183 ms，候选 2.994／3.085 ms。土星后置基线进入候选区间，P95 及呈现尾部也波动。原四组参数生产保留，四槽候选退出。测量与像素证据归 `.artifacts/wallpaper-quality-model-light-slots-20261204`。

原生模型门从产品取作者灯强度 getter。HDR 压力用例按工作域内实际亮度增益归一检查方向与局部灯的既有中心像素，同时约束正值及 FP16 上限。原完整工作域与终端映射继续分别验证。

<a id="scene-volume-lighting-policy"></a>
体积照明随 Scene 重载准备，活动会话保本代资源。冷禁用省点光、遮挡深度和聚光锥准备，活动禁用停主域／组域体积绘制。高档保旧 `enabled`，与超高分别使用函数常量特化的四点及六点。原点光槽仅为实际使用的深度布局准备两阶，先尝试启动档。六点失败沿同槽使用四点。各 Surface 实备两阶且满足原反射及聚光历史条件时，原 Session 的档位直接随帧交给编码器选一条已准备 PSO。换阶在暂停时申请完成帧。聚光有可绘计划才从默认 Metal 库准备 PSO，保作者几何与可见排序截点。点光打包跳过零辐射，再按实际相机射线与目标像素尺寸求保守光球投影并集，空范围退出遮挡重放，有界时收紧一次原尺寸积分的 scissor。透视眼内与跨近面走全屏。透视实体 D32 复用同一保守区域。无遮挡正交使用有效画布 VP 的平行射线和轴向投影，省独立深度与重放。二次幂桶面积至多为根的一半时，以整数平移保持原像素间距，积分用同一偏移读取。各规格保同池预算和提交 pin，空闲可复用或逐出。主相机深度、表面光、作者阴影、父组程式与具名输出各走原链。点光实际需要积分时结束原生根段。透视重放沿原深度准备，正交直接解析。均在原主色以 1× 加光。已解析的 utility 尾段复用原主色。可选容量拒绝时保已画根色。 [点光合同](../capabilities/advanced-object-coverage.md#point-light-volume) · [聚光合同](../capabilities/advanced-object-coverage.md#spot-light-frame) 原位资格沿同一准备回执发布。清屏点体积按实备管线选择同阶关开或原位换阶，包含正交画布与已准备相机深度重放的透视实体。已准备反射消费者沿冷接管。无点体积消费者的已准备聚光锥可按当前抗锯齿请求原位切档，仍要求无根色历史。混合点锥同时保单采样请求及聚光历史边界。首启禁用的首次开启、六点回退或缺少目标积分阶沿原准备规则。新增 Surface 复用本代准备。Session 和 App 用同一回执比较请求与准备，当前档在本帧交付。纯聚光切换两启用档时复用原输出，关开才使冻结帧失效。帧入口沿原灯快照投影可选体积，关闭时同一个空聚光 runtime 用于排序、MSAA 判定和绘制。活动关档由 Surface 退役专用点光 D32 条目，原池只保已提交帧持有的租约。有在途租约时复用同一画质队列屏障，连续关开或同次降阴影按当前请求收敛。原池继续为重开时实际覆盖范围分配，正交与聚光没有这份目标。 [原位换阶实测](../../development/wallpaper-quality-work-card.md#scene-point-volume-live-order-result) · [深度池退役](../../development/wallpaper-quality-settings-plan.md#scene-point-volume-depth-retirement)

聚光锥的数值计划在启动准备队列按最终已构造的脚本 target 和原始作者证据准入一次；无脚本聚光锥不构造 target 并集，首启禁用仍不准备。活动 Session 仅接计划，不延长原始脚本证据的寿命。首屏和增量加屏借用同代计划，设备 PSO 仍仅在确有可绘计划时准备；原帧的可见性、动态属性、质量切换及退役屏障不变。

在准备时用作者 typed 点光体积资格和聚光体积声明确认结构上无生产者。隐层和可变灯光沿原生产者处理。合法的现役脚本资源叶或文本不会发布体积灯；若增加该类创建入口，需同步体积资格。无生产者时所有体积档沿现有准备回执原位更新会话意图，暂停保持已有呈现。设置在同一已完成请求上显示禁用或无体积，保留原实际帧收据。已有可能生产体积的场景继续按真实参数、附件和工作域选原位或冷准备。 [原作实测](../../development/wallpaper-quality-work-card.md#scene-no-volume-producer-result)

完成帧的体积回执由实际编码端登记。点光同时有可覆盖非零指数灯时报告实用四点／六点管线，仅有指数零时报告解析积分。保留专用遮挡 PSO 的原准备意图。准备失败时只记录本帧实际编码的合格写深实体，无需收集重放部件。活跃光域已满足实体或无遮挡画布合同，管线、所需遮挡或终端未成显示不可用。未录到实际需求的完成帧显示未绘制。聚光登记已编码的作者锥，组内的锥能否进入最终主色沿原合成，像素另取证。每屏与抗锯齿和阴影共用完成观察、活动请求、持久主色及去重事件。

<a id="scene-reflection-quality-policy"></a>
冷准备按反射档采用对应模型与图像管线。本次已准备反射且[描述符](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRenderDescriptor.swift)不要求跨帧保留主色时，准备回执允许同会话切档。清屏 HDR 保持原可读浮点目标，从同帧未映射主色生产快照后执行原终端映射。原 Session 在帧边界下发反射意图，关档退休仅供反射的快照和未完成发布，保在途 GPU 租约。重开采用新完成历史，暂停时在快照成功后重绘同一冻结帧。有潜在受体时，冷关首次打开与持久主色沿原候选。<a id="scene-reflection-no-receiver"></a> 冷准备从图像／Puppet profile 的作者意图、模型 MaterialPlan 和 source／effect Program 的可达环境槽确认有无受体。未完成的 Program 变体和替代环境候选保原切档，不改变现有采样选择。源材质存在潜在环境读取时，同一事实也参与阴影原位资格。确认缺席后两档沿同一准备回执保存，不重新提交冻结帧。所有 Surface 沿同一准备结果给 [Renderer 的帧内需求缓存](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalRenderer%2BSceneDrawing.swift)预填空值，省图像与 Program 的需求遍历。独立的源色租约、HDR 工作域、抗锯齿和终端容量仍由各实际消费者决定。新增动态图层的反射入口须加入同一准备事实。该资格由原请求和已完成 Surface 提供回显，实际开关出画仍取各绘制结果。图像 [光照 profile](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneBaseMaterialLightingProfile.swift) 供直绘与捕获，共用作者 alpha 和直接光。合格 `genericimage2` 在原图像捕获片元按实际画布位置、切线和已完成环境规格取样。HDR 和透视不改变材质选型，其他图像族保留世界投影与距离。[图像选型](../../development/wallpaper-quality-settings-plan.md#scene-genericimage2-screen-reflection)。点／聚光按冷 source Template 的 `LIGHTS_POINT`／`LIGHTS_SPOT` 实槽数与同一灯快照供货，方向光／管灯保未点亮分支。显式／缺省 `_rt_MipMappedFrameBuffer` 共用完成色和实绑 mip 级数。透明源由已证 RGBA 槽 0 定尺寸并乘图层色；直绘槽 0 以显式、注册或来源证明的角色优先，stock 编辑器 albedo label 只在其余未解析时准入直色。活动变体保真实放置和 varying，末端 XYW 逆映射。根段可采用模型当前混合方式的原生 2×／4× 反射管线，缺所需样本变体时在开根前保 1×。合格 Puppet 的 [原网格编码](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Frame/SceneMetalRenderer%2BImageLayerEncoding.swift) 由同一完成色供货，普通多样本段结束后在原 1× indexed draw 实绑。带作者效果的资格从实际图源准备请求取得，沿本帧蒙皮与逻辑 UV 在[原图集捕获](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneGraphResourcePassEncoder.swift)内贡献 RGB。保底色捕获、alpha、作者效果顺序及原终端网格。合格 `LIGHTING=1` 图集用原 [LightingV1 片元](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneLitImageLayer.metal) 的 RGB 覆盖变体，以原蒙皮保留的 XYZ 和图集 UV 导数求受光。原顶点缓冲步长、绘制索引、图集和 encoder 保持。图集有直接光时与原仅反射绘制互斥，无已完成环境仍用直接光，只有真实环境输入才提出快照需求。若缺网格而回到普通平面，帧预检保留平面照明和材质图的 R/G/A，剔除分配给网格反射的环境和 B 位。实际替换源或 pose 不可用时沿基础捕获。 [网格选型及验收](../../development/wallpaper-quality-settings-plan.md#scene-puppet-effect-atlas-reflection) 环境 unavailable 时，合格源材质沿同 target 与光照快照选预热直照，其余保基础材质。实况与关档同规格 R8 黑就绪均用主变体。终端和深度优先，预约不足仍回报反射不可用。同帧前缀、作者贴图、轴向 Reflection 特效和持久 raw 仍由各自原 owner 生产。原反射帧跟踪预约及已编码的环境实绑。持久色重呈沿原绘制的反射状态。逐屏完成回执与旧请求处理遵循[质量合同](../../architecture/wallpaper-quality-execution-contract.md#quality-feedback)。 [反射合同](../capabilities/advanced-object-coverage.md#static-model-screen-reflection)

可选环境沿原提交使用快照双缓冲。生产帧收尾一次写 L0 及 mip，完成后只读。写入忙时后继帧仍读上一完成成员，同队列已入队的受跟踪旧读可排队退场。单级直绑。快照、环境派生和黑源共享短链，池按实配计费。非依赖环境的基础材料先输出，再取得快照租约，后编码有环境依赖者。两组共用原输入与一次发布。必需的累积 raw 保单级，按需独立派生。黑源沿原 pin 与预算供多个提交只读，退出可选快照、复制及 mip 生成。 [短链规则](../../development/wallpaper-quality-settings-plan.md#scene-reflection-environment-mips) · [预算证据](../../development/wallpaper-quality-work-card.md#scene-reflection-snapshot-mips)

<a id="scene-frame-rate-policy"></a>
App 以 10–120 整数保存动画帧率，Scene 启动和热更新沿原数值 IPC。现有目标屏拓扑同时记录当前显示模式的小数刷新率。单屏和同频屏按当前模式限制，不同频或未知模式采用共同保守上限，最多 60。仅刷新率变化时重排原 timer，保候选身份和原 Surface。设置显示已确认会话的生效值，尚未接管时显示当前配置能预测的上限。 [活动及候选会话](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession.swift) 各接收同一请求，活动会话重排原 timer，不更换作者时钟。过载找下一未来槽，暂停首帧保原有界准入。粒子沿 1／60 秒固定步进。Session 热升时保留在途较慢的有效周期，已采帧从当前周期与待消费周期中取最长，再沿原粒子上限加一步。借 SceneClock 采样单次消费，GPU 准入等待和暂停重绘沿原时钟边界，恢复首帧回到既有零增量。若纹理等准入仍未消费恢复后的首个模拟帧，再次暂停保持原冻结 Scene 时间，不把等待间隔计入播放；首帧已消费则仍按原时钟推进。 显式 Debug 产品窗在结束时用原 `presentedTime` 间隔生成按模式周期计数，逐屏保尾延迟和无法归桶的区间。普通帧与 Release 沿原链。 [取证合同](../../development/wallpaper-quality-settings-plan.md#scene-fixed-refresh-proof) · [同屏热切实测](../../development/wallpaper-quality-settings-plan.md#scene-live-refresh-proof)

解码租约预算在 Scene host 初始化时定一次，并与帧率分开。已有旧小预算的设备保留兼容值，便携导入不携带它，改帧率不扫描或缩减缓存。 [资源准入](scene-resource-admission.md#budget) · [实测与保留决定](../../development/wallpaper-quality-work-card.md#scene-decode-budget)

<a id="scene-texture-quality-policy"></a>
高质量保原规格，高性能冷选作者尾级。高性能的门内 format-0、原生 BC 普通根色及经过普通绘制祖先的独立叶图复用 Auto 投影和热升。根图原级尺寸取已准备的 TEX 索引或容器，叶图以实际世界投影判断。脚本恢复原级依实际参与层及父链。已准入正交普通根图的自身旋转沿与冷准备相同的投影资格，保持在手 Auto 纹理。动态祖先的影响仍交原升档，发布及资源归还沿原链。原 Descriptor 定各档普通根图和独立叶图资格。无深度透明单槽普通色的省略与显式默认 alpha 共用选级，原合成继续拥有 alpha 写入。单槽用户替换的作者候补可在高性能与 Auto 选级，冷准备沿已接纳的材质绑定。用户所选合格 JPEG 与 PNG 的 Auto 复用同一取景投影，冷准备决定独立的小 L0，原属性队列在实际覆盖越阈时升回同一文件 revision 的原图。[用户纹理完成](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+UserTextures.swift)按实际发布请求暂停重绘，作业终结恢复被该升档阻塞的脚本帧。换图与重置复用 provider、准备纹理和观察 revision，遮住的候补热升仍替换每屏资源并定向退役旧登记。Host 将已准备的用户色图用途和高性能预算冻入原接管上下文，实时替换复用它。JPEG 由 ImageIO 有界解码，PNG 保原解码后直接预乘栅格到目标格，均沿原上传器发布。保通道上传将原尺寸 packed RGBX 按源行跨度通过 Accelerate 转成连续 RGBA8，原样复制 RGB 并填充隐含的 255 alpha。原用途、mip 和最终纹理规格仍归原准备与上传器。有效规格和来源随已完成的普通颜色绑定回显。 [用户图执行合同](../../architecture/wallpaper-quality-execution-contract.md#quality-textures)普通根图的子层依然消费各自的来源、尺寸和世界变换。合格的内建受光或默认反射根图在高性能选独立底色尾级，采样帧由原合成提交已消费的规格。 [纹理执行合同](../../architecture/wallpaper-quality-execution-contract.md#quality-textures)独立局部图在 Program 准备后复用同一选级。合格的内置加色局部图仅在高性能切作者级，背景仍由原终端混合读取。首段使用已有归一捕获，后段逐段使用前一段颜色发布。多 pass 可沿已写同帧临时目标传递可证采样的颜色，保原图分配和终端合成。原映射尺寸沿候选交给捕获，作者各段继续按原图内工作规格读取。同一源的布局尺寸、归一 UV、作者颜色／alpha 和采样保持。同一 loader 的设备纹理按真实作者基级区分。内嵌图复用已解码尾链，更高基级只补前缀，坏编解码级仅影响包含它的请求。原始 RGBA 与原生 BC1／BC2／BC3 的上传验证完整作者布局，只提交所选尾级。原生 BC 与高性能、Auto 的合格原始 RGBA 共用 TEX 索引，实际消费级从同一源快照展开。RGBA 先用受限前缀沿原媒体辨识排除非像素载荷。已验布局提供原尺寸，精确请求展开全链。BC 与原始 RGBA 的冷启和热升共用原 Loader。原生 BC 保留设备格式，高性能的固定选级按[执行合同](../../architecture/wallpaper-quality-execution-contract.md#quality-textures)最多降一级。所有适用表示保原映射、采样及直通 alpha。独立作者材质数据、具名供货及粒子像素按原用途加载。高性能的普通模型默认别名沿同一冷准备共享已选色图，合格显式请求复用同模型的候选和原自然尺寸。其他请求沿原目录准备。初始隐藏图在其迟到的资源提交中使用已选高性能档。原生 BC 带填充时，按物理宽高连续整比减半证明可用映射。高性能用已验 L1，Auto 在两轴有效映射覆盖需求时可用 L2。候选携带实际级的映射格和供布局、捕获读取的原逻辑格。单 mip、数据通道及不满足选级资格的表示沿原 Loader。偏好与 v8 便携设置沿 Scene 质量快照交付，随原候选重载生效。 [代码入口](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/ScenePreparedDeviceResources.swift) · [已验范围](../../development/wallpaper-quality-work-card.md#scene-texture-rollout) · [尾链解码实测](../../development/wallpaper-quality-work-card.md#scene-embedded-selected-mip-decode) 模型材质计划把 alpha 遮罩、投影及共用实源的精确用途传给原材质资产目录。符合约束的原生模型 albedo 在高性能用作者 L1，沿原 .straightAlbedo 发布和原根域采样。成立条件和高质量／Auto 行为见[纹理合同](../../architecture/wallpaper-quality-execution-contract.md#quality-textures)。

纹理「自动」在同一入口快照所选窗的尺寸、背板比例和作品生效取景。冷准备解出作者相机后逐窗复用现有内接计算，再用向上取整的物理像素与同一缩放规则求密度上界。实际 Surface 的缩放和 drawable 变化均能提交更高需求。填充和无有效画幅沿全窗。按已证正交投影和逻辑范围选择可覆盖的作者 mip，安装后按实际 drawable 热升。含默认反射声明的普通透明根图使用同一计划。冷准备的表面未启用时沿普通直绘投影，活动表面阻止底色及同源共用者降级。默认二维相机路径采用现役静态定义、已接纳的 Slider 或已编译 Timeline 的覆盖倍率，并计路径不可见时的 1×。General Timeline 的有界倍率随同一编译绑定交给准备。启动上下文的同一合成上界用于冷选和热升。原点平移保留已选纹理；实际脚本镜头变更仍沿原帧前事务。纯变换容器或独立普通父图组成的 Auto 父链用同一[世界帧解算器](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Geometry/SceneLayerWorldFrameResolver.swift)的累计基向量和剪切上界。父链真实缩放、转角或销毁经已选源索引投递同一升档事务。填充 BC 的奇数有效边按物理格等比减半。发布、采样共用映射，Auto 冷暖以整 texel 算覆盖。同源普通使用合并需求。已证独立局部颜色链还按原标准捕获和真实量化逐轴加下限。冷准备沿同帧已证 Program 跟踪可能的颜色依赖与终端实际采样，独立数据附件沿原图保规格。原优选捕获、动态几何及未知消费者保留原规格。初始隐藏的普通根图由原延迟 worker 在作者显现时消费同一选级计划。保实际同源和足够规格的已发布尾链，上传期间跨阈值先尝试补齐最新需求。成功时释放被替换的独立低级，资源失败沿原在手图像。已知无界投影绑定、精确材质与具名资源保原规格。合格普通 Sprite 冷准备提交场景尺寸上界，基础资源以同源最大需求及实际着色纵横比选级。 高性能的全有父 Sprite 与物理原级在 2048 门内的全无父 Sprite 共用此准备和升档。门外的合格纯根组以同一已解析 TEX 完成原固定选择。根与有父混组沿各自原规则。现有准备表按源发布一次适配的颜色绑定，共用 R8/RG8 通道视图。固定结果不加入热升。静态补边 Sprite 以原物理比例和全图 UV 出画，极端比例沿实际方形边界结算投影。静态父链尾级登记到原祖先升档索引，typed 变化要的原级沿同一资源队列。发布换绑现役 renderer、缓存批次及冻结帧。作者销毁末位消费者后已提交工作仅结算，退役源不能重新发布。 [Sprite 执行合同](../../architecture/wallpaper-quality-execution-contract.md#quality-textures)原 QuickJS 模型目录保留默认材质和原自然尺寸，计算别名通过准备资源的原源条目取当前候选。实际接纳了几何或相机变化时，由帧交接在请求呈现前登记所涉源的原级需求，沿同一 worker 发布。会话保留当前模拟帧及完成画面，发布回主线程后通过原驱动重试提交。原脚本事务只消费一次，共享帧资源和晚到 Surface 继续取同一准备资源。边界见[纹理合同](../../architecture/wallpaper-quality-execution-contract.md#quality-textures)。实际尾链才进入增长计划。尺寸越界时沿既有基础资源队列用与冷启动相同的 `.minimumExtent` 选级，按实际上传规格决定下一覆盖阈值，到基级即退出。一个在途批次合并更大的 drawable 需求，成功共享更新当前 Surface，失败与缩小继续使用在手图像。原帧资源注册表用一个回滚快照比较旧身份，提交时释放已退休快照，在途 pin 沿 GPU terminal。普通帧没有尺寸策略计算。 原选级原因随纹理候选到普通根色绑定，或沿已有图执行票据在终端实际消费后确认。延迟选级保存在既有资源条目。Surface 以初始、延迟提交与换级后的真实完成帧确认受影响的代表规格，经原逐屏质量事件传到设置。准备纹理但没有确认绑定时继续等待已有绘制，原持久色重呈保最近完成的读数。 [实际回执合同](../../architecture/wallpaper-quality-execution-contract.md#quality-textures) · [Auto 取证和失败边界](../../development/wallpaper-quality-work-card.md#scene-texture-auto)

增加新的性能档位前，先以可比CPU/GPU、内存、启动或能耗证据确定取舍，再在原prepare入口形成被真实Program/资源/后处理消费者使用的有效策略，质量只控制对应能力和采样/分辨率等实际成本。当前不先建空enum、仅透传对象、第二配置owner/cache或无消费者的uniform位；普通帧不重读UI、不重编或重复判档位。策略改变沿原受影响资源/Program准备与提交寿命更新，不分叉作者时钟、材质算法或最终输出。每项降档须说明具体画面代价，保作者控制、遮挡和健康peer，并退出被替代的旧决策；不能把缺功能、采集过载或未归因暗图称为性能优化。

<a id="raster-sample-domain"></a>
<a id="scene-prepared-msaa-switch"></a> 已准备 2× 或 4×、设备可用、清屏且无跨帧主色消费者时，候选回执声明本会话能在原档与 1× 间原位切换。帧入口锁定本次请求，根及局部终端共用同一份多样本附件资格。终端选择、准备资源及 drawable 格式权限保原。每屏只发布已请求呈现且 GPU 完成的本笔样本与请求。混合屏临时保上一结果时，设置逐屏标注。新 Surface 使用当前请求，初次启用、2× 与 4× 互换、未声明能力仍走候选。暖 1× 可保已准备 Metal 对象。 [原生往返与终图](../../development/wallpaper-quality-work-card.md#scene-aa-prepared-in-place-result)
### 光栅采样域与单一可读输出

兼容缺省为 1×。「MSAA ×2／×4」随原 Scene 冷准备接纳，每代只为该请求准备可选样本数。静态模型只为实际材质 blend 准备匹配的 PSO。存在普通图像或纯色终端时可准备同样本数 source-over Quad PSO，复用原 shader、采样和无深度写入状态。无模型时从这条普通 PSO 取得根配对样本数。具备潜在颜色前缀时，冷准备同一请求样本数的种色 PSO。确定支持后，每个 Surface 按当前像素尺寸与格式持有一组 memoryless 颜色与反向深度。配对失败时当前规格沿原 1×，调整大小或重新准备可产生新规格。 含实际普通深度终端的清屏根域可在私有相机深度预约前确认配对。普通 translucent 深度读取复用已有同采样颜色 PSO 及原只读深度状态。写入只增加当前请求样本数的空片元丢弃变体，以同一根附件读写。 [设置入口](../../development/wallpaper-quality-work-card.md#scene-aa-rollout)

主合成编码前沿已有实际素材及可见性，选择含模型的连续清屏根域，或存在普通几何边、实际粒子覆盖的无模型根域。普通根域可从清屏、可读同帧颜色后的连续末段，或独立尾段之前开始。后者从原普通图元变换及裁剪检查旋转、亚像素边和真实目标范围，复用入选图元的投影。根段要求没有会执行的 utility 或外置依赖，并连续编码同一附件；只有满屏贴图且没有实际粒子覆盖，或根域无合格采样对象时沿原 1×。普通图像、纯色和文字仅在可由同采样 Quad 直接 source-over 时参与，保原作者顺序。普通加色及半透明粒子以已准备批次和匹配请求样本数的色／深 PSO 加入，由原粒子管线编码。正交 A2C 见证与同层子批沿[粒子材质合同](../capabilities/particle-component-coverage.md#material-state)。没有合格透视写入时显式恒过且禁写，已有合格写入时测试同一反向 D32。含原加法模型时须有同样本数 PSO。独立组域、具名供货、需用已完成根色／采样深度的消费者沿各自原单采样附件；与连续原生几何独立的工作可在原生段之前完成。聚光取实际准入的光锥计划。普通深度终端接入时，以最终 layer 序、可见的已准备 Program 和现有 utility 触发点作早期选择。原生资格明确且已取附件的根帧跳过私有 1× 深度池，实际具名供货、根读回和独立粒子深度沿原路径。合格多采样段在同一 `SceneMainPassEncoder` 清色、清反向深度为 0，省原私有相机深度图，结束时丢弃逐样本深度，一次 resolve 进入原输出。Bloom、EDR、发布、截图和 GPU 完成沿原消费者。现役作者热开效果时按实际消费者重选。普通全段和已合格的普通末段优先。两者都未采用时，最终层序中有合格几何边的连续普通首段，可在根目标仍待清屏时直接开片上附件。前置供货先完成，第一处离屏或其它原编码边界之前解析回原主色。该首段无需种色。首次原生编码器不可用时恢复原 1× 清屏和后续读取。位于首个实绘模型或合格普通几何末段之前的 1× 颜色读取及写回可保留。主编码器结束 1× 前缀后，首笔种色只读对应原像素并写入独立的片上多样本颜色。全幅续段的可采样主色直接供货，末端 resolve 回原主色。现役入口使用可读 drawable，持久 raw 色及仅附件主目标保各自原路由。可读主色的普通续段沿原投影按整像素裁区种色，解析到单槽复用的小纹理并原位回写。纹理输入的显示终端独立管理全幅 scratch，较宽续段直接采用全幅种色。 [种色设计](../../development/wallpaper-quality-settings-plan.md#scene-aa-full-prefix-direct-seed)已开段的回写失败按整帧失败处理。单采样前缀已有相机深度时保原 1×。清屏原生段可在根首开前用原事务生成一张独立局部图，原层序以原票据只消费一次。最早可读根色的 utility 在触发层绘制后解析一次，1× 按 .load 接同一根色。若后续仍依赖相机深度或局部图存在外置依赖，按原顺序保 1×。原生段开启后未经计划的关断使该帧失败。实际样本数取成功开启的最高根样本数，尾段 1× 不覆盖它。 [颜色前缀设计](../../development/wallpaper-quality-settings-plan.md#scene-aa-color-prefix)

单采样根编码期间，合格的独立作者终端可按其实际投影在原像素网格做有界 MSAA。选中变体在冷准备证明标准顶点、作者 uniform 及独立采样，原终端票据只消费一次。局部附件解析后以预乘色按原层序贴回同一根色，后续消费者照常读取该颜色。该路径不读写相机深度，复用原池及片上颜色，按像素跨度约束附件和单帧工作量。没有入选根段且主色不可采样时，最终普通正交实色层可在原标准片元、源和 0–1 tint／opacity 下复用局部解析。实绑程序底色或直接归一化 RGBA，沿用纹理采样。先提交原颜色，局部解析后加载同一主色合入，不提升 drawable 权限。独立组、材质、深度、需当前色和其他供货仍沿原顺序。局部准备失败照原 1×，主色重开失败沿原帧失败处理。 [仅作附件的主色设计](../../development/wallpaper-quality-settings-plan.md#scene-aa-color-only-solid) · [局部终端设计与验收](../../development/wallpaper-quality-settings-plan.md#scene-aa-local-terminal-coverage)

设置保留保存的 MSAA 请求。每个活动 Surface 从主编码器取得最高成功根样本数、局部实际样本数与前缀或附件准备失败事实，仅在该值变化或仍有异值在途时观察 GPU 完成。只提交具有呈现请求的最新成功值，更新失败保上一成功值。晚到的跨 Surface 结果退出。Daemon 按活动请求、各屏 ID、成功值和退档信息去重，复用带请求 ID 的状态事件合并发送。设备受限取冷准备准入结果，未能进入多样本根域而无确定失败点时，回显当前渲染路径使用单采样。新 Surface 从未知开始，已用值可以逐屏查看。实际窗口呈现沿独立 drawable 证据。 [状态合同](../../architecture/wallpaper-quality-execution-contract.md#quality-feedback)

光空间阴影、VolumeOccluder 独立深度及具名离屏各守原附件。未来需要跨读取延续多采样的域保原逐样本色深和作者顺序。非线性 attachment-read 需匹配其真实逐样本语义。 [原成本与像素对照](../capabilities/model-runtime-evidence.md#model-raster-coverage) · [4× 与设备回退验收](../../development/wallpaper-quality-work-card.md#scene-aa-four)

原必需资源顺序和最小失败半径必须保留。可选采样不能先占账号使graph/source/snapshot或原1×深度失败；也不能仅记需求就当成真实容量、常规先造1×再重造2×、清暖缓存后每帧重建，或改账面lease却仍持物理纹理。已有在途/发布资源不回收，未编码可选资源沿原owner真实退账；不得为此无限扩张回收/重试协调层。每个采样段内的附件数固定。只有已经证明的独立切点改变有效样本数。无法取得原必需资源仍沿原局部失败/延期。

验收须能区分相关覆盖丢失：同半像素边缘近红/远蓝任意绘序均等于近红solo，远蓝加近红alpha.5等于purple；先读取远蓝再续近红仍须等于红solo，不能把resolved蓝广播回未覆盖sample。再核普通深度终端、offscreen/named/readback、attachment-read原graph、clear=false、取消及真实冷/暖/resize小预算反例。原景连续画面、主影/健康peer、独立作者与实际CPU/GPU/在途驻留共同决定取舍；小相位/非黑/编译成功不能替代这些结果。

<a id="submission-cancellation"></a>
### 提交与生命周期取消

`seal` 在原锁内把已经确认的 ledger、资源 pin 和 command buffer 交给 pending submission；完成回调只接纳该注册的 observation identity。正常提交在 GPU terminal 后校验当前 epoch、可发布的 sceneColor 与 tails，再提升 current/history。Surface stop 或 Scene switch 会先使旧 epoch 和池版本失效；其已提交候选完成后只退出使用期，不再要求旧内容仍可发布到新 epoch。

因此这两种生命周期取消在真实 GPU completed 后直接沿原 cancelled 终态退休，不能复用 commit 校验，也不对已封口内部载荷再建一套去重/消费许可。原 `terminalizeLedgerLocked` 按唯一 ledger ID 原子取走记录，command-buffer 注册挡旧回调；重复完成不能重复发布或释放。 同一个 pending 配件若有多个 command buffer，任一失败仍须等全部 terminal，再沿原失败分类。完成方直接归并各状态；登记表按 active ledger、pending 和已准备输出的真实可达性裁剪，成员不变时保留原表。具名完成图只在读需求实际缩小时裁剪，不按最新活动反推既有 GPU 借用期。未到 GPU terminal 的资源继续由 pending 持有，sceneColor 的失败完成只释放、不提升版本。GPU failed、reprepare、device/executor 或未知原因仍沿原失败分类，不能通过过滤日志或修改测量器冒充修复。

准备阶段在原锁内按顺序逐 stage 检查唯一 effect、同代 lease、状态与历史令牌。等量与逐项核对替代重复建集合，错配或空令牌条目仍拒绝。准备与完成共用 tail 投影：不完整的准备失败，完成重放保留原 tail，只有完成路径带历史 pin。 提交、重放与正常完成逐项核对可读映射和发布收据，并用已核对的数量拒绝额外资源；不构造临时映射或两侧键集合。历史 pin 只覆盖原闭包的令牌，其他可读收据仍按原身份验证；失败与取消路径不提升历史。

验收使用原 reserve/encode/mark/seal 后调用真实 invalidate 的路径，覆盖 surfaceStop/sceneSwitch、池失效和非空 sceneColor/history、尾帧保留、重复回调与 GPU 失败；对原 bad seal、ticket 复用和正常 commit 保留独立反例。不用手工构造未消费的 sealed ledger 作为取消重认证的依据，不新增取消 owner、shadow state 或 ordinary-frame 工作。

局部视觉失败保安全 current/previous 与健康内容；非法来源、越界、错误 identity 或 GPU hazard 只拒最小不安全单元。不伪造 binding/history/资源，不把诊断或可选 cache 成功当播放许可。领域细节归[graph/shader](../capabilities/render-graph-shader-coverage.md)、[effect/composition](../capabilities/effect-execution-coverage.md)。

源码：[运行能力](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneResolvedMaterialExecutionCapabilityCatalog.swift)、[Bridge](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialRuntimeBridge.swift)、[Executor](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialGraphExecutor.swift)、[PassEncoder](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialPassEncoder.swift)、[提交与完成](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialSubmissionCoordinator.swift)。

<a id="components"></a>
## 组件入口

| 组件 | 主要源码 | 状态与资源边界 |
|---|---|---|
| 属性 / Timeline | `Systems/Properties/`、`Systems/Timeline/` | prepared definitions/曲线与实例 current/anchor 分开 |
| SceneScript | `Systems/Script/` | 同场景 VM domain；typed mutation、owner、job 与 handle 各有实际寿命。冷准备只在失败 owner 或明确关闭的路由需要保留作者值时重建 fallback 定义，随后由帧 schema 消费，不在 LaunchContext 留第二份清单。同一 VM 冷准备重用已安装的作者图层值时，借安装期 world projection 证明图层值和正交高度未变；独立值和拓扑替换后的 projection 仍沿原 catalog identity 与合法性校验。 帧 schema 只从已安装的同一图层缓冲及相机条件借已有签名；未证明一致时仍比较完整作者值签名，缺 VM 不生成 token，原生资源准入不变。向量 owner 构造和 pass 准入仅借作者描述符；运行期只持相机原点输入的已准入图层 ID。Cursor 登记借已构造 owner 的同一图层身份，真实几何仍由原 cursor 路径验证。VM 目录与诊断仍按原范围持有所需作者数据。帧快照的相机向量、图层缩放、角度、颜色和动态原点按固定三个 Double 借给同步复制的 C setter，不为这些值构造变长数组；未变图层、分量补默认值、角度单位、失败与回滚由原发布合同决定。 |
| 动态文字 | `Systems/Text/SceneDynamicTextTextureStore*` | Session producer 每层一次持最新、在途与已就绪代次；作者字段或拓扑改动才重排动态更新对象，移除字段时用作者值恢复一次。已就绪纹理和定位在实际完成或退休时更新一条发布，普通帧借同一份值快照；失败保原 raster。关闭时放开本 Store 的旧 raster；已交的快照仍持各自纹理、在途栅格仍等实际结束。每屏 prepared/submitted 几何、clone 模板及排空边界不变 |
| 粒子 | `Systems/Particles/`、`Rendering/Particles/` | Surface CPU 实例/RNG/child 与 GPU buffer/slot 分开；批次是值 |
| Puppet / 模型 | `Systems/Puppet/`、`Rendering/Geometry/` | 准入的骨命令按层保留回调顺序，各 Surface 只消费自己层，并直接拆出 Float 矩阵列，保原实例级骨索引、物理与 RenderFrame。每份准备好的 Puppet 网格按作者顺序持有一份已通过 evaluator 的 Single 创建清单；作者层与默认克隆共用它，只有已求值的 pose 才交给现有实例注册，原同名歧义、ID 与逐层状态不变。View 持 GPU 几何 |
| 图片 / Sprite | `Resources/Textures/`、`Systems/Animation/` | 原 loader 准备和共享上传；动画 clock 与 GPU 更新事务分开 |
| 视频 / Sound | `Systems/Media/`、`Resources/Providers/` | source/voice 与播放意图、当前帧、借用文件寿命 |
| camera / lighting | `Rendering/Frame/SceneMetalRenderer+Camera`、`Rendering/Lighting/` | 当前成员、顺序、world/camera frame；真实 light/shadow pass |
| 系统输入 | `Runtime/Session/*AudioDemand*`、`SceneDesktopWallpaperSession.reconcileSystemMediaDemand`、`*Pointer*` | 只为真实活消费者维持采集/订阅；hidden、paused、bad return 不等于退休。源材质频谱需求仅检查实际已装屏；无拓扑变更时借作者层，不复制全层清单，含 clone 或退休层时仍按原活动层及各屏准入的材质别名判断 |

具体类型/算法和当前未支持形态查[组件合同](../capabilities/runtime-systems-reference.md)。新组件接入现有 identity、typed 值、资源、clock、graph 与 compositor；不预建通用 ECS、第二属性树或管理器。

<a id="threads"></a>
<a id="particle-control-point-components"></a>
## 粒子控制点组件

控制点初始化、单点半径约束与双点端点搬移统一沿原 DefinitionParser → execution plan → Simulator → Runtime batch 执行。纯计划不依赖可变模拟器；各字段由实际消费者处理，不用 raw flags 组合、效果名或样本身份授播放许可。未知附加字段和未消费选项只保相关诊断，不伪称完整能力，也不阻断健康 writer、emitter 或整个系统。数值合同、实际支持范围与未资格项由[组件能力](../capabilities/particle-component-coverage.md#control-point-position)唯一维护。

控制点位置选择与空间转换分开。原 typed 帧供当前值，原点 frame 负责 world→local；实际 prepared consumer 决定需求，不借 Force 的 parentless/无 child 许可。构造预热、普通帧与显式发射各用对应输入，显式命令不能偷用后来普通帧的变换。Child 在同一个 frame 复合原 origin/scale，不能把 root frame 原样当作 child frame；普通热路径按实际需求构造点转换，child 无需求时不派生 frame。

单控制点半径约束只在解析入口准备所消费的控制点、距离和强度，普通步按作者 operator 顺序消费当前点与粒子位置；不在 renderer 补正，不复用 Force 的环境许可。固定官方对照已见移动控制点对旧粒子的搬移，仅按当前圆心投影不足以表达该行为。必要的上一控制点由原 Simulator 的控制点约束历史承接并进入原快照，不另建历史 owner 或每粒子缓存；具体搬移、半径混合、速度及缺省数值合同仍归组件能力。缺输入只跳当前操作，复供按当前点建立基线，不累积缺供期间的虚构位移；后续运动与健康组件照常执行，沿原最终运动结果边界接纳数值。

双点搬移的上一对端点只由原 Simulator 持有并进入原快照。General world 的存量粒子按原固定参考空间绘制；约束也在该空间比较控制点与当前位置，不能把 follow 当前 origin 的变化当成额外位移。ChildRuntime 仅传本次 origin/scale 和原 birth-origin 表的只读值，沿 advance→step→operator 消费；预热存量进入原表，没有第二份每粒子历史、坐标树或时钟。该额外字典读取仅发生在实际需要的 world-child 约束中，普通路径保持直接计算。

验收分真实 Parser/Simulator、Runtime→生产 Metal 和作者 batch→最终捕获；官方局部点位和定性尺寸顺序不能升级成全域公式、完整动画或逐像素一致。未消费选项及未资格组合留在[开放问题](../roadmap/scene-open-breakpoint-queue.md)，不能变成隐藏的整链许可。

<a id="particle-child-control-stream"></a>
### 粒子子系统的控制点与生命周期

ChildGraphExpansion 在原声明中一次准备实际需要的父粒子控制点输入。已测 declaration bit 1 从 `controlpointstartindex` 起按直接父系统的存活顺序覆盖槽位，省略索引从 0 开始。供给值是直接父 Simulator 的局部粒子位置，按原 child attachment 和渲染链投影一次。消费顺序与清空保留见[官版证据](../capabilities/runtime-evidence-current.md#thunderbolt-child-control-stream)。[官方 Children 合同](https://docs.wallpaperengine.io/en/scene/particles/component/children.html#child-particle-system-configuration)

默认点先供货，收到的槽留在原 Simulator 的控制点当前值与快照中。只更新实际送达的槽。父粒子死亡后，剩余粒子按当前顺序移入，未再获得供值的槽保留上次值；已测父源清空后新生仍读取该值。原脚本点、原始父点复制和父粒子流保持各自的输入语义。带实际父点复制的 CP 不被父粒子流覆盖；测得的局部 follow 形态使用原定义的默认点，stock world 静态复制仍取父点。不要为无映射的 `parentcontrolpoint` 编辑字段建立许可，混合世界变换及脚本对同槽的优先级按实际消费者验证。

显式空 renderer 的事件节点可准备活的后代和自身模拟，跳过纹理准备及 batch。坏 renderer 和无活后代的空节点保持原局部失败。嵌套 Static 随直接父系统建立一次，以原 `spawnScopeID` 定位，父发射器的延迟不推迟该 leaf 的创建。预算复用现有深度、系统数、粒子及合并 Rope 上限。二级 Static Rope 按每深度可驻留的64个系统核算，覆盖旧尾段和新作用域重叠；启动阶段仅直接创建一级 Static。

每屏 ChildRuntime 仅以一份值表持有已准入模板。子系统 ID 和按事件/作用域匹配的组只保该表的位置；保留原先的后代优先批次顺序、相同路径的不同声明身份及独立 RNG。回滚仍采用归属当前模板的原子系统快照，不改粒子容量、纹理或 GPU 所有权。

普通 Follow 源粒子死亡后保留末挂点和存量。二级 Static 在直接父系统存续时继续按原时钟工作，父作用域退休后停止新发射并排空存量。显式销毁、stop 和快照回滚沿原 owner。脱离后是否继续接收新发射需单独对照。现有 attachment 和 `spawnScopeID` 继续负责渲染及失效。

验证按原 GraphExpansion → ChildRuntime → Simulator → Rope/Sprite → Metal。短命不重启、长命尾段、晚出生读旧槽、带/不带复制的相反方向、改名、健康 peer、预算及回滚各走同一链。首个原包交付要求子束实际合成；原子束的周期发射、initial-value 与空间另沿本身消费者验证。

<a id="particle-world-translation"></a>
## 粒子祖先平移与参考空间

世界空间粒子的层级平移沿原 `SceneLayerWorldFrameResolver → SceneLayerDynamicWorldFrameResolver → SceneParticleRootWorldTranslationPlan → Simulator / ChildRuntime → DrawBatch → particleModelMatrix` 供货。reference 是作者静态世界矩阵，current 是同一 typed 帧解析的实际矩阵；平移只改变新生位置，存量世界粒子和 Trail 历史留在 reference。相机/parallax 仍由原 renderer 消费。不另建坐标树、时钟、出生历史或状态 owner。

准备沿完整祖先链识别 origin writer，不能再以 parentless、childless 或 renderer 名称判断该平移能否执行。当前切片只接已有固定线性基下的画布平移：附件、perspective、角度/缩放 writer 及改变 basis/z 的当前值不借平移适配器授新行为；实际当前矩阵仍由原 plan 在消费处判断。renderer/材质/组件各自的真实准备与空间消费者保原职责，不借此放开尚未实现的空间操作或作者 child flags。 Scene 启动仅为准入候选粒子准备完整祖先链，固定方向和祖先平移共用同一作者世界矩阵；只保会消费世界空间的运行层链供普通帧检查，初始 typed 位姿仍只计算一次，不新增帧状态。

Root 新生沿原 birthPositionOffset 进入 reference。Child 复用原系统 origin 和 birth-origin 表：world child 的 origin 以 reference 表达，静态系统的 current origin 随本帧层平移，存量保原出生 origin；local child 的系统 origin 仍以当前层本地空间表达，事件/follow 入厂先将 parent 的 reference 位置转换为本地值，组装实例时再投到 reference，不能重复加层平移。depth-two 读取 world parent 的存量或死亡事件时复用其原 birth-origin，不能一律借当前 system origin。child batch 使用与 root 一致的 reference；点转换用匹配的参考或当前 frame 和该 child origin/scale。构造预热、事件/follow 新建模拟器和普通 advance 都接对应调用时的 typed frame，不能偷用模板初始帧。原 child 预热 population 已初始化 birth-origin 表，复用即可。

鼠标投影统一输出 current-local 坐标，需求只保 layer ID 集合；出生在原末端加一次偏移。Force 目标、Vortex 中心和 Plane 的距离比较在各自原消费者转换到粒子的参考空间，方向不平移；world child 复用原 birth-origin 差，不重复保存历史。noise 继续消费原 canonical 粒子字段，没有证据的域变换不猜。

缺失或不相容 current 只冻结受影响层的原 root/child 模拟，不补出生或推进历史；向 child 仍提供真实存活 parent population，不能用空数组触发假死亡。恢复、pause/stop、rollback 和已提交历史继续由现有 owner 处理。

验收须区分旧存量/新出生、world/local、root/static/event/follow/depth-two、初始预热和晚建预热；配旋转/非均匀静态基、改名、无效 frame 冻结/恢复及健康 peer。先用真实 Runtime/Simulator 与生产 model matrix 核世界坐标，再核实际 Metal/PNG。实际child声明与绑定需求归[Child合同](../capabilities/particle-component-coverage.md#child-declaration-options)；本段空间验收不授未消费绑定、flags位义或整条作者效果。未取得的组合继续留开放队列，不为通过控制改作者输入。

<a id="particle-scalar-remap"></a>
## 标量 Remap 合同

Remap 的 input、range、transform、operation、output 和原 lifecycle blend 分别准备、消费；不得再以一组字段形状授执行许可，或另加“某input+某output+某flags”的样本式 profile。新增消费者沿原 Parser → OperatorExecutionPlan → Simulator → batch/GPU，不增加时钟、组件注册表或每帧解析。外层 blend 已由 Operator 解析，Remap 不重复将其判为未知字段。

作者 `particlesystemtime` 与 opacity 沿原类型化 Operator 准备。该作者输入取与 `g_Time` 同源的现役 `SceneParticleFrameTiming.sceneTime`，实时及预热子步使用传入的 Scene 帧值。粒龄仍只决定生命周期混合。与源/目标无关的标量范围、变换及运算使用同一准备与求值路径；系统级时间变换每个操作每步只求一次，粒子只处理自身当前值、作者顺序和 blend。原 vector simplex 与 scalar speed FBM 与新标量消费者共用一个准备计划，存入已有 Operator kind，替代两个平行槽位和重复诊断准备。超出已有消费者的源或值维度保持局部不可用。

官版 flags 0 的标量 sine 先归一 `q = (input − inputMin) / (inputMax − inputMin)`，再取 `(1 − cos(π × q × scale)) / 2`，结果线性映入输出范围。已测越界输入仍进入波形。省略 scale 取 2，显式 0 给最低输出，负值按该式。首个时间/透明度消费者的缺省输入和输出均为 0…1。省略 operation 与 multiply 一致，将当前 alpha 乘映射值；显式 remap 赋值。原 lifecycle blend 在当前 alpha 与运算结果之间插值。实机依据见[标量 Remap 波形与帧时钟](../capabilities/runtime-evidence-current.md#particle-remap-sine-clock)。有限非零输入跨度和输出跨度按有符号端点计算。零宽输入暂不执行该算子，额外 flags 与非法值保持局部失败。最终 alpha 只在当前写回检查可转成 Float，保留前序有效值。

完成条件是新值经实际 Simulator alpha、Rope/Sprite batch 与生产 Metal 消费，并在相同作者输入下核活动 Remap 与最终捕获；未取得同步像素或完整子束资格时保持对应边界。证据和当前能力仍由原组件与运行证据卡维护。

<a id="display-reconciliation"></a>
## 显示配置和屏实例

目标是显示配置变化时保留仍在目标集的 Surface/View/PlaybackState、VM/cadence、粒子/RNG/拖尾和媒体播放；新增屏才准备独占实例，移除屏才退休对应资源。Session 原 reconciliation/debounce、Host preparation queue 和 retiringSurfaceDrain 继续各自所有权，不增加 controller、Clock、常驻缓存或迁移快照。旧的“任意 topology 变化即全量 teardown/rebuild”应退出已接通的场景，不用窗口更换或构建次数代表收益。

- **几何与成员权威**：主 App 的 `screenTopology` 裁决目标 ID，实际 frame/backing/输出取当前 live NSScreen/window。原 debounce 一次解析 tuples，按唯一 actual `surfaces` 与 resolved 求 retained/removed/added；同集合只刷新变化的几何，缩减只退休差集并发布一次成员。未解析的新增 ID 不拆健康屏；空解析沿原 revoke/stop。异步完成处重新解析当时目标几何，仅采用仍 desired/resolved 且尚无 actual 的结果，不用 IPC frame 或另一份 topology/cache 代替。
- **原实例与冻结帧**：保留 Surface/View/Renderer/graph、root/active child simulator、sprite/puppet实例和输入队列。playing 沿原 cadence 继续；paused resize 只按新画布重绘原 SimulationFrame，已 commit但未被 simulation 采用的 destroy 不因 geometry 提前执行。extent 变化仅沿现有 allocationReprepare 和 GPU terminal 失效 target/history，不能复用旧尺寸资源，也不更换 graph owner、清播放状态或另加 drain/fence。原 initial cohort 对实际尺寸失效的撤证仍保留，不给过时首呈现 token 续证。
- **回调事实**：client prepared callback rows 归原 transport/request/record/source/script generation，是启动期 UI 投影，不是每屏播放许可。退役 displayConfiguration.didSet 对它的无消费者清零；几何和成员变化都不产生新的 launched，不能靠等待新 launch恢复同一事实。原 switch/stop/transport 的撤销及 Host 每次 update 对当前 context、实际 prepared/unavailable/retired consumer 的检查仍是 authority，不新增 display 认证、版本或许可表。无屏解析失败的 Session 终态回流另需其原请求链取证，不借任意显示事件猜终态。
- **新增屏准备输入**：主线程在 job 准入时冻结 `evaluationTransaction.committedSnapshot`、当前 particle intent/revision 与 destroyed IDs、原 audio inbox 的只读 frame 候选。worker 只接 typed 值及实际构造所需 descriptor/assets/base-image loader/material catalogs/device，不能持整个含 VM/Storage/liveState 的 LaunchContext。初始 launch 由原准备 owner 提供初始 typed seed。原 base-image 最终 outcome 在 worker 每 job 编译一次 LayerImage，供全部新增独占实例；不复制 retained 的 SimulationFrame/Simulator、位图或 RNG，不为每帧 property generation 重做预热。 同一次多屏准备在首个屏的原取消检查后只计算一份作者图层索引和初始世界变换；各屏只持共享只读索引，两个初始变换表随 worker 本次准备退役。单屏仍按自身输入准备；后续加屏任务重新取当前 topology 与快照，不从旧屏借用。模拟器、材质和首帧的所有权不共享。
- **仅移除的退休与消费者**：先从实际map取走removed对象，再共用原单屏CPU/窗口退休步骤：只使该View的graph失效、退休粒子/Puppet、关窗，并由原retireSurface保GPU与capture至终态。全量teardown同批改用同一单屏步骤，退出复制的释放顺序；其全局输入/clock/VM/provider停止仍只归完整teardown。preparedSurfaceIDs同步为survivors，原storage identity在2→1时切唯一屏（失败仍global-only），音频需求按实际survivors一次更新；这三项在原Session共用成员发布步骤。不停健康cadence、不改committed/adopted frame、pendingProviderUpdate或共享媒体/声音。原stop继续join retiringSurfaceDrain，晚GPU/geometry回调沿既有对象身份检查失效，不新增退出队列或epoch。
- **输入来源与移除**：既有CursorPendingEvent只补optional surfaceID，由record入口写真实sample.surfaceID；跨屏leave消费该sample前原previousSurfaceID，不新增另一份leaving identity。原cursor owner仅撤removed的capture、previous hit/pointer/surface上下文及pending重试，保健康pending与单一物理previousPrimaryButtonIsDown；不合成leave/up/click，不全局empty/revoke shortcut watermark。dispatch到owner commit/finalize在原主线程无await，GPU completion不restore cursor；协调在此段外，不为假想跨段rollback添candidate过滤、tombstone或代次。真实按住移除后不能在survivor伪造down/click。
- **共享供货与候选**：同 Session 固定 prepared device，video registry 的 layer/device binding 不是 per-screen 引用计数。增减屏均不 withdraw 作者源、begin/completeSurfaceRebuild、重置 binding 或重新 prime initial videos；新增 View 从当前 source owner/key/device 与采用时最后实际接纳的 user publication 幂等取得原源，不另加缓存/计数。初始视频、动态 Store 与启动 cohort 仍只归初始启动；正式 display 入口由 Host 先 cancel pending/unconfirmed，再交 active Session。source incarnation/时钟及后续 decoded 消费若授连续性须实测。
- **新实例时间与意图**：全部 root 在原 worker 按 job-start typed size/rate/alpha/CP/层变换与 audio 完整执行作者 starttime；audio 在 root/static-child warmup 前进入原 Simulator。pointer 仍按无历史指针预热，安装时才按新屏几何零步投影，不借他屏局部坐标。新屏不按排队时长推进粒子年龄。出生的[一维时域噪声](../capabilities/particle-component-coverage.md#turbulent-birth-clock)用入队时采样的 SceneClock 时间；SceneClock/VM/Timeline 仍属 Session。采用前仅对新实例按当前 destroyed 整层退休并直接对齐 root 当前 intent/revision：stop 清 root 人口，pause 保人口，play 沿原 rearm 语义；emit 只增 revision 不得伪造 play/rearm，加入消费者前的 emit 不补放。普通 static/frame-created child 原240步及独立 aging 不借本批扩张；全部 root 离主线程后退役3,600步/加权四百万的旧关卡与参数。
- **零步首帧与装配**：同一单屏装配职责消费必需的独占 PlaybackState/material runtime，供 initial 与 added 共用；删除主线程 cold-root fallback。窗口/View/pipeline/Puppet GPU 仍主线程，Session 共享 Store/VM/源不重建。新增实例在进入 actual map 前，仅对自己按当前 committed dynamic/topology、共享动画/媒体/audio 与 SceneClock 时间生成零 delta SimulationFrame；不跑 VM、发动画事件或更新 retained simulation/pose。暂停新增屏仅从仍保留且真实消费同一 cadence 的屏借画面绝对 Scene 时间与墙钟，用于同样的材质动画、着色器时钟与相机抖动；自己的 host 时间、零 delta、当前 typed 值、粒子／Puppet、音频条件以及几何不借。TEX 仅为自身已准入层借同帧已消费的采样；仅零步装配的屏不是同帧见证，无存活同帧或该 TEX 采样缺失沿原回退，不提前消费作者下帧命令。paused 原 driver 因全部屏已有帧只重绘，playing 原 timer 不重启；实际空过或 paused 才唤醒 driver。首 GPU/capture 继续归原输出 owner，不增加 handoff 屏障或复用 startup cohort 续证。
- **混合、无保留屏与失败**：retained 是 actual∩resolved，始终沿原 cadence；obsolete actual−resolved 立即按单屏退休，不让已不 desired 或已迁移的窗口等新增屏。disjoint 准备期间 actual 可空，保同一 Session/VM/clock/共享源，允许输出空窗，首个新屏装好再唤醒 driver。可选图像/pipeline 失败局部降级；新增单屏失败不拆健康屏，不自动无限重做长预热。无健康屏且工作结束、没有更新目标待准备时沿原 revoke/stop；空 resolver 与正在准备的空 actual 分别处理。终态回流原请求/UI 的未资格边界仍独立取证。
- **新增屏异步工作与退出**：复用 Host 唯一 preparation queue；Session 仅持一个短寿命 pending 工作（覆盖 IDs、原 cancellation），入队前登记原 retiringSurfaceDrain。部分 ID 过时只丢弃其结果，全部不需、stop 或 Host 接受新壁纸请求时取消；切换先让新 candidate 入原队列，旧工作实际收尾后若还需补屏，其下一项排在 candidate 后，在原逐步取消检查点让路；不承诺抢占单步或最大切换延迟。worker 完成后主线程采用/teardown 全部产品并对同 primary loader eviction，最后才清 pending/leave，随后按最新 desired 补尚未准备的新 ID。不用 serial queue 返回冒充 loader 已完成交接，不增锁、任务列表、dirty flag 或取消代次。stop 等这项 CPU 尾、原上传队列、Surface GPU/capture；before-start 取消也必须到实际处置尾才结束工作。

<a id="display-user-texture-updates"></a>
disjoint 准备空窗不退休 Session 的用户贴图请求。原 Session 在图片准备完成、视频 prime 前后按 context/record、program、device、registry、key revision 与取消状态确认当前性，退出 actual 必须非空的旧条件；再由原 typed live consumer/adoption 接纳，原 publication/liveState 保存结果。新增 View 采用时读取这笔当前资源，不新增 pending 资源表、最后 publication 许可或假屏；完整 stop/新请求与同 key 覆盖仍使原异步尾失效。混绑的粒子显隐、模型动画等真实缺 consumer 仍按原事务拒绝，不借空窗普遍放开热更。paused 供货继承原时钟状态，无 actual 时 driver 在 VM 前退出，新屏沿原零步首帧采用。

验收先在真实 Session 方法核同请求图片/视频 prime 的空窗提交、reset/坏资源保旧、新 revision 与 stop/context/registry/device/program/取消反例；控制边界不冒充解码或 GPU。App 复用原 A→B/准备队列和 DEBUG runner，以原协议解码一笔纹理输入交 Host，核更新提交及完成时 actual=0、同 Session/request、新 B 实际纹理采样→main/seal/GPU与固定像素；未命中空窗即停止资格，不调整结果阈值。自然预热与受控 queued gate 分别记录，不把 queued 称运行中 worker。direct Host 只授其实际纵向链，不代 Service/IPC 同次交付；终态回流、全部暂停属性/视频连续及真实多屏仍独立取证。

验收复用按需DEBUG快照、原App及输入/退休门：按displayID核实例/真实几何、playing进展和paused VM/frame/sprite/root/active-child观测值，像素、allocation/GPU和capture终态继续归原门。DEBUG同集合事件先真缩窗再恢复live几何；移除事件只从原resolver结果取非空子集，交与normal debounce共用的实际协调步骤，不改env屏数冒充物理拓扑、不存override/cache。2→1/3→1须保survivors、精确退休差集、保健康输入重试、撤removed重试及物理按住反例；真实removed导出尾期间健康屏可提交，stop-before-drain仍等原尾。暂停/恢复诊断只比同次resume前后成员，不因dwell期间合法缩减误报恢复失败。新增 A→AB、混合 AB→BC、disjoint A→B 与空解析分别验真实 worker、当前输入/意图对齐、取消/失败及退出尾；长准备期间 retained 必须有真实输出，paused 不得增加 VM cadence。DEBUG accepted暂停截图仅标目标Surface需提交并唤醒原frozen driver，不借内容失效撤cohort、不重跑VM/清graph，也不因拒绝/playing请求重启cadence。初始新增屏的长starttime、准备期间size/rate/CP edit、stop/emit/destroy、晚取消仍独立验收；单物理屏的多个DEBUG View不授真实多屏、物理缩放/EDR、严格RNG轨迹同态、媒体连续或性能。

<a id="scene-display-fit"></a>
### 壁纸填充模式与 Scene 画幅

「壁纸填充模式」沿用 `WallpaperSettings.videoFillMode` 的持久化字段、导入值和默认「填充屏幕」。Video 经原 `setFillMode` 命令使用 AVPlayerLayer 缩放及裁切；Scene 经 `setCanvasFit` 接收系统回退值，启动前重放并热送。

完整显示将正交画布等比内接，默认居中，未覆盖区域填黑。唯一 CAMetalLayer 对窗口、backing 与适配变化同步调整 drawable。GPU、屏幕锚点、脚本输出分辨率和视口相关特效共用此尺寸；普通命中限于画面内。透视或没有有效正交画幅时沿原 viewport。

Scene 同帧按实际画幅采用一致的几何与输入。冻结重绘继续消费现有指针与脚本状态。

<a id="scene-work-presentation"></a>
### 作品级通用调节设计

每个 Scene 的「通用调节」默认折叠，收起保留生效值。适配可跟随系统、覆盖或完整显示，作品选择优先。覆盖有裁切时可沿该轴调整位置，0 为左/上、50 居中、100 为右/下。远近用当前适配作 100% 基准，范围 50–200%，组合作者相机。拉远可见作者原视窗外内容。原生透视支持远近。声明频谱支持的项目显示「音频监听」，默认开启。有消费者的作者 `schemecolor` 沿原默认值、条件与热更新，只显示一次。

SteamWorkshopService 按现有作品记录 ID 保存适配、位置、远近与监听的类型化覆盖值，默认快照可省略。作者配色留在原作者属性覆盖。原「恢复默认」在同次操作清除该作品的通用覆盖，并沿原事务恢复作者值。加载在同一个 Scene 请求中携带完整通用快照。编辑时 Client 同步匹配作品的活跃、准备中及重放请求，热更新以 daemon 请求 UUID 定向到其待准备状态或对应 Session。其他作品保持自己的值。失败或取消的候选随请求丢弃，旧会话恢复时继续解析自己的选择及最新系统回退。Video 继续独立消费原设置和原命令。

Session 将有效画幅和取景交给原 Surface。完整显示的 CAMetalLayer 按各屏实际留边定位，0／50／100 对应左上／居中／右下。面板取目标屏有留边轴的并集。仅改内接位置时平移原层，保 drawable、作者裁域和历史，重采指针并刷新暂停帧。覆盖沿原 viewport 按超出画布的余量线性定位。远近叠入作者相机。渲染、命中与锚点共用取景。位置及远近沿原冻结重绘保时钟；同尺寸仅在存在持久色或环境历史时进原失效入口。暂停后的 Auto 换图沿资源发布重绘持久色，首帧交接仍按原几何条件。

音频开关在 Session 输入边界为关闭的作品交付静音频谱，脚本、粒子、材质共用该帧输入，输出音量和媒体元数据保持原路。采集需求仍由真正的频谱消费者决定，关闭的会话退出 Host 的采集需求和声源范围汇总。冷候选用静音预热作者粒子，首帧开始用对应 Session 的最新开关和输入。现役增屏沿用开始准备时的同作品快照。恢复用当前 scope 的频谱。未知或旧请求携带默认值，原无覆盖的启动和全局设置路径继续工作。

常用增项继续使用同一作品快照、请求和恢复默认。水平翻转作用于现有 CAMetalLayer 的显示方向，指针在进入 Scene 前按相同方向逆变换。翻转不改变作者世界和层顺序。作品音量是作者 Sound 层与现有应用主音量之间的倍率，默认 100% 沿用当前听感，0 只静音该作品的 Sound，频谱监听与系统正在播放的信息沿原通道。鼠标视差开关可关闭作者已启用的视差，恢复后仍采用作者的配置。画面适配增加拉伸、居中和自由模式。拉伸按作者画布的 X/Y 各自充满目标。居中按原始尺寸取中间，超出目标的部分裁掉。自由模式 100% 对应原始像素尺寸，横纵位置各以 50 居中，数值增大时内容向右或向下。位移行程为缩放后的画布和视窗尺寸之和。原生透视仍用原 viewport 与镜头远近。可清色且有作者画幅的作品在自由模式显示留边颜色，保存可选 sRGB 值。根合成首次清色使用所选底色，沿同帧正交投影在画幅内画回作者清色，其余作者图层继续合成。初始颜色与根附件共用样本数及原 Bloom、输出映射；画幅填满及不清屏历史沿原合成入口。原生色井在收起、离开和恢复默认时结束编辑。

通用调节使用与作者分组一致的原生展开控件，文字在左、控件在右。收起时，将即将隐藏的控件焦点交还展开控件；允许遍历所有控件时，Tab 和 Shift-Tab 按可见行跨通用与作者选项移动并滚动到焦点。Scene 的恢复默认是顶部居中的原生胶囊按钮。通用编辑由原 Service 读取一次作品快照，提交后由面板直接采用返回值，作者属性继续由原作者通知更新。恢复默认时，无待提交且与已保存值相同的快捷方式直接成功，同时走[作者脚本存储复位事务](scene-launch-responsiveness-contract.md#scene-script-storage-reset)。设置继续读取上一批的存储快照，缺少的新字段以默认值填充。Video 和 Web 的控制链沿原实现。

播放速度可在 10–200% 内调整，100% 默认。官方实测 50/100/200 对应模拟时间、脚本 `runtime` 和 `frametime` 的倍率，计时器由于每帧派发而受帧频量化。现有 SceneClock 在编辑处重新锚定同一播放位置，保系统墙钟和帧频。音轨与内嵌视频继续采用单调宿主时间和各自既有暂停/恢复协定，作者对媒体源的局部速度单独生效。官方实测 100→200 时，SceneScript 时间倍率翻倍，3 秒 WAV 实长和 8 秒 MP4 素材的每秒进度保持。

验收以不同画幅的原包、位置两端、放大与缩小、适配覆盖全局、暂停重绘和指针命中为取景正反例。用频谱可见的原包做开关、音源启停，另以有声无频谱作品核输出独立。用官方客户端同输入实机披露实测与产品差异，并验两件作品之间的持久化、恢复默认、编辑期间换件和 Video 原路径。色彩滑杆和滤镜须能沿唯一终端颜色路径在实际启用时处理，保留中性态的 SDR 直出和原 HDR 历史。

## 线程与销毁

- AppKit、Session cadence、QuickJS、输入及 Metal encode 在 daemon 主 RunLoop。VM 在激活时 adoptCurrentThread；搬线程必须连同 VM、输入与提交寿命迁移。
- Host 的 preparation queue、资源/文字/媒体/storage worker 和编译工具子进程处理准备。初始粒子实例按[预热准备合同](../capabilities/particle-component-coverage.md#prewarm-work)在原队列完整准备、每 Surface 独占移交；AppKit Surface 与 GPU pipeline 仍在主线程安装。增量新增屏沿同队列准备；具体设计见[显示配置和屏实例](#display-reconciliation)，实现与验证状态只由开放队列/运行证据维护。
- 显示增减保会话共享 Store/VM；只退休移除屏实例、GPU 与 capture。destroy commit 退休粒子/Timeline 等活动状态；文字沿已采用 topology 和成功提交退休。Surface 采用时退休本屏 GPU/history，冻结帧继续持原值。
- 完整 stop 先撤新工作与订阅，清 pending 输入，关闭 producer 并登记原 retiringSurfaceDrain；等文字、媒体和 deferred CPU 尾任务后，再用原 command queue barrier 等 GPU terminal。内嵌 WebM 按共享 Source 将实际转封装任务登记一次，等转封装及可选发布离开原任务后才结清；取消请求不等于已结束。已完成的文件复用与后续 AV metadata 读取不进入该 WebM 屏障。Host 还等待已接纳 preparation 队列尾 fence。
- GPU、AV borrower、文件租约及 PNG 导出有不同终态。不能用窗口关闭、cache.remove、GPU completed 或进程 RSS 代替所有资源释放。

[SurfaceTeardown](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+SurfaceTeardown.swift)、[Shutdown](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperSession+Shutdown.swift)与[Host 退役](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Activation.swift)是退出入口。资源计费归[资源合同](scene-resource-admission.md)，观察与截图归[诊断合同](gpu-stage-timestamp-diagnostics.md)。

<a id="changes"></a>
## 修改边界

外部输入在实际入口校验一次；内部传确定类型。必要的异步请求、来源 revision、publication 和 GPU 使用期只在真实消费边界确认，失败不扩大到无关层或会话。新增状态、抽象或检查须指出具体消费者和会发生的错误，替换后同批撤旧字段/API/重复计算。

只以当前源码和可复现行为说明现况。缺少测试不等于已发现缺陷；构建、路由命中、非黑或少量样本不证明全能力。后续工作从[开放队列](../roadmap/scene-open-breakpoint-queue.md)进入，性能归因使用[测量方法](../roadmap/performance-convergence-card.md)。

### 多纹理图像源和图层重建

图像源由原材质模板决定槽位。常用布局保留八槽，使用额外采样器时按声明延伸至十槽。资源需求、就绪位、变体键和帧绑定沿用同一布局。纹理编号独立于 uniform buffer，扩展不能改变既有颜色标记的含义。超范围引用仅拒绝所在材质。存在用户纹理时，源尺寸和 UV 取自同帧实际优先使用的候选，原始资产继续作为未选择时的默认值。材质完成后只发布一次，不允许基础纹理覆盖结果。以默认与自定义纹理切换、高槽位实际采样、原图与效果回归为验收依据。

未共享、无边距且覆盖整张纹理的普通四边形源材质按图层绘制尺寸栅格化，发布时同步更新有效采样范围。程序生成图像同样由图层决定输出尺寸。

骨骼源材质按顶点接口选择输入。资源准备在发布图像尺寸时一并交付可求值骨架的骨骼数量，材质编译据此设置 `SKINNING` 和 `BONECOUNT`，使作者定义的条件分支和实际绑定一致。声明蒙皮矩阵的顶点程序读取求值器已有的绑定点、归一化权重、骨骼索引和本帧矩阵，不能把已变形的位置再交给作者蒙皮。普通位置输入继续使用当帧蒙皮顶点。两者读取位置时都按网格 UV 写入图集，由终端网格施加一次姿态。只用 UV 构造位置的网格保留作者顶点投影，直接输出整层，透明网格重叠处按声明的混合方式写入，合成时跳过第二次网格变形。后者在仅由脚本控制且无挂点、裁剪或边界跟踪时复用静态顶点，按需只更新矩阵，不重算全部顶点。网格与四顶点着色器的输入和缓存键独立。

采样用途由有效读取消费决定，隐藏的材质槽仍可提供数据。效果的普通隐藏零槽没有显式绑定时，优先读取本层上一阶段的画面，保留有独立用途的默认资源和显式目标。系统媒体的当前和上一张封面依各自可用状态绑定。跨帧状态对可继续接下游颜色处理，后续节点不得覆盖保留目标。

普通透明图像材质按实际使用的 uniform 供值。未声明图层颜色的着色器仍可输出自己的采样结果。脚本按模型重建图像时可复用已准备的静态采样程序。读取逐层颜色、几何的程序按当前图层分别绘制，仅共享编译结果。不得借用已删除层的动态属性或 framebuffer。

通过原始配置移除后重建的视频图层应保留原有绘制位置，避免背景盖住其余文字。沿用原 VM 排序事务和最终拓扑投影，独立创建仍追加，脚本显式排序优先。由重建与普通创建的相邻反例验证。
