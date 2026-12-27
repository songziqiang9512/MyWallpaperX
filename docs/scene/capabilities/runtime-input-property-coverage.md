# 运行输入、属性与 Timeline

<!-- document-role: current-state -->

<a id="properties"></a>
## 类型与求值

基本优先级为作者 fallback → 有效 user property → Timeline → SceneScript；实际目标 compiler 决定允许的来源组合，不把同名值合成无类型字典。缺值、错型或被拒 producer 保原已定义 fallback/current，不能用 resolver 的回退值覆盖一个健康播放状态。

[属性目录](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift)按定义顺序保留每个键最后一个已提供的默认值（包括空字符串、零和 false）。只求有效值且没有覆盖时直接返回默认值。[文档解析](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserPropertyResolver.swift)在同一次调用中按原下标核对覆盖与显隐所需的类型，不跨文档复用。重名键保留默认值，但不接纳覆盖，也不据此认定类型；Combo 覆盖仍须匹配原选项的类型和值。见[默认值、覆盖及显隐回归](../../../script/tests/scene/test_scene_color_visibility_bindings.py)。

加载文档时，[绑定解析与启动值写回](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserPropertyBindings.swift)共用一次遍历和作者目标判定，只复制发生改动的容器。启动值仍按原字典遍历、先处理子项；绑定报告按路径恢复原键排序及数组顺序。合法 Script provider 的内层 fallback 继续参与启动值求解，但不产生独立报告或运行 writer。

完整动态快照从作者值起算。三路输入的条目总数不超过候选变换层数的一半时，按输入目标核对最终生效值；否则逐层检查。只有非作者来源、有限的三分量 `origin`、`scale` 或 `angles` 才标记动态层。同帧叠加时，Timeline 不覆盖更高优先级的来源。局部刷新先校验结构与替换范围，再只重置选中目标，并复核受影响层的全部变换字段。准备候选不发布，事务仍按最终值而非来源判断代际变化。

SceneScript 回调只接续上次已提交快照中属于脚本的目标。读取时直接排除本帧有 Timeline 输入的目标；当前用户输入也阻止接续，唯独 `effectConstant` 的稳定用户值只作初始种子。叠加已提交的图层变更并完成预求值后，向量、字符串和标量程序各自按目标与允许类型取值。单类型直接比较，多类型按集合判定；不限制来源时，第二次命中才预留至多 32 项的初始容量，后续仍接纳全部匹配项。回调执行顺序仍由程序决定，不取决于字典遍历顺序。

<a id="visibility-typed-fallback"></a>
直接绑定的 layer、Puppet animation 与 effect 显隐沿相同 Bool 目标合同：已知非 Bool 属性不覆盖合法 authored Bool，冷 Document 与 BindingProgram 保同一 fallback；错型 writer 局部拒绝，不把 Slider 的0/1强转显隐，不伪造动态 producer 或 Puppet 准备标志。启动期 producer 冲突只核实际 instruction writers；fallback definition 继续提供原值，不冒充独立 Script 的竞争 writer。条件 Combo 仍走原比较域，Script/Timeline 与非法、缺失或冲突 fallback 的边界不变。退役原 Color→普通层显隐专门忽略路径，统一由真实目标类型拒绝 writer、保定义；该固定 fallback 不依赖启动 effective 值，因此不独立增加重建要求。同 key 其他真实消费者已有的重建标记和热更原子性继续保留，不能删除整个 key 或拆开通过。该合同兑现本引擎类型边界，不推断官方错型隐式转换。

BindingProgram 在构造/解码时形成验证结果与索引；LaunchContext.liveState 保存当前有效输入和 revision。value-only 更新只写对应状态；资源、combo 或 topology 变化触发原准备/重建边界。混合键按原事务接纳，不能拆开通过其中几项。 数值绑定就地核对作者范围和消费方的范围，不建立分量数组；字段类型、有限性与灯光半径的原约束不变。

绑定编译、结构验证和运行诊断排序时，每项只生成一次完整排序键，不跨排序缓存。编译器和验证器用相同的目标、路径、属性名及原分隔符排列指令；同键保持输入次序。重复指令仍按目标拒绝，诊断取排序后的第一条；重复定义的诊断仍取该目标的首条输入指令。

冷编译的 typed 目标只投影一次，冲突表只保排序后的首条及重复标记，既不保存整组副本，也不让坏 fallback 放行其他同目标 writer。条件分组、相机域、合法作者回退和旧诊断顺序保留；不跨项目缓存。

属性热更按变更键检查全部直接绑定和仍在订阅的回调。回调退役不免除同一目标的直接绑定检查。验证后的每个目标至多有一个写入者；同一 BindingProgram 内，候选从上次接纳的值开始，只重算变更键的全部指令，并检查整个条件组。显式 Combo 域允许合法选项关闭全部目标；缺少域的旧程序仍要求恰好选中一个。写入或选项校验失败时整批放弃，不发布部分结果，不推进 revision。启动与完整诊断仍用全量求值。

property key、原始 value、Combo value 和 condition 始终使用作者数据；本地化只作用于显示标题与选项 label，不回写运行输入。作者 text/group 是只读说明，unsupported 类型不生成可写运行能力。面板以已接纳的 effective value 显示当前值，fallback、用户 override 与资源替换状态分别保留；条件隐藏控件不删除其输入。资源更新沿原选择/准备/发布事务处理，失败保原选择，不把 UI 临时编辑值冒充热更新已生效。

条件图层热更从本次变更键的已验证绑定查找需要延后供图的可见层；没有这类图时不扫描绑定目录。原待发布批按原顺序读各图和同代 atlas 状态，不再构造中间状态列表。仍以首个失败结束批次，未全部就绪或没有 Surface 不采用；真正采用后的回滚、共享键及失败保旧合同不变。

| 用户属性 | 当前消费与边界 |
|---|---|
| Checkbox、Slider、Color、Combo、Text | 保定义、类型、默认值、显示条件及真实绑定；颜色值与显示色彩空间分开 |
| 直接 shader scalar/vector | 需要已准备的目标/ABI/来源证明，不因 material 有同名字段就获得值绑定 |
| Texture/variant | 保选择授权、asset/property identity、purpose 与 generation；坏替换保 last-ready |
| Effect visibility | 准备好的安全 activation 可热更；未准备/无消费者/不支持结构不因 Bool 字段存在而强行接纳 |
| User Shortcut | 原配置和真实输入 scope；不从合成 cursor 或脚本普通更新推定 OS 授权 |

