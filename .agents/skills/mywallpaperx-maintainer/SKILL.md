---
name: mywallpaperx-maintainer
description: >-
  MyWallpaperX 原生 macOS 壁纸仓库的开发与维护指引。用于方案评估、功能设计与实现、
  架构审查、重构、性能优化和排障。覆盖 AppKit、资料库与在线来源、Steam、Video、Web、
  Scene 和系统桌面，以及本仓库的测试、工具、文档与交付流程。
---

# MyWallpaperX 开发与维护

先确定用户要做的决定或交付的结果。在仓库根运行 `git status --short --branch --untracked-files=all`，确认分支和本批范围，保留并行改动。按 [AGENTS.md](../../../AGENTS.md) 执行。用户仅要求评估、审查或给出方案时保持只读，不改文件、不构建、不生成缓存、不暂存或提交。

## 在仓库里定位决策

[文档入口](../../../docs/README.md)指向负责该主题的文档，[源码地图](../../../docs/architecture/repository-map.md#product-flow)帮助找到真实调用方，[全仓架构](../../../docs/architecture/technology-stack-boundaries.md#product-architecture)规定新代码的归属。现状用当前源码和可复现证据核实。现有接线偏离目标时，查[存量偏差](../../../docs/architecture/repository-map.md#deviations)，避免把历史耦合沿用到新功能。

找不到专题时，用 `python3.12 -B script/governance/document_registry.py --query 关键词`。从 `firstRead` 进入，按需查 `sourcePaths` 和 `nearestTests`。用模块或职责短词搜索，`--list` 可查现有主题。找到足以决定本次改动的依据就停止扩读。

## 按任务选择方法

日常局部修改沿原职责直接完成。需要取舍时，按当前任务选用下列方法。

| 任务 | 如何判断 |
|---|---|
| 新增能力 | 从用户要完成的动作倒推。谁消费结果，需要哪些输入，谁有权确认成功？找一条已交付的相近路径，辨明能沿用的部分与真正缺失的能力。先贯通一个可用结果及其失败处理，再扩展组合。 |
| 架构审查与重构 | 把同一类型及其扩展放在一起看。找出必须一起改变的状态和操作，以及本应能独立变化或退出的部分。分别考虑原地简化和分离职责。哪种做法能让调用方少依赖内部细节？迁移时让状态、写入和释放一起转移，删除旧入口。 |
| 性能与资源 | 先找工作由什么触发，随内容数、可见项、屏幕数还是帧数增长。固定实际需求，只改变一个规模因素，比较工作量和用户结果。按[成本分期](../../../docs/architecture/technology-stack-boundaries.md#8-性能与效率合同)先取消无效工作，再评估缓存命中、失效和驻留的代价。 |
| 故障与回归 | 沿一次真实操作找到最后正确结果和首次偏离。区分输入、实现与观察时点，选择能推翻当前解释的[最小实验](references/verification-and-handoff.md#失败分诊)。 |
| 规则、工具与文档 | 从实际使用者和错误成本出发。先看能否简化实现或删除重复步骤。反复出现、能客观判断的问题才考虑自动检查，并明确何时可[退出规则](../../../docs/development/repository-workflow.md#规则退出)。事实只在所属专题维护。 |

用户让你自主选题时，比较少量真实候选的受益范围、改动风险和可验证性。优先解决已有用户损失或能让多类内容受益的共用缺口。说明为什么先做这一项，以及做到哪里就足够。

## 划分职责与控制复杂度

先问其他模块依据什么结果行动。来源确认内容版本和可用性，关系存储提交收藏与列表，目录组合两者供界面和轮换使用。播放序列提出候选，`WallpaperManager` 接纳选择，切换事务依据执行端回执决定提交或恢复。沿[请求与交接](../../../docs/architecture/technology-stack-boundaries.md#handoff)区分这些结果。静态桌面和屏保另查各自的系统写入与消费边界。

- **用寿命判断归属。** 关闭页面、切换来源或移除一屏后，哪些事实必须继续成立？由能覆盖这段寿命的模块负责写入。界面按需订阅，最后一个消费者退出才释放共享资源。
- **用下一次变更检验抽象。** 如果再接一种来源或执行方式，同一条产品规则要改几处？语义、变化原因和寿命一致才共享。只有字段相似时，保留各自解释，在交接处传最小结果。
- **检查既有假设。** 扩展来源、内容类型或执行方式时，沿真实调用找出写死旧集合的枚举、默认分支和存储格式。确认新值能走到消费端，旧数据重开后仍按原义解释。
- **用替换成本决定步骤。** 能直接替换就同步改调用方。确需分期时按[迁移合同](../../../docs/architecture/technology-stack-boundaries.md#owner-migration)保持一处决定产品输出，说明每批移除了什么依赖、还保留什么能力、何时退出旧路径。

用同一组用户结果、既有能力和失败代价比较可行方案。已有合同足以裁决时直接引用。涉及重要能力、跨模块分工或难回退的变化时，实施前按[设计判定](../../../docs/development/repository-workflow.md#设计判定与记录)更新所属设计和登记。

## 只在需要时展开

- 来源与界面按[源码职责](../../../docs/architecture/repository-map.md#按职责查源码)找接入点。按需查[视频库与逐屏播放](references/video-engine.md)、[Web 项目与宿主](references/web-engine.md)或 [Scene 能力扩展与执行](references/scene-engine.md)。Scene 从[专题入口](../../../docs/scene/README.md)选现役合同，Windows 官方对照才用 [Parallels](references/parallels-official-oracle.md)。
- [验证与交接](references/verification-and-handoff.md)涵盖测试选择、AppKit、隔离运行、签名及 Git。本仓库默认用它替代通用 `build-macos-apps`。有本机输出时看[产物保留](references/artifact-governance.md)，正式发布看[发布流程](../../../docs/release/release-signing.md)。改本技能时看[技能维护](references/skill-governance.md)。

## 怎样判断完成

验证新结果和最容易受影响的旧行为。测试从真实入口到消费或释放，按[影响范围](../../../docs/development/repository-workflow.md#并行与验证)决定是否需要构建或隔离运行。区分源码能确认的变化、实际测到的结果和仍待验证的推断。

交付前对照最终差异，同批更新发生变化的职责、行为和验证入口。说明结果、取舍、未覆盖范围与工作区状态。只按已有授权提交、推送或发布。
