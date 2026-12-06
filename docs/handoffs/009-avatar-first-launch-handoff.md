# 009 / Avatar-first Launch 执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `0472d6c`
- **关键基线**：无特殊外部基线；本任务仅改 iOS SwiftUI App 层入口与形象页工具栏。
- **拍板决议摘要**：用户确认全按推荐项实施：1A push 打开设置页；2A 导航栏右上齿轮入口；3A 移除 M0 遗留计数器与 `-showAvatar` 特判。

> **红线声明**
> - 继承项目红线：API Key 只存 Keychain（App）或环境变量（`mm-probe`）；不得写入仓库、日志、测试夹具；开发 / Debug 期间严禁擅自读取用户配置的其他模型厂商任何信息。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选项目任务追踪项。
> - 不引入第三方依赖；不做形象渲染、语音对话、记忆、权限与签名能力面的顺手重构。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：让 App 冷启动后首屏直接显示可交互的小瓜形象页，不再要求先点首页「形象」；原首页「设置」入口保留为一个不破坏形象页观感的轻量入口。
- **选择理由**：用户已明确当前痛点与目标；前置依赖已核验，`AvatarScreen` 本身已负责加载形象、启动感知与对话，具备作为首屏根视图的条件。
- **摸底关键发现**：
  1. 当前首屏仍是 M0 占位首页：标题、计数器、「形象」按钮；「设置」在首页导航栏右上（`App/MiniMate/Screens/HomeView.swift:23-50`）。
  2. `AvatarScreen` 出现时会自动 `scene.configure`、启动感知与对话（`App/MiniMate/Screens/AvatarScreen.swift:1771-1777`），因此 avatar-first 不需要改对话引擎或感知模块。
  3. 形象页已有 inline 导航标题「小瓜」（`AvatarScreen.swift:1904-1905`），所以把「设置」压缩为导航栏齿轮图标是最小侵入方案；不需要新增悬浮控件，也避开顶部错误/状态胶囊区域。

### 2. 待用户拍板的决策清单

1. **设置页打开方式**
   - **1A（推荐）**：继续用 `NavigationStack` push 打开设置页。理由：与现有 `SettingsView` 内部的「记忆」「能力探测」二级导航天然兼容；离开形象页时会走既有 `handleScreenDisappear()` 停感知/停对话，返回后重启，从而使用户刚修改的语音/模型配置在返回时生效。
   - **1B**：改为 sheet 弹窗。观感更轻，但需要给 sheet 内再包 `NavigationStack`；形象页在背景保持运行，返回时不会自动重建对话，刚改完的配置不一定立即生效。*差量：若选 1B，需将下篇 §5.2、§6 Step 2、§7.1 改为 sheet 方案，并补充配置变更后的显式对话重启契约。*
2. **设置入口视觉形态**
   - **2A（推荐）**：在形象页现有 inline 导航栏右上放齿轮 SF Symbol（`gearshape`），无文字、保留无障碍标签「设置」。理由：利用已有导航栏，不遮挡小瓜主体，也不与右下角调试按钮、顶部状态胶囊争抢空间。
   - **2B**：隐藏导航栏并做右上角半透明悬浮齿轮。更沉浸，但会引入自定义安全区/遮挡处理，且可能与顶部错误胶囊重叠。*差量：若选 2B，需调整下篇 §5.2 与 §7 验收，将 toolbar 实现改为 `overlay(alignment: .topTrailing)`，并补充深浅色、错误胶囊同屏遮挡检查。*
3. **M0 遗留「本地计数器」**
   - **3A（推荐）**：随旧占位首页一起移除可见 UI 与 `-showAvatar` 特判。理由：该计数器只是 M0 重签验证工具且 T009/T010 已验收；avatar-first 后没有合适位置展示它，保留会破壊首屏沉浸感。UserDefaults 中旧值无需清除。
   - **3B**：把计数器迁移到「设置 > 诊断」或设置页底部。保留未来重签验证便利，但会给正式设置页增加开发调试噪音。*差量：若选 3B，需在下篇 §4.1 增加 `SettingsView.swift` 修改，并在 §5/§6/§7 补计数器迁移契约与验证。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `MiniMateApp.body` | `App/MiniMate/MiniMateApp.swift:7-12` | 组合根注入点；当前根视图是 `HomeView().environment(composition)`，本任务不改变组合根注入方式。 |
