# Agent 验证日志按需读取

- 状态：已实施、复审通过，用户已验收
- 任务分工：自动选择，隔离实施、主会话复审
- Git 基线：main @ 862ab08，工作树干净。macOS，Swift 6.4、Xcode 27、Python 3.9。
- 拍板决议摘要：按用户确认的两层方案统一默认规则和脚本，先看摘要，异常再查局部日志。
- 红线：不访问用户模型厂商配置，不记录密钥，不引入依赖，不改产品、发布流程和技能。验收前不提交、推送、勾任务或改台账。

## 目标与契约

1. AGENTS.md 原 19–28 行直接运行长命令。改用下述入口，未覆盖的构建也要求双流落盘、逐步检索、保留退出码。正常约 300 tokens，首轮诊断约 1500 tokens。传路径和摘要，核对新增用例、跳过、预期失败、警告，完成追溯后清理。
2. 先写 scripts/tests/test_agent_check.py，再实现 bash scripts/agent-check.sh，可用 Python 3 标准库辅助。test 运行 MiniMateKit 全量或带 --filter，build-ios 运行无签名 MiniMate 模拟器构建，默认 Debug，支持 --configuration Release。保留原始参数边界，非法用法非零。
3. 每次在仓外生成独立私有临时日志，保存双流，输出路径、耗时、真实退出码、警告计数及测试计数原行、跳过和已知问题。长行及多条结果限量。失败保留原退出码，凭路径按需查行号和上下文。没有测试证据或零收集明确拦截，展示原退出码并用独立非零返回。不得因 XCTest 空套件误判有效 Swift Testing 结果。

## 验证与边界

- 模拟工具验证长输出及双流、参数、隔离、警告/跳过/已知问题、假成功、失败码和无签名配置。门禁为 bash -n scripts/agent-check.sh、python3 -B -m unittest discover -s scripts/tests、git diff --check。
- 实跑入口 test 和 build-ios，统计日志与摘要体积。异常只查必要片段，区分环境及既有失败。不改既有预期，不为本任务修产品。契约冲突或须越界时上报。

## 复审闭环记录

自动选择隔离实施、主会话标准档只读复审。第 1 轮通过，无阻断。以下脚本命令均从仓根执行。

1. AGENTS.md:18–49、scripts/agent-check.sh:9–37 → 两类入口保留参数边界，测试定位 MiniMateKit，模拟器 Debug / Release 关闭签名。
2. scripts/agent-check.sh:31–45、scripts/tests/test_agent_check.py:47–75 → Bash 与 Python 标准库，独立日志权限 0600，标准输出和错误均可追溯，长正文不回传。
3. scripts/agent-check.sh:65–97 → 10 批计数相加，忽略空 XCTest 对有效批次的干扰，零收集和缺证据非零。沙箱缓存受限时原码 1、74 透传，允许缓存写入后两项均通过。
4. python3 -B -m unittest discover -s scripts/tests → 25 项全过，含 7 项新增模拟测试，覆盖非法参数、重复批次、退出码 65、双流与配置。bash -n scripts/agent-check.sh 通过。
5. bash scripts/agent-check.sh test 和 build-ios → 复跑退出码均为 0。原始日志独立求和 1,128 项，跳过、已知问题、警告均为 0，Debug 构建成功。实施轮日志与摘要字节分别为 249037 → 339、14066 → 87。首次构建有 AppIntents 元数据提示，复跑未出现。
6. review-state.sh、git diff --check、git status --porcelain -uall → Git 对象库只读，前后 STATE 一致，HEAD 未变，仅本单、规则、脚本与测试，无暂存、临时产物或提前收口。
