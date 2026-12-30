# Scene 格式与作者数据

<!-- document-role: current-state -->

<a id="resources"></a>
## 文件与资源

`project.json` 选择 Scene 文档并声明用户属性；`scene.json` 提供 general/camera 与有序 objects。资源经 `SceneResourceView` 的实际所选 Root/entry 读取，loose、package 与 stock 保持原相对路径和来源身份。结构读取与可选播放资源失败分开，不能因无关目录文件或可选缓存变化阻止合法内容。

- `SceneResourceView.resolvedResource(forReference:)` 先按原引用查找。仅无扩展名且未命中时，依次尝试 `<引用>.json`、`materials/<引用>.json`、`materials/<引用>.tex`、`<引用>.tex`。每种写法都按 package、loose、stock 的优先级查找，命中即停。stock 还接受 `assets/` 前缀。
- 每个 Root 的本地化和固定规则查找表都保留首个匹配项，键相同就共用存储，首次分歧才分开。包内目录向上查找父级时，只有已处理过的同一 UTF-8 拼写才能提前结束。
- `SceneAssetCatalog` 合并作者资源时按首次出现的相对路径身份确定顺序，同时收集模型 JSON 候选。stock 不占作者顺序，按实际引用和动态创建所需的模板读取资源正文。
- 材质 pass 的纹理槽只归一一次：保留位置、空槽和原有非空路径的顺序与重复，紧凑引用从同一结果投影。材质脚本和效果引用仍按作者 pass 顺序发现。前向依赖准入逐 pass 核紧凑与带位置两份路径，不把二者当作等价输入；任一实际可见 pass 依赖当前主画面仍不走前向路线。
- `SceneRenderDescriptorBuilder` 先取目录里的模型链接，再追加静态模型的直接链接。按模型与材质路径组合去重，保留首次出现的原始链接。链接键统一斜线并按当前区域设置转为小写，保留两端空白；程序化固体的模型别名另按 `SceneModelResourceIdentity` 去掉两端空白。空索引只跳过对应查询，不跳过材质通道、取消检查或资源校验。
- `SceneTexturePathResolver` 优先使用图层提供的基础纹理路径。沿模型查找时，先取材质链接，再取首个匹配的材质通道中的第一张纹理。每张表先顺序查找，累计跳过的行数达到表长的 16 倍后，下次查询才建立行号索引。[顺序查找和索引查找](../../../script/tests/scene/test_scene_resource_view.py)都取首个匹配行，即使该行缺少材质或纹理，也不改取后面的重复项。
- 基础纹理名含明确 TEX、PNG、JPG 或 JPEG 扩展名时只查原写法。普通 ASCII 名称先补一个候选后缀校验路径，复用规则合格的斜线拼写，仍先按各后缀查 `materials/`，再查根路径；每个拼写沿原资源顺序。Unicode 和特殊非法输入继续原格式化与校验，不变更命中后读回的物理身份。
- 内置资源清单、材质与 shader 源码只共用小写十六进制 SHA-256 编码，不共用输入。清单校验原始 payload；材质形状指纹先把各 pass 的字符串 shader 替换为 `$shader`，再按键排序编码 JSON。DEBUG 原始材质和 shader 源文件指纹都按各自文件字节计算；shader 合同仍按规范化载荷计算。
- Effect definition 的资源类别使用 `effects/**/effect.json`。material 引用独立文件，其 `passes` 继续保序；shader identity 与 `shaders/<identity>.vert/.frag` 对应。
- `SceneStockAssets.bundle/assets/...` 提供原路径资源。Particle、字体及已接入的材质/纹理 consumer 复用它；文件存在不证明该资源类别均有运行消费者。
- 用户纹理、视频、字体、TEX sidecar 与 shader include 沿原资源入口校验一次；帧消费 typed 引用与 generation。
- shader include 请求先折叠一次相对段，再按调用文件所在目录、shader 根的顺序取候选。上溯不能越过 shader 根；候选同路径时保首次拼写。同一条边保留各候选的选中来源与必要的上层缺失证据；相同内容取首个，内容冲突报告两条路径，后出现的非缺失错误仍可盖过已读到的候选。

源码：[ResourceView](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Assets/SceneResourceView.swift)、[资源类别](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Assets/SceneResourceIndex.swift)、[AssetCatalog](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Assets/SceneAssetCatalog.swift)。

<a id="document"></a>
## Project、Scene 与对象

作者 IR 保留缺席、原始表达、来源及顺序，不把静态 fallback 改写成当前值。未知字段可保留；只有真实 consumer 消费后才有执行意义。

| 数据 | 消费合同 |
|---|---|
| project 用户属性 | 保留定义、类型、默认值、显示条件与绑定；不是扫描效果后猜出的 UI |
| general/camera | 清底、画布、投影、视差及颜色意图进入 typed descriptor |
| objects | 作者顺序进入 render order；parent/children、dependency、attachment 是不同关系 |
| 静态值、user、animation、script 包装 | 先保来源，由属性/Timeline/VM 的目标 compiler 决定可执行组合 |
| `visible` 与 `alpha` | 独立值与独立 consumer；透明、隐藏不能用来删除实例或资源定义 |
| format/client version | 保留作者事实；只有实现明确消费的版本分支参与准入，不把未知版本号当全局播放许可 |