| `HomeView` | `App/MiniMate/Screens/HomeView.swift:4-56` | 当前 M0 占位首页；含 `@AppStorage("resignCheckCounter")`、`-showAvatar` DEBUG 特判、「形象」push 入口与导航栏「设置」文字入口。 |
| `AvatarScreen.body` | `App/MiniMate/Screens/AvatarScreen.swift:1757-1906` | 形象页主视图；内部已含 `RealityView`、背景、忽略安全区、启动/退出生命周期、顶部错误/测试胶囊、右下调试入口、底部语音状态与调试 overlay。 |
| `AvatarScreen` 启动生命周期 | `App/MiniMate/Screens/AvatarScreen.swift:1771-1777` | `.task` 中配置组合根并调用 `await scene.startPerception()`、`await scene.startConversation()`；avatar-first 直接复用，不得复制启动逻辑到 `HomeView` 或 `MiniMateApp`。 |
| `AvatarScreen` 退场生命周期 | `App/MiniMate/Screens/AvatarScreen.swift:1778-1780` 与 `591-599` | `.onDisappear` 调 `scene.handleScreenDisappear()`；非调试面板离场会停感知并移交停止对话。设置页 push 属于非调试面板离场，必须继续沿用该语义。 |
| 调试面板入口 | `App/MiniMate/Screens/AvatarScreen.swift:1853-1870` | 右下角圆形 `slider.horizontal.3`，使用 `@State isShowingDebugPanel` + `.navigationDestination(isPresented:)`；设置入口不得复用 `isDebugPanelPresented`，否则会导致推设置页时错误保持摄像头/对话运行。 |
| `SettingsView` | `App/MiniMate/Screens/SettingsView.swift:21-76` | 已是 `List` + `.navigationTitle("设置")`；内含 `MemoryView`、`DiagnosticsView` 的 `NavigationLink`，必须留在 `NavigationStack` 语境中 push 展示。 |
| `docs/CODEBASE_MAP.md` | `docs/CODEBASE_MAP.md:9-10` | 其中对 `HomeView`/`AvatarScreen`/`SettingsView` 的职责描述会在本任务后过时，收口前需同步。 |

#### 3.2 环境与第三方依赖实测陷阱
- **无新增第三方依赖**：本任务不触碰包依赖、供应商配置、密钥或音频引擎。
- **SwiftUI 导航生命周期陷阱**：push 子页面会触发底层形象页 `.onDisappear`；调试面板靠 `isDebugPanelPresented` 显式保活。设置页不得使用该保活开关，因为设置变更后返回需要重建对话以采用新配置。
- ** objectVersion 77 文件系统同步组**：若只修改既有 `HomeView.swift` / `AvatarScreen.swift`，无需手动改 Xcode project 文件。
- **沙盒内 `swift test` Clang Module Cache 权限**：如需在沙盒跑测试，按台账使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；常规本机终端可直接 `swift test`。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `App/MiniMate/Screens/HomeView.swift` | 修改 | 将 M0 占位首页改为 avatar-first 导航壳：`NavigationStack { AvatarScreen() }`；移除占位文案、计数器、「形象」按钮、旧「设置」文字入口与 `-showAvatar` DEBUG 特判。 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 微调 | 在既有 inline 导航栏右上新增齿轮设置入口，push `SettingsView()`；不改动 `AvatarScene` 业务逻辑、RealityKit 渲染、感知/对话启停顺序。 |
| `docs/CODEBASE_MAP.md` | 收口时同步 | 更新 `App/MiniMate/Screens/` 职责描述：`HomeView` 从 M0 占位首页变为 avatar-first 导航壳，设置入口位于形象页导航栏。 |
| `docs/HANDOFF_LEDGER.md` | 验收后收口同步 | 仅在本任务验收后按项目收口规则补一条近期关键契约变更；设计/实施阶段不改。 |

#### 4.2 明确不做清单（Non-Goals）
- 不修改 `MiniMateApp.swift`、`AppComposition.swift`、任何 `Packages/MiniMateKit` 源码或测试。
- 不修改 `SettingsView` 的页面结构、供应商编辑逻辑、记忆管理、能力探测逻辑。
- 不新增启动页、引导页、Tab、Home 指标页或新的导航架构。
- 不调整小瓜模型、相机构图、背景色、调试面板、语音状态胶囊、对话 overlay 的视觉与行为。
- 不清理 UserDefaults 中历史 `resignCheckCounter` 值；只是不再展示。
- 不改签名、capabilities、隐私权限文案、部署脚本或 `-offlineIntentCalibration` 调试参数。

