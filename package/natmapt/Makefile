# SPDX-License-Identifier: MIT
#
# Copyright (C) 2023-2026 Anya Lin <hukk1996@gmail.com>
#
# Fork of https://github.com/muink/openwrt-natmapt (20a3b03), see docs/natmapt.md.

include $(TOPDIR)/rules.mk

PKG_NAME:=natmapt
PKG_VERSION:=20261109
PKG_RELEASE:=2

PKG_SOURCE_SUBDIR:=natmap-$(PKG_VERSION)
PKG_SOURCE:=$(PKG_SOURCE_SUBDIR).tar.xz
PKG_SOURCE_URL:=https://github.com/heiher/natmap/releases/download/$(PKG_VERSION)
PKG_HASH:=1b34055b8df2b9bfd79d7fd519dedb6d1cca50e8bcf37b348e3c86760a718c88
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_SOURCE_SUBDIR)

PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=License

PKG_BUILD_FLAGS:=no-mips16
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

define Package/natmapt/Default
  SECTION:=net
  CATEGORY:=Network
  URL:=https://github.com/heiher/natmap
endef

define Package/natmapt
  $(call Package/natmapt/Default)
  TITLE:=TCP/UDP port mapping tool for full cone NAT
  DEPENDS:=+jsonfilter
  # The SDK has no packages feed, so curl is a plain runtime dependency.
  EXTRA_DEPENDS:=curl (>=0)
  PROVIDES:=natmap
endef

define Package/natmapt/conffiles
/etc/config/natmap
endef

MAKE_FLAGS += REV_ID="$(PKG_VERSION)"

# natmap-curl: the name that process based proxy rules match.
define Package/natmapt/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/usr/lib/natmap $(1)/etc/config $(1)/etc/init.d $(1)/etc/uci-defaults
	$(INSTALL_DIR) $(1)/etc/natmap/client $(1)/etc/natmap/notify $(1)/etc/natmap/ddns
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/natmap $(1)/usr/bin/
	$(LN) curl $(1)/usr/bin/natmap-curl
	$(INSTALL_BIN) ./files/natmap-update.sh $(1)/usr/lib/natmap/update.sh
	$(INSTALL_BIN) ./files/common.sh $(1)/usr/lib/natmap/common.sh
	$(INSTALL_CONF) ./files/natmap.config $(1)/etc/config/natmap
	$(INSTALL_BIN) ./files/natmap.init $(1)/etc/init.d/natmap
	$(INSTALL_BIN) ./files/natmap.defaults $(1)/etc/uci-defaults/97_natmap
	$(INSTALL_BIN) ./files/client/qBittorrent $(1)/etc/natmap/client/
	$(LN) qBittorrent $(1)/etc/natmap/client/qBittorrent-announce_port
	$(INSTALL_BIN) ./files/notify/ntfy $(1)/etc/natmap/notify/
	$(INSTALL_BIN) ./files/ddns/Cloudflare $(1)/etc/natmap/ddns/
endef

# Script <package>,<directory>,<file>
define Script
define Package/natmapt-$(1)
  $(call Package/natmapt/Default)
  TITLE:=NATMap $(2) script ($(3))
  DEPENDS:=+natmapt
  PKGARCH:=all
endef

define Package/natmapt-$(1)/install
	$$(INSTALL_DIR) $$(1)/etc/natmap/$(2)
	$$(INSTALL_BIN) ./files/$(2)/$(3) $$(1)/etc/natmap/$(2)/
endef
endef

$(eval $(call Script,client-script-transmission,client,Transmission))
$(eval $(call Script,client-script-deluge,client,Deluge))
$(eval $(call Script,notify-script-pushbullet,notify,Pushbullet))
$(eval $(call Script,notify-script-pushover,notify,Pushover))
$(eval $(call Script,notify-script-telegram,notify,Telegram))

define Package/natmapt-telegram-bot
  $(call Package/natmapt/Default)
  TITLE:=Manage NATMap items with a Telegram bot
  DEPENDS:=+natmapt
  # Runtime only; all of them are in the official base feed.
  EXTRA_DEPENDS:=ucode (>=0), ucode-mod-fs (>=0), ucode-mod-uci (>=0), ucode-mod-ubus (>=0), ucode-mod-uloop (>=0), ucode-mod-uclient (>=0), ca-bundle (>=0)
  PKGARCH:=all
endef

define Package/natmapt-telegram-bot/conffiles
/etc/config/natmap_bot
endef

define Package/natmapt-telegram-bot/install
	$(INSTALL_DIR) $(1)/usr/sbin $(1)/etc/config $(1)/etc/init.d
	$(INSTALL_BIN) ./files/bot/bot.uc $(1)/usr/sbin/natmap-bot
	$(INSTALL_CONF) ./files/bot/natmap_bot.config $(1)/etc/config/natmap_bot
	$(INSTALL_BIN) ./files/bot/natmap-bot.init $(1)/etc/init.d/natmap-bot
endef

$(eval $(call BuildPackage,natmapt))
$(eval $(call BuildPackage,natmapt-client-script-transmission))
$(eval $(call BuildPackage,natmapt-client-script-deluge))
$(eval $(call BuildPackage,natmapt-notify-script-pushbullet))
$(eval $(call BuildPackage,natmapt-notify-script-pushover))
$(eval $(call BuildPackage,natmapt-notify-script-telegram))
$(eval $(call BuildPackage,natmapt-telegram-bot))
