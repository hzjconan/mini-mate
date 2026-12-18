# 014 · 长对话整理与播放后收藏

- 状态：已实施，独立复审通过，用户已确认个人版验收。用户接受去掉对话轮数限制，按用户累计字数切批，超出时截断外发内容，尾段不转入下一批。补 Debug 滑块和意图注释，修复正常播放导致失效。
- 分工：同 Story 用户指定主会话实施和返工，独立只读复审。
- 基线：main @ ee941e8，起始树 79a34ae，含未提交的 5C、5D、独立主体修复。仅审本次增量。
- 红线：不访问私人配置、凭证、真实录音或日常库，不发真实请求。权限指令不能因截断失效。不提前勾选、更新地图台账、提交推送。

## 1–3. 目标和依据

旧草稿的 12 轮限制被沿用到含闲聊的完整会话。MMMemory/TreasureFinalBridge.swift:305 又把正常播放修改版本视为撤权。内存库已复现首音或播完后第一轮即失效。MMConversation/RealtimeTextConversationEngine.swift:5486 每 20 轮执行普通 rolling 时重建传输，正常重建需与断线区分。详见 014 计划与 S1。

## 4–6. 行为与施工

- MMCore 统一用户原话预算，默认 6000，Debug 500 至 12000、步长 500。AppComposition 与 ConversationDebugPanel 在对话保存区接入调节。Release 固定默认。用户原话按 Swift 字符计数，系统指令、助手和已知事实不算在用户字数内。
- MMConversation 的播放依赖和引擎在普通轮结束后复用 5B 系统切批。达到限制立即结束记忆批次，下一次新发言新开，不中断通话。普通 rolling、Final 和 MMMemory 的 TreasureFinalCollection、TreasureIndependent 在实际请求中共用受限输入，保留本地原文，无尾段重发。完整权限上下文优先，截断轮不能单独据以收藏，其他完整作品仍可提取。保留严格授权、真正断线失效和整批事务。
- TreasureFinalBridge、MemoryStore 及其百宝箱扩展核验已经成功提交的连续播放写入，保留实际库版本用于播放与事务。允许同一对话中因字数封口的批次完成，保护新批，确保管理变更和非预期写入仍会失效。MMCore/Treasure/TreasureCapabilities.swift 统一批次验证，旧隔离草稿及独立点名问句协议不变。
- 先同步 014 spec、plan、research、data-model、contracts、quickstart、tasks。按 Swift Testing 先红后绿，同步冷启动 13 轮旧断言，回归原有 5B/5C/5D。

## 7–9. 验证与边界

在 MMCoreTests、MMMemoryTests、MMConversationTests 验证上下限、13 轮和 20 轮、字数边界与超长单轮、完整原话和截断后的实际请求、冷启动、权限、真实内存库播放版本、非播放冲突、连续批次及离线/断线控制。运行 bash scripts/agent-check.sh test --filter 'Treasure|MemoryMaintenance|MemoryBatch|batchSize|batchRolling'、test、build-ios、build-ios --configuration Release 和 git diff --check。首次宽筛时两个手动时钟用例卡在等待，另以 test --filter 'p9ControlledCancellation|timeoutCancelsRequestChild' 单独复核，完整测试仍覆盖全部用例。新增发送对象、整批丢弃控制或放宽真实撤权均需停止相关分支。真机效果由用户联合验收。

## 复审闭环记录

用户指定主会话实施及返工，独立只读子会话标准档复审两轮。每轮前后工作树与暂存区指纹相符。

1. 首轮复审发现新批断线时未撤销旧批在途许可，以及末轮被过滤后截断提示误指前一件完整作品。还补充了排队时滑块调整的覆盖。先复现 11 处失败，再按原断言通过全部 11 个场景。代码注释记录了切批、原文保留、许可及版本保护的原因。
2. 第二轮通过。主会话和审查员独立验证手动时钟 2 项、专项 353 项、全包 1337 项，零跳过与已知问题。Debug 与 Release 模拟器构建均通过，既有警告 1 和 21。仅 Debug 产物有“每批用户原话上限”和配置键，两种构建都有截断路径。

没有调用真实模型或安装到真机。联合验收时按[长对话真机验证](../../specs/014-treasure-box/quickstart.md#长对话真机验证)检查。滑块值跨启动保留，已封口批次的较小上限只保留在当前进程。用户原话预算不限制助手、已知事实、系统提示或请求总次数。

## 个人版验收

2026-12-18 用户反馈测试通过，按个人版范围联合收口。正式质量门槛与集成验收另行跟踪。