<a id="author-property-controls"></a>
### 作者属性控件与运行能力

作者项目声明了合法默认值的普通 Bool 就可以进入属性面板，沿原作者显隐条件控制展示。没有直连目标或 `applyUserProperties` 也可作为有效值交给 `engine.userProperties`，供普通 `update` 读取。保留现有项目键、覆盖保存、恢复和原子热更路径。其他项目类型的准入及资源消费者保持现有职责。面板出现 Bool 不代表未准备的绑定、纹理或持久资源已能热更。

原包 3848454491 的无条件主题 Bool 由 15 个逐帧脚本读取。Wallpaper Engine 2.8.0.42 同窗 true→false→true 分别呈现白色、红色、白色主题。官版已安装面板模板直接按合法作者类型和显隐条件显示 Bool。签名 Debug `ce4ca345…b667e` 的同一未改原包以诊断命令热切至红色，960×623 捕获的红色优势像素从 0.01% 到 57.36%，窗口和 Surface 连续。AppKit 列表门独立核编辑器行、条件闭包及错型反例。官版复选框由已安装模板核对，实机切换经原属性命令。证据归 `.artifacts/tmp/theme-property-oracle-20261202.5mlzjji_`。

<a id="author-property-groups"></a>作者具名 `group` 开始一个段落，管辖后续项目直到下一条 group，默认收起。标题本身仍按作者条件决定展示。每次展开或收起沿原 AppKit 集合批量更新保持标题位置，状态归当前作品编辑器。无名分隔保原说明呈现，单列的通用主题色沿原入口。收起的成员继续保留原用户值和条件输入，按钮只编辑列表状态。官版已安装面板逻辑与本机 AppKit 夹具分别核默认收起、组分段、往返展开。本机另验证点击前后标题位置、无属性写入、条件隐藏及恢复原展开状态。

作者 Slider 的数字显示同时是原生输入框。提交完整数字时沿鼠标拖动使用的同一范围、步长及作品属性事务，保原精度与条件更新。字段格式随系统小数分隔，允许输入点号小数。无效或非有限输入恢复当前值，Escape 取消编辑。Tab 在列表滚动前提交一次，未编辑或已相同的值不会重新量化。官版已安装模板核到数字输入。本机 AppKit 门核步进小数、越界、无效值、原生 Tab／Escape、相邻文字和拖动，以及 Web 的只读数值路径。

<a id="author-property-editor-refresh"></a>检查控制器以作品、来源和作者覆盖值决定在途准备。回调与语言变化用最新投影，只有新活动回执与所读源摘要冲突时复读一次。再打开可见的同一作品时保持编辑器，沿原入口复核来源。AppKit 按来源、控件和通用布局决定替换。等效投影保留 token、滚动、焦点及组状态，已提交值沿原服务通知更新。来源失效、结构变化、切作品及关闭重开走原失败或替换路径。签名本的 3848454491、3745828537 原包在实际详情入口重请求时保同一控件，后者保数字焦点。单次 AX 对照中，控件重新可见的检查从旧版 125／293 ms 到 12／16 ms，包含调用和探针等待。归 `.artifacts/scene-property-reentry-20261203/evidence.zip`。

[编辑器](../../../MyWallpaperX/Modules/SteamWorkshop/Properties/SteamWorkshopScenePropertyEditorView.swift) 核对已有键的变化和删除，再补新增键。[属性上下文](../../../MyWallpaperX/Modules/SteamWorkshop/Scene/SteamWorkshopService+SceneProperties.swift)在构建编辑器时只展开一次相同条件的依赖，保留作者顺序。刷新时按需建立一份当前输入，从完整 Scene 目录（含隐藏行）直接取首个匹配选项的原始标签，不再复制整套 Web 属性定义。找不到当前值时可用默认值匹配标签，但不补写当前值。条件结果不跨刷新复用。行和选项共用 Web 的严格比较：`===`／`!==` 不折叠布尔、数字和字符串类型，也不归一化原始字符串；保留原宽松比较和不支持表达式的回退。可见行及顺序相同时省去增删差分，仍按当前可见行核对纹理与快捷操作选择、清理失效反馈并刷新受影响控件。见[条件回归](../../../script/tests/web/test_web_display_conditions.py)与[原生列表回归](../../../script/tests/scene/test_scene_native_property_list.py)。

普通作者 `textinput` 的已接纳字符串按原 UTF-8 字节判定同值：输入提交、保存覆盖、面板接受值／条件刷新和实时属性的既有同值短路一致。视觉字形相同但 Unicode 序列不同的文字（如 `é` 的组合与分解形式）仍可能被作者严格字符串条件或脚本区分；只在回到确切默认文本时删除覆盖，确切同值重发不新增实时属性 revision。冷启动继续使用原目录有效值与实际 text 内容绑定，其他属性类型（含 Combo）的比较、已接纳消费者检查、错误回退及共享条件语法保持原合同。检验见[文字绑定及保存](../../../script/tests/scene/test_scene_dynamic_text_binding.py)、[实时更新](../../../script/tests/scene/test_scene_property_live_update_state.py)和上述原生列表回归；Linux 已验证普通保存方法、独立进程复读、typed 热值及条件投影，实际 macOS 文字输入／控件刷新仍须原生验收。

<a id="scripted-transform-slider"></a>
### SceneScript 向量变换的项目滑块

普通图层 `origin`、`scale` 的 Vec3 wrapper 可以同时提供脚本、命名的项目 Slider 和内层 `scriptproperties`。原格式解析接纳该组合并保留作者 Vec3 回退。项目 Slider 继续由 BindingProgram 求值，有限数值沿下游同一 typed 变换输入扩为三个相同分量，供 SceneScript `update(value)` 读取。内层脚本属性独立依原键与回退解析，外层与内层可引用同一个项目键。脚本与属性消费者都准备成功时，热更沿原 property revision 和统一的向量发布完成。缺外层属性时用作者向量作为初值，缺内层属性时使用该参数回退。未准备的消费者及回调失败沿原重建或回退路径。独立直接绑定、角度单位、标量、文字及原 Timeline 路由保各自合同。

