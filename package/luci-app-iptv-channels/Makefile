# SPDX-License-Identifier: MIT
# Local fork of jiang7177/sciptv-channels, luci-app-iptv-channels v1.2.5.

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-iptv-channels
PKG_VERSION:=1.2.5
PKG_RELEASE:=3
PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-iptv-channels
  SOURCE:=feeds/local/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=IPTV channel and XMLTV guide updates for LuCI
  URL:=https://github.com/jiang7177/sciptv-channels
  EXTRA_DEPENDS:=luci-base (>=0), rpcd-mod-file (>=0), python3-light (>=0), python3-xml (>=0), python3-openssl (>=0), ca-bundle (>=0)
  PKGARCH:=all
endef

define Package/luci-app-iptv-channels/conffiles
/etc/config/iptv-channels
endef

define Build/Compile
endef

define Package/luci-app-iptv-channels/install
	$(INSTALL_DIR) $(1)/etc/config $(1)/etc/init.d $(1)/usr/share/iptv-channels
	$(INSTALL_CONF) ./files/etc/config/iptv-channels $(1)/etc/config/
	$(INSTALL_BIN) ./files/etc/init.d/iptv-channels $(1)/etc/init.d/
	$(CP) ./files/www $(1)/
	$(CP) ./files/usr/share/luci ./files/usr/share/rpcd $(1)/usr/share/
	$(INSTALL_DATA) ./LICENSE ./files/usr/share/iptv-channels/iptv_channels.py $(1)/usr/share/iptv-channels/
endef

define Package/luci-app-iptv-channels/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	if ! uci -q get iptv-channels.feeds >/dev/null; then
		uci set iptv-channels.feeds=feeds
		uci set iptv-channels.feeds.enabled=0
		uci commit iptv-channels
	fi
	chmod 600 /etc/config/iptv-channels
	mkdir -p /etc/iptv-channels/input
	chmod 700 /etc/iptv-channels/input
	/etc/init.d/rpcd reload
	/etc/init.d/iptv-channels enable
	/etc/init.d/iptv-channels start
}
exit 0
endef

$(eval $(call BuildPackage,luci-app-iptv-channels))
