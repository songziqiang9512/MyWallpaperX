# Steam 创意工坊获取合同

<!-- document-role: stable-contract -->

> 状态：现役长期合同。2026-10-16 从已完成的 SteamKit 迁移计划接管获取职责；本次按源码核对所有权与数据边界，没有重新执行账号、下载或发行验收。

本文适用于浏览、认证、订阅、下载及本地入库。 当前源码落点查[仓库地图](repository-map.md)。技术准入归[技术栈边界](technology-stack-boundaries.md)，SDK、内嵌、许可与签名归[发布流程](../release/release-signing.md#steamservice-build-and-signing-boundary)；迁移过程与既有验证上限归[完成记录](../history/cross-topic/steamkit-migration-completed-2026-10-16.md)。

## 1. 唯一职责与用户意图

产品获取链为 `AppKit → SteamWorkshopService → SteamServiceClient → SteamService/SteamKit → staged receipt → Swift 入库事务 → ready metadata`。Swift 持有用户意图、账号投影、分页、任务、库记录与播放选择；C# helper 执行 Steam 认证、结构化查询、订阅请求及 CDN 传输，不接管 UI、库 ready 或 Video/Web/Scene 播放。预览图片可以沿现有 Swift 网络与缓存服务加载，但只消费结构化结果中的 URL，不成为列表/账号第二权威。

| 职责 | 现役 owner |
|---|---|
| helper 进程、协议准入、request/terminal 与换代 | [SteamServiceClient](../../MyWallpaperX/Modules/SteamWorkshop/Core/SteamServiceClient.swift)、[Protocol](../../MyWallpaperX/Modules/SteamWorkshop/Core/SteamServiceProtocol.swift) |
| 主账号、认证尝试与令牌恢复 | [SteamAuthRoute](../../MyWallpaperX/Modules/SteamWorkshop/Core/Account/SteamAuthRoute.swift)、[SteamAccountSession](../../MyWallpaperX/Modules/SteamWorkshop/Core/Account/SteamAccountSession.swift)、[TokenStore](../../MyWallpaperX/Modules/SteamWorkshop/Core/Account/SteamWorkshopTokenStore.swift) |
| 结构化列表与分页 | [SteamKitBrowseStore](../../MyWallpaperX/Modules/SteamWorkshop/Core/Browse/SteamWorkshopService+SteamKitBrowse.swift)、[QueryClient](../../MyWallpaperX/Modules/SteamWorkshop/Core/Browse/SteamWorkshopQueryClient.swift) |
| 同账号订阅状态及写后对账 | [SubscriptionStore](../../MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopSubscriptionStore.swift) |
| 任务意图、FIFO、attempt、历史与执行 | [JobStore](../../MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopJobStore.swift)、[Downloads](../../MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopService+Downloads.swift) |
| staging 校验、发布、消费租约与回收 | [LibraryTransaction](../../MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopLibraryTransaction.swift)、[Publication](../../MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopLibraryPublication.swift)、[DownloadLibrarySync](../../MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopService+DownloadLibrarySync.swift)、[VersionLeaseRegistry](../../MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopLibraryVersionLease.swift) |

订阅、下载、设为壁纸是独立动作。取消订阅不删本地，删除本地不取消订阅，下载成功只更新同一 ready 数据源与相关视图，不跳页、不隐式订阅或播放。未知订阅状态先查询；写入结果不确定时先对账，不自动重复写入。 任务面板“全部清除”只放弃当前账号的failed jobs并清terminal history；queued/running/staged/committing均不取消，清历史本身不改活动任务或队列。设置里的「清除缓存」另只清浏览与派生资源；保留当前账号、确有执行且尝试号相符的下载进度，包括已提交待替换为入库条目的保存状态。它们继续沿原进度序号、原任务结束回执结算；仅退役或遗留进度随清理移除。

## 2. 认证、身份与 IPC

认证面板只由用户主动登录或受保护操作打开，密码、QR、Guard 共用同一 attempt 与账号 owner。启动、进入个人列表、网络失败、token 失效或 helper 重启不自动弹认证 UI。未登录下载在创建 JobStore/瞬态任务之前同步拒绝并打开唯一登录入口；登录成功不重放被拒绝的旧点击。已经持久化的任务按原账号、恢复偏好与对账结果处理，不能转交新账号。

每次认证绑定 `authAttemptId/accountEpoch`，请求还绑定进程/连接 generation；取消、关闭面板、切方式与换号及时撤原尝试。迟到事件不得采纳 token、恢复旧在线状态或影响后继账号。helper ready、网络连接、已保存 token 与账号 online 分域，pong 不证明登录。显式重连与有界自动重启复用同一进程 owner；只读重试、订阅对账与下载恢复各走其原意图，不把崩溃恢复变成写操作重放。

仅在记住偏好与恢复授权允许时有界恢复 token，不弹 UI。Keychain 单账号槽原子保存 refresh token 与账号信息；UserDefaults 只存显示信息、偏好及恢复授权。退出/换号先撤旧恢复授权再处理凭据，清理失败可见；网络失败不凭异常文字删令牌。密码、验证码、token 不进日志、argv、环境变量、浏览快照或任务历史。

双端使用有界 UTF-8 NDJSON，stdout 仅协议，stderr 为脱敏诊断；SteamID、Workshop ID、manifest ID 使用十进制字符串。协议当前限制单帧 1 MiB、256 个业务 pending 及 8 个保留控制准入；接收登记、超时、取消与唯一 terminal 共同防止重复完成和无限等待。progress 可合并，terminal 不得因节流丢失。

工坊列表回包在主线程解码，整型计数、文本和对象优先匹配，整数先于浮点数读取。标签、依赖 ID 等全字符串数组可一次解码，保留顺序、重复项和原文。混合数组仍逐项保留类型，查询层照常拒绝不合规的标签、依赖或数值，不做类型转换或丢弃坏项。

ready 必须校验版本与命令所需 capability。下载要求 `download-staging-ack-v2`、`download-cdn-auth-retry-v1`；趋势时间窗要求 `query-trend-days-v1`，缺失时在发命令前明确拒绝，不能以协议大版本相同静默降级。helper 标准位置为 `Contents/Resources/SteamService/SteamService`；开发覆盖仍须显式、可追踪，空值、缺失或不可执行项不回退旧获取器。

空闲回收仍复用原关闭序列和进程退出期限。仅已允许匿名重启的浏览、详情、作者请求，在回收尚未结束时等待同一旧进程实际退出；同一批继续使用原握手及请求容量，等待可独立取消，账号换代不得把旧请求送入新进程。截止时旧进程仍存活则等待请求按原不可用处理，不主动起第二进程。已退出请求路由的空闲进程不再发布 stdout 结果或事件，原管道仍排空。账号、订阅、下载和注销仍沿各自意图，显式停止不会转为自动恢复。等待在实际发送之前，最多增加原 5 秒退役期限，原发包后的 30 秒请求定时不变。

## 3. 浏览、缓存与 UI 投影

公开读取沿唯一匿名/账号结构化查询，个人列表绑定当前账号。QueryKey 纳入来源、账号、搜索、排序、趋势区间与分面筛选，generation 拒绝旧回包；成功采纳当前页后才推进页码，失败保留已加载页与重试入口。首载与刷新共用一个列表请求和结算入口：作者上下文优先，严格作品 ID 仍走公开详情查询，其余私人列表才要求登录。普通续页与重试共用续页结算；两种入口复用取页及卡片投影。私人续页因退订回卷到第一页时，仍保留已加载的其他条目；只有首载或刷新才申请替换。当前列表页大小为 30；按实际原始响应判 hasMore，partial 失败保留可诊断的条目身份，不能把一页本地过滤冒充全量结果。

采纳分页时，store 只为首批记录刷新比对用的 ID 序列；合并以同一份原始列表和首位置索引接收后续页；首载替换清空、退订移位后更新、返回恢复共用该快照，失败和过期回包不触碰索引。仍按原位置更新同 ID 条目，重复回包以后到的内容为准。解码时可选数值、文本和标志只提取一次；缺字段或显式 null 按缺失处理，类型错误或负数仍拒绝整页。每条查询结果按需解析作品、作者主页、作者工坊、预览和头像链接，后续翻页只复用同一条原始结果的解析值，不按 ID 跨回包复用。列表仍逐次计算相对时间；详情缺预览时沿用原预览，缺头像时仅在作者 ID 缺失或与原作者一致时沿用原头像。订阅和收藏每次对已加载集合投影时，只展开一次主题、分辨率选项，按行号筛选并稳定排序。同值保持原序，只有行号与输入完全一致才直接沿用条目数组。订阅页先同步账号，订阅状态只排除已确认未订阅的条目；收藏页不套用该状态。分级仍按既有标签优先级判定，不复用公开页的服务端匹配结果。

个人页在同步所需账号状态后，若没有成员记录、内容类型限制、分面筛选或搜索词，直接按全体行号排序。比较内容类型、主题、分级和分辨率时，只有两侧均为不超过 16 字节的可打印 ASCII 标签，才按字节长度排除不等项、等长时按非本地化小写比较；其余仍用 `caseInsensitiveCompare`。不裁剪或改写源标签。主题和分辨率在本次投影内复用所选标签的长度集合与小写值，不跨筛选复用。未选择时不限，只选不支持的分辨率时不匹配任何条目。

列表和详情仅从官方元数据判断内容分级，明确的成人标记优先；标签两端都是非空格的可打印 ASCII 时省去裁剪，其他情况仍用 Foundation 去除首尾空白与换行，再转小写按完整标签判断。分辨率继续取首个命中标签的原文；长度检查后只提前排除不含数字的纯 ASCII 标签，含非 ASCII 字符的候选仍按原正则匹配，包括 Unicode 十进制数字和乘号。

<a id="keyword-search-order"></a>
公开关键词默认由 `PublishedFile.QueryFiles` 按相关度排序。正常菜单和工具栏溢出菜单读取同一份有效搜索草稿，改排序时将新关键词与排序一次提交。搜索期间的排序和趋势时间窗随现有浏览快照保存，清空查询恢复进入搜索前的来源及时间窗。有效作品 ID 或链接进入同一单项详情查询，ID 归一为正的 UInt64；个人和作者页仍沿其原范围。匿名产品 helper 实测 `cyberpunk` 三页共 90 个不同作品、`风景` 返回相关度结果；`风景` 的最近更新和累计订阅量首批各 30 个，已返回字段均按选项降序。 [Valve 查询枚举](https://partner.steamgames.com/doc/webapi/IPublishedFileService#EPublishedFileQueryType)

趋势 `days` 是远端 1…365 日排名区间，不是本地发布时间 cutoff。服务端可执行的筛选交给服务端；个人列表筛选和作者页搜索标明仅针对已加载集合。来源往返使用原 store 快照，不由视图重建第二分页缓存。

恢复已有搜索的作者页或修改搜索时，仍在本次已载行按原字段顺序和本地语言匹配。只在这一次筛选内复用 UTF-8 字节完全相同的作者及短标签结果；重复不足时停用标签表，摘要和逐字相同的详情只匹配一次。不改变 Unicode 比较、作品 ID/链接解析、结果顺序、发布或续页。

页面往返由 Service 至多保留公开、个人两个内存快照，包含原查询条件、原 store 分页、条目与滚动位置；store 仍是唯一取页和 generation owner。进入页面时才检查成功首刷的单调时间：个人列表 120 秒、公开列表 300 秒；新鲜快照直接恢复，过期沿原请求刷新，手动刷新绕过期限，不添加后台轮询或磁盘缓存。失败保留已显示内容，不延长成功期限；退出或换号丢弃个人快照及当前个人原始分页；订阅写入只使个人数据过期，保留搜索、筛选和排序，作者返回也执行同一新鲜度检查。自动续页暂停与失败冷却随快照恢复，清缓存移除全部快照。同页筛选/排序先消费搜索草稿再一次提交；真正换作者、来源或账号撤销旧草稿。隐藏或最小化暂停防抖派发，恢复消费原草稿；helper可见需求同步撤销，未登录且无任务/在途工作时沿原idle回收。刷新首批身份和总数均未变化、且无部分失败时可保留已加载尾页与游标；这不等于重新验证了远端每一尾页。

恢复快照仍先校验个人账号与查询键，再恢复分页并同步订阅账号。仅「我的订阅」按原始条目、部分失败与展示卡片三处的 ID 检查已确认退订，合并去重后每个 ID 只触发一次原有的代际推进和游标回退（最低为第一页）；即使 ID 只出现在失败或展示记录也不能漏掉。 恢复时多个失效 ID 合并截短同一已加载尾部，仅重记存活后缀的行号；小列表或少量删除继续原单项路径，旧代际与续页回卷量不变。没有退订项时直接回填原卡片数组；展示过滤只在确有隐藏项时按原顺序重建卡片，不缓存跨调用的订阅状态，也不省略原有赋值通知。未知或等待确认不等于退订，作者页、收藏与公开浏览不按订阅关系隐藏。

网格尺寸和快照提交由同一视图串行协调：以实际 clip viewport 计算卡片及页脚宽度，挂窗且尺寸有效后才提交；原生快照进行中不修改几何，结束后应用最新尺寸与待处理列表。Steam 在 ID 顺序相同时沿用行号索引，换入最新数据并刷新可见卡片，原位移除保留递补效果。已提交网格与当前浏览行若仍是同一数组存储，恢复滚动直接确认行身份，不另建全量 ID 数组；否则仍逐项核对 ID 和顺序。原挂窗、布局、页脚及在途快照条件不变。重复交付同一行存储沿用原 ID 顺序和索引；不同存储仍读取最新 ID 原文。Pixabay 在生成 ID 顺序时同时记录行号和元数据变化，先核对选择，顺序不变时只刷新受影响的可见卡片。Video、Steam 已下载和 Pixabay Flow 网格也以真实可视区域为尺寸依据，缩窄时先安装可容纳的尺寸；工具栏按同一网格可用宽度和最小卡宽限制计算列数，命令从当前有效列数增减，图片方格保留独立缩放。验收覆盖往返新鲜度、分页/筛选/滚动恢复、手动刷新、账号与订阅失效、迟到回包，以及原生网格重新挂载、缩放、重排和页脚变化；离线测试不冒充真实 Steam 账号结果。

Steam 网格用前后快照已有的唯一 ID 索引判断是否启用原生动画。只计新增和移除，合计超过可见项数加 20 时不启用；纯重排不计增删。旧列表为空、顺序不变、分页追加、卡片过渡中或开启“减弱动态效果”时仍不启用。

Steam 预取把可见项与近邻合成一次视口需求，按来源 ID 的 UTF-8 字节查找下载记录，每个请求只取首个匹配项。可见项由卡片发起缺失的预览请求，预取只为近邻补开请求。[原生网格容器测试](../../script/tests/steam/test_steam_grid_updates.py)先等主队列交付已排入的输入，再等列表、快照和布局完成，避免把更新前的空闲误判为完成。

下载任务详情、作者补全及下载工具栏共用占位构造，不推断作者或详情已加载。任务详情给出标题和 Wallpaper 分类，待补作者保留未知分类；工具栏另带本地说明、标签、类型、静态预览与大小。已有条目时，本地展示只叠加本地预览和非空大小，不修改原条目。

在线和已下载详情共用同一刷新任务及结果交接，仍按 Workshop ID 查询，列表类型筛选不参与。摘要按需补齐，完整详情的分辨率、预览、作者名可缺，预览读取独立。切换作品、面板或导航时结束旧请求和刷新，只有同消费者、同作品复用，取消后回包不发布。成功即时更新下载 metadata 和内存，保 storage identity、首次下载时间及缓存获取时间。托管下载以 72 小时判断新鲜度，立即显示完整旧详情，静默刷新成功后原位替换，失败保缓存。首次补全和手动重试反馈错误，无轮询。<br><a id="downloaded-detail-cache-reuse"></a>已下载详情按 ID 一次读本地记录，与详情磁盘缓存比较。较新且内容相同的缓存直接呈现，旧式记录保原时间，无重写及整库重读。变化时按缓存时间持久化，并投影依赖、标题和标签。托管按时间静默刷新，旧式按完整性。<br>作者工坊显示可访问的全部类型。非空搜索只筛已载作品并停续页，空搜索按末尾自动续页。同作者重复进入保分页、搜索、滚动。作者页归工坊侧栏，作者间跳转保首次来处。返回公开或订阅恢复条件、已加载页，返回已下载恢复列表和滚动且不刷新浏览页。切侧栏再回来保原作者或个人页，显式返回退出；重进浏览页恢复被中断的首载与续页。

私人缓存及订阅按账号隔离。预览 URL 或条目身份变化即撤旧发布资格。卡片、详情、面板沿 JobStore 以 item/job/attempt 投影；退场解绑，任务继续，无视图轮询。浏览卡片订阅当前账号队列，入队常显操作条，沙漏沿原取消。重试清旧快照，历史归 JobStore。登录或恢复原账号推进任务，安装版本取库记录，出队回原进度。区分已验／网络字节，未知总量无百分比，staged/committing 非 ready。 [进度派发](../../MyWallpaperX/Modules/SteamWorkshop/Core/Downloads/SteamWorkshopDownloadProgress.swift)仅当有观察者的弱所有者已释放时才清理订阅表，正常进度只创建当前作品的回调快照；回调中解绑、换绑或重入，不改正在派发的名单。

目录按当前账号和作品引用选取传输状态，优先取队列中首个活动任务，否则取最近一次失败，同时间取先到者。 即时入队、阶段更新与从任务历史重建失败或重试卡片复用同一下载意图模型；新卡不虚构本地媒体或发布代次。原未就绪卡更新保留已知标题、详情、路径及容量，不覆盖同 ID 的 ready。未发布时显示获取状态，已有本地发布时显示更新状态。仅活动进度变化时复用同一资源的本地可用性，终态新增、变化或撤销时重新检查对应作品。跨来源任务面板另按[下载尝试](../development/main-window-playlists-redesign.md#53-下载页详情与账号)分组。

[工坊目录投影](../../MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopService%2BLibraryContent.swift)在首屏和后台复查前，都按这次传入的账号筛选临时任务。账号非空且 UTF-8 字节完全相同才显示对应任务；无账号标记的本地行共享。遇到首个不可见项才复制可见行，保持原序和重复项。强制复查、缺少上次卡片或记录时，不生成逐行的空复用结果，后台仍按可见行逐项检查取消和本地资源。可复用时，仍按同一引用取首张旧卡和首条旧记录核对资源。后台汇总同批重复引用时，最后一条的本地事实生效；首屏仍逐行投影。见[目录回归用例](../../script/tests/fixtures/library/WallpaperLibraryCatalogHarness.swift)。

<a id="source-video-facts"></a>
已就绪的 Video 详情从实际播放的 `record.videoURL` 读取首个视频轨道，显示方向修正后分辨率、编码和标称帧率。标称值描述文件轨道，VFR 的逐帧间隔和当前播放器呈现速率另有口径。工坊页面的作者分辨率继续显示在原字段。片源规格只在详情需求下读取，片源身份复用预览为同一本地候选取得的设备、文件节点、大小和修改时间。条目或文件变化就结束旧读取，读不到的片源字段不显示。持续共用[本地 Video 详情的 AVFoundation 入口](../../MyWallpaperX/Modules/VideoLibrary/Core/WallpaperLibrarySupport.swift)。

## 4. 持久任务、staging 与取消

JobStore 只读写当前 `jobs-v5.json`；文件缺席时创建当前格式，不查找或导入前代文件。当前文件损坏、超前 schema、symlink/特殊项等不安全输入使该 store 实例停止写入并保留原件，不能隔离后当空库继续。缺完整 birth identity 的旧 partial 不获得恢复/清理权，已持久化的 prepared commit 仍沿原对账处理。历史按账号隔离，现有限额为 100 条且最长 30 天；清历史不删已下载内容或活动任务。任务面板失败行仅保留一个清除入口：当前账号先结算原失败意图、再清该任务历史，写入失败保留记录；其他账号仅清本地历史。Steam 清除没有匹配项是空操作，真正写入失败沿原下载错误事件交给可见主窗口，不成为另一个常驻提示；非 Steam 历史仍由原面板提示。已提交的取消不会因随后清历史失败回退，保留记录供重试。

任务历史以 job 和 attempt 识别。读盘先去重，保留时间较新的记录，同一时刻保留首条；本次提交的终态再按输入顺序覆盖相同尝试，时钟回拨也不恢复旧结果。不同尝试按终态时间降序、同一时刻按历史 ID 升序保留。没有新终态时只裁剪已排序历史的过期尾部。同次终态提交只合并排序一次，持久化和界面发布分别按各自时间裁剪，原子写入失败不发布候选变更。出队仍取符合账号且未暂停的最小序号，同序取首条；批量取消按任务原序返回。 工坊卡片、任务查询与执行器共用 JobStore 的首个活动任务查询；任务数组较长时只检查尚未查询过的前缀，命中即可停止，只保留活动行号，不重复遍历终态记录。仍先取原顺序第一条活动任务，再由既有调用处判断账号。落盘失败不发布候选，替换原任务数组才失效行号；不改持久化字段与出队规则。

同一会话内，暂停请求只针对当前任务的这次传输。明确取消可覆盖待处理的暂停；开始取消或清理暂存目录后，不再接受迟到的暂停。helper 已明确拒绝断点（完整性、内容不支持或协议不匹配）时，暂停不得将该失败改写为排队；仍按原租约清理，清理成功后显式重试不用旧断点。原任务成功写回 queued 后才标记暂停，队列接回首次显式请求的条目和资料库恢复回执；恢复时原样交给执行器，不重新捕获隐藏版本。仅发布成功且原隐藏版本与重置代次仍匹配时恢复显示；重启不重建回执。传输因暂停而停止、任务却未能写回时，保留原请求和暂存断点并提示未保存，不占下载槽、不自动续传。仅原账号对同次任务再次点击暂停才重试写回，成功后仍须显式恢复；明确取消或退出沿用原清理规则。取消已暂停的排队任务若写入失败，保留暂停与原请求并提示重试，队列推进不得自行续传。在途传输已停但取消终态写入失败时，保留未结算的任务并提示重试取消，不将物理停止视为持久取消成功；恢复可写后重试不自动重启下载。原 staging 和发布目录清理边界不变。

Swift JobStore 决定排队、去重、attempt 与取消，helper 仅执行活动网络作业。当前双方最多 2 个活动下载，helper 每作业最多 4 个 worker、全作业共享 4 个物理 chunk 槽；槽位包含网络、解密和写入，等原作业物理 terminal 后才释放。活动取消先停止新工作并排空，worker 永久失败只取消同作业 sibling，以原错误收口；helper EOF/崩溃不产生成功。账号换代撤旧授权，但不能丢弃等待旧物理排空的 waiter。

App 分配私有 staging 根，helper 只在其受控直接子目录创建/恢复租约。顺序为 `allocated → App 校验并原子持久化 → exact acknowledge → 创建/写内容`；path、manifest、device、inode、birth seconds/nanoseconds 及账号/job identity 必须一致。错误、迟到、重复 ack 或 30 秒超时不解除写门。显式 retry 重新核对持久 lease；失配先持久清空 recovery 再 fresh start，不对同名 replacement 操作。

manifest 在写盘前校验路径、范围、连续覆盖与 checksum。路径冲突、逃逸和非普通内容类型沿原保护，单 chunk 仍有直接对应网络和解压缓冲的上界。整件作品按实际 manifest 计算可表示的 byte 和 chunk 总数，不设作品总字节、文件数或聚合路径长度的固定上限。helper 按当前卷余量和其他在写任务的真实剩余预约接纳；App 串行复制。后到的任务按 job 和 attempt 等待复制权，不轮询，取消等待不影响当前复制。持有者成功、失败或取消时都在退出执行器时释放并唤醒。取得复制权后复核取消、账号、代次与当前任务，再用已核实收据字节与目标卷余量预检，不为未完成的其他下载预扣一个虚构的作品大小。两阶段可并行，其他写入在预检后耗尽余量时按实际 I/O 失败收口，保留 staging 和旧版本供重试。写入与清理沿目录描述符、nofollow、完整创建身份复核；只清原 lease，不枚举删除未知兄弟目录。pathname unlink 不升级为对同用户任意时序替换的绝对原子保证。

CDN 候选与 token 只属于当前账号 lease 的单个作业。manifest/chunk 使用原有有界循环、节点切换和同节点 403 鉴权回放，鉴权重试不冒充内容节点切换，刷新不重置暂态预算；永久拒绝、完整性失败不盲重试。typed 错误保阶段/HTTP 类别与有限尝试上下文，不泄露 token、完整 URL 或原始异常。具体实现与预算见 [WorkshopDownloader](../../SteamService/WorkshopDownloader.cs)、[WorkshopCdnTransfer](../../SteamService/WorkshopCdnTransfer.cs)、[WorkshopStagingLease](../../SteamService/WorkshopStagingLease.cs)。

## 5. receipt、v3 发布与消费生命周期

helper 仅产出 staged 内容与 typed receipt。receipt v2 核对 job/account/epoch/Workshop/manifest、完成状态、相等的 verified/total bytes 和独占 lease。App 只对盘点结果按 NFC UTF-8 路径排序一次，复制时跳过目录的摘要，按顺序将小端路径字节数（32 位）、规范路径字节、小端文件长度（64 位）和文件 SHA-256 原始 32 字节计入总摘要。仅最终摘要转小写十六进制与收据比对。一次复制共用有界读缓冲，只将实际读出的同一段字节提交摘要和写入，不改变文件同步、取消及前后的描述符身份检查。元数据、依赖、预览或内容能否播放不决定下载是否成功。

v3 继续经原 journal 和 generation 原子发布 `.mywallpaperx-steam-metadata/<WorkshopID>.json`，内容放在 `Video|Web|Scene|Other/<WorkshopID>`。已知目录分类取有界读取的作者元数据，缺失、超预算、不可解析或未知类型归 Other。准备阶段只保存安全可定位的已有入口提示。发布后按 commit 与目录标记识别已保存的作品，解析、入口和依赖由消费者处理。已保存而不可播放的版本仍列入下载，可重开、显示文件夹、更新和移除。失败沿原 journal 回滚，旧代在关联或播放持有时沿原租约保护。首次入库时间和后台目录统计沿原链。

<a id="storage-class-and-playback"></a>
播放按实际作品类型选择引擎，原存储类包括 Other。Scene 编目与运行时共用入口正规化、缺省 `scene.json` 和按声明派生包名。当前工程类型不可识别时，发布记录中的 Scene 类型阻止附带媒体取得播放资格。有 `project.json` 但编目未能读取工程时，可根据发布入口提示或默认入口识别 Scene，运行时仍读取当前入口。独立 Scene 须有对应的 loose 入口或包才提供播放动作。缺入口的已发布作品保留原存储与下载操作，目录中可供 Web 壳使用的 HTML 继续作为依赖入口。已发布 Scene 的列表与点击复用编目结果，沿当前路径、marker 和 generation 获取租约，由运行时读取实际工程及 loose 或 pkg。首扫期间仅缓存旧快照延迟播放，新发布的单条可立即请求运行时。真实读取失败保留前任。分类预算只用于轻量编目与选目录，跨目录更新和旧代回收依原事务。

<a id="workshop-presets"></a>
**依赖预设**　目录按同一条 dependency 边解析实际入口。保留直接可用的作者入口。缺少入口且含 preset 字典的作品以直接宿主选择 Scene 或 Web，目录位置不决定类型。宿主缺失时保留已下载项，详情和播放给出同一依赖 ID 及下载动作，用户选择下载后沿原队列刷新。宿主未就绪、循环或多层 Scene 预设不发布虚构的播放入口。

选择、用户覆盖和脚本存储归预设 ID，基础工程、资源与属性定义归宿主。Scene 检查和播放共用准入，当前两份托管版本一起持有至最后一次读取结束。两端顺序均为宿主默认值、预设、用户编辑，重置回预设。只为宿主声明的纹理键传递预设目录内的具体文件，缺失或越界保留原图。Web 保留已有页面授权。验收覆盖切换、缺失后补下、独立入口、编辑重置和目录外路径，不复制或改写基础工程。

有实际视频的作者声明 Video 优先于 Web 预设的属性及依赖推断，播放只消费该视频及具体版本树。Web 共享资料库已选的 HTML，自带有效入口即使声明了缺席宿主也可播放。无入口的 Web 壳从卡片和键盘进入原详情依赖动作，本体更新入口保留。实际消费的宿主维持原资源解析和租约。签名 Debug 实呈带缺失声明的 1103493745／3820547169 隔离变体及原壳 2675660496＋原宿主；缺宿主反例显示下载依赖。证据归 `.artifacts/workshop-direct-entries-20261204/manifest.json`。

工坊目录在本次发现内复用入口排序键，不跨调用保存路径或文件属性。视频按相对路径的本地自然顺序尝试完整路径、再同名匹配；未命中时仍按文件大小、较浅层级和路径取舍。HTML 优先检查指定入口。回退枚举时，文件名扩展不是 HTML 且当次 `lstat` 确认该目录项不是符号链接，即可跳过该项；别名、无法确认的目录项和 HTML 名继续使用原规范化、目录边界、目标扩展、存在性与普通文件判断，最后仍按入口优先级、层级和本地自然顺序取首项。没有跨扫描缓存或额外准入权；发现期间被替换的文件在下次扫描重新观察。入口与反例见[目录选择测试](../../script/tests/steam/test_steam_html_entry_resolution.py)。

验收覆盖无元数据、超预算、未知、缺依赖或入口，以及摘要错误、路径逃逸、旧代和标记不符。签名 Debug 从「我的下载」实呈默认 loose（1439846152 的隔离副本）、自命名包（3141421197 的隔离副本）、独立原包 3653620838，以及工程超过 1 MiB 的 Other loose。损坏入口报告失败，前任窗口持续。编目门独立核对同名包目录和含 `scene.json` 的 Web 反例。证据归 `.artifacts/scene-published-entry-20261204/manifest.json`。普通播放免读下载摘要。

任务沿 `running → staged → committing → completed` 持久化推进，receipt/commit 先落盘再推进。失败、取消、空间不足或重复 terminal 不破坏旧 ready；成功后的 staging 清理失败不回滚已发布 ready，未释放清理责任保留并有界重试。每次整库扫描（含合并后的补扫）仅在确认发布日志目录项不存在时，省去恢复用的播放路径遍历，仍清理失效的弱租约；不确定时仍收集保护集、重新打开日志并按原规则恢复。任务对账仅在有 `committing` 任务时才于首次状态变更前核对发布标记，`staged` 不据此转为成功。后台编目与回收另行检查，不复用上述判断。 编目在当前描述符索引扫描内逐项解码，保留已接纳的类型化指针，不把所有 JSON 原始字节另存成字典。严格读取仍先报告底层读取失败，再沿原格式与身份错误规则；普通索引跳过坏条目但保留 tombstone。定向查找、当次播放与回收不借用这次扫描的权限。

<a id="published-download-feedback"></a>
原子发布返回本次已写入的代际与元数据，并在同一同步段推进持久任务完成。保存期间沿现进度 owner 回显。后台用原记录构造器投影新发布项，显示容量取 receipt 的有效载荷加当前标记字节数；新发布项和冷启动单项播放共用依赖解析：按声明 ID 定向读中央索引，已删或不可用的托管宿主不借用旧目录。只在原遗留路径回退；依赖循环不重复读索引。首次整库扫描成功前，冷启动单项播放仍查验当前提交和入口，但不递归统计容量、不借用旧值；未知容量不影响准入且在容量排序中置后。后台整扫只以当前代次回填真实大小，失败保留可播单项和未知值；完整库已加载后的定向查找保持原统计。交还同一资料库的 ready 记录后清理当次进度。期间触发外部刷新时只检查本项的已发布代际，账号切换仅影响账号专属反馈。全库扫描随后处理外部变化、依赖回填和持久快照，并恢复失败或失效的单项投影。单项发布仍按原始 UTF‑8 找第一条，同 ID 替换不重新排序；只有新增记录在独立结果中追加并就地稳定排序，再一次性发布。整扫先原样发布目录；可选的启动显示快照在原后台写入中筛选本地 ready 项，沿用既有删除和扫描代次门。下载执行门在整库扫描开始前断言进度清除时已出现 ready，覆盖 Scene、Web、Video、无入口内容、重下与账号切换。资料库门核对 Other 的依赖，AppKit 门核对保存中的重试卡片连续显示。实际 Steam 网络和复制时长另行测量。

v2 仍是当前准备事务与退休 generation 的身份格式，不是可随意删除的旧缓存；v1/v2 ready 迁移和目录复制链已退出。普通目录仍沿当前中央 metadata/无 commit 发现链读取，不因缺少 managed marker 排除正常内容。工坊本地 Video 入口仍优先原声明路径、再找同名文件；无声明命中时按文件大小、层级与自然路径次序选取。只在已有候选中择优，不全量排序，也不缓存上一轮文件大小。保留命名空间即使 marker 损坏也从 legacy discovery 排除，避免第二 ready。旧 generation 先改名为同类型隐藏退役目录，再交既有回收器，不在主线程递归清理。

播放/导入消费持有具体 storage identity 的租约，依赖预设同时保壳与宿主；新 ready 不能代替旧消费者的身份。删除先阻止该项目的新播放/入库并取消精确作业，Scene 消费等当次 daemon generations 的真实退出后释放，再按身份发布 tombstone/删除；后继进程不能拖住旧代际回调。普通回收要求完整可读索引、超过 24 小时、未在 ready/未决事务/播放与视频库引用保留集，并经原 lease registry 预约及目录身份/marker 复核。回收保留集从同一次完整的描述符索引读逐项提取代际，不保留整表原始字节或详情。全部读取、格式和身份通过后才开始回收；目录显示准入与孤儿索引另按原规则处理。未知、损坏或替换目录不被收养；同代际 tombstone 不得被崩溃恢复复活。入口为 [LibraryReclamation](../../MyWallpaperX/Modules/SteamWorkshop/Core/Library/SteamWorkshopService+LibraryReclamation.swift)。

## 6. 旧路退出与后续维护

SteamCMD、PTY/输出解析、自动社区登录、Cookie/个人 HTML 抓取和旧密码读取都不再是产品获取 fallback；公开网页只保用户主动外链。原精确退役器已随旧获取链退出（服务启动不再调用），其旧凭据、缓存与运行目录不再由产品迁移或清理；不读 Cookie 转 token，不触系统浏览器、Steam 客户端或用户壁纸库，也不借迁移清理未知目录。

后续修复按当前 owner 的普通维护处理。协议/进程最近门为 [protocol golden](../../script/tests/steam/test_steam_protocol_golden.py)、[client lifecycle](../../script/tests/steam/test_steam_client_lifecycle.py)；任务/文件最近门为 [download execution](../../script/tests/steam/test_steam_download_execution.py)、[library transaction](../../script/tests/steam/test_steam_library_transaction.py)、[publication](../../script/tests/steam/test_steam_library_publication.py)。账号取证入口为 [steam_auth_gate.py](../../script/governance/steam_auth_gate.py)，按当次授权、隔离状态与脱敏输出执行。

离线 fixture、Debug 构建、匿名查询或 QR challenge 都有各自证明范围，不能替代账号终态、真实下载、播放、完整交互/VoiceOver、长期恢复、跨卷/断电或 Release 验收。发行门继续归发布流程；当前故障须绑定实际 App/helper identity 和输入，历史成功与旧 HTTP 403 观察不能自动归因到新构建。本合同不创建新迁移阶段、通用平台或第二运行权威。


## 作者页返回和用户移除工坊下载

作者页只保留一个返回上下文，包含进入来源及工坊浏览快照；还原查询直接用此快照，不另存副本。账号换代丢弃个人快照时，只保留原查询用于冷返回，不保留行或续页。统一详情由 App 壳提供原页面及其列表身份，Steam 内部进入沿用原浏览快照。跨列表入口以这次进入的页面为准，异步补元数据保持同一返回意图。返回用原页面会话恢复查询与滚动，原自建列表被删或资料库重置时落到列表目录。复用原工具栏返回命令。仍在工坊内返回发现或个人页时，网格用当前过渡和目的导航代次核对已同步恢复的非空行，直接提交目标快照，不先提交空快照。冷、空和失败仍走原反馈与清空路径，现有转场和滚动回执不变。同序元数据只核对原生已显示卡片，不对整页比较完整模型；页脚独立按当前状态更新。个人订阅还原在首个明确取消订阅的项才复制可见行，未知或未确认状态保持原样；过期刷新、账号校验及其他返回目的仍由原来源处理。加载覆盖层按当前目的文案判等，切作者或返回时即使仍在加载也不沿用旧提示；文案相同时不重建。

用户主动删除沿已展示的下载路径和版本投递。工坊服务先核对当前条目的来源路径和发布身份，再以当前落盘的发布记录识别同一路径的换代。删除对象由已入库记录的形态决定。作品目录整体移入系统废纸篓，包括目录形式存放的视频作品；独立视频移除其文件。能否播放与是否存在可删除的入库内容各有职责。版本变更、当前播放未释放以及系统权限错误应保留原资料并回传原因。下载发布、版本回收及外部丢失沿原职责。仅用隔离目录验证可写的顶层与不可写的子目录、并发换版以及邻居保留。
