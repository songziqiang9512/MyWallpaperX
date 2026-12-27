# MyWallpaperX 文档入口

> 本仓库的开发文档以简体中文为主，面向贡献者；面向使用者的说明在根目录 [README](../README.md)，并提供 [English](../README.en.md) 版本。

## 从要解决的问题进入

- 决定一项能力应该放在哪里，先看[全仓架构与依赖方向](architecture/technology-stack-boundaries.md#product-architecture)。切换、缓存、异步回执和退出见[请求与失效](architecture/technology-stack-boundaries.md#handoff)。
- 找当前实现，从[用户动作到提交](architecture/repository-map.md#product-flow)进入，再查[尚未收敛的职责](architecture/repository-map.md#deviations)。
- 做重构或性能优化，从[方案取舍](development/repository-workflow.md#定位与决定)和[各阶段的工作量](architecture/technology-stack-boundaries.md#8-性能与效率合同)选验证方法。Scene 专用路径见[开发入口](scene/README.md)。

任务查询：`python3.12 -B script/governance/document_registry.py --list`，或 `--query 全仓架构`、`--query scene`、`--query 发布`、`--query 设计`。查询复用下方角色索引和现役 design area，仅返回指针；查询返回 `firstRead`、owner、分阶段 gate 引用与动态解析的最近测试；先读 `firstRead`，其余 `documents` 按首断点选取，不是整组必读；支持 `--query "修复 Scene 视觉缺陷"`、`--query "发布新版本"`、`--query "设计前置判定"`，不会自动执行命令。术语可查 `named source taxonomy`、`owned paths`、`家族/防御面`，每项只转到一个权威。

## 事实角色

| 角色 | 回答什么 | 权威入口 |
|---|---|---|
| 工作规则 | Agent 如何实现、验证、提交和保护工作区 | [`AGENTS.md`](../AGENTS.md) |
| 长期技术边界 | 技术栈、语言、进程、依赖和所有权 | [技术栈与架构路线](architecture/technology-stack-boundaries.md) |
| Scene 目录依赖 | Compilation / Rendering 结构边及有界扫描合同 | [依赖边界试点](scene/architecture/scene-dependency-boundaries.md) |
| Scene 目标架构 | 播放器职责、逐对象加载／更新／合成／释放与编码合同 | [Scene 兼容运行时架构](scene/architecture/runtime-architecture.md)、[Sampler 缺省输入优先级](scene/capabilities/render-graph-shader-coverage.md) |
| Scene 组件职责 | 节点、类型状态、行为、资源、Pass、系统输入及源码落点 | [组件与运行系统职责](scene/capabilities/runtime-systems-reference.md)；当前接线查[事实地图](scene/architecture/runtime-architecture.md)，重构要求归唯一开放队列 |
| Scene 启动响应 | 属性准备、开发观测、候选首帧、回滚和分层缓存合同 | [Scene 启动响应与按需诊断合同](scene/architecture/scene-launch-responsiveness-contract.md) |
| Scene/Web 启动 | 当前启动、依赖准备与宿主生命周期 | [Scene 启动合同](scene/architecture/scene-launch-responsiveness-contract.md)、[Web 模型](web/web-project-json-runtime-model.md) |
| Scene 日常开发 | 如何选首断点、做纵向切片、消融常驻成本和选择验证门 | [Scene 开发工作流](scene/development/development-workflow.md) |
| 全仓校验与链路精简 | 先 Scene/Web 完整链、再全仓的审查顺序、发现与验证状态 | [执行记录](development/validation-simplification-plan.md) |
| 工程设计与专项执行 | 所有权、成本消融与退出设计；当前顺序和验收 | [运行架构](scene/architecture/runtime-architecture.md)、[性能卡](scene/roadmap/performance-convergence-card.md) |
| Apple silicon优化结项与实施合同 | 跨模块24项的唯一处置记录、分批验证和取舍；保留U1/U2实施合同，不自动开启新队列 | [Apple silicon优化执行方案](development/apple-silicon-optimization-plan.md) |
| Scene 当前问题 | 未实现能力、待复核反馈及定位入口 | [Scene问题队列](scene/roadmap/scene-open-breakpoint-queue.md) |
| Scene 官方结果研究 | 公开资料不足时如何研究固定官方客户端并把结果交给独立实现 | [官方客户端行为研究与一致性验证工作流](scene/development/official-client-behavior-research-workflow.md) |
| Scene 当前能力 | 每项能力现在是已执行、部分、仅结构还是缺失 | [Scene能力总览](scene/capabilities/README.md)及专项表 |
| Scene 当前运行证据 | 当前构建、样本、GPU/compositor、失败和未验证边界 | [运行证据索引](scene/capabilities/runtime-evidence-current.md) |
| Steam 获取与入库 | 单一认证/查询/任务/staging/发布与消费生命周期；迁移已完成退役 | [Steam 获取合同](architecture/steam-workshop-acquisition-contract.md)、[完成记录](history/cross-topic/steamkit-migration-completed-2026-10-16.md) |
| Web 当前状态 | Web 源码所有权、运行事实和缺口 | [Web 现役状态](web/current-state.md) |
| 历史 | 当时的计划、审计、迁移和基线 | [历史文档索引](history/README.md) |

这套顺序只裁决“现在是什么”：当前代码/配置与可复现运行证据 → `AGENTS.md` → 长期架构合同 → 专题当前状态和稳定合同 → 现役计划 → 历史证据。裁决“应该是什么”时，以官方作者行为、`AGENTS.md`、长期架构和现役路线为目标合同；旧代码、旧测试和目录即使真实存在，也不能覆盖目标。两者不一致时记为偏差债务并主动纠正，不把错误现状写回规范。

## Scene

从 [Scene 一页说明](scene/README.md)开始：先理解进程、准备、逐帧合成与代码职责，再选择重构或兼容路线。长期设计、能力表、研究和历史均按需进入，不把它们当成入仓必读清单。

`python3.12 -B script/governance/document_registry.py --query "Scene架构"` 直接定位总设计、组件合同与当前 owner；视觉问题仍从对应能力首断点进入。

## App、Web 与发布

- [2.14.2 更新说明](releases/2.14.2.md)；历史说明：[2.14.1](releases/2.14.1.md)、[2.14.0](releases/2.14.0.md)、[2.13.0](releases/2.13.0.md)、[2.12.4](releases/2.12.4.md)、[2.12.3](releases/2.12.3.md)、[2.12.2](releases/2.12.2.md)、[2.12.1](releases/2.12.1.md)、[2.12.0](releases/2.12.0.md)、[2.11.0](releases/2.11.0.md)、[2.10.1](releases/2.10.1.md)、[2.10.0](releases/2.10.0.md)。实际发布状态以正式 Release 为准。

- [播放进程生命周期与统一切换事务](architecture/playback-lifecycle-transaction-design.md)：三引擎退出、可见确认、取消和退休边界。
- [三引擎壁纸质量工作卡](development/wallpaper-quality-work-card.md#execution)维护当前执行顺序。[执行合同](architecture/wallpaper-quality-execution-contract.md#quality-option-semantics)规定逐档影响、纹理用途和组合。[技术评估](development/wallpaper-quality-settings-plan.md#decision)记录算法、官版对照和性能门。
- [状态栏控制面板专项](development/status-bar-panel-redesign.md)：原生封面、播放控制、采样与时间基线、窗口交接设计及验收。
- [Scene 与主界面后续改造](development/product-refinement-plan.md)：用户 20 项需求的设计、职责和验收边界。
- [视频屏保与锁定显示接入设计](development/lock-screen-screensaver-design.md)：macOS 26 系统原生Video扩展、唯一媒体发布、UI与分阶段验收；私有宿主边界和真机证据分别说明。
- [Wallhaven在线浏览接入](development/wallhaven-online-browser-design.md)：来源接口预检、两图片来源共享的获取/发布合同及Wallhaven实施步骤。
- [Pixiv在线浏览接入](development/pixiv-online-browser-design.md)：隔离登录会话、排行/搜索/作者、多页图片及共享库接入步骤。
- [AppKit 迁移](architecture/appkit-migration.md)：原生窗口、Shell 与模块的职责和验证。
- [沉浸式 UI 设计规范](development/immersive-ui-design.md)：Folia 参考研究、二维壁纸墙、胶囊导航、统一交互与全功能迁移；[执行计划](development/immersive-ui-execution-plan.md)管理分阶段实施、旧 UI 退役和验收。此前[主界面与混合播放列表方案](development/main-window-playlists-redesign.md)仅供现役实现与关系/播放语义核对。
- [UI正确性与交互链审查](development/ui-quality-audit.md)：本轮审查、修复与验证入口；[前轮结算](history/cross-topic/ui-quality-audit-completed-2026-10-27.md)，稳定职责归AppKit合同。
- [代码精简专项](development/code-slimming-program.md)：先读当前范围、最近验证和未解决项；已结批次沿页内历史指针按需回查。
- [全模块缩略图交付与复用](development/thumbnail-delivery-design.md#overview)：网格、详情、picker、列表小图的统一请求与代码复用；本地/在线获取分界、共享磁盘缓存限频、旧链退出及呈现验收。
- [语言适配（本地化）标准](development/localization-contract.md)：英文源语言与系统语言选择、String Catalog、禁译边界、术语与字符长度布局、源码文案变更的译文同步检查；[迁移计划](development/localization-plan.md)管理分批实施、验收与退出。
- [Web 专题入口](web/README.md)：Web 当前状态、稳定合同和历史导航。
- [Web 现役状态](web/current-state.md)：当前 Web runtime 事实和待验收项。
- [Agent 自动发布与签名](release/release-signing.md)：一句话发布、正式更新日志、Developer ID、notarization 与发布结果核验。

## 文档治理

[仓库改良完成记录](history/cross-topic/repository-improvement-completion-2026-10-03.md)保存原提案验收（[旧入口与永久锚点](development/repository-improvement.md)）；持续治理由[仓库开发工作流](development/repository-workflow.md)接管。

[文档角色索引](document-role-index.json)登记所有 Git 可见的 docs Markdown：active-plan、stable-contract、historical-evidence、navigation、current-state、reference。发现范围包括未跟踪且未忽略的新文件，不遍历忽略的本机证据缓存。运行 `python3.12 -B script/governance/document_registry.py --audit` 机器核对首跳、全量登记、合同路由与术语；`python3.12 -B script/governance/document_health.py --check` 检查现役正文上限、归档内容、锚点与复核日期。日常修订只需维护正文及相关引用。涉及归档和快照时按[工作流](development/repository-workflow.md#代码与知识交付)保留决策依据。stable-contract 的 `lastReviewed` 与 `reviewBasis` 明示日期来源及复核上限：Git 文档维护日期不冒充产品重新验收，导航审计只证明入口/结构。超过 60 天须实际复核相应范围并保存依据。适用规则：

- 现役 plan/contract 通常使用稳定、无日期的路径，并在首部声明 `document-role`；日期写入正文的复核字段。确需保留日期化的现役派生队列时，必须同时在 `document-role-index.json` 的 `additionalPaths` 和文档角色表中显式登记，并写明其派生性质与退役条件。
- 带日期的历史Markdown位于 `docs/history/`；Scene使用稳定主题路径。历史目录中的文件不能取得现役角色。
- 每个决策范围只保留一个顺序权威：运行架构规定职责边界；Scene未解决问题由问题队列维护，性能工作卡维护测量方法。批次结果、route 数字、样本身份和报告摘要归各自能力/证据权威；历史与能力表不决定下一任务。
- 导航页只说明文档角色并链接权威入口，不复制当前阶段、完成数量、commit、矩阵数字、报告路径或本机缓存位置；同一当前事实只保留一个权威解释，其他文件放短指针。
- 当前能力变化更新能力台账/专项表；运行证据变化更新运行证据索引；架构变化更新稳定架构；任务顺序变化只更新现役路线。
- Scene文档保持当前事实与必要开发方法；全仓、架构和Web历史进入 `docs/history/{architecture,web,cross-topic}`，并登记截止日期、独有价值和当前权威。
- 历史正文中的“当前”“下一步”和命令只属于其截止日期，不得被 Agent 当成现役指令。
- 脚本统一放在仓库根的 `script/`，Python 工具使用明确的 `python3.12`。

判断任何 Scene 问题时，不从历史计划或截图开始；先看当前代码/证据，再从能力台账定位缺口，最后按现役路线闭合最短可见纵向链。
