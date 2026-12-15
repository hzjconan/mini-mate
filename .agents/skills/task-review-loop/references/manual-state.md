# 无 Bash 时的核验

主会话在仓根记录 HEAD、`git -c core.quotePath=false status --porcelain -uall` 与 `git diff --cached --binary | git hash-object --stdin`。务必核验每条命令成功，PowerShell 等环境保持字节流不变。

- 能建树时在仓外系统临时目录复制 `git rev-parse --git-path index` 指向的真实索引（不存在则从空开始）。仅对子进程设置 GIT_INDEX_FILE 指向临时索引，依次运行 `git add -A`、`git write-tree` 得 T_CUR。用 try/finally 恢复环境并清理临时目录。
- 只能只读时再对未暂存 `git diff --binary` 取哈希，并记录 `git ls-files --others --exclude-standard` 的每条路径、类型及内容哈希。普通文件用 git hash-object，不跟随符号链接，链接比较目标文本。

审前审后使用同一方法，结果逐项一致才可采纳。无法完整核验时说明缺口，禁止判通过。