Wallpaper Engine 2.8.0.42 的普通图层 `origin` 色卡确认，首帧和热改外层 314→418 时回调分别读取 `(314,314,314)` 和 `(418,418,418)`。独立和共享键的内层坐标同窗生效，缺外层读原向量，缺内层保原内层值。签名 Debug `3298aa00…8cdb` 的同色卡六路位置按各自画幅还原作者坐标，靠近官版到 2 像素。未接入时色卡拒绝热更，补齐解析但沿用旧层值时热改接受却保留外层证人旧位置，最终版同窗更新。原包 3812473896 恢复右上日期、时钟和星期，X 热改使日期左移约 115 像素，保持同一 Surface。独立原包 3351163962 的相邻缩放路径仍出画。官版 3812473896 原包未取得可见正控，算法对照来自色卡，固定属性时的逐帧回调取值仍待独立验收。证据归 `.artifacts/tmp/vector-wrapper-oracle-20261202.01mx39jo`。

<a id="startup-inactive-effect"></a>
### 冷启动关闭的 Effect 准备计划

原 Effect visibility 准备入口统一普通层的 DirectBool 与 SceneScript 候选：合法 Bool 初值为 false 时，普通层存在 named 读取或依赖声明不再整层取消其 effect 准备。原 Planner 仍证明实际 graph 与停用时的 previous-current 拓扑，Catalog 仍编译真实 Program、匹配 activation owner 和有序 named Binding；保留候选不等于创建当前帧需求，也不以 Bool 字段代替可执行 consumer。

