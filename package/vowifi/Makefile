include $(TOPDIR)/rules.mk

PKG_NAME:=vowifi
PKG_VERSION:=6.0.3
PKG_RELEASE:=1

# strongSwan, built with EAP-AKA for the ePDG tunnel and installed under /usr/lib/vowifi, so that it
# cannot clash with the feed's strongswan packages. See docs/plans/2026-12-19-vowifi.md.
PKG_SOURCE:=strongswan-$(PKG_VERSION).tar.bz2
PKG_SOURCE_URL:=https://download.strongswan.org/ https://download2.strongswan.org/
PKG_HASH:=288f2111f5c9f6ec85fc08fa835bf39232f5c4044969bb4de7b4335163b1efa9
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKG_LICENSE:=GPL-2.0-or-later
PKG_INSTALL:=1
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

TAR_OPTIONS:=--strip-components 1 $(TAR_OPTIONS)
TAR_CMD=$(HOST_TAR) -C $(1) $(TAR_OPTIONS)

define Package/vowifi
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Wi-Fi calling tunnel for the SIM of the LTE modem
  URL:=https://www.strongswan.org/
  DEPENDS:=+libopenssl +kmod-ipsec4 +kmod-ipsec6 +kmod-xfrm-interface +kmod-crypto-gcm +ip-full \
	+luci-app-lte-modem +ucode +ucode-mod-socket +ucode-mod-digest
endef

define Package/vowifi/description
 IKEv2 tunnel to the carrier's ePDG with EAP-AKA computed by the USIM of the LTE modem:
 strongSwan $(PKG_VERSION) with the eap-aka and p-cscf plugins, and the vowifi plugin
 (USIM over AT commands, the APN in IDr, the tunnel state for the IMS client).
endef

define Package/vowifi/conffiles
/etc/config/vowifi
/etc/vowifi/strongswan.conf
/etc/vowifi/swanctl/
endef

CONFIGURE_ARGS+= \
	--sysconfdir=/etc/vowifi \
	--with-ipsecdir=/usr/lib/vowifi \
	--with-ipseclibdir=/usr/lib/vowifi \
	--with-piddir=/var/run/vowifi \
	--with-random-device=/dev/random \
	--with-urandom-device=/dev/urandom \
	--with-systemdsystemunitdir=no \
	--disable-static \
	--disable-defaults \
	--enable-charon --enable-ikev2 --enable-swanctl --enable-vici \
	--enable-openssl --enable-nonce --enable-x509 --enable-pem --enable-pkcs1 --enable-pkcs8 \
	--enable-constraints --enable-kernel-netlink --enable-socket-default \
	--enable-fips-prf --enable-eap-identity --enable-eap-aka --enable-eap-aka-3gpp --enable-p-cscf \
	ac_cv_search___atomic_load=no

PLUGINS:=openssl nonce x509 pem pkcs1 pkcs8 constraints kernel-netlink socket-default vici \
	fips-prf eap-identity eap-aka eap-aka-3gpp p-cscf

define Build/Compile
	$(call Build/Compile/Default)
	$(TARGET_CC) $(TARGET_CPPFLAGS) $(TARGET_CFLAGS) -fPIC -shared -include $(PKG_BUILD_DIR)/config.h \
		-I$(PKG_BUILD_DIR)/src/libstrongswan -I$(PKG_BUILD_DIR)/src/libcharon -I$(PKG_BUILD_DIR)/src/libsimaka \
		-o $(PKG_BUILD_DIR)/libstrongswan-vowifi.so ./src/vowifi_plugin.c \
		$(TARGET_LDFLAGS) -L$(PKG_BUILD_DIR)/src/libsimaka/.libs -lsimaka -Wl,-rpath,/usr/lib/vowifi
endef

# eap-aka-3gpp (Milenage with a key from swanctl secrets) is not loaded on the router: the lab ePDG uses it.
define Package/vowifi/install
	$(INSTALL_DIR) $(1)/usr/lib/vowifi/plugins
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/lib/vowifi/charon $(1)/usr/lib/vowifi/
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/usr/sbin/swanctl $(1)/usr/lib/vowifi/
	$(CP) $(PKG_INSTALL_DIR)/usr/lib/vowifi/lib{strongswan,charon,simaka,vici}.so.* $(1)/usr/lib/vowifi/
	$(foreach p,$(PLUGINS),$(CP) $(PKG_INSTALL_DIR)/usr/lib/vowifi/plugins/libstrongswan-$(p).so $(1)/usr/lib/vowifi/plugins/;)
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/libstrongswan-vowifi.so $(1)/usr/lib/vowifi/plugins/
	$(CP) ./files/* $(1)/
endef

$(eval $(call BuildPackage,vowifi))
