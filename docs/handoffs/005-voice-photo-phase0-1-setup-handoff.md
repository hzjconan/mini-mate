# 005 语音拍照首批工程准备执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `986d85bbcd2a`，起草前工作树干净
- **关键基线**：规格定稿提交 `5aef3f3`，Xcode 27.0（27A266a），Swift 6.4，项目部署目标 iOS 26 / macOS 26
- **拍板决议摘要**：用户确认 1A。首批核验 T000、T009，交付 T001–T003。T004 随 Phase 3 的 T017/T018 探针实施。

> 摄像头帧、照片、人脸框及口型数据必须留在端侧，照片只可按用户指令保存。开发和调试期间，对用户配置的其他模型厂商信息（包括厂商名称）的任何访问均须事先取得用户当次明确同意。设计阶段只写本执行单。用户明确确认验收后才更新任务勾选、提交或推送。

## 上篇

### 1. 任务目标与选择理由

首批核验 T000 已同步的上游契约与 T009 已有的共享类型，交付 T001–T003。完成后，`MMPhoto` 可在 SwiftPM 编译并由 App 链接，Debug 和 Release 的 App 产物均包含仅添加相册的用途说明、准确的摄像头文案和可解码的自制快门音效。

005 的规格及计划已定稿。002 US1–US4 已完成，首批前置条件齐备。T000 仍未勾选，但上游文档已有定稿提交。T009 的事件由 002 US5 交付，并有 `AvatarCueTests` 覆盖。两项按现状核验一次。规格索引仍标为 `Draft`，当前启动状态以批准的执行单和验收记录为准。

首批之后，Phase 2 交付可在 macOS 测试的拍照、口型与输出底座。Phase 3 按 `quickstart.md` 第一、二节在真机验证取帧、离屏快照、远距追踪和口型负载，回填 R1–R5、R9 冒烟、R10、R11。D1、D3 和 D12 的实测决策是后续依赖这些能力的实现门槛。

### 2. 待用户拍板的决策

1. **T004 的实施时点**
   - **1A（推荐）**。并入 T017/T018 的 Phase 3 探针批次。届时以取帧和口型调用所需的最小接口接入现有会话、串行队列和代际守卫。现有 `state` 的泛型参数为私有嵌套类型，提前改三处修饰符会扩大状态类型的访问范围，而且首批没有调用方验证新边界。
   - **1B**。按原清单在首批执行 T004。定稿时在 §4 加入 `ARKitPerceptionSource.swift`，在 §5–§7 列清为通过 Swift 访问控制所需的类型可见性调整、调用方核验与 iOS 编译检查，在 §8 将 T004 纳入当批验收。锁、队列、优先级与既有会话行为依旧按现有契约验收。

## 下篇

### 3. 现状锚点与环境

| 位置 | 核验与施工依据 |
| --- | --- |
| `specs/005-voice-photo/plan.md:39`、`:186`；`specs/005-voice-photo/tasks.md:21` | Constitution Check 与 Phase 0/1 任务。`5aef3f3` 已同步 T000 所列上游文件。 |
| `specs/002-m1-presence/tasks.md:111`、`:141`、`:145` | 002 US1–US4 已交付。US5 已实现并测试形象提示及共享事件。 |
| `Packages/MiniMateKit/Sources/MMCore/AssistantCommand.swift:2`、`AvatarCue.swift:2`、`PlaybackResult.swift:2`、`ConversationEvent.swift:25`（同目录） | 已有拍照指令、形象提示、播放结果与事件。`Packages/MiniMateKit/Tests/MMEmotionTests/AvatarCueTests.swift:32` 提供现有回归套件。 |
| `Packages/MiniMateKit/Package.swift:5`、`:11`、`:23`、`:47` | 包平台、产品、生产 target 和测试 target。`Sources/MMMemory/MMMemory.swift` 和 `Tests/MMMemoryTests/ModuleImport.swift`（相对包根）提供模块准备期的源文件与导入验证先例。 |
| `App/MiniMate.xcodeproj/project.pbxproj:9`、`:25`、`:34`、`:85`、`:291`、`:323`、`:417` | 包产品引用及链接、App 文件系统同步组、Debug/Release 生成的 Info.plist。已有权限说明仍称画面不会保存。 |
| `specs/005-voice-photo/research.md:87`；`Packages/MiniMateKit/Sources/MMAudio/AudioChunk.swift:16` | D10 要求自制随包音效。音频通道已有 24 kHz、单声道、16-bit PCM 格式。 |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:11`、`:17`、`:22`、`:52`、`:182`、`:273` | `state` 为 `OSAllocatedUnfairLock<MutableState>`，私有状态关联订阅项、会话包装和代理。会话生命周期由当前实现管理。全仓现有调用在 `AppComposition` 创建实例，`AvatarScreen` 使用公开接口，包测试使用协议和脚本源。 |
| `specs/002-m1-presence/contracts/perception-source.md:49`；`specs/008-always-on-power/contracts/presence-power.md:32` | Phase 3 交接约束。拍照期间保持在场档，禁止拍照调用方触发感知帧率重配。 |

SwiftPM target 需要至少一个 Swift 源文件。当前 App 的 `MiniMate` 同步组负责识别新资源，构建后以 `.app` 中的文件为准。`ARKitPerceptionSource` 受 `#if os(iOS)` 限制，macOS 测试无法覆盖其 iOS 分支。本机已核对 Xcode、Swift、`python3`、`afconvert`（支持 CAF `LEI16`）及 `afinfo`。构建、音频产物与真机行为均待实施验证。