Utility 冷准备沿层级与 SourceRoute 取得原输入，再由 Planner/Capability 准备 Program。指向自身的 primary pair 是待验证的图内读取，不构成外部依赖，不能让某个活动效果挡掉同组关闭效果的准备。外部引用、具名供货、显式依赖仍按原归属筛选，图内读取仍由实际 Program 证明。沿原 viewport/group 与成员闭包，无新资源表或帧内补准备。其余边界见[问题队列](../roadmap/scene-open-breakpoint-queue.md#implementation-gaps)。

热更沿同一已准备 stage 和原事务接纳。当前 DynamicSnapshot 的一次 activation Decision 决定本帧实际 slot 与来源截点；关闭的 effect 不读取自己的 named 输入，同 provider 的其他活动 slot 继续消费。开启后使用原 Program，不运行时补编译、不新增状态、token 或缓存。坏层级、缺 source/Program、错误 carrier 或真实依赖冲突只使原消费者不可用；热开启仍由原整键事务拒绝并保 current，不能用源图复制冒充效果输出。

验收固定 Project 层恒 visible，只切 effect 的 DirectBool false→true→false，以同 window/Surface 的 white→gray→white、后置绿色 peer、实际 Program draw→main/seal/request/CB/GPU核资格，保资源/变量/等价表达式改名、缺 fragment 拒绝开启与活动启动邻例。原 fullscreen/composition 和成员资源门继续作为相邻边界；childless passthrough 沿原 source/Program 承接，不另按名称拒绝，空透明来源不能以主目标未变冒充效果执行。若旧 App 不能分、首错另属未实现 source/Program或需要新资源 owner，则停止此切片并重排。独立作者只授实际默认输入与已观测消费者，不将健康邻例称精确缺图恢复；当前结果见[运行证据](runtime-evidence-current.md)。

<a id="fullscreen-named-layer-visibility"></a>
### 全屏具名消费者的图层显隐

根部无子层的 Fullscreen 沿原 SourceRoute 保留初始关闭的 Bool 图层候选。只有已准备 Program 和具名供货路径才成为热更消费者。图层状态决定当前帧是否请求这些来源，沿同一窗口切换并保留共享来源的其他需求。层级和依赖冲突仍由原所有者裁决。验收覆盖冷关后开启、开关往返、资源改名、缺供货与实际终图。

<a id="property-target-fallback"></a>
### 材质属性的目标局部 fallback 合同

材质属性编译在同一次调用内按材质路径分组，保留 pass 的顺序和重复项，不跨描述符复用。路径仍将反斜线转成正斜线，再按当前区域设置转为小写。静态模型逐条处理关联；图片选最后一条材质路径非 `nil` 的关联，不回退到更早的链接。静态模型与已证明的材质来源都要求恰好一个零号 pass；已接纳来源的 Alpha 不再由内置分支重复写入。

effect pass 的数值常量从已有 authored pass 解析，保原 wrapper、fallback、Timeline 与来源声明。DocumentResolver 的启动 effective 投影继续服务显隐、资源、combo 等入口；有效数值由原 BindingProgram→liveState→DynamicSnapshot→uniform 消费，不再用 resolved pass 的启动属性值充当材质 authored fallback。沿 SceneDocument 原解析职责替换该投影，不增加值副本、类型推断器或每帧补偿；base-material 输入保持自身 owner。

直接绑定项目 Slider 的 effect scalar 若省略 `value` 或显式声明 JSON null，绑定编译沿原默认值类型检查取得合法项目默认值用于定义目标。启动值及后续热更仍由原属性指令发布；有效用户覆盖优先，显式作者种子和 shader default 保原职责。解析只区分缺种子与非法非空种子，保持原始材质声明。冷准入消费实际活动的非数组 `float` 字段，保持不兼容目标的局部拒绝。缺键、错型、缺项目默认、冲突及 Script/Timeline 声明未获得此资格；保持同键真实重建需求。验收用同包两个初值、现有窗口往返热更、显式值、坏键及独立正常作者，证真实 uniform 和合成。

BindingCompiler 已形成合法 effectConstant definition、但拒绝 writer 时，该固定数值 fallback 不再依赖 effective 启动投影，因此不为它新增 key 的重建要求。同 key 的其他资源、combo 或启动消费者已有的重建标记继续保留；不能从集合删 key、按部分 mutation 绕开事务，或把尚无合法 definition 的输入一起放宽。合法同 key Bool writer 可沿原 ready/expected-target 门热更，其他真实消费者未准备时仍整体拒绝更新。

准备阶段按完整 layer/effect/pass/name 查真实 writer。同 key 的合法 visibility、其他 layer/pass 或其他数值 target 不阻止本 target 使用已有合法 fallback；也不能借其值、类型或存在性作为本 target 的 producer。保原 authoredFallbackTargets 索引及直接 wrapper 合同，不另发许可、建立 registry 或复制状态。该索引只说明现有 definition 的目标归属；实际 type/ABI、来源和编码值与 fallback 对应仍由原 Program/uniform 消费者负责，不能把 Set membership 说成完整字节验证。

Slider 保留 scalar producer。直接 user/value wrapper 的有限等分量 fallback 可供反射出的非数组 float2，但须有有限等分量 shader 默认值。原 Program 在准备活动 uniform 时定下投影和直接属性范围，替换帧内对 wrapper、默认值及范围来源的重复判断；帧内仍校验实际来源、数值和范围。冷准入先走原精确类型合同，仅 scalar 对等分量双分量 fallback 的错配查询同一投影事实，须至少有一个活动消费者且所有可达变体中的该消费者均支持。未激活的字段不证明 ABI，冲突 writer、非等分量或其他来源不放行。

缺少、错型或被拒的属性 writer 保本 target 的合法原值；本 target 有冲突 writer、缺真实 definition/fallback、非法 wrapper、非有限数、错误 ABI/来源或多 contributor 未获资格时，失败仍局部。移除跨 target 的同 key 冲突判定及其重复扫描，不把 Bool 强转颜色、不用 shader 默认白色补作者原色。合法属性初值与热更继续生效，错误热更保原已提交状态；不改变原混合键事务和 Script/Timeline 优先级。官方错误类型的隐式行为尚未资格，本合同只兑现本引擎现有 typed fallback 语义。

验收须经过真实 Document/BindingProgram、producer catalog/capability、Program uniform 与最终 Metal 像素：同 key 的 Bool visibility 与 vec3 原色、改名/换资源/不同 pass、合法 Color 默认与热更、坏更新/冲突及健康 peer；冷索引与消费端的反例分别归实际阶段。不能以只执行 prepareUniformBindings 的门代替 capability 准入。原 DEBUG uniform 消费读口覆盖 authored fallback 和向量属性，复用现 frame/target/source/编码比对与身份集合；scalar/splat 保原 publication 读口，不重复记录或增加普通帧工作。原作者在默认与已接入的受控音频下核实际 material/输入/尾部消费，并用独立合法属性作者检查相邻链路；样本汇总 PASS 不替代目标层的准备、draw 或像素贡献。

源码：[BindingProgram](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/ScenePropertyBindingProgram.swift)、[当前状态](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/ScenePropertyLiveUpdateState.swift)。

<a id="timeline"></a>
## Timeline

Program 保轨道、作者 key、FPS/length、曲线、relative/Combined 关系和事件。普通帧由唯一 PlaybackRuntime 采样已准备数据；play/pause/stop/setFrame 以及 API 快照共用该 state，不能另建第二 clock。

- 无活动播放状态时不构建投影。有效轨道先按原时钟定位一次，再按目标类型逐分量采样；相对轨道按作者基值加采样值，采样或求和非有限时拒绝整个共享播放组。无曲线成员仍用作者值。
- 命令按原序在稀疏候选中结算，同一共享播放组只存最后状态和首次出现顺序。预览读已变更组，成功提交只写这些组并各登记一次下一帧观察；未知目标或坏命令不写原状态。只有整组投影成功的正式采样才消费观察，预览不消费。
- Single 事件在冷准备时先筛选 (0, length] 内的作者事件，再按帧号原地稳定排序，同帧保持作者顺序，无需附加临时序号。逐帧查询时，较短表直接查首个晚于已发布位置的事件，密集表二分该边界；超过本次结束帧即停止。同帧重复条目全部保留；区间内没有事件也保留待接纳的结束位置，仍由原发布方确认。
- 数值插值、Bézier 求根、wrap 与 relative 单位由现 evaluator 消费，关键帧精确命中直接取作者键值；中间时刻沿作者时间连续采样。单段两个键值与两个有效 Bézier 控制值均为正零时直接返回正零；其他分量、非零切线和负零控制值仍按原曲线采样。
- 非文字对象的绝对 `color` 三通道动画发布原 `.layer(.color)`/vector3，由既有 source tint/模型/灯消费者读取。冷准备复用 `colorRGB` 白缺省及原类型、来源优先级和关系检查，无新颜色状态；粒子 `instanceoverride.colorn` 保出生语义，文字 `.text(.color)` 保字形资源 owner。relative、错 lane 与未支持 host 继续局部拒绝。
- 灯对象的绝对单 lane `intensity` 轨道发布原 `.layer(.intensity)`。Program 与 canonical 光快照共用作者强度。正交点体积、表面光与聚光锥读当前强度，强度无法表示时原快照入口保上一个合格来源。曲线有限负过冲作零贡献。已发布的 Script、Timeline 和用户属性按原优先级，无有效轨道样本时使用当前合格的低优先级值，缺失才用作者基值，关联组仍按原准入。 [设计与原作验收](../../development/wallpaper-quality-settings-plan.md#scene-light-intensity-timeline)
- target 与 playback owner 不同。Combined/peer 可共享时间 anchor；销毁一个 target 只撤该活动轨道，幸存成员仍保 clock/命令/事件。
- 冷编译由原关系命名域选出可引用同名轨道；每个实际被引用的键只连接一次其别名组。成员和各组首条仍按原作者顺序，完全没有关系的同名 pass 独立；请求目标缺失、重边和相互性错误仍经原准入诊断，不从连通本身推导播放资格。 Puppet rate/blend 仅在存在参数轨时统计 animation-layer ID，仍将同 ID 的无参数 clip 计入冲突，诊断不因缺轨而省略。
- 稳定 Program/C/named 索引不因压缩活动数组而改义；隐藏与暂停不退休轨道。
- 事件按实际时间区间与原确认边界派发，同 cadence 重读或无 drawable 不重复消费。
- 无真实 target/control owner 的 event-only 及部分类型组合仍有限制；不能只因解析到 track 就声称可播放。

源码：[PlaybackRuntime](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Timeline/SceneTimelinePlaybackRuntime.swift)、[TargetCompiler](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Timeline/SceneTimelineTargetCompiler.swift)。

<a id="effect-linked-timeline"></a>
### 数值联动的执行合同

effect instance 的数值常量在同一 layer/effect 内一次收集，再按作者 key 解析 parent/children；每个 pass 的完整 target、类型、fallback 与自身曲线分别保留，不按效果名、属性名或 pass 数准入。未联动的同名常量继续独立。联动可有多个实际 pass 成员、分叉或链式关系，只共享唯一根 clock，不制造子组偏移、独立响应或第二 state。关系解析复用原 TargetCompiler 的准备职责；layer 的值类型、relative 与响应消费边界保持。

同 key 的不同 lanes/fallback 不构成拒绝理由。各 pass 可分布声明 children，合并后须 reciprocal；多个根别名的实际 clock 设置须一致，canonical root 是真实且可执行 target。每个成员继承根时间；有 lanes 的成员读取自身曲线，无 lanes 的合法数值成员保留自己的 authored value。effect 不借 layer 的响应模式/UI 数值范围准入；未实现响应保原 descriptor 元数据并明确基础曲线近似。缺成员、矛盾、循环、无可执行根或缺真实值只使相连分量不发布，健康独立输入继续。无 lane 的成员不从 root、preview、user property 或 shader default 猜值；它必须有完整、有限且与目标类型相符的 authored 数值，并保留合法 options 和组关系。原 Parser 只把实际缺省的 lanes 保为空，不伪造 c0；显式空 lane、断号、坏关键帧与错 options 继续在原入口失败。材质 default 动画的解析与有效 consumer identity 另行接入，不由 instance 资格代验。

冷准备只为包含 Timeline 或其拒绝诊断的 effect 常量构建排序输入；静态常量仍留在原材质路径。没有作者 parent/children 的轨道直接沿原单轨校验与采样口径编译，不建关系图；任何解析后保留的关系声明（包括缺成员）仍走完整组验证。按原 layer、effect、pass 和名称次序发布，错误不改变健康兄弟轨的身份和时钟。

名称只服务既有动画 handle：同 owner 的相同根名字导出一次，不同名字保各自实际 target；其他 owner 同名沿原作用域/歧义处理。名称不决定数值资格。原 groupedAnimation 显式接收导出名，layer/camera 继续传其原根名；effect 的多个 pass 名称不能制造多个 clock。

无采样成员必须由原入口完整验证的作者数值形成；当前 effect constant 的原数值解析提供此事实，不能以其他 host 补齐或默认的 fallback 取得新准入。共享目标编译器只在冷期接收这一已有来源事实，缺事实的其他 host 保原 component 边界。成员沿原 Binding、stateIndices 和共享 playback owner 保持身份与命令/退休关系，原 typed 值入口直接消费已准备的 authoredValue；不把未通过关系分量的成员降为静态 uniform 绕过 producer 门，不新增常量 producer、clock、状态表或伪曲线。等价常量成员仍由原冷期取值分组去重，只做一次 fallback 投影和实际 target 写回，不运行 Bézier 数学。仅需数值的单通道观察不授常量句柄控制、relative、缺值或任意 host 组合的官方资格。

原 PlaybackRuntime 在准备时把同一 state 的实际等价取值成员归组，替换原 flat stateMembers；每帧每种曲线/类型/组合/fallback及有效采样选项求值一次，再写回全部原 target。仅忽略不参与取值的名称，曲线及数值 fallback 按实际 bit 保留 signed zero，不合并不同语义；不建并列 alias registry、帧缓存或整轨 hash。退休成员或代表后，幸存成员保原 owner animation/state、命令和观测；坏值保原分量原子失败，binding/handle ordinal 不改义。

验收沿真实 parser→TargetCompiler→PlaybackRuntime→DynamicSnapshot→prepared uniform bytes→Metal/terminal：不同曲线、跨 pass 别名、改名、同名其他 effect、冲突分量与健康 peer、play/pause/stop/setFrame/完成重启及退休；核实际时间下的动态颜色与独立作者活动相位。编译/绑定或晚相位零值不作可见效果证明；树形合同不冒充官方像素一致性。

Timeline 冷解析逐段检查已启用的相邻 Bézier 手柄，不再构造临时数值数组。已有相机原点／倍率、文字换行宽度及联动层的范围准入，按原顺序遍历端点、相邻手柄，再在原 wrap 条件下检查闭合手柄；不重复保存一份控制值。保留关闭手柄、单关键帧、拒绝范围与相机 Float 上界，曲线采样、共享时钟和运行值不变。

<a id="timeline-events"></a>
### Property Timeline 的自然事件

事件元数据由原Timeline解析入口保存为`frame:Number/name:String`，缺省为空；只在此入口检查条目形状、有限帧及实际字符串运输约束。坏事件局部诊断并省略，不拒绝原合法值轨；编辑器metadata不作身份。保作者同帧/同名的独立条目及顺序，冷期准备执行顺序。事件表不参与曲线值共享判定，不因多个lane/Combined成员重复求值或广播；首批由真实playback owner发出其事件，child自带表保真且不据此授予独立事件时钟。

原PlaybackRuntime状态增加一个已发布的本地帧位置，继续读取唯一SceneClock；一次host sample产生值、自然occurrence及临时待接纳位置。Single正向自然区间为已发布位置到本次clamp终点的左开右闭区间，精确终点可达，完成后不重发。原Domain共用publisher接纳后才推进该位置；入口失败保待发布，单receiver失败不重播给已接纳peer。sample/preview不调用Script，preview不提交事件；原FrameDriver在Surface循环前一次采样/发布/接纳，GPU失败、多屏或冻结重绘不重跑。callback的commit/discard继续只管理原receiver pending/cursor/epoch，不倒退已经发布的自然时间，也不声称JS heap可回滚。

命令继续走同一candidateStates/preview/apply。离散stop/setFrame对齐事件起点而不把跳过区间伪装成自然crossing；原完成后play的重启沿原clock重置发布起点。共享target退休保幸存owner的clock和事件位置，无新播放表、registry、永久Swift队列或值副本。首批自然Single正帧/同层接收之外的seek触发、frame0、Loop/Mirror/反向、大跨步次序及child事件不据此授官方一致；未资格只限制事件执行，原值轨继续。无可路由layer身份的来源也保数值链，不构造假layer或Puppet身份。

共同接收与typed值职责归[animationEvent合同](scenescript-api-coverage.md#animation-events)。验收复用IR/TargetCompiler/PlaybackRuntime、真实Domain/typed entry和原FrameDriver门，核重复采样/preview、端点/暂停/命令、Combined/退休、局部坏事件、发布失败/receiver回滚/peer及Puppet邻界；实际作者须从自然事件到自身handler、原命令/显隐及同subject材质/最终GPU，而非只报callback或非黑。官方输入及证明范围归[运行证据](runtime-evidence-current.md#property-timeline-events)。

<a id="camera"></a>
## 相机、world 与 Cursor

每阶段的 descriptor、layer map、world frames 来自原 FrameWorldProjection；cursor、Puppet 与 emission 复用同阶段数据。camera factory 消费当前成员与 render order；不再从 base descriptor 选已销毁相机。隐藏不等于销毁，parent 变换保持；当前 winner 缺 world/FOV 时回 general，不跳到任意邻 camera。

原 WorldFrameResolver 逐条收集尚未决议的父链，再按原顺序从父到子发布。同拓扑、无挂点准备回调且当前变换集中在不超过一半层时复用不受当前 typed 变换、已发布骨挂点或祖先变动影响的作者静态矩阵；动态子树仍按原次序重算。循环仍按原作者遍历顺序截断并按原路径计算；缺父回本地矩阵，骨骼挂点在原父层发布点计算，保留 live／bind 回退及乘法顺序。有挂点准备回调的阶段完整发布本帧矩阵，回调看到的已完成前缀不变。不新增帧缓存或拓扑 owner。

Default2D origin/zoom 的真实作者来源可能不同，不能用同一个 layer ID 代替两条输入。native perspective 与普通2D、camera parallax、depth parallax 各有自己的空间语义，不统一改成屏幕像素偏移。

普通二维画布的 `general.zoom` 沿[原相机输入合同](../architecture/runtime-architecture.md#default-2d-general-zoom)发布 `.camera(.generalZoom)`；静态值与 wrapper fallback、独立数值 Timeline、直接 user property、scene return-only Scalar Script 共用原 prepared definition。CameraTransforms及原path继续发布原 `.camera(.zoom)` 相对倍率，getter缺省1；完整记录改eye/center再回写只影响这个原通道。原CameraFrame factory一次组合General基准与相对倍率，再除cover世界范围，不另建时钟或setter状态。General缺省1、沿原相机0.01…100数值域；热更由原live consumer消费，Script失败保合法fallback/current及健康peer，HDR仅约束bloom。

存在作者camera声明时保原路径，不由General新增writer或替健康path制造冲突；General与path叠加、native perspective及未实现组合不列支持。linked、相对动画和动画混合Script/user保声明与局部诊断，不拆关系后发布独立轨；合法作者fallback仍可消费。General由原CameraInputProfile准备并按实际ortho消费者热更，原static CameraTransforms fallback1保留。实际画面及官方控制的证明范围归[运行证据](runtime-evidence-current.md#general-zoom)；官方显式相对倍率与General的组合公式、roundtrip晚段仍未获资格。

原 pointer owner 保存实际本屏坐标、按钮和边沿；命中使用最终输出 geometry/提交结果，不能用 source atlas 框代替。local/global monitor 按活动 owner 安装/移除，状态未变不反复重建或重置手势。

<a id="fullscreen-cursor"></a>
### Fullscreen 的鼠标事件

Fullscreen utility 的交互面是本屏 viewport，不要求作者 `size`，也不把普通图层的 origin/scale 套到全屏 raster 上。原 CursorHitAdmission 按实际 utility kind 接纳，原 Surface 的 cursor sample 为它提供命中与离屏 capture 投影；其他无尺寸图层保持原拒绝。standalone 与借用的 typed owner 使用同一几何职责，不另建全局监听或状态。

同一 sample 只生成一次原 `sceneScriptSurfaceInput`，world/input cursor 仍由当前 camera 反投影到作者世界；fullscreen event.localPosition 直接消费该 surface 的 top-left screen pixels，不能套普通图片 lower-left local pixels 或从 canonical raster 逆推世界。原 inside、solid、capture、leave/up、owner identity 与失败事务保持，缺 surface 只使该 fullscreen 投影不可用；普通卡片继续原 MVP 与本屏已提交文字几何。替换原“所有 cursor 层必须有 size”的关卡及其零尺寸 quad 路径，不给 descriptor 伪造尺寸。

验收核真实候选构造的 standalone/borrowed、改名、普通无尺寸/坏尺寸和健康 peer；原 Surface→事件→作者位移→named mask→最终输出须在原样本三点往返成立，另核独立真实邻例。官方单次 fullscreen move 只支持 top-left screen-local 与 camera world 的分工，点击、连续离屏与多屏仍独立取证，不借该观察改普通图片事件或 button。

<a id="cursor-puppet-surface"></a>
### 多 Surface 的拖动与脚本骨姿势

Session 仍每个模拟帧执行一次共享 SceneScript。单 Surface 保留本屏原输入。多 Surface 由现有光标队列确定本帧作者输入来源：先保本帧进入时已捕获且仍存活的屏，再取本批首次成功捕获按下的屏，最后用当前命中的屏。无命中且无捕获时没有共享屏坐标。捕获按下、离开和释放继续使用现有有序事件和各自实际屏幕投影。 本批按下的预路由只认仍有有效 cursor 绑定的命中层；上批已经停用的最后一个绑定不能因几何仍命中而留住旧屏。同层仍有有效绑定时保原捕获。当前批回调到实际分派时才生效，不倒序重选本批已定的屏幕与事件。

路由先按显示 ID 升序取完各屏队列。相同时间戳组成一行，同屏重复投影以最后一条为准。按时间戳升序逐行选择仍有投影的捕获屏、首个指针在内的屏、上一屏或该行首屏，最后处理当前轮询。任一屏溢出或合并后超过 512 个不同时间戳，整批边沿作废，只用轮询重建状态。即使不再分组也必须取完各屏的原始批次，供快照失败时按屏恢复。

光标程序按样本顺序、再按作者绑定顺序识别事件。有效绑定直接比较本层前后命中，跨屏即使仍命中同层也先离开再进入。捕获后的移动和释放按需读取本层投影，释放缺投影时沿用捕获位置；只有当前仍命中才记录点击。前后均无命中且无捕获时只跳过绑定扫描，按钮、位置和屏幕状态照常推进。每个样本结束时只保留仍有有效绑定的层的命中，同层最后一个绑定因超限停用后不再保留悬停状态。 重叠层的按下仍由最上方的有效拖动绑定优先取得；下层只有仍有效的拖动绑定才需退让，光标程序已停用的拖动绑定不阻止同层健康的点击。本批回调内新出现的失败不倒序改变已识别的事件。

脚本读取的当前骨与普通 `input` 取同一来源 Surface，从已准备的 pre-script pose 与作者世界矩阵取得，只发布一次。父索引只在原姿势 owner 构造时按脚本 ABI 转换；普通帧冻结 typed 骨矩阵和 query 覆盖，仅选中的 Surface 为回调组装 query／render 局部矩阵。非来源屏继续供自身挂点与物理，不组装名称或 Double 矩阵；骨世界诊断仍取同一姿势。骨世界变换保留层级、对齐和画布轴向，摄像机视差只参与绘制和可见命中投影。骨读取与写回共用这份作者矩阵，替换向视差绘制矩阵传零指针的做法，该做法仍会带入图层位置产生的固定平移。来源退出、更换或停止提供骨查询时，恢复该场景 launch 已准备骨位，下一份当前姿势按实际来源发布。各 Surface 继续推进自己的物理、接纳原共享局部骨写入并蒙皮。共享图层快照的 attachment 与屏域存储各按原单屏资格接入。同一 cadence 的独立跨屏操作或上一帧重试事件继续携各自原投影，逐事件骨读视图仍待证。

原 FIFO 取样先于共享快照发布。若快照或骨发布失败，原批次复位，健康作者回调保持原阶段和原提交寿命。复用已计算的每屏 world，候选丢帧和 GPU retry 都不重放作者输入。验收覆盖单屏两根骨、双屏相同拖动、视差开关下的半径内外边界、未按键、跨屏捕获与释放、原批次失败，核同帧脚本写到实际末端，并复测独立作者。物理多屏和官版未接到真实按键的试验分别保留资格边界。

<a id="text"></a>
## 文字

CoreText/CoreGraphics 负责字体、shaping、glyph advance、baseline、行距、对齐、padding 与 raster。字体 explicit-system-default 与当前值缺失分开；作者字体资源经同一路径解析，fallback 不证明字形等价。

Session 共享一个 DynamicTextTextureStore，按内容/样式签名和 generation 合并在途工作。普通稳定帧不重排/重栅格；每屏只采用 ready snapshot、prepared/submitted 纹理与几何。cursor 使用本屏最后提交的文字几何。

初始与动态文字均作为 layer source，raster 颜色与 layer tint 保原乘色语义。没有实际活 layer/clone/named/particle 消费者时退休活动 producer 并撤迟到发布权，保留准备模板与冻结/GPU 引用；hidden 不作为退出。Surface rebuild 复用共享 Store，完整 stop 排空已接纳任务。

隐藏文字的效果后 named 供货沿[原输入与发布 owner](render-graph-shader-coverage.md#named-input-ownership)接入。Store 只提供冻结的 ready raster、原 extent/几何和内容 generation；原 Program 消费它并发布实际最终图结果，不重栅格、另建 clock 或混用 glyph generation 与 named frame epoch。无效果文字保持原来源路径；已有 FramePlan 时核实际 graph 输出，缺资源的局部旁路与无 Program 的精确 base-source fail-soft 分别保原责任，不将它们称为效果执行。未绑定可选纹理的 Resolution 由[原 shader 准备合同](render-graph-shader-coverage.md#unbound-texture-resolution)供已资格的数值，不新增文字资源角色。当前边界与真实 CoreText 供货结果归[运行证据](runtime-evidence-current.md)，任意文字图与完整动画仍需独立验收。

<a id="text-raster-ink-extent"></a>
### 文字栅格的垂直墨迹范围

初始与更新文字沿原字号、换行、行数、对齐和装饰准备实际 CoreText frame。已定位的行基线与同一行的字形轮廓决定垂直墨迹范围。排印 ascent/descent 用于原行距和锚点，它会漏掉实际越界的墨迹。轮廓位于栅格内时沿原画布。实际越界时，按墨迹范围量化扩展画布，计入原生栅格边缘覆盖并留一行透明取样空间。背景及原装饰几何仍按名义框绘制。一次绘制复用原 frame，触及原纹理上限时缩放其位图映射，保留字号、布局和逻辑位置。

扩展行沿原逻辑单位/栅格行比例换算。原 layer source 发布原中心下降量和绘制锚点修正，后者仅用于实际栅格 quad，保上、中、下对齐与屏幕锚点。SceneScript 命中继续用作者几何及原中心下降量。纹理、实际 extent、绘制修正与 generation 同批发布，Graph 和 Resolution 消费完整扩展面。退出将名义测量框当作实际栅格边界的旧行为，保原不可用布局和取消边界。普通帧只用已准备几何。

验收核可重现的下越字形、合格在框字体、初始/更新同像素、资源改名、三种纵向锚点、原装饰及封顶情况，再核原作者的滚动和文字环、独立 named 文字及普通锚点文字。原作者和官方行为的已证范围归[运行证据](runtime-evidence-current.md#circular-text-edges)。

<a id="text-fallback-line-metrics"></a>
### 回退字形与主字体行框

主字体定义行高、首行基线与末行下界，缺字回退只补充实际字形及水平 advance。固定官版色板使用同一份 Alcubierre，中文及混排行距与纯拉丁相同；嵌入同一全覆盖字体时，改用该字体自己的行距。CoreText 默认以回退字体的较高上升量代替该度量，会抬高行框并把后续行推出作者布局。

在现有文字准备中复用原字体和 CoreText 断行。实际字形的行度量和主字体分离时，从主字体的等字号基线取得名义行框，把原行定位于该基线等距序列。原宽度、换行、行数与字形墨迹继续由 CoreText 给出。量测、填色、描边和真实墨迹扩展共用定位，初始和动态内容沿同一来源，普通帧无布局工作。不引入每作品缩放或字体替换。

验收比较同字节主字体的纯汉字、混排与拉丁，覆盖全字符墨迹、实际多行换行、资源改名及独立原包。系统回退字形会因平台不同而有像素差，取证按基线与名义行距区分。

### 文字 HDR 亮度

文字前景 `brightness` 是 HDR gain，[官方作者说明](https://docs.wallpaperengine.io/en/scene/effects/bloom.html)也将文字列为此选项的消费者。Document 准备 TextStyle 时按已解析的 `hdrEnabled` 采用：非 HDR 为1、HDR保留声明值；原始对象和 Layer 继续保真。初始/动态栅格共用有效样式，替代无条件烘入亮度的采用方式，不向 Store/loader 传 general，也不加普通帧分支。

新 launch 重建样式，Surface rebuild 复用 Store，不新增缓存字段或迁移状态。`backgroundbrightness` 仍需独立语义资格；HDR开启保既有8bit栅格行为，不表示高光保真。验证使用非白色0/1/高亮、wrapper及改名的初始/动态纹理，核字色、alpha、几何与原声明，并保HDR原输出；固定扫描相位、真实邻例和官方截图各有独立证明边界。

源码：[DynamicTextTextureStore](../../../MyWallpaperX/Core/SteamWorkshopScene/Systems/Text/SceneDynamicTextTextureStore.swift)。字体/排版精确像素、所有样式与官方布局 parity 仍需逐输入比较。

<a id="providers"></a>
## Audio、Media 与纹理 provider

平台服务唯一生产，Session 冻结一次快照供 VM 与 Surface 消费。活动需求由真实 prepared material、脚本、Sound/粒子与 source consumer 决定，不从 project 声明或纯 launch 定义猜采集需求。

- Audio 的系统采集与本进程 Sound 播放需求分开；未授权、静音、无数据有明确输入状态，不伪造波形。AudioBuffers 的数组身份、采样时机与处理范围按实际 host 消费。
- 系统 Media 经原服务/系统宿主与 inbox 发布 metadata、状态、进度和封面；平台补充不能替换已选来源或用旧曲冒认新会话。真实播放器字段、权限及切换分别验收。
- current/previous thumbnail、fallback、pending、decode failure 与 accepted clear 分开。Session Store 唯一生产各 purpose；任一屏成功提交后消费单份 pending 输入，所有屏使用同一冻结 snapshot。
- accepted absent 清该 provider 的 current/previous 长期 publication；discard 还原基线；旧 snapshot/GPU 使用期不因订阅退出缩短。
- 需求只在 committed 拓扑或实际 owner 禁用/恢复边界重算；最后 consumer 退出撤采集/订阅。hidden、dormant、bad return 和活 alias 保留合法需求；source alias 依实际 consumer→prototype 关系判断。

视频的逻辑/解码需求与 Sound voice 见[媒体](material-video-assets.md)。普通帧不经 IPC 同步查询播放器、启动 helper 或传完整封面。

<a id="scene-work-presentation-20261128"></a>
## 作品级取景、监听和主题配色

官方2.8.0.42用原包在960×623窗口对照。3174321827覆盖模式位置0与100分别取作者画布上、下端，等比容纳露出底部的 `Text Layer`。官方自由取景的缩放100接近原尺寸居中。3603711180用作品内配乐关闭、开启、再关闭音频监听，音频条对应消失、恢复、再消失，时钟与播放器仍在。原包哈希、设置值及像素见 `.artifacts/scene-common-controls-official-20261128/manifest.json`。

签名本机Debug的dylib `f2b6d825…34d`，1512×982，三份原项目/包摘要见 `.artifacts/scene-common-controls-local-20261128/manifest.json`。317在同暂停窗口核上下裁切、50/100/150%远近、作品适配优先及恢复全局。跨请求命令不改原帧，候选首帧确认后采用最新值并排空GPU。360用可重复频谱注入，开/关/新scope无输入的条形ROI亮像素为13570/1294/1104。本机未录制音轨。3820309850作者主题配色恢复白色，绿色主题ROI像素为0→9738→0。方向与能力同实机，完整显示留边和远近数值按[本机设计](../architecture/runtime-architecture.md#scene-work-presentation)，非同分辨率逐像素验收。

<a id="scene-extra-presentation-20261128"></a>
### 对齐、翻转、视差和播放速度增项

官方2.8.0.42的 1280×720 对照画布在 960×540 内以自由 100% 逐像素居中。单改 X/Y 50→40 时标记左移 224px/上移 126px。50/100/200% 的脚本运行时间和帧间隔实测约为 0.5×/1×/2×，渲染约 25 FPS。200%时，内嵌 8 秒 MP4 仍以每墙秒 1.00 秒推进，3 秒 WAV 实长不变。已确认翻转命令键，官版鼠标命中、色彩开关实效和滤镜参数仍缺合格窗口正控。实机原始数据在 `.artifacts/scene-extra-controls-official-20261128/manifest.json`。

签名本机Debug `2f53780e…f847` 用3174321827原包在1512×982暂停窗口对照五种适配与水平翻转。翻转帧与原画面镜像的平均通道差小于0.5，恢复后逐像素一致。50/100/200% 记录约0.5×/1×/2×场景时间，同会话成功排空GPU。真实AVPlayer验证双速场景下视频取帧与查询保持1×，作者局部速率、暂停恢复和跳转继续生效。原生面板在324×356下验证标签和控件对齐、滚动可达作者属性、折叠保值与共同恢复。本机数据见 `.artifacts/scene-extra-controls-local-20261128/manifest.json`。

复审版签名本机 Debug `3d8e532f…d7fe` 验证普通视频与素材槽位在冷暂停时呈现真实首帧，保持零时刻，恢复连续。原生属性窗口以 356pt 高度发送 Tab 与 Shift-Tab，验证两区焦点与自动滚动，折叠时反向回到开关。全键盘访问采用测试进程内设置。另核空快捷方式恢复默认、通用编辑不发作者刷新以及关闭监听的候选不改现役的采集范围。3603711180 原包 `15ccfaf8…8b01` 经隔离启动、注入 PCM 后截得含频谱条的窗口帧，3 秒后正常排空 GPU。

<a id="limits"></a>
## 当前限制与最近门

完整平台输入/播放器覆盖、全部 target 组合、原生屏幕映射、任意字体排版及所有跨 owner 事件顺序不能由单个合成输入门推出。开放项见[队列](../roadmap/scene-open-breakpoint-queue.md)。

最近行为入口：[属性准备复用](../../../script/tests/scene/test_scene_property_preparation_reuse.py)、[Timeline](../../../script/tests/scene/test_scene_timeline_runtime.py)、[Default2D](../../../script/tests/scene/test_scene_default_2d_camera_inputs.py)、[动态文字](../../../script/tests/scene/test_scene_dynamic_text_generation.py)、[媒体 Store](../../../script/tests/scene/test_scene_media_thumbnail_provider.py)。
