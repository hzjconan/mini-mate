# 010 Debug Panel Organization 执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `d2c1e9b`
- **关键基线**：Xcode 26 / iOS 26+；无新增第三方依赖；当前工作区干净
- **拍板决议摘要**：用户确认全按推荐项施工：1A 三击设置页版本行作为 Release 隐藏入口；2A 两级调试面板均采用功能分组 + 可展开 + 摘要 + 展开状态持久化；3A Release 保持既有 DEBUG-only 能力裁剪；4A 能力探测以 NavigationLink 复用现有 DiagnosticsView 并迁入调试面板。

> **红线声明**
> - 继承 `AGENTS.md` 与 `.specify/memory/constitution.md`：API Key 不得入仓库/日志/测试夹具；不读取 `Assets/voice-samples/`；不修改只读参考素材；不引入第三方依赖。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选项目任务追踪项。
> - 本任务只做调试入口与调试面板信息架构重组；不改变对话、感知、能耗、记忆、渲染等生产行为。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：重组 iOS App 内“调试面板”的入口与信息架构：按功能折叠分组、Debug 保持直接入口、Release 改为隐藏入口，并把设置页“诊断 → 能力探测”迁入调试面板。
- **选择理由**：用户明确反馈当前面板内容过多、缺少组织，日常真机调试效率低；该任务边界集中在 App 层 SwiftUI，不触及生产引擎协议与隐私边界。
- **摸底关键发现**：
  1. `AvatarDebugPanel` 已是 13 个一级 Section、约 1000 行的超长列表；`ConversationDebugPanel` 另有 9+ 个 Section，问题会在二级面板继续存在。
  2. 当前右下角浮动调试按钮在 Debug 与 Release 都直接可见（`AvatarScreen.swift:2603-2617`），并非仅 Debug 可见。
  3. `ConversationDebugPanel` 中部分功能已经用 `#if DEBUG` 裁剪（记忆、问候、TTS 临时探针、垫场阈值），Release 即使进入调试面板也不会看到这些区块；本任务默认不改变这套安全裁剪。

### 2. 待用户拍板的决策清单

1. **Release 隐藏入口形式**
   - **1A（推荐）**：设置页底部新增“关于/版本”行，连续点 3 次版本行，直接以全屏调试导航打开调试面板；不显示持久“开发者模式”入口。理由：类似 Android 开发者选项的心智模型，隐蔽、标准化、误触率低；实现上可复用同一个 `AvatarScene` 且不会污染主界面。
   - **1B**：主界面右下角保留一个完全透明的长按热区（约 1.5 秒）。理由：进入最快；*差量：若选 1B，下篇 §5.2/§6 中 Settings 隐藏入口改为 AvatarScreen 透明热区，不需要把 `AvatarScene` 传入 SettingsView，也不需要全屏包装与关闭按钮。*
   - **1C**：三击导航标题“小瓜”。理由：主界面内隐蔽且不占空间；*差量：若选 1C，需要把 `.principal` 标题改成可响应手势的自定义视图，可能牺牲系统标题样式与可访问性一致性。*
2. **面板组织粒度**
   - **2A（推荐）**：一级“功能分组 + 折叠展开 + 折叠态摘要”，同时在 `ConversationDebugPanel` 也应用同一组件。展开状态用 `@AppStorage` 持久化，常用工作流下次打开保持原样。理由：最贴合“按功能组织、可展开”的要求，改动风险低于大规模拆页面。
   - **2B**：一级改为“调试首页 + 子页面导航”，折叠只用于子页面内部。理由：首屏更短、更符合 iOS 设置类导航；*差量：若选 2B，下篇 §5.1/§6 需把现有 Section 拆成多个子 View/文件，实施量与回归面显著增加。*
3. **Release 中 DEBUG-only 能力是否开放**
   - **3A（推荐）**：保持现状：Release 隐藏入口只显示原本非 `#if DEBUG` 的能力；记忆明细、问候点播、TTS 临时探针、DEBUG 垫场阈值仍只在 Debug 编译可见。理由：这些是更高隐私/更高风险诊断能力，且部分已被注释标记为临时诊断。
   - **3B**：Release 隐藏入口也显示全部调试能力。理由：真机 Release 诊断能力最完整；*差量：若选 3B，需要逐个审查并移除/改造 `ConversationDebugPanel`、`AvatarScreen`、`AppComposition` 中对应 `#if DEBUG` 门禁，任务范围扩大且必须重新评估隐私与密钥脱敏风险。*
