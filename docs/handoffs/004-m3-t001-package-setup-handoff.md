# 004 M3 · T001 记忆模块与对话资源工程准备执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `bdbde63`，起草前工作树干净
- **关键基线**：`Packages/MiniMateKit` 使用 Swift tools 6.2，最低 iOS 26 / macOS 26。本机为 Apple Swift 6.4、Xcode 27.0（27A266a）。
- **拍板决议摘要**：用户确认 1A，本次同步声明 MMMemory library product。

遵守项目宪章和根目录 `AGENTS.md`。设计阶段仅写本执行单。实施与验证使用本地包和随包资源；用户配置的其他模型厂商信息（含名称）、密钥、个人语音样本均在读取范围之外。需要读取厂商配置时，须逐次说明原因并取得明确同意。用户确认验收后方可勾选任务、提交和推送。

## 上篇 · 用户决策

### 1. 目标与前置条件

本次只交付 004 Phase 1 的 **T001**。包内能够编译和导入 `MMMemory`，SwiftPM 能识别其测试 target；构建后能从 `MMConversation` 自己的资源包按文件名读到两份合法 JSON。

用户选择 004 后，从独立可验的工程准备开始。003 已在 `bdbde63` 完成收口，台账见 `docs/HANDOFF_LEDGER.md:45`；003 T056–T058 标为已选路线下不适用。004 的 plan 已通过 Constitution Check（`plan.md:31–43`）。T001 的前置条件已满足。004 T025 负责离线意图内容，T036 负责预置短句内容；T002 权限文案、T003 容器接线另行交付。

### 2. 待拍板决策

1. **何时将记忆模块公开为 SwiftPM library product？**
   - **1A（推荐）**：T001 同时声明 `MMMemory` library product 与同名 target。这样后续 App 接线可直接引用该产品，符合现有 App 依赖业务模块的方式。
   - **1B**：T001 只建 target，推迟到首次 App 接线时增加 product。下篇差量为删去 §4–§7 的 library product 声明与断言，§8 向 App 接线任务交接补 product 的责任。

## 下篇 · 施工图（按 1A）

### 3. 现状与约束

| 仓库锚点 | 对实施的影响 |
| --- | --- |
| `specs/004-m3-memory-offline/tasks.md:15`、`:19`、`:85`、`:112` | `Kit/` 指 `Packages/MiniMateKit/`。两份 JSON 归属 `Sources/MMConversation/Resources/`。 |
| `Packages/MiniMateKit/Package.swift:11`、`:22`、`:44` | products、targets、test targets 分开声明。当前包里没有记忆产品、target 或对应目录。 |
| `Packages/MiniMateKit/Package.swift:30`、`:50` | 生产 target 已有 `.process("Resources")`，测试 target 另有 `.copy("Fixtures")`。新增 JSON 只需放入生产目录。 |
| `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:92` | 现有代码从 `Bundle.module` 根目录按名称读取资源。测试自己的 `Bundle.module` 会指向测试资源包。 |
| `specs/004-m3-memory-offline/data-model.md:87`、`:96`、`:105` | 短句清单需要整数字段 `catalogVersion`。两类条目的业务字段已定义，文档未规定空集合的外层 JSON 结构，采用 §5 的形式。 |
| `App/MiniMate.xcodeproj/project.pbxproj:412`、`docs/CODEBASE_MAP.md:28` | App 通过 package product 引用业务库；地图仍将 `MMMemory` 列作规划项。 |

全仓已跟踪的 Swift 源码、测试、工程和脚本未命中 `import MMMemory`、`MMMemoryTests` 或两份新资源名。没有需要迁移的调用方或 mock。macOS 上已定位现有 `MiniMateKit_MMConversation.bundle`，其中的 `persona.md` 可作资源归属的对照。构建路径由 SwiftPM 给出，验收命令通过 Foundation 定位文件，不硬编码包内目录。

### 4. 文件改动表

下表以 `Packages/MiniMateKit/` 为根，仅列实施阶段文件。

| 文件 | 操作 | 内容 |
| --- | --- | --- |
| `Package.swift` | 修改 | 新增一个 library product、一个 library target、一个 test target。 |
| `Sources/MMMemory/MMMemory.swift` | 新增 | 一行模块说明注释，提供 SwiftPM 可发现的 Swift 源文件。 |
| `Tests/MMMemoryTests/ModuleImport.swift` | 新增 | 唯一语句为 `import MMMemory`。编译这份测试源即验证测试 target 可以导入模块。 |
| `Sources/MMConversation/Resources/preset-phrases.json` | 新增 | 版本为 0 的空短句清单。 |
| `Sources/MMConversation/Resources/offline-intents.json` | 新增 | 空意图数组。 |

**范围边界**。App 工程、Info.plist、组合根、SwiftData 模型和存储属于后续任务。T001 不发布业务类型、资源读取 API 或测试夹具，不填意图、短句、音频或示例数据。保持现有部署版本、target 依赖、链接选项和资源规则。

### 5. 包与资源契约

- 在 `products` 加 `.library(name: "MMMemory", targets: ["MMMemory"])`，在 `targets` 加 `.target(name: "MMMemory")` 和 `.testTarget(name: "MMMemoryTests", dependencies: ["MMMemory"])`。默认路径对应 §4 两个新目录。记忆模块暂时没有需要导入的模块，后续首次使用业务类型时再增加直接依赖。
- 两个新 target 各有一份纳入版本控制的 `.swift` 文件。无需空目录标记、占位 public 类型或永真测试；第一批行为测试在 T004/T005 按测试先行加入。
- `preset-phrases.json` 的 JSON 值为 `{"catalogVersion": 0, "phrases": []}`，`offline-intents.json` 的值为 `[]`。使用 UTF-8。版本 0 用于工程空清单，正式短句与首版内容版本在 T036 落定。上述空集断言用于本次验收，后续应允许正常填充条目。
- 构建出的生产资源包应能按 `preset-phrases` / `offline-intents` 和扩展名 `json` 查到相应文件。缺失、重名导致的打包错误、JSON 解析失败或内容不符均使验收失败。

