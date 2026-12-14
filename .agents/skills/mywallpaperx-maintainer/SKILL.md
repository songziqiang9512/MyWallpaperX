---
name: mywallpaperx-maintainer
description: >-
  维护 MyWallpaperX 原生 macOS 壁纸仓库。用于追查资料库、AppKit、Steam、Video、Web、
  Scene 与桌面切换问题，审查或改进架构、性能、测试和仓库规则，以及验证、交付本项目的改动。
---

# MyWallpaperX 维护

先按用户要求确定做到哪一步。在仓库根运行 `git status --short --branch --untracked-files=all`，认清分支和别人的改动。[AGENTS.md](../../../AGENTS.md) 规定工作区、设计、验证和交付边界。本仓库默认用本技能的构建与调试方法，避免重复加载 `build-macos-apps`。

- 用户只要**讨论、只读审查或方案**时，沿调用链给出证据、影响和修复位置。只读时不编辑、不构建、不生成缓存、不暂存或提交，包括本技能。
- **排查失败**时，先对齐产品输入、测试输入和观察时点，找到能区分两种解释的最小实验。按授权诊断或修复，见[失败分诊](references/verification-and-handoff.md#失败分诊)。
- **实现或优化**时，从用户能看到的错误或多余工作开始。常规修复沿现有职责改。重要能力、跨模块分工或持久化边界改变，先按[设计判定](../../../docs/development/repository-workflow.md#设计判定与记录)更新所属设计和登记。

## 从动作找入口

从[文档入口](../../../docs/README.md)、[源码地图](../../../docs/architecture/repository-map.md#product-flow)和[全仓架构](../../../docs/architecture/technology-stack-boundaries.md#product-architecture)定位。只展开与问题有关的段落。要找专题或最近测试时，在仓库根用一个关键词查询，例如 `python3.12 -B script/governance/document_registry.py --query 播放列表`。先看 `firstRead`，再核对 `sourcePaths` 的实际调用和 `nearestTests` 的断言。长句查不到时换短词或用 `--list`，找到负责的代码就停止扩读。

| 现象 | 优先追踪 |
|---|---|
| 导入、启动缺项、收藏、搜索、轮换 | 来源记录 → 目录快照 → 关系查询 → 页面或队列。初载在[本地加载](../../../docs/development/local-library-loading-design.md)内搜“数据流与职责”，筛选看[页面查询](../../../docs/development/main-window-playlists-redesign.md#73-页面命令和快照)。 |
| 网格空卡、滚动、面板、语言 | 先区分来源数据、选择与复用、图片交付、实际绘制。查 `thumbnail-delivery`、`本地化` 或 `AppKit`，需要观察窗口时看[原生界面](references/verification-and-handoff.md#appkit-与窗口)。 |
| 登录、下载、已下载却不可用 | 查[Steam 获取](../../../docs/architecture/steam-workshop-acquisition-contract.md)或[在线图片](../../../docs/development/wallhaven-online-browser-design.md)。任务完成、本地发布、目录显示和桌面提交各有独立结果。 |
| 切换、暂停、恢复或静态桌面 | 沿[切换合同](../../../docs/architecture/technology-stack-boundaries.md#handoff)核对选择票据、逐屏结果、提交或恢复、旧资源最后一次使用。静态桌面与屏保分别查地图中的实际写入者。 |
| 视频索引、派生资产、逐屏播放 | [Video 方法](references/video-engine.md)，区分库写入、自动播放资格与 helper 回执。 |
| Web 属性、资源、导航、媒体或输入 | [Web 方法](references/web-engine.md)，区分文档代次、资源授权与真实消费。 |
| Scene 画面、资源、脚本或帧成本 | 从 [Scene 入口](../../../docs/scene/README.md)选专题，按 [Scene 方法](references/scene-engine.md)追到输出。只有实际涉及 Windows 对照或执行排障才读 [Parallels 方法](references/parallels-official-oracle.md)。 |

## 判断改在哪里

从最终结果向上找谁有权写入，再从输入顺一遍生命周期。现状由当前代码和可复现实验说明，目标由用户要求与现役合同确定。两者不一致时指出具体差距。

- 例如重扫视频库后 Web 停播，先核对活动桌面、候选和[新选择的原因](references/video-engine.md#重扫后切到了另一张壁纸)。分清目录刷新、定时轮换和失败恢复，检查[是否越过了职责边界](../../../docs/architecture/technology-stack-boundaries.md#playback-boundary)。
- 优化时区分首次准备、内容变化、逐次滚动或逐帧、空闲和退出。优先取消无消费者的工作。异步回执只复核等待期间可能改变的事实，用迟到、换版或退出中的相邻反例验证。结构简化要能指出删掉了哪次工作或哪处重复写入。

## 验证与交付

按[现有验证阶段](../../../docs/development/repository-workflow.md#并行与验证)选能复现问题的正例和最容易受影响的反例。需要运行、调试、签名或交接时只看[对应小节](references/verification-and-handoff.md)。正式发布走[发布流程](../../../docs/release/release-signing.md)。有运行产物时按[保留与清理](references/artifact-governance.md)处理。

提交前对照实际改动，确认用户行为、职责、失效条件或验证入口是否变化。变化的事实同批更新到原专题，多批补文档先看[提交范围与文档](references/verification-and-handoff.md#提交范围与文档)。只按已有授权提交、推送或发布。说明实际结果、验证与未覆盖范围，按仓库要求交代改动和工作区状态。

维护本技能或发现指导与仓库冲突时再读[技能维护](references/skill-governance.md)。技能不能自行授予写入、清理或发布权限。
