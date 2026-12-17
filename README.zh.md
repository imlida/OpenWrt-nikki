![GitHub License](https://img.shields.io/github/license/nikkinikki-org/OpenWrt-nikki?style=for-the-badge&logo=github) ![GitHub Tag](https://img.shields.io/github/v/release/nikkinikki-org/OpenWrt-nikki?style=for-the-badge&logo=github) ![GitHub Downloads (all assets, all releases)](https://img.shields.io/github/downloads/nikkinikki-org/OpenWrt-nikki/total?style=for-the-badge&logo=github) ![GitHub Repo stars](https://img.shields.io/github/stars/nikkinikki-org/OpenWrt-nikki?style=for-the-badge&logo=github) [![Telegram](https://img.shields.io/badge/Telegram-gray?style=for-the-badge&logo=telegram)](https://t.me/nikkinikki_org)

中文 | [English](README.md)

# Nikki

在 OpenWrt 上使用 Mihomo 进行透明代理。

## 环境要求

- OpenWrt >= 24.10
- Linux Kernel >= 5.13
- firewall4

## 功能

- 透明代理 (Redirect/TPROXY/TUN, IPv4 和/或 IPv6)
- 访问控制
- 配置文件混入
- 配置文件编辑器
- 定时重启
- 供 AI 助手使用的 MCP 服务

## 安装和更新

### A. 从软件源安装（推荐）

1. 添加源

```shell
# 只需运行一次
wget -O - https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/feed.sh | ash
```

2. 安装

```shell
# 你可以从 shell 执行命令安装或者从 LuCI 的`软件包`菜单安装
# for opkg
opkg install nikki
opkg install luci-app-nikki
opkg install luci-i18n-nikki-zh-cn
# for apk
apk add nikki
apk add luci-app-nikki
apk add luci-i18n-nikki-zh-cn
```

### B. 从发行版安装

```shell
wget -O - https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/install.sh | ash
```

## 卸载并重置

```shell
wget -O - https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/uninstall.sh | ash
```

## 如何使用

查看 [Wiki](https://github.com/nikkinikki-org/OpenWrt-nikki/wiki)

## MCP 服务（AI 助手）

Nikki 内置 [MCP](https://modelcontextprotocol.io) 服务，Claude Code、Cursor、VS Code 等 AI 助手可以通过它查看运行状态、读取日志并修改 Nikki 的配置。

### 通过 HTTP 连接

1. 在 LuCI 中打开 `服务 > Nikki > 插件配置 > MCP 配置`，勾选 `启用`，保留或生成 `令牌`，然后 `保存并应用`。
2. 在 AI 客户端中将页面上显示的端点添加为 Streamable HTTP 类型的 MCP 服务器，并设置请求头 `Authorization: Bearer <令牌>`。

```shell
# Claude Code
claude mcp add --transport http nikki http://192.168.1.1/cgi-bin/nikki-mcp --header "Authorization: Bearer <令牌>"
```

```json
{
  "mcpServers": {
    "nikki": {
      "type": "http",
      "url": "http://192.168.1.1/cgi-bin/nikki-mcp",
      "headers": { "Authorization": "Bearer <令牌>" }
    }
  }
}
```

### 通过 SSH 连接

无需启用任何选项，但 SSH 必须能够免密码登录（公钥认证）。在命令后加上 `--read-only` 可禁止修改。`MCP 配置` 中的其他设置在这里同样生效。

```shell
# Claude Code
claude mcp add nikki -- ssh root@192.168.1.1 /usr/bin/nikki-mcp
```

```json
{
  "mcpServers": {
    "nikki": {
      "command": "ssh",
      "args": ["root@192.168.1.1", "/usr/bin/nikki-mcp"]
    }
  }
}
```

### 工具

| 工具 | 说明 |
| --- | --- |
| `get_status` | 服务状态、版本、所选配置文件、核心 API、订阅用量、未确认的修改和最近日志 |
| `get_config` / `describe_config` | 读取配置 / 解释每个选项 |
| `set_options` / `add_section` / `delete_sections` / `move_section` | 修改配置，保存前会校验 |
| `service_control` | 先检查配置文件，再重载、重启、启动或停止服务 |
| `confirm_changes` / `revert_changes` | 保留目前为止的修改 / 撤销这些修改 |
| `read_log` | 读取插件日志或核心日志 |
| `list_files` / `read_file` / `write_file` / `edit_file` / `delete_file` | 管理配置文件、混入文件和规则/代理提供者文件 |
| `update_subscription` | 下载订阅 |
| `get_proxies` / `select_proxy` / `test_delay` / `mihomo_api` | 操作运行中的核心 |

修改会立即保存到 `/etc/config/nikki`，在 AI 助手重载服务后生效。

### 安全保护

- **应用前检查**：在重载、重启或启动之前，会先用核心测试由当前配置生成的配置文件。未通过检查的配置不会被应用，正在运行的服务保持不变。
- **确认或回滚**：AI 助手应用修改后，必须在 `确认超时`（默认 180 秒）内确认。否则配置、文件、代理选择和服务都会恢复到它第一个未确认修改之前的状态，因此即使某个修改切断了 AI 助手与路由器之间的连接，也会自动撤销。AI 助手也可以随时撤销自己尚未确认的修改。
- 回滚不会妨碍你自己的操作：如果你在此期间自己修改了配置（通过 LuCI 或 `uci`），回滚会被跳过；已保存但超过一小时仍未应用的修改不再撤销。回滚状态保存在内存中，重启路由器后修改会被保留。通过 `mihomo_api` 所做的修改不在回滚范围内。
- 被回滚替换掉的内容会保留在 `/var/run/nikki-mcp/replaced`，直到下一次确认或重启。

### 安全

- 令牌与 SSH 登录一样可以完全控制 Nikki：请妥善保管，不要将端点暴露到公网。
- HTTP 是明文传输。在不可信的网络中请使用 SSH 或 HTTPS。
- 启用 `只读` 后，AI 助手只能查看，不能修改。
- 除非勾选 `允许读取敏感信息`，否则敏感信息对 AI 助手隐藏：配置中的订阅链接和密码、配置文件与提供者文件中的凭据（显示为 `<hidden#3>` 这样的标记，AI 助手可以在保留它们的同时编辑其他内容，也可以替换它们）、核心 API 返回内容中的密钥，以及日志中 URL 除主机名以外的部分。这可以避免凭据进入对话，但它不是沙箱：拥有修改权限的 AI 助手仍可能把凭据发往别处（例如修改服务器地址），日志中的其他文本也会原样返回。对不信任的客户端请使用 `只读`。
- uhttpd 会在 60 秒后终止脚本，因此耗时较长的重启或订阅下载会在后台继续执行，AI 助手稍后再检查结果。

## 如何工作

1. 混入并更新配置文件。
2. 启动 Mihomo。
3. 设置定时重启。
4. 配置 IP 规则/路由。
5. 生成防火墙配置并应用。

注意上述步骤可能因配置而变动。

## 编译

```shell
# 添加源
echo "src-git nikki https://github.com/nikkinikki-org/OpenWrt-nikki.git;main" >> "feeds.conf.default"
# 更新并安装源
./scripts/feeds update -a
./scripts/feeds install -a
# 编译
make package/luci-app-nikki/compile
```

编译结果可以在`bin/packages/your_architecture/nikki`内找到。

## 依赖

- ca-bundle
- curl
- yq
- firewall4
- ip-full
- kmod-inet-diag
- kmod-nft-socket
- kmod-nft-tproxy
- kmod-tun
- kmod-dummy

## 贡献者

[![贡献者](https://contrib.rocks/image?repo=nikkinikki-org/OpenWrt-nikki)](https://github.com/nikkinikki-org/OpenWrt-nikki/graphs/contributors)

## 特别感谢

- [@ApoisL](https://github.com/apoiston)
- [@xishang0128](https://github.com/xishang0128)
