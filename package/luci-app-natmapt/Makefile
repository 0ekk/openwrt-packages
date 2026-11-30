# SPDX-License-Identifier: Apache-2.0
#
# Copyright (C) 2023-2026 muink <https://github.com/muink>
#
# Fork of https://github.com/muink/luci-app-natmapt (1b023f9), see docs/natmapt.md.

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-natmapt
# Upstream versions are <year>.<day of year>.<seconds>: stay above the one this replaces.
PKG_VERSION:=26.334
PKG_RELEASE:=1
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-natmapt
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI page for NATMap
  DEPENDS:=+natmapt
  # The SDK has no luci and packages feeds, so these are plain runtime dependencies.
  EXTRA_DEPENDS:=luci-base (>=0), coreutils-timeout (>=0)
  PKGARCH:=all
endef

define Build/Compile
endef

define Package/luci-app-natmapt/install
	$(CP) ./files/* $(1)/
endef

define Package/luci-app-natmapt/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/rpcd reload
exit 0
endef

$(eval $(call BuildPackage,luci-app-natmapt))