### 4. 文件改动范围

| 路径 | 操作与职责 |
| --- | --- |
| `Packages/MiniMateKit/Package.swift` | 增加 `MMPhoto` library、生产 target、测试 target。 |
| `Packages/MiniMateKit/Sources/MMPhoto/MMPhoto.swift` | 新增模块说明文件，供 SwiftPM 编译源发现。 |
| `Packages/MiniMateKit/Tests/MMPhotoTests/ModuleImport.swift` | 新增编译验证源，内容为 `import MMPhoto`。 |
| `App/MiniMate.xcodeproj/project.pbxproj` | 为 App 链接本地 `MMPhoto` 产品，在两个 App 配置中设置相机与相册用途说明。 |
| `App/MiniMate/Resources/shutter.caf` | 新增程序生成的快门音效。 |

拍照协议与纯逻辑属于 Phase 2。ARKit、设备探针和渲染快照属于 Phase 3。触发、播放、权限请求、存相册和用户界面属于后续故事。其余 Swift 生产调用、权限键及签名设置沿用基线。

### 5. 接口与产物契约

#### 5.1 T000、T009 基线核验

- 002–004 的既有契约以 `plan.md` 的「对既有契约的修改」表为索引。逐项核验 002 `data-model.md`、EM-1–EM-5、P-6、T044a/T045，003 的 `<cmd>` 语法与 T-8–T-10、给模型的第 6 条、C-1–C-4、RH-1–RH-5、AF-1–AF-4，以及 004 PP-4、PP-5 和 `photo.*`。记录各条在当前版本的证据。`docs/tech-selection.md` 4.12 已说明自拍图像留在本地，取帧结论留待 US1 实测。
- 核对 `AssistantCommand` 的 raw values 为 `photo`、`photoReady`、`photoCancel`，`ConversationEvent` 已有 `.assistantCommand(AssistantCommand)`、`.assistantCue(AvatarCue)`、`.assistantCueEnded`，`PlaybackResult` 已有 `.completed` 与 `.stopped`。运行现有 `AvatarCueTests`。基线核验通过即记为复用已有交付。
- T023/T028–T030 亦有现存解析、回应暂缓和播放 API。将实现位置交给 Phase 4 对照行为与测试，再确认各任务的剩余差异。

#### 5.2 T001 模块与 App 链接

- SwiftPM 声明 `.library(name: "MMPhoto", targets: ["MMPhoto"])`、`.target(name: "MMPhoto", dependencies: ["MMCore", "MMPerception"])`，以及 `.testTarget(name: "MMPhotoTests", dependencies: ["MMPhoto"])`。模块说明文件写一行注释即可。测试 target 通过编译导入源验证，行为用例随 Phase 2 落地。
- 沿用 `MMMemory` 的链接方式，在现有本地 package reference 下新增一个 `XCSwiftPackageProductDependency` 和对应 `PBXBuildFile`，分别加入 MiniMate 的 `packageProductDependencies` 和 Frameworks phase。使用未占用的 24 位工程对象 ID。沿用 App 文件系统同步组收录新 CAF。

