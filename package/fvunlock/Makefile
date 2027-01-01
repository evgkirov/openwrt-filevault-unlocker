# Makefile - the fvunlock package for OpenWrt. Built inside an OpenWrt
# SDK (scripts/build-package.sh sets one up in Docker): there are no
# sources to compile, the files under ./files are the whole package.

include $(TOPDIR)/rules.mk

PKG_NAME:=fvunlock
PKG_VERSION:=0.1.0
PKG_RELEASE:=2
PKG_LICENSE:=AGPL-3.0-only
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

define Package/fvunlock
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Unlock a FileVault Mac from the router after an unplanned restart
  URL:=https://github.com/evgkirov/openwrt-filevault-unlocker
  # Inside the block: Package/Default (applied first) would otherwise reset
  # the global PKGARCH to the target's arch, and the apk would not be
  # architecture-independent.
  PKGARCH:=all
  # openssh-client carries ssh and scp only: ssh-keyscan comes with
  # openssh-client-utils, and OpenSSH's ssh-keygen (the one that reads a
  # fingerprint from a key line, unlike Dropbear's) with openssh-keygen.
  # Without them fvunlock setup finds no host key and no fingerprint.
  DEPENDS:=+openssh-client +openssh-keygen +openssh-client-utils +sshpass
endef

define Package/fvunlock/description
  A daemon that watches for a FileVault-encrypted Mac at its pre-boot
  SSH prompt and answers it with the unlock password, with the Mac's host
  key pinned. It sends the password only when the Mac advertises that it
  is waiting for one, and never anywhere else. BusyBox ash, OpenSSH's
  client, ssh-keyscan and ssh-keygen, and sshpass are all it needs.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./LICENSE $(PKG_BUILD_DIR)/
endef

define Build/Compile
endef

define Package/fvunlock/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/usr/libexec/fvunlock $(1)/etc/init.d $(1)/etc/config
	$(INSTALL_BIN) ./files/usr/bin/fvunlock $(1)/usr/bin/
	$(INSTALL_BIN) ./files/usr/libexec/fvunlock/*.sh $(1)/usr/libexec/fvunlock/
	$(INSTALL_BIN) ./files/etc/init.d/fvunlock $(1)/etc/init.d/
	$(INSTALL_CONF) ./files/etc/config/fvunlock $(1)/etc/config/fvunlock
endef

define Package/fvunlock/conffiles
/etc/config/fvunlock
endef

$(eval $(call BuildPackage,fvunlock))