4. **能力探测迁入后的呈现**
   - **4A（推荐）**：在调试面板底部“系统能力”分组内放 `NavigationLink("能力探测")`，复用现有 `DiagnosticsView`；设置页不再显示“诊断”区。理由：用户端设置更干净，能力探测仍保留导出报告能力。
   - **4B**：把能力探测内容直接嵌入调试面板分组内。理由：少一层跳转；*差量：若选 4B，需要把 `DiagnosticsView` 的运行状态并入 `AvatarDebugPanel` 或新子 View，实施量略增，首屏更容易膨胀。*

---

## 下篇：面向实施方的零歧义施工图

> 下篇按推荐项 **1A / 2A / 3A / 4A** 写成无条件分支终态。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| 主界面浮动调试入口 | `App/MiniMate/Screens/AvatarScreen.swift:2603-2617` | 右下角按钮直接设置 `scene.setDebugPanelPresented(true)` 并把 `isShowingDebugPanel` 置 true；当前无 `#if DEBUG` 门禁。 |
| 调试面板可见性同步 | `App/MiniMate/Screens/AvatarScreen.swift:2618-2620` | `.onChange(of: isShowingDebugPanel)` 同步 `setDebugPanelPresented`；该状态影响能耗诊断轮询、感知刷新与稳定性采样暂停。 |
| 设置入口 | `App/MiniMate/Screens/AvatarScreen.swift:2654-2665` | 右上 gear `NavigationLink` 当前直接构造 `SettingsView()`。 |
| `AvatarDebugPanel` 一级内容 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:16-845` | 13 个一级 Section：状态与感知、语音对话、对话事件注入、手势热状态、能耗在场、镜像检测、稳定性压测、录制感知、指标、表情预设、表情幅值微调、动作、52 个表情系数。 |
| `ConversationDebugPanel` 一级内容 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:32-495` | 状态与隐私、DEBUG 问候、DEBUG TTS 临时探针、闸门回声、打断停口令、视线软闸门、预置短句、延迟指标、最近轮次；`savedTurnsSection` 在 `:497-546`。 |
| 设置页“能力探测”入口 | `App/MiniMate/Screens/SettingsView.swift:51-55` | 当前用户可见 `Section("诊断")`。 |
| 能力探测页面 | `App/MiniMate/Screens/DiagnosticsView.swift:4-88` | 依赖 `@Environment(AppComposition.self)`，运行 `DiagnosticsRunner` 并支持 Markdown 导出；页面本身无需重写。 |
| `AvatarScene` 持有方式 | `App/MiniMate/Screens/AvatarScreen.swift:2452-2460` | `@State private var scene = AvatarScene()`，Settings 目前拿不到同一个 scene，必须显式传入。 |

#### 3.2 环境与第三方依赖实测陷阱

- 已核对项目约束：无第三方 Swift 依赖；本任务只使用 SwiftUI / Foundation，不涉及依赖版本陷阱。
- `AvatarDebugPanel` 的打开状态不是纯 UI 状态：它会改变 `AvatarScene` 的诊断采集与生命周期行为。隐藏入口必须同样调用 `setDebugPanelPresented(true/false)`，不能只把视图推出来。
- `NavigationStack` 中 push 子页面时父页面消失回调语义不适合重新设计本任务状态机；因此隐藏入口采用“全屏 cover + 内部 NavigationStack”的独立容器，cover 存续期间保持调试面板打开状态，避免进入二级对话调试页时误关诊断采集。
- `DisclosureGroup` 在 `List` 中展开时不会改变数据事实源；但 52 个表情系数滑杆属于高密度内容，必须默认折叠，避免首屏渲染与滚动负担。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `App/MiniMate/Screens/Debug/DebugCollapsibleSection.swift` | 新增 | 通用折叠分组组件：标题、可选摘要、持久化展开状态、统一间距与样式。 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | 将 13 个现有 Section 重排到 5 个功能分组；增加“系统能力 → 能力探测”；保留全部现有操作行为。 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | 将现有 Section 重排到 4 个功能分组；保留 `#if DEBUG` 裁剪。 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | Debug 编译保留下角直接按钮；Release 不显示；Settings 构造传入同一个 `scene`。 |
| `App/MiniMate/Screens/SettingsView.swift` | 修改 | 移除用户可见“诊断/能力探测”；新增“关于”版本行与三击隐藏调试入口；用 fullScreenCover 打开调试面板并同步 `setDebugPanelPresented`。 |
| `App/MiniMate/Screens/DiagnosticsView.swift` | 微调或不改 | 原则上不改逻辑；仅当迁入后标题/说明需要与“调试面板内能力探测”语境对齐时做文案微调。 |

#### 4.2 明确不做清单（Non-Goals）

