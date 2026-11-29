# Copyright (C) 2016 Openwrt.org

include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-daeuniverse
PKG_VERSION:=2.0.0
PKG_RELEASE:=1

LUCI_TITLE:=LuCI support for DAE Universe (honk / dae)
LUCI_PKGARCH:=all
# 界面与引擎解耦：不硬依赖 honk/dae（卸载引擎不连带卸载界面），引擎由一键脚本按需安装
LUCI_DEPENDS:=@(aarch64||x86_64) +luci-base +unzip

# i18n 包（luci-i18n-daeuniverse-*）的版本跟随本包，而不是 luci.mk 默认的 findrev 日期型版本
PKG_PO_VERSION:=$(PKG_VERSION)-r$(PKG_RELEASE)

define Package/luci-app-daeuniverse/conffiles
/etc/config/daeuniverse
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