#### 5.3 T002 权限文案

Debug 与 Release 的目标 `MiniMate` 使用同样的精确值。相机说明保留面部表情与手势的用途，补充用户指令触发的保存行为。

| 生成的 Info.plist 键 | 值 |
| --- | --- |
| `NSCameraUsageDescription` | 用于追踪面部表情与手势，让形象看向你并回应你。只在你让它拍照时保存照片到相册，画面不会上传。 |
| `NSPhotoLibraryAddUsageDescription` | 用于将你让小瓜拍摄的照片添加到系统相册。 |

相册键采用 `INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription`。相册读取权限键 `NSPhotoLibraryUsageDescription` 在两个产物中应均不存在。

#### 5.4 T003 快门音效

交付 App 自带的 `shutter.caf`，CAF 容器，线性 PCM、24,000 Hz、单声道、16-bit，共 2,880 帧（120 ms）。波形用两个有短起音与指数衰减的脉冲生成，使用 `python3` 标准库 `wave` 写入临时 WAV，再用 `afconvert -f caff -d LEI16` 转为 CAF。实施时使用以下生成配方，源代码库产物为 CAF 文件。

```python
import math
import struct
import sys
import wave

sample_rate = 24_000
frame_count = 2_880

def pulse(time, frequency, decay):
    if time <= 0:
        return 0.0
    attack = min(1.0, time / 0.001)
    return attack * math.exp(-time / decay) * math.sin(2 * math.pi * frequency * time)

frames = bytearray()
for frame in range(frame_count):
    time = frame / sample_rate
    amplitude = 0.62 * pulse(time, 1750, 0.008)
    amplitude += 0.34 * pulse(time - 0.024, 1050, 0.012)
    tail = min(1.0, (frame_count - 1 - frame) / (0.008 * sample_rate))
    frames.extend(struct.pack("<h", round(32767 * amplitude * tail)))

with wave.open(sys.argv[1], "wb") as output:
    output.setparams((1, 2, sample_rate, 0, "NONE", "not compressed"))
    output.writeframes(frames)
```

Phase 4 的 `AudioFeedbackAdapter` 负责通过 `AudioIO` 用独立 turn 播放此资源。以真机回声消除路径验收听感与快门时序。

### 6. 施工步骤与验证

1. **核验基线**。依 §5.1 核对上游契约与类型，记录承接证据。运行 `swift test --package-path Packages/MiniMateKit --filter AvatarCueTests`，确认至少执行一项且全部通过。
2. **建立模块**。加入源文件、导入验证源与 manifest 声明，用 `swift build --package-path Packages/MiniMateKit --build-tests` 确认测试源可以导入模块。核对 `swift package --package-path Packages/MiniMateKit dump-package` 的目标图。
3. **链接 App 和设置权限文案**。依据 §5.2、§5.3 修改工程文件。运行 `plutil -lint App/MiniMate.xcodeproj/project.pbxproj`，再用 §7 的构建和产物检查确认实际生效。
4. **生成并检查音效**。用 `mktemp -d` 创建临时目录。将 §5.4 的 WAV 生成配方运行到该目录，转换到 `App/MiniMate/Resources/shutter.caf`，用 `afinfo` 核对源文件，再做 App 构建并比对包内文件。

### 7. 验收门禁

| 验证面 | 通过标准 |
| --- | --- |
| 规格与兼容 | T000 逐条有当前证据，T009 类型与事件值符合 §5.1，现有 `AvatarCueTests` 和全量包测试通过。 |
| 包图 | `MMPhoto` 唯一产品目标为同名 target，直接依赖恰为 `MMCore`、`MMPerception`，`MMPhotoTests` 是 test target 且直接依赖 `MMPhoto`。导入源成功编译。 |
| 两种 App 配置 | Debug、Release 均无签名构建通过。由构建生成的 Info.plist 中两个用途键和文案均精确匹配 §5.3，相册读取用途键缺失。 |
| 快门资源 | Debug、Release 包内各有一份 `shutter.caf`，与源文件逐字节相同。`afinfo` 可读取文件，格式和时长符合 §5.4。用 `afconvert -f WAVE -d LEI16` 解码到临时 WAV，再用 Python `wave` 校验通道、采样率、位深和 2,880 帧，且首尾样本为 0、峰值大于 0 且小于满幅。 |

