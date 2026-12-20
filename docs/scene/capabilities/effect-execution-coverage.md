# Effect 与组合层执行

<!-- document-role: current-state -->

<a id="execution"></a>
## 当前执行方式

definition/material/shader 进入共享准备链，GraphExecutor 按作者顺序编码，由唯一 compositor 输出。以实际执行和终图核验效果，名称仅作作者分类。

| 类别 | 当前共同消费 | 需要分别证明 |
|---|---|---|
| 动画、Pulse、Shake、Spin 等 | typed 参数、时间、UV/顶点与原材质 Program | 参数来源、坐标域、起点与所有动态组合 |
| Blur、Bloom、放射与多 pass | 原 target、source/previous 输入及有序图 | 工作尺寸、颜色/alpha、history 与末合成 |
| 交互、水波与扭曲 | 原 pointer/world/camera、采样与 Program | 输入命中、持续手势、依赖与真实输出几何 |
| 颜色、叠加与 mask | typed sampler purpose、颜色表示及 blend | 独立信号、数据通道、输出 alpha 与未支持表达 |
| 生成、光线、Fluid 等 | 已准入作者 Program、source carrier 或共享图 | 多输入、前后背景、反馈及官方同状态画面 |

材质和采样归[Shader/Graph](render-graph-shader-coverage.md)，共享 runtime、时钟和资源。

<a id="composition"></a>
## Composition、背景与依赖

固定 parent 分组在 topology 准备边界形成成员与执行顺序，当前 visibility 只门控真实消费。组根按作者位置合成，child 不在组外重复绘制。`copybackground` 缺省/true 取准备好的作者背景截点，false 从透明源开始。现行常规路径取当时 enclosing 背景；下文的父组透视设计区分读取截点与组内写入。

