![GitHub License](https://img.shields.io/github/license/nikkinikki-org/OpenWrt-nikki?style=for-the-badge&logo=github) ![GitHub Tag](https://img.shields.io/github/v/release/nikkinikki-org/OpenWrt-nikki?style=for-the-badge&logo=github) ![GitHub Downloads (all assets, all releases)](https://img.shields.io/github/downloads/nikkinikki-org/OpenWrt-nikki/total?style=for-the-badge&logo=github) ![GitHub Repo stars](https://img.shields.io/github/stars/nikkinikki-org/OpenWrt-nikki?style=for-the-badge&logo=github) [![Telegram](https://img.shields.io/badge/Telegram-gray?style=for-the-badge&logo=telegram)](https://t.me/nikkinikki_org)

English | [中文](README.zh.md)

# Nikki

Transparent Proxy with Mihomo on OpenWrt.

## Prerequisites

- OpenWrt >= 24.10
- Linux Kernel >= 5.13
- firewall4

## Feature

- Transparent Proxy (Redirect/TPROXY/TUN, IPv4 and/or IPv6)
- Access Control
- Profile Mixin
- Profile Editor
- Scheduled Restart
- MCP Server for AI Assistants

## Install & Update

### A. Install From Feed (Recommended)

1. Add Feed

```shell
# only needs to be run once
wget -O - https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/feed.sh | ash
```

2. Install

```shell
# you can install from shell or `Software` menu in LuCI
# for opkg
opkg install nikki
opkg install luci-app-nikki
opkg install luci-i18n-nikki-zh-cn
# for apk
apk add nikki
apk add luci-app-nikki
apk add luci-i18n-nikki-zh-cn
```

### B. Install From Release

```shell
wget -O - https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/install.sh | ash
```

## Uninstall & Reset

```shell
wget -O - https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/uninstall.sh | ash
```

## How To Use

See [Wiki](https://github.com/nikkinikki-org/OpenWrt-nikki/wiki)

## MCP Server (AI Assistant)

Nikki ships an [MCP](https://modelcontextprotocol.io) server, so AI assistants such as Claude Code, Cursor or VS Code can check the status, read the logs and change the configuration of Nikki for you.

### Connect over HTTP

1. Open `Services > Nikki > App Config > MCP Config` in LuCI, check `Enable`, keep or generate a `Token`, then `Save & Apply`.
2. Add the endpoint shown there to your AI client as a streamable HTTP MCP server with the header `Authorization: Bearer <token>`.

```shell
# Claude Code
claude mcp add --transport http nikki http://192.168.1.1/cgi-bin/nikki-mcp --header "Authorization: Bearer <token>"
```

```json
{
  "mcpServers": {
    "nikki": {
      "type": "http",
      "url": "http://192.168.1.1/cgi-bin/nikki-mcp",
      "headers": { "Authorization": "Bearer <token>" }
    }
  }
}
```

### Connect over SSH

Nothing has to be enabled, but SSH must log in without a password prompt (public key authentication). Add `--read-only` to the command to forbid changes. The other settings of `MCP Config` apply here as well.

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

### Tools

| Tool | Description |
| --- | --- |
| `get_status` | Service state, versions, selected profile, core API, subscription usage, unconfirmed changes and recent logs |
| `get_config` / `describe_config` | Read the configuration / explain every option |
| `set_options` / `add_section` / `delete_sections` / `move_section` | Change the configuration, validated before saving |
| `service_control` | Check the profile, then reload, restart, start or stop the service |
| `confirm_changes` / `revert_changes` | Keep the changes made so far / undo them |
| `read_log` | Read the app or core log |
| `list_files` / `read_file` / `write_file` / `edit_file` / `delete_file` | Manage profiles, the mixin file and provider files |
| `update_subscription` | Download a subscription |
| `get_proxies` / `select_proxy` / `test_delay` / `mihomo_api` | Work with the running core |

Changes are saved to `/etc/config/nikki` at once and applied when the assistant reloads the service.

### Safety Net

- **Checked before applying**: before a reload, restart or start, the profile generated from the configuration is tested with the core. A configuration that fails is not applied and the running service is left alone.
- **Confirmed or rolled back**: once the assistant has applied its changes, it has to confirm them within the `Confirmation Timeout` (180 seconds by default). Otherwise the configuration, the files, the proxy selections and the service return to the state before its first unconfirmed change, so a change that cuts the connection between the assistant and the router undoes itself. The assistant can also undo its unconfirmed changes at any time.
- The rollback keeps out of your way: it is skipped when you changed the configuration yourself in the meantime (in LuCI or with `uci`), and changes that were saved but not applied for more than an hour are no longer undone. Its state lives in RAM, so a reboot keeps the changes. Changes made with `mihomo_api` are not covered.
- What a rollback replaced is kept in `/var/run/nikki-mcp/replaced` until the next confirmation or reboot.

### Security

- The token, like SSH access, allows full control over Nikki: keep it secret and never expose the endpoint to the internet.
- Plain HTTP is not encrypted. Prefer SSH or HTTPS on untrusted networks.
- Enable `Read Only` to let the assistant only look at things.
- Secrets stay hidden from the assistant unless you check `Allow Reading Secrets`: the subscription URLs and passwords of the configuration, the credentials in profiles and provider files (shown as markers such as `<hidden#3>`, which the assistant can keep while it edits around them, or replace), the secrets in answers of the core API, and everything but the host of the URLs in logs. This keeps your credentials out of the conversation, but it is not a sandbox: an assistant that may change the configuration could still send them elsewhere, for example by changing a server address, and other text in the logs is passed on as it is. Use `Read Only` for clients you do not trust.
- uhttpd stops scripts after 60 seconds, so a long restart or subscription download continues in the background and the assistant checks the result later.

## How does it work

1. Mixin and Update profile.
2. Run mihomo.
3. Set scheduled restart.
4. Set ip rule/route
5. Generate nftables and apply it.

Note that the steps above may change base on config.

## Compilation

```shell
# add feed
echo "src-git nikki https://github.com/nikkinikki-org/OpenWrt-nikki.git;main" >> "feeds.conf.default"
# update & install feeds
./scripts/feeds update -a
./scripts/feeds install -a
# make package
make package/luci-app-nikki/compile
```

The package files will be found under `bin/packages/your_architecture/nikki`.

## Dependencies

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

## Contributors

[![Contributors](https://contrib.rocks/image?repo=nikkinikki-org/OpenWrt-nikki)](https://github.com/nikkinikki-org/OpenWrt-nikki/graphs/contributors)

## Special Thanks

- [@ApoisL](https://github.com/apoiston)
- [@xishang0128](https://github.com/xishang0128)
