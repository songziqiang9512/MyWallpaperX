# Scene 当前开放问题

<!-- document-role: active-plan -->

本页只保留当前用户报告和有可复核证据的未修问题。后续修复从本页选题，优先处理可见合成、播放及交互，其次处理已测性能和热更新。可主动筛查任意样本，实际确认的断点记入本页后再排修。

修复后移出队列，已验证范围、样本和运行身份留在[运行证据](../capabilities/runtime-evidence-current.md)及[能力正文](../capabilities/README.md)。默认隐藏、未触发、短窗缺帧和未有实际消费者的源码边界各归其原证据，样本和图层只用于复现定位。

<a id="user-feedback"></a>
## 当前用户反馈

优先处理最近仍在复报的项目。逐项固定原包、属性、画幅和触发输入，对照官方实机确认差异，优先复用已有对照条件。

| 样本 | 本轮反馈 | 复验起点 |
|---|---|---|
| 3749463715 | 飞剑红柄阶段的青色烟焰和剑光样式 | 官版原包同画幅留档，手持阶段的闪电也与人物分开，发射点属于飞剑层，另一端固定在场景坐标。本机晚帧可见较弱烟焰，尚未锁定相位。沿 560/617 的反馈纹理与终端合成做受控对照，见 `.artifacts/tmp/sword-phase-oracle-20261202.avj1a0g5/observations.json`。 |
| 1315486372 | 光效样式差异 | 样本目录两张官版图按原画地标配准后，左侧仍见细而分开的光束，本机五帧较宽且重叠。用原七级 TEX 固定两种单粒尺寸，官版与签名本机的峰值差至多 1 码，主轴角差小于 .03°。两端省略淡出时间均与显式 .5 接近，晚龄显式 1 更亮。待核原作者的光束年龄分布、出生位置和尺寸分布，证据归 `.artifacts/tmp/scene-light-style-20261202`。 |
| 3846691949 | 鼠标尾迹的实时对照 | [缺省出生尺寸](../capabilities/particle-component-coverage.md#particle-birth-size-default)已修正原包过宽的尾迹。待官版接收可校准指针输入后核连续运动与颜色。 |
| 3144072484 | 鼠标拖尾与官版有差异 | 作者 `newproperty8` 默认关，开启时本机 920 可见。发射、环形初始化和两项力跟随 CP0，经典 Vortex 仍以图层为中心。官版隔离窗已核普通脚本，来宾移动未驱动指针正控。待有效输入后用同轨迹及经典 Vortex 开关核切向。 |
| 3509083072 | 官版时钟双击后可拖动 | 透明实心层 153 在 500ms 内两次 `cursorClick` 解锁，再按住拖动。本机原包诊断入口 396ms 双击后，时钟在拖动和释放封帧均偏移 (−64,+17)px，824ms 对照和单击保持锁定。官版来宾按钮正控失败，实际系统指针及官版对照待核。证据归 `.artifacts/tmp/scene-cursor-phase-20261202.vZ1SMl4L/native-clock-double-click-result.json`。 |
| 3745828537 | 纹理边缘锯齿，悬停文字的左右展开轨迹 | 默认主题静音时，原包 2041 收到 Enter/Leave，X-RAY 和 PAD 已在签名本机的悬停图中显示，离开后淡出。作者脚本在此处有音频显隐条件。待核实际位移、监听开启及两端边缘采样，证据归 `.artifacts/tmp/scene-wordmark-hover-20261202/verification.json`。 |
| 3848454491 | 属性间距、播放卡顿、其余热更及原包间歇跳顶 | [等效准备回执](../capabilities/runtime-input-property-coverage.md#author-property-editor-refresh)已保留编辑器和滚动。原包 10 个控件，面板与 Scene 帧循环分属 App 和 daemon。分别测打开／重开时的数据准备，及持续打开时 WindowServer 与实呈帧间隔，保持同一画幅和内容。 |
| 3448845950 | 更改部分作者选项时可能异常 | 原包图像效果 3→7→11→3 从相同窗口热更，15 个匹配 GPU 截图各执行所选材质并正常排空。继续核实际面板及其他已定位异常选项，证据归 `.artifacts/tmp/scene-344-property-hot-20261202/verification.json`。 |
| 2868108515 | 剑链左侧的叠影仍可见 | [双底色实测](../capabilities/runtime-evidence-current.md#author-chain-matte-286)确认本机 Shine 加重 Godrays 的弱覆盖，后段影响小。待官版同板同相位核 Shine 输入。 |
| 3769688830 | 本机玩偶水球持续向左转，用户在官版看到头朝上的往返摆动 | [两端同窗热切](../capabilities/runtime-evidence-current.md#orb-spin-official-live-376)和[本机冷启动读取](../capabilities/runtime-evidence-current.md#orb-spin-cold-defaults-376)已核。待验证真实面板写入及官版冷启动恢复。 |
| 3673609113 | 人偶运动和音条抖动时出现上一帧残影 | [受控姿态](../capabilities/runtime-evidence-current.md#author-puppet-history-367)定位末级历史，[自然动作与脉冲](../capabilities/runtime-evidence-current.md#author-natural-audio-history-367)核本机图像顺序和频谱同代。余下对齐官版本机的连续呈现与实际频带值，区分整图残影和1552音频累计。 |
| 3586705329 | 图5的拼贴竖状拉伸随镜头大小变化 | [官版同样出现的 Scroll 边带](../capabilities/runtime-evidence-current.md#author-collage-edge-358)可复用。将反馈图注册到同画幅、镜头和滚动相位，区分已量过的边带与额外变形。 |
| 3337494481 | 图6封面与环字斜视错位 | [环字深度](../capabilities/runtime-evidence-current.md#author-box-ring-depth-333)已消除背面穿透。[两端冻结投影](../capabilities/runtime-evidence-current.md#author-box-oblique-333)偏移符合作者高度，剩原包同轨迹、同 PCM 对照。加载见性能区。 |
| 3372715909 | 右上角时钟仍缺失 | [当前本机原包](../capabilities/runtime-evidence-current.md#author-clock-full-337)确认重开后仍由视频盖住钟字。静态复核 layer 89 默认显，46/60 的文字有效，控制层 120 每帧重建视频且没提交排序。官版缩减包验证相同追加与遮挡。原包官版黑帧后退出，仍需完整可见帧或用户当时的属性和选中视频。 |
| 3042492564 | 切「人物动作(动画)」后左人掉下 | [原包热切和冷载对照](../capabilities/runtime-evidence-current.md#author-float-reload-304)中，本机左、右按作者脚本停在 Y665.2/1891.1 并恢复，未复现下坠。本次官版弹窗 CLI 对照仅证明直接绑定生效，仍需通过实际属性面板核热回调和姿态。 |

<a id="implementation-gaps"></a>
## 独立实测的开放断点

| 定位 | 已确认的差异与下一步 |
|---|---|
| <a id="effect-visibility-layer-writes"></a>3603711180 · 模拟播放器缺少动态柱 | 原包效果显隐 owner 641/646 在 `init` 克隆七个固体并隐藏源层 687。本机识别[无纹理固体](../capabilities/scenescript-api-coverage.md#dynamic-procedural-solid)后，效果显隐运行时拒绝这批图层写入。沿同一 owner 事务核效果布尔值、创建/显隐和外部媒体后续更新。 |
| 3463406101 · 前景回亮 | [归一后历史](../capabilities/runtime-evidence-current.md#forefront-normalized-history-346)已接入。[原低多音](../capabilities/runtime-evidence-current.md#forefront-recovery-346)的早期回亮仍有残差。沿同源分析代次核分母与实际供值。 |
| 2927205881 · 高倍率剩余覆盖 | [同包晚帧](../capabilities/runtime-evidence-current.md#particle-live-continuous-frame-292)仍有亮列及左缘残差。对齐实际更新时长与同源音频，核精确阻尼和控制点组合。 |
| Sphere 全零方向 | [隔离对照](../capabilities/runtime-evidence-current.md#zero-radius-sphere-launch)中官版无像素，本机出现静点。原作者盘点未发现活动声明；用实际子事件或占槽对照区分出生和可见性。 |
| 粒子高阻尼和侧转 | [同龄大阻尼](../capabilities/runtime-evidence-current.md#particle-movement-half-life)的 drag40 官/本相差约 15 px，drag20 在容差内。[正交 Sprite](../capabilities/runtime-evidence-current.md#particle-around-phase-frame)的精确 90° 另有投影差。[分相位板](../capabilities/runtime-evidence-current.md#particle-live-update-phases-292)证实首步重力与后继阻尼的差异，继续核阻尼时长、组合输入与正交 quad。 |
| 粒子颜色定义空值 | [同板实测](../capabilities/runtime-evidence-current.md#particle-birth-color-composition)有实例色时，空 Color List 在 v4/v5、HSV `huemin:null` 在 v4 的官版结果与本机不同。先区分缺项、显式空和错误类型的定义入口语义。 |

<a id="performance"></a>
## 已实测的性能问题

| 样本 | 剩余瓶颈 |
|---|---|
| 3337494481 | [同包预热对照](../capabilities/runtime-evidence-current.md#particle-life-buffer-evidence)一对首帧20.86→18.23秒，候选预热13.48秒。梯度查表试验保状态，两个原始根的 CPU 中位结果方向相反，未纳入。证据归 `.artifacts/tmp/scene-particle-gradient-20261202/verification.json`。 |
| 3749463715 | [可比 60fps 运行](../capabilities/runtime-evidence-current.md#gpu-admission-wake-374)实呈从 29.96 提升到 34.80fps，尚低于目标。仅跟进当前路径的新显著成本。 |
| 3420215721 | [同包实测](../capabilities/runtime-evidence-current.md#scene-playback-triage-342)仍有 GPU 超预算。固定 scene-time 和实际历史源做消融。 |
| 3673609113 | [首段截取合并](../capabilities/runtime-evidence-current.md#first-captured-material-367)已去 4 次离屏编码/帧，60fps 仍超 GPU 预算。沿剩余实际帧成本定位，保两级作者历史。人偶及音条残影独立按用户反馈核对。 |
| 3808922316 | [历史整场预热](../capabilities/runtime-evidence-current.md#particle-life-buffer-evidence)与[已消除的出生复制](../capabilities/particle-component-coverage.md#initializer-execution)已验证。启动仍慢，沿当前整场 profile 找保随机、存量和首帧的剩余工作。 |

测量与退出条件归[性能方法](performance-convergence-card.md)。

<a id="properties"></a>
## 已实测的工具问题

| 定位 | 仍在复现的断点 |
|---|---|
| <a id="legacy-gate-debt"></a>存量回归夹具 | 提交阶段夹具缺 composition trace API；暂停文字的两屏对照在旧签名及文字修订后同样失败。另有旧 347 与 366 resize 的跨 epoch 判定误用，23/23 图在新 epoch 恢复仍被记录为失败。EventDeath 子系统时长在冻结父版本与当前均为.125秒，夹具断言.1333秒。按实际 owner 和输出修对应门。[缩放证据](../capabilities/model-runtime-evidence.md) |
| 呈现与周期截图 | 后台鼠标输入已有合格 GPU 帧，但部分报告缺 presented 计数或 interval 身份。366 的周期截图有 superseded 和 teardown 拒绝。分别核 present 回调与请求排空，保有效的独立捕获。 |
| <a id="diagnostic-active-demand"></a>运行检测的活动需求 | [复杂样本复筛](../capabilities/runtime-evidence-current.md#complex-scene-screen-20261127)复现静态具名供货计数将关闭项算缺失，且可能被不相关的成功 ID 抵消；另有视频层未就绪后已退出活动需求，仍被要求后续出图，默认关闭的点击粒子也被算作未加载。沿实际消费成员与活动时序判定，保留未满足的活动请求。 |
