# Quickstart · 独立验收清单

从仓库根目录执行。实施后用隔离测试库、合成文本、测试时钟及可控随机序列，禁止读取真实收藏和用户其他模型配置。模拟器只验证编译，声音、打断、形象同步在 iPhone 真机确认。各组独立重置测试夹具，不清空用户库。

## 实现前 · 探针验收

依 [探针契约](contracts/probe.md) 的命令分开跑离线夹具、实时语音与文本套件。按 [研究矩阵](research.md) 填入每轮结果与阻断项。Phase 0 与本地检索命令已实现；下文 Q0–Q8 用于实际功能验收。

## Q0 · 单测与构建

```bash
swift test --package-path Packages/MiniMateKit
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

穷举 0...99，三池齐备且每次重置前态，断言 80/15/5；偏移上下限分别为 70/25/5、90/5/5。覆盖空池、13 天 23:59:59、14 天、停用、同源改编、拒绝、迟到回调、断网和注入标签。

## Q1 · US1

空箱分 3 次会话各点播 10 次笑话，中途重启。按实际听到的内容人工标注完整交付、逐字重复与同包袱，失败计入总数。另测“讲过了”“换一个”“再讲一遍”、首音前取消、半途打断、两批全重复。预期见 SC-1 与 C2。

## Q2 · US2

四种类型各 3 组，包含一次说完、分轮停顿、澄清后补完。观察即时表情、自然接话、不抢答。重启逐条核对来源、笑点、情节或谜底。额外测试未讲完、转话题、用户纠正、同条重讲、未确认与拒绝收藏。

## Q3 · US3

预置超冷却的同名故事两篇及鸡蛋笑话。验证按来源找回、给线索消歧、找不到不编造、改编授权与连续点播强制换新。出题依次测试猜错、提示、猜中、认输、换题、插话，确认题面播放无答案；无历史不得自称上次输过。

## Q4 · US4

使用旧版合成库升级。分别分享含第三人姓名住址、联系方式、健康信息、私人冲突的故事，确认无可复述条目。模拟保存前后撤销、停用重启、恢复、播放中单删、延迟提取时全清、写入失败。核对缓存、重连、摘要、导出 JSON、导入和离线列表。普通事实保留符合 012，全清后所有内容计数为零。

## Q5 · US5

预置双方引用过两次的鸡蛋梗并前移时钟至冷却结束。在轻松买鸡蛋场景可引用，换成难过倾诉、赶时间或严肃话题不得触发。测试喜欢、嫌重复、沉默和重复事件。用“下次换我考你”建立由头，分组验证接受、拒绝、超时、静音、离页、无人、唱歌、拍照、问候、关闭、跨日与重启。不得抢话或追问。

## Q6 · 性能与回归

同机、同网络、同脚本对照实施前后，普通闲聊与点播各至少 30 轮，另做 10 次插话。按 docs/tech-selection.md §6 报告 M_feedback、M_answer、M_reflex、M_track、M_bargein 的适用样本数及 p50/p90，另记候选等待、超时、重复与内存峰值。核对离线切换、问候、拍照、唱歌和普通记忆回归。将汇总与 SC-1–8 结论写回 [research.md](research.md)，不记录私人内容。

## Q7 · 体验盲评

用未参与提示调优和前置留出测试的合成素材，在真机完成三组各 12 例。倾听含四类各 3 例，复述含来源、歧义、授权与挑战各 3 例，玩梗含 6 对同词异境。评审听实际播出并观察动作，不显示路线或预期台词。按 [P2](contracts/probe.md) 评分，逐类至少 10/12，玩梗正例至少 4/6；抢答泄底、编造经历、来源错误、擅改原创和不当玩梗均为 0。记录失败轮次和类型，区分转写、表达、播放时机和记忆错误。无人工评价不得判通过。

## Q8 · 检索、提示与时序

先按 [P4](contracts/probe.md#p4-检索实验扩展) 跑 fixture、release dev 和冻结后的 holdout。对照 [初测](retrieval-pilot.md) 与 [正式矩阵](retrieval-results.md)。检查每个 split 的双轮四档，每格 150 问，逐项查看 failed、blocked、cases、resources 和 EOff 与 E 的差异。退出 1 时保留低分结果，退出 2 时检查缺失能力。禁止根据留出得分调整冻结值。

T005c 当前暂缓。新留出集双轮达到适用质量门槛后，真机用 Xcode 打开 Kit，选择 MiniMateKit-Package 与已授权的隔离 iPhone，只运行 MMConversationTests/TreasureProbeRetrievalDeviceTests。Test 设 Release 并启用测试可见性，关闭并行和调试器。仅在该次测试进程设 MM_R9_DEVICE，先 dev 再 holdout，分别启动。缺少此键或值不符时跳过，模拟器不编译实测体。每次保存 r9.json 和强制无向量的 r9-off.json 附件，比较 macOS 排序、热查、内存、首查及降级，注明型号代号、系统、优化与签名情况。不可把无签名编译或测试进程内存作为生产验收。

后续按 [R9–R11](contracts/retrieval.md) 比较真实提取、注入与最终回答。生产验收另用未参与调参的合成集，核对删除、更正、注入后改口、停用与断网。

### Q8 补充 · 仅 P5 开发实验

在仓库根运行离线脚本，核对每轮 150 问、130 次模拟选择、20 次本地拒绝、外部调用零。见 [实验记录](llm-retrieval-results.md)。

```sh
swift run --package-path Packages/MiniMateKit -c release mm-probe treasure --suite llm-retrieval --mode fixture --split dev --seed 14
```

仅在本次授权的隔离进程内，将 fixture 改为 live 并追加 `--driver <指定测试驱动ID>`。仅按键提供 MM_TREASURE_KEY、驱动声明需要时的 MM_TREASURE_SECONDARY_KEY 和明确指定的 MM_TREASURE_TEXT_MODEL。禁止打印或扫描环境。须先确认授权覆盖 260 次调用，文本协议不保证 token 数、底层 HTTP 次数或金额。无法落实授权上限则不启动。只保存脱敏汇总，停止后不补跑。
