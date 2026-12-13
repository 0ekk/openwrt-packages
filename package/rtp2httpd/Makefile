# SPDX-License-Identifier: GPL-2.0-or-later
# Based on stackia/rtp2httpd openwrt-support, v3.17.2.

include $(TOPDIR)/rules.mk

PKG_NAME:=rtp2httpd
PKG_VERSION:=3.17.2
PKG_RELEASE:=2
PKG_LICENSE:=GPL-2.0-or-later
PKG_LICENSE_FILES:=LICENSE
PKG_SOURCE:=$(PKG_NAME)-v$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://codeload.github.com/stackia/rtp2httpd/tar.gz/v$(PKG_VERSION)?
PKG_HASH:=ce866091321a0d69dff7e8f7dda5d68be94e901659ed7d2ff4896029c8200ee6
PKG_BUILD_PARALLEL:=1
PKG_BUILD_FLAGS:=lto gc-sections

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/cmake.mk

export RELEASE_VERSION:=$(PKG_VERSION)
R2H_SUPPORT:=$(PKG_BUILD_DIR)/openwrt-support

define Package/rtp2httpd
  SOURCE:=feeds/local/$(PKG_NAME)
  SECTION:=net
  CATEGORY:=Network
  TITLE:=RTP, RTSP and UDP streaming proxy
  URL:=https://github.com/stackia/rtp2httpd
endef

define Package/rtp2httpd/conffiles
/etc/config/rtp2httpd
/etc/rtp2httpd.conf
endef

define Package/rtp2httpd/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/etc/init.d $(1)/etc/config
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/bin/rtp2httpd $(1)/usr/bin/
	$(INSTALL_CONF) $(PKG_BUILD_DIR)/rtp2httpd.conf $(1)/etc/
	$(INSTALL_CONF) $(R2H_SUPPORT)/rtp2httpd/files/rtp2httpd.conf $(1)/etc/config/rtp2httpd
	$(INSTALL_BIN) $(R2H_SUPPORT)/rtp2httpd/files/rtp2httpd.init $(1)/etc/init.d/rtp2httpd
endef

define Package/luci-app-rtp2httpd
  SOURCE:=feeds/local/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI support for rtp2httpd
  DEPENDS:=+rtp2httpd
  EXTRA_DEPENDS:=luci-base (>=0)
  PKGARCH:=all
endef

define Package/luci-app-rtp2httpd/install
	$(INSTALL_DIR) $(1)/www
	$(CP) $(R2H_SUPPORT)/luci-app-rtp2httpd/htdocs/* $(1)/www/
	$(CP) $(R2H_SUPPORT)/luci-app-rtp2httpd/root/* $(1)/
endef

define Package/luci-app-rtp2httpd/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || /etc/init.d/rpcd reload
exit 0
endef

$(eval $(call BuildPackage,rtp2httpd))
$(eval $(call BuildPackage,luci-app-rtp2httpd))