成员接纳以实际绘制所需的投影与输入为边界，不按类型许可名单。 模型局部接线与原深度域见[模型局部合成](advanced-object-coverage.md#model-subtree-raster)。无 draw 的变换、相机元数据、声音和全局灯光成员保留完整 parent 闭包、作者顺序与显隐，由原 owner 消费；不要求它们产生颜色源。image/solid/text、particle、direct-draw quad、可见 SpotLight 与模型沿各自原 world/frame 消费者进入组 raster 与唯一 compositor；不新增容器 renderer 或资源/状态 owner。


<a id="source-free-quad"></a>
### 无原始图层源的 quad

quad 由已编译 launch envelope 的完整准备结果、实际 sampler 与 graph 输入决定可执行性；`DIRECTDRAW` 只选择作者 shader 分支。已具 typed 用途的显式资产位于 slot0 与其他 slot 使用同一 TextureResolver/Program/PassEncoder，不因编号0推定它读取图层源。真实 implicit framebuffer、graph alias/candidate 或 graph binding 仍需自身供货合同；缺资源、未准备或需要不存在的图层源时只拒受影响输出，不能将透明初始化冒充 source。

父层由原 hierarchy/world frame、direct-draw output geometry、nearest group raster 与唯一 compositor 消费，不是独立许可。结构接纳保 parent 闭包、成员/依赖与实际 source 约束，Host 仍须取得该 quad 已准备的 transparentDirectDraw capability/material 才发布显隐消费者。初始隐藏沿原准备与 activation 链恢复；显隐更新保原原子事务、window/Surface 与当前输入状态。移除 parentID=nil 和 sampler slot0 的整类限制，不增加 owner、许可表、缓存、资源副本或普通帧检查。

验收分别核真实 prepared slot0/其他slot资产与隐式graph反例，再以完整App验证嵌套/非均匀父变换、初始关闭后启用/再次关闭、改名、实际采样颜色与健康peer。截图须匹配原capture/CB/Surface/seal/GPU和该quad→组source→父Program→main的实际消费。已有可见父层quad与独立作者作为相邻回归；结构/prepare通过不代GPU或逐像素结果。

嵌套组与 named provider 沿原 pool、reservation、typed dependency 和 pin 工作。隐藏 provider 仍可能被活 consumer 使用，不能因不可见清除其准备或发布。跨 consumer 的背景 prefix 依赖与独立 prepass 不是同一语义。
准备计划重建时，依赖就绪的层按最早作者位置出队；刚解除阻塞的早序层仍可先于已等待的晚序层。同截点的供货保依赖序，重复槽位只计一条依赖；上帧供货、局部排除及主合成顺序不变。

Utility 在原触发点执行一次。帧预检只为同一捕获计划中的 utility 预约图事务；当前无执行入口时跳过该层，让健康层继续。seal 仍要求已预约事务确实消费。可见输出继续主合成，隐藏输出只供 named consumer。[资源与 ticket](render-graph-shader-coverage.md#named-input-ownership)仍归原 compositor。

有可见 Project 背景捕获时继续保留既有容量检查；无可见层不查捕获计划。单项 utility 仍执行原准入检查，接纳时直接交原数组，多个按原序过滤。材质资格、截点与合成顺序不变。已准入的执行层 ID 由不可变材质能力目录一次提取，帧只按当前显隐和可用性投影；不会把隐藏 provider、拒绝层或跨代 claim 混入。

无 child 的 captured-main source Program 在帧顺序中的当前层截点捕获并编码，读取同一 attachment 上已提交的颜色。source capture MVP 与最终 output MVP 分开；透视、深度、passthrough 和带依赖 utility 的支持范围由原 SourceRoute/Camera/Dependency owner 决定。声明依赖与实际来源的区分见[Framebuffer 来源合同](render-graph-shader-coverage.md#framebuffer-source-declarations)。

源码：[Composition runtime](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneUtilityLayerRuntimePlan.swift)、[Dependency runtime](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Dependencies/SceneDependencyFrameRuntime.swift)、[Graph composition](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneResolvedMaterialGraphComposition.swift)。

<a id="fullscreen-ordered-prefix"></a>
### Fullscreen 与连续直属子层

顶级正交 Fullscreen 的根和直属平面子层形成连续作者块时，效果读取该块末尾现存的主画布。前序画面与可见子层已经写入，后置兄弟仍按作者顺序继续。普通子层沿自身 transform、视频、材质及显隐路径各绘一次。取源以块末作者节点为截点，末节点隐藏仍执行该截点。

`SourceRoute` 在准备时验证层级及截点，依赖计划和编码共用原 trigger。一次准备中的多个 utility 共用经核对的作者顺序、实际子层数和层身份索引；显隐准备对同一候选只验证一次祖先／子树，再取有权准备的层。无子 utility 的局部准入不受无关身份错误连坐；组、截点、回放各自的拒绝边界不变。已准备的无子满屏图可在自身作者位把同帧 graph-final 供给后置 Program 的实际主具名槽。来源沿原捕获、发布和 pin，只执行一次，主合成不动。后置来源不能提前捕获，缺供货走局部前值。根的显隐与 stage 开关决定当前需供哪些槽，旧 utility 几何、组层级及前缀选择保持各自合同。

块顺序用前序、直属、后绘色标和隐藏末节点验收。具名输入用两个不同作者截点、两路颜色、关闭一段及前向反例核图尾供货和实际 GPU 合成；以原包同窗开关及独立作者复验。

<a id="perspective-composition-prefix"></a>
### Composition 透视与嵌套背景

无子层背景 Composition 以同一世界卡片取样及回绘。父层供 TRS，具名依赖供 Program，均不限制透视。正交场景以平面 VP 取背景，再消费作者或脚本的透视值回绘一次。随父或消费具名输入的原平面捕获保已声明的局部工作尺寸，独立回绘沿用投影尺寸。有成员、透明源及专用 framebuffer 保原路径。

原生透视下，截取与回绘共用世界卡片与相机，显式平面值走平面，透视按投影像素预算。卡片的 W 变化时以齐次投影采样主图，正对时沿仿射。验收同媒体的斜封面、显式平面和改名，保同源顺序与尺寸，并验独立作者。3455121165/296 的原生截取也看实际 Program 与钟下音条。

开启 `transparentsorting` 时，原生主画布以可见、无父子层及具名供需、有独立 captured-main Program 的 Composition 为背景截点。同区间独立不透明透视模型整次移到首截点前，保相对顺序并写原颜色和深度。全部部件须 alpha=1、普通混合、测试及写入深度。可跨原生深度测试的图像、文字、独立局部回绘的 solid，以及无折射、不写深度的 additive 粒子。区间首截点前粒子仍先于这些模型，之后的粒子可读提前写入的深度。具名依赖、其它主色读取、分组及未资格终端分界。聚光只有实际可绘时才截断不透明前缀，判定同[聚光计划](advanced-object-coverage.md#spot-light-frame)。Composition 单次截取、原 Program 和单次回绘。关排序保作者顺序，文字与 Composition 的深度政策独立。

原 Frame 排序输出同一顺序给必需深度前缀、命名准备和实际编码。验证排序开关及独立实体前移后的真实采样和终图音条、保留其它背景截点和非写深度模型，并以本机原作者与已冻结官版见证裁定。较近实体对 Composition 终端的遮挡规则另需画面对照。

具备实际正交画布和局部尺寸的顶层分组 composition 可接收作者透视值。首屏材质准备后的 SourceRoute 由 LaunchFrameSchema 共享给 Script 和 RuntimePlanner。直接子组的可见特效须有已准备的 Program。无特效的有成员子组复用局部回绘，有自身 Program 的空成员卡片仍在外组内取样。两者并存时，前者读取进入外组前的背景，避免叠入先画出的同级特效。含复制背景的内组要求外组复制开启。保留 native-camera、有成员 passthrough 和缺少所需 Program 的原路径。

- 原 CameraFrame 以平面 VP 构建局部源逆映射，保各组 world TRS 与 extent。子图、内组 Program 和 tail 写最近的组 attachment。外组在作者位置用 output VP 回绘一次，无 FX 的根用既有局部回绘。
- 内组复制读进入外组前的场景前缀。原组顺序使该前缀在外根回绘前仍由主目标持有，复用原局部采样。显式 false 保透明初始化。准备结果选择读附件，最近的组附件继续负责写入。
- 原组资源 pin 与局部失败边界继续处理源、几何及 Program 失败。拓扑 revision 改变时重算实际 source，Script 沿启动资格接受作者根写入。现有证据覆盖[官版背景色标](runtime-evidence-current.md#nested-copy-official)和[原样本交互及本机回绘](runtime-evidence-current.md#group-perspective-author)。成员删除后再写透视、更深嵌套、动态子透视及完整官版倾斜矩阵待各自验证。

<a id="project-subtree-source"></a>
### Project 子树来源

Project 的后代沿原 utility 组来源、执行顺序和合成职责接入。根之前的 enclosing 背景与该根的后代共同进入父级 effect；数组中位于根之后的无关层保持后置。省略 `copybackground` 的 project 保留背景输入，显式值仍由作者选择。官方有界观察仅涵盖顶层、可见、满画布、正交、identity 变换及省略 object config 的输入；stock model 的 passthrough/autosize 元数据本身不能证明来源截点或覆盖其他组合。

`SourceRoute` 在原准备边界选择来源并保 parent 闭包；`RuntimePlanner` 把同一成员集交给既有组排序与 capture 计划。`CaptureGeometry` 消费实际组源的局部 extent 或 enclosing viewport，`GroupFrameRuntime/MainPass` 负责原 target、背景复制和成员栅格；父 Program 读取这一来源，唯一 compositor 在根位置输出。资源、clock、粒子模拟、named publication 和 GPU pin 继续由各自原 owner 持有，普通帧不重新判断子树资格。Project 的 childless 绘制与 fullscreen 的来源职责分别保留。

来源、预约或 Program 失败沿原组的局部失败与输出释放处理，健康后继继续；模型沿[原 pass 深度与局部投影](advanced-object-coverage.md#model-subtree-raster)执行；SpotLight 的帧合同见[可见光锥](advanced-object-coverage.md#spot-light-frame)。验收同时核背景、跨色底 child、中间非 child 与后置遮挡的真实像素，再核改名、静态 effect-off、无效果与背景字段反例；作者雨层须闭合粒子目标→父来源→mask Program→末合成，独立样本保相邻能力。动态显隐准备范围归[开放问题](../roadmap/scene-open-breakpoint-queue.md)，官方 hidden、named、嵌套、TRS、显式配置及 REFRACT 数学继续保持各自资格，不能由本观察外推。

<a id="particle-subtree-raster"></a>
### 粒子子树栅格合同

成员粒子进入作者指定的 composition source，父级 Program 消费该 source，并由原 compositor 输出一次。实际 pass 的栅格映射由原 MainPass 提供；没有独立容器 renderer、相机、模拟器、资源池、快照或准入认证状态。

- canonical camera VP、viewport、world/model 与 basis 继续决定粒子、SpriteTrail/RopeTrail 的几何和连接。不能把局部 target 像素尺寸代入拖尾的屏幕垂线解算；非均匀画布或物理尺寸缩减会改变该度量。
- MainPass 的既有 world-clip → source-clip 映射提供齐次归一后的 X/Y 两行。ParticleLayerUniforms 在原字段之后携带这两行；vertex 先完成原几何，再从同一个原 clip 计算目标 XY，保留原 Z/W。主画面和 viewport source 使用 identity，两行不产生另一个矩阵或状态 owner。局部组保持自身粒子的深度关系，最终组仍作为一个平面回绘。
- REFRACT 保留既有 normal 解包、原 screen tangent 排列与全局 screen-UV amount 语义；同两行给出 UV 位移映射 `[[X.x, -X.y], [-Y.x, Y.y]]`，不能归一化后丢失尺寸或镜像。实际 attachment 的 extent 继续只供 depth、snapshot、fragment 背景采样和分配使用。官方 composition 内 amount 单位尚未取得有效对照；该内部一致性合同不能冒称官方像素一致。
- 此两行合同消费 affine 的局部画布映射；任意 projective composition 并未由 authored orthographic 条件自动获得资格。MDL Rig 与 Attachment reader 已按 affine 合同接纳的四项 W 行容差在各自原解析入口规范为 `[0,0,0,1]`，其余十二项不变；bind、旧版 reference 和 attachment 沿原 world 链传递严格 affine 值。容差外仍由原格式入口拒绝，实际动态非法 pose 仍归原 Puppet owner，内部不重新认证同一输入或夹取已组合的 skin 矩阵。
- SourceRoute 的粒子与模型成员由已接通的实际消费者处理；可见 spotlight 按[原帧消费合同](advanced-object-coverage.md#spot-light-frame)接入。已能准备 source 的 composition，初始关闭的 effect 沿同一 source/hierarchy 保留 stage，typed 开关启用既有 Program。依赖/provider 仍由其原所有权约束决定。

验收覆盖实际 production vertex 的非对称旋转/剪切/镜像、原 Z/W 与近远深度、非均匀拖尾及 REFRACT 正控/零强度/零遮罩；区分 authored canvas 与物理 allocation 尺寸，并保留无组的相邻行为。真实作者需核 source capture、成员实际目标、父级执行与末合成及画面，不能仅凭 route 或非黑通过；startup-inactive 的启用、隐藏/失败组与 peer 不泄漏另验。无法取得源/target 的情况沿原最小组降级和 pin 终态，不新增整体拒绝。

<a id="fallback"></a>
## 局部失败与显示权

- 普通 effect 视觉失败在已证明安全的边界保 previous-current/graph-final；错误来源、epoch、资源或 ABI 拒绝最小不安全单元，不能吞掉后继续读取陈旧资源。
- 未取得 effect 执行权时，合法静态 source 可由原 draw-only 降级绘制。绘制权与 named/publication 权分开，不能把 base source 冒称 effect 输出供其他层使用。 此旁路统一判断当前可见 effect 的 coverage 并复用已验证的 source sample。四角都在 viewport 内仍检查面积，但无须裁剪；越界仍走原裁剪后判断。
- alpha 脚本由真实 scalar VM owner 发布 typed 值，Timeline 与用户属性沿同一 resolver。准备期未取得 alpha 值 owner 时，只释放无 owner 的显示压制并保作者值，不运行另一套脚本文本解释器，不强制改 visible。
- bad return、异常或预算失败不以错误值覆盖已有健康 current；其他 owner 继续。JS heap 中已经发生的 shared 写入不能被宣称撤回。
- effect visibility 是 prepared activation 的消费者。已准备安全图可热切，未准备或不支持目标保原重建/拒绝边界；多节点 history 重新启用的首帧仍需独立资格。
- 保留背景 RGB 的文字 source 若在首阶段编码前被停用，或因 library、pipeline、局部视觉失败走旁路，先恢复普通字形 source，再绑定原 passthrough。input publication、generation 与颜色表示随同恢复，避免背景泄漏或末端重复合成。后续阶段不重取场景背景。

源码：[Source passthrough](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Composition/SceneLayerSourcePassthroughPlan.swift)、[effect activation](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialGraphExecutor+Preparation.swift)。

<a id="limits"></a>
## 明确限制

任意复杂 dependency/copy-background 前后关系、全部 passthrough/native perspective utility、跨 pass Combined、所有 Fluid/反馈和所有官方效果像素均未覆盖。现有条件或 profile 只限定其本身的能力，不能因名字相同复用未证明的数学。

新增输入沿原 generic preparation、typed binding、target、camera 和 compositor 扩展；先取得可区分正反例，再决定是缺能力、错误输入还是观测问题。开放项及下一资格见[队列](../roadmap/scene-open-breakpoint-queue.md)。
