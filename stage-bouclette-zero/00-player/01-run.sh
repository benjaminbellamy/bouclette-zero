#!/bin/bash -e

# ── Player ────────────────────────────────────────────────────────────────────
install -m 755 files/bouclette-player.sh "${ROOTFS_DIR}/usr/local/bin/bouclette-player.sh"
install -m 755 files/bouclette-keys.py   "${ROOTFS_DIR}/usr/local/bin/bouclette-keys.py"

install -d "${ROOTFS_DIR}/usr/local/lib/bouclette"
install -m 644 files/bouclette-progress.lua "${ROOTFS_DIR}/usr/local/lib/bouclette/bouclette-progress.lua"

install -d "${ROOTFS_DIR}/usr/local/share/bouclette/locales"
install -m 644 files/locales/*.conf "${ROOTFS_DIR}/usr/local/share/bouclette/locales/"

install -m 644 files/bouclette.conf "${ROOTFS_DIR}/etc/bouclette.conf"

# ── systemd ───────────────────────────────────────────────────────────────────
install -m 644 files/bouclette.service "${ROOTFS_DIR}/lib/systemd/system/bouclette.service"

# The player owns the screen: no login prompt on it
on_chroot << EOF
systemctl enable bouclette.service
systemctl disable getty@tty1.service
EOF
