# agy CLI 账号切换

## 功能目标

在 Linux/WSL2 下，为 `agy` 提供本地多账号切换能力。账号 OAuth token、installation identity 和账号相关配置分别保存，切换时替换当前激活的一套私有文件；会话、brain、skills、hooks 等共享数据不复制、不删除。

切换或保存前如果检测到正在运行的 `agy`，命令直接拒绝执行，避免旧进程刷新 token 后覆盖刚切换的文件。

## 核心入口

日常入口是仓库根目录的可执行脚本 [`agys`](../../agys)，它转发到实现脚本 [`agyswitch`](../../agyswitch)。

| 命令 | 行为 |
| --- | --- |
| `agys save <name>` | 将当前 live 配置的私有项保存为账号快照，并设为当前账号 |
| `agys <name>` | 保存当前账号最新状态，再加载目标账号 |
| `agys list` | 列出可切换账号，并提示 `agys <name>` 用法 |
| `agys killall` | 终止所有检测到的 agy 进程 |
| `agys current` | 输出当前账号 |
| `agys run <name> [--] [args]` | 切换账号后启动 `agy` |

`agyswitch switch <name>`、`agyswitch <name>` 等旧写法继续兼容。

## 架构关系

这是单脚本实现，不增加额外服务层或持久化数据库。

```text
agys CLI（agyswitch 实现）
    ├─ process guard: ps 检查 agy
    ├─ killall: TERM → 等待 → 必要时 KILL
    ├─ lock: ~/.agy-accounts/.lock
    ├─ profiles: ~/.agy-accounts/<name>/ 私有文件快照
    └─ live: ~/.gemini/antigravity-cli/
           ├─ 私有项：按账号替换
           └─ 共享项：原地保留
```

## 数据流

保存：

```text
live 私有文件 → .save 临时目录 → 原子替换 ~/.agy-accounts/<name>
                                  → 更新 .current
```

切换：

```text
检查 agy 已退出 → 获取 flock → 刷新当前 profile
                → 复制目标 profile 到临时目录
                → 备份 live 私有项
                → 替换/清理私有项
                → 更新 .current
                → 成功清理临时目录；失败恢复备份
```

共享项不参与上述复制流程，因此当前的 `conversations/`、`brain/`、`skills/`、`hooks/` 等内容仍由 agy 直接使用同一份 live 数据。`agys list` 只读取 profile 目录并输出切换提示；`agys killall` 只处理 agy 进程，不修改账号文件。

## 关键数据结构

- `CONFIG_DIR`：默认 `~/.gemini/antigravity-cli/`，可由 `AGY_CONFIG_DIR` 覆盖。
- `STORE_DIR`：默认 `~/.agy-accounts/`，可由 `AGY_ACCOUNTS_DIR` 覆盖。
- `.current`：只保存一个账号名，使用临时文件加 `mv` 更新。
- `.lock`：由 Linux `flock` 持有的跨进程锁。
- `PRIVATE_ITEMS`：`installation_id`、`user_settings.pb`、`mcp_config.json`、`settings.json`、`settings.local.json`、`cli.log`、`updater`、`antigravity_state.pbtxt`、`jetski_state.pbtxt`、`antigravity-oauth-token`、`antigravity-oauth-token-unified`、`antigravity-oauth-token-unified-session`。
- 凭据作用域文件：`${XDG_CONFIG_HOME:-~/.config}/antigravity/credential-user-scope`，也随账号快照保存和切换。
- OAuth token 校验接受旧版 `antigravity-oauth-token` 或新版统一登录（agy 1.6+）的 `antigravity-oauth-token-unified`，任一文件非空即视为已登录。快照目录中同时保存 `credential-user-scope`。

不在 `PRIVATE_ITEMS` 中的文件不会被 profile 复制或清理；这保证共享 history/skills/hooks 不因切换而丢失。

## 外部依赖或 API

- Bash 5（脚本使用数组、动态文件描述符和 `set -Eeuo pipefail`）。
- Linux 用户态命令：`ps`、`flock`、`mktemp`、`cp`、`mv`、`rm`、`chmod`、`sort`。
- `agys` 启动转发依赖 `readlink`；`killall` 依赖 `kill` 和 `sleep`。
- `agy` CLI：仅由 `run` 子命令启动；默认从 PATH 查找，也可用 `AGY_COMMAND` 指定。
- Linux 下建议设置 `GEMINI_FORCE_FILE_STORAGE=true`，使 OAuth token 使用文件存储；旧版登录写入 `antigravity-oauth-token`，统一登录（agy 1.6+）写入 `antigravity-oauth-token-unified`。

## 异常路径

- 账号名不符合安全字符集，拒绝执行，防止路径穿越。
- 目标 profile 不存在，拒绝切换。
- `ps` 无法执行或发现 agy 进程，拒绝改变文件，并提示先执行 `agys killall`。
- `agys killall` 没有发现进程时直接提示；发现进程时按进程名精确匹配 `agy`，先发送 TERM，超时后发送 KILL，仍失败则打印 PID 供手工处理。
- 复制、替换或 `.current` 更新失败时，使用 live 备份恢复私有文件。
- 自动恢复也失败时，保留 `.live-backup.*` 目录并打印路径，便于手工恢复。
- `run` 会持有切换锁直到 `exec` 启动 agy，避免切换完成后、agy 启动前被另一个切换插入。
- `SIGTERM`、`SIGINT` 和 `SIGHUP` 会进入同一恢复路径；`SIGKILL`、断电等无法由 Bash 的进程内清理覆盖，若发生在替换期间需依据保留的备份手工恢复。
- 共享文件不会作为回滚对象，不会被脚本删除。

## 测试验证方式

执行：

```bash
bash tests/test_agyswitch.sh
```

集成测试使用临时 `HOME` 和伪造的 `ps`/`agy`/`kill`，覆盖：首次保存、`agys` 短命令入口、账号列表和切换提示、私有文件切换、旧私有目录清理、共享会话保留、切换前自动刷新当前快照、运行中 agy 拒绝、`killall`、`run` 的参数与文件存储环境变量、路径穿越拒绝、新旧 OAuth token 格式与凭据作用域切换。

## 变更记录

### 2026-12-20

- 支持 agy 1.6+ 统一登录的 `antigravity-oauth-token-unified` 与 `antigravity-oauth-token-unified-session`，可识别、保存和清理新旧两种 token 文件。
- 将账号相关的 `${XDG_CONFIG_HOME:-~/.config}/antigravity/credential-user-scope` 纳入快照与切换，避免切换后残留上一个账号的凭据作用域。

### 2026-09-10

- 初始实现 Linux/WSL2 的 `save`、`switch`、`current`、`list`、`run` CLI。
- 增加进程保护、文件锁、临时目录切换和失败恢复。
- 增加 `agys` 短命令入口、`killall` 和带切换提示的 `list` 输出。
