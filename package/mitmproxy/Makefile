# SPDX-License-Identifier: GPL-2.0-only
#
# mitmproxy for OpenWrt's Python, with its own copy of every Python dependency in /usr/lib/mitmproxy:
# the versions in OpenWrt's feeds do not match, and other Python programs must not see these.
# wheels.list has the wheels from PyPI, pinned by hash and unpacked as they are (wheels.sh writes it).
# mitmproxy_rs has no musl wheel: it is built here, with the pinned Rust release below.
# See docs/plans/2026-12-24-mitmproxy.md.

include $(TOPDIR)/rules.mk

PKG_NAME:=mitmproxy
PKG_VERSION:=12.3.2
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_CPE_ID:=cpe:/a:mitmproxy:mitmproxy

RS_VERSION:=0.12.16
PKG_SOURCE:=mitmproxy_rs-$(RS_VERSION).tar.gz
PKG_SOURCE_URL:=https://files.pythonhosted.org/packages/source/m/mitmproxy-rs
PKG_HASH:=4781c3b282a9cd2937e87d7db25ede8f22651f1961a92ec1ecd026b4fab5eb72
PKG_BUILD_DIR:=$(BUILD_DIR)/mitmproxy_rs-$(RS_VERSION)

RUST_VERSION:=1.100.1
RUST_HOST:=x86_64-unknown-linux-gnu
RUST_TARGET:=x86_64-unknown-linux-musl

# A changed wheels.list must rebuild the package.
PKG_FILE_DEPENDS:=$(CURDIR)/wheels.list

include $(INCLUDE_DIR)/package.mk

define Download/rustc
  FILE:=rustc-$(RUST_VERSION)-$(RUST_HOST).tar.xz
  URL:=https://static.rust-lang.org/dist
  HASH:=e8e8f0a79da23a7526aea34f2da59e96ea8f51e4ef5e5a3831f71f41e63a495e
endef

define Download/cargo
  FILE:=cargo-$(RUST_VERSION)-$(RUST_HOST).tar.xz
  URL:=https://static.rust-lang.org/dist
  HASH:=f0a81f7ea2e3238e85fadb3b9f5bc03111ed368697a04dd350567f6ed836d638
endef

define Download/rust-std-host
  FILE:=rust-std-$(RUST_VERSION)-$(RUST_HOST).tar.xz
  URL:=https://static.rust-lang.org/dist
  HASH:=27c6ff8ce7d6a968dc98c74e0c214a92a1e7b61d7c2b027189040bc649a4bdc1
endef

define Download/rust-std-target
  FILE:=rust-std-$(RUST_VERSION)-$(RUST_TARGET).tar.xz
  URL:=https://static.rust-lang.org/dist
  HASH:=077a34ee391534782ff4b33e7d47f9517f694b92ae7c60e2a8526cce043da8ad
endef

define Package/mitmproxy
  SOURCE:=feeds/local/$(PKG_NAME)
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Web Servers/Proxies
  TITLE:=Interactive HTTPS proxy
  URL:=https://mitmproxy.org/
  DEPENDS:=@x86_64 +libgcc
  # Runtime only. The compiled wheels are for this Python minor version.
  EXTRA_DEPENDS:=python3 (>=3.13), python3 (<3.14)
endef

