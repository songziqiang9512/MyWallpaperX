# Scene 资源计费与使用期

<!-- document-role: stable-contract -->

<a id="budget"></a>
## 总额与原 owner

`SceneResourceBudget.shared`是进程内应用可控 Scene resident allocation 的总准入账。Surface pool、粒子 buffer、decode cache 与 active/candidate/retiring 共同占用；本地 cache/pool 上限是子约束，不是另一总额或资源 identity。

当前默认总额取 Metal recommended working set 的四分之一、封顶 3 GiB；没有建议值时为 512 MiB。decoded 驻留另限总额四分之一。策略源为[SceneResourceBudget](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneResourceBudget.swift)，它不是 RSS、OS OOM 或框架全部内存保证。

计费不包含全部 VM/解析对象、解码瞬态、AV/driver/pipeline 私有内存或 CAMetalLayer drawable。报告必须区分应用计费、pool resident、实际对象、进程 footprint 与系统驻留。 调试构建沿 Scene daemon 原 1 Hz 统计发当前 PID、活动/候选/回滚备用/退役会话数、应用总账/解码子账、渲染目标池字节数。对同一对象按活动、候选、备用、退役优先级去重；解码是总账子项；目标池和 Metal 是不同口径，不能与总账相加推算真实驻留。没有 Surface 时另标 Metal 采样缺失，不能把旧 GPU 字段的 0 当作驱动已释放。强退役/退出权限不读取这些指标。重→轻对照须另采每个 PID 的 macOS physical footprint，区分已退役但驱动或分配器暂留、可重建缓存与仍有活资源。 直接以环境变量 `MWX_SCENE_MEMORY_EVIDENCE=1` 启动现役 Debug 可执行文件，从 App 终端按 PID/transport generation 读取 `MWX SCENE MEMORY`，同屏、同档采轻场景冷基线，再做重→轻至少三轮，记录首帧、+1/+5/+15/+35 秒与 Stop 后的样本；同时在「活动监视器」或 `footprint <PID>` 独立记录 App 与 Scene daemon，禁止用原预算数替代物理驻留。

<a id="allocation"></a>
## 分配与释放

GPU 入口以 Metal size/alignment 需求先预留，分配失败返还。租约附在实际资源对象，CPU owner 或 command buffer 仍持有时持续计费；最终对象释放才返还，不能在 stop/cache.remove 时提前退款。共享同一对象只记一次。

视频导入按 backing pixel buffer 计费；Metal view 同时保持 CV binding/backing，不能让退休帧随 Core Video cache 累积。decode cache 的原 lease 同时遵守父账和自身上限。loader 结束清可重建 CPU 缓存，不清仍被消费的 GPU texture。

预算拒绝沿原 allocation failure 拒最小不安全单元；不驱逐在途资源或停止健康屏。新候选不能就绪则保 active，退役期间旧/新会话仍一起计费。pool 内可复用 resident 不等于泄漏，history pin 与 submission pin 的使用期另由原 owner 管理。

源码：[texture/buffer 分配与预算入口](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneResourceBudget.swift)、[离屏池](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets/SceneOffscreenTexturePool.swift)、[allocation cache](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets/SceneOffscreenTextureAllocationCache.swift)。

<a id="depth-submission-order"></a>
### 深度与帧临时附件的提交时序

