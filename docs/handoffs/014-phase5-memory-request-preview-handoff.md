# 014 · 整理请求和模型响应预览

- 状态：已实施，两轮复审通过，用户已确认个人版验收。用户要求在对话调试面板查看每次整理链路的完整请求和模型响应，便于排查多轮多件时的“已整理，证据不符”。
- 同 Story 用户指定主会话实施和返工，独立只读复审。基线 main @ ee941e8，工作树 bdb67bc，保留已完成待验收的 5C、5D、主体修复和长对话整理。
- 红线：仅个人 Debug 前台显式开启时本地内存查看，不读取真实库、厂商配置或凭据，不访问真实服务。不得落盘、写日志、进通用诊断、CSV 或备份。不开启额外模型请求。验收前不勾任务、不改台账、不提交推送。

## 1–3. 范围与依据

MMMemory/MemoryMaintenance.swift:250 的 rolling 和 final 按实际执行分批。原请求已按字数截断，首次 final 可能带评分，解析失败会重试。TreasureFinalCollection.swift:275 在普通事务后执行独立提取及每件 K。TreasureIndependent.swift:207 解析失败、引文非唯一、顺序异常等共用证据不符。只解释现有行为，不修改判定、授权和发送时序。

## 4–6. 契约与步骤

- MMCore 加入 Debug 专用内存预览，按整理批次和实际请求标识关联，最新十批。普通请求及重试、独立作品提取、各件主体依次可查。清空或关闭后，迟到响应不能恢复内容。查询、点播、歌曲与音频不进入。
- MMConversation/Text 的文本适配器只在本轮启用的预览作用域内提供请求和响应正文，含 HTTP 状态。独立展示 system、user、格式与模型实际 content。排除请求头、URL、鉴权及推理过程，隐藏密钥。异常只报固定类别，不展示任意异常描述。
- MMMemory 维护器和 Final 许可串联同一次整理；记录首个未通过的作品编号、字段、轮号和原因。App/MiniMate/AppComposition.swift、MiniMateApp.swift 与 Screens/Debug 下 ConversationDebugPanel 及预览视图装配开关、展开查看及清空。默认关闭；退后台、删除、清空、撤销或重载服务时清理。Release 不含预览代码。
- 按 014 规格、计划、研究、数据模型、存储契约、quickstart、tasks 同步范围。先用合成输入、替身响应复现缺口，再接线。

## 7–9. 验收边界

- MMCoreTests 验证关闭、清空回包与有界保留。MMMemoryTests 检查混合批次、重试、失败定位、截断、K 绑定及真实请求数不变。MMConversationTests 用替身 HTTP 核对成功、协议错误和脱敏。
- 运行 bash scripts/agent-check.sh 的 test --filter 'MemoryRequestPreview|TreasureFinalCollection|TextLLMProvider'、test、build-ios 和 build-ios --configuration Release，并查产物、git diff --check。真机按 quickstart 复现，测试不得读取私人数据。
- 不回补此前未记录的批次。任何需要读取私有配置、扩大外发或改变业务判断的改动需另行确认。

## 复审闭环记录

同 Story 主会话实施与返工，独立只读子会话标准档复审两轮。各轮状态及工作树前后相符。

1. 首轮发现外层错误回包、删除与撤销清理、提案数与字段错误定位三项缺口。七个合成反例和三个接线检查先失败后通过。改为只展示有效模型内容和数字用量，补齐禁讲记录删除、取消收藏及撤权时的清理，并标明数量、引用及截断原因。
2. 第二轮通过。主会话及独立复跑各通过专项 56 项、全包 1344 项，零跳过和已知问题。Debug 和 Release 模拟器构建均通过，原有警告计数 1 和 21。Release 产物不含预览类型和入口。独立专项首次在既有文本服务测试中停滞，原样重跑通过，原因未确认。

本次未跑真实模型或真机。按[真机步骤](../../specs/014-treasure-box/quickstart.md#整理链路预览)复现，旧批次不补录。

## 个人版验收

2026-12-18 用户反馈测试通过，按个人版范围联合收口。多轮混合分享曾出现“已整理，证据不符”，同例重测通过，原因未确认，按用户意见暂缓排查。正式质量门槛与集成验收另行跟踪。