### 5. 精确接口与行为契约

#### 5.1 `HomeView` avatar-first 导航壳
- **位置与精确签名**：`App/MiniMate/Screens/HomeView.swift` → 保持 `struct HomeView: View` 与 `var body: some View` 不变；不新增 public/internal 类型。
- **目标结构**：
  ```swift
  import SwiftUI

  struct HomeView: View {
      var body: some View {
          NavigationStack {
              AvatarScreen()
          }
      }
  }

  #Preview {
      HomeView()
  }
  ```
- **行为要求**：
  - App 冷启动首屏直接渲染 `AvatarScreen`；不得再出现「MiniMate」占位文案、本地计数器或「形象」按钮。
  - `-showAvatar` 不再是特殊路径；无论 DEBUG/RELEASE，首屏行为一致。
  - `MiniMateApp` 继续向 `HomeView` 注入 `composition`；不得在 `HomeView` 内重新创建 `AppComposition`。
- **兼容性约束**：`#Preview { HomeView() }` 保持可编译；预览无 `AppComposition` 时沿用 `AvatarScreen` 现有「未配置语音模型」降级，不得 crash。

#### 5.2 `AvatarScreen` 设置入口
- **位置**：`App/MiniMate/Screens/AvatarScreen.swift` 的 `body` 修饰链末尾，靠近既有 `.navigationTitle("小瓜")` / `.navigationBarTitleDisplayMode(.inline)`。
- **精确交互**：新增 toolbar 右上按钮：
  - 图标：`Image(systemName: "gearshape")`；
  - 无可见文字；
  - `.accessibilityLabel("设置")`；
  - 激活后 push 展示 `SettingsView()`。
- **推荐实现形态**（实施方应按此落地，除非 SwiftUI 编译器要求微调括号/label 结构）：
  ```swift
  .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
          NavigationLink {
              SettingsView()
          } label: {
              Image(systemName: "gearshape")
          }
          .accessibilityLabel("设置")
      }
  }
  ```
- **行为要求**：
  - 首屏导航标题仍为「小瓜」，右上齿轮是唯一新增常驻设置入口；不得再显示「设置」文字按钮。
  - 设置页 push 后，`AvatarScreen` 按既有 `.onDisappear` / `handleScreenDisappear()` 语义停止感知并移交停止对话；不得把设置页当作调试面板保活。
  - 从设置页返回后，既有 `.task` 生命周期应重新启动感知与对话；若实测返回后不恢复，必须立即停工上报，不得擅自重构 `AvatarScene` 生命周期。
  - 右下角调试入口、底部语音状态胶囊、顶部错误胶囊与动作循环胶囊行为不变。
- **兼容性约束**：不引入 `@State isShowingSettings`，除非编译或导航实测证明 `NavigationLink` toolbar 方案不可用；如需引入，属于契约冲突，先上报。

### 6. 原子化施工步骤（自底向上）

