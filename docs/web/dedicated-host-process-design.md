<!-- document-role: active-plan -->
<!-- retirementCondition: 独立 Web 播放与三引擎交接验收完成，稳定合同接管后归档。 -->

# Web 独立桌面宿主与切换交接

状态：2026-10-18 已接入唯一独立播放入口，Debug 签名构建与协议/生命周期门通过；物理 Space、长稳与全作品兼容另验。

冷暖启动专项已结算，实施与停止依据见[完成记录](../history/cross-topic/wallpaper-startup-optimization-completed-2026-10-25.md)。本文继续拥有进程隔离、资源与候选交接；Web 退休 WebView/worker 复用未采用，下面的复用条件不等于现有实现或新的实施授权。当前仍以源码的一次 launch、空 daemon 预备为事实。

## 目标与依据

最小 WKWebView 对照在桌面和普通窗口层级均复现同进程主窗口最小化/恢复的约 0.5–0.7 秒 RAF 间隔；只有桌面 WebView 的独立 accessory 进程在另一进程窗口动画期间未复现该量级停顿，真实 Space 切换仍有约 120ms 间隔。该证据支持隔离主 App 窗口事件，不支持承诺全部系统/作者内容零掉帧。

本批把唯一生产 WKWebView、桌面 NSWindow、页面 bridge 与输入生命周期迁移到专用进程。保留作者页面、属性、资源规则、系统歌曲信息、音频频谱、暂停与多屏行为。Video/Scene 复用既有独立播放进程；三者统一遵守控制面与播放面边界，不为统一名称重写已成立的渲染器，不引入第二套 Web runtime interpretation。

## 所有权与协议

`主 App 请求/设置/共享音频与媒体服务 → WebDaemonHostAdapter → 有界 NDJSON → WebDaemonRuntime → 既有 DedicatedWebWallpaperHostPlaceholderAdapter → 每屏 WKWebView`。 两端的串行输入流分别持有行缓冲和 JSON 解码器；采用空预备宿主时保留已接收的半行。限长、协议版本、请求 UUID 和有序投递沿用原检查。

- Web 产品进程与空宿主采用 `.prohibited` 激活策略，与 Video 后台入口一致，不能取得前台焦点；桌面 surface 在 AppKit 启动后按 IPC 创建、以非 key 窗口显示。只有显式 DEBUG evidence 窗口允许 `.accessory`，便于独立画面取证。
- 主 App 不再创建生产 WebView。沿用同一可执行文件的独立 `--mwx-web-daemon` 入口，在产品装配前进入禁止激活的后台 AppKit run loop；普通 XPC service 不持有桌面窗口。
- 请求 DTO 只传不可变 URL、属性、可信 typed resource grants、profile、语言、显示配置与白名单。当前 `PlaybackResourceLifetime` 留在父进程直到对应子进程退出；退休复用实施时须拆 daemon instance 与每次 request/session 身份，以匹配该 request 的资源排空/reset ACK 或实际退出结清租约。仅逻辑取消或 blank URL 不足以释放。命令/事件带协议版本与 producer 捕获的请求/表面 generation，不能给旧回包重贴新身份。
- 属性、暂停、音量、速率、显示配置走有序控制；频谱只保留最新值并以控制为屏障。stdin、stdout 均限制积压与单帧大小，EOF/协议失败结束该子进程，不能继续显示失控旧内容。

