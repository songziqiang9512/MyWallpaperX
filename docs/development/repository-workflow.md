# 仓库开发工作流

<!-- document-role: stable-contract -->

工作区、验证和提交权限遵循 [AGENTS.md](../../AGENTS.md)。[全仓架构](../architecture/technology-stack-boundaries.md#product-architecture)规定依赖方向，[源码地图](../architecture/repository-map.md#product-flow)定位现役路径。Scene 的帧、资源和视觉方法见[专题工作流](../scene/development/development-workflow.md)。

## 定位与决定

从一个真实用户动作开始，核对输入在哪里确定、哪个状态首先出错或多做了工作、最终在哪里能看见结果。普通修复只需简短说清判断和验证。需要选方向时按下表取舍，表格无需填写或归档。

| 遇到的情况 | 优先改什么 | 怎样判断改对了 |
|---|---|---|
| 两处状态不一致 | 找到实际提交方，让另一处消费它的结果，删除复制和反向同步 | 从不同入口执行同一动作，取消或失败后仍显示同一已提交结果 |
| 一个小变化引发大范围重做 | 追到变化最早可判定的位置，在昂贵工作开始前缩小输入范围 | 保持可见项或活跃消费者不变，增加无关内容，比较实际读取、准备或提交量 |
| 旧结果覆盖新操作 | 找到跨越异步等待的事实，把其已有身份带到提交处 | 连续选择、取消后重选同一项、旧结果迟到，核对最后的画面和旧资源释放 |
| 多种来源或效果都缺同一能力 | 先用名称和组合不同的输入确认共用语义，再扩原有执行者 | 正例生效，相邻反例保持原行为，新输入无需增加分支 |
| 一个类型的扩展越来越多 | 合看它们读写的状态、调用者和寿命。能独立产生结果并独立退出的职责才分离 | 一处职责变化时，其余模块无需跟改私有字段或新增转发 |

架构审查优先讲清用户损失、原因、应保留的能力和能删掉的路径。已有合同足够就指出实现差距。合同缺失或互相冲突时明确取舍和迁移终点。区分已复现的行为、可从源码确认的成本和仍需测量的推断。

## 设计判定与记录

新增重要能力、改变跨模块分工或身份、时钟、图、资源寿命、最终输出的决定权时先设计。难以回退的数据、持久化、IPC 或发布变化，冻结职责的调整或扩张，重要依赖引入和须外部取证的官方语义同样适用。既有合同内的局部修复、纯移动和文案调整直接实施。

在所属专题先写清用户结果与范围、现状差距、方案取舍、状态和数据流、失败恢复、旧实现退出、验收与未定项。列出最容易丢掉的既有能力。分期按可独立使用和验证的行为切分，避免先建立一套空框架等待接入。先保存设计、接入现役路线和索引，再写代码。只有原专题无法承接时才新建。

同步[设计登记](../../script/data/design_gated_areas.json)的职责、设计、状态与范围。匹配范围应能区分待设计能力和已有功能的日常维护。同一目录里两者并存时，优先收窄到能代表新能力的入口，不能靠不断加文件例外维持。设计未定保留 `blocked-pending-design`，明确后才可标为 `approved`。后者只表示设计可实施，不自动覆盖新范围，也不代表验收、提交或发布授权。

`check_design_gate.py` 只能拦住已登记且命中模式的 blocked 实施，空模式只提示，未登记能力无法自动识别；基于 Git 比较时，应用同步源码树内同名、内容完全相同的 Swift 文件换目录按纯移动处理；修改内容或显式传入路径仍检查。它不判断设计质量或先后时序。上述判定和设计覆盖范围仍由实现者、审查者负责，不能以门禁通过替代。

## 并行与验证

并行按精确文件分工，共享 JSON 和同一文件由单个整合者写入。审查者只读冻结的 diff、未跟踪清单和对应证据；修订后重审受影响结论。提交权限遵循 AGENTS.md。

```bash
# 显式预览指定路径（包括尚未修改的预期影响面）
python3.12 -B script/verify_scene_change.py --phase inner --path docs/README.md

# 仅选择本批真实变更；可重复 --owned-path，输出同时列出被排除的改动
python3.12 -B script/verify_scene_change.py --phase inner --base HEAD --owned-path docs/README.md
```

确认计划里的模块和 unresolved 项后加 `--run`。默认不传 owned 参数仍选择全部变化；owned 选择不是文件锁或执行沙箱，单个全局棘轮仍可能发现其他会话的违规。被排除项不能被计入本批验证。删除、重命名要声明涉及的旧/新路径。

| 阶段 | 触发判定 | 所需结果 |
|---|---|---|
| inner | 单元或工具合同的最小反馈 | 最近输入/输出/失败反例，轻量治理门；不自动要求 App 构建或全样本 |
| checkpoint | Swift 产品变更、项目/资源构建面 | inner 加 Debug build、适用质量/设计门；构建只证明可构建 |
| integration | GPU/VM/资源/生命周期/可见输出或跨 runtime | 隔离代表内容或对应 UI/IPC 事件；Scene 显式选 `--sample-id` / `--sample-root` / `--app` / `--output-dir`，缺 corpus 显式记录未验证 |
| milestone | 共享合同、完整能力或发布结论 | 说明为何较小范围不足，再选 `--matrix-tier`、长稳、官方对照或发布门 |

测试从真正接受请求的入口进入。模拟回执可以验证状态转换，跨模块结论还要证明真实请求被接纳、结果被下游消费。性能先短实验筛选，收益成立后再做相称的正式测量和最终独审。以同一根因合并验收，按影响范围扩大。

临时 Git 仓夹具保留常规工具配置，但隔离仓库级 Git 环境（例如 `GIT_DIR`、`GIT_WORK_TREE`、`GIT_INDEX_FILE`）后再初始化、写入及回读。需要验证历史版本时用独立验证树，不把共享仓库的 Git 管理目录交给临时仓。

编排器按路径映射显式选择模块；手动最近门用 `script/run_scene_tests.py --module <module>`，该测试入口的 `--scope scene` 不能当作全量。选择结果须核对实际输入/断言依赖，避免把宽映射全部当作每次局部反馈的必跑项。现役参数、CI 跳过运行态的理由及门列表以 `verify_scene_change.py --help` 和预览为准；这里不维护第二份 gate 组合。

相同源码、harness、工具链、flags/配置和输入身份的构建/测试结果复用；文档修订不重建产品，失败修复后只重验受影响部分。性能基线复用还须条件一致且有效，漂移时重测。跨提交保留具体版本和通过/跳过边界，不能以旧结果覆盖已变更输入。测量期间不并行构建、测试或profiler；独立静态阅读可交错。

## 开发工具链

Python 测试与工具依赖固定在 `script/requirements-tests.txt`（numpy、Pillow、ruff），CI 安装后运行 `ruff check script`。图片与视觉证据统一用 Pillow 解码；`png_rgb_pixels` 仍返回预乘 alpha 的 RGB 行，16-bit 输入取高字节。`ruff.toml` 只启用 `E9/F541/F811/F821`；F401/F841 暂不启用，因为工具模块存在测试侧 `module.X` 再导出、测试初始化还有副作用赋值，需逐处确认后再收紧。

Swift 格式用 Xcode 自带 `swift-format`：`script/governance/format_swift_changed.py --base <ref> [--lint]` 只处理改动文件，配置见 `.swift-format`；存量未全量重排。Periphery（`periphery scan --project <xcodeproj> --schemes <scheme> --format json`）与 LicensePlist（`license-plist --xcodeproj-path <xcodeproj> --output-path <目录> --fail-if-missing-license`）分别用于死代码报告和发布前 SPM 许可核对。Periphery 含动态入口误报、不接门禁；LicensePlist 生成物不入库，`NOTICE.md` 与包内许可是唯一权威。

## 查询结构债与复用构建

从[当前偏差](../architecture/repository-map.md#deviations)定位需要收敛的路径。测试选择以编排器实际发现的模块、调用与断言为准。未映射、未执行、已执行但没走到目标是三个不同问题。优先关联已有行为测试，不为每个文件配额建测试。

纯源码移动仍披露缺失映射。只有唯一、字节相同的旧删除到新文件及本次构建通过才能闭合，复制、歧义和行为变化均不适用。不能用构建结果替代缺失的行为验证。

`script/build/run_checkpoint_build.sh` 默认退出时清理隔离 DerivedData；同一 checkout 可用 `--cache-dir /private/tmp/<任务缓存>` 复用，仓库内只允许 `.build-cache/`，禁止真实样本目录。缓存键绑定 checkout、构建器、Xcode、SDK 和配置；Xcode 管源码增量，全局锁拒绝并行 checkpoint。指定缓存成功失败均保留，收尾报告路径与用途并按精确清单清理。复用不替代冷构建或运行验收。 共享 scheme 的 Run（Cmd+R）用 Release 优化构建，Test、Analyze 保持 Debug。逐行调试/`DEBUG` 诊断用 `xcodebuild -configuration Debug`、现有 Debug runner，或临时在 Edit Scheme → Run → Build Configuration 改为 Debug，结束恢复 Release。优化构建保留符号与错误日志；逐帧诊断按需开启。

## 代码与知识交付

“家族”是同类结构职责的现有清单；“防御面”是重复helper、无消费者入口和吞错等检查范围。它们帮助发现偏差，不要求每轮扫描或清偿全仓。

- 按真实行为写产品测试；静态治理可检查文件、索引与结构，但不冒充产品行为。源码字符串断言的存量冻结只覆盖检测器明示的范围，不能据此宣称测试已经行为化。
- 先保留当前正确行为，再按职责拆解。新增抽象必须有实际消费者与生命周期；共享 owner 变更检查迟到事件、取消、重入、释放及下一次操作，不用多一层 wrapper 掩盖错误 owner。
- 文档角色在 `docs/document-role-index.json` 唯一登记。导航只提供链接；当前状态拥有当前事实；参考资料不决定产品行为；稳定合同和计划分别拥有目标与顺序。所有非忽略 docs Markdown（包括未提交新文件）都被检查，未声明角色不会逃过发现。
- 现役正文由角色索引确定，单篇最多 600 行。扩展前先删除已完成过程与重复说明，普通修订无需登记行数、字节或预算变动。新增、迁移、合并和退役要同步角色、入口与引用。目录形式的 `sourcePaths` 至少指向一个仍存在的 Git 跟踪文件或未忽略的新文件，构建残留不能代替源码。
- 归档内容、永久锚点和快照边界仍由 `document_health` 核对。调整归档或快照时，在基线 `adjustments` 中登记对应路径、前后标识、责任方、原因和仓库内决策依据。`lastReviewed` 采用 UTC+08 日期，说明 Git 维护记录或实际核对的导航范围和局限。
- `check_test_assertions.py --census-expressions` 输出v1之外的字面量membership断言及operand供溯源；里面包含合法行为检查，不能整体算作源码形状债或直接扩正则执法。
- 运行前选定必要报告、失败证据和截图；静态身份只留一份，不重复生成同类摘要。每轮清理本轮已结束的可重建执行环境，最终证据按[产物保留规则](../../.agents/skills/mywallpaperx-maintainer/references/artifact-governance.md)限量留存；`promote_scene_evidence.py --prune-expired`清理工具登记的到期包，唯一失败证据可明确保护。旧材料归档不代表磁盘空间已释放。
- 结束前核对实际 diff、行为结果、未覆盖风险与其他会话改动。独立审查绑定具体内容；“无发现”不替代执行证据。提交、推送和发布状态分别报告，不能把它们合成“完成”。

获得提交授权后，提交信息写清具体问题、已证根因、实际结果与验证范围；说明必要的未验证边界。简单修改可用短正文，不为凑四个标题复制日志；提交、推送和发布仍分别按用户授权。

## 可选暂存面快检

获准提交后，可用 `python3.12 -B script/governance/commit_preflight.py --owned-file /private/tmp/<批次路径数组>.json` 核对暂存内容、范围和元数据。默认仅提示，`--strict` 才拒绝。它不暂存、不构建、不运行测试。用 `--message-file` 检查 Git trailers，发布工具只用其分组。

## 本地化提交检查

`git config core.hooksPath .githooks` 启用[暂存翻译检查](localization-contract.md#sync)。它与上述快检的可选 `--install` 共用 Git 配置，安装前先查现有设置，快检可用 `--uninstall` 恢复。CI 检查各 target 的源码和资源。

## 规则退出

先找失误为什么能发生。能让错误状态无法表达、取消多余路径或由原消费者直接保证时，优先改实现。仍反复出现、判断客观且运行成本相称的才复用现有门，说明触发范围、失败含义、责任方与退役条件，补拒绝反例。用户意图和设计判断留给审查。修复后同步收紧基线，扩张须有设计和验证依据。

| 现有机制 | 实际覆盖及边界 |
|---|---|
| `check_code_health.py` | 管理目录内 Swift 的1000行上限（含fixtures）；其他语言、第三方来源和职责质量须人工核查，不代表全语言已达标。 |
| `check_design_gate.py` | 上述已登记设计的准入；无法发现所有新能力，也不代替设计审查。 |
| `check_scene_dependencies.py` / `check_scene_defense.py` / 结构清单 | 各自声明的依赖试点、重复/无消费者/吞错与家族预算；不代表全部架构质量。 |
| `document_registry.py` / `document_health.py` / 链接测试 | 文档登记、入口、角色、正文上限、归档完整性及链接；内容是否仍符合实现须实际复核。 |
| `check_repository_artifacts.py` / `repository_residue.py` | Git可见大文件与已知残留路径；不扫描或清理整块磁盘。 |
| `promote_scene_evidence.py` | 显式晋升的runs包预算/期限，调用 `--prune-expired` 才清理；其他临时环境按产物规则收尾。 |

`verify_scene_change.py` 按实际改动选择适用验证门，需 `--run` 才执行；证据晋升/清理使用表中显式命令，编排器不代为调用。CI在push/PR运行验证，但不执行私有真实样本验收。门不是后台常驻监控，局部通过不等于全仓完成；原始证据、用户媒体和未登记产物不能按“门通过”推定可删除。

关闭能力或重构卡时撤去临时fallback并收紧对应预算；Scene文档只保当前事实和必要开发方法，过程从Git查询。清理defense的unused acknowledgements前，核对仍服务的历史比较版本，只删除各版本均不再需要的精确记录。

## 收尾与后续

按用户结果说明变更。架构调整交代消失的重复决定、依赖或常驻工作，以及未迁移部分的实际消费者和退出条件。产品修复区分已验证行为和未覆盖环境。只有规则或工具影响本次判断、执行或交付时，才把它们列为问题。对已完成的改造，在原专题保留当前分工与剩余问题，不继续追加实施流水。
