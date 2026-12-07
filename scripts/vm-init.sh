#!/bin/sh
set -eu

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export SANGFOR_ROOT="/usr/share/sangfor"
export VPN_ROOT="/usr/share/sangfor/aTrust"
export VPN_RESOURCES="/usr/share/sangfor/aTrust/resources"
export VPN_BIN="/usr/share/sangfor/aTrust/resources/bin"
export LD_LIBRARY_PATH="/usr/share/sangfor/aTrust:/usr/share/sangfor/aTrust/resources/bin:/usr/share/sangfor/aTrust/resources/lib"
export TUNLET_HELPER_BIND="127.0.0.1"
export TUNLET_SOCKS_BIND="127.0.0.1"

mountpoint_or_mount() {
  fstype="$1"
  src="$2"
  dst="$3"
  opts="${4:-}"
  mkdir -p "${dst}"
  if [ -n "${opts}" ]; then
    mount -t "${fstype}" -o "${opts}" "${src}" "${dst}" 2>/dev/null || true
  else
    mount -t "${fstype}" "${src}" "${dst}" 2>/dev/null || true
  fi
}

mountpoint_or_mount proc proc /proc
mountpoint_or_mount sysfs sysfs /sys
mountpoint_or_mount devtmpfs devtmpfs /dev
mountpoint_or_mount devpts devpts /dev/pts

# Writable ephemeral layers over read-only SquashFS root
mountpoint_or_mount tmpfs tmpfs /run "mode=0755"
mountpoint_or_mount tmpfs tmpfs /tmp "mode=1777"
mountpoint_or_mount tmpfs tmpfs /var/log "mode=0755"
mountpoint_or_mount tmpfs tmpfs /var/tmp "mode=1777"
mountpoint_or_mount tmpfs tmpfs /root "mode=0700"
mountpoint_or_mount tmpfs tmpfs /usr/share/sangfor/.aTrust "mode=0755"

if [ ! -c /dev/net/tun ]; then
  mkdir -p /dev/net
  mknod -m 0666 /dev/net/tun c 10 200
fi

# Mount optional host secrets directory via virtiofs
mkdir -p /run/tunlet-secrets
if mount -t virtiofs -o ro tunlet-secrets /run/tunlet-secrets 2>/dev/null; then
  if [ -f /run/tunlet-secrets/helper.env ]; then
    export TUNLET_HELPER_ENV_FILE="/run/tunlet-secrets/helper.env"
  fi
fi

# Bring up loopback and NAT interface
ip link set lo up 2>/dev/null || true
if ip link show eth0 >/dev/null 2>&1; then
  ip link set eth0 up 2>/dev/null || true
  if command -v udhcpc >/dev/null 2>&1; then
    udhcpc -i eth0 -q -n -t 5 -T 2 >/dev/null 2>&1 || true
  fi
fi

# Forward host vsock ports to loopback helper API and SOCKS5
if [ -x /opt/tunlet/vsock-bridge ]; then
  /opt/tunlet/vsock-bridge 54680:127.0.0.1:54680 11080:127.0.0.1:1080 &
fi

cd /usr/share/sangfor/aTrust/resources/bin
exec /opt/tunlet/tunlet-supervisor run
