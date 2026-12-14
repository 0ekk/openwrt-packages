# SPDX-License-Identifier: GPL-2.0-only
#
# kubelet, kubeadm and kubectl, built by the release's own build script with the Go version it was
# released with. The official kubelet binary needs glibc; here all three are static.
# crictl comes from cri-tools, which has one release per Kubernetes minor version.
# .github/kubernetes-update.sh rewrites the version and hash lines, see docs/kubernetes.md.

include $(TOPDIR)/rules.mk

PKG_NAME:=kubernetes
PKG_VERSION:=1.37.4
PKG_RELEASE:=1

PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE
PKG_CPE_ID:=cpe:/a:kubernetes:kubernetes

PKG_SOURCE:=kubernetes-$(PKG_VERSION).tar.gz
PKG_SOURCE_URL:=https://dl.k8s.io/v$(PKG_VERSION)
PKG_SOURCE_URL_FILE:=kubernetes-src.tar.gz
PKG_HASH:=458da57819e00d832c2bd7f96c73d87a4532c244b2a3543971115bab3dcee6ac

GO_VERSION:=1.26.11
GO_HASH:=9849f4e04ee35303714e34fbc3ac8ab44ea3e448a95aa182f91e3b9b79c710ec
GO_FILE:=go$(GO_VERSION).linux-amd64.tar.gz

CRICTL_VERSION:=1.37.0
CRICTL_RELEASE:=1
CRICTL_HASH:=ef81c240412a5b77b164ae6570857b7a0f347770031a697764ba5167389842d8
CRICTL_FILE:=cri-tools-$(CRICTL_VERSION).tar.gz

include $(INCLUDE_DIR)/package.mk

# The archive has no top-level directory.
PKG_UNPACK:=$(HOST_TAR) -C "$(PKG_BUILD_DIR)" -xzf "$(DL_DIR)/$(PKG_SOURCE)"
# The build script already strips the binaries.
RSTRIP:=:

define Download/go
  FILE:=$(GO_FILE)
  URL:=https://go.dev/dl
  HASH:=$(GO_HASH)
endef

define Download/cri-tools
  FILE:=$(CRICTL_FILE)
  URL:=https://github.com/kubernetes-sigs/cri-tools/archive/refs/tags
  URL_FILE:=v$(CRICTL_VERSION).tar.gz
  HASH:=$(CRICTL_HASH)
endef

define Package/kubernetes/Default
  SECTION:=utils
  CATEGORY:=Utilities
  SUBMENU:=Kubernetes
  SOURCE:=feeds/local/kubernetes
  URL:=https://kubernetes.io/
  DEPENDS:=@x86_64
endef

define Package/kubelet
  $(call Package/kubernetes/Default)
  TITLE:=Kubernetes node agent
  DEPENDS+=+mount-utils
endef

define Package/kubelet/description
  The Kubernetes node agent. It needs a container runtime (e.g. containerd) and has no init
  script: installing or upgrading it starts and restarts nothing.
endef

define Package/kubeadm
  $(call Package/kubernetes/Default)
  TITLE:=Kubernetes cluster bootstrap and upgrade tool
endef

define Package/kubectl
  $(call Package/kubernetes/Default)
  TITLE:=Kubernetes command line client
endef

define Package/crictl
  $(call Package/kubernetes/Default)
  TITLE:=Command line client for CRI container runtimes
  VERSION:=$(CRICTL_VERSION)-r$(CRICTL_RELEASE)
  URL:=https://github.com/kubernetes-sigs/cri-tools
endef

define Build/Prepare
	$(call Build/Prepare/Default)
	mkdir -p $(PKG_BUILD_DIR)/.toolchain $(PKG_BUILD_DIR)/.cri-tools
	$(HOST_TAR) -C $(PKG_BUILD_DIR)/.toolchain -xzf $(DL_DIR)/$(GO_FILE)
	$(HOST_TAR) -C $(PKG_BUILD_DIR)/.cri-tools --strip-components=1 -xzf $(DL_DIR)/$(CRICTL_FILE)
endef

define Build/Configure
endef

KUBE_BINS:=$(PKG_BUILD_DIR)/_output/local/go/bin
# GOPROXY=off: every dependency is in the source archives.
GO_ENV:=PATH="$(PKG_BUILD_DIR)/.toolchain/go/bin:$$$$PATH" GOTOOLCHAIN=local GOPROXY=off GOENV=off

# V is OpenWrt's verbosity (V=s), but a number in the release's scripts. GOWORK=off: crictl is not part
# of the workspace it is unpacked in. The checks run on the build host (same architecture) and stop a
# release that reports another version or needs a dynamic loader.
define Build/Compile
	cd $(PKG_BUILD_DIR) && env -u V $(GO_ENV) KUBE_STATIC_OVERRIDES=kubelet \
		./hack/make-rules/build.sh cmd/kubelet cmd/kubeadm cmd/kubectl
	cd $(PKG_BUILD_DIR)/.cri-tools && env $(GO_ENV) GOWORK=off CGO_ENABLED=0 \
		go build -mod=vendor -trimpath -o $(KUBE_BINS)/crictl \
		-ldflags '-s -w -X sigs.k8s.io/cri-tools/pkg/version.Version=v$(CRICTL_VERSION)' ./cmd/crictl
	[ "$$$$($(KUBE_BINS)/kubelet --version)" = "Kubernetes v$(PKG_VERSION)" ]
	[ "$$$$($(KUBE_BINS)/kubeadm version -o short)" = "v$(PKG_VERSION)" ]
	$(KUBE_BINS)/kubectl version --client | grep -qx "Client Version: v$(PKG_VERSION)"
	[ "$$$$($(KUBE_BINS)/crictl --version)" = "crictl version v$(CRICTL_VERSION)" ]
	for b in kubelet kubeadm kubectl crictl; do \
		! $(TARGET_CROSS)readelf -lW $(KUBE_BINS)/$$$$b | grep INTERP || exit 1; \
	done
endef

define Package/kubelet/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(KUBE_BINS)/kubelet $(1)/usr/bin/
endef

define Package/kubeadm/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(KUBE_BINS)/kubeadm $(1)/usr/bin/
endef

define Package/kubectl/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(KUBE_BINS)/kubectl $(1)/usr/bin/
endef

define Package/crictl/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(KUBE_BINS)/crictl $(1)/usr/bin/
endef

$(eval $(call Download,go))
$(eval $(call Download,cri-tools))
$(eval $(call BuildPackage,kubelet))
$(eval $(call BuildPackage,kubeadm))
$(eval $(call BuildPackage,kubectl))
$(eval $(call BuildPackage,crictl))