define Package/mitmproxy/description
  mitmproxy, mitmdump and mitmweb: intercept, inspect, modify and replay HTTP/1, HTTP/2, HTTP/3,
  WebSocket and other TLS traffic. The "local" mode (capture of the router's own programs) is not
  included.
endef

LIB:=$(PKG_BUILD_DIR)/lib
RUST:=$(PKG_BUILD_DIR)/.rust

# Each Rust archive is <name>/<component>/{bin,lib,...}: the components are unpacked over each other.
define Build/Prepare
	$(call Build/Prepare/Default)
	mkdir -p $(RUST) $(LIB)
	for f in rustc-$(RUST_VERSION)-$(RUST_HOST) cargo-$(RUST_VERSION)-$(RUST_HOST) \
		rust-std-$(RUST_VERSION)-$(RUST_HOST) rust-std-$(RUST_VERSION)-$(RUST_TARGET); do \
		$(HOST_TAR) -C $(RUST) --strip-components=2 -xJf $(DL_DIR)/$$$$f.tar.xz || exit 1; \
	done
	sed '/^#/d' wheels.list | while read -r sum url; do \
		f=$$$${url##*/}; \
		$(SCRIPT_DIR)/download.pl "$(DL_DIR)" "$$$$f" "$$$$sum" "" "$$$${url%/*}" </dev/null && \
		unzip -qo "$(DL_DIR)/$$$$f" -d $(LIB) || exit 1; \
	done
	$(CP) $(PKG_BUILD_DIR)/mitmproxy_rs ./files/lib/* $(LIB)/
endef

define Build/Configure
endef

# abi3: PyO3 needs no Python here. The musl target links statically by default, which a shared library
# cannot do. Cargo.lock still names the workspace members left out of the source archive, so --locked
# fails: the first check allows cargo to drop them, but not to pick other versions. The second one
# stops a build whose libraries need more than OpenWrt's libc and libgcc (some wheels bring their own libgcc).
define Build/Compile
	cp $(PKG_BUILD_DIR)/Cargo.lock $(PKG_BUILD_DIR)/Cargo.lock.release
	cd $(PKG_BUILD_DIR) && env PATH="$(RUST)/bin:$$$$PATH" CARGO_HOME=$(PKG_BUILD_DIR)/.cargo \
		CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER=$(TARGET_CC_NOCACHE) \
		CC_x86_64_unknown_linux_musl=$(TARGET_CC_NOCACHE) AR_x86_64_unknown_linux_musl=$(TARGET_AR) \
		RUSTFLAGS="-C target-feature=-crt-static -C link-self-contained=no" PYO3_NO_PYTHON=1 \
		cargo build --release --lib --target $(RUST_TARGET) \
		--manifest-path mitmproxy-rs/Cargo.toml --features pyo3/extension-module
	! diff $(PKG_BUILD_DIR)/Cargo.lock.release $(PKG_BUILD_DIR)/Cargo.lock | grep '^> checksum'
	$(CP) $(PKG_BUILD_DIR)/target/$(RUST_TARGET)/release/libmitmproxy_rs.so $(LIB)/mitmproxy_rs/mitmproxy_rs.abi3.so
	! find $(LIB) -name '*.so' -exec $(TARGET_CROSS)readelf -dW {} + | grep NEEDED | \
		grep -vE '\[(libc\.so|libc\.musl-x86_64\.so\.1|libgcc_s(-[0-9a-f]+)?\.so\.1)\]'
endef

# Leaves out type stubs, C sources and the scripts of the wheels.
define Package/mitmproxy/install
	$(INSTALL_DIR) $(1)/usr/lib/mitmproxy $(1)/usr/bin
	$(CP) $(LIB)/* $(1)/usr/lib/mitmproxy/
	rm -rf $(1)/usr/lib/mitmproxy/bin $(1)/usr/lib/mitmproxy/mitmproxy_rs/_pyinstaller
	find $(1)/usr/lib/mitmproxy \( -name '*.pyi' -o -name '*.c' -o -name '*.h' \) -delete
	$(INSTALL_BIN) ./files/mitmproxy $(1)/usr/bin/mitmproxy
	$(LN) mitmproxy $(1)/usr/bin/mitmdump
	$(LN) mitmproxy $(1)/usr/bin/mitmweb
endef

# Alpine's name of the C library, in the wheels: musl's loader takes it for itself.
define Package/mitmproxy/extra_provides
	echo 'libc.musl-x86_64.so.1';
endef

# The bytecode that Python writes when it first loads a module.
define Package/mitmproxy/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || find /usr/lib/mitmproxy -name __pycache__ -prune -exec rm -rf {} +
exit 0
endef

$(eval $(call Download,rustc))
$(eval $(call Download,cargo))
$(eval $(call Download,rust-std-host))
$(eval $(call Download,rust-std-target))
$(eval $(call BuildPackage,mitmproxy))