### 6. 施工顺序

1. 同步加入两份 Swift 源与 manifest 中的三项声明，使包在一轮编辑后立即可解析。在包目录运行 `swift package describe --type json`，按 §7 核对产品、target 类型和测试依赖。
2. 将 §5 两个 JSON 值分别写入对应的生产资源文件。在包目录运行 §7 的两条 `jq -e` 检查。保留 manifest 原有整目录规则。
3. 构建测试、运行原有测试并打开刚生成的生产资源包。以 §7 中的命令和断言为准。

### 7. 验收矩阵与命令

| 场景 | 必须取得的证据 |
| --- | --- |
| 包发现与导入 | `MMMemory` 产品只含同名 library target，target 无直接依赖。`MMMemoryTests` 类型为 test，直接依赖恰为 `MMMemory`。`--build-tests` 成功能证明测试源中的导入可编译。 |
| 空集合边界 | 源资源可独立解析；短句为版本 0、空数组的对象，意图为空数组。 |
| 打包与错误检出 | 从同次构建的 `MiniMateKit_MMConversation.bundle` 根按名称定位两份资源，与源文件逐字节一致。缺文件、进了测试 bundle、格式错误或多出业务条目，至少一条检查返回非零。 |
| 兼容回归 | 原包 `swift test` 成功，App 的通用 iOS Simulator 无签名构建成功。此任务无设备行为或联网验收项。 |

从仓库根在同一个 shell 执行。使用临时目录做干净构建，避免误认旧产物。`jq` 仅用于本机验收。沙盒内 Clang / Swift 缓存设置沿用 `docs/HANDOFF_LEDGER.md:21`。

```bash
set -euo pipefail
gate_dir="$(mktemp -d /tmp/minimate-t001.XXXXXX)"
export CLANG_MODULE_CACHE_PATH="$gate_dir/clang-cache"
export SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE="$gate_dir/swift-cache"

(
  cd Packages/MiniMateKit
  swift package --disable-sandbox --scratch-path "$gate_dir/spm" describe --type json > "$gate_dir/package.json"
  jq -e '
    ([.products[] | select(.name == "MMMemory") | [.targets, .type.library]] == [[["MMMemory"], ["automatic"]]]) and
    ([.targets[] | select(.name == "MMMemory") | [.type, (.target_dependencies // [])]] == [["library", []]]) and
    ([.targets[] | select(.name == "MMMemoryTests") | [.type, .target_dependencies]] == [["test", ["MMMemory"]]])
  ' "$gate_dir/package.json"

  resources=Sources/MMConversation/Resources
  jq -es '. == [{"catalogVersion": 0, "phrases": []}]' "$resources/preset-phrases.json"
  jq -es '. == [[]]' "$resources/offline-intents.json"

  swift build --disable-sandbox --scratch-path "$gate_dir/spm" --build-tests
  swift test --disable-sandbox --scratch-path "$gate_dir/spm" --skip-build
  bin_dir="$(swift build --disable-sandbox --scratch-path "$gate_dir/spm" --show-bin-path)"
  swift - "$bin_dir/MiniMateKit_MMConversation.bundle" "$resources" <<'SWIFT'
import Foundation
guard let bundle = Bundle(path: CommandLine.arguments[1]) else { fatalError("缺少 MMConversation 生产资源包") }
let sources = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
for name in ["preset-phrases", "offline-intents"] {
    guard let url = bundle.url(forResource: name, withExtension: "json") else { fatalError("缺少资源 " + name) }
    let source = sources.appendingPathComponent(name + ".json")
    let expected = try Data(contentsOf: source)
    let actual = try Data(contentsOf: url)
    guard actual == expected else { fatalError("入包内容不符 " + name) }
}
SWIFT
)

xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$gate_dir/App" \
  build CODE_SIGNING_ALLOWED=NO
git diff --check
git status --short
```

### 8. 复审与收口

实施完成后走 `task-review-loop`，记录包结构、测试、生产 bundle 实检和 App 构建结果。用户明确确认验收后，在 `specs/004-m3-memory-offline/tasks.md` 仅勾 T001，在 `docs/CODEBASE_MAP.md` 将 `MMMemory` 从规划项移入现有模块并标明当前只有包结构，在 `docs/HANDOFF_LEDGER.md` 交接空资源与 T025/T036 的分工。App 首次使用时需显式链接 `MMMemory` 产品。

### 9. 实施偏差处理

注释措辞、Swift 清单声明的邻接位置、JSON 缩进可由实施方决定。发现同名模块、资源或既有消费者，或发现必须修改 §4 之外的生产文件、调整业务契约、放宽隐私约束时，记录路径和复现证据后报回。构建环境异常先按台账验证缓存及本机工具链，再报告仍有影响的阻断。

## 复审闭环记录

第一轮独立复审通过，阻断项 0，建议 0。实施节点 gpt-6.2-astra（medium），复审节点 gpt-6.2-astra（high）。复核包结构、模块导入产物、两个源 JSON，以及 SwiftPM 和模拟器 App 生产资源包内文件的逐字节一致性。干净构建与全量 384 项测试通过，模拟器无签名构建通过（首次沙盒受限，获授权后重跑）。新增测试 target 通过编译验证导入，运行时用例 0。复审前后工作树指纹一致；日志含一条 manifest 缓存只读警告。用户已确认收口，T001、台账及代码地图已同步。