- 不改动 `AvatarScene` 生产状态机、感知帧处理、对话引擎、能耗策略、记忆写入逻辑。
- 不删除或重构 DEBUG TTS 网络探针；它在台账中虽标记“临时”，但本任务只移动/组织入口，不判断根因是否已稳定。
- 不把 `AvatarScene` 上移到 `AppComposition`，不引入全局 debug coordinator。
- 不新增搜索、收藏、最近使用、权限锁或日志上传等高级功能。
- 不改变 Release 中既有 `#if DEBUG` 区块可见性（按推荐 3A）。
- 不新增第三方依赖，不写用户密钥或供应商信息。

### 5. 精确接口与行为契约

#### 5.1 `DebugCollapsibleSection`

- **位置与精确签名**：`App/MiniMate/Screens/Debug/DebugCollapsibleSection.swift`

```swift
import SwiftUI

struct DebugCollapsibleSection<Content: View>: View {
    init(
        _ title: String,
        summary: String? = nil,
        systemImage: String? = nil,
        storageKey: String,
        defaultExpanded: Bool = false,
        @ViewBuilder content: () -> Content
    )

    var body: some View
}
```

- **行为契约**：
  - 内部使用 `DisclosureGroup`；`isExpanded` 通过 `@AppStorage(storageKey)` 持久化，初始值为 `defaultExpanded`。
  - `summary` 只在折叠标题区显示一行次级文本，用于显示关键状态（例如连接状态、FPS/热状态、最近动作）；无摘要时不占位。
  - 内容区域保持原有交互控件的 selector/toggle/slider/sharelink 行为，不拦截手势。
  - 组件只服务 App 层调试 UI，不放入 Package。

#### 5.2 Release 隐藏入口

- **`SettingsView` 签名调整**：`App/MiniMate/Screens/SettingsView.swift`

```swift
struct SettingsView: View {
    init(debugScene: AvatarScene? = nil)
}
```

- **调用方调整**：`AvatarScreen.swift` 右上设置入口从 `SettingsView()` 改为 `SettingsView(debugScene: scene)`。
- **隐藏触发契约**：
  - 设置页底部新增 `Section("关于")`，含 `LabeledContent("版本", value: "<CFBundleShortVersionString> (<CFBundleVersion>)")`。
  - 版本行 `.contentShape(Rectangle())` + `.onTapGesture(count: 3)`；仅当 `debugScene != nil` 时把 `@State private var isShowingHiddenDebugPanel` 置 true。
  - 不做可见提示、不持久显示“开发者模式已开启”；每次进入都需三击版本行。
- **呈现容器契约**：

```swift
.fullScreenCover(isPresented: $isShowingHiddenDebugPanel) {
    NavigationStack {
        AvatarDebugPanel(scene: debugScene)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { isShowingHiddenDebugPanel = false }
                }
            }
    }
}
```

  - `debugScene` 为 nil 时不得打开空白 cover；正常路径一定被 tap guard 阻挡。
  - `.onChange(of: isShowingHiddenDebugPanel)` 中调用 `debugScene?.setDebugPanelPresented(presented)`。
  - cover 打开期间允许 `AvatarDebugPanel` 内部继续 `NavigationLink` 到 `ConversationDebugPanel` 与 `DiagnosticsView`。
- **Debug/Release 编译差异**：
  - `#if DEBUG`：`AvatarScreen` 右下角现有浮动按钮保持可见、行为不变。
  - `#else`：右下角浮动按钮不渲染。
  - 隐藏版本行入口在 Debug 与 Release 都可编译存在（便于 Debug 渠道验证），但 Debug 主路径仍是右下角直接按钮。

#### 5.3 `AvatarDebugPanel` 功能分组

