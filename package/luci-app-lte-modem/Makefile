include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-lte-modem
PKG_RELEASE:=2
PKG_LICENSE:=GPL-2.0

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-lte-modem
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LTE modem page and Telegram bot: status, SMS, airplane mode, AT commands
  # Runtime only, not built with the SDK.
  EXTRA_DEPENDS:=luci-base (>=0), rpcd-mod-ucode (>=0), ucode-mod-fs (>=0), ucode-mod-ubus (>=0), ucode-mod-uci (>=0), uqmi (>=0), sms-tool (>=0), coreutils-stty (>=0), curl (>=0)
  PKGARCH:=all
endef

define Package/luci-app-lte-modem/description
  LuCI pages and a Telegram bot for a QMI LTE modem such as the Quectel EC20: signal and registration, SMS
  (UCS-2, multipart), airplane mode, AT commands, WAN change notices and the public IPv4 and IPv6 addresses.
endef

define Package/luci-app-lte-modem/conffiles
/etc/config/lte-modem
endef

define Build/Compile
endef

define Package/luci-app-lte-modem/install
	$(INSTALL_DIR) $(1)/etc/config $(1)/etc/init.d $(1)/etc/hotplug.d/iface
	$(INSTALL_CONF) ./files/etc/config/lte-modem $(1)/etc/config/
	$(INSTALL_BIN) ./files/etc/init.d/lte-modem $(1)/etc/init.d/
	$(INSTALL_DATA) ./files/etc/hotplug.d/iface/95-lte-modem $(1)/etc/hotplug.d/iface/
	$(CP) ./files/usr ./files/www $(1)/
endef

define Package/luci-app-lte-modem/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	chmod 600 /etc/config/lte-modem
	/etc/init.d/rpcd reload
}
exit 0
endef

$(eval $(call BuildPackage,luci-app-lte-modem))