```bash
swift package --package-path Packages/MiniMateKit dump-package
swift build --package-path Packages/MiniMateKit --build-tests
swift test --package-path Packages/MiniMateKit --filter AvatarCueTests
swift test --package-path Packages/MiniMateKit
plutil -lint App/MiniMate.xcodeproj/project.pbxproj
afinfo App/MiniMate/Resources/shutter.caf

photo_setup_build=$(mktemp -d /tmp/minimate-005-setup.XXXXXX)
for photo_setup_config in Debug Release; do
  xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
    -configuration "$photo_setup_config" -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$photo_setup_build" build CODE_SIGNING_ALLOWED=NO || exit 1
  photo_setup_app="$photo_setup_build/Build/Products/$photo_setup_config-iphonesimulator/MiniMate.app"
  plutil -extract NSCameraUsageDescription raw "$photo_setup_app/Info.plist" || exit 1
  plutil -extract NSPhotoLibraryAddUsageDescription raw "$photo_setup_app/Info.plist" || exit 1
  if plutil -extract NSPhotoLibraryUsageDescription raw "$photo_setup_app/Info.plist"; then exit 1; fi
  find "$photo_setup_app" -name shutter.caf -type f -print
done
git diff --check
git status --short
```

按上表比对每个 `plutil` 输出。每个 `find` 应只有一个命中，用 `cmp` 验证它与工作树资源一致。真机门禁按 Phase 3 的 `quickstart` 第一、二节和 Phase 4 的第三节执行，本批记录构建和资源证据。

### 8. 验收与交接

实施后运行 `task-review-loop`。用户明确确认验收后，在 005 `tasks.md` 勾选已核验的 T000、T009 和已交付的 T001–T003，T004 留给 Phase 3。`docs/CODEBASE_MAP.md` 将 `MMPhoto` 从规划项移到现有模块，标注 App 已链接及当前目标职责。`docs/HANDOFF_LEDGER.md` 记录验证结果、既有契约复用与 T004 的归属。`specs/README.md` 将 005 标为 `In Progress`，完整功能按原验收标准收口。

### 9. 实施偏差处理

实施方可自行选择工程对象 ID、局部说明措辞和临时工作目录。发现基线契约缺失、现有调用方或公开契约必须变更、门禁需改写既有测试预期，或必须扩大文件范围时，先记录具体路径与证据，再上报范围差异。权限文案、音频参数、模块依赖和锁的约束按本单执行。

## 复审闭环记录

- 第 1 轮标准档独立只读复审通过，阻断 0、建议 0。实施与复审各用一名独立子代理，继承会话模型，具体版本和推理档不可见。复审前后 HEAD、工作区和暂存区指纹一致。
- T000 核验通过。证据为 `5aef3f3`、002 `data-model.md:25`、EM-1–EM-5、P-6、T044a/T045，003 T-8–T-10 与 instructions 第 6 条、C-1–C-4、RH-1–RH-5、AF-1–AF-4，004 PP-4/PP-5 与 `photo.*`，以及选型文档 4.12。T009 复用 002 US5 已有类型和事件，`AvatarCueTests` 7/7 通过。
- T001 的 SwiftPM 包图与 `--build-tests` 通过。最终 `swift test --package-path Packages/MiniMateKit` 通过 730 项（80 suites）。复跑期间三个既有对话套件出现过间歇失败，失败用例与所测生产代码未改动。未修改的 HEAD 单次对照 99 项通过，未复现；最终普通全量再次通过。
- Debug 与 Release 无签名模拟器构建均退出 0。四份链接清单均含 `MMPhoto`。生成的权限文案逐字匹配，均无相册读取用途键。各 App 内一份 CAF，与源文件逐字节一致；解码为 24 kHz 单声道 Int16，2,880 帧全部与配方一致，首尾为零，峰值 17,928。
- 用户确认收口，已按 §8 更新任务状态、台账、地图和索引。T004 归入 Phase 3；取帧、快照、口型、快门听感和相册授权流程在对应故事真机验收。
