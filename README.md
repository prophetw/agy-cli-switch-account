# agys

Linux/WSL2 下用于切换 Antigravity CLI（`agy`）账号的轻量 Bash 工具，日常入口是更短的 `agys`。

它把账号私有状态保存到 `~/.agy-accounts/<账号名>/`，切换时只替换账号相关文件；会话、skills、hooks 等共享内容留在 `~/.gemini/antigravity-cli/` 原处。切换和保存前会检查 agy 进程，并用文件锁与失败恢复避免半切换状态。

## 安装

```bash
chmod +x agys agyswitch
mkdir -p ~/.local/bin
ln -sf "$(pwd)/agys" ~/.local/bin/agys
export PATH="$HOME/.local/bin:$PATH"
export GEMINI_FORCE_FILE_STORAGE=true
```

`agyswitch` 仍可直接运行，作为兼容入口。

## 使用

先退出所有 agy 进程，在当前配置中完成登录，然后保存快照：

```bash
agys save a
# 使用 agy 自己的登录流程切换到另一个账号，完成后退出 agy
agys save b
```

之后可以切换或查看状态：

```bash
agys list                # 展示可切换账号和提示
agys a                   # 切换到 a
agys b                   # 切换到 b
agys current
agys killall             # 终止所有 agy 进程
agys run b               # 切换后启动 agy
```

`run` 默认执行 PATH 中的 `agy`，并自动带上 `GEMINI_FORCE_FILE_STORAGE=true`。可以用 `AGY_COMMAND=/path/to/agy` 指定其他可执行文件；测试或特殊安装也可以用 `AGY_CONFIG_DIR`、`AGY_ACCOUNTS_DIR` 覆盖默认目录。

如果切换时检测到 agy 进程，命令会提示先执行 `agys killall`。`killall` 会先发送正常终止信号，等待后仍未退出的进程再发送强制终止信号。

账号快照包含 `antigravity-oauth-token`（旧版登录）或 `antigravity-oauth-token-unified` / `antigravity-oauth-token-unified-session`（agy 1.6+ 统一登录）、`~/.config/antigravity/credential-user-scope`、`installation_id`、`settings.json`、`updater` 等私有项。OAuth token 以文件形式保存在本机，工具只设置目录 `0700` 和 token `0600`，不提供加密存储。

## 测试

```bash
bash tests/test_agyswitch.sh
```

详细的功能边界和数据流见 [功能文档](docs/features/agy-cli-account-switch.md)。
