#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Runs inside the rootfs chroot (qemu-arm) after packages are installed.
# Generic setup only. Per-image settings (user, password, hostname,
# authorized_keys) are applied later by bsp/scripts/build-image.sh, so
# changing them doesn't need a rootfs rebuild.
set -euo pipefail
export LC_ALL=C

# Services. systemctl only creates symlinks here; nothing is started.
systemctl enable systemd-networkd.service systemd-resolved.service \
	systemd-timesyncd.service ssh.service
systemctl enable serial-getty@ttyS0.service
systemctl enable de10-growroot.service
# The scope (milestone D): load the hw/adc design at boot, then its labels
# and the web scope.
systemctl enable de10-overlay@adc.service de10-scope.service

# Remove host keys generated when openssh-server was installed. Each board
# makes its own at first boot: Debian's sshd-keygen.service runs
# `ssh-keygen -A` before ssh.service when ConditionFirstBoot is true.
rm -f /etc/ssh/ssh_host_*

# An empty machine-id marks first boot: systemd generates a unique one.
: >/etc/machine-id
rm -f /var/lib/dbus/machine-id

# systemd-firstboot also runs on first boot and would stop at an interactive
# locale prompt on the serial console. Everything it asks for is set here.
echo 'LANG=C.UTF-8' >/etc/locale.conf
systemctl mask systemd-firstboot.service

# No root password login; use the sudo user.
passwd --lock root

# Docs and locales installed by debootstrap before the dpkg excludes were in
# place. Keep license files.
find /usr/share/doc -mindepth 1 ! -name copyright ! -type d -delete
find /usr/share/doc -mindepth 1 -type d -empty -delete
rm -rf /usr/share/man/* /usr/share/info/* /usr/share/groff/* \
	/usr/share/lintian/* /usr/share/linda/*
find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name locale.alias \
	-exec rm -rf {} +

# Package lists and logs from the build.
rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin /var/cache/debconf/*-old \
	/var/lib/dpkg/*-old
find /var/log -type f -exec truncate -s 0 {} +
