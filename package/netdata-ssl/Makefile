# SPDX-License-Identifier: GPL-3.0-or-later
#
# Copyright (C) 2008-2016 OpenWrt.org
# Copyright (C) 2022-2023 muink <https://github.com/muink>
#
# The official netdata package (openwrt/packages df68d81, 1.33.1-r8 with its patches) with HTTPS,
# and the UCI config, init script and nginx location of
# https://github.com/muink/openwrt-netdata-ssl (1051ec8).

include $(TOPDIR)/rules.mk

PKG_NAME:=netdata-ssl
PKG_VERSION:=1.33.1
PKG_RELEASE:=10

PKG_LICENSE:=GPL-3.0-or-later
PKG_LICENSE_FILES:=COPYING LICENSE
PKG_CPE_ID:=cpe:/a:my-netdata:netdata

PKG_SOURCE:=netdata-v$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/netdata/netdata/releases/download/v$(PKG_VERSION)
PKG_HASH:=20ba8695d87187787b27128ac3aab9b09aa29ca6b508c48542e0f7d50ec9322b
PKG_BUILD_DIR:=$(BUILD_DIR)/netdata-v$(PKG_VERSION)

PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1
PKG_FIXUP:=autoreconf
PKG_BUILD_FLAGS:=no-mips16 gc-sections

include $(INCLUDE_DIR)/package.mk

define Package/netdata-ssl
  SECTION:=admin
  CATEGORY:=Administration
  TITLE:=Real-time performance monitoring tool (HTTPS)
  URL:=https://www.netdata.cloud/
  DEPENDS:=+zlib +libuuid +libuv +libjson-c +libsqlite3 +libopenssl
  # Same files as the official package; apk ignores CONFLICTS.
  EXTRA_DEPENDS:=!netdata (>=0)
endef

define Package/netdata-ssl/description
  Netdata with HTTPS. If you want to use Python plugins install python3, python3-yaml and
  python3-urllib3.
endef

TARGET_CFLAGS := $(filter-out -O%,$(TARGET_CFLAGS)) -O3

CONFIGURE_ARGS += \
	--with-zlib \
	--with-math \
	--disable-x86-sse \
	--enable-lto \
	--disable-ebpf \
	--without-libcap \
	--disable-dbengine \
	--disable-compression \
	--disable-plugin-nfacct \
	--disable-plugin-freeipmi \
	--disable-plugin-cups \
	--disable-plugin-xenstat \
	--disable-backend-prometheus-remote-write \
	--disable-unit-tests \
	--disable-ml \
	--disable-cloud

# The 35 MB patch with the BSD-licensed web dashboard is not copied here: the SDK's packages feed has it.
define Build/Prepare
	$(call Build/Prepare/Default)
	$(PATCH) -d $(PKG_BUILD_DIR) -p1 < $(TOPDIR)/feeds/packages/admin/netdata/patches/005-freebsd.patch
endef

define Build/Configure
	$(SED) 's/m4_esyscmd(\[git describe .*\])/$(PKG_VERSION)/' $(PKG_BUILD_DIR)/configure.ac
	$(Build/Configure/Default)
endef

define Package/netdata-ssl/conffiles
/etc/config/netdata
/etc/netdata/
/etc/nginx/conf.d/netdata.locations
endef

define Package/netdata-ssl/install
	$(INSTALL_DIR) $(1)/etc/netdata/custom-plugins.d
	$(CP) $(PKG_INSTALL_DIR)/etc/netdata $(1)/etc
	$(CP) ./files/netdata.conf $(1)/etc/netdata
	touch $(1)/etc/netdata/.opt-out-from-anonymous-statistics
	$(INSTALL_DIR) $(1)/usr/lib
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/netdata $(1)/usr/lib
	$(CP) $(1)/usr/lib/netdata/conf.d/fping.conf $(1)/etc
	$(CP) $(1)/usr/lib/netdata/conf.d/health_alarm_notify.conf $(1)/etc
	$(CP) $(1)/usr/lib/netdata/plugins.d/tc-qos-helper.sh $(1)/etc
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/netdata $(1)/usr/sbin
	$(INSTALL_DIR) $(1)/usr/share/netdata
	$(CP) $(PKG_INSTALL_DIR)/usr/share/netdata $(1)/usr/share
	rm $(1)/usr/share/netdata/web/demo*html
	rm $(1)/usr/share/netdata/web/fonts/*.svg
	rm $(1)/usr/share/netdata/web/fonts/*.ttf
	rm $(1)/usr/share/netdata/web/fonts/*.woff
	rm $(1)/usr/share/netdata/web/images/*.png
	rm $(1)/usr/share/netdata/web/images/*.gif
	rm $(1)/usr/share/netdata/web/images/*.ico
	rm $(1)/usr/share/netdata/web/static/css/*.map
	rm $(1)/usr/share/netdata/web/static/js/*.map
	rm -rf $(1)/usr/share/netdata/web/old
	$(INSTALL_DIR) $(1)/etc/init.d $(1)/etc/config $(1)/etc/nginx/conf.d
	$(INSTALL_BIN) ./files/netdata.init $(1)/etc/init.d/netdata
	$(INSTALL_CONF) ./files/netdata.config $(1)/etc/config/netdata
	$(INSTALL_DATA) ./files/netdata.locations $(1)/etc/nginx/conf.d/netdata.locations
endef

$(eval $(call BuildPackage,netdata-ssl))
