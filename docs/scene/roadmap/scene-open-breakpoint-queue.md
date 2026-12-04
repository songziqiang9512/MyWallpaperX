# Scene 当前开放问题

<!-- document-role: active-plan -->

本页保留用户报告中仍未解决的事项、有明确目标的待对比观察，以及可复核的引擎差异、性能和工具断点。后续修复从本页选题，优先处理可见合成、播放及交互，其次处理已测性能和热更新。可主动筛查任意样本，确认断点后记入本页。

复核后无明显问题或已修复的事项移出队列。已验证范围、样本和运行身份归[运行证据](../capabilities/runtime-evidence-current.md)及[能力正文](../capabilities/README.md)。待对比项写明还缺的输入或观测，取得可归因差异后再改算法。

<a id="user-feedback"></a>
## 当前用户反馈

优先处理最近仍在复报的项目。逐项固定原包、属性、画幅和触发输入，对照官方实机确认差异，优先复用已有对照条件。

| 样本 | 本轮反馈 | 复验起点 |
|---|---|---|
| 3768724269 | 指针视差与角度 | 相机视差与摇晃由名称交叉的两个作者属性分别控制。旧光卡隔离已证会位移，背景的局部深度仍按[对照方案](../../development/product-refinement-plan.md)核。 |
| 3766387484 | 自然运动时的光束粗细和形态 | [完整官版双窗](../capabilities/runtime-evidence-current.md#lightshaft-fixed-376)与本机的固定相位形态已核。自然运动阶段还缺同相位的时间对照及独立图层的 `DIRECTDRAW=0` 邻例，取得可归因差异后再改算法。 |
| 3025906564 | 摩托尾焰样式 | [对照方案](../../development/product-refinement-plan.md)分别核尾部粒子和独立摇摆层。 |
| 3815236471 | 会话内容及隐藏控件的点击资格 | [数值缩放](../capabilities/runtime-evidence-current.md#numeric-layer-scale)恢复按钮悬停和回调。原包 1142 在首次点击前已经可见，3126 的会话内容未更新，5298、5306 与 7428 在有效隐藏时仍收到指针事件。待建立官方预览有效点击正控，分离作者首次会话与隐藏层命中。 |
| 主窗口打开其他壁纸详情 | 正在播放的 Scene 掉帧 | [原生实呈配对](../capabilities/runtime-evidence-current.md#workshop-inspector-presentation)未复现持续掉帧。[独立重型作品](../capabilities/runtime-evidence-current.md#workshop-inspector-heavy-scene)的打开臂和无打开臂均出现负载漂移。待用优化构建在同一会话交替确认开关，分离空壳、封面和动图，记录重建、解码与合成时序。 |
| 3749463715 | 飞剑红柄阶段的烟焰形态与剑光样式 | [560/617 末级显色](../capabilities/runtime-evidence-current.md#sword-fluid-opacity-374)的同相位开关响应差异已观测。待固定反馈初态及帧距序列，分开回读 Dye2 与末级合成；其余剑光差异待分层。 |
| 1315486372 | 光效样式差异 | [同画幅分层](../capabilities/runtime-evidence-current.md#author-light-population-131)中，官版本机均可见宽束重叠，也各自出现较窄或较弱的光束群。固定单粒与淡出已核。待多次冷启跨 20 秒的完整同画幅对照，仅在出生位置、尺寸或年龄差异稳定复现后改算法。 |
| 3846691949 | 鼠标尾迹的实时对照 | [缺省出生尺寸](../capabilities/particle-component-coverage.md#particle-birth-size-default)已修正原包过宽的尾迹。待官版接收可校准指针输入后核连续运动与颜色。 |
| 3144072484 | 鼠标拖尾与官版有差异 | 作者 `newproperty8` 默认关，开启时本机 920 可见。发射、环形初始化和两项力跟随 CP0，经典 Vortex 仍以图层为中心。官版隔离窗已核普通脚本，来宾移动未驱动指针正控。待有效输入后用同轨迹及经典 Vortex 开关核切向。 |
| 3509083072 | 官版时钟双击后可拖动 | 透明实心层 153 在 500ms 内两次 `cursorClick` 解锁，再按住拖动。本机原包诊断入口 396ms 双击后，时钟在拖动和释放封帧均偏移 (−64,+17)px，824ms 对照和单击保持锁定。官版来宾按钮正控失败，实际系统指针及官版对照待核。证据归 `.artifacts/tmp/scene-cursor-phase-20261202.vZ1SMl4L/native-clock-double-click-result.json`。 |
| 3745828537 | 纹理边缘锯齿，悬停文字的左右展开轨迹 | 默认主题静音时，原包 2041 收到 Enter/Leave，X-RAY 和 PAD 已在签名本机的悬停图中显示，离开后淡出。作者脚本在此处有音频显隐条件。待核实际位移、监听开启及两端边缘采样，证据归 `.artifacts/tmp/scene-wordmark-hover-20261202/verification.json`。 |
| 3848454491 | 属性间距、播放卡顿、其余热更及其他跳顶触发 | [重复入口已保控件](../capabilities/runtime-input-property-coverage.md#author-property-editor-refresh)。分别验关闭后重开的准备耗时，及持续打开时同画幅、同内容的 WindowServer 与实呈帧间隔。 |
| 3769688830 | 玩偶水球选项从实际面板写入后重开 | [两端同窗热切](../capabilities/runtime-evidence-current.md#orb-spin-official-live-376)和[本机冷启动读取](../capabilities/runtime-evidence-current.md#orb-spin-cold-defaults-376)已核。待验证实际面板设置、保存和官版重开恢复。 |
| 3673609113 | 人偶运动和音条抖动时出现上一帧残影 | [受控姿态](../capabilities/runtime-evidence-current.md#author-puppet-history-367)定位末级历史，[自然动作与脉冲](../capabilities/runtime-evidence-current.md#author-natural-audio-history-367)核本机图像顺序和频谱同代。余下对齐官版本机的连续呈现与实际频带值，区分整图残影和1552音频累计。 |
| 3586705329 | 图5的拼贴竖状拉伸随镜头大小变化 | [官版同样出现的 Scroll 边带](../capabilities/runtime-evidence-current.md#author-collage-edge-358)可复用。将反馈图注册到同画幅、镜头和滚动相位，区分已量过的边带与额外变形。 |
| 3337494481 | 动态封面与环字贴合、线条亮度待对比 | [冻结投影](../capabilities/runtime-evidence-current.md#author-box-oblique-333)偏移符合作者高度，[加色覆盖修复](../capabilities/particle-component-coverage.md#ordinary-particle-coverage-product)使本机原包线条回亮。待同原包、指针轨迹、PCM 和相位对比实际贴合与线条亮度。加载见性能区。 |
| 3372715909 | 右上角时钟仍缺失 | [当前本机原包](../capabilities/runtime-evidence-current.md#author-clock-full-337)确认重开后仍由视频盖住钟字。静态复核 layer 89 默认显，46/60 的文字有效，控制层 120 每帧重建视频且没提交排序。官版缩减包验证相同追加与遮挡。原包官版黑帧后退出，仍需完整可见帧或用户当时的属性和选中视频。 |
| 3042492564 | 切「人物动作(动画)」后左人掉下 | [原包热切和冷载对照](../capabilities/runtime-evidence-current.md#author-float-reload-304)中，本机左、右按作者脚本停在 Y665.2/1891.1 并恢复，未复现下坠。本次官版弹窗 CLI 对照仅证明直接绑定生效，仍需通过实际属性面板核热回调和姿态。 |

<a id="implementation-gaps"></a>
## 独立实测的开放断点

| 定位 | 已确认的差异与下一步 |
|---|---|
| 3463406101 · 前景回亮 | [原音及扫频复验](../capabilities/runtime-evidence-current.md#forefront-pilot-capture-346)中原低臂早亮不稳定，高臂本机仍偏暗。高带时标未锁早期分析尾。先固定扫频组分母，分开核分析窗和历史时序。 |
| Sphere 全零方向 | [隔离对照](../capabilities/runtime-evidence-current.md#zero-radius-sphere-launch)中官版无像素，本机出现静点。原作者盘点未发现活动声明；用实际子事件或占槽对照区分出生和可见性。 |
| 粒子高阻尼和侧转 | [实时阻尼](../capabilities/runtime-evidence-current.md#particle-drag-step-drive)已核普通范围。旧同龄板 drag40 曾差约 15 px，待在极端阻尼与帧率下复核。[正交 Sprite](../capabilities/runtime-evidence-current.md#particle-around-phase-frame)的精确 90° 仍有投影差。 |
| 粒子颜色定义空值 | [同板实测](../capabilities/runtime-evidence-current.md#particle-birth-color-composition)仅隔离板已证空表 v4/v5 及 `huemin:null` v4 差异；11 个现存作者包未见对应显式值。发现实际作者声明后区分缺项、显式空与错误类型。 |

<a id="performance"></a>
## 已实测的性能问题

| 样本 | 剩余瓶颈 |
|---|---|
| 3786330502 | M4 签名原包冷启和复用局部缓存均触发准备阶段切换超时。206 项材质编译 12190→22 ms。副本只把四份定义的 `starttime` 置零，涉六个默认隐藏实例，同签名和缓存下 21.38 s 首呈回执。原包线程采样命中位置振荡和湍流。两轮生产偏好指纹变化，合并起止相同，限定位。无淡入淡出时省寿命求值，两原作快照摘要一致，重根快 94 ms，未越同臂跨度 233 ms，撤回。保作者时长，续量湍流和材质分析。独立 3601964477 冷启 15.67 s 首呈。收据归 `.artifacts/scene-evidence/runs/` 下 `scene-first-frame-preparation-20261204`、`scene-particle-prewarm-causality-20261204` 和 `scene-particle-oscillation-no-blend-20261204`。 |
| 3337494481 | [同包预热对照](../capabilities/runtime-evidence-current.md#particle-life-buffer-evidence)一对首帧20.86→18.23秒，候选预热13.48秒。梯度查表试验保状态，两个原始根的 CPU 中位结果方向相反，未纳入。证据归 `.artifacts/tmp/scene-particle-gradient-20261202/verification.json`。 |
| 3749463715 | [可比 60fps 运行](../capabilities/runtime-evidence-current.md#gpu-admission-wake-374)实呈从 29.96 提升到 34.80fps，尚低于目标。仅跟进当前路径的新显著成本。 |
| 3420215721 | [同包实测](../capabilities/runtime-evidence-current.md#scene-playback-triage-342)仍有 GPU 超预算。固定 scene-time 和实际历史源做消融。 |
| 3673609113 | [现役 GPU](../capabilities/runtime-evidence-current.md#current-gpu-prefix-367)仍超预算。末段消融无稳定实呈收益，双原作散景复用未建立净收益。留两级历史，追踪其余整帧成本。 |
| 3808922316 | [预热对照](../capabilities/runtime-evidence-current.md#prewarm-tail-fade-tradeoff)排除了重复清空、末尾淡出及寿命数组别名。[算子分派](../capabilities/runtime-evidence-current.md#particle-prewarm-operator-dispatch)已去整值复制。整包首帧仍慢，分开测剩余预热与准备成本。 |

测量与退出条件归[性能方法](performance-convergence-card.md)。

<a id="properties"></a>
## 已实测的工具问题

| 定位 | 仍在复现的断点 |
|---|---|
| <a id="legacy-gate-debt"></a>存量回归夹具 | 提交阶段夹具缺 composition trace API；暂停文字的两屏对照在旧签名及文字修订后同样失败。另有旧 347 与 366 resize 的跨 epoch 判定误用，23/23 图在新 epoch 恢复仍被记录为失败。EventDeath 子系统时长在冻结父版本与当前均为.125秒，夹具断言.1333秒。按实际 owner 和输出修对应门。[缩放证据](../capabilities/model-runtime-evidence.md) |
| 呈现与周期截图 | 后台鼠标输入已有合格 GPU 帧，但部分报告缺 presented 计数或 interval 身份。366 的周期截图有 superseded 和 teardown 拒绝。分别核 present 回调与请求排空，保有效的独立捕获。 |
| Puppet 交互验证的普通绘制收据 | 3244900931 的单层直绘无材质图执行，工具仍要求 `graph-execution` 收据。帧 514 的骨骼回位、普通 geometry、frame seal、GPU 完成及同图截图均可独立核对。待沿已有绘制收据接入直绘完成帧，保图执行的原资格。 |
| <a id="diagnostic-active-demand"></a>运行检测的活动需求 | [具名供货](../capabilities/runtime-evidence-current.md#named-target-active-demand-344)已按实际请求验收。具名消费者的活动绑定、退出需求后的视频出图及默认关闭的点击粒子仍沿实际活动时序核对。 |
