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
- 定时更新订阅
- 内置面板（zashboard），无需下载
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

安装前会用软件源的签名校验这些软件包。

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
2. 在 AI 客户端中将页面上显示的端点添加为 Streamable HTTP 类型的 MCP 服务器，并设置请求头 `Authorization: Bearer <令牌>`。同一页面的 `客户端配置` 提供可直接复制的配置，`测试连接` 可以检查端点和令牌是否可用。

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

该端点是 uhttpd 的 CGI 脚本。如果 LuCI 运行在 nginx 上，请改用 SSH 连接。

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
- **重启路由器后同样有效**：倒计时期间，修改之前的状态也会保存在闪存中（`/etc/nikki/.mcp-rollback`）。如果路由器在修改被确认之前重启（例如某个修改切断了连接，你给路由器断电重启），开机后会恢复到这些修改之前的配置，只有代理选择不会恢复。
- 回滚不会妨碍你自己的操作：如果你在此期间自己修改了配置（通过 LuCI 或 `uci`），回滚会被跳过；已保存但超过一小时仍未应用的修改不再撤销。通过 `mihomo_api` 所做的修改不在回滚范围内，因此它不允许向核心加载其他配置文件，也不允许修改核心的端口、监听器和 TUN 设备。
- 被回滚替换掉的内容会保留在 `/var/run/nikki-mcp/replaced`，直到下一次确认或重启。

### 安全

- 令牌与 SSH 登录一样可以完全控制 Nikki：请妥善保管，不要将端点暴露到公网。
- HTTP 是明文传输。在不可信的网络中请使用 SSH 或 HTTPS。
- 启用 `只读` 后，AI 助手只能查看，不能修改。
- 除非勾选 `允许读取敏感信息`，否则敏感信息对 AI 助手隐藏：配置中的订阅链接和密码、配置文件与提供者文件中的凭据（显示为 `<hidden#3>` 这样的标记，AI 助手可以在保留它们的同时编辑其他内容，也可以替换它们）、核心 API 返回内容中的密钥，以及日志中 URL 除主机名以外的部分。这可以避免凭据进入对话，但它不是沙箱：拥有修改权限的 AI 助手仍可能把凭据发往别处（例如修改服务器地址），日志中的其他文本也会原样返回。对不信任的客户端请使用 `只读`。
- uhttpd 会在 60 秒后终止脚本，因此耗时较长的重启或订阅下载会在后台继续执行，AI 助手稍后再检查结果。

## 如何工作

1. 按需更新正在使用的订阅，并将 LuCI 中的选项混入配置文件。
2. 下载配置文件需要、但缺失或损坏的 GeoIP、GeoSite 和 ASN 数据库，见 [Geo 数据库](#geo-数据库)。
3. 启用 `检查配置文件` 时，用 Mihomo 测试配置文件。重载或重启时，如果新的配置文件无法生成或未通过测试，则不会使用它，正在运行的核心保持不变。
4. Mihomo 没有面板时放入软件包自带的面板，见 [面板](#面板)，然后启动 Mihomo。
5. 设置定时任务：定时重启、定时更新订阅和日志清理。
6. 配置 IP 规则/路由。
7. 生成防火墙配置并应用。
8. 监视核心：核心崩溃时 procd 会重新拉起它，但反复崩溃后 procd 会放弃。此时透明代理会被移除，网络在没有代理的情况下继续可用。

注意上述步骤可能因配置而变动。

### Geo 数据库

Mihomo 在读取配置文件时才下载缺少的数据库：只从 GitHub 下载，每个文件最长等待 90 秒，并且直接写入最终文件。在 GitHub 很慢或无法访问的网络中，启动会先卡住再失败，而只下载了一部分的文件会让下一次启动同样失败。因此 Nikki 会在运行 Mihomo 之前先准备好数据库：

- 找出配置文件会让 Mihomo 加载哪些数据库（规则、DNS 和嗅探器选项），并检查这些文件是否完整。
- 下载缺失或损坏的数据库。默认下载地址会先尝试 jsDelivr 的镜像，最后才是 GitHub；没有响应或速度慢的下载源会在数秒后放弃，只有在所有下载源都慢时才会使用较慢的下载源。在 `混入配置` > `GeoX 配置` 中自行设置的下载地址会原样使用。
- 只有下载完整并且确实是数据库的文件才会替换原文件。
- 如果数据库无法下载，启动会立即失败，日志会给出原因和处理办法：检查网络、更换下载地址或手动上传文件。开机启动时网络可能尚未就绪，因此会持续重试，最长两分钟。

### 面板

软件包在 `/usr/share/nikki/ui` 中自带 [zashboard](https://github.com/Zephyruso/zashboard) 面板，因此 `打开面板` 不依赖从 GitHub 下载。Mihomo 的 `UI 路径` 中没有面板时，它会以链接的形式放入其中：启动时会放入，除非 `UI 下载地址` 指定了另一个需要由 Mihomo 自行下载的面板；点击 `打开面板` 时则一定会放入。Mihomo 自己下载的面板（例如通过 `更新面板`）会取代这些链接并保留下来。

日志的 `定时清空` 会让超过大小上限的日志只保留较新的一半。`调试日志` 只读取信息：不会启动或停止服务，并会隐藏凭据、订阅地址和局域网设备的地址。它还会列出配置文件需要的 Geo 数据库、文件状态和下载来源。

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

编译结果可以在`bin/packages/your_architecture/nikki`内找到。编译 `nikki` 时会从 zashboard 的发布页下载软件包自带的面板，见 `nikki/Makefile` 中的 `DASHBOARD_VERSION`。

## 测试

`.github/tests/openwrt.sh` 在 OpenWrt 路由器上测试服务、LuCI 后端和 MCP 服务：各选项生成的配置文件和防火墙规则，启动、重载、重启及各种失败情况，Geo 数据库，面板，订阅，访问控制以及回滚。测试用到的 Geo 数据库和面板更新由它自己提供，因此这些测试都不需要访问外网。运行期间它会替换 Nikki 的配置，结束后恢复配置，原本在运行的服务也会重新启动。`.github/tests/docker.sh` 会在新建的容器中运行它，`test` 工作流也是这样做的：

```shell
sh .github/tests/docker.sh openwrt/rootfs:x86-64-24.10.8
```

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
