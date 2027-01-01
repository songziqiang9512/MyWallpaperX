# Shader、材质与 Graph 执行

<!-- document-role: current-state -->

<a id="ingress"></a>
## 源码与准备入口

作者 shader 沿现有 GLSL-like normalization → glslang → SPIR-V → SPIRV-Cross → MSL 编译链准备；有界 Swift frontend 是具有明确输入范围的共享回退。两者复用源身份、uniform/sampler、颜色事实及 Program，不按效果名创建 renderer。

冷准备接口、变体与PSO，帧内只取变体及当前值。uniform与静态循环取 `material` 注解键，实例同键覆盖，缺键用默认；无注解沿GLSL名。动态校验和脚本沿绑定。 有界循环的冷准备按阶段和源码行连接注解，首个材质生产者与精确浮点事实保持不变；重复 uniform、冲突别名和非法标量仍不作为有界证据。

当前数值写入沿原 reflected ABI：连续标量分量和频谱段校验后按块复制，三个分量仍保第4槽零填充；mat3 保三列及各列零填充。已为 Float 的源矩阵不再经 Double 往返，保持有限校验、列顺序、短输入/错型与异常数值的原失败边界。与 Web 的频谱宿主无共享运输或格式化。通用反射与 Program 冷组装共用字段的范围、对齐和重叠验证；普通反射保原无序输入资格，Program 继续要求原字段次序与非空名称、数组 1–64。当前帧对齐后一次打开既有目的缓冲区，按已验证偏移写入数值与原动态身份；未占用间隙保持零。

条件裁剪的零值证据只在同一次冷准备中按唯一 shader 合同复用；多个材质节点共享合同的分析结论，仍逐节点核对作者材质来源，并保留重名、缺失、来源歧义和不同合同间的否决规则。未引用合同不解析。图准入按消费层一次分组原依赖、按标准路径一次分组原定义；复用已经判明唯一的层，大图按材质 ID 在本次准备中统一查找，小图直接匹配。保留重复和缺失材质拒绝、节点路径与实例覆盖身份；独立入口仍走同一验真步骤。不改变缓存键或一般条件语义。冷路径在验证每条原条件时直接构造保留的 framebuffer、pass 和绑定，不暂存整套布尔结果或复制已裁剪节点；仍处理停用 pass 的绑定、继续核假条件后的证据，并保原失败顺序。

材质冷目录在多 pass 大输入才按原始 pass ID 和首个作者层各索引一次；规范化的 Shader 合同路径只分组一次，效果与基础材质共用同一合同分组。保留缺失和重复匹配的原数量、故障范围与作者顺序；通过实例/路径核对的节点沿已排序的列表准备，不重复排序或增加帧内缓存。

`SceneShaderSourceGraph` 只把块注释外、不含斜杠或引号的非空 ASCII 行直接当作代码段。其余行沿字符边界区分代码、字符串和注释，保留跨行块注释状态。`SceneShaderContract` 复用 include、声明和标记的正则表达式，匹配结果和位置仍取自当前源码。 构建依赖图时，已取得同一根文件的原始阶段记录仍沿原资格复用；没有可借记录的依赖文件只提取包含边所需的原请求与行号，不提前解析声明或注解。使用同一扫描器及 include 匹配规则，保留跨行块注释、原文件拼写、资源优先级及诊断次序；完整注解与活跃分支的诊断仍由原合同和预处理入口处理。源码及依赖摘要不变，构建语义指纹仍按现有规则更新，旧版本磁盘 Program 缓存按原流程重建。

预处理沿原活动分支逐行展开。只有确实遇到同一源码顶层无匹配的 `#endif` 才运行原有范围受限的结构恢复扫描；注解诊断先于结构恢复，正常源码不再为该兼容路径重扫。整数条件的 `defined` 直接查询当前对象宏（含条件目标值）与函数宏，不复制整份名称集合；仍保所有选支、拒绝、映射及身份。

作者 Combo 变体仅在实际遇到未显式给值、整组没有默认值的作者选项时运行原隐式关闭源码证明，同一次求解只证明一次。冲突默认值的拒绝仍早于显式值；局部缺项、同名歧义、非法声明和原 fallback 诊断不改。sampler readiness、源码准备后的分支、缓存身份和逐帧绑定保持原路径。

有界 Shader 的冷准备按函数名生成一次保守调用图，按被调用者先完成的顺序计算加权循环预算。未完成的函数包括递归成员及其调用者，仍报告作者源码中第一个受影响的函数。顶层整数常量只扫描一次，仍逐函数核声明先后、局部遮蔽、可变参数和宏优先级；不改变重载、递归拒绝、预算或运行时阶段。

声明扫描区分顶层逗号与括号、下标内的逗号。音频频谱下标改写先识别完整读取和对应的数组声明，再分析作用域、遮蔽和类型。仅有同名标识符不足以改写表达式。

