# SPDX-License-Identifier: Apache-2.0
#
# Copyright (C) 2023-2026 muink <https://github.com/muink>
#
# Fork of https://github.com/muink/openwrt-stuntman (f915c1e): client only, built without boost.

include $(TOPDIR)/rules.mk

PKG_NAME:=stuntman
# Version and release stay above the package this replaces (1.2.17~1582042c-r20260906).
PKG_VERSION:=1.2.17~1582042c
PKG_RELEASE:=20261130

PKG_SOURCE_REV:=1582042ca33f747f88101fbadec4944714aa8bbb
PKG_SOURCE:=stunserver-$(PKG_SOURCE_REV).tar.gz
PKG_SOURCE_URL:=https://codeload.github.com/jselbie/stunserver/tar.gz/$(PKG_SOURCE_REV)?
PKG_HASH:=728096cba8c5c1692bbee3a6a0e5144ba9b4f28226dabb1a9e572776674276c8
PKG_BUILD_DIR:=$(BUILD_DIR)/stunserver-$(PKG_SOURCE_REV)

PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

PKG_BUILD_FLAGS:=no-mips16 gc-sections
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

# Upstream needs a few header-only parts of boost; files/boost has equivalents on the standard library.
define Package/stuntman-client
  SECTION:=net
  CATEGORY:=Network
  TITLE:=STUN client for NAT behavior tests
  URL:=https://github.com/jselbie/stunserver
  DEPENDS:=+libstdcpp +libopenssl
endef

define Package/stuntman-client/description
  Client for STUN (RFC 5389, 5780): shows the mapping and filtering behavior of the NAT.
  Used by the NAT check of luci-app-natmapt.
endef

define Build/Compile
	$(foreach d,common stuncore networkutils client, \
		$(MAKE) -C $(PKG_BUILD_DIR)/$(d) $(TARGET_CONFIGURE_OPTS) \
			CXXFLAGS="$(TARGET_CXXFLAGS)" CPPFLAGS="$(TARGET_CPPFLAGS)" LDFLAGS="$(TARGET_LDFLAGS)" \
			BOOST_INCLUDE="-I$(CURDIR)/files" RELEASE_FLAGS=-Os all &&) true
endef

define Package/stuntman-client/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/client/stunclient $(1)/usr/bin/
endef

$(eval $(call BuildPackage,stuntman-client))
