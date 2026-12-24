# Scene 准备、启动与缓存

<!-- document-role: stable-contract -->

当前执行 owner 归[总架构](runtime-architecture.md)。本文维护准备工作、候选就绪、缓存和诊断的边界，不维护阶段成绩或任务顺序。

<a id="entry"></a>
## 入口与请求

详情展示只读已有项目元数据。属性入口由原 preparation owner 异步准备；不能为了详情摘要、控件可达性或诊断隐式解析完整 Scene、遍历资源、编译 shader 或创建 pipeline。

App 保产品意图和读取租约；Host 持 request identity、取消 token、准备阶段及 active/candidate Session。新请求 newer-wins，过期结果在接触窗口、publication 或持久配置前退出。普通属性值变化走 typed 更新，只有真实资源/结构变化才重准备对应单元。

资源来源以当前 root、entry、managed generation/storage identity 解析。入库 receipt 证明下载/发布当时完成，不是日后播放许可；启动不复制整库、升级库版本或重新认证全部目录。删除、取消、来源 revision 和实际读取权限仍在原 owner 检查。

源码：[Host 请求与准备](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+Launch.swift)、[SceneRuntimeModel](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Frame/SceneRuntimeModel.swift)、[ResourceView](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Assets/SceneResourceView.swift)。

<a id="preparation"></a>
## 准备与接管

```text
捕获当前输入和来源租约
  → 后台 ModelBuilder / 资源解析 / typed definitions
  → graph admission / Template / Variant / Program
  → 资源解码上传、设备 warmup、Timeline / QuickJS 构造
  → PreparedLaunch
  → 主线程 Session 接管 Context 与 VM 线程
  → 建立 Surface、准备首帧、GPU 完成
  → candidatePrepared / commit / presented / finalize
```

准备只覆盖当前实际需求及已注册创建模板；隐藏不等于没有资源消费者。`DeferredBaseImages`利用现有 named 引用/潜在引用和模型需求，预备可能被采样的隐藏 source；这只提供资源，不授予 graph 执行或 publication 资格。无需求的 dormant 图片可按原 deferred owner 后台准备。

Release 启动只向 Surface 传同一描述符的已验证 X-Ray stage 身份，不构造或保留逐效果诊断目录。原有能力准入、stock 来源与内容核验、依赖图和后加屏读取不变；Debug 继续生成原顺序的逐 stage／运行归属报告与证据。

一个已准入 stage product 的 graph/effect/node/binding 范围由原 Catalog 准备一次，Template 只消费对应节点；不在每 material 重建整图 universe。取消 callback 在批开始和每项入场前检查，抛出原取消错误，不翻译成资源缺失或缓存失败。已进入且仍有消费者的共享 flight 不因单个请求撤销。

同一次 RenderDescriptor 准备中，静态模型材质编译器按唯一解析的 shader contract 和完整 authored combos 共用 uniform 接口证明，包含确定无法证明的结果。每个材质继续独立读取自身常量、属性、缺省值和 slot 0；每项取消边界照常执行。证明表只在本次描述符构造期间存活，无跨请求状态或额外资源读取。验收比较真实场景的材质绑定、首个 GPU 完成和 Ready 时间，覆盖同接口不同作者值、不同合同、冲突和失败回退。

冷粒子供货先确认描述符有可接纳的粒子根，没有消费根时不投影全场材质或读取灯光准备；原加载入口及取消边界保持。需要准备的隐藏根仍按原可见性资格与作者顺序加载，已准备定义及每屏启动也保原索引、设备和实例归属。

作者材质全部选定并保持原排序后，AssetCatalog 只生成一次原始 shader 引用清单。合同加载、描述符和显式调试诊断共用同一只读值；逐材质引用、规范化、资源来源优先级、读取取消和缺失诊断仍沿原链。保留原拼写和本地排序，不以已解析合同的规范名代替作者引用，也不新增跨作品缓存。

普通图像底材质证明在同一次准备按原规范路径分组图层、模型链接、材质 pass 与 shader contract，不再逐模型重扫。保持排序后的模型顺序、各组作者顺序、首个图层上下文和多义匹配拒绝；索引只用于候选路由，原值、接口证明与缓存不变。

RuntimeModel 生成、Host 启动准备与工坊属性上下文分别从本阶段同一不可变 SceneDocument 构造一次作者材质实例索引，交本阶段原有准入与绑定消费者复用。原作者值、安装顺序、资源检查和各消费者的退回策略不变；索引不随 Session、返回模型或属性上下文保存。

Scene entry 一次解析保留作者原文和值投影。通过同一原文数组位置共享已转换的对象、效果与 Pass；原始数组形状不匹配或对应值未解析时仍走原分支。重复对象 ID 保留排序后的拒绝信息，在组装整份原文前拒绝。属性替换、资源引用顺序、原字节证据和真实首呈条件不变。

构造 RenderDescriptor 时，作者对象继续由原数组持有。一次遍历校验 ID 并建立父层查找下标、根层和绘制顺序；子层 ID 仍按原数值顺序排序。附件、帧缓冲来源与普通图片 MIP 仍读取同一作者父链。索引不进入描述符或普通帧，不改变缺父、重复或循环时的原路径。