- **位置**：`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
- **目标一级分组与初始状态**：

| 分组 | storageKey 前缀 | 默认 | 归入现有内容 |
| :--- | :--- | :--- | :--- |
| 实时状态 | `debugPanel.avatar.status` | 展开 | 状态与感知、语音对话摘要、手势与热状态、能耗与在场 |
| 对话与事件注入 | `debugPanel.avatar.conversation` | 折叠 | 对话事件注入、口型电平/模拟说话、assistantCue、打开对话调试面板 |
| 形象实验室 | `debugPanel.avatar.avatarLab` | 折叠 | 表情预设、表情幅值微调、动作、52 个表情系数、全部归零 |
| 测试与导出 | `debugPanel.avatar.testExport` | 折叠 | 镜像检测、稳定性压测、录制感知、指标 CSV |
| 系统能力 | `debugPanel.avatar.system` | 折叠 | `NavigationLink("能力探测") { DiagnosticsView() }` |

- **分组内部信息架构契约**：
  - 保留原小节标题作为组内二级标题（`.font(.subheadline.weight(.semibold))`），并用 `Divider()` 分隔；不得把所有控件无标题地堆在一起。
  - 折叠态 summary 至少覆盖：对话连接/闸门、热状态/采样率、压测运行状态、当前动作/预设；无数据时显示 `—`。
  - “表情系数（52）”作为形象实验室内部的独立可折叠子区块，默认折叠，避免展开形象实验室时仍被 52 个滑杆淹没。
  - 所有现有按钮、Toggle、Slider、ShareLink 的 selector 和副作用保持原样；仅做布局搬移，不改数值范围、默认值和禁用条件。

#### 5.4 `ConversationDebugPanel` 功能分组

- **位置**：`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
- **目标一级分组与初始状态**：

| 分组 | storageKey 前缀 | 默认 | 归入现有内容 |
| :--- | :--- | :--- | :--- |
| 运行状态 | `debugPanel.conversation.status` | 展开 | 状态与隐私、连接控制、自我介绍问候（DEBUG）、对话保存（DEBUG） |
| 调参与闸门 | `debugPanel.conversation.tuning` | 折叠 | 闸门与回声、打断与停口令、视线软闸门与静音、预置短句与垫场 |
| 指标与轮次 | `debugPanel.conversation.metrics` | 展开 | 延迟指标、最近对话轮次 |
| 临时诊断 | `debugPanel.conversation.temporary` | 折叠 | TTS 网络探针（DEBUG，保留“临时诊断”语义） |

- **行为契约**：现有 `#if DEBUG` 内容在 Release 中仍不编译显示；非 DEBUG 内容不因重组新增/删除。
- **兼容性约束**：`metricKeys`、`savedTurnsSection`、轮次明细 DisclosureGroup 行为不改；只调整外层组织结构。

#### 5.5 设置页能力探测移除

- 删除 `SettingsView.swift:51-55` 的 `Section("诊断")`。
- 能力探测唯一入口变为调试面板“系统能力”分组。
- `DiagnosticsView` 继续通过 `@Environment(AppComposition.self)` 获取 composition；隐藏 fullScreenCover 内的 `NavigationStack` 必须继承同一 environment，不得新建另一个 `AppComposition()`。

### 6. 原子化施工步骤（自底向上）

- **Step 1：新增通用折叠组件**
  - 改动文件：`App/MiniMate/Screens/Debug/DebugCollapsibleSection.swift`
  - 改动要点：实现 §5.1；用固定 preview 验证展开/折叠标题、摘要与内容布局。
  - 最小验证命令：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
- **Step 2：重组 `AvatarDebugPanel`**
  - 改动文件：`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：按 §5.3 搬迁现有 Section；先抽出组内二级标题样式的小 helper，禁止重写业务 selector。
  - 最小验证命令：同 Step 1。
- **Step 3：重组 `ConversationDebugPanel`**
  - 改动文件：`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - 改动要点：按 §5.4 搬迁现有 Section；保留全部 `#if DEBUG` 边界。
  - 最小验证命令：同 Step 1，并额外执行 Release 编译确认 `#if DEBUG` 分支无误。
- **Step 4：入口编译差异与 Settings 隐藏入口**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`, `App/MiniMate/Screens/SettingsView.swift`
  - 改动要点：Debug 保留浮动按钮；Release 隐藏；`SettingsView(debugScene:)`；新增版本行三击 + fullScreenCover + 关闭按钮 + `setDebugPanelPresented` 同步。
  - 最小验证命令：Debug/Release 两种 configuration 均编译。
- **Step 5：迁移能力探测入口**
  - 改动文件：`App/MiniMate/Screens/SettingsView.swift`, `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：删除设置页诊断 Section；调试面板“系统能力”内增加 `NavigationLink` 到既有 `DiagnosticsView`。
  - 最小验证命令：Debug/Release 编译；真机或模拟器手动进入能力探测并确认“开始探测”可点。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试/检查 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| Debug 模拟器编译 | 兼容回归 | Debug configuration | 编译成功；右下角直接入口代码仍在 `#if DEBUG` 分支。 |
