# 视频与声音运行边界

<!-- document-role: current-state -->

<a id="sources"></a>
## 原媒体 owner

视频 layer、material 资产、用户纹理视频和已支持动态实例沿原资源入口准备，Session 的 video registry/source 持有实际播放状态与 AV 生命周期。帧只消费 ready/last-ready texture publication；AVFoundation 可读格式与作者入口资格分别判断，不因文件扩展名宣称 codec 支持。

基础模型图预检已完整识别普通 MP4 TEX 时，几何发布后的原普通请求核对选定的源版本，随后结算不上传。静态 TEX、条件变体、体积、Puppet 和延迟图片各沿原准备。[基础图准备](../../../MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/ScenePreparedDeviceResources.swift) 和 [Session registry](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Providers/SceneVideoTextureSourceRegistry.swift) 各在原媒体入口取得[已完成文件](../architecture/scene-resource-admission.md#authored-video-file)。冷切交接的活动与候选各持实际 AV item、播放位置和供帧状态。找不到可借文件时按[原载荷合同](../architecture/scene-resource-admission.md#mp4-tex-snapshot)交给写者，失败保持局部回退。 [读取与原作者验收](../../development/wallpaper-quality-work-card.md#scene-video-tex-redundant-load)

Sound 使用独立的 SoundPlaybackProgram/Registry、voice 和局部播放计划。声音播放不拥有视频 clock、Scene 频谱采集或最终视觉输出；随机等待、hidden、暂停与退休分别处理。

材质视频首次成功交给同 Session 的 Registry 后，Catalog 只保留原输入、精确来源版本与 codec，不再强持压缩载荷。普通加屏从同设备 Registry 取得同一个 Source，即使暂停或 remux 在途也不重读。MP4 私有文件、WebM writer、解码和失败状态继续由原 Source 持有。同步创建失败保留原载荷以供后续准备；确需在同一 Catalog 建独立 Source 的缺项，只能按原授权与同版快照补读，版本已变不得采用。

素材文件的授权/OwnedFile 与 AV borrower 持续到实际读取结束。stop、释放一个 texture 或 GPU barrier 都不能代替 AV item/asset 借用终态。

用户属性视频的每屏准备只交已验证的 typed publication；同屏原 FrameTextureRegistry 以相同资源代次供给 typed 请求及兼容裸键，不在帧组装另建一份裸视频纹理表，也不把已交给 Registry 的纹理状态再转发给材质准入。静图的原裸键依旧兜底，其他 purpose 不得冒充颜色；从准备文件到首帧待取、当前代次、旧帧复用、拒帧回滚、暂停与退役仍由原 Source / Registry 承担。

<a id="position"></a>
## 视频时间与发布

Lifecycle 在单调宿主时间上持播放位置与意图，Source 持同 item/目标/UUID 的定位状态。视频取帧、脚本查询、局部速度和暂停/恢复消费同一时间。作品模拟速度与媒体分离，Sound 随机间隔也走同一个宿主时间。currentTime/stop、真实 EOF 及影响 duration 映射的 loop 变化可请求定位。普通 play/rate/恢复只重锚，不每帧 seek。

- Registry 在绑定或清理不可用 metadata 时更新 SceneScript 的首设备行号；每次脚本读取只采各源当前位置。较低设备无 metadata 时不切到下一设备，已发布快照不受后来绑定或退休影响。
- Registry 在 Session 暂停时将宿主时间传给新建的普通和素材视频源。首帧等待期间视频保持起始位置，恢复后由同一媒体时钟继续推进。
- 定位完成只记录 backend 事实，不修改逻辑时钟或立即发布。后续 prepare 按最新视频位置取图。失败保 last-ready。
- Source 至多保一份未发布 decoded payload。同源同目标可复用，但新定位、目标变化、stop/退出使候选和旧 token 失效；6→2→6 必须产生新的定位关系。
- publication 由本次计划生成，成功 commit 才推进 generation/last-ready。取得的像素不是可回滚时钟；普通拒帧不恢复已经消费的 Scene 命令或后台 anchor。
- 未准备输入、坏解码和暂时 pending 只影响实际 consumer；不能重放 VM、回滚整景或拿旧 ready 冒充新定位成功。

### 视频资产的颜色用途

opaque 视频资产可作为 `straightAlbedo` 进入已证明的 shader 颜色输入。准备边界由原 Catalog 发布 `preparedVideo(opaque)`，只授 launch envelope，不制造 ready 帧；实际 Frame 必须由 CoreVideo 元数据证成 opaque，才能按原请求 purpose 发布。原 PMA 颜色和 opaque `preservedChannels` 继续沿各自合同，normal、PMA/未知 alpha 的 straight 请求不扩张。

准备与发布在原 Catalog/Frame 内采用，复用 registry/source、格式事实、typed slot/颜色边界及 compositor，straight 请求保留原 purpose。Source 的真实解码终态由 Bridge 传为 unavailable；Resolver 对实际选中且终态不可用的颜色/data资产传递明确视觉失败，Graph 只在既有 pre-encode 拓扑/事务证明允许时沿原输入 passthrough，保健康 suffix。pending 仍拒帧重试；缺 registry、incomplete、错 identity/purpose/sampling 的边界保持拒绝。资源准备与降级各由上述现有 owner 承担。

验收以同 shader 的静态红纹理为正控，真实 MP4/TEX 经 slot1 与 utility 捕获背景共同构成最终像素，核冷暂停、正常播放及资源/变量/ID改名。现有真实 AV/publication 门验证 opaque、PMA、未知 alpha、原 PMA/data purpose及错误 identity；另核隐藏不阻塞、坏视频不拖住候选且保背景/健康peer、pending不冒充终态、非法publication仍拒绝，以及独立真实邻例。此范围不授全部 codec、透明视频或官方像素 parity。

源码：[VideoTextureSource](../../../MyWallpaperX/Core/SteamWorkshopScene/Resources/Providers/SceneVideoTextureSource.swift)。

<a id="inactive-material-frame-acquisition"></a>
### 未使用的材质视频取图

确定无读者的 `.asset` 视频只维持原起播、对时、暂停/恢复及 EOF，不取图、导入 Metal 或发布新 generation。视频时间与提交屏障仍由原 Source/Registry 持有。重新消费按当前位置取图。

冷准备沿原材质 demand 和可执行 stage 归属：只有一个逻辑视频绑定且所有用途属于同一个可旁路的 effect，才用其 typed 显隐目标与同帧共享快照，明确为 false 时省取图。普通/base/source材质、动态别名、共享用途及无法证明的读者保持原供货。hidden layer 本身不是停止条件，named、forward 等仍可执行有效 stage。只给符合条件的视频携带一个目标，不另算层树、重解材质或新建需求 owner。

同一次 Surface 安装在首个仍需要的显示器处生成有序材质视频绑定，各屏共享这份只读表。Bridge 直接取每项的 Source 和已获准的显隐目标，不在每屏重建标识顺序，也不在每帧重复以标识查询两张表。无视频声明不建表，声明存在但没有 Source 仍为 unavailable。加屏可以取得新的一份绑定表，不更新已安装屏的绑定；取帧仍沿原 Source 和当前共享帧快照。原 Source 继续持有 last-ready 和刷新意图。暂停后若显隐目标恢复且正等目标帧，先返回 pending，沿原有界重试；同一帧的后续读口也不发布陈旧纹理，EOF 过零前保持原 hold。普通取图及提交/丢弃仍走同一链。

取图和同窗切换、暂停刷新及独立邻例归[实际证据](runtime-evidence-current.md#coverage)。此范围不授后台 AV 解码停止、整体能耗下降、所有隐藏视频可暂停或多屏实景资格。

<a id="switching"></a>
## 切换与呈现

原 Surface 保存上次正常呈现提交的普通视频 source incarnation。旧实际来源退出、新可见 ordinary source pending 时，原 PreparedFrame 可短暂不 present，沿原时钟/GPU事务继续工作，让系统保留上帧；不使用 cancel/deferred 冻结 VM。

当前等待上限为决策点 hostTime 后250ms，不因新 layer ID 或连续改选续期。同源换 ID、optional 增添、隐藏/离屏源和首次启动不冒充该切换。新帧 ready、永久不可用或到期即退出；group/named/effect 的一般依赖不从此直接路径推断。

暂停期沿原资源重试；每屏 prepared→submit 完成后只汇总是否有提交和是否延后，不保留临时逐屏结果。首次呈现仍使用同一批实际提交的 Surface；任一屏提交则保留共享 provider 发布，否则丢弃。正常 stop/drain 不变。当前可见性资格使用实际 quad/alpha，不能拿初始 visible 一个字段推导所有解码需求。

<a id="sound"></a>
## Sound 与命令

声音定义从原资源闭包进入 Registry；已接入的 play/pause/stop/volume、循环和随机计划由实际 voice 消费。SceneScript 命令与当前 callback/API 快照各有可见时点，不能因意图已入队就伪造 backend 已播放或已结束。

资源、目标和 request/command generation 决定命令落点；同路径不等于同播放实例。退休只撤该活实例，健康 peer 与实际输出保持。

<a id="limits"></a>
## 当前缺口

隐藏/离屏视频的逻辑时间、EOF/事件与 backend 解码停用尚无完整通用资格，当前不能直接 skip prepare 或借全局 pause 停掉无图源。多屏需求应取并集，不能由某屏缺 drawable 撤另一屏所需 source。现有 eager 工作仍可能是性能调查对象，不等于已证明可停。

全部容器/codec、seek/loop/负相位、group/named/effect 组合、长时间 AV 驻留以及所有播放器源都未由短窗代表证明。真实系统 Media metadata/封面见[provider](runtime-input-property-coverage.md#providers)；具体未闭项见[队列](../roadmap/scene-open-breakpoint-queue.md)。

最近行为入口：[材质视频绑定](../../../script/tests/scene/test_scene_material_video_bindings.py)、[材质视频资产](../../../script/tests/scene/test_scene_material_video_asset.py)、[视频 source](../../../script/tests/scene/test_scene_video_texture_source.py)、[重复命令](../../../script/tests/scene/test_scene_video_repeated_commands.py)、[初始呈现](../../../script/tests/scene/test_scene_initial_video_presentation.py)、[Sound 命令](../../../script/tests/scene/test_scene_sound_script_commands.py)。