同一冷描述符根据原作者行同时判定默认 2D 相机归属和 General 缩放是否应退出；不再复制全场图层的相机路径与配置。作者原始声明（包括不受支持或缺字段的值）与已解析路径仍分别判定；只有同一行满足唯一性和原路径资格才可接管。镜头原点、Timeline、脚本及实际帧继续沿原消费端。

作者原文转换可直接进入已确认的 Swift 字典/数组和 Foundation 容器，无需先尝试标量桥接。容器递归仍保原键、数组顺序和值形状；布尔、数值、未知类型及无法转换的分支使用原检查。不改变 JSON 解析入口、资源事实或渲染接管。

QuickJS 首次安装层目录把同次描述符的有序作者初始配置 JSON 同时用于目录签名和 C 端逐层注册；写完即释放临时副本。帧 schema 只在确证借同一已安装的图层缓冲及相机签名条件时沿用原签名；未证明一致则按实际描述符走原完整签名比较。无 VM 不生成 token，始终保原 Swift/C 目录安装与资源准入，不缓存跨候选配置。该准备段不代表 GPU 完成或首帧呈现。

Scalar owner 冷构造用一次结构投影同时确定候选与回调作者顺序。重复的有效候选仍全部拒绝；若同目标仅有一条属性输入有效，顺序仍以最后一条结构有效声明为准。Puppet 动画层保同一 ID 唯一性检查，不先复制匹配数组。脚本加载预算、失败后重建、原 C handle 归属与普通帧不变。

C 层目录收齐后，大目录用一次性排序索引确认作者身份唯一、父层存在；错误仍按作者槽位顺序报告，同槽先报告重复身份。小目录和临时分配失败均沿原扫描路径。索引只活在本次校验，不重排已注册层，不改变准入预算或 GPU/首帧就绪条件。 作者特效表仍逐层执行原准入；最多 16,384 项的域内预算只累计已经成功安装的作者表，不重扫先前层；空表、失败及动态层不消耗该预算。

