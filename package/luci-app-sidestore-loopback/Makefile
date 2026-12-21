# SPDX-License-Identifier: Apache-2.0
# Fork of https://github.com/taney/luci-app-sidestore-loopback (490c089, 1.0.0-r2). Only this
# Makefile is new: it sets SOURCE for the feed build and drops upstream's package scripts, which
# added the package's own files to /etc/sysupgrade.conf. The other files are unchanged.

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-sidestore-loopback
# Stay above upstream's release file 1.0.0-r2.
PKG_VERSION:=1.0.0
PKG_RELEASE:=3
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-sidestore-loopback
  SOURCE:=feeds/local/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI support for SideStore / LocalDevVPN Loopback
  URL:=https://github.com/taney/luci-app-sidestore-loopback
  # Runtime only, not built with the SDK. nftables is provided by nftables-json or nftables-nojson.
  EXTRA_DEPENDS:=luci-base (>=0), nftables (>=0)
  PKGARCH:=all
endef

define Package/luci-app-sidestore-loopback/conffiles
/etc/config/sidestore_loopback
endef

define Build/Compile
endef

define Package/luci-app-sidestore-loopback/install
	$(CP) ./files/* $(1)/
endef

define Package/luci-app-sidestore-loopback/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/rpcd reload
exit 0
endef

$(eval $(call BuildPackage,luci-app-sidestore-loopback))