| Release 模拟器编译 | 兼容回归 | Release configuration | 编译成功；右下角直接入口不渲染；DEBUG-only 区块仍不参与 Release。 |
| 手动 UI 验收：分组 | 正例 | 打开调试面板 | 首屏只显示 5 个一级功能分组；“实时状态”默认展开；其他默认折叠或按上次持久化状态恢复。 |
| 手动 UI 验收：折叠持久化 | 正例 | 展开“形象实验室”后退出去再进/重启 App | 展开状态保持；52 个表情系数仍默认折叠。 |
| 手动 UI 验收：Release 隐藏入口 | 正例 | Release 构建，设置页三击版本行 | 全屏调试面板出现；内部可进入“对话调试面板”和“能力探测”；关闭后回到设置页。 |
| 手动 UI 验收：状态同步 | 边界 | 隐藏入口打开/关闭调试面板 | `setDebugPanelPresented` 被同步；能耗诊断在打开时刷新，关闭后恢复非面板路径（以日志/行为观察为准）。 |
| 手动 UI 验收：误触 | 异常反例 | Release 主界面右下角单击/滑动/普通长按 | 不出现任何调试入口或可见按钮。 |
| 手动 UI 验收：能力探测迁移 | 兼容回归 | 设置页与调试面板检查 | 设置页无“诊断/能力探测”；调试面板“系统能力”内可打开能力探测并开始探测。 |

#### 7.2 完整门禁命令清单

```bash
# 1. Package 纯逻辑回归（本任务不直接改 Package，但作为全仓门禁）
cd Packages/MiniMateKit && swift test

# 2. App Debug 模拟器无签名编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' \
  -configuration Debug build CODE_SIGNING_ALLOWED=NO

# 3. App Release 模拟器无签名编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' \
  -configuration Release build CODE_SIGNING_ALLOWED=NO

# 4. 仓库状态检查
git status
```

### 8. 项目附加产出要求

- 若实施中入口结构或调试面板职责发生最终变化，需要同步 `docs/CODEBASE_MAP.md` 第 2 节“核心交互页”描述。
- `docs/HANDOFF_LEDGER.md` 是否更新：本任务完成后若有 Release 隐藏入口使用方式或 DEBUG-only 限制需要承接，按项目收口规则补一条简短记录。
- 不更新 `docs/tech-selection.md`：本任务不推翻选型结论。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：组内二级标题文案、图标、摘要顺序、局部 helper 命名、DisclosureGroup 内边距与 divider 样式（不改变功能归属和操作行为）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现 `fullScreenCover` 内 `NavigationLink` 无法进入二级页面或 environment 丢失；
  2. 发现 `setDebugPanelPresented` 在进入/退出对话调试子页时错误翻转；
  3. 需要改动 `AvatarScene` 生产逻辑、Package 模块或 `#if DEBUG` 边界；
  4. 需要修改文件改动表之外的文件；
  5. 需要重写既有测试断言或引入第三方依赖；
  6. Release 编译出现仅 Release 暴露的符号可见性问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 实施通道：主会话直出（SWE-2.1 Medium）；复审通道：独立只读 reviewer 子代理（SWE-2.1 High 档位画像）。
- Round 1 阻断项 2 个：① 普通 List 中 `Section(isExpanded:)` 无默认可点控件，默认折叠内容不可达；② 设置页隐藏入口打开的是进入设置后已停止感知/对话的 scene。
- Round 1 修复：分组 header 改为显式整行 Button + chevron 控制展开；fullScreenCover 持久根增加打开时启动感知/对话、关闭时停止感知/对话的生命周期桥接，并显式传递 `composition` environment。
- Round 2 结果：通过，阻断项=0；复审确认 `Section(isExpanded:)` + 显式 Button 是满足行为契约的等价实现，未判定必须改回 DisclosureGroup。
- Round 2 留存非阻断建议：隐藏入口关闭时的对话停止依赖 unstructured `Task`，后续可提供显式同步停止 seam；收口阶段同步 `CODEBASE_MAP.md` / `HANDOFF_LEDGER.md`。
- 最终门禁实测：App Debug 模拟器编译 BUILD SUCCEEDED；App Release 模拟器编译 BUILD SUCCEEDED；`cd Packages/MiniMateKit && swift test` exit 0（最后一个 test target 汇总为 77 tests / 11 suites passed）；`git diff --check` 无输出。
- Round 3（用户真机验收后追加改进）：「对话保存」中记忆事实/摘要列表、各表记录数与已保存轮次全部迁入默认折叠的「记忆明细」DisclosureGroup（`@AppStorage` 持久化），直接显示止于计数诊断行；「保存失败/读取失败」错误提示保持直接可见；独立复审零阻断，Debug/Release 编译与 `swift test --skip-build` 均由审查员独立复跑 exit 0。
- 收口：用户真机验收通过；`docs/CODEBASE_MAP.md` 与 `docs/HANDOFF_LEDGER.md` 已同步更新。