设备资源任务、上传队列和 GPU warmup 是原准备链的一部分；首 Surface 仍有必要的实例装配。准备线程转交前不得继续访问已接管 VM。实际首帧/候选协议归[daemon 合同](scene-runtime-daemon-contract.md#candidate)。

视频声明、AV readyToPlay 或 metadata 就绪不等于首帧。每 Surface 的选中视频须取得完整 publication；当前缺失可 deferred，不能借旧源或占位帧宣布候选 ready。可见视频切换保原有界呈现等待，隐藏消费者仍需要真实资源。 首次视频元数据和预取帧的等待只借用原设备、作品身份和既定脚本域，不借整个场景准备上下文。取消仍等实际 Source 返回，迟到结果不能启动旧驱动或覆盖当前源。细节归[视频合同](../capabilities/material-video-assets.md)。

localStorage 沿同一 Session：实际 QuickJS scalar/vector/string/cursor 实例构造成功后、configure 前显式准备；零实例不读。作者 top-level 不提前获得 storage；init/事件前已准备。普通帧 read/apply/begin 只消费内存，激活合并前任最新 envelope，写入沿原 PersistenceCoordinator 后台合并，不在首个帧 getter 同步打开 JSON。

<a id="scene-script-storage-reset"></a>
**恢复默认。** 作品属性的恢复动作还清除该作品的 SceneScript 持久内容，覆盖全局和全部屏幕作用域。使用原按作品区分的 envelope 文件。Scene daemon 正在使用时，清除通过现有命令通道到实际写入 owner；无在途 daemon 时，冷态直接使用同一存储入口。退役中等待原子进程退出后重新判断写入 owner。

同作品候选正在准备时，在原候选终态后清除，保留其产品票据和首呈事务。清除与原持久写入串行，等待已取出的旧快照完成后清掉磁盘文件及待写旧快照。清除成功后，现有作品会话可以继续显示和使用自己的内存值，退出该作品的存储发布及候选合并。用已提交的同作品意图和已恢复的属性走原候选启动链，新脚本 init 读取空存储；若清除发生期间已选了另一作品，保留其选择。文件不存在且活动存储为空时无需重建。存储清除失败保留本机文件及当前会话，并沿恢复面板报告。

实测复用 3601964477 的真实 Day 层。覆盖拖动、复位后的首呈与再次拖动，以及另一作品和冷重开的独立存储。原存储事务门覆盖在途写、旧会话移交、无文件和写失败；作者 init 可在复位后写入自己的默认数据。 [Wallpaper Engine 的恢复约定](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILocalStorage.html)

<a id="cache"></a>
## 缓存是可选加速

| 产物 | 原 owner | 采用边界 |
|---|---|---|
| Shader preparation | `SceneAuthoredShaderPreparation` | accepted prepared Program；完整可选持久 store 交 utility |
| Frontend Program | `SceneAuthoredShaderFrontend` | 内存发布/flight 分享同步；hash、编码、目录、prune、写盘交 utility |
| Material demand / Variant analysis | 各自 persistent cache | 当前需求/分析值直接采用；可选 store 不阻塞调用者 |
| Generic shader artifact / analysis | `SceneResolvedMaterialGenericShaderArtifactCache`及原 coordination | Compiler 同次 typed artifact 经 makeProgram 采用；encodedData/analysis 后台发布 |
| MTLLibrary / PSO | 原 repository / PassEncoder | 准备阶段 warmup，帧查询已准备正/负结果 |
| Metal binary archive | `SceneResolvedMaterialPipelineBinaryArchive` | 成功 PSO 先返回；archive add/serialize/替换/prune 交 utility |

Graph 的启动 PSO 请求直接追加到一个按原层、材质身份、变体、目标格式与角色顺序排列的计划列表；每个材质的诊断身份只计算一次。保留原普通/附件读取/终端/多采样分别准入，缺失资格不生成请求。PassEncoder 仍沿原完整编译键选代表、预热及发布正负结果，默认设备、缓存和普通帧行为未变。

独立 alpha 载体、信号合成及只读 alpha 的变体准入共用同一八槽覆盖扫描；保全局重复槽拒绝、有效边界与实际绑定要求。非常规槽不能代替被要求槽，仍记录其重复与否，不掩盖旧拒绝。

命中只复用当前 identity 对应的完整结果。缺失、损坏、超额或不可写均作 miss/跳过可选存储，沿原读取与编译链恢复；不能撤销本次已成功 Program。真实 compiler、ABI 或资源失败仍保持 typed 局部失败。

缓存身份包含实际 source graph 内容、combo、可选资源 readiness/format、render contract 和规则/工具身份。源图摘要在 contract 构造/解码入口形成一次，普通帧不哈希。构建生成的 `SceneShaderCacheIdentity.json`提供语义/工具指纹；进程只读一次小型资源，缺坏时使用进程私有身份继续编译，不运行时扫描源码或 hash 整个 App。

同一消费合同使用既有single-flight；磁盘miss在原受控工作内再查后编译。AuthoredShaderPreparation保留accepted、rejected和notApplicable的有界完成结果，避免同一坏变体反复消耗准备CPU；通用shader resolution只保accepted，compiler失败只在本次flight分享，允许后续修复后重试。各完成缓存按原额度淘汰；单条足够时直接找最近最少使用者，仅多条驱逐仍按原访问顺序排序。超额结果仍交当前消费者。驱逐只移缓存引用，不能清 active/candidate/in-flight 所持产物，也不新增 stop 清全局 cache。

Frontend 与 Preparation 的目录淘汰共用一次取修改时间的路径；原私有目录、可见项范围、保留量、首次清理时机及后台写入不变。

artifact 的 2 MiB 文件预算不等于合法编译产物上限；实际工具输出 16 MiB、MSL/ABI 与资源边界仍由 compiler/makeProgram 控制。可选 publisher 独立创建合法自定义根和版本目录，不依赖另一任务先建目录；读入口不创建。没有生产 flush、待发布镜像或第二缓存 owner。

CPU cache 命中不等于 device resources 或首帧就绪。设备/OS/附件身份和实际 GPU 使用期独立；每屏 encoder token/reset、target/history 不因共享不可变 PSO 而共享。

源码：[指纹](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderContract/SceneShaderCacheIdentity.swift)、[generic artifact](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialGenericShaderArtifactCache.swift)、[Frontend](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderFrontend/SceneAuthoredShaderFrontend.swift)、[准备缓存](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderPreparation/SceneAuthoredShaderPreparation.swift)、[需求缓存](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneMaterialDemandAnalysisPersistentCache.swift)、[Variant cache](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialVariantAnalysisCache.swift)、[archive](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialPipelineBinaryArchive.swift)。

<a id="failure"></a>
## 失败、进度与退出

进度只报告实际准备阶段，不伪造百分比；accepted、prepared、GPU completed 与 presented 分开。取消保当前有效壁纸，晚结果不覆盖新请求；合作取消不能承诺抢占单次 OS I/O、解析或工具调用。

可选资源失败只影响真实消费者。shader 注释、宏、binding 和后端活动接口的规则归[shader 合同](../capabilities/render-graph-shader-coverage.md)，不在启动层再证明或放宽。缓存、诊断和过往摘要不授予播放资格。

Host 停止还需等待已接纳 preparation 队列尾 fence；没有 Session 也不能提前报告资源释放。Session 关闭和 CPU/GPU 排空归[总架构](runtime-architecture.md#threads)。

<a id="diagnostics"></a>
开发诊断从显式 DEBUG runner、CLI、telemetry 或截图入口进入，不借详情保另一条准备链。统计、完整报告和 GPU 观察不得参与产品接纳；真正请求 identity、错误、资源预算和 drain 仍执行。Timeline 的选层观测只读已准备绑定与实际 FrameContext，不调用 compile/values/apply 或改变 snapshot。配置与输出预算以 Diagnostics 实现为准，详情见[观察合同](gpu-stage-timestamp-diagnostics.md)。