属性消息携带独立的 property/resource revision 和完整授权替换快照。已提交 request 在崩溃恢复等待、恢复候选和显示重建期间也必须同步最新属性与撤权；不能只更新 active，也不能把另一用户选择的候选当作已提交 request。已退出 transport 只更新原恢复输入，不写 dead pipe；重启、reload 与多屏继续消费同一请求事实。授权粒度和消费边界归[运行模型合同](web-project-json-runtime-model.md#24-playback-context)。
**显示范围连续性。** 多屏开关沿同一设置入口投影到已呈现或在途的 Web 选择。等待退出、崩溃恢复及延后启动各使用原请求保存最新范围。交接排队与恢复期间，宿主启动输入沿同一控制逻辑收最新暂停/恢复、音量、速率和 FPS。排队作品没有进程时只更新其原启动快照，等旧输出确认退休后实际 launch 才投递，不改频谱、权限或首帧确认。对待提交的窗口，范围变化使旧确认失效并重备。整组已经可见时，先完成原交接与 finalize，再投递末次有变化的范围，让原宿主直接维护现有窗口。返回原值时消去延后指令。接管命令或范围投递失败时沿原恢复输入保留最新值，等真正接管后再发布就绪。其余活动窗口只收实际变化，空宿主不因开关启动。比较过只在每次 launch 重读全局偏好和在原请求上投影。原请求保留生产选择与恢复的唯一依据，无需第二份设置、启动分支或协议。端点门验证无活进程时往返、延期选片、可见后交接、后续新请求和失效端点。已提交的 Web 宿主退出后可在新候选准备期间保留原票据的恢复输入。若该候选也物理退出，先结算其失败、清掉候选引用，再重查既有恢复资格；不能依赖已经发生的退出回执再来一次。显示范围变化时，候选等待原进程真正退出再重建；这段时间仍由该候选占位，旧壁纸的恢复在排队和实际执行时均须让位。若重建进程未能启动，不会有退出回执，按当前意图重新检查原壁纸的恢复资格。较新的候选、退役已提交票据及停止继续优先，恢复尝试预算和可见确认不变。在非活动 Space 已撤回本次激活时，匹配当前已发激活且未确认可见的 `activationDeferred` 立即结束失败选择，不等另一轮可见超时；沿原撤销确认或真实退出结清候选，才恢复旧输出。该通知本身不是撤销或退休回执。签名原作恢复需实际换进程、保票据、使用最新启动字段并恢复作者画面。实际增减屏另在物理多屏验收。

**激活代际失效。** 候选仍在激活期间若页面重载或 WebContent 退出，子端发原激活失败并推进准备代。尚未开始下一次准备时，仅父端随后送达的、与本次失效一致的原激活 UUID 与代可直接触发该子进程关停，不再等原 2 秒回退。新准备、新激活、后续失效或停止清除旧身份；普通同代取消仍等原媒体确认。 输出授权变化先向现役表面投递音量、启动原生媒体门；只在既有准备、接管、取消或输出活动回执点等待一次群组确认，不创建无人消费的同组回执。窗口、导航、授权代与暂停仍须通过原检查，无回执的关停不被当作已确认。此关停不发送撤回 ACK，父端继续以实际进程退出结算精确候选并恢复原输出。
- 系统歌曲信息仍由主 App 的唯一 SystemMediaService 采集。子进程只聚合页面 demand、接收可还原完整状态的 Web 投影并投递各 frame；不传 Scene 原始封面，缩图仅在身份变化时传递，缺少同身份基线时有界请求完整重放。频谱也不在子进程新建采集器。
- 父 adapter 投影每个存活子进程的持久 store 使用与记录 identity；回收不能误删尚在运行或准备的 store。 每个 surface 创建实际 WKWebsiteDataStore 时只解析一次根路径/派生一次标识，并将同一标识交在用回执；不会在创建后重读可变链接。默认、非持久档仍无独立标识。diagnostics 回传到原 store；网络授权沿用原声明白名单，不扩大根目录。 记录回收从原宽限期、在用重试到 WebKit 枚举回执只沿同一次删除凭据。记录重新出现即撤销该凭据；即使同一记录很快再次删除，旧枚举也不能启动移除、第一次孤儿清理或占用新一次重试。当前记录和 Surface 的实时保护、持久化标识和原 30 秒宽限期不变。

## Web 输出音量控制（2026-11-05修复设计）

待确认可见不等于未授权输出。待提交候选在预备或失去输出授权时只保存新音量，不因此向媒体发出新音量命令；激活已开放原输出授权时，立即下发最新音量与静音，不等待可见回执。显式恢复授权先取最新暂存音量，再应用于所有现役表面；撤权仍投影零，旧的可见/媒体回执不恢复授权。此处不改变首帧确认、退休结算、暂停策略、系统音频频谱或协议。端点回放检查的是真实控制命令和请求归属；macOS 实际声轨、WindowServer 可见回执与 WebKit 媒体时序需原生复核。

已查静态链：设置/状态栏→共享Volume/Muted→Multiplexer→Engine→Web daemon→frame桥完整；页面旧逻辑只绝对改HTML媒体volume，实时WebAudio未受控，作者后写/离DOM Audio可绕过。修复继续复用此App/IPC权威，不加音量字段、transport、输出宿主或频谱采集器；以下实现已落地；本轮实际验证与未覆盖范围归[当前修复收尾](../development/code-slimming-program.md)。

同一兼容owner将宿主值作为输出master：普通HTML输出为作者局部volume×master，作者muted保留；实时AudioContext只在原生destination前接一个终端Gain。只映射指向该destination的connect/disconnect节点参数，保作者原destination对象、返回值、原生异常/重载；普通节点、AudioParam和OfflineAudioContext不改变。MediaElementSource成功创建后才标记该element已走WebAudio，恢复作者volume，由终端master施加一次系数，避免h²；不主动把HTML转WebAudio或改变CORS。

HTML沿现媒体record保存作者volume、viaWebAudio和实际lastAppliedNative写收据，getter供作者读取局部值；原生accessor读取实际输出。setter入口使用原生brand检查及每document一个无src/不挂DOM/永不play的原生audio转换叶，成功才对实际音源写一次；代价是一个无输出元素和入口原生转换，防止先写作者值导致静音短暂被绕过，不手抄WebIDL或在内部反复校验。原生controls的volumechange仅在值不同于lastAppliedNative时更新作者值，避免重复乘；不承诺采样级或跨frame原子静音。

文档内的实时 AudioContext 由构造和恢复入口登记一次。原生 statechange 确认 closed 后，宿主移出音量与暂停分发集合并撤监听；迟到的 resume 不重新收录。只调用 close、关闭失败、作者覆盖 state 或挂起都不作为退场凭据。缺少原生判据时保留原行为。验收要连续重建音源、关闭和调整音量，核对存活上下文仍生效、已关闭上下文不再写 Gain，原生关闭回执与内存回收另验。

原构造/resume/play入口承接late context、new Audio与正常detached播放；活动离DOM元素弱登记，pause/ended/原teardown退役，无新定时器或长期强持。父/子重复接触同一element复用同一record，各frame仍按现endpoint/序号接收当前host值；逐surface收到的master（含候选静音0）、重载/恢复的原snapshot与volume listeners/事件保留，不按listener存在猜测作者混音。普通作者通过通知进一步改变局部gain属于其混音，不做启发式补偿。文档解析期同一媒体方法的明确暂停以按需弱记录交给既有恢复分支；作者随后明确播放只撤这一记录。原 DOM 就绪后的混音准备、作者替换方法和原生挂起门不提前执行。 宿主恢复前以原生 HTML 媒体 ended 读取确认当前资源已播放完毕；完毕不主动调用 play 回卷，作者显式复播、换源/重新 seek、原生未结束的恢复及显式作者暂停仍沿原规则。这里只防宿主 JS 重播，不改变原生媒体挂起或登记寿命。

验收使用受控loopback同源HTML/WAV、真实WK及只向设备输出零样本的主动拉取sink：测host Gain后的真实PCM比值与HTML有效原生值，覆盖HTML/WebAudio/混合只乘一次、作者改写、mute恢复、late/detached、同源frame重复/导航、connect返回/disconnect重载/异常与Offline反例；测试sink主动消费实际输入并写零输出，不向设备输出测试声；不把静音输出优化导致的零基线当作通过。UI动作/Mux/IPC邻门保持，候选新宿主与原暂停/采集退役不变。新增局部记录只服务原生输出投影，替换旧绝对volume链；若串音、h²、对象保活或接口语义回退则停止候选并复核，不以callback通知当实际声音证明。

## 三引擎共同隔离合同

- 主 App 只拥有用户意图、设置、共享采集、异步控制与状态投影。Video、Web、Scene 子进程各自拥有窗口、播放时钟、渲染、输入及本地暂停状态；持续播放不需要主 App 心跳或逐帧许可。
- 唯一共享音频采集在后台通过带身份的线程安全投递端直接写入有界 transport，不经过 AppKit 主队列。控制面只更新投递目标与需求；Scene 保留 capture scope 与 daemon generation 校验，旧端点在停止/替换时撤权。系统歌曲信息按事件传完整快照，不能阻塞子进程播放。
- 页面音频需求由现有frame endpoint登记持有：注册必须绑定surface、文档nonce与endpoint token；主导航撤销该surface全部端点；早于hello/ACK的注册在确认后重报。屏幕及主App只聚合仍存活端点的需求，不保留独立screen Set真值。goodbye、导航换代、租约失效、拆屏与teardown沿同一退役路径撤销；其他端点仍需求时不得停共享采集，Scene/Video聚合不变。持续频谱只向声明需求的端点投递，旧evaluate completion/ACK不得恢复需求或flush撤销端点。页面恢复须以当前有效身份重新声明，不能靠旧租约复活。
- Web 端点首次需要某条频谱推送时才生成脚本，跨屏复用该条推送的正文，繁忙端点仍只保留最新待发值。推送和有需求的快照共用六位小数的逐项转换，保留原顺序和长度。不要把整帧交给一次 Foundation 可变参数格式化：macOS 实测标准 128 项会溢出并使宿主退出。无需求快照仍发 128 个零，不重放迟到数据。 频谱与租约 challenge 的异步回执不强持宿主、页面或端点；撤去该屏或文档后不等回执释放，仍在场的同一端点按原代次、租约及序号结算。 注册 hello 和歌曲信息回执也沿原路由弱借。歌曲信息脚本生成后，回执只持原 epoch、revision 与封面身份，不再持已编码的完整快照；活跃端点仍只等待一份最新待发值，成功确认后按原规则补发。
- 验收须覆盖唯一音频iframe移除后原生采集停止、双消费者只退一个仍播放、晚注册/重复ACK/导航/租约/重建与全退役；沿真实IPC+系统音频验证，不能只以JS事件计数或进程退出当需求回收证明。
- 三者沿用同一个 DaemonProcessTransport 的有序控制、最新值合并、EOF 与退出合同。引擎专属协议/首帧判据保留，避免通用包装抹掉实际就绪语义。
- 暂停或撤销频谱需求时，投递端先向旧合法 Video/Web 端点发送一次有序静音屏障，再拒绝迟到采集；不能只清父端快照而让子端保留旧柱高。Video 子端 CommandReader 仍逐条投递主队列；父死亡/EOF 已有共同后台硬截止期，入站合并仍为待收敛边界。
- 跨引擎准备期间保留旧输出。Web 在 snapshot 后补齐媒体 completion 和 WindowServer 确认，Video 在 AVPlayerLayer 就绪后补齐逐屏窗口确认，Scene 保留实际 first-frame-presented。唯一产品交接由 [播放生命周期与切换事务](../architecture/playback-lifecycle-transaction-design.md) 约束，主 App 确认旧输出退休后才 finalize 新输出。系统 Space/WindowServer/WebKit 本身调度仍可能带来短停顿，进程隔离不声称消除系统级暂停。

## 启动身份与 Dock

Web/Scene 复用主可执行文件，应用包默认以 `LSUIElement=YES` 的后台身份注册；这发生在 Swift 入口之前，避免启动后再隐藏普通 App 图标的闪现。主 App 的 `MainWindowCoordinator` 继续独占角色切换：打开主窗口升为 `.regular` 并显示唯一 Dock 入口，关闭主窗口回到 `.accessory`。Web 产品入口保留 `.prohibited`，Scene 保留现有后台窗口策略，子进程不执行主窗口装配。Debug/Release 构建声明一致。

采用已有主窗口角色权威，避免为启动图标另建 helper target 或改变 IPC/进程复用策略。验收检查构建产物的实际 Info.plist、子进程从启动通知开始的策略，以及普通主窗口的 Dock、最小化、关闭/重开和焦点行为；命令行 helper 或单次调用 `setActivationPolicy` 的通过不能替代应用包启动身份验证。

## 候选与交接

- 至多一个活跃 Web 子进程与一个候选。新请求取消旧候选，保留旧活跃画面；失败或超时仅结束候选。显式停止/跨引擎停止撤销两者和所有订阅。
- 点击后的异步作品准备与同 UUID 的空宿主启动并行；当前预备宿主不读取作品、不创建 WebView/窗口或订阅采集。完成后原子采用，hello/协议帧不丢。退休复用后只有已排空旧授权/任务并确认空文档的 worker 可进入原 warm 名额；standard 档仅完整配置 key 匹配才保留 WebView，不匹配重建；HTTP loopback 首批只复用 daemon。空宿主最多等 15s；它退出、协议失败或超时不撤销已经接纳的作品准备。异步读取期间由选择票据和请求 UUID 占位，直至同一请求交接、Manager 撤销（含原 40s 截止）或停止。旧 Web 在此期间退出或已有恢复任务尚未执行时，不得抢占该名额。替换失败后只等该旧输出对应的候选确认撤销或实际退出；进程已停但 IPC 尾帧尚未排空时保留候选至退出回调，未能启动则不等。新选择和停止优先，不改变已启动恢复的交接策略。
- 候选窗口先位于活动壁纸之下，不在 HTML 导航完成时覆盖旧画面。导航 ready 后对当前每屏 WebView 执行一次原生 snapshot preparation；成功只说明可生成当前渲染内容，不冒充物理显示呈现时间。 每屏原生媒体门只为当前期望状态保留一组等待回执。更换状态先登记新组，再同步通知旧组已失效；回调内再次切换或撤屏时同样结算当前组，不能以未执行的暂停/恢复确认成功。导航前的迟到原生回执只结束旧调用，不能确认为新文档。 WebContent 终止时先撤本屏旧导航身份，旧 finish／failure 不能抢在延迟重载前结算恢复；其它屏保留自己的导航。
- 桌面 surface 在首次显示前关闭 AppKit 普通窗口展示动画，保持目标几何直接呈现；作者页面的 CSS/JS 动画仍由原 WebView 执行。可见确认继续检查真实 WindowServer 几何/层级/alpha/Space 与媒体 ACK，不能以动画时长或放宽矩形阈值替代。
- 父 adapter 只报告准备/可见事实；WallpaperManager 事务授权激活，候选暂升 desktop + 2，旧输出确认撤下后 finalize 恢复常规层级。候选准备期间静音且不接管桌面输入，交接时应用当前音量并启用输入，避免两份作者音频重叠。目标屏成员或实际布局、背板变化在更新窗口和同栈 ready 前撤销旧准备代际。等值屏参通知复用旧 snapshot 和接管代。已准备 cohort 按屏 ID 直接复核窗口、surface 与导航身份，只在生成交接清单时排序。 可见轮询沿已核准的原屏序观察窗口，每个 WindowServer 回执只判定一次；收集完整有序证据后再按原规则延后、等待或确认。默认显示建议变化只向实际值不同的现有文档热送，保在途准备。新窗继承原屏幕快照，拆屏保逐屏媒体撤销。 [设置合同](../architecture/wallpaper-quality-execution-contract.md#quality-other-engines) <a id="web-display-fps-paused"></a> **暂停期间的随屏帧率。** Surface 已有的显示输入保存最后已采纳的随屏 FPS。暂停窗仍接纳实际布局与背板比例，既有 Surface 的随屏 FPS 保持。首开、页面重载、实时 hello、音量和显示变更共用原属性快照读取该值。恢复时按各窗口当前屏刷新率和最新显式模式一次计算实际建议，在同一恢复推送中先交有变化的值再调用作者恢复。只改变模式且数值相同继续去重。新窗口从其目标屏初始化。保原窗口和请求身份，不另立属性队列或逐帧探测。先在隔离签名宿主注入同几何的 60→48→60→48 屏参数，验证 3829782620 和独立 1748506393 的暂停回调和恢复时作者读到的值，同时以 3805602216 的作者 HUD 验证暂停画面。如真实页面无相应可见变化，按回调与恢复语义报告。检查暂停间音量、布局、新文档和显式档邻例，活动时变更仍即刻送达。物理显示器模式与注入结果各按实测边界记录。 [作者 FPS API](https://docs.wallpaperengine.io/en/web/performance/fps.html)
- 跨引擎退休由唯一产品事务下达，运行时通知仅投影提交事实；Video/Scene 的原生准备和资源链仍归执行端。审查所有方向的现有 ready/retire 时机，只有实际通过的方向可声明视觉连续；不以 `didFinish`、process alive 或 `.launched` 名称替代首帧证据。
- 接受新意图时立即撤销旧导入的自动播放票据与过期候选，不能依赖延后的可见交接通知。撤销准备同时恢复实际 active 的请求投影；坏 Video、准备失败及验证早退不留下虚假的 kind/path 或继续启动的候选进程。
- Scene 沿用现有 Host 唯一输出 owner，跨进程首帧事务补齐 prepared → commit → first-frame → finalize。最终确认前保留旧 Scene standby；新意图撤销时可以回滚已准备或尚未 finalize 的候选。commit 后另设 5s 实际呈现截止期，daemon 收到同请求 presented 即撤计时，仍等父 finalize 退休旧输出；无 presented 则回滚并报失败，父主线程阻塞不造成已呈现候选误超时。版本租约保留到对应准备/GPU 使用结束确认或进程真实退出，不在父端撤销身份时提前释放。此扩展只管启动交接，稳态渲染不等待父进程逐帧许可。
- Video 保留既有双 AVPlayer slot，以 prepared → commit → ready → finalize 约束显示与旧 slot 释放；取消只撤未确认请求，保留已提交 slot。多屏须全部目标准备、确认后才退休旧显示集；延迟淡入和清理绑定请求代际，不能清掉后续新 slot。
- 失败时事务撤销候选并恢复已提交端点活动权；Video helper 缺失时以同产品票据的新执行代际恢复。已提交 Video 的 ended 按播放 UUID 暂存，新意图准备期间不抢播；回滚到相同播放代际才消费一次，重新提交同路径或停止即撤销旧终态。自动切换 timer 只为已提交且当前意图仍为 Video、没有新候选的播放启用。
- WebContent 自身崩溃沿原页面恢复机制。每屏一次终止记录同时持有等待 reload、已发 reload 或冷却阶段；恢复完成与撤屏分别保留和移除冷却时间，普通网页导航和其他屏不替它推进。宿主进程退出通过当前 request 的有界重试恢复。新选择、停止和退出使旧重试失效。准备失败保留旧安全画面，父 App 退出先关闭共同进程登记的准入、推进产品意图与异步解析代际，再正常关闭 stdin 并有界回收所有精确进程，等待实际退出，不能在等待 Scene 回收期间重新创建 Web。

## 启动优化：有界空宿主与最小首帧探测

目标是在保留隔离、作者样式和旧输出回滚的前提下，缩短用户点击到 Web 提交的等待。参考 Mirage 的专用播放入口、候选交接与极小区域快照；其源码不证明本项目的耗时占比。当前每次创建宿主，WebKit/作品初始化和快照在关键路径；Scene 冷准备另有独立内容成本。

以下是 P5 实施前的现状及未采用复用时的回退路径：已有 adapter 内一个有界空宿主。P5a/P5b 达门后由专项替代对应一次性 UUID、资源释放和“不建 WebView”边界，仍不新增进程池 owner 或修改共享 Xcode target：

- Web 成功提交后延迟 2s 预备下一空宿主；启动延后 3s 时仅在本地有可播放 Web 记录且无候选时尝试一次。空宿主至多一个，30s 未采用即退出，超时不自行补充；不读取作品、不建 WebView/窗口、不运行作者脚本、不采集音频。内存压力、显式停止、跨引擎意图与 App 退出撤销预备及延迟任务。
- 空宿主 UUID 在创建时确定；App 装配把该 UUID 作为下一用户请求的 requestID 返回，随后请求保留原意图 epoch 和全部 guard。没有把旧作品请求改名、复用旧页面或重贴迟到事件。采用时转换为请求预备，重新给予原 15s 截止期；hello 前后均可采用。无空宿主或预备失败仍走现有冷启动。
- 原 `hasPendingRequest` 只计用户请求，不把无内容预热投影为加载态。进程清单仍包含空宿主；资源 store 使用只从真实 Session 汇总。准备、候选、空闲共用一个名额，活动输出另一个名额，retiring 保留至真实退出。
- [Scene daemon 合同](../scene/architecture/scene-runtime-daemon-contract.md)在原 App 装配接入 Scene 保留/强退役/真实退出中的只读事实；可选空预备在实际创建前据此让位，非 Web 意图撤已有空预备。真实 Web 请求仍沿原准备/冷启动，不能把此互斥扩成第二产品选择或全局进程配额 owner。
- 每屏首帧检查改用中心 1×1 区域，并要求 afterScreenUpdates；保留 surface/准备代际校验与全部目标完成门，不删首帧确认来换取计时。
- App 延后预热只为实际 Scene 意图保留 Scene daemon，不因当前 Web 或泛化的旧工坊身份额外启动 Scene。Scene 内容准备及渲染线程不在本片迁移；精简 executable 与线程迁移需各自成本证据和设计，不能与本片混做归因。

验收先在同一 Debug 身份、相同隔离作品与 HOME 条件记录正常产品入口到提交，区分有无提前存在的进程，包含首次冷启动；再执行采用、过期、停止、跨引擎、失败留旧及真实音乐连续性。只在有效样本显示收益时保留；无收益则撤回该优化而保留隔离和正确性修复。首帧探测完成仍不冒充物理 presented。常态不启用性能 runner 或持续探针。

<a id="web-scheme-small-resource-delivery"></a>
## 本地 scheme 小资源

WebKit 允许一次交付完整正文。当前小资源已经只读一块，但首轮 IO 打开并鉴别文件，主线程发头，再经 IO 读取、主线程发正文。保留原逐块交付可限制大型文件的待发表数据。对小完整 GET，把同一 FD 的首读并入准备比跨请求攒批简单，不需共享队列状态、延时或缓存。初始上限 64 KiB，用以限制单个待主线程交付的正文，同时容纳常见的小脚本和图标。元数据响应、有效 Range、大文件和转换规则沿原入口。 [WebKit 交付契约](https://developer.apple.com/documentation/webkit/wkurlschemetask)

用已授权 FD 的长度进行定长读取，完全读完或到 EOF 即关闭，部分读取从同一 FD 当前偏移继续。一次正文和流式块共用原取消、授权代次和完成判定。头部回调可以停止请求或更改资源授权，需先处理变化再发表正文。流式 EOF 仍是截断失败，保原媒体错误语义。验收用实际使用原生 scheme 的两个独立原作，核已发表资源的长度、首次读与回调时序、少掉的跨队列往返及真实出画。额外验接近上限的反例、撤权、无关授权变化、头部和正文取消、截断及文件增长。比较首画面时间和待交付数据压力。若实际覆盖过窄、出现可归因回归，或队列节省无可比收益则退出。 [签名运行和实际请求](current-state.md#web-scheme-small-resource-delivery-result)

<a id="web-local-exact-path-preflight"></a>
**本地资源冷解析。** 先用 3800269484 与独立 3773266546 记录正常 WKWebView 首批实际路径、解析耗时、交付与首画面。原冷精确路径重复规范化同一 URL 及获取类型。若可比成本足够，在原 resolver 复用同一次规范路径和本地类型。一次 stat 返回普通文件、目录或其它文件，精确未命中才查大小写／变音符与兼容别名。目录继续按原分支解析 index.html，路径拒绝在检查目标类型前结算。原缓存只存位置及授权代次。按实际打开的 FD 校验普通文件、路径、授权及大小，HEAD／304 沿原当前元数据边界。以目录、别名、绝对路径、授权变化和不能读取的非普通文件为相邻门。另用 1509243786 实际 loopback 核原状态、Range 与正文。保留条件为两部原生 scheme 原作显示可重复的整批资源耗时或首画面收益，响应状态、原始字节和真实窗口成立。单次计数下降不足时先核瓶颈。 [原生请求与窗口证据](current-state.md#web-local-exact-path-result)

<a id="web-response-transformation"></a>
## HTML 和 CSS 正文转换

`WebWallpaperResponseTransformer` 为本地 scheme 和 loopback 共用。HTML 在原始字节中查找最后一个 `<link` 前缀，忽略 ASCII 大小写。它的 UTF-8 字节偏移只限定解析器继续寻找标签起点的范围。解析器仍读取完整标签、注释和原始文本元素，不能按这个偏移截断 UTF-16 字符串。普通元素中，只有位于属性值开头的引号才开启引号内扫描；无引号值里的引号仍是作者字节，不吞后续真实标签。到文件末尾仍未闭合的带引号值内不改写类似标签的文本。这个偏移只限制候选的搜索，不截断实际标签；原始文本的结束标记若在边界之后，那里不再可能暴露待改写标签。 原始文本的结束标签只按 ASCII 字母折叠；如 `</ſcript>` 的 Unicode 近形仍是作者内容，文本里的字体标记不改写。非候选标签名不再单独分配或转小写，原来语义不参与判定的标签不做额外工作。 只有标签名前缀之后是 ASCII HTML 空白、斜杠或右尖括号时，才把它判为完整的 `link` 或原始文本标签；例如 `link_theme-preview` 和 `script_module-view` 仍是作者标签。字体链接的 `rel` 只按 HTML ASCII 空白分词，不把 NBSP 等字符拆成新关系；恢复样式表时保留同一组关系。 插入字体预加载标记时依据同一次标签解析保留 `<link>` 的属性边界：末个无引号值紧邻 `>` 的斜杠仍是值的一部分，不能当独立闭合斜杠挪出 URL 或其他作者属性。

<a id="web-css-import-byte-preflight"></a>
**样式表的转换预检。** `WebWallpaperCSSImportTransformer` 在原始字节中最多检查 32 个 `@`。遇到后接 `i`、`I` 或非 ASCII 字节的候选，或已达检查上限，就交给原解析器。能排除导入的正文直接返回，预检不会决定哪些规则可改写。

解析器只改写符合条件的顶层 Google Fonts `@import`。多处改写按原 UTF-16 范围一次拼接，中间的注释、跳过的规则和媒体限定符原样保留。[响应转换测试](../../script/tests/web/test_web_response_transformer.py)覆盖解码次数、密集注释、Unicode、分层导入和晚出现的规则。 恢复脚本只识别正文转换器写入的专用恒假媒体类型 `mwx-deferred-google-font-import`，不会把作者的 `not all`、被浏览器序列化为 `not all` 的无效媒体或普通复合条件当成可恢复导入。保持原 Google Fonts 主机范围、命名及匿名层和重试策略；该标记只用于兼容改写，不是授权凭据。

早期预检实验只在两部样式表中的一部测得明确收益，未进入 WKWebView 验收。原收据 `.artifacts/wallpaper-quality-web-css-byte-preflight-20261205/receipts.zip` 不证明当前有界预检与批量改写能加快首画面。

**运行中页面的资源地址与内联样式。** 与上述响应转换分开，注入脚本先处理原有的 `mwx-local://` 和绝对路径分支。其余地址与样式值中没有 `:///` 时，不为查找 `file:///` 把整串转成小写；短于该前缀的样式也跳过。候选仍按原规则识别大小写、解码和转义，逐条处理样式变更，不缓存路径或改变宿主授权。[行为测试](../../script/tests/web/test_web_audio_demand.py)覆盖属性、CSS 写入与重复观察通知。

## 验收与退出

协议 roundtrip/畸形与超大输入、同 ID 新 request、迟到事件、控制与频谱屏障、EOF、快速切换、失败保留、停止后媒体/音频撤销、资源保留至退出须有行为反例。Swift Debug 构建后用隔离真实 Web 样本验证属性、暂停、频谱、真实音乐歌曲信息与窗口/Space 操作，并检查三个引擎切换的实际画面和进程。

唯一生产入口切换后，原 host 类仅由 Web 子进程和明确测试 harness 构造；不保留用户可切换的双生产宿主。若独立宿主并未改善主窗口动画停顿，回退整个生产路由并保留诊断证据，不继续叠加无依据的 WebKit 私有设置。

运行门：`script/web/playback_process_isolation_benchmark.py --app <Debug可执行文件> --runtime-home <新目录> --output-dir <新目录> --scene-root <样本副本> --video-a <含音轨的视频> --video-b <文件名不同的视频>`。主线程阻塞 1.25s，检查真实音乐、Web RAF 和 run loop、失败保留、进程恢复、六方向交接、Web 同类型替换和退出。冷 Scene 准备上限 60s，整门默认 240s，含 31s 采用存活及 30s 空宿主退出。内存压力造成预备进程未创建记 notCovered，整门为 INCOMPLETE；已创建的进程检查 PID 退出。物理 Space/窗口操作用 `--mwx-debug-web-continuity-log <jsonl>` 单独记录，`--mwx-debug-web-disable-policy-pauses` 仅排除默认暂停策略。日志含暂停和页面频谱到达/变化计数，RAF 不代表作者画面逐帧。URL 构造前拒绝空目录，空属性不轮询，合法目录与文件缺失后恢复沿原语义。反例归 `test_web_directory_sync`。

<a id="web-media-source-playback-rate"></a>
### 媒体换源后的倍速

HTML 的媒体加载会把实际倍速置回 `defaultPlaybackRate`。原桥接在首次发现元素及应用设置时写 `playbackRate`，同一元素换源不重新登记。用 Cyrene 3644069061 的作者开场视频和 Ägir 3838323805 的角色语音换源配对 `currentTime` 与单调钟，核同一元素、文档与实窗。

沿现有 HTML 媒体记录观察原生 `loadstart`。元素回到自身默认速率时，使用其所属文档最新的非 1 倍宿主请求。保作者的 `defaultPlaybackRate`，且在事件到达前作者已选择不同的实时速率时尊重该选择。中性档的资源加载按 DOM 原行为，开关倍速或改值仍由原状态投递。保持同一监听寿命、暂停与跨 frame 路由，无额外 DOM 扫描。验收覆盖两作的原作者换源、暂停中的换源、直接源与子 source、作者默认及显式速率、节点移入子 frame。 [HTML 媒体加载过程](https://html.spec.whatwg.org/multipage/media.html#loading-the-media-resource) · [实际结果](current-state.md#web-media-source-playback-rate-result)

<a id="web-detached-media-playback-rate"></a> **运行中改速与离 DOM 音频。** 设置变更和首次附着沿原媒体分发；热更额外复用音量已经使用的活跃弱引用，覆盖播放中且未显式登记的原生媒体。原媒体记录仅记最后一次宿主写入的倍速。原生开始播放、恢复或加载时，按元素所属文档读取当前设置。已有宿主写入记录的元素，仅在当前值仍等于记录值时接续新档。未有宿主写入的元素在同一片源复播时从原生 1× 默认接手，换源后的原生加载仍按作者默认与当前档的既有约定。作者另选且与最近一次宿主写值不同的实时倍速，以及作者默认值均保留。同数值写入以当前值处理。应用恢复与完整状态投递仅对仍处于宿主写值或尚为原生 1× 默认的未登记活跃媒体接续档位。用户显式改速则同等投递给已登记和刚被弱引用跟踪的活跃媒体。暂停中的离 DOM 元素保持暂停。复用原 play、playing、loadstart 与回收边界。无逐帧轮询，也无需把作者的离 DOM 媒体放入长期强引用。用 3833998334 原作者 BGM 及 3827024948 原开场声音验证同一元素、同一片源的连续改速和作者暂停后恢复，另验作者独立倍速的邻例。 [HTML 媒体播放](https://html.spec.whatwg.org/multipage/media.html#playing-the-media-resource)

<a id="web-live-property-projection"></a>
### 运行中只交付变化的作者属性

官版在壁纸首次加载时交付所有属性，运行中交付本次改变的属性。主 App 与 Web daemon 的请求继续保有完整快照，原恢复、候选、资源授予和重新导航均从它准备。现役文档队列接收完整快照并合并预览。到作者回调前，从同一文档和回调上次消费的内容选出发生变化的键。这一比较沿既有去重改用每键的稳定内容，覆盖原值和随该属性交付的元数据。不同文档、新监听对象或新回调首次收到完整快照。反复读取即返回新函数的监听代理继续全量交付，因为原平台无法确认其背后的监听器是否已更换。作者修改其收到的对象不会改变后续比较基准。 [官方 Web 作者属性](https://docs.wallpaperengine.io/en/web/customization/properties.html#reading-property-values)

签名仍按键名的 UTF-16 顺序读值。常见的 `type/value` 和 `label/value` 二键对象只比较一次，多键对象沿用原生排序。没有待处理预览且监听对象与回调都未更换时，直接逐项比较本次签名与已应用签名，发现差异即结束比较。待处理的 A→B→A 仍先覆盖预览，不因 A 已应用就提前返回。

文档启动时将一次性的作者属性种子交给同文档当前快照，立即移除原种子引用。后续热编辑不再由启动字段保留已替换的旧对象树；晚注册仍重放当前值，新文档仍从有效请求播种。

先覆盖排队中的 A→B→A 和相邻不同键、首次与晚注册、作者异常回退、同源 frame、档位及文件属性。原重试及终止错误各在现有确认边界结算，兼容重试也只用本轮选出的属性。 如果作者代码同步触发另一份属性并已完成交付，外层旧调用不能覆盖其差分基线、补发旧属性确认或使用新队列的重试次数；若新值只是排队，已成功的本轮仍按原顺序确认。资源授权和 `wallpaper-properties-applied` 诊断事件维持完整快照语义。退出旧整包签名去重，沿现有队列保存一份待用快照和一份已用比较数据，不把作者代码当过滤表。

用 1748506393 原作改变泛光强度并核作者 WebGL framebuffer 创建、输出和实际设置值。用独立 3844845586 改语音音量并核作者 Pixi resize、Canvas 实际像素尺寸和终图。3840117300 的代理监听作全量邻例。反向用实际渲染规模改档验证各自仍重建需要的资源。以同一文档和实窗的资源调用作为留存门，普通编辑减少无关重建、真实分辨率编辑仍实际生效。 [运行证据](current-state.md#web-live-property-projection-result)