- shader 注解保留源行、原声明和诊断。仅被现入口分类为纯注释 COMBO 损坏记录的情形可跳过该条 metadata；不伪造 annotation/default，也不吞代码、inline 声明或来源完整性错误。
- Win DX11/SM4 条件按官版 2.8.0.42，`PLATFORM_ANDROID` 缺席、`SHADERVERSION=69`。普通读、`VERSION` 与作者覆盖保原边界。
- sampler 的 editor `require` 不代替运行 readiness。实际声明、候选绑定与编译后的接口决定资源需求。
- 冷启动的纹理资源可达性在同一次材质准备内按实际 readiness mask 复用已经达成一致的 sampler 投影。每个 mask 的格式候选仍按原顺序检查完：后续候选的具体准备错误优先于先前的 schema 分歧。仅同一个 mask 的一致事实入并集一次，后续不同 availability 只应用该事实的必选／可选位，不改变共享显隐组合、循环判定、迭代限额或逐帧变体选择。
- backend 已删除的纹理参数只有在实际 MSL 接口缺席且没有 Resolution 活读时才退出绑定。fragment-dead varying 的纯顶点计算按既有数据流证明投影；live `gl_Position`、副作用、歧义和实际 inverse 消费不能被删或补 identity。
- uniform 派生只读常量由原 frontend/normalizer 沿[词法身份合同](#uniform-derived-global-scope)降低。实际资源、类型、反射及 ABI 仍在原入口验证，不能用 metadata 推出整段 shader 已可执行。

<a id="shader-directive-member-operand"></a>预处理整数条件中的点路径没有可用宏值时，比较保留不可求值的结果。布尔运算沿已测的左到右短路行为，最终无值的条件走未成立分支，逻辑取反将无值视为假。普通未定义宏继续按0。官方对照区分这一分支与 `if` 中实际绑定的纹理尺寸，冷准备保持原条件、宏、资源需求与源码映射的职责，不新增运行时变体、uniform 或逐帧处理。静态未选分支的代码不进入任一后端，短路分支的条件操作数仍由原入口解析和报告语法错误。

Generic 的固定一维 varying 数组沿真实双 stage 完整匹配和组件预算准备，不以float/向量元素类型或16/32项数量授播放许可；大于16项接口保原124分量预算，bounded 的类型、索引和展开限制独立。未支持的语法局部拒绝，不交另一个 backend 猜执行。

<a id="shader-value-numeric-arrays"></a>
### 数值数组的单次输入归一

目标是让同一作者数值以JSON数字数组或现有数字字符串表达时，模型材料及通用uniform收到等值分量。原SceneDocument与AssetCatalog两份值层投影由现Format的SceneDocument+ShaderValue承接一次；两caller保各自wrapper元数据及Timeline职责，Catalog不借此接入Timeline。Document原有nested scalar/string解包仍归原caller，Catalog不新增该形状，两者不接nested数组。两处重复数值/字符串投影退出，消费者不新增raw解码或数组分支，原完整scalar证明保留。

裸数组与wrapper.value数组只接真实有限数值元素，保完整顺序与项数；布尔、字符串、对象或null混入时整项无components，不compactMap拼出错值。单项归number、多项归vector，wrapper仍binding，不新增array valueKind；raw以数字token空格连接，单项保现scalar完整证明。空/错型及未知wrapper.value可保诊断文本但不得从字典调试描述抽数字。既有数字字符串语义、user:null、script/scriptproperties/bindingKeys和Document Timeline保留，不放宽动态资格或消费者形状合同。

只在原冷入口处理，无新owner/缓存/ABI/普通帧工作；原Format/Assets语义构建身份自然失效缓存，不加版本迁移或运行时清库。验收扩实际Document、Catalog及模型材料门，核裸/包装、1/3/5/16项完整分量及坏项的健康peer、元数据和相邻动态门；真实球资产固定相机/灯/几何仅color数组与等值字符串作旧新实际Metal/终端对照，独立作者保持。超过4项在入口完整保存，不借测试自行打包UBO授产品uniform供货；原消费者类型/维数合同保持，最小完成范围是两入口与实际模型颜色，不授一般uniform数组、新动态数组target、矩阵GPU、任意嵌套形状或官方像素。 两入口与真实模型颜色已闭合，当前资格见[模型运行证据](model-runtime-evidence.md#model-numeric-arrays)。

<a id="script-timeline-uniform"></a>
### Script 与 Timeline 的材质值通道

同一数值target上的Timeline是Script回调输入，也是Script本帧未产值时的合法来源；脚本被准入不等于每帧一定写值。原Template的`valueContributors`保留已声明且冷准备可供货的Timeline→SceneScript顺序，由原DynamicUniform给出单来源或该已证明组合的主身份；其他多来源/重复writer和未知Script附件仍沿原局部拒绝，不从源码中的回调名、数值相等或样本推断值角色。原producer catalog分别确认真实Timeline definition与Script target，不新增来源registry或值副本。

Program仍准备一个数值binding，主身份供原ABI/语义身份、直user投影和pass Script实例化；本帧值与来源由原DynamicSnapshot按现有优先级唯一决定。原uniform消费者接纳该声明内的实际Timeline或Script来源，保精确target、类型/有限值/Float编码、authored fallback、direct-user范围及资源/变体边界，不把未知来源通放。原DEBUG读口只报告已成功消费的实际来源。冷期退出sole-contributor假设和材质classifier的media回调源码特判；scalar Program尚有独立的旧控制识别消费者，本批不改其生命周期或发布角色。无新clock、owner、缓存、逐帧解析或一般多writer合并。

验收复用原TemplateCompiler/Classifier与prepared-query/Finalizer门，分别标明两fixture的handoff上限；核Timeline供值、Script真值、init后闲帧回Timeline、事件setter来源、变量/字段改名，保无Timeline却收到Timeline、未知附件、user冲突、错型/溢出/缺target和健康peer。真实QuickJS角色证据在输入源未变时复用；签名App以未改作者的同一成熟点击核实际uniform字节、material→main/seal/GPU及白块消除，再补独立真实交互。后续animationEvent供货与完整翻页各自验收，不借此授予。

<a id="sampler-presence-zero"></a>
### 未绑定纹理的显式零 combo

原 VariantResolver 分别持有作者宏定义与实际纹理 readiness。[官方 paint texture 合同](https://docs.wallpaperengine.io/en/scene/shader/variables.html#visible-texture-with-painting)允许未绑定时 combo 为0；显式整数0与真实 false 兼容，不因其宏定义不同于省略时的 undefined 而拒绝。只在原 readiness 比较处接纳这一情况，保 `.defined(0)`、explicit provenance 和原 validated slots；省略值仍沿原 undefined。退出“纹理 absent 必须连作者宏也未定义”的误拒，不新增资源、owner、解析或普通帧工作。

零值与未定义不合并：`#if COMBO` 关闭，而 `#if defined(COMBO)`/`#ifdef` 仍看到该定义，`#ifndef` 不成立。unknown readiness、共享槽冲突、true+0、false+1与其他不匹配显式值保原错误；实际活采样缺源仍由原 Program/TextureResolver 拒绝，不生成白纹理或假 ready。范围只授已知 false 的显式零，不改变 optional 资源的未来可达状态政策。

验收复用真实 Resolver→Preprocessor→Program/资源门，覆盖宏/资源改名、paint 与普通 sampler、definedness/provenance、上述冲突及活读缺源；同一冻结 App 输入核无纹理的数值分支和实际多 pass/终端像素，另跑独立真实作者邻例。原属性动画 scope 对照的载体失败单独保留，不能据此宣称 named lookup、wrapper 或作者翻页已恢复。

<a id="implicit-fragment-varying"></a>
### 省略片元声明的 stage 输入

目标是让作者片元函数实际读取顶点已声明并生产的 varying 时，省略重复声明不再使材质旁路。此处采用本项目明确的自有链接规则，不据单个变量名、资源路径或截图选算法。原 BackendCanonicalizer 在其它类型转换及 dead-varying 投影前，复用原 Syntax/GlobalReferenceAnalyzer 的一次双阶段声明、词法 binding 与 token 角色事实，补成双方共享的 compiler 输入；strict 与 bounded 后端继续检查真实类型、接口和 Metal 能力。

只补顶点唯一、完整的原生数值型 varying 声明，保原类型及固定数组长度；带未建模 qualifier 或不明确声明保原源码。片元候选必须没有同名顶层值、storage、函数或类型，其精确引用均为函数体内未被形参/局部/成员遮蔽的值使用；callee、函数签名、全局初始化及未知引用不猜作输入。显式声明和不一致接口不改，缺生产者不补零值，真实局部作用域同名允许与另一函数的自由引用共存。原作者源码、diagnostic 身份和准备缓存 owner 保持，不增 parser、Program 字段、资源/store、缓存或普通帧工作；失败仍只影响当前 shader/effect。

验收先用相同输入取得旧编译/执行失败，再核两后端实际 Metal 相位像素；覆盖完整变量/资源改名、等价表达式、helper/混合作用域及固定数组，相邻局部/形参/成员、内建 callee、同名 uniform/函数/类型、重复声明和缺生产者保各自原结果或实际编译失败。签名 App 须确认原424→420→237供货及模型可归因像素，独立真实样本保持；不以编译成功或夜光存在代替相位执行，不预设整体更亮，不授官方像素与性能。

<a id="stage-scoped-varying-symbols"></a>
### 分阶段的 varying 与 uniform 名称

两阶段各有作者值作用域。仅顶点声明的 varying 与片元的数值 uniform 可以同名；共享 std140 块不得把片元字段的无实例声明注入顶点后遮住作者 varying。Generic 归一保原 uniform 字段名、排序、绑定槽和材质键，以原 varying 位置排序为仅发生冲突的顶点声明分配唯一后端名。沿顶点的精确 lexical references 改真实读写，保局部、形参和成员。片元转换使用本阶段的 uniform 形状，也不把该字段交给片元 varying 的本地化。Artifact Builder 沿 SPIRV-Cross 生成的 MWXUniforms 接收者收集活字段并改 ABI 名，避免把同名的普通结构体成员登记为另一阶段的材质输入。由原 glslang 联合链接、SPIR-V 反射与 Metal 验证最终接口。

同阶段冲突、真实接口类型不合与无生产者沿原失败路径。没有碰撞的源码保持原命名与冷准备；不另建解析器、uniform ABI、材质别名、运行时状态或普通帧工作。用原有严格链接和 GPU 门核真实旧失败、异型和等价表达式、变量及资源改名和遮蔽反例，再经生产 Program 验证反射与执行。采样器仍依[作者槽位合同](https://docs.wallpaperengine.io/en/scene/shader/variables.html#define-new-texture)使用明示的0–7槽位。[官版对照](runtime-evidence-current.md#sampler-declaration-official)确认槽0可用宏读取，声明直接或经 include 展开为槽0时未得到有效绘制；现有失败仅限该材质。

<a id="generic-varying-array-budget"></a>
### 固定数组接口的准入设计

原 Generic SourceNormalizer、glslang 联合链接与 SPIR-V→MSL→Metal 承接合法固定数组，以真实接口能力准入。作者接口有完整活读的 `vec2[49]` 与独立 `vec2`，共100个浮点分量；保全部邻域，不缩数组前缀。该层默认隐藏，原源码恢复准备不等于默认画面恢复。

现有大于16项的扩展路径不设独立的元素数量许可；保持双阶段同名、同元素类型、同维度与同长度，由原 Shape 表与组件预算核实际完整接口。原解析入口仍限制固定一维数组及有界输入，扩展路径沿原124分量预算计价，真实编译与 Metal 库/管线仍决定后端执行能力。原不大于16项路径保持，不为此次扩展增加普通帧检查、shader重写、展开器、ABI字段、缓存或第二接口owner。非浮点插值的限定符和其他语言能力不由本批预支。

验收包括 `vec2[49]` 的全部元素、动态索引/插值与多点独立数值，改名及等价循环、标量/向量相邻输入、双阶段不匹配、越预算与真实编译失败反例；经原 Program→Executor→Metal 或签名 App 核最终像素，不能以 normalizer 通过代后端支持。真实作者原 contract 使用同输入准备并保实际激活边界，另取未参与修复的活动样本核播放。新增规则失败局部沿原 effect 旁路，bounded 限制不反向成为 Generic 许可。

源码：[Shader preparation](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderPreparation/SceneAuthoredShaderPreparation.swift)、[frontend](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/ShaderFrontend/SceneAuthoredShaderFrontend.swift)、[TemplateCompiler](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialTemplateCompiler.swift)。

<a id="prepared-dead-fragment-sampling"></a>
### 准备期无输出消费者的采样

资源需求来自本变体真正保留的计算。对 main 顶层、初始化无副作用且结果没有任何存留消费者的局部值，原冷编译投影可沿已有逆序局部闭包删除其纯采样和中间计算；emission、sampler/uniform ABI 与资源需求必须同源退出。不能只放宽缺绑定检查、删除某个纹理参数或按 shader、material 属性名、路径、样本识别，隐藏 sampler 若仍被读取，由[缺纹理合同](#missing-ordinary-material-texture)与已解析图来源决定实际供给。

复用 DeadBindingAnalyzer 的 statement、binding 与副作用事实，在 BackendCanonicalizer 的共同 vertex/fragment 输入和有界 frontend emitter 承接同一删除结果；保原作者源码、身份与诊断位置，不建另一套 IR/SSA、Program 字段、native probe、状态或普通帧分析。只是物理纹理接口缺席仍不足以取消 Resolution、vertex/varying 或 attachment 的逻辑输入。已有顶点死 varying 投影和相邻准备语义保持。

采样结果若到达颜色/alpha、position、varying、discard/控制条件或其他活读，其来源仍必需。初始化含 mutation、out/inout、全局写、未知/被遮蔽的调用、宏或无法证明的控制流时保原语义与需求，不为证明不足新拒 shader；纯性必须识别实际语言内建和作用域，不能把同名作者函数当内建。非法写入、类型/调用与源位置边界不因删除优化绕过原语义检查。

原 dead-binding 行为门覆盖改局部/资源/槽位名、等价纯表达式及死值链，同时核两 backend 的 emission 和 ABI；活读、alpha-only、Resolution-only、vertex/varying、branch/discard、坐标副作用及 helper/global 写保持原语义。bounded 不支持的 discard 仍保原边界；非法调用分别核 AST/发射与实际 Metal 库编译，不能以存在接口当完整接纳。签名 App 的 source 与 effect 死采样控制已核可区分像素，活缺资源仍只回退当前 effect 并让健康后继完成。具体作者断点与验证范围由[运行证据](runtime-evidence-current.md#coverage)维护，不授任意控制流 DCE、官方像素或性能。

<a id="unbound-texture-resolution"></a>
### 未绑定纹理的尺寸与采样

可选 sampler 未绑定且当前变体不采样时，原 Schema 确认无 authored/default/graph 来源及 readiness 关闭，将使用的 Resolution 降为已测 `vec4(2)`。两 backend 共用准备输入。活动采样、缺文件、pending、默认及具名资源保独立语义。[官方声明合同](https://docs.wallpaperengine.io/en/scene/shader/variables.html#optional-visible-texture)

<a id="missing-ordinary-material-texture"></a>活动效果的普通副槽 `sampler2D` 无来源时，官版按 6×6 不透明黄黑棋盘采样，左上黑，逐像素交替，最近点且重复寻址。物理及映射尺寸均为6。普通显式 TEX 经 VFS 确认缺失也是同一采样。原帧准备采用一个内部系统引用，经现有静态纹理发布，共用一张按需生成的 RGBA8。尺寸、用途、采样器随原 binding publication，下游不根据 nil 猜默认，不新增逐帧合成、缓存或载入路径。

合成噪声仍只在现有系统纹理需求或确认缺失的资产路径准备。云状／Perlin 预备每个倍频层的轴向内插值，并按原顺序累加于单行缓冲；Voronoi 只对最小的两个环绕距离取平方根，第二近可来自同一点的另一环绕位置。保原预设、第一层纹理字节及上传／生成 Mip／失败重试契约，无逐帧工作、全局缓存或借用作者贴图。

冷准备按实际活动槽资格投影到原资源需求、启动与 prepared 默认选择。作者键名由声明引用，非保留键依原数据流证明用途。已解析普通资源优先。隐式/显式图来源、声明默认、格式/显隐组合、专用纹理、pending 及无法解码的资源沿自身合同。只在候选确实耗尽时选择棋盘。未证用途不得冒充已查证文件缺失。官版双槽色板确认，整遍省略图绑定时，未指定角色的 slot0 继续取阶段入口，未赋值且未声明角色的普通隐藏副槽从棋盘取样。显式只绑定副槽时，未赋值的普通隐藏 slot0 取棋盘。逐槽分别判定来源与就绪，不能因副槽缺失阻止 slot0 取得已知阶段入口。保留显式绑定、类型和现有的同帧 FBO 顺序，复用同一棋盘 publication 与 prepared ABI。 内部缺失贴图名称归系统供货，作者不能借同名资源触发。贴图已识别但在等待、解码失败，或槽属特定格式／专用提供者时，沿各自准备结果处理。

验收继续覆盖 Resolution-only、默认和真实资源尺寸及改名/等价变体。活动采样另核官版棋盘及槽位留空、显式缺失、存在资源，保 graph、无活动采样与旧作者局部失败反例。原3556263543须有五道作者效果实际编码并改变时钟字缘。另以独立作者的活动效果验证采样和尺寸。[运行证据](runtime-evidence-current.md#missing-ordinary-material-texture-evidence)

<a id="media-gradient-sampler"></a>
### 媒体封面作为数据纹理

普通效果槽以已登记的保通道默认纹理声明用途，且已有作者指定的底纹时，媒体封面沿既有保通道发布替换底纹。官版同时显示基础材质的封面正控：效果槽只写系统引用、底纹留空时仍取声明默认，显式底纹则接受封面，给 sampler 增加 material 键也保持该替换。模板准备只对该无条件普通槽投影未赋值的覆盖，条件竞争、格式组合以及原作者诊断均保留；不新增每帧选项、供货或缓存。已有显式用途和其他系统来源沿原路。有效封面覆盖只有确实 absent 才继续原候选次序，pending 和错误状态仍在实际消费处处理。

<a id="uniform-derived-global-scope"></a>
### uniform派生全局值的词法身份

目标是让无关函数的形参、局部值或struct成员与全局uniform/只读派生值同名时，仍按实际绑定执行原常量降低。原GenericShaderRuntimeConstantNormalizer只移除已证明可在每次调用初始化的存储qualifier，保作者initializer及顺序；SourceNormalizer、glslang、SPIR-V/MSL、Program、uniform ABI与PSO继续各自原职责。准备失败只影响当前shader/effect，健康后继保持。

初始化及具体读写/调用点复用原Syntax/GlobalReferenceAnalyzer的一次词法声明和binding事实；prototype形参和局部影子不作全局重复声明，callee prototype仅在与唯一函数定义的返回类型、参数类型及方向一致时归同一声明，真实值影子、未决重载及out/inout消费保原限制。case-label等编译期表达式由mandatory编译器检查，Swift不另存资格状态或以整个函数含case否决。退出全文value-name许可、exact引用之后的同名token计数及无关作用域否决；沿原functionHeader和参数语义形成同次binding事实，不复制parser、声明表、内建名单、Program/cache或普通帧工作。

真实全局值/作者函数对内建的覆盖、未知绑定、数组及写入/成员写/递增、out/inout、采样/derivative/有副作用helper和compile-time消费者保原语言/纯度限制；证明不足保留原source交原编译器，不静默放行非法类型或猜默认。语言合法的局部影子按其自身作用域判断，不能因另一个作用域存在同名值而拒绝全局值的正常读取。

验收先在现源取得真实strict compiler失败，再由同输入的实际编译、反射/MSL及同一PSO的A/B/A数值与RGBA验证修复；覆盖uniform、派生值、内建/用户函数的同名形参/局部/成员、改名与等价括号，并保上述负例。签名App自有effect控制核真实Program→effect→终端、健康peer和局部失败，独立作者邻例保原结果；未找到作者命中时明确不授该作者恢复。完整backend语言能力、官方像素或性能不由本切片取得。

<a id="intrinsic-argument-conversion"></a>
### Intrinsic 参数转换

两 backend 共用原 `BuiltInVectorConversion`，由签名、词法绑定和声明类型形成显式参数转换。浮点同形参数取最小向量宽度，标量广播。`dot` 返回标量，逐分量函数返回共同形状。构造器及无歧义 helper 提供声明结果类型，重载、影子和未知类型交原编译器。

窄化包住完整实参。`dot(normalize(vec4(...)), vec3(...))` 先四维归一，再取前三分量。每个实参只求值一次，out/inout、整数/布尔向量和矩阵保留原类型。需要浮点签名的整数字面量显式转换，保八进制等原值。两条入口共享一次冷期分析及窄化计划。单分量浮点向量左值沿原赋值转换接收完整右值的首分量。`frac` 与 `fract` 沿同一逐分量规则，其他成员及未知函数交原编译器。[原包与双后端证据](runtime-evidence-current.md#scalar-swizzle-assignment-320)覆盖显式 `.x`、改名、相邻分支及独立作者。

方言依据见 [Wallpaper Engine 语法](https://docs.wallpaperengine.io/en/scene/shader/syntax.html)、[Microsoft intrinsic 声明](https://github.com/microsoft/DirectXShaderCompiler/blob/ea3489109cc8a968b36e36ca20a698a68b516d32/utils/hct/gen_intrin_main.txt)和 [HLSL 向量截断](https://microsoft.github.io/hlsl-specs/specs/4-Conv.html#Conv.vtrunc)。验收覆盖宽度、嵌套求值、改名、alias/helper、用户 overload 和局部失败，经真实双 backend Metal、作者与独立邻例核对。行为门见[双backend数值](../../../script/tests/scene/test_scene_shader_scalar_vector_builtin_canonicalization.py)、[作用域与复合参数](../../../script/tests/scene/test_scene_smoothstep_vector_broadcast.py)和[uniform逐draw更新](../../../script/tests/scene/test_scene_uniform_invariant_shader_constants.py)。

<a id="execution"></a>
## Prepared 到每帧

`RuntimeCatalog` 准备模板及资源需求，执行能力构造器准备 graph/material 能力、变体与 frame-input 合同；运行 catalog 只保消费者所需声明及 claim。`MaterialCapability.bindFrame` 选择已准备结果，Finalizer 解析本帧资源与值，PassEncoder 查询预热后的 PSO，GraphExecutor 编码。

Finalizer 的颜色投影和 PassEncoder 的 PSO 键验证直接遍历原定长可选槽，不复制去空数组。无绑定槽不参与判断；存在的每个纹理仍须通过原设备身份检查，framebuffer 的未知颜色、PMA 辅助槽类型、显式插值及 attachment 变体继续沿原拒绝和返回顺序。保精确纹理身份、编译键构成、缓存政策和 Metal 绑定；编译源内容变化按原构建身份自然使旧缓存失效。Linux 只对照同一 Swift 规则的键与颜色结果，原生多设备、attachment 支持及实际图中像素待 macOS 补验。

源码：[Finalizer](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Material/SceneResolvedMaterialProgramFinalizer.swift)、[PassEncoder](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialPassEncoder.swift)、[GraphExecutor](../../../MyWallpaperX/Core/SteamWorkshopScene/Rendering/Graph/SceneResolvedMaterialGraphExecutor.swift)。缓存边界见[启动合同](../architecture/scene-launch-responsiveness-contract.md#cache)。

<a id="sampling"></a>
## 资源来源与采样

Material、instance、user texture、effect 显式 binding 及 shader default 保留各自候选链与 provenance。显式 FBO 由准备好的 graph identity 接入；没有真实角色的 slot0 不自动变成 framebuffer。闲置 default 不能否定已经胜出的合法候选，缺失候选也不能被伪装为 ready。

`_rt_` 名在原 `SceneRenderTargetVocabulary` 入口转成 typed identity；显式作者 FBO、同层 composite、跨层 named 与未知名字分别处理。普通帧不重复解析 token。

- UV、显式 LOD、wrap/filter、physical/mapped extent 与 TEX frame transform 沿同一 candidate 传播，不能在 loader、host uniform 和 shader 中重复施加 atlas/padding 变换。
- Sprite 的 Rotation/Translation 取原 frame 轴和原点；Resolution 取同一 candidate 的物理与映射尺寸。已完成映射的 non-sprite 输出按当前 companion 合同编码，不把此策略推广成所有官方 provider 的默认。
- 真实空槽 Resolution 的名义 `[2,2,2,2]` 只用于已证明精确成对归一化、无 default 且 template/frame 都为空的路径；pending/nonempty 槽不能套用此值。
- 纹理 reduction 改变工作采样域，不改变最终放置与原材质语义；source-sized raster、camera projection 与 terminal placement 分别消费各自准备事实。

<a id="small-atlas-frame-uv"></a>
### 图集小帧的非退化UV

typed slot的UV有效性按实际映射判断：现SlotBinding保有限origin/两轴与有限非零行列式，不用归一化面积的任意下限决定播放。4096² atlas中的1² frame两轴为1/4096、面积约5.96e−8，仍是完整一个源像素；阈值1e−7会在共享binding入口因图集分辨率误拒，实际依赖该binding的发布与绘制随之局部失去纹理。同一阈值也在StaticModel颜色/阴影的raw textureFrame入口拒绝整次draw。本批一并退这两条同源面积许可，保原尺寸/用途/纹理兼容及真实零面积/非有限值的拒绝，不改抽样、geometry或物理资源额度。原模型Frame在真正坏raw frame使drawShadow拒绝时撤整map，现失败范围另列队，不借本批宣单caster局部隔离。

原UV数据继续由Loader/同candidate/frame provider传播，现纯数据SceneTextureUVTransform拥有一份有限/非退化谓词，原SlotBinding与模型颜色/阴影入口共用；SlotBinding的private UV/area helpers与模型private isValid同批退出。两入口各自仍可收到raw frame，保各自原检查次数，不新增owner、字段、cache、wrapper或帧内额外运算。本小帧验收当时未包含仿射；当前几何与消费者边界由[完整源帧合同](#material-affine-frames)定义，不能由本节的面积修复单独推导所有输入已获资格。Textures已属原构建语义身份，不新建缓存版本或播放清库。

验收在最近候选/材质门用真实4096² TEX与1² frame经过Loader→frame provider/publication→binding→实际Metal，和独立小图逐像素等值；保相邻正常frame、资源改名、零面积/非有限和健康peer。原模型Frame/Metal门另核相同tiny UV的颜色与三灯shadow、身份frame等值及真实退化拒绝，不能以image通过代替模型。App沿同自有输入做旧新贡献控制并复用有效同身份控制，独立作者保原播放；不以metadata ready代替实际采样，也不授活动作者命中、更多UV形状或性能。 共享小帧与模型颜色/投影已按此闭合，范围见[模型运行证据](model-runtime-evidence.md#small-atlas-frame-uv)。

<a id="material-atlas-source-frames"></a>
### 材质图集的源帧准备

静态单帧与Catalog动画资产共用原Loader的preparedMaterialFrames源事实：原Admission三态在本文件内携valid([SpriteFrame])/metadataInvalid/unsupported，不新增owner/cache/clock/持久字段。Format container.spriteFrames保持按首mip表归一的原解析事实；Loader一次取首mip与已有embedded尺寸，同域直接复用原frame数组，异域一次比例、逐帧冷投影到实际decoded源并核实际范围。static只接恰一frame，animated接原N frames；makeCandidate退出单帧专属坐标计算，仅构造相同来源/geometry/用途/采样的候选。prepared animated frames由原Definition保存，Provider沿原time/commit-discard只选/搬值，不叠base padding UV，不逐帧解析/投影或以最终缩小后的GPU尺寸作分母。

冷目录沿已有排序发布一份动画定义数组，各 Surface 直接顺序读取，不再逐帧按键回查或各自重排。等长的正有限 TEX 作者帧在格式的帧数范围内直接定位；严格边界仍选下一帧，除法在边界舍入时用精确的作者时间复核。零时长按原 1/60、混合时长沿原逐帧减法，内容代次只随所选帧变化。原帧提交／丢弃仍决定游标是否推进；静态目录不进动画提交路径，条件贴图仍读目录当前状态。采样时钟、边界和发布校验不变。普通层帧快照在同一处决定原 atlas 变换的去留；替换项少于 Sprite 项时沿安装循环清理，稠密时仍一次保存幸存变换。同纹理及未替换层保原值。

Reader已在真实字节入口保证imageIndex有效、duration有限非负及六坐标有限；原单image结构令index唯一，Loader不再重复这些检查。原Loader用Float累计duration并据溢出拒绝无实际消费者：原Catalog以Double生成同一durations/total，Reader最多65536帧且各duration为有限Float，正总时长在Double表示域内；0仍由原provider准备按1/60替代。不增新校验/长duration状态或时钟，退该虚假溢出门，以真实长duration两帧的选中/wrap验收；非法非有限/负duration仍由Reader拒。原image/animated/nonvolume/正尺寸仍是Loader结构边界；frame几何见下节四角与非退化合同，跨image不扩大。

Catalog退出先materialAtlasAdmission、再loadAnimated重复整帧扫描；原AnimatedLoadOutcome仅新增typed metadata失败分支，Catalog直接保原effectLocalUnavailable分类。结构不支持仍原unavailable；读取revision/取消/资源I/O失败沿原throw或failed传播，不过滤单个坏frame、吞实际读取失败或偷取frame0。实际源中不存在的frame按同一metadata失败局部拒整个asset，保持原时长/索引/健康peer。

验收复用模型静态单帧的原输入/原输出；最近候选源shader门补真正Catalog两frame、mip8×4/decoded4²的straight/PMA与独立crop逐像素、资源改名、duration0/长duration、同域raw/压缩及实际源越界/坏frame/健康peer；原事务/修订门按影响补测。完整App沿已有companion-frame Generic owner显式消费Rotation/Translation，固定两sceneTime，各自产生非恒颜色/alpha图，与同过滤的独立crop严格等值并到同main/seal/GPU；不是metadata ready替代采样。另保独立原作者。模型slot0当前沿[统一资产链](advanced-object-coverage.md#model-albedo-frames)，不新建动画owner；其余消费者资格仍逐域保留。

<a id="material-affine-frames"></a>
### 完整仿射源帧与真实消费者

目标是让合法旋转、镜像和skew frame沿原Loader/Catalog供给世界模型及固定Lit shader，颜色、alpha孔与阴影共享原双轴；同时允许作者Generic shader表达完整矩阵采样。原Loader用正轴许可误拒资源，原LitInput重复限制六坐标；原Generic Derivation也把正轴当assembly许可而无后续数学依赖，若只放宽Loader将把合法ready资源变成invariant整Frame drop，不能留下这个退出半径。

原preparedMaterialFrames保持image/animated/nonvolume结构与embedded源投影，在投影后的实际source域以既有SceneTextureUVTransform有限/非零det谓词及完整四角bounds代替正轴/双端点检查；四角用origin+每轴分量min/max计算，不分配临时数组，保原1e-6边界容差，不clamp坐标。Reader只在字节入口校验raw index/duration/六坐标finite；消费处核投影后的几何，不再重解原字段。不引面积阈值、purpose/path许可、源纹理副本或新帧状态。

Lit TextureInput在原SlotBinding已准备完整双轴后仅保原sampler/format边界，退错位正轴门。Generic两backend按作者raw UV sample，宿主不偷偷应用frame；原UniformEncoder已给sprite完整Rotation4/Translation2以及原physical/mapped Resolution，exact identity也携六坐标。Derivation的正轴检查仅当布尔许可使用，直接退役，不搬到Resolver或新增fallback分类；同guard中publication.isComplete已验证同candidate，activeSlots已证0…7，因此重复SlotBinding重验也退出。身份、用途、发布完整性、sampler、graphInput及其它真实assembly invariant继续各自原合同，不普遍软化invariant。

剩余SourceMaterial/DependencyGeometry实际有矩形或exactscale消费者，原axis限制继续在其消费处；BaseImage sprite走独立specialized loader，不把其健康当本共享链证明，refraction/背景原精确mapping也不放宽。原materialProgramUVTransform改名axisAlignedSourceUVTransform并换两处来源调用，不留兼容alias，避免把局部来源域重新当Generic许可；这三处是职责更名，几何行为不变。无新shader、ABI、PSO、clock、cache或owner。

验收沿原Candidate/Catalog真实TEX单/多帧：90°、mirror、skew、改名及legacy实际源投影，对零det/NaN/第四角越界局部拒绝和健康peer。原PBR固定Lit门核多色MR/A或normal实际采样；真实model对独立像素排列的颜色/孔/投影结果，不以ready/profile代画面。Generic同时验显式companion矩阵采样与故意raw UV的完整atlas控制，证明未自动改坐标、未整Frame drop；原wrong publication/purpose/identity等invariant仍硬失败。另保真实作者回归。无活动作者affine命中，不授所有作者shader自动映射、任意fractional线性footprint隔离或padding等价；达到上述输入/消费者实际像素合同即退出该队列。

<a id="material-atlas-source-frame-evidence"></a>
当前核对（2026-11-15）：两产品净减16行，Format/Provider/Metal/ABI/clock/cache均未改。真实Catalog源shader门38合同与30采样全过：legacy TEXB0002的mip8×4/PNG4²、实际改名及PNG5×3非二倍比例，straight/PMA各三相位逐像素等独立crop；同域四用途12行保持，真实源越界保整个asset的metadata局部失败，坏duration仍Reader拒。0/1.5Float.max/2Float.max实际像素依次[32,64,128,255]、[255,0,0,255]、首图，generation1/2/3；旧22合同红，完整原生三十行与失效范围单列观察/推断，不把旧bad-source像素未知写成已读。前批模型单帧11份TEX字节/123原payload/23合同和本批old/new均逐值同；原Catalog生命周期门保留22项原行为，退1人工volume私有API断言，新增2合法长周期项后24项通过。首次载体空白语法失败零GPU，以及首次新版旧文案镜像误报均留原报告；文案helper改测实际decodeFailed，不改输入、产品或像素容差。

普通Debug29.907s、两产品/project/锁文件前后一致，strict deep与原helpers通过；exed2ae6db3…920fb、dylib2a5ff8d9…ceefb、metallib仍4957688f…83bf1。既有Generic companion门的两个固定sceneTime .25/2.25，slot1 atlas显式消费Rotation/Translation，独立crop直UV，straight/PMA均由原输出transfer只归一一次；原22case输入/协议逐字保持。旧两scene的crop/peer literal均合格而atlas重复列/选错区域；新两scene每个atlas的完整面板RGBA（1,143,072B）等独立crop，old/new crop严格相同，8项比较全过。全3024×1964 PNG的RGB变化各288036/571536像素，仅在两atlas面板，外部/crop/peer保持；每新scene ready/after PNG相同。after request2/F94的CB523008492416与535222731648中61实际UV为[0,0,.5,0,0,.5]与[.5,0,.5,0,0,.5]，实际source绑定→Program/tail/ordinary→main/seal/GPU、零截断及排空闭合；不把typed UV当GPU uniform反读。旧App由同身份签名clone保留，并非拿新构建冒作基线。

原3437487219自然5s、project/pkg摘要同矩阵，F142/request1/CB503145154304的112/114及135到main503154793344/seal/GPU并排空，完整地表/云/大气/时钟已看。没有活动作者embedded atlas命中、模型多帧、官方像素/性能或线性frame边缘等价资格。自有红绿/输入/源码/失败/整图/独审归`.artifacts/scene-material-atlas-source-frames-20261115`，原作者报告归`.artifacts/scene-evidence/runs/scene-material-atlas-source-frames-20261115`。最初非标准effect文件名未进入Program的独立角色断点，以及随后crop误用零sprite companion/重复PMA的载体失败均保留，不充作本坐标红例；前者另保最小未决包并列[队列](../roadmap/scene-open-breakpoint-queue.md)，本批合格App使用标准effect布局。

<a id="graph-canvas-sampling"></a>
### 材质画布采样

已发布的单 mip Graph 画布以线性等向性取样，沿现有 clamp 或 repeat 寻址。材质 PassEncoder 在准备绑定时使用实际候选的 `.provider(.graph)` 身份，原发布入口已证明画布格式、单 mip 与采样合同。资源身份比逻辑槽号、引用名或 mip 数量更准确。每个 PassEncoder 复用两种寻址状态，沿原 sampler 描述器构造；资产、独立 named 发布及其他来源沿原状态集保留 nearest 或线性各向异性。

退出共享 16× 对真实 Graph 画布的绑定，保作者坐标、显式 LOD、地址模式、纹理与 shader ABI。带 `fract` 的有效材质在边界可把隐式 footprint 扩展到相邻行；修改作者导数或全局降低各向异性会扩大语义和影响面。普通绘制与 terminal replay 共用同一绑定决定，附件读取转换及精确快照继续保已选 sampler。初始化失败沿原 PassEncoder 准备失败处理，无帧内创建、重试或发布改动。

验收用同输入的原文字环核圈外放射线与内环，实际 Graph 的 clamp/repeat 与非画布线性/nearest/mip 作为相邻输入和反例，再验独立作者画布与已验证的斜视多 mip 模型。具体画面和证据边界归[运行证据](runtime-evidence-current.md#circular-text-edges)。

<a id="source-channel-layout"></a>
### 数据图片的源通道布局

数据用途由实际 sampler 决定，图片布局由解码结果决定；不能要求 mask、normal、noise 等输入先具有颜色图片的 RGB/四通道形状。原 `SceneImageTextureUploader.sourceRGBA` 在资源准备入口消费实际 packed 8-bit RGB/RGBA、灰度/灰度加 alpha 及既有 padding/字节序，直接写入原 RGBA8 上传数据：灰度复制到 RGB，无 alpha 补 255，实际 alpha 与透明 RGB 保留。此转换不经 ICC、颜色 raster、反关联或重新解码，不为效果名、文件名或作者样本选路；复用原 mip uploader、Candidate、Catalog 和 sampler，无新增 owner、纹理副本或普通帧工作。

只替换原固定通道数量及灰度颜色用途限制；保持实际格式、stride/载荷边界、decode table、premultiplied、float、数据 resize 与未实现精度的消费边界。一个 authored mip 无法消费时仍不发布部分纹理，健康其他资源和后继保原局部失败。16-bit straight-albedo 的已有转换不扩大为数据精度资格。

验收使用原 loader 的混合灰度 JPEG/RGB mip 链、每级实际 GPU 读回、资源改名、透明 GA/RGBA 与 RGB/灰度及坏后续 mip；随后核原作者失败槽恢复真实材质、publication、下游采样和 terminal，另用受控 mask 值及独立作者邻例验证可见输出。输入布局转换成功不授全部颜色格式、任意特效或逐资产最终贡献。

<a id="tex-alpha-channel-priority"></a>
TEX bit19 是 `alphachannelpriority` 的打包元数据。现有 `SceneTextureSampling` 保留原始位，将 bit19 与已知通道元数据一起准入。实际像素格式继续归原解码，过滤与寻址继续由实际采样位决定。未知位和未支持的边界寻址保原失败范围。用同一 RG88 纹理的单 bit 正反例、改名引用、真实 Light Shafts 两个消费者的首帧与终端验证，另验相邻健康作者。

<a id="framebuffer-source-declarations"></a>
### Framebuffer 来源与声明依赖

RenderDescriptor 提名声明 passthrough、单一 source pass 和 typed framebuffer 输入的模型；RuntimeCatalog 将 source Program 的候选限定为本层 slot0 `sceneBackground`。主画布的 PMA 传输与着色器的直色读取独立。已准入的独立 source 在冷变体保留候选的 PMA 用途，颜色边界按实际 publication 适配，准备直接消费该变体结果。效果背景、数据、普通资产、命名层与其他来源各保原役；同层、帧和纹理身份在借用处核。原几何、render state、子层及透视范围保持。

图层的 `dependencyLayerIDs` / `authoredDependencies` 不替换 source material 的输入，非空声明不能独立取消合法 source。effect 真正采样的 named 输入继续由已选 Program/DependencyPlan、当帧预约、供货及局部失败承接；不把当前 main prefix 冒充某个命名层的最终输出。声明指向较晚层也不移动本层 source 的作者捕获点。Descriptor 与 Catalog 的两处空依赖许可退出，其余准备、资源与实际读取仍归原 owner，不新建状态或普通帧校验。

验证沿原角色解析门和 native-world App：无依赖、只声明早层、只声明晚层及资源改名保持 source/effect/父变换/深度像素和健康 peer；错用 named 资源保自身输入语义。独立 Metal 门向真实主纹理写非满 alpha 的 PMA，核 source 输出、effect 及错帧/错消费者/错纹理；保数据反例和独立真实作者。热显隐沿各自现役入口。

目标租借在自身不可变资源表内投影作者 FBO 和物理 token 描述一次。普通帧直接借用该投影，发布按 token 找描述，不反复扫全表。只有 complete plan、物理分配代次和资源映射均与上一已验状态相同，才跳过静态分配复核；新代次、坏绑定、history rehydrate 与 GPU 纹理核对仍走原局部失败边界。

<a id="shared-source-image-scroll"></a>
骨骼图片源材质读取绑定姿态的法线与带手性切线。80 字节 MDL 顶点沿原骨骼索引与权重流上传这两个属性，变换交给作者顶点程序。没有方向流的平面网格使用局部正 Z 与正 X 基。终端网格仍只应用一次姿态，普通四边形不获得网格属性。

### 共享图片源材质的滚动与作者值

经现有接口证明的单纹理调色材质，有限的静态 UV 滚动值交给完整 source Program，以原时钟、采样和颜色参数生成共享来源。只有零滚动且其他参数中性时才可降为直接合成。完整 Program 中，解析后的属性目录未定义直接属性时使用已验证的作者值，颜色脚本仍以该值为输入。已声明的属性沿现 typed writer，错型、冲突、缺作者值和不支持的动态滚动保局部拒绝。

先由原材质与属性准备确定 writer，再由原 Program 与资源模板把同一来源交给静态层和动态实例。撤掉完整 Program 的零滚动门，保留直接合成的限制。不以已载入的纹理代替材质，不新增运行期资源或缓存。验收核非零滚动与重命名、合法 live writer、缺定义 fallback、坏声明、零滚动邻例及同素材独立作者；官版原包 16:9 预览用于确认内圈位置和可见性，逐像素与滚动相位另需匹配输入。

已有 SceneScript 创建需求的完整源材质，允许用初始隐藏的合法作者层作为共享材质原型。原型的可见性不决定资源是否可准备。按同一 scoped 模型、首个作者层和现有材质形状完成编译与模板发布，供原 init 构造独立层；作者层显隐和各实例自身显隐分别沿原 typed 值消费。直接合成及无创建需求的隐藏来源保原边界，不重试 init、增加热编译或把创建者的显隐附加给独立实例。验收对照有音频的官版默认及两次热更、真实本机创建与同 Surface 更新、改名和无需求反例，并保原已显示的共享材质。

<a id="named-input-ownership"></a>
### Named 输入与发布

多来源输入由实际 prepared 资源接口决定。作者声明保原 effect/pass/slot 顺序；所选模板与已准备变体的实际 sampler、Resolution 等资源需求决定外部输入，graph `previous` 覆盖的 provenance 和变体死槽不额外获得 provider owner。准备与热更新沿原 Catalog、Program fold 和 DependencyPlan，不新增许可 token、registry 或第二次完整编译。

输入接口的槽位与名称和变体内的通道用法分别归属。PMA、straight 与数据变体可以有不同的已编译通道事实；相同资源接口不能因这些事实不同而整体拒绝。颜色适配与局部失败证明消费实际生效的 typed ABI，不以编译 profile 名称或未被实际 emitter 采用的旧标志授予许可。

定义 material 的输入与 instance override 共同形成实际绑定；没有 override 不表示没有 pass 或 named 输入。原 prepared graph/material 保定义 pass 的来源，候选资源准备沿同一 typed 引用形成，实际编译再收敛需求，不能要求作者重复填写 instance textures 才能获得 provider。

冷启动关闭的普通 effect 沿[输入准备合同](runtime-input-property-coverage.md#properties)保留真实 Program 与 Binding，不再因 DirectBool 来源加一层整层 named consumer/声明依赖禁令。准备仍以实际 graph 和停用拓扑为准；本帧需求沿[唯一 activation 与 slot 投影](#named-source-execution-cuts)选择，潜在输入不取得执行权，其他活动 slot 也不能使停用 slot 重入。standalone utility 与 provider 的现有准备边界保持；真实入口与 off/on/off 像素结果归[运行证据](runtime-evidence-current.md)。

隐藏、无子层、无 utility 且无声明依赖的普通 text 保留自身 named 来源，不因存在活动效果取消 carrier。复用现有 imageLayerBlend 与实际 active effect 推导的 requiredGraphProvider 集合：有 FramePlan 时经原 Program 执行并发布 graph-final，不能以 raw glyph 捕获冒称效果执行；没有 Program 时的精确 base-source fail-soft 与图内局部旁路仍沿原 owner，保留实际降级事实。text 的 ready source、PMA、已接受 graph extent、frame epoch 与 ledger/publication 生命周期保持，visible effectful text 和其他来源域不随此范围开放。可区分着色效果、改名及缺资源/补资源的真实输出见[运行证据](runtime-evidence-current.md)；material 纹理键不授隐式文字资源；未绑定可选输入的 Resolution 数值由[原 shader 准备合同](#unbound-texture-resolution)处理，作者当前执行与画面资格归运行证据。

- 材质编译负责 shader、combo、颜色/数据角色、uniform 与真实采样；资源计划只负责精确 provider、投影/来源能力、依赖顺序和循环。可执行的普通 solid/image 与 utility 消费同一有序资源向量，不按效果名、blend combo、固定槽数或 pass0/slot1 放行。同一 provider 多槽保每个 consumer 身份，共用原 publication；前向隐藏 graph 读取同一上游的多个 primary 槽也沿原有序 Binding 和供货闭包执行，不再以引用数一为条件。单来源的既有直接合成语义不能被当作任意 shader 的执行替身。
- 冷编译一次遍历作者 effect/pass/slot，分别保留当前直接具名输入及候选（初始隐藏或合法可选纹理回退）及各自作者顺序、重数。同一次启动材质准入把分类结果交给依赖计划与候选 Binding，避免重复扫描；候选不因此获执行权，整项目不增加长期缓存。
- 冷准备按作者的 effect/pass/slot 建立具名引用临时桶，首个匹配位置消费原桶并维持同槽候选顺序及重数。不把作者 ID 当排序键；未知槽、重复 effect 的原歧义拒绝、definition 与 instance 先后和实际 Program 供货判定不变，也不留逐帧索引。
- Aggregate 在准备入口形成唯一有序 Binding 数组，slot 留在各 Binding 中；不另存作者顺序数组，不在每帧重建 Dictionary/Set 认证静态结构。Program fold 按实际 stage/slot 消费多个输入，成功 stage 与局部旁路分别形成当前需求；失效输入不能借首 provider、错误槽或其他 publication 顶替。
- Runtime 只消费该准备结果，并在实际资源处核当前 activation、epoch、publication、纹理及 pin。缺供货使真正依赖它的 operation 局部保 previous-current，健康后继继续；跨帧/错误纹理不能进入普通视觉失败路径。现有 provider 尚无 source/graph 消费者、secondary、forward 依赖顺序或局部投影不成立时，保其具体缺口，不靠清除元数据假装支持。

原提交 ledger 在 named 输入预约到实际 publication 之间保本帧 request、原 targets、该层准备时的 previous tails 及原 pool/观测输入。正常帧仍只准备一次命令；只有实际供货缩成原向量的严格子集、存留资源身份未漂移且尚未编码时，才沿原 Executor 用同一 frame、Program、leases 和 clock 重准备本层，更新原 blueprint/tails。原 commit 保有 history 完整 swap 环的 pin，恢复只消费其覆盖的真实 token；不二次提交 allocation，不预生成备用命令或新建恢复 owner。上下文在原 ledger 编码/终态退出时释放。普通语义/失供货回退由实际入口的 typed 分类与已准备 rollback 拓扑决定，不用 failure 字符串名单重新认证。

Utility graph provider 在原 utility 触发点取 source、执行与发布，不再由普通 provider prepass 重复执行。原 compositor 的发布回调消费同一 graph ticket；当前可见输出继续主合成，隐藏输出只完成 named publication。发布统计的 named/visible 类别不改变取源时机。普通供货缺失沿既有局部 discard，错误 identity 仍拒绝；不以 alpha=0 代替隐藏，也不另存可见状态或恢复命令。

回归沿[依赖计划](../../../script/tests/scene/test_scene_dependency_render_plan.py)、[真实 Metal 执行](../../../script/tests/scene/test_scene_resolved_material_graph_executor.py)、[提交生命周期](../../../script/tests/scene/test_scene_resolved_material_runtime_bridge.py)和[签名 App 输入贡献](../../../script/tests/scene/test_scene_mixed_provider_abi_integration.py)分别核对准备、供货、执行与像素。绑定或非黑不足以证明每个输入贡献；实际覆盖与未取得的资格归[运行证据](runtime-evidence-current.md#coverage)。

<a id="base-material-named-slot-zero"></a>
### 基材质 slot 0 的具名来源

中性 solid 实例的 slot 0 可引用另一层的 primary 具名输出，并可用一个已声明的用户纹理覆盖。同一基材质绑定保留 typed named identity 和可选覆盖。启动沿现有依赖计划安排直接颜色供货，按作者消费位置读取当帧完整发布。就绪的用户纹理优先，依赖计划省去只供该实例使用的具名捕获。清空、等待或无可用覆盖时回到具名输出。具名未供货只省略该层的基材质绘制。编译器只准入单 slot、dependency 恰指向 provider、无 effects/utility/puppet 的 solid consumer，以及无 effects/dependency/child/parent/utility、无独立 material instance 的 image/solid leaf provider；实例 combos 限 version 1–2。

中性 solid 实例通过依赖计划消费独立来源。普通 image 沿已有 image 捕获保留贴图颜色、alpha 表示、序列帧取样与视频时钟，多个消费者共享同一发布。已准入的独立自定义材质由实际 slot 0 需求触发现有 source-material 准备，当前帧未完成时局部缺供。普通 solid 沿已有 solid 捕获。与独立模型 albedo 共享同一 `.primary` 时沿用模型发布，slot 0 读取同一目标，不另建捕获；provider 带独立 material instance 时拒绝准入。图层合成、子层与 effect 执行沿各自的原准入边界。实例的 typed 缺省来源由原候选选择和帧解析消费。

回归覆盖改名、前向来源、共享 image/solid 捕获、隐藏材质、序列帧、secondary 拒绝、空覆盖和 provider material instance 拒绝。用户纹理就绪/清空、同一会话切换及视频帧由产品入口证据单独核验，不把集成 fixture 当作这些路径的证明。

<a id="named-optional-media-sampler"></a>
### 普通采样槽的具名图与可选媒体封面

普通色图采样槽若先声明 primary named 输出，再以 `usertextures` 声明可选系统媒体封面，沿既有 mixed-provider 合同在准备期保留两个候选及其输入表示。原具名图供货为关联 alpha 的色图，由 Program 的颜色边界解关联；就绪的封面用其保留通道的 RGBA 资源。封面缺失或尚未就绪继续取具名图，实际选中槽沿原依赖计划供货并校验帧资源。本次只扩充已知媒体封面及无其他明确纹理用途的普通槽，原显式数据模式、真实缺源和循环保各自边界。原候选排序、两种已准备输入、唯一依赖 owner 和帧内选择逻辑继续使用，不增每帧状态、下载或副本。

3773733034、3773806275 在官版 Wallpaper Engine 2.8.0.42 无媒体会话时均显示作者图。旧版在准备期拒绝候选 `texture-purpose-unproven`，直接出白。签名 Debug `cd209e78…a58f` 的两个未改原包均有具名绑定、原着色器 Metal 终图和正常排空。两个局部区域的蓝色纹理由 0 像素分别增到 149 和 627，动态相位未对齐。本机 Metal 回绘的两种等效表达式和改槽变体中，半透明蓝图、红封面、清除后蓝图均只关联一次 alpha；法线与登记噪声用途反例仍局部回退。独立原包 3603711180 同构建出图及排空通过。3662390671 默认属性下 Shimmer 隐藏，出图及排空有效，通用检测仍报计划具名数量不足。官版活动媒体会话未获得，封面切换由本机受控输入证实。收据与局部裁片归 `.artifacts/tmp/scene-cube-ordinary-media-20261202/verification.json`。

<a id="named-parent-base"></a>
### 普通父层的自身 named 输出

普通 image 的 primary named 输入表示该层自身的本地输出，transform 子层不自动成为它的纹理成员；父子变换边与 shader 读取边分别归属。原准备链已确定可独立读取的无效果 image base，不因持有子层而失去来源。可见 image 的实际 effect 输出也由原 graph 发布，不能退回原图；普通 image、Puppet、utility composition 和显式 subtree 各沿自己的实际 source 消费者。

冷准备在原 DependencyPlan 的来源谓词与 Binding 选择承接此区别。普通 base 及已有可消费 graph-final 的可见 image 不受 leaf-only 限制，generic 与 legacy 使用同一来源结论；其他来源只按自身实际消费者判定，不按父子数量建立许可，不新增来源类型、状态、renderer 或子树遍历。保真实 shader 自引用/依赖循环与 secondary、缺供货及不匹配资源边界。Runtime 复用同一 provider reservation、当帧 selected candidate、UV/sampling/颜色表示及原捕获/发布；只捕获父自身一次，父主合成及子层继续原作者次序，不重入读取父层的 child。视频由当前 candidate 内容代次供货，不额外复制视频池或重启播放。graph 来源使用原 required-provider 集合和 source route，raw 捕获入口不得代它供货；原 compositor 将同一 ledger 的最终输出发布到已预约 named target 后完成作者位主合成，不重复执行 graph，不从纹理别名推断无复制。首次范围为已可满足的可见来源；forward 可见期限、hidden graph、真实父图依赖及 utility/Puppet 域分别验证，不能因本条顺带改准入。

验收沿原依赖计划、真实 publication 与 App 门，覆盖含健康 child 的父层、child 与外部 reader、ID/资源/槽位改名、真实循环/缺源、原 leaf 邻例及健康后继；graph 使用非 identity 颜色变换及同来源双槽不同 UV，区分 raw 替身、子层混入和单槽偷代。核单次父 graph、作者位 main 及实际 publication→sampler；父 main 消费后工作 target 可合法复用，不以所有 target 必须不同作为权限。作者样本核实际纹理→sampler→main/GPU，动态视频另核当前帧更新。官方自有静态场景的无效果/颜色置换对照只授自身输出排除独立子层的范围，不授 alpha/tint、任意 graph-parent、utility subtree、视频时序或逐像素一致；实际结果由运行证据拥有。

<a id="independent-named-source"></a>
### 独立来源的 named 发布

无效果 Sprite 被读取时，当帧基图从同一播放时间取 UV、采样器和像素范围。预约与原捕获使用这份帧样本，发布局部纹理，隐藏层仍不进入主合成。普通图片和已执行图输出沿各自原来源。无可用帧只丢受影响的输入。验收含两相位、改名、缺源和独立静态对照。

来源是否依赖合成顺序，由它真正读取的内容决定。普通图片、文字、solid 的独立来源与 geometry 沿原捕获器发布；没有成员、没有效果的 composition 在 `copyBackground=false` 时拥有透明空来源。它不读取 enclosing attachment，按需直接清原 reserved named target 并发布，不造空 Program、graph ticket、group target 或第二份纹理。已预约的空来源只消费原 target 尺寸，不因局部画布与主屏投影不同而重算捕获尺寸。solid 消费 candidate 的真实颜色表示，straight RGB 在捕获时关联自身 alpha 后发布 PMA；已有 PMA 不重复关联，并保真实 source texture 与本帧 tint/alpha。不能因 provider 位于 consumer 后面就被 kind 白名单拒绝。effectful provider 仍消费实际 graph 输出，不能以清空或 base texture 冒充材质结果。

原截点计划决定独立来源的提前或作者位捕获。作者位只消费本帧被请求的来源，停用或隐藏消费者的冷声明不触发捕获。读取 attachment prefix 或成员 subtree 的来源保原取源截点。执行计划使用 utility 展开顺序与原捕获 trigger；cold candidate 的准入仍使用原始 renderOrder，二者的准入差异尚未统一。独立来源的提前准备不改变作者主合成顺序。后置 Composition 的历史读取沿[独立设计](#forward-composition-named-epoch)处理。

缺 source 或普通编码失败只使消费它的 operation 保 previous-current，健康后继继续；错误 epoch、resource、content、extent 与 pin 仍由原发布/资源入口拒绝。验收沿现有依赖计划、composition source 与签名 App 门：前/后置 solid 同像素，资源/ID/槽位改名、真实 alpha/tint、无效果透明来源与彩色 enclosing prefix 可区分，缺源及健康 peer 有正反例。无需求不分配或发布；原作者定向复验只授实际 source→publication→sampler→terminal 链，不外推背景前缀取时或逐资产最终贡献。

<a id="named-geometry-local-raster"></a>
### Named 来源的局部色图

Geometry 的 primary named 输入表示 provider 自身的 authored-local 色图：当前 pose/mesh 采原 graph-final 色源，在 `authoredSize` 居中的矩形内沿原 Y 方向和覆盖规则绘制，透明区保留。world、camera、parallax 与 consumer placement 不进入这张共享图；provider 与 consumer 的作者位主合成仍各自消费原变换。作者 Program 用自身 UV、纹理 Resolution 及作者 offset/scale 等参数采样，不隐式要求两层世界矩阵相等，也不自动做世界重投影。

普通非solid图层的 graph-final named 来源同样按已解析的 layer-local source extent 准备效果目标。原 FramePreflight 用已有 requiresGraphOutputCapture 事实区分共享供货与普通显示：前者不把 world 矩阵列长、camera 或 parent 缩放混入纹理长宽；后者保原量化向上取整的显示密度，避免已有可见字符放大后模糊。保原 source extent/Resolution、captured matrix、Program、唯一 graph/named 发布与最终 compositor placement，2048等比限额不变。不新增每消费者纹理或缓存；退出命名图像先按世界尺寸拉宽再等比压成薄条的旧目标选择。真实分配失败仍走原局部失败，坏epoch/来源不放行。

预约与实际 publication 复用原 provider/epoch 唯一 target。沿既有 named 资源约定，physical 与 mapped 均为实际 raster 像素尺寸，UV 为 identity；超过 pool 的2048边长时等比缩小 target，投影仍用 authoredSize，不能用 target 像素重新缩放 mesh。所选 candidate 在预约和发布时提供相同 metadata；本条不改变全局 Resolution、reduction 或作者参数单位，也不把 raw atlas 冒充已执行 geometry/FX 的色图。

Geometry 的 authored 宽高在 named 预约时须在原像素容差内且可表示为整数；超出整数范围的有限值仍是无效局部范围，不终止宿主。未超过范围的大画布保原 2048 等比限制与作者设计单位。普通投影范围用同一四角极值规则；Utility 已算出的三个投影角直接给范围计算，只补第四角，不改投影、UV 或实际资源身份。

原 GeometryProduct、FrameRuntime、Program 与唯一 compositor 分别承接 source/pose、预约发布、取样和作者位输出，不新增坐标 owner、consumer 专属 target 或缓存。退役仅供旧 exact-placement 准入使用的两套世界 MVP 比较及传递/计算；owner、安装 generation/atlas、有效 authored extent、当前 pose、frame epoch、graph 色源尺寸与真实 encode/资源寿命边界保留。缺源或普通视觉失败沿原局部降级；错误身份不能借此通放。

普通graph供货另用真实隐藏provider→effect→named→模型的非恒条带，核直接缩放与等价父层缩放/ID/资源/变量改名后，纹理extent及模型像素保持；健康后缀/阴影和raw无效果供货不变，非named普通图层仍保原显示密度。实际水滴93必须由3840×1920源得到2048×1024 graph/named并供115恢复细线；不改作者scale、素材、调色或算法参数。独立作者另核主合成与GPU，不由尺寸恢复自动授官方RGB一致或尖端发光已修。

验收复用原 native/Metal 门，核局部 raster 的 within/over-cap 尺寸、共享 target、可区分 graph 与 atlas 的像素及不同 consumer placement，保坏 owner/source/generation/extent、过期帧与 pose/encode 失败反例。签名 App 必须看到真实 provider publication→所选 Program sampler→主合成/GPU/PNG/排空，另核资源/变量改名与独立作者；Ready 或退掉消费层不算该链恢复。任意世界重投影、局部范围外几何及官方逐像素一致不由本条授予。

<a id="childless-composition-local-effect-raster"></a>
### 无子 Composition 的局部效果栅格

无子 Composition 在作者位取主画布，原 UV、TRS 和相机决定取样与摆位，作者局部尺寸定义栅格。`g_TextureNResolution` 取真实物理与映射尺寸，`g_TexelSize` 属画面。首段单节点、全覆盖且无局部目标时可与截取共用 encoder。冷准备证明截取槽同像素、片元独立，只为该节点预热附件变体。实际绑定为等规格的原截取时，在材质终图截取，再用原材质无混合读 `color(0)`。独立物理槽仍按原纹理和采样器读取，若另一槽引用被省掉的截取纹理或写入目标则沿分开编码。后段只得到首段的局部结果，原量化、颜色表示、具名供货及历史规则保持。首段停用、局部覆盖或准备失败使用原事务。

正交无成员、取主画布且有作者尺寸时，FramePreflight 按精确目标偏好与原子预算预约同栅格捕获和 graph pair。超常用2048时按原顺序共享一个异尺寸档；超硬限、预算拒绝及历史保等比限额。停用透传保栅格；组、显式来源、透视或主附件重放各沿自身路径。

验收截点、改名、局部/非等比、超2048采样和超限，合并另验完整 HDR/SDR 像素、非同像素、独立作者和整景成本。344格距与314弧仍沿实图核。

<a id="plain-project-color-blend"></a>
### 无效果 Project 的作者位颜色混合

顶层正交无成员的 Project 若复制背景且作者选择非零颜色混合，从自己的作者位取得当前画布前缀并回绘。裁取和放置由原场景正交画幅与 Project 变换决定，独立的 size 字段不裁这个画布。已测 mode30 用同一前缀作为层色和底色，全幅无效果时默认与 alpha .5 的结果相同。无混合、关闭背景复制和隐藏层保已有无写入行为。

由原 Utility plan 建立当帧有效的截点。原 Utility renderer 捕获一次来源，再交唯一 compositor 与已有颜色混合公式。不建空 Program、独立缓存或第二输出，保留目标 alias、失败与已接入的效果/组/具名边界。验收沿原作者根与整景，比较开启、常规模式、关闭取源、移到来源前、透明度和局部放置；另查改名及独立真实 Project。

<a id="solid-background-local-effect-raster"></a>
### 读取当前主画布的固体局部效果链

顶层正交、普通混合固体的连续颜色链以作者显式局部尺寸分配工作纹理。纯色底的单像素供货只提供颜色。效果从 `SceneLayerEffectSourceExtent` 得到真实捕获和 graph pair 尺寸，纹理 Resolution 沿原选中资源填写。摄像机、缩放和最终合成四角仍由原放置链提供。已准备的只读主画布 companion 在作者截点绑定原附件。

冷准备复用普通颜色链的单段材质、无历史目标、无清除与合成节点等事实，含已经确认只复制当前内容的关闭阶段。具有此背景输入的独立固体采用作者工作尺寸，经原离屏 graph 和唯一 compositor 输出，末材另按[放置空间同像素合同](#solid-background-same-pixel-tail)判定。原分配、颜色表示、失败和资源归还职责保持原 owner。具名、显式 FBO、已有基础材质供货、非纯色、组成员、透视及异常尺寸沿原路径。

验收以同覆盖四角的256²/384×192、固定圆线、真实 PCM 与当前主画布输入实测。核实际源/工作纹理、两个输入同帧供货及完整画面，另查带尾部关闭阶段的独立作者和读背景的普通图片反例。32档供值归[共享音频设计](../../architecture/system-audio-spectrum-design.md)。

<a id="solid-background-same-pixel-tail"></a>
### 固体末材读取主画布的同像素前缀

普通正交固体继续在作者尺寸执行前段。最后一个实际颜色材质若只在当前输出像素读取主图前缀，可复用原 `placementTail` 直接合成。冷准备从唯一已解析的背景槽取得输入，要求所有该槽采样都是同一无偏移投影式。顶点供给同一位置的齐次裁剪坐标，片元透视除法、Y 方向和到0…1的映射与主附件 viewport 一致。该证明独立于材质、资源路径、变量名及槽号。正常选中版本用原通用 Program，已证版本派生原附件读取入口。已有普通编译缓存可用，只在需要判断的背景输入上准备派生。

实际目标为同一帧 MainPass，顶点放置矩阵和背景投影矩阵须相同。源身份保留给逻辑 Resolution 与提交检查，物理读通过已有 Metal `color(0)` 输入，只替换该槽的已证采样。其它槽仍按原绑定与别名规则校验，前级输入继续读上一阶段的局部纹理。原 Graph 及一次性票交由唯一 compositor 消费，退出末材离屏写和普通回绘。该路径复用现有的前缀和附件。非同像素、前段活跃背景读取、多个活跃背景输入、后继依赖、具名、组、透视或准备失败均使用现有局部输出。

作者以属性互斥切换多个末材时，背景准备保留每个实际材料的槽。普通可见根固体沿作者顺序准备可直接回绘的材料。选中本帧最后的活跃材料时，后面的节点必须是已证无历史、无 FBO、无外部消费者的单段入口复制，且已有 activation 决策确认为关闭。作者排列的静态末项及潜在槽总数让位于实际活跃段及其槽。前段保持作者局部尺寸，选中材料和同像素背景在主画布执行一次。只有实际走回绘才省略尾部复制，失败继续完整局部链。继续复用现有 activation、租约、提交票与回绘 encoder。准备期间核实际回绘段与其有序租约；未执行尾部没有资源发布或历史。

验收以同物理画幅的官方及本机原帧，核不同局部尺寸的导数、真实槽、主色前绘和独立后绘、一次终端写及 GPU 完成。改名、投影等价表达式、位移或过滤反例及独立作者沿实际路径验证。取样替代只在支持现有 attachment ABI 的 GPU 生效。比较原 GPU 阶段及主目标成本，分开截图与性能计时。整张主图复制可作为对照，采用前须证明可见收益与成本。

3721300967 原包默认第 1 档原先在 256² 内画环并经过两次关闭段透传。签名 Debug `f4276e32…bde8` 仍用 256² 运行前段，末材改用主附件 3024×1964 的放置栅格，按原回绘输入组合一次。原包同窗 1→2→3→1 的匹配 GPU 截图实际选择对应段。重命名着色器和投影等价式保持，双活跃背景反例各绘在 256²。独立原包 3612940332 的原终段继续使用主附件。同一片元的固定白线诊断在实物 960×624 的本机窗口中，条件链和移除关闭段的诊断副本逐像素一样。强度至少 192 的角度桶从仅在局部合成时的 90/360 增到 360/360。官版 2.8.0.42 的条件链与移除关闭段两臂在 960×623 各两帧，环区 155800 个 JPEG 解码像素的 RGB 一致，角度桶均为 360/360，同阈值像素为官版 1668、本机 1692。原包同一 137 Hz PCM 的画面也已捕获，动态频谱与前景遮挡尚无逐帧颜色对等结论。测量、夹具与排空归 `.artifacts/tmp/scene-ring-placement-20261202/verification.json`。

<a id="isolated-image-source-density"></a>
### 独立图像末材的来源密度

可在放置空间重放的普通根图像单段 SDR Program，在标准链缩小含 mip 来源且映射面积不超标准平方预算时，优先以实际来源网格捕获。FramePreflight 在活跃材质中按作者顺序选可共享档，沿原池分配，失败回标准档。画布四角、UV、颜色与唯一合成保持。具名、背景、历史、多段、HDR、组或几何图集沿原路径。以原 Waterwaves 位置、零位移、改名、热关、独立作者及预算失败的终图和目标成本验证。

### 直接绘制的作者四角

透明无源 Quad 的已准入四角按原 p0→p3 次序读取当前快照；首个无效值即拒该层。按原 Double 转向拒塌陷、交叉和非有限，正反绕向都保留。Float 界值取首个等值，保符号零、画布单位和原矩阵算序。帧预备直接传原四个值和矩阵，不建临时点、轴或矩阵数组；固定方形回退、租约、像素取整和顶点 ABI 不变。

已准备的宿主投影矩阵按原四列写入 64 字节 uniform，指针和画幅直接写原两个 Float。有限性、越界拒绝、指针夹取及各分量位模式不变，数据进入原反射布局；不额外发布数值，也不改作者常量、动态输入或频谱编码。

<a id="root-quad-current-color-blend"></a>
### 普通四边形的主色混合

根主图恒正 W 的普通 quad 经 `color(0)` 混合，须单采样、格式支持且来源独立。无子 Composition 共用。其它用原快照。[Metal imageblock](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)。<br><a id="puppet-background-footprint"></a>高级混合 Puppet 保冻结背景。原静态网格准备或动画顶点装配只为该混合求 XY 界，与同帧网格发布。根主图恒正 W 用当前 MVP 投影四角，在原坐标外扩复制；组、变 W、界不可用走全图。没有新池或读回。

两格式与全图快照逐像素比，含重叠、移动、镜像、裁边和回退。原367核实呈及驻留，独立作者核实际终图。

<a id="zero-alpha-private-graph"></a>
### 保留来源覆盖的私有图省略零透明度帧

3673609113 的片头淡出后，根 Puppet 1098 和普通图像 2030 的私有颜色图在实际零覆盖时只会回写原背景。1098 的 Tint 及 2030 的 Tint→Shimmer，固定 12 秒各与隐藏图层的对照等像素。图层可见的阶段须继续使用原图，任何效果写入 alpha 均可能在作者图层 alpha 为零时重建覆盖。

复用已缓存的 sampled RGBA carrier 和原选槽事实。直采样的载体须在顶层初始化并作为终端输出，期间只允许访问 RGB 成员。整向量逸出、下标改写和经别名的覆盖缺少此证明。原编译将载体槽绑定到实际 effect ingress，显式图槽与隐式 alias 按准备身份裁决。冷图依次核对捕获源及上一阶段输出，每段限单一终端颜色节点、透明清底的全通道覆盖和已准备的保 alpha 变体，动态启停沿原直通。无历史、copy/clear、具名供货、主色背景或环境依赖。退出在 Tint 类限定颜色混合结构上搭载的 alpha 许可。

仍由原帧入口只筛已准备身份，须精确 alpha 零、无分组合成、雾、终端深度或活动 capture consumer，几何和普通图像都消费原规则。原终端用同一混合语义辨认零覆盖恒等模式，精确零直接取当前背景，避免未显示的直色 NaN 污染前缀。Min/Max、Soft Light 与 HSL 沿原合成。先退出本帧图目标分配与所有私有编码，再由唯一有序合成保留层、动画、pose、资源和后继截点。不新增池、PSO、帧解析或画面路径。

验收核实际出图的早段、精确零、改名/等价成员、重写 alpha、深度及旁路；独立作者核真实终端。原包按同时间与真实主图对照省去的阶段，保两级作者历史。低观察同配置按交错帧分布评价可比成本。

<a id="scaled-image-framebuffers"></a>
### 普通根图像的相对帧缓冲

普通根图像的相对 FBO 取有界作者尺寸，独立于放置、TEX padding 和 mask。绝对、fit、子层、几何及 pair 保原规则。<br><a id="project-scaled-framebuffers"></a>正交场景无成员、无历史的根 Project 从主图取色时，非单位 scale 从作者层尺寸先缩再限长边，保捕获与 pair。省略和 scale=1 仍等价。原双档提交在容量不足时选原计划，两档 memo 不互相替换。Shader 读物理尺寸。验收预算、改名、真读写、365 内外圈及独立 SDR。官方上限与组合 Project 待证。

<a id="placement-only-composition-tail"></a>
### 透明 Composition 的末材放置栅格

顶层正交、无成员且关闭背景复制的透明 Composition，原作者尺寸继续供应 source、前段和各自的 FBO。最后一个实际作者阶段若只有一段能在放置空间绘制的普通颜色 Program，且没有命名发布者或同附件采样，冷准备标记其输出职责为直接合成。正常与 Additive 沿原终点的颜色表示/混合状态，当前透明底、纹理 Resolution、作者参数和放置四角沿原消费者。一般主画布来源仍区分真正同附件输入和透明局部来源；来源路由名不决定末端采样类型。

编译与 Graph 各承担一次阶段选择。只准备标记的末材，输出输入是前一阶段真实 pair 与其他已准备资源，目标为当前 MainPass。末材经原一次性 ticket 写入 compositor 后才完成。启用时退出末材离屏写和相应的普通颜色回绘，不引入中间复制、第二次执行、目标池或缓存。前段已有目标、资源 pin 和历史提交保持原 owner。直接输出没有可供其它层读取的末段色纹理，依赖目录和运行诊断按实际输出建模。真正使用记录纹理的图继续发布原产物。

失去资格、作者热关、缺资源或末材不支持时沿原局部链执行，前段结果保留。保原透明和深度邻例及捕获截点；渲染开始后失败服从当前主图提交边界。验收同一固定输入下用实际 Resolution、UV导数和同坐标LOD核独立的工作与放置尺寸。实测带前置半尺寸 FBO 的末段正常滚动，末材只编码一次；同时验证关末段、改名、真实独立 Composition、普通透明叠加以及当前画布/具名/历史的真实输入反例。

<a id="background-capture-addressing"></a>
### 画布捕获的边缘寻址

按现有 UV 从实际当前附件复制局部背景时，附件自身的有限范围使用 clamp-to-edge。离屏 quad 的坐标保持，越界区域延伸该次捕获的边缘。作者图层与 Program 保留声明的过滤、重复和效果局部坐标，Scroll 继续按自身周期取样。原 FramePreflight 在固定 source capture 绑定时选择边缘寻址，显式 framebuffer material 的采样继续由其 Program 处理。复用同一源、目标和提交，退出把普通图层 repeat 沿用于附件复制的旧边界。

用两侧不同的主画布核越界采样经作者 Program 又回到可见区，保改名、过滤、常规来源、组和透视邻例。原包以同 zoom、固定 Scroll 和 off 的实际末端区分左缘回卷、右缘延伸及完整作者画布预测。

<a id="effect-texture-plane-projection"></a>
### 效果纹理的投影深度

效果纹理的逆投影由当前输出 MVP 和一次 Double 逆矩阵准备。作者画布上的普通捕获图层按零深度画布平面确定屏幕 XY，再以画布 shader 眼位的固定距离沿视轴向里取点。CameraFrame 以实际投影给出该点的齐次深度与 W，并以零深度画布的 W 归一。只替换逆矩阵平移列，保原三列方向基、居中 XY 的二倍和正反矩阵 ABI。除 W、半幅及到 UV 的平移与翻转由作者 shader 处理。原生无画布和其他来源沿输出原点参考，CPU 指针沿原逆矩阵作射线与局部平面相交。

平面效果允许作者将 Z 缩放压到零。对已知平面且深度列全零的矩阵，只在逆投影输入内补一条裁剪深度轴 `(0,0,1,0)`，保留原平面两轴、位置、Clip Z 和 W。原 quad 的绘制矩阵仍直接来自作者变换。屏幕 XYW 可逆时，反投影的 XY 与 W 只依赖原平面映射，局部 Z 是相对于该平面的深度差。实际网格及原非零深度基沿严格逆，平面本身退化时仍走原失败路径。验收覆盖 Z=0 与常规正对、旋转、翻转、XY 塌陷及侧向零面积，并核原作者最终合成。

斜置景深视差只读取逆矩阵方向基。画布参考取点随作者姿态进入局部坐标，保持同一指针的 X-Ray 着点独立于几何 FOV 和正交／透视切换。验收用同包零强度底图的几何注册、着点和实际遮罩，保位置变化、正对、零强度、方向基与独立作者。[运行证据](runtime-evidence-current.md#xray-tilted-projection)。

<a id="named-source-execution-cuts"></a>
### Named 来源的执行截点设计

本帧没有可用自身来源的 graph 无法预约输入，排程时排除它的全部 effect 读取，避免唯一读者缺席仍创建无人消费的隐藏图层事务。共享来源按其余读者的实际需求排程，来源恢复后原绑定重新参与。缺少上游输入仍由对应操作局部处理。

来源的资源预约与内容就绪是两件事。读取 enclosing attachment 的 raw 来源只能在原作者捕获位置取得 prefix；独立图像、solid 和透明来源可以提前准备。同帧路径在真实前缀就绪后、合法读者编码前执行 P。过早的同帧读者局部缺 P，晚 D 仍取得正确结果；不提前发布降级 P。已资格的跨帧槽见[后置 Composition](#forward-composition-named-epoch)。

冷准备的前向独立性按完整 primary 输入集合判定，不按上游数量授许可。冷编译按 consumer 复用实际 reference 桶，保留原 slot 顺序、重复值及潜在来源的精确准入；已知 provider 的 reference 本身使 consumer 成为候选，不因隐藏层再反复扫描全图。较早 C 读取普通 hidden image graph P，P 的每条已选 reference 仍须属于实际 effect/pass/slot、指向原 active dependency 集合中的 primary provider，所有来源由原完整 ownership 闭包接纳。多边拓扑、来源最早位置和同截点排序复用原 Plan，缺一来源仍沿原局部 previous-current 处理；真实 self/cycle、未知 provider、secondary及可见 graph 作者位期限保持。

潜在 Binding 只表达现有来源可准备，不能把 material default 与 instance override 的候选并集当作实际背景读取。原冷候选入口只保已有来源种类、primary结构和前向期限；已支持的可见 graph 不因有活动效果而失去 carrier，退出把可见性作为前向整项禁令的旧关卡。最终 ProgramFirstStagesBackground 消费原 Loader/Finalizer 选中的 launch-active slot/candidate，决定 graph provider 是否真读背景；原完整依赖闭包、来源独立性及实际截点继续约束main/prefix时序，保secondary、自引用及cycle的拒绝。被更高优先实例资产替换的 `_rt_FullFrameBuffer` 不产生实际顺序依赖；真正选中它的 graph provider 继续局部拒绝。原 raw aggregate仍在相同结构 Binding 之后核完整 authored-order 独立性，legacy/staticModel、raw renderOrder、utility和background graph执行范围保持。不加阶段开关、第二套候选选择、持久状态或普通帧计算；原 activeTexturePaths并集及其重复准入退出。

验收沿原 Plan、真实 Loader/Finalizer、Metal 与签名 App：两源各自清零和交换、三项 primary 闭包、ID/资源/变量/槽位改名与上游顺序互换，核 A/B→P→C 单次执行及可区分像素。死 lower background另核显式albedo实例资产胜出与等价改名；真正选中背景、缺源、循环、跨层secondary及raw aggregate反例保持。健康suffix/peer与独立真实样本保回归，只得到potential/ready不算恢复。未找到精确作者命中时，仅授自有作者图实际合成，不宣称作者缺图恢复、官方像素或性能。

原 DependencyPlan 与 FrameRuntime 缓存当前根可达的 prepared DAG，使用 utility 展开后的实际顺序、已选 Binding、当前可见 graph 和 model 需求；候选来源准备顺序不是提交或编码顺序。来源准备阶段只供实际消费者：当准备好的变体需要 effect 投影矩阵，或已准备的 stage 有局部指针激活并且指针在当前屏时，最多求一次 MVP 逆矩阵。仅真实局部命中仍触发指针激活，不能用屏幕内标志替代。作者 g_PointerPosition / Last / State、时钟和频谱来自同一个 frame snapshot。准备预约原 group source，但不创建 graph ledger、bundle 或命令。原 StageCapability 的 prepared passthrough 事实与精确 slot 投影决定本帧不读取的依赖，不能把任意 false 或全局 pointer inside 当作局部取源证明。同一份 Decision 交 Executor 消费，不重新求值。取 ready publication 时也只消费同一份已准备的 binding/slot 选择；同 provider 的其他活跃槽已供货，不得使已停用槽重新进入向量。实际 epoch、纹理、内容或绑定漂移仍在原消费者拒绝，不以放宽一致性比较掩盖选择漏接。原 Coordinator 从唯一 prepared ledger 临时投影 slot 集合，经现有 Bridge/compositor facade 交普通 image、hidden graph provider 与 utility 的同一个 ready resolver；替换只表示全有/全无的 bypass getter。空集合表示当前可消费 ledger 没有预约外部输入，nil 表示没有当前可消费 ledger；不另存状态、不重求 activation，也不将 effect slot 投影应用于无该slot语义的 model albedo路径。实际截点计划同时给出 graph request/ledger 顺序、原预处理供货及每个作者位置前的供货列表，替代互相重叠的 preparation/global-forward 排序。普通 layer loop 只取本位置的列表，不做依赖遍历、source 分析或重复准备，不增加 phase registry、等待状态、第二份 graph 输出或历史分支。

计划只移除该消费者 Binding 的所有 referenceSlots 本帧均不被读取的边；同来源还有一个活跃槽就保留依赖。DAG 准备事实保持，实际截点 memo 比较这个小投影。计划先沿本帧无环绑定确定真实来源最早可用位置，再从消费者向上游传播可满足的请求。raw prefix 位置在 U 原捕获之后；没有合成顺序依赖的来源可用于预处理。可见 graph 自己的作者主位是执行期限，不能为等待更晚输入而推迟或丢弃其主输出；尚未可用的输入保持该消费者原局部失败语义。hidden graph 不为一个过早请求生成临时降级输出，保留给后续可满足的请求。model 的提前需求不能越过真实来源位置；独立 albedo 仍保原提前准备。

完成来源和 activation 准备后，才对实际选中的请求确定 shared/owned、预约外部输入并构建资源 bundle；未选中的候选不创建 ledger/命令。尺寸复用原 extent resolver 与 target policy，不以 desired size 冒充已接受 extent，不重复构建 graph。 同位置供货按原依赖顺序执行，ledger、tail 和实际 encode 使用同一顺序。只有实际 graph 提前执行而主合成在后的可见结果需要已有 owned pair；其他路径保原共享策略。原 raw 捕获器只在来源位置采样，提前列表不能读取空 prefix；较早消费者使用原 unavailable/strict-subset 路径，错误 epoch、纹理、pin 或回执仍由实际资源 owner 处理。正常晚到的同一预约纹理只填内容、一次执行，不触发重编译、二次 allocation 或重准备。准备期尚未到达的 graph 输入局部 unavailable，不以 provider 原图尺寸预约其未来 graph；已尝试但没有 graph plan 的来源仍保原 source fallback。aggregate 消费当帧层快照并保其他健康槽。

验收沿原 Plan、Coordinator 和签名 App 门，用 literal ROI 区分作者位、全局清色和读者前缀，保早/晚读者、独立透明来源、改名、取时环、健康后继和单次供货。普通 provider 使用原 layer 前截点，utility 保原 trigger 后执行。成员绘制降级仍保已计划的 offscreen 供货。后置 Composition 的特定源和时序由下节处理；其它成员图、背景图及同 trigger 后接普通 provider 分别验证。

<a id="forward-composition-named-epoch"></a>
### 后置 Composition 具名图的时序

同附件、顶层无子隐藏 Composition 的具名图仍在作者截点产生。早读者消费上一成功提交的主具名图，晚读者消费当帧图。开启背景复制时由原捕获取作者前缀，显式关闭时由原隔离组提供透明空源。两种来源共享截点、供货和历史目标，显式 framebuffer source 仍沿原路径。[官版与原作者对照](runtime-evidence-current.md#forward-composition-named-oracle)覆盖省略和显式 copy、透明起点及前后读者。

冷准备的 Binding 只保合法来源和实际 effect/pass/slot。新增透明来源的前向资格只覆盖隐藏层，保留可见层的原主画准备。原截点计划用 utility 展开后的生产和消费截点判早晚；同一 consumer 对同一 provider 的主槽共享该 consumer 截点。早槽只替换本帧排序中的读取关系，仍向 utility 作者位请求本帧写入。缺上一图不撤掉生产需求。作者位由既有 Composition 来源路由选定输入并运行 Program，只发布一次。具名图的作者位置在 Program 准备失败时仍有效，避免将无特效的透明原始源提前发布给早槽。隐藏提供层无法形成来源几何时沿原局部回退，健康层继续合成。保同帧准入与实际循环边界。

原 named target pool 仅为有实际早读需求的 provider 轮换两个成员，现有 graph-final 复制或降采样直接写候选。Coordinator 复用原供货回执和 GPU 完成顺序接纳准确目标、内容及生产代次。待退休但 GPU 仍持有的目标继续计入原池预算，沿原 submission 保存到终态；双成员预算不足只限早槽。候选服务本帧晚读者，历史读取保生产和消费的两个 epoch，在真实选中槽消费，避免覆盖当前 registry 的同名记录。沿已有完成栅栏约束有历史依赖的提交，纯晚读沿单成员原路径。同生命周期的 GPU 失败保上一成功，首帧无历史只对受影响槽降级。最后早槽停用、来源退休或重新分配时，撤销可读和在途回执提升资格，重新启用首帧为空。仅保晚读后重启早读的官版边界待验证。普通动态值不重置来源。没有额外整图复制或第二个 registry。

最近行为门覆盖目标池轮换、双成员容量不足、在途退休及截点、选槽切换。签名 App 的早/晚三块色标、原作者和相邻当帧供货由[运行证据](runtime-evidence-current.md#forward-composition-named-recovery)维护。

<a id="forward-graph-output-consumption"></a>
### 图输出的供货与作者位合成

前向可见来源复用本节原 ticket、cut schedule 与 owned pair，在真实消费者前只执行一次graph/named供货，仍在自己的作者位主合成；Geometry沿[局部色图](#named-geometry-local-raster)取同CB预先供好的pose，不另推进动画或用raw atlas顶替。早消费者、晚同来源消费者和provider主画必须核同epoch/texture及一次执行，保后继图对shared scratch的覆盖、选中main背景、真正缺源与cycle反例；已有不同空间的clipping准备继续由原submission释放，不为减少计数错误复用。

同帧 graph 结果完成 named 供货，不代表可见层已经完成作者位的主合成。原 Coordinator ledger 保留唯一 texture、content、ticket、history 与 pin；提前供货后的可见层在自己的作者位置借用该结果，沿原 final-composite 消费当前 placement、alpha、depth 和 fog。晚消费不重新 claim、解析依赖、取 layer source、执行 graph、分配或发布，不增加结果缓存、持久标志或第二输出 owner。原 `compositorConsumed` 区分主合成是否完成；晚到的主合成回执只接纳这一消费，不能用上游旧 candidate tails 覆盖已包含后继的 scheduled tails。

强引用和 submission pin 只保 GPU 对象寿命，不能阻止同 command buffer 的后继写入共享工作 pair。Preflight 复用 FrameRuntime 的候选 DAG，在实际来源与 activation 准备后解析唯一截点计划，并返回 SceneDrawing 供 layer loop 消费；仅实际提前执行、主合成在后的可见 graph 选择已有 owned pair，其余保持共享。原 `pairStorage` key、预算、memo、lease、回滚和 pin 承接这项寿命，不复制结果或新增缓存，也不把所有可见 graph 一律私有化。实际准备失败保原局部 fallback，不生成另一份执行排序。

静态 material 的 data 存储只描述成功输出，activation 或局部失败仍可保留之前的 color；分配前不能用它取消可见闭包的 owned 保护。最终内容在 Executor 准备完成后才确定，当前沿原有界 pair 分配保这一潜在消费，不增加扫描、内容缓存或后置复制。

可见 color 结果遇到普通 named publication miss 时，仍保已编码结果与原 lookup，供作者位合成；不伪称供货成功，也不沿 hidden discard 撤销有效主输出。hidden miss 保原局部回退，data 不进入颜色合成，错误资源或回执仍由实际 owner 拒绝最小不安全单元。供货可执行性取决于真实 source 截点；background/prefix、utility 或成员顺序依赖不能借本修复升级为全局 prepass 独立来源。

验收沿原 Coordinator/Bridge 门核 U→P→C 后的晚主消费、history/pin、普通供货失败及重复/过期回执；签名 App 用独立来源的 visible U、hidden P 和更早 C，核双 UV 贡献、作者位遮挡、单次 graph/主消费、改名与 hidden 邻例。先限定这个可复验结果，更广前缀来源、utility/model与其他组合仍沿原队列分别资格。

<a id="color"></a>
## 颜色、数据与显示

source identity、采样用途、颜色表示及物理格式是不同事实。颜色与数据、二维与volume不能因存储相似而互换。

<a id="scalar-data-read"></a>
已证明只读红通道作phase权重的shader接纳非volume二维data。ShaderSchema在准备期区分读取角色与资产用途，保选中noise、normal等原purpose；TextureSlotPurpose复用该关系验证candidate链后直接生成事实，退出无source proof的继承检查。其他source proof保持原合同，颜色/volume冲突局部拒绝；后续Program、selection与binding仍消费精确purpose、publication和二维data表示，普通帧不重新证明。回归见[标量数据GPU](../../../script/tests/scene/test_scene_scalar_mask_data_purpose.py)。

Program 只对已证明的颜色槽做 PMA/straight 适配；data/signal 保原通道。有限 HDR RGB 保留到作者运算与终端，不能提前裁到 0–1；零 alpha 和输出 coverage 沿现表示合同。作者显式饱和仍执行。

<a id="straight-signal-combine"></a>由两路独立信号与颜色合成的普通图节点若覆盖颜色附件，按作者片元写入直色 RGBA。下一段先按该表示滤波，再执行作者运算。最终图层仍用匹配直色的既有合成状态。信号槽保持原通道，三路底图合成及缺少普通颜色边界的材质沿各自合同。写入、准备回执与纹理发布消费同一个输出表示。验收以零强度和放大低 alpha 的色卡区分提前关联、单次关联及样本亮底残差。

<a id="text-source-capture"></a>
独立顶层可见文字的首个 effect 若实际读取捕获的 layer source 并写自身输出或后续读取的 framebuffer，沿原有序前缀捕获。RGB 仍用 `glyphRGB + prefixRGB × (1 − coverage)`，其中 glyphRGB 按有效字形覆盖预乘。载体只将 alpha 存为 `coverage²`，后继在实际纹理上取样；背景 alpha 不混入该通道。SDR/HDR 共用此合同。无特效、子层、图 provider、图像及未消费的 framebuffer 沿原路径。首 effect 停用或失败仍从原字形继续，前缀只在捕获时读取一次。

蒙皮源材质在 UV 空间求值时仍按活跃的光照输入取得模型、法线和相机变换。80 字节的 MDL 顶点沿原骨骼绑定传入法线和含方向符号的切线。普通背面剔除随最终变形网格执行。

普通辅助槽声明无类型的二维资产缺省值时，作者覆盖与缺省资源按同一采样合同读取。无独立材质、格式和就绪开关的整向量或红通道读取保留原通道。无缺省值的辅助材质输入若所有读取都在片元主函数中直接投影 RGB 后参与算术运算，也保留原通道。显式用途、已登记资源和已证明的颜色输入仍优先。仅红通道 scalar 或 alpha-only 读取有各自准备证明，不能从一条 swizzle 推出整张纹理是 mask。未知用途、混合颜色/数据流或反射不守恒保持局部拒绝。R/A preserved-channel 路径不能外推所有 `.xw` generic artifact 已有完整输出证明。

HDR 合成与显示 EDR 分开。已取得附件读取资格的单采样 RGBA16F 清色帧，沿原终端按顺序在同一 encoder 叠加 HDR Bloom、从 `color(0)` 映射 SDR 或 EDR，省一次全尺寸附件存取。保两套 PSO、色域、alpha 和唯一输出。持久 raw 和独立纹理输入沿原路径；Bloom 停用或编码失败时，显示映射仍可单独编码。诊断记录联合区间。验收比较完整像素、真实失败、原包及独立作者样本。物理 EDR 需实际显示取证，受光范围见[光照](advanced-object-coverage.md#lighting)。

<a id="hdr-bloom-extraction"></a>
HDR Bloom 的亮度阈值作用于已完成 source 的物理像素，随后才做空间降采样；同一峰值不能因高光变窄或移动一个像素而先被均值降到阈值下。输入保持当前项目颜色域，不插入未经验证的 gamma 转换。首级半尺寸 pass 按每个目标像素覆盖的源像素面积，平均逐源像素的 soft-threshold 贡献；常规尺寸为2×2，奇数尺寸最多3×3，完整覆盖末行列。它替换旧的先 tent 均值再提取，不叠加补偿增益；后续金字塔、重建权重、作者 threshold/feather/strength/scatter/iterations、alpha 与唯一终端保持原职责。

首级空间提取仍由 `SceneBloomPostProcess` 与原 Metal pass 承担。原[真实 Bloom 门](../../../script/tests/scene/test_scene_bloom_post_process.py)核宽块、细线、相位、奇数边界、软阈值、alpha 和局部失败。13项旧均匀场采集质量未知。明确 Ultra 的6组中，5组有相同量化点，低亮关闭单列；宽块 off/on/off-repeat 的近中远轮廓接近。细线与单点受 JPEG 低码和串光限制。现有响应不足以唯一确定重建核或权重，替代提案已撤；水滴余项沿反射、辐射和分辨率定位。

<a id="history"></a>
## Target、copy 与 history

Prepared target/transition 保有序读写；pool 租约、publication 与 completion 绑定实际 command buffer。unique history 的 seed、reused、失败与取消由原 Coordinator 管理，不靠普通帧重建或全图哈希恢复。

<a id="history-read-write-split"></a>
### 历史目标读写分离（未完成）

unique 历史目标由材质读取后经作者 copy 写回，成功帧直接读取上一帧已提交 publication，避免先整纹理 seed 再读。旧 token 沿原 history pin 保持到本帧 command buffer 完成，`.history` entry 不驱逐/复用；分离读取与 seed 同源，不新增 pin 或 allocator/target owner。

启用条件：沿用 `SceneGraphExecutionState` 与作者图做读写分离——首访必须是材质读、作者 copy 写回同一闭包 identity、copy 源只能在作者 copy 恢复之后读取；`lifecycleIsValidLocked` 接受 `historyRehydrateCopyCount==0`（由 `transaction.intents` 证明闭包由作者 copy 恢复、无 `.initialize`）；`State.reduce` 首读、`publishRehydratedHistory` 与 `materialPublications` 使用 prior publication；有 authored clear 或 material-function clear 的历史不进入 split。本帧任一 stage 的激活判定非 active（inactive/rejected）或 execution 为 capability-level visual-failure/initially-inactive passthrough 时，本帧也不进入 split，保留 seed copy 与已提交 history。成功的 split 帧不复制 seed；运行时材料局部失败时，沿 allocator 已提供的旧历史来源按需准备 seed copy，将本帧 lease 的映射重建为已提交内容，再撤销未执行的作者写入。旧历史仍由原 Coordinator 的 pin、publication 与 command-buffer completion 管理，不新增资源或状态 owner。首帧、reset 或描述符失效不得借此恢复失效内容；没有上一帧逻辑映射时，忽略 stale seed copies 并按 plan 首帧初始化（authored clear 或 transparent history seed）。准入不成立时保留 seed copy/透明初始化；State/publish 校验失败仍走整帧 `framePreparationFailureLocked`（frameRequiresDrop），不得放宽 read-before-write。

验收以[当前运行证据](runtime-evidence-current.md#stale-history-seed)及[同包性能证据](runtime-evidence-current.md#scene-playback-triage-342)为准；最近行为门覆盖 State 读绑定、copy-source、activation/passthrough、运行时材料失败后的内容保持和首帧/reset。实际 App 的同 scene-time 像素 A/B、descriptor 变化与更广的 activation 切换仍需资格，不据纯 reducer 或 fresh token 授真实 pin 生命周期。

<a id="composite-input-admission"></a>
前级双输入合成沿[全效果统一合同](../../architecture/technology-stack-boundaries.md#31-swift-拥有产品状态语言运行时拥有语言语义)准备。Layer admission持源route，Graph计划持有序读写、target和history；Variant按活跃采样槽、选中用途及producer内容形成颜色边界，Program/Finalizer持uniform、purpose/表示和publication，MSL lowering与PSO检查实际接口。Pass数量、target数量、kernel、方向、scale或静态tint不另授执行许可；失败只影响真实不兼容单元并保previous-current。已定义的透明clear可作输入，缺失的实际纹理不能伪装ready。

没有typed边界的兼容改写及尚未表达的通道推导仍有有界source/MSL分析，属于[待通用化边界](../development/development-workflow.md#compatibility-exceptions)。沿原compiler/typed ABI补真实缺口，不增加效果族名单、source许可token或第二套资源/输出owner。具体输入和资格归[运行证据](runtime-evidence-current.md#coverage)。

<a id="typed-color-compilation"></a>
### Typed 颜色编译

`SceneShaderColorBoundary`直接支配普通颜色Program及既有ordinary编译路线。ArtifactBuilder按该边界对实际编译MSL适配采样/返回，产物解码与Program消费相同边界；准备期不再先执行另一段会被丢弃的专用改写或整族source分析。动态颜色沿原uniform producer、当前值与ABI编码，不需要static许可。

普通颜色metadata以该边界的straight、opaque或PMA输出为权威；alpha-only、packed data、独立signal、有序signal/underlay及其storage/loop事实保原typed语义。Passthrough保精确signal槽，数据通道不做颜色适配。已准备的graph ingress事实仅按真实活跃slot投影，不能从输出颜色标签重推身份；仍有实际依赖语义的previous shadow保持。实际接口、uniform字节、选中publication、target/hazard及生命周期错误各在原consumer局部失败。两个backend消费同一边界，普通帧不做source分析或编译。

回归沿真实builder→Program→Metal门核helper/条件/多sample、改名、动态uniform及PMA/straight/alpha/HDR，另核合法data/signal与错误供货/表示/身份。源码模式命中不作验收；未支持的MSL操作和未表达角色按具体失败入队，不以效果模式绕过。

<a id="whole-vector-color-input"></a>
完整向量的颜色输入由原 `ColorMixGraphAnalyzer` 冷准备图追踪实际采样、局部别名、builtin mix 与 RGB 标量写，再由 ShaderSchema/TextureSlotPurpose 交原 Program。已闭合的颜色传递不要求恰有一次 RGB 写：直接复制、乘一和多次合法标量写不因次数或编辑器材质 key 改变输入用途；退出旧次数许可及其无消费者 Set，不新增识别器、owner、缓存或帧内工作。原图仍须闭合每个返回槽的全部 sampler 引用、carrier 读写并排除 vertex 采样；额外活动槽各自取得实际用途。将 mix 解释为 builtin 时必须消费原 syntax 的函数身份，同名 authored helper 不因拼写获得颜色数学证明；证明不足只撤该图事实，不拒整份 shader。

本项只补输入角色，保原 mode、default、注册资产与 candidate 链的冲突边界。Passthrough 继续从选中 publication 取得实际表示；whole-mix、PMA/straight、data FBO、alpha-only/packed signal 与终端 owner 各沿原合同，不能因 vec4 到达输出就把数据改成颜色。验收先在旧 App 核中性乘一正控，再以同字节输入核任意 key 的 alias copy、无注解改名 slot3 的直接复制、原子显隐与健康 peer，经真实资产→子 Program→父 source/Program→main/seal/GPU和原像素门；原生门核多次合法写、同名 helper 把 R 用作 alpha、额外读和实际 data/PMA 供货反例。正控或表示门不成立即停在首错，不换标签、输入或阈值求通过；无精确作者正例不称作者恢复或官方像素等价。

Surface 采用已提交销毁成员时，原 Coordinator 过滤该层 committed 及 pending final tails，保已编码 ledger/pins 到原终态。活 named consumer 的独立 copy、hidden provider、consumer 自身 tail 与 scene color 按真实引用保留。

<a id="terminal"></a>
## 终端材质重放

终端 replay 是同一 GraphExecutor 内的可选优化，保源尺寸采样、冻结输入、真实输出投影与唯一 MainPass。后继 passthrough 不丢最后有效材质；后继成功材质替换候选。只有真实写后读冲突才创建同 descriptor 副本，并沿原 submission 保留。

当前简单 color/placement、部分文字及 captured-main 路径有各自准备资格。复杂 FBO/history/function/geometry 等未取得优化资格时继续原 graph 路线；不能把优化条件升级为所有合法内容的永久门。写入主 pass 后的失败拒绝不安全提交，不能再次合成 graph-final。

<a id="inactive-terminal-source-capture"></a>
### 停用阶段的双缓冲

唯一停用阶段无显式目标时，原源捕获可直写固定末端，保色彩、发布与提交。带前缀、依赖附件、读写冲突和错误旁路沿原入口。连续停用阶段的首个整图 blit 令事务内两成员等价，随后沿用实际目的成员及发布。活动写入与视觉失败撤掉证明；捕获重定向或同成员旁路不建立等价。FBO/history 仍用原独立纹理。

已准备的多段图在末段停用、无该段作者目标且只向原合成链供图时，复用入口的实际纹理。执行器通过原图资源重绑发布末段逻辑身份，保物理槽、颜色表示、generation 和原在途租约。冷计划、活动阶段及中间消费者继续使用计划槽；末端由实际发布与合成回执裁决，诊断记录实际槽。退役这条路径上只为固定末端槽执行的复制。两成员已等价、单段源重定向、视觉失败、显式目标及具名供货继续走原路径；不增加每帧扫描或新资源 owner。

验收核末段停用、热启及再次停用的真实读写与最终像素，核前置停用、视觉失败、共享双缓冲后继及具名供货。原作者的历史读写与独立样本回归按原门；性能按隔离 A/B 计实际复制、GPU 与实呈。[画质分支同栅格 A/B](runtime-evidence-current.md#quality-wide-composition)及[主线宽幅与独立作者](runtime-evidence-current.md#composition-passthrough-reuse-evidence)记录原透传路径。

<a id="limits"></a>
## 当前边界与回归

任意 Shader 方言、所有数组/动态控制流、全部 sampler/provider/颜色组合、LUT 材质 consumer 与完整 HDR/官方像素等价未覆盖。具体未闭项归[队列](../roadmap/scene-open-breakpoint-queue.md)。

[材质变换](../../../script/tests/scene/test_scene_material_texture_transform.py)、[图输出](../../../script/tests/scene/test_scene_dependency_graph_output_runtime.py)、[copy/history](../../../script/tests/scene/test_scene_material_copy_history_rendering.py)和[启动取消](../../../script/tests/scene/test_scene_wallpaper_async_launch.py)分别走原行为门。

<a id="material-affine-frame-evidence"></a>
### 完整仿射源帧的运行范围

2026-11-15按[完整源帧合同](#material-affine-frames)，Loader对源投影后full basis用原有限/非零det与四角bounds，退正轴许可；Lit及Generic Derivation退无数学需求的轴门，Derivation同guard里publication已涵盖的SlotBinding重复重验退出。Source捕获的轴域helper整体更名、两处调用行为不变，无alias。六产品净−9行，无新shader/ABI/PSO/owner/clock/cache或fallback类型。Generic仍按作者UV采样，宿主只送完整companion，不偷偷改坐标；真正publication/purpose/identity及其它invariant不降级。

真实Candidate/Catalog同36份TEX，新增14个合法single/phase中心观察与8个失败分类（rot/mirror/skew、改名、legacy非等比源投影、共线det/NaN Reader/第四角及实际源越界）全部通过；方向不由1×1中心代证。原Candidate完整字段/旧源帧合同与像素逐值同。固定Lit的37原vectors/67份输入/56保留独立合同及smallAtlas保持，退原skew禁令；8组2×2 mapA/normal的实际RGBA与独立排列纹理严格等值。两backend各6个新增Generic观察完成GPU，显式companion与raw取样符合作者表达；旧组、MSL及schema逐值/逐字同。standalone既有process-private UUID使request/artifact字节跨进程不同，原值与30组差异已保，不宣这些artifact字节复用。

最近原Finalizer同class五方法96.065s通过、源码稳定：保持purpose/semantic/exact/real assembly/mapped-resolution；六个分类断言中五个invariant、一个texture/resourceSnapshotUnresolved，不一概称assembly错误。Native原十方法的before实际旧功能红，after十方法116.201s全过。最初before系统Python3.9不支持原helper zip(strict)、旧program-rejected后附带KeyError及literal half精度过严均原样保留；CPU以既有Python3.12复评、literal沿原1 half-ULP合同，实际affine==independentCrop仍严格相等，未改TEX/UV/原像素oracle或产品。

普通Debug31.689s、六产品/project/锁文件前后稳定，strict deep/原helpers通过；exe ec6f311e…ddb7d、dylib33e5211f…9f5b2，metallib仍9062517f…0864d。完整Generic App两场，每场四effect panel及健康peer，比较显式Rotation/Translation的affine、独立crop、故意不声明companion的raw affine与无frame完整atlas参考。旧独立控制健康、affine为真实entry copy基底[13,29,47]，在预声明[0,128,0]处像素红；新版所有literal颜色/alpha、panel范围与两对完整像素等值通过，raw与crop明显不同。每次4层实际Generic→material/tail/main/seal/GPU完成、零截断并排空。原24组Generic fixture/协议与原测量输出不变；原13组model fixture也不变。模型实际颜色/孔/投影及独立作者归[模型证据](model-runtime-evidence.md#model-affine-frames)，不在此重复。

原生与App输入/红绿/失败/源码及范围、独审归`.artifacts/scene-model-affine-frame-20261115`；作者原报告归`.artifacts/scene-evidence/runs/scene-model-affine-frame-20261115`。没有活动作者affine命中；不授所有shader自动应用frame、任意fractional线性footprint隔离或source padding域扩大。BaseImage独立sprite路径及refraction/exactscale本地合同继续各自原边界。
