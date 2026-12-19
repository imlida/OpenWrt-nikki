include $(TOPDIR)/rules.mk

PKG_NAME:=nikki
PKG_VERSION:=2026.12.12.1
PKG_RELEASE:=1

# The dashboard that the package ships, so that there is one where GitHub cannot be reached: the
# build of zashboard that brings no fonts along. PKG_HASH is the sha256sum of the file.
DASHBOARD_VERSION:=3.30.0
PKG_SOURCE:=zashboard-$(DASHBOARD_VERSION)-dist-no-fonts.zip
PKG_SOURCE_URL:=https://github.com/Zephyruso/zashboard/releases/download/v$(DASHBOARD_VERSION)
PKG_SOURCE_URL_FILE:=dist-no-fonts.zip
PKG_HASH:=ec794e7c4daf4c839ecbc0a1292fdaf7bc7a6e3e4a4ce284db2b32379145c278

PKG_LICENSE:=GPL3.0+
PKG_MAINTAINER:=Joseph Mory <morytyann@gmail.com>

PKGARCH:=all

include $(INCLUDE_DIR)/package.mk

define Package/nikki
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Transparent Proxy with Mihomo on OpenWrt.
  URL:=https://github.com/nikkinikki-org
  DEPENDS:=+ca-bundle +curl +yq firewall4 +ip-full +kmod-inet-diag +kmod-nft-socket +kmod-nft-tproxy +kmod-tun +kmod-dummy +mihomo
endef

define Package/nikki/conffiles
/etc/config/nikki
/etc/nikki/mixin.yaml
endef

define Package/nikki/install
	$(INSTALL_DIR) $(1)/etc/nikki
	$(INSTALL_DIR) $(1)/etc/nikki/ucode
	$(INSTALL_DIR) $(1)/etc/nikki/scripts
	$(INSTALL_DIR) $(1)/etc/nikki/nftables
	$(INSTALL_DIR) $(1)/etc/nikki/profiles
	$(INSTALL_DIR) $(1)/etc/nikki/subscriptions
	$(INSTALL_DIR) $(1)/etc/nikki/run
	$(INSTALL_DIR) $(1)/etc/nikki/run/providers
	$(INSTALL_DIR) $(1)/etc/nikki/run/providers/rule
	$(INSTALL_DIR) $(1)/etc/nikki/run/providers/proxy

	$(INSTALL_DATA) $(CURDIR)/files/mixin.yaml $(1)/etc/nikki/mixin.yaml

	$(INSTALL_DATA) $(CURDIR)/files/ucode/include.uc $(1)/etc/nikki/ucode/include.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/mixin.uc $(1)/etc/nikki/ucode/mixin.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/geodata.uc $(1)/etc/nikki/ucode/geodata.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/hijack.ut $(1)/etc/nikki/ucode/hijack.ut

	$(INSTALL_DIR) $(1)/etc/nikki/ucode/mcp
	$(INSTALL_DATA) $(CURDIR)/files/ucode/mcp/common.uc $(1)/etc/nikki/ucode/mcp/common.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/mcp/schema.uc $(1)/etc/nikki/ucode/mcp/schema.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/mcp/redact.uc $(1)/etc/nikki/ucode/mcp/redact.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/mcp/journal.uc $(1)/etc/nikki/ucode/mcp/journal.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/mcp/tools.uc $(1)/etc/nikki/ucode/mcp/tools.uc
	$(INSTALL_DATA) $(CURDIR)/files/ucode/mcp/server.uc $(1)/etc/nikki/ucode/mcp/server.uc

	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(CURDIR)/files/nikki-mcp $(1)/usr/bin/nikki-mcp

	$(INSTALL_DIR) $(1)/www/cgi-bin
	$(LN) /usr/bin/nikki-mcp $(1)/www/cgi-bin/nikki-mcp

	$(INSTALL_DATA) $(CURDIR)/files/scripts/include.sh $(1)/etc/nikki/scripts/include.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/firewall_include.sh $(1)/etc/nikki/scripts/firewall_include.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/debug.sh $(1)/etc/nikki/scripts/debug.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/watchdog.sh $(1)/etc/nikki/scripts/watchdog.sh
	$(INSTALL_BIN) $(CURDIR)/files/scripts/dashboard.sh $(1)/etc/nikki/scripts/dashboard.sh

	$(INSTALL_DIR) $(1)/usr/share/nikki/ui
	$(CP) $(PKG_BUILD_DIR)/dashboard/dist/. $(1)/usr/share/nikki/ui/
	$(INSTALL_DATA) $(CURDIR)/files/dashboard/LICENSE $(1)/usr/share/nikki/ui/LICENSE
	chmod -R u=rwX,go=rX $(1)/usr/share/nikki/ui

	$(INSTALL_DATA) $(CURDIR)/files/nftables/geoip_cn.nft $(1)/etc/nikki/nftables/geoip_cn.nft
	$(INSTALL_DATA) $(CURDIR)/files/nftables/geoip6_cn.nft $(1)/etc/nikki/nftables/geoip6_cn.nft

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) $(CURDIR)/files/nikki.conf $(1)/etc/config/nikki

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) $(CURDIR)/files/nikki.init $(1)/etc/init.d/nikki

	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) $(CURDIR)/files/uci-defaults/firewall.sh $(1)/etc/uci-defaults/99_firewall_nikki
	$(INSTALL_BIN) $(CURDIR)/files/uci-defaults/init.sh $(1)/etc/uci-defaults/99_init_nikki
	$(INSTALL_BIN) $(CURDIR)/files/uci-defaults/migrate.sh $(1)/etc/uci-defaults/99_migrate_nikki

	$(INSTALL_DIR) $(1)/etc/hotplug.d/net
	$(INSTALL_BIN) $(CURDIR)/files/nikki.hotplug.net $(1)/etc/hotplug.d/net/99-nikki

	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) $(CURDIR)/files/nikki.upgrade $(1)/lib/upgrade/keep.d/nikki
endef

define Package/nikki/postrm
#!/bin/sh
if [ -z $${IPKG_INSTROOT} ]; then
	uci -q batch <<-EOF > /dev/null
		del firewall.nikki
		commit firewall
	EOF
fi
endef

# the archive holds the dashboard in the directory "dist"
define Build/Prepare
	$(INSTALL_DIR) $(PKG_BUILD_DIR)/dashboard
	unzip -q -o $(DL_DIR)/$(PKG_SOURCE) -d $(PKG_BUILD_DIR)/dashboard
endef

define Build/Compile

endef

$(eval $(call BuildPackage,nikki))