同MTLCommandQueue中，前驱已enqueue、后继仍pending且资源为直接绑定的tracked纹理时，可复用同尺寸临时附件；不依靠CPU等待，不恢复默认MSAA。依据[Metal资源同步](https://developer.apple.com/documentation/metal/resource-synchronization)与[命令缓冲顺序](https://developer.apple.com/documentation/metal/mtlcommandbuffer)。跨queue、未enqueue前驱、改尺寸和额外history/preparation/sceneColor持有不借此覆盖。

深度池保原pool/lease、三个物理slot及每CB独立预约，最多三个CB×三个slot记录；同CB不同pass仍隔离。取消/完成只释放自己的预约，退出每在途CB独占相同附件的旧条件。工厂和pass准入已确定format/sample/extent，不逐part重验；保真实CB/pass域与不可用租约结果，Frame/history/publication不迁移。

原frame scratch事务沿既有Entry/submission pin判断，`reserveFrameTextures`与`compositionTarget`共同消费，不加状态、缓存或预算owner。保同帧同key及untracked的原同CB许可；跨CB必须逐pin满足同queue已enqueue且实际纹理tracked，不按影图名字或样本选择。nil观察只复用无pin对象。队列事实沿一个Metal小谓词；`Context.accepts`仍为精确CB身份，不能放宽已准备资源/请求归属。compositionGroup独立入口尚未授此扩展。

验收先证旧跨CB副本，再核共享对象及各CB内编码的.75/.25或红/蓝原读回；补同CB、跨queue、未enqueue、untracked、取消/完成、容量和resize。现役graph/history与相机深度门保持，完整星环及独立作者保画面/排空，并以同场景实际pool/设备采样裁决。小载体或算术节省不能代完整App峰值、稳态、能耗；未获益就停止该候选，资源构成未知不作影图归因。

<a id="framebuffer-snapshot"></a>
## 背景快照容量

普通特殊混合与粒子折射复用原`SceneFramebufferSnapshot`，按真实目标的尺寸/format分配，再沿原顺序copy、采样与绘制。默认容量直接服从`makeSceneTexture`的全局实际分配计费，不另设固定默认子额度；显式调用者提供的`byteBudget`仍约束逻辑字节成本。缓存命中的尺寸/format不可变、实例设备与显式限额固定，直接复用，不重复计算已准入对象的成本。真实全局计费仍以设备size/alignment为准，逻辑统计不代总账。

`prepareCapacity`只准备容量，不编码背景或认领当前像素；命中也要执行原continuation。第二owner或continuation失败时恢复先前slot和统计，新旧在途对象沿原租约释放；不足只拒对应分配，不抬总额、不改变分辨率/格式或停止健康peer。每次capture仍读取该作者顺序截点的当前背景。

选择沿原分配链退掉重复默认限制，保全部采样/生命周期接口；ROI目前只减copy、驻留仍全尺寸。本决策不扩纹理原点、shader接口、多slot缓存或第二预算owner，也不认领驻留/带宽下降。验收用超过原默认额度的真实BGRA/HDR准备与capture、可见大目标混合像素、cache命中/全局不足/显式限额、双owner回滚及在途最终释放；达到能力与相邻像素合同后停止此切片。

<a id="source-readiness"></a>
## 来源、用途与准备

**启动纹理证据。** 作者材质编译取得的 TEX 格式前缀沿原来源与修订交给纹理准备，读取仍核同一文件或包条目。收据只由冷启动取走，不跟随实时材质目录。自动 MIP 原准备用到的精确来源集合在目录交给第一块屏、后加屏或检查前取走，只交给原启动计划；物理纹理、材质状态与实时 readiness 继续由原目录持有。不改变自动保原级、失败回退、包/文件选源或 GPU 租约。

逻辑 path/purpose identity 在[SceneTextureLookupIdentity](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneTextureLookupIdentity.swift)；物理解码、上传、Candidate 和 publication 留在各资源 owner。路径归一与资源访问在实际入口检查，内部不重复解析 identity。松散目录冷枚举在原索引内只准备一次根路径及相对名边界；子文件原有排序、属性取值、异常文件名回退与不完整收据保持。TEX 的 LZ4 同步消费快照已校验的输入区间，按原总账和精确输出长度接纳新 Data。后随条件记录按压缩输入的存储长度定位。普通根色预检沿原索引保存快照，包含高性能物理门内可投影的原始 RGBA。实际覆盖选级后解包所用级；精确消费者和需要原级的同源请求由原读取者展开完整链。声明映射无法索引时沿原完整读取。

**CPU BC 颜色规范化。** [单图 BC 上传](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneCompressedTextureUploader.swift)先核对所有已选作者 mip 的块字节数及裁剪前后的链尺寸，再分配原设备纹理；每次只解码、上传并释放一级 RGBA。裁剪只遍历输出可见块列，源行步幅保持原储存宽度。只有预乘色用途才原位处理独占 RGBA；BC1 仍跳过，BC2/3 仍使用与原始 RGBA 相同的舍入。未被选中的级、保通道的值、原生 BC、大图 GPU 规范化、资源准入和可见就绪边界均不变。合成 TEX 的 Linux 受控上传不代表 Metal、App 首帧或系统内存。

**内嵌 TEX 的两项头部事实。** 原准备 owner 始终读取 format-0 首 mip 的有效像素尺寸，供旧容器布局、图集和纹理选级。仅在原 JPEG／PNG 声明及物理 mip 表仍可能接纳时校验余级；逐级保实际格式与 ImageIO 显示尺寸，首个不匹配即失去完整链资格。加载、作者尾级、缓存及坏级回退继续消费原同一来源，不缓存额外探查表。

<a id="mp4-tex-snapshot"></a> **普通 MP4 TEX 的有效载荷。** 受管资源已完整读取并核定 revision。格式 0 的无附加元数据单图、单 mip、非体积、非精灵图条目中，未压缩 MP4 的记录恰到条目末尾时，容器读取保留快照的 Data 区间。其它未压缩 mip 保留独立 Data。外部文件可能映射原文件，仍复制剪出的载荷。解码缓存为所持整条快照计费，媒体写者只写有效区间。缓存沿原准备结束退役，材质媒体声明可沿既有使用期继续持该区间。实测归[工作卡](../../development/wallpaper-quality-work-card.md#scene-mp4-tex-snapshot-trial)。

<a id="authored-video-file"></a> **已完成的包媒体文件。** 已选包条目的当前 revision、私有目录实物、原预算和输出用途决定[媒体文件 owner](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Providers/SceneVideoOwnedFile.swift)上的弱命中。作者原 MP4 与可重封装 WebM 都在写者完成并关闭后发布成可独立读取的 MP4。 VP9 WebM 的 EBML/VP9 解析同步借用源字节，返回相对该 Data 视图的包范围；仍按原元素、时序和取消边界验证，重封装写者不借用跨解析寿命的指针。源快照保留独立用途。普通层可在解析载荷前租借；已准备的材质声明和动态供货沿原选源及准备边界借用同一文件。换版、跨目录或最后租约释放后重新物化。外部文件保留原请求范围。 [交叠期间的实测](../../development/wallpaper-quality-work-card.md#scene-mp4-owned-file-overlap)

格式明确的 2D RGBA8 mip 按宽高乘四的精确字节、原容器总额与设备上传资格接纳，覆盖超过通用单项上限的大图集。RGBA8 PNG 按像素与过滤行的实际解码容量接纳，zlib 从经校验的 IDAT 区间增量读取，省去输入副本和拼接缓冲。完整解包后，每行只分派一次原滤波器：连续行在像素结果重建，Adam7 稀疏行在相应解包区间重建后再散写，且每个 pass 重新起算上一行。保持区间、CRC、完整流、精确解码长度、透明像素 RGB 和 APNG 转交。原容器仍核对各级标记、尺寸和布局，只有实际选中的作者级才重建像素；不保留新的 TEX 快照、不改原生 BC 路线。用大尺寸原包、移除图集依赖的同域变体及额度、错误长度和坏流反例验证，画面结论以原样本 GPU 捕获为准。

[隐藏无效果根图](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperHost+DeferredBaseImages.swift)最终属性绑定计划没有任何条件指令时跳过启动延后扫描；其他情况继续由原有条件可见性准入判定，不据此扩大延后范围。粒子、属性初值、父链可见性及所有原来源检查保持不变。隐藏不代表无消费。现有 named/potential 引用和 static-model 需求参与 base source 准备；capture、可见绘制和 graph-final publication 仍需自己的实际资格。不以 visibility 代替资源消费者，也不因预备 source 就宣布 graph 可执行。

冷底材质 proof、mip 选级与延后资源各从现阶段描述符的同一槽位遍历取参与层或供货层。直接槽和潜在槽仍分开报告：效果隐藏不消除候选，非空 typed system/property 才允许潜在下落，普通 path、未知或空输入继续遮住旧槽。集合不授予实际 graph 执行或 publication 权限。

图片自然/显示尺寸与物理纹理尺寸分别保留；EXIF 方向由 ImageTextureUploader 解释，像素、mapped/physical extent 保持一致。source size 回填不重算已准备 graph 计划。purpose、alpha、数据通道和编码格式不是可互换的事实，领域规则归[采样与颜色](../capabilities/render-graph-shader-coverage.md#sampling)。

<a id="raw-channel-texture-storage"></a>
### 原通道 TEX 的物理存储

同一 `SceneTextureLoader` 按实际来源 revision、Metal 设备和上传表示复用已完成的实物。原格式 R8／RG8 的完整 2D mip 链同步直传，成功后只登记一个事务内存储键。各消费者单独准备原用途、采样及布局，继续按原身份发布。源 revision 改变进入新实物，原引用和 GPU 在途持有旧实物至释放。实际走用途转换、压缩、体积或尾链时保原用途和级别。物理租约沿原 GPU 总账。CPU cache 的准备边界不变。静态原通道 Candidate 通过几何与作者布局准入后，在同一 GPU 条目保留映射宽高、原采样位与格式。当前来源 revision 和设备命中后，第二用途从这四项及原纹理重建自己的 Candidate。条件、动画与需要容器载荷的请求走原入口，缺项时按当前捕获身份读取并解析。 [真实作者、原生字节与压力](../../development/wallpaper-quality-work-card.md#scene-raw-texture-reuse)

<a id="conditional-tex-atlas"></a>
### 条件 TEX 图集

TEXB0004 的条件声明和 mip 内图块由原容器入口读取。各 mip 的矩形坐标独立，图块按记录引用条件 ID，替换基图该矩形的 RGBA。官版全透明图块通过清除覆盖区露出背景。每级原 atlas extent、UV、颜色用途和 mip 顺序保持。入口验证范围和长度，并把未陈述的字段按位置读取。已知布局失效时沿基图局部恢复，未知条件和缺键选择默认。普通 PNG、压缩、sprite、volume 和视频仍走各自的原入口。此前把声明计数当 mip 计数的读取分支在已确认的条件域退出。多条同时成立且相交时的官方次序、半透明图块的精确颜色均待独立验收。

准备阶段把条件声明编译为原 typed property 的键和比较值，基图链的预算优先于可选图块。原条件图集资源事务按真实纹理来源及用途合并受影响的消费者，启动只准备当前选择。已准备的真实消费者将其条件键提供给原属性可用性报告。对热编辑复用现有资源就绪与 property revision 的提交门，按变化键请求下一份完整候选，保持当前纹理和已提交属性到共同可用。已经准备的普通静态资源直接交给 Surface，省略视频识别重读。每份物理纹理发布后保持不变，新旧交叠只到在途帧或正在准备的请求退出。无需在帧内重读文件、重求条件、重编材质、重建 Puppet 或永久保留全部候选。

接纳在各 Surface 与下一份真实 property snapshot 同批切换。普通来源更新沿原发布，Puppet 复用当前几何的 encode/prepare 和本地坐标，只重新绑定实际采样图集及 resource generation。失败或过期请求由原资源事务结束，保持健康 peer 与当前图。 每个帧快照在接纳来源原子时只核一次资源对象、图层身份、代次和完整采样资格；渲染范围、效果范围与文字摆位直接读已接纳的同一原子。替换或失效清掉旧原子，旧帧副本只保自己的原资源。实际 slot 绑定和跨快照发布仍核它们各自的身份，不继承预许可。

材质 Program 的静态附属图沿同一条件声明编译与资源事务比较当前选择。冷路径由原材质目录按有效属性和已确定的纹理用途准备当选图集，成功发布的材质候选提供属性键。目录内同源同用途的冷候选共享一次上传，独立冷准备的基图与材质目录保持原并行。热路径按实际图源合并受影响的基图与附属需求，复用原 worker，按用途准备当选纹理。附属图保持原逻辑 asset identity，由材质目录在属性提交时发布新内容代次，现有帧绑定与后建 Surface 都读取同一目录的当前候选。编译使用的格式事实在启动时冻结。保留原材质、采样用途、用户导入优先级，以及在途帧所需纹理。活跃普通帧不读条件表，新旧纹理退出沿发布引用。动态构造和发射图仍各自验收。

原包复现以面具正反切、两主题、同图集双消费者和真实 GPU 末端为验收。独立原包需有非零并逐级变化的图块矩形，另核改名、条件等价、缺键、范围坏枝和普通 TEX 邻例。记录首次准备与反复切换的开销、过期结果和退出，现行实现与画面见[原包对照](../capabilities/runtime-evidence-current.md#author-conditional-mask-376)。

<a id="material-graph-view"></a>
### 材质的图资源视图

整组persistent目标的完整驻留预检只归原FrameResourceBundle准备入口；上层FramePreflight组装当前计划，不先扫一轮同组resident。资源入口以有载荷的ready、temporarilyBlocked、rejected结果返回原Admission：busy仍延期，预算/计划拒绝保原因，不压成bundle缺失。实际reserve/commit仍核当前pin、代次与请求身份；不加已预检布尔许可、持久token、镜像缓存或第二预约owner。验收核busy→完成→ready、真超额零分配、取消与history使用期，并比较完整作者像素/播放及成本。

[离屏预检](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets/SceneOffscreenTextureFramePreflight.swift)在同一快照内为较大的单代批次临时索引当前目标。请求键不重复，原位复用只改模拟 pin，新键只扣剩余额度。遇替换、容量或预算边界，从当前请求沿原模拟继续，保留已处理前缀；已有历史或退役项时从头沿原模拟。超额时仍按访问次序、同序按 ID 选最早可淘汰项，不排序整个候选集合。索引不跨预检，也不授权实际分配。 原有输入验证通过后，模拟从同一份常驻列表读取最大的资源 ID 和最近访问序；不各自生成整表数组。空表保持原始起点，满整数边界仍先由提交模拟拒绝。

预约回收、pending 准入与最终选择共同读取同一份预约保护代次定义：缓存、复用、共享对、历史种子、被替换当前及被消费退役项，其键和顺序保持原义。只遍历已有代次，不生成临时列表；完整保护与选中子集仍分别计算。决策继续由现有缓存 owner 在原视图/锁内完成，不改 pin、租约、拒绝和交接。

一般驻留模拟保留原 LRU 与空闲代次取舍。一般路径以一次走查同时确认当前候选唯一和在途代次数；容量拒绝不覆盖「当前候选歧义」。退役候选只取原排序的首个兼容接管项或首个可牺牲项；仍按访问序、同序按 ID，再保原行序。无 pinned-current 种子才需要判定历史是否已有两个合法来源。逐次驱逐从总额中扣实际移除的条目，再加历史投影的费用；同价历史仍可降级，超预算和暂时阻塞的原因不变。

历史驻留按原物理 token 一次保存纹理、槽位与字节成本。历史降级沿既有 effect 分组判断可用令牌，不为判空先并一次平面集合。历史降级与保留按请求令牌取回这组三元数据；缺项仍拒绝，完整集合复用原映射。种子沿原 slot 与 device 对象供给，GPU pin、代次、共享 pair、回滚与预算所有者不变。

候选接管前重验准备时的历史复制记录。按 effect 键判等，零或单复制不构造去重集合；多项仍核源 token 唯一，并按真实源/目标纹理对象和 token 判等，不要求输入列表重排。最终选中的输入按原作者顺序验证和生成唯一集合，不再复制排序；拒绝、回滚及 pending pin 的所有者不变。

帧提交释放准备 pin 时，只有在所有依赖依旧被选择且同处原驻留位置的较大批次，才对当前工作视图构造一次临时代次索引。全选不重复构造选中集合；小批和存在省略依赖的批次在当前视图找唯一代次，不另建匹配表。省略项仍交给原释放/历史降级流程，后继读取不依赖旧键。歧义、重置、缺 pin 和未交回的准备标记继续拒绝整个候选；索引不跨事务。

目标布局只在当前 layer graph 规划期间，以原作者名称、尺寸、格式及寻址模式查找普通 FBO 槽。每个 stage 从该 identity 的最小既有槽号起使用，同一 stage 不重复认领；需要时按原顺序创建槽。history 与 unique 不进入复用表，pair 轮换、预算和实际分配保持原入口。无 swap 时历史闭包就是已有种子；有 swap 时仍验证每个指令的两个身份，未准入的交换仍失败。

暖代次候选先在原锁内只读校验可复用的 retired 项、纹理身份和 pin 状态，不复制完整驻留表，也不消费该条目。取消保留可复用代次；只有实际提交在其原 staged 表移除。准入复用同一请求键集合与快照代次索引，歧义代次仍不能取得独占 pin。布局一次记录作者历史 effect 集合，暖命中沿同一布局判断，无额外缓存所有者。

预约和提交重验的占用快照只索引 graph/history；需要核对实物代次的准入入口沿同一次遍历附加代次索引。只需判断原预约是否仍有效的提交不先准备重预约视图。已有预约不跳过换版后重新校验；同代次多键和当前保管事实仍由原事务判断。提交沿同一请求集合验证 cache 所属、键唯一和最终预算保护，不再重建目标键集合。

历史重供沿已验证的 effect 顺序与密集 slot 号逐个验证持有令牌，不再从两个 graph 各自重建索引。固定历史的 pair 尺寸可改变；只要相关 effect 指令、历史闭包、目标描述符和槽位仍相同才借旧内容，不重排命令或放宽一令牌一槽。若逻辑目标写法顺序不同，仍按 identity 判定原关系，不按作者名称或哈希授予兼容。

每次 material 绑定只把已准入 `Graph.Node.bindings` 的完整候选集合及该 effect 的隐式 framebuffer input 投影到原 frame snapshot；不能只取 State 的 framebuffer bindings 或当前 variant 的 active slots。冷 template admission 已将 graph 候选与 node bindings 对齐，暖帧沿这份事实取当前资源，不另建 read-set cache、游标或认证。原 base/named 依赖快照保持，退出每个 material 都重新校验、转换和折叠全部已发布 graph 原子的旧范围。

[帧内状态归约](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Targets/SceneGraphExecutionState.swift)用同一份已初始化物理标识集合核对读取，仍须内容代次非零。外部历史只供绑定读取，不把未写入的当前槽标为可读。每个逻辑槽必须存在，每个物理标识与描述符须一一匹配；swap 只换映射。失败回滚仍只认提交前或已重建的历史，不能保留未执行的写入。

完整 publications 仍归原 graph 事务，供 history、copy/swap、后继 stage、最终输出及失败回滚使用；局部视图不改变它、不跨 material/帧持久化。仍由原 overlay 验证所传原子并按值生成 snapshot，selectionDigest 沿原增量算法反映本视图；未读原子退出可使摘要数值改变，不能重做全量 digest 或伪装旧值。选出的 Program、实际 slot/资源代次与输出 identity 必须保持，集合外实际 lookup 一旦出现就停止此替代，不补全量 fallback 或第二资源 owner。

验收沿真实 graph/material 门核未选中候选的 readiness、显式 pair alias、隐式 input、named 混合、history/copy/swap 与拒绝重试，保已有颜色和局部失败半径。只有同条件运行证明成本下降才记录性能收益，不从投影项数、Debug 诊断减少或构建成功外推。

<a id="static-models"></a>
## 模型与有界读取

资源 reader 对文件、数组、索引及工作量有自己的输入预算。当前静态 MDL reader 限总 vertex bytes 256 MiB、index bytes 32 MiB，并检查实际索引/范围；这是解析与工作预算，不是样本白名单。父 resident 账另在实际分配时准入。模型/材质/纹理路径沿同一 ResourceView 根解析，不新增模型专属来源或借无关资源改变资格。

[PKGV 包 reader](../../../MyWallpaperX/Core/SteamWorkshopScene/Format/ScenePkgReader.swift) 在同一已打开 FD 上为连续索引字段保留一个 16 KiB 的短读窗口，跨界时从当前字段补页，长记录仍按原范围读取。每字段仍先核对文件和表预算；页内未消费的字节不建立条目，也不传给调用者。索引窗口在发布索引时释放。 PKGV 根只在挂载时使用排序代表项构建普通索引和字面／大小写查找，不在包的常驻 backing 中再保一份排序表。已选句柄仍持同一打开 FD、原始表条目和范围；读路径、排序首选及挂载取消不变。所选条目的原读取循环仍以至多 64 KiB 的单次读直接填入返回块。正短读按实际字节推进，取消、提前 EOF 或 revision 改变沿原入口拒绝。ResourceView 负责条目范围和消费，完整 snapshot 仍等待原读循环成功，流式消费者按原事务暂存。 [范围与性能证据](../../development/wallpaper-quality-work-card.md#scene-package-read-copy)

静态／bind 几何在有界 Reader 内直接展开原顶点通道；旧格式无作者 bounds 时在同一次解码合并顶点范围。GPU 上传按原条件选择 16／32 位索引：窄索引直接写入预算内最终 buffer，宽索引借原数组完成同步拷贝，不创建额外 `Data`。实际顶点的 GPU 紧 bounds、顶点索引字节、上传顺序和资源失败半径不变。

直接模型上传完成后，同路径的后续姿态准备只保留共享 bind 顶点、骨架和动画输入，不再把已经上传的 CPU 索引及整份模型解析结果留到本次准备结束。不可变 bind 顶点可共享；skinning 完整成功才发布当前顶点，失败使用完整 bind，不发布半写 scratch。精确 bounds、device、generation、command buffer 与 storage lease 留在实际消费者。具体格式、几何与动画范围归[模型合同](../capabilities/advanced-object-coverage.md#models)。

源码：[MDL reader](../../../MyWallpaperX/Core/SteamWorkshopScene/Format/SceneMdlStaticModelReader.swift)、[准备设备资源](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/ScenePreparedDeviceResources.swift)。

<a id="cache-retention"></a>
## 可重建缓存

已完成 Shader/Program 缓存按原字节权重和 LRU 有界保留；flight 的当前结果独立交给 waiter，超额不长期缓存也不能令合法产物失败或让同一批 waiter 各自重编。活跃消费者持有与缓存引用分开。持久发布不阻挡采用，归[启动与缓存](scene-launch-responsiveness-contract.md#cache)。

外部用户纹理/视频由原请求、来源权限和 owned-file lease 管理；临时快照不进入持久用户配置或 IPC replay。取消清本候选，失败保旧资源；source、Registry、Surface/GPU 和文件最终引用分别退出。视频读取和格式范围归[视频合同](../capabilities/material-video-assets.md)。

新增原生分配必须接原总额入口；测试应覆盖实际对象共享、失败返还、GPU 在途及最终释放，而不是仅检查 stop 后计数。更多额度不等于支持全部内容，驱逐缓存也不等于降低实际峰值。
