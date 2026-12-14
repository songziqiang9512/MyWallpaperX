# 维护 mywallpaperx-maintainer

只在修改技能或发现指导与现状冲突时读。先分清用户授权的工作和技能给出的方法。只读、冻结或与并行编辑重叠时，不借“自纠”改动文件。

## 哪一处需要改

| 观察到的情况 | 处理方式 |
|---|---|
| 路径、命令或判断方法已被当前入口和调用证伪 | 在授权范围内直接替换原指引。能用稳定文档或脚本发现的清单，只留入口。 |
| 现有实现违反仍有效的合同 | 定位产品偏差。不要反过来修改技能来认可错误行为。 |
| 新的用户要求改变了职责 | 先按[设计判定](../../../../docs/development/repository-workflow.md#设计判定与记录)处理所属合同。技能只在工作方法或查找入口随之改变时同步。 |
| 只有一次失败、旧报告或推测 | 先做能区分原因的实验。保留结论适用范围，避免写成常规禁令或永久授权。 |

首页只放选择任务、约束范围和找到入口所需的信息。模块中保留难从文件名看出的决策、典型误判与可复用的正反例。事实有现役专题就直接链接，替换旧方法时检查调用它的锚点，尤其是仓库规则引用的产物保留说明。

## 如何验证

- **结构**。核对已跟踪和新增文件、`SKILL.md` 元数据、`agents/openai.yaml` 的名称与默认提示。如果环境提供 `skill-creator`，运行其 `scripts/quick_validate.py` 检查本技能目录。该命令不验证参考内容或所有链接。
- **导航**。从实际问题走一遍，确认首页能直接到所需参考、链接及锚点可达、示例参数与当前工具相符。技能在 `docs/` 外，仓库文档检查不自动覆盖这里。用以下只读命令检查技能引用。仓库自身的验证入口见[选择测试](verification-and-handoff.md#选择测试)。
- **方法**。纯路径或措辞改动检查受影响的入口。调整决策或适用范围时，用真实任务检验是否能找到首个出错位置、选到会触发该行为的测试、避免越权，并说清证据还差什么。跨域重写用不同任务覆盖受影响领域和一次跨引擎切换。具备授权和条件时，让独立执行者只读评估最终版本，只给技能路径、原始仓库和自然请求，不提示期待的答案。缺少独立验证要如实说明。

在仓库根检查相对链接和本页锚点，包括新参考文件。

```sh
python3.12 -B - <<'PY'
from pathlib import Path
from script.governance.document_links import markdown_anchors, markdown_link_targets, relative_link_violations

root = Path.cwd()
files = sorted(Path(".agents/skills/mywallpaperx-maintainer").rglob("*.md"))
errors = relative_link_violations(root, [str(path) for path in files])
for path in files:
    source = path.read_text()
    anchors = markdown_anchors(source)
    for target in markdown_link_targets(source):
        if target.startswith("#") and target[1:] not in anchors:
            errors.append(f"{path} -> {target}")
if errors:
    raise SystemExit("\n".join(errors))
print(f"Checked {len(files)} skill documents")
PY
```

技能任务只证明指导和验证方法的适用范围。没有运行产品，就不更新产品的运行结论。
