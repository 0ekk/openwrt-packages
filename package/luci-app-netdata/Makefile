# SPDX-License-Identifier: GPL-3.0-only
#
# Copyright (C) 2022-2025 muink <https://github.com/muink>
#
# Fork of https://github.com/muink/luci-app-netdata (a9e59b2).

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-netdata
# Upstream versions are <year>.<day of year>.<seconds>: stay above the one this replaces.
PKG_VERSION:=26.334
PKG_RELEASE:=1
PKG_LICENSE:=GPL-3.0-only
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-netdata
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI page for Netdata
  DEPENDS:=+netdata-ssl
  # Runtime only; openssl-util hashes the nginx password.
  EXTRA_DEPENDS:=luci-base (>=0), openssl-util (>=0)
  PKGARCH:=all
endef

define Build/Compile
endef

define Package/luci-app-netdata/install
	$(CP) ./files/* $(1)/
endef

define Package/luci-app-netdata/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/rpcd reload
exit 0
endef

$(eval $(call BuildPackage,luci-app-netdata))