- **Step 1：收敛 `HomeView` 为 avatar-first 导航壳**
  - 改动文件：`App/MiniMate/Screens/HomeView.swift`
  - 改动要点：删除 `Foundation` import、`@AppStorage` 计数器、DEBUG `-showAvatar` 分支、`home` 私有计算属性及全部占位控件；保留一个直接包含 `AvatarScreen()` 的 `NavigationStack`；保留 `#Preview`。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
      -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```
- **Step 2：在形象页导航栏接入齿轮设置入口**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`
  - 改动要点：按 §5.2 在 `.navigationTitle("小瓜")` 附近追加 `.toolbar`；不得移动/删除既有调试面板 `.navigationDestination(isPresented:)`，不得改 `scene.setDebugPanelPresented` 语义。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
      -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```
- **Step 3：人工/UI 冒烟与文档地图同步准备**
  - 改动文件：先只验证，不改业务文件；确认后再改 `docs/CODEBASE_MAP.md`。
  - 改动要点：按 §7.1 真机/模拟器矩阵核对；确认后仅更新 `docs/CODEBASE_MAP.md` 中 `App/MiniMate/Screens/` 行内对 `HomeView` 与设置入口的描述。
  - 最小验证命令：同 Step 2 编译命令，另补 Release：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
      -destination 'generic/platform=iOS Simulator' -configuration Release build CODE_SIGNING_ALLOWED=NO
    ```

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标测试/检查 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| 编译验证 | 正例 | Debug iOS Simulator generic 构建 | `BUILD SUCCEEDED`；无 SwiftUI toolbar/NavigationLink 编译错误。 |
| 编译验证 | 兼容回归 | Release iOS Simulator generic 构建 | `BUILD SUCCEEDED`；无 `-showAvatar` 残留引用、无 `counter` 残留引用。 |
| 源码静态检查 | 兼容回归 | 搜索旧入口符号 | `HomeView.swift` 中不存在 `resignCheckCounter`、`NavigationLink("形象")`、`-showAvatar`、`本地计数器`。 |
| 真机/模拟器冒烟 | 正例 | 冷启动 App | 首屏直接看到小瓜，无需点任何按钮；页面标题为「小瓜」；无旧占位首页闪现为常驻界面。 |
| 真机/模拟器冒烟 | 正例 | 设置入口 | 右上仅有齿轮图标；点按后 push 到标题为「设置」的页面；「记忆」「能力探测」入口仍可见。 |
| 真机冒烟 | 交互回归 | 返回形象页 | 从设置返回后小瓜仍渲染；感知/对话按现有状态恢复；右下调试按钮仍可进入并返回。 |
| 真机冒烟 | 配置回归 | 修改或切换 Active 配置后返回 | 返回形象页后对话重新初始化并采用返回时生效的配置；不得继续沿用离场前旧会话。 |
| 真机/模拟器冒烟 | 视觉回归 | 浅色/深色模式 | 齿轮在导航栏内可点且不遮挡小瓜主体、顶部错误胶囊、右下调试按钮。 |

#### 7.2 完整门禁命令清单
```bash
# 1. 包内全量测试（本任务不改包代码，但作为回归门禁）
cd Packages/MiniMateKit && swift test

# 2. Debug App 模拟器编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 3. Release App 模拟器编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' -configuration Release build CODE_SIGNING_ALLOWED=NO

# 4. 旧首页符号残留检查（应无输出）
grep -nE 'resignCheckCounter|NavigationLink\("形象"|showAvatar|本地计数器' App/MiniMate/Screens/HomeView.swift

# 5. 仓库状态检查
git status
```

### 8. 项目附加产出要求
- 验收前同步 `docs/CODEBASE_MAP.md` 的 `App/MiniMate/Screens/` 职责行，明确：`HomeView` 是 avatar-first 导航壳，设置入口在形象页导航栏齿轮。
- 用户明确验收后，按项目收口规则同步 `docs/HANDOFF_LEDGER.md` 近期关键契约变更；未验收前不勾选任务、不提交、不推送。

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：SwiftUI modifier 顺序、`ToolbarItem` 内部 label 换行/格式、Preview 格式微调（不改变对外契约与行为）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. `NavigationLink` 放在 toolbar 中无法编译或无法 push；
  2. 从设置页返回后 `.task` 不重启感知/对话，或对话仍沿用旧配置；
  3. 需要修改文件改动表之外的业务文件；
  4. 需要改 `AvatarScene` 生命周期、对话引擎、感知源或设置页内部逻辑；
  5. 实测发现齿轮与既有顶部/底部 overlay 发生明显遮挡。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->

### Round 1（轻量档，独立只读 reviewer 子代理）
- 实现通道：隔离写权限 implementer 子代理（SWE 系列；因主会话曾直出起草执行单，按 task-implement 阈值隔离施工）。
- 复审通道：独立只读 reviewer 子代理，轻量档；复审前快照 `T_CUR=d4e59be7ff15463805a421775acdaf219a3e91e9`，复审后重算一致，确认零修改。
- 结果：阻断项 0，非阻断建议仅「真机/模拟器冒烟矩阵需用户验收」；无返工轮次。
- 复审要点：`NavigationStack`/toolbar/`NavigationLink` 接线符合执行单；调试面板状态与 `isDebugPanelPresented` 语义未受影响；旧首页符号无残留；未提前收口/提交。
- 最终门禁：包内 Swift Testing 全量 8 个测试目标合计 549 tests / 61 suites passed；Debug 与 Release iOS Simulator generic 构建均 `BUILD SUCCEEDED`；旧符号 grep 无输出。
