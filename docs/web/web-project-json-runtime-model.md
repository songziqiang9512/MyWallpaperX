# Web `project.json` 解析层 / 运行模型方案（2026-04-15）

<!-- document-role: stable-contract -->

> 状态：稳定合同。本文规定 project/descriptor/会话编排/context 的职责分层，不声明当前代码仍有哪些类型或字段；能力、证据、源码所有权与剩余缺口只查 [Web 现役状态](current-state.md)。
>
> 目的：保留 Web 解析层与运行层设计的最小共识，作为后续实现的稳定参考。

---

## 1. 统一结论

实现应坚持：

- 原始 `project.json` = 声明源 / 事实源
- `ResolvedWebProjectDescriptor` = 静态解释结果
- 会话编排 = 基于 descriptor 和当前 overrides 生成各消费者的 effective values
- `ResolvedWebPlaybackContext` = 最小播放执行态

不采用：

- 覆盖原始 `project.json`
- 以本地重写文件替代原始项目语义
- 在播放前重复做整套重型解释

---

## 2. 四层职责

### 2.1 Raw Project Layer

职责：

- 保留原始 `project.json`
- 保留原始目录与资源布局
- 作为诊断与回溯依据

### 2.2 Descriptor Layer

职责：

- 解析入口来源
- 解析 property definitions 与 property source。显式滑块的作者步长随 descriptor 缓存，作为属性编辑器输入。数值发布继续消费原 default、preset、override 或这次用户编辑的结果。 [交互与量测合同](../development/wallpaper-quality-settings-plan.md#web-authored-render-scale-step)
- 前置计算 preset override
- 前置计算资源绑定
- 前置生成 baseline visible / precondition / static summary
- 承载静态宿主能力快照与风险标记

### 2.3 会话编排

职责：

- 合并 user overrides
- 生成会话 effective values
- 计算会话 visible properties / options
- 绑定会话文件与目录资源
- 为播放生成 property payload，为属性和详情生成面板投影

会话职责不要求建立独立的全量聚合模型或模型缓存。解析解释复用 descriptor，动态值在准备/更新入口合并；播放与面板各取所需结果，不再重复保留同一会话事实。

### 2.4 Playback Context

职责：

- 只承载播放真正必需的最小执行态
- 重点只保留：
  - 已解析入口与资源根
  - 属性与 general properties 的宿主 payload
  - 频谱、暂停、音量等运行时桥接所依赖的最小上下文

文件访问授权与属性 payload 分离。只有主 App 已解析的项目/依赖 namespace 和用户书签可产生 typed grant；`file` 精确到文件，`directory` 才允许合法后代。原属性值、未解析路径和作者 sentinel 保留数据语义，不能反向成为授权，也不能为了拒绝访问而清空作者值。磁盘 execution cache 不保存授权，播放前仍由原 binding/bookmark owner 重新解析当前授权。

属性更新整体替换授权快照。request/revision 约束实际读取、枚举、watcher 及异步发布；普通值不刷新代际，撤权只中止失权资源。fetchall 保逐属性快照/通知，同 canonical 目录共用 watcher，末引用移除才关闭。文件变更和定时轮询共用固定合并窗口；同一时间只执行一次扫描，期间的通知合为一次后续扫描。当前资源的结果先发布，再以它为基准补扫；请求或授权已换代的旧结果不发布。切目录、撤权与 symlink 改指向按当前授权重配。消费入口保路径规范化、入根与 regular-file 检查。宿主在当前请求内按需提取 file / directory 属性，随机选择、目录预取和新帧回放复用这份声明；每次替换请求（含普通值编辑）即失效，后台轮询未命中时在原队列解析。声明不缓存授权判断、规范路径或文件状态。随机模式枚举完只保留路径数组和刷新时间，主线程从数组抽取候选后仍逐次检查授权与文件状态；不另存无消费者的修改时间表。fetchall 仍以逐属性差异快照为准；正向比较顺便统计新键，只有证明确有旧键消失时再反向遍历。排序、授权及通知保持原语义。主文档在首次握手里补收已完成的 fetchall 快照及本屏访问错误，不等下一次目录变化；重复握手不重放作者回调。主文档播放状态仍由 DOM 就绪/导航完成投递，子 frame 在自己的握手后补收完整状态。

普通 ASCII 依赖名先按既定后缀识别，点文件、特殊符号和 Unicode 沿 Foundation；不跳过原实际候选解析与文件回执。

播放每次按当前属性与授权组装最小 payload，不维护没有实际消费者的 execution 清单。纯 analysis memo/磁盘缓存使用此前实际依赖的文件 revision 与 locale/schema/入口事实失效，不在暖命中前重新全文扫描和哈希；变动、损坏或缺失只回原解析核重算。可选保存不阻塞播放；缓存不自授资源权限，也不要求本地目录永远等于历史入库内容。数据流与退出归[后台解析合同](cold-descriptor-parse-offload-design.md)。

---

## 3. 合同对象与最小信息

### 3.1 `ResolvedWebProjectDescriptor`

应承载的核心信息：

- 入口解析结果
- property source / definitions
- 默认值与 preset override
- 宿主能力快照、静态内容摘要与风险标记

### 3.2 会话投影

user overrides 与 descriptor 合成 effective values；可见属性/选项、资源绑定、preconditions 和诊断由各消费入口投影。播放准备把所需字段写入 context，并将同一 descriptor 交给 profile 选择，不另建聚合模型。完整属性在逐项解析现时值后直接生成作者回执，仅为原最小回退保留值，不保留中间绑定表。条件选项、无定义的路径 preset、序列化失败回退及实时资源授权保持原边界。 旧颜色字段继续按原分隔规则跳过非数字并取头三个数字（不让后续分量影响范围）；无定义的资源候选先核颜色与路径语义，再从原 Foundation 文件名取得扩展名，不从扩展名反向授予访问。

描述器解释每份作者定义时，只各建一次作者文本和面板显示解析器；条件、排序与旧标签不消费标准词典，面板可按原规则取作者词条或标准显示回退。标题先取一份标记，纯文本沿原清理规则生成。

Web 面板每次重建、播放属性每次生成全量或单项载荷时，各自在第一个通过分词的显示条件处按需构建一次只读输入，不跨编辑或请求复用。组合框当前值匹配多个选项时，`.text` 取未过滤的作者选项中首个匹配标签。可见选项按原顺序筛选，隐藏当前项不改写其文本。不能解析的条件仍按可见处理。 编辑时完整属性刷新只准备一次当前键及其 `.value`/`.text` 拼写，依旧按原分词辨认词法引用；不把显示求值的语法验收当成刷新资格，也不缓存下一次编辑。

#### 属性面板与逐作品通用调节

Web 和 Scene 共用 AppKit 的恢复默认胶囊、分组展开控件、行度量、定宽滑块数字框和文本底板。作者分组按原定义顺序切分，初始收起，作者条件隐藏组头时成员也隐藏。折叠只影响显示，未提交的原生编辑按原提交与取消规则结束，已保存值和分组展开状态不互相覆盖。数字输入沿与拖动相同的范围、作者步长和提交入口。

「通用调节」初始收起。主题色从作品已支持的 `schemecolor` 颜色属性提升，保存和实时推送仍走作者属性链。音频监听是独立于作者值的逐作品偏好，默认允许，仍受 Web 全局音频监听开关约束。主 App 在准备或更新对应请求时投影到现有音频需求和分发目标。关闭后只给对应宿主清零，重新开启沿已有作者监听状态恢复。恢复默认同时清除本作品的音频偏好、作者覆盖和资源书签。Web 全局播放倍速、音量和帧率建议继续归原设置。Scene 的取景、镜头、视差等不属于 Web 内容的通用能力。

验证真实 AppKit 行几何、折叠／条件、数字提交与取消、恢复默认，以及两个不同 Web 请求的监听互不影响。

### 3.3 `ResolvedWebPlaybackContext`

合同定位：

- 更偏播放执行层
- 不承载重型展示或诊断字段

---

## 4. 分层价值

这套模型主要解决三类问题：

1. **避免重复解释**
   - detail / validation / playback 不必各自从原始 `project.json` 重新推导
2. **把静态问题前置**
   - dependency shell
   - preset 绑定
   - baseline visible
   - baseline preconditions
3. **把播放态收缩到最小执行输入**
   - 让宿主播放链更轻，不再背负大块展示性字段

---

## 5. 维护方向

### 5.1 静态前置，动态最小化

继续优先把这些内容前置到 descriptor / analysis cache：

- 入口来源
- 依赖壳资源绑定
- baseline visible
- baseline preconditions
- 静态风险标记

而把播放执行层保持在最小范围。

### 5.2 validation / detail 复用 descriptor 与属性解释

后续代码继续收口时，应优先：

- 少做二次解析
- 从同一 descriptor 和属性解释入口生成各自最小投影

### 5.3 不把 descriptor 做成第二份原始 `project.json`

descriptor 的职责是：

- 解释结果
- 宿主归一化结果
- 可复用静态摘要

而不是原文件的镜像副本。

---

## 6. 不推荐做法

不再推荐：

- 为文档目的重复列出大量尚未落地的理想对象树
- 把未来可能的字段设计写得过细但实际代码并未采用
- 把稳定运行模型与某次提交的已落地状态混写在一起

后续如继续更新本文，只记录：

- 仍需前置的最小语义
- 四层之间不可反转的依赖与执行边界

真实已落地字段、重复解释声明的消费方和迁移缺口统一记录在[现役状态](current-state.md)，不复制到稳定合同。

---

## 7. 文档分工

- `docs/web/wallpaper-engine-web-rules.md`
  - 记录官方规则与项目内稳定解释
- `docs/web/web-project-json-runtime-model.md`
  - 记录解析层 / 运行层稳定分层
- `docs/web/current-state.md`
  - 记录当前落地状态、源码所有权与剩余缺口

详细设计如果后续继续保留，应只服务实现，不再单独维护一份大量重复的长篇说明。