相机、颜色、灯光、粒子与材质常量共用[作者数字文本扫描](../../../MyWallpaperX/Core/SteamWorkshopScene/Format/SceneAuthoredNumericInput.swift)，空格、逗号、制表符仍按原 `Character` 边界识别。消费侧规则不合并：文档向量和粒子拒绝含无效 token 的字符串；灯光继续要求三个有限的 Float、只读取直接作者值；材质常量继续保留原文本及可识别的分量。数组、动态绑定和帧执行语义不变。

动态创建、排序和销毁改变当前 topology，不能重写原始 SceneDocument。完整 current record 与出生资源分别保存；细节见[SceneScript](scenescript-api-coverage.md#layers)。

<a id="effects"></a>
## Effect definition 与有序图

`passes` 中 material、copy、swap 按作者顺序生成节点。`fbos` 定义 effect-local logical identity、尺寸、格式、clear、unique 与条件。相似名称不能代替真实声明，也不能用 render order 猜依赖。

- `previous` 指该 effect 的输入，即 layer source 或前一个已准入 effect 输出，不是任意时刻的屏幕截图。
- 显式 framebuffer binding 绑定所声明 FBO；颜色/数据用途和 readiness 由实际 sampler 与资源事实共同确定。
- `copy` 复制当前版本；`swap` 交换图中的逻辑版本关系。两者都由原 target/transition/submission owner 管理，不创建独立 history 或 blit owner。
- `compose` 表示有序的 full-frame 合成转换，只在已证明的图形态执行；不是任意节点的通用 blend 开关。
- condition 在准备期消费当时可证明的 combo/provider；被裁掉的 target 或节点不能留下悬空活 binding。
- definition function 是显式调用的动作登记；Shader `[PASS]` 是 shader 变体元数据。两者都不自动成为 graph pass。
- `unique` FBO 可承接跨帧 history。显式 clear 是初始化值。准备阶段记录可能丢弃片元的写入。若该写入是本帧对目标的首次写入，target plan 沿用已有历史初始化路径，编码时保留未写像素。完整覆盖的首次写入不为此复制历史。

源码：[作者计划](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Graph/SceneAuthoredEffectRenderPlanner.swift)、[GraphAdmission](../../../MyWallpaperX/Core/SteamWorkshopScene/Compilation/Graph/SceneGraphAdmissionCompiler.swift)。执行与局部失败见[Effect](effect-execution-coverage.md)。

<a id="materials"></a>
## Material definition

Material pass 保留 shader、texture slots、instance 覆盖、user texture、combos、常量和 render state。槽位 hole 与来源 ordinal 不能压缩；effect binding 和 shader default 也不能被合成一个“首张纹理”。

自定义 MaterialProgram 的准备入口要求有效的 blending、depth test/write 和 cull state；缺省是否可用由该实际 consumer 决定。builtin image、source material 和 effect 不能互借默认值或准入结果。当前 typed state 包括 normal/translucent/additive/alpha-to-coverage、enabled/disabled depth、normal/nocull 及独立 alpha-writing。

已声明 `sceneTexture` 的裸 key 在准备入口可形成 property identity；带路径语法的名字仍是 asset，`_rt_` 仍由原词汇表解释。不能用当前属性值、下划线前缀或显示 label 猜来源。

<a id="binary"></a>
## 二进制资产

| 输入 | 当前入口与边界 |
|---|---|
| TEX | `SceneTexContainer` 保 mip、压缩格式、sprite/atlas 与物理尺寸；解码/上传由实际格式 consumer 决定，颜色和数据用途分别保留。原包出画验收见[大纹理](#author-large-texture-admission) |
| TEX lookup volume | 有严格 3D volume 资源上传路径；不据此宣称完整 LUT effect/材质采样已接入 |
| MDL/MDAT | Reader 保 mesh、rig、stream、part、weights、attachment、clip 与未知边界；越界或不支持 framing 不伪造 quad |
| MDLA | Reader 保 TRS、alpha、事件与 auxiliary presence；Selector/Evaluator 决定哪些通道真正进入 pose |

模型和裁剪的限制见[高级对象](advanced-object-coverage.md)。Shader 语法、颜色与采样规则见[Shader/Graph](render-graph-shader-coverage.md)，不在格式层选择视觉算法。

<a id="author-large-texture-admission"></a>**大纹理恢复出画。** 2837714038 的 LZ4 RGBA8 图集是 8192²、268435456 字节、43 个精灵。2013396457 的 PNG 基层有 91635857 编码字节，3950×5790，另带 10 级 mip。旧读取器分别拒绝两种有效输入。新读取器通过原包精确解码与 Metal 回读，签名 Debug `223fa836…a3d` 在两份未改原包的 960×623 终端合成捕获中均呈现主图，加载率 1/1。终帧 SHA 首段分别 `6142c02925f45c53`、`fc1ca625c0b60e3f`。该次为隔离离屏合成，未比较官版同帧或驻留峰值。
