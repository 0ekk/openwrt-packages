include $(TOPDIR)/rules.mk

PKG_NAME:=pppoe-watchdog
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0

include $(INCLUDE_DIR)/package.mk

define Package/pppoe-watchdog
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Re-dial, then reboot, when the WAN gets no IPv4 address
  DEPENDS:=+jsonfilter
  PKGARCH:=all
endef

define Package/pppoe-watchdog/conffiles
/etc/config/pppoe-watchdog
endef

define Build/Compile
endef

define Package/pppoe-watchdog/install
	$(CP) ./files/* $(1)/
endef

$(eval $(call BuildPackage,pppoe-watchdog))
