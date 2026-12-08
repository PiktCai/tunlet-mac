#!/bin/sh
set -eu

case "${1:-}" in
  deconfig)
    ip -4 addr flush dev "$interface"
    ;;
  bound|renew)
    # BusyBox's ifconfig accepts the dotted DHCP netmask directly.
    /bin/busybox ifconfig "$interface" "$ip" netmask "${subnet:-255.255.255.0}" up
    ip route flush default dev "$interface" 2>/dev/null || true
    for gateway in ${router:-}; do
      ip route add default via "$gateway" dev "$interface"
      break
    done
    # Renew the lease without replacing DNS installed by the VPN supervisor.
    if [ "$1" = bound ]; then
      : > /etc/resolv.conf
      for nameserver in ${dns:-}; do
        printf 'nameserver %s\n' "$nameserver" >> /etc/resolv.conf
      done
    fi
    ;;
esac
