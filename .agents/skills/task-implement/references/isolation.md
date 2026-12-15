# 仅主会话派发隔离实施时读

同一时间只允许一个写入者。按以下顺序选通道。

仅派一个独立写入节点 `implementer`（外部返工可用 `implementer-v2`）。目标按本次角色要求、项目偏好、默认同系列 Medium 选取。主会话等级或临时豁免不改变实施员目标。

- **Codex CLI**：使用原生子代理，明确请求独立上下文和目标思考等级。工具支持时传 `fork_turns="none"`、`reasoning_effort="medium"`（按实际目标替换），默认沿用模型。若工具不支持单独选档，使用已按目标设置 `model_reasoning_effort` 的自定义实施员。不要仅在 brief 里写 Medium 就假定切档成功。给实施员传核验脚本实际路径和目标等级，要求其在动工前核实自身等级。
- **swarm**：使用 `workspace="inherit"`，禁用 share/branch。显式传 model 前用 `swarm(action="models")` 查精确名。系列不明先省略 model 启动，立即用 status 核实再空闲切换，禁止猜测。
- **其他工具**：用满足目标档位的独立写权限子代理，不传跨系列粗粒度别名。

无法隔离或满足指定模型时停报限制，不得自行改为主会话实施。

brief 列明以下内容，主会话不必加载实施员协议。

- [实施员协议](./implementer-protocol.md)实际路径，要求遵守，禁止回读 SKILL.md。
- 定稿执行单路径，或独立需求、允许改动范围与门禁命令。外审返工附原意见。
- 全部项目红线、已知地图路径、禁止提前收口和破坏性 Git 操作。
- 仅向 @coordinator 发 [done] 或 [blocked]，不直连审查员或另派节点。
