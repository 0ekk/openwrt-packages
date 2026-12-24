include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-mitmproxy
PKG_VERSION:=1.0.0
PKG_RELEASE:=3
PKG_LICENSE:=GPL-2.0

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-mitmproxy
  SOURCE:=feeds/local/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=HTTPS capture of chosen devices with mitmproxy
  # Runtime only, not built with the SDK.
  EXTRA_DEPENDS:=luci-base (>=0), mitmproxy (>=12.3), firewall4 (>=0), rpcd-mod-ucode (>=0), ucode-mod-fs (>=0), ucode-mod-ubus (>=0), ucode-mod-uci (>=0)
  PKGARCH:=all
endef

define Package/luci-app-mitmproxy/description
  Captures the HTTP and HTTPS traffic of chosen devices with mitmproxy and shows mitmweb in LuCI:
  time limit, saved captures, domain scope, automatic bypass of apps with pinned certificates, rules
  that change traffic, and capture of a remote phone over WireGuard.
endef

define Package/luci-app-mitmproxy/conffiles
/etc/config/mitmproxy
endef

define Build/Compile
endef

define Package/luci-app-mitmproxy/install
	$(CP) ./files/* $(1)/
	chmod 755 $(1)/etc/init.d/mitmproxy
endef

define Package/luci-app-mitmproxy/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/rpcd reload
exit 0
endef

define Package/luci-app-mitmproxy/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || rm -rf /usr/share/luci-app-mitmproxy/__pycache__
exit 0
endef

define Package/luci-app-mitmproxy/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/rpcd reload
exit 0
endef

$(eval $(call BuildPackage,luci-app-mitmproxy))
