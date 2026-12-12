#!/bin/bash
set -euo pipefail

# Populate the Linux base with distribution libraries and guest utilities.
# The licensed package is handled separately by assemble-rootfs.sh.
fail() {
  echo "init-runtime: $*" >&2
  exit 1
}

[[ $# == 2 && "$1" == --output-root && -n "$2" ]] || fail "usage: init-runtime.sh --output-root <new-directory>"
OUTPUT_ROOT="$(readlink -m "$2")"
[[ ! -e "$OUTPUT_ROOT" && ! -L "$2" ]] || fail "output directory already exists"
mkdir -m 0755 -- "$OUTPUT_ROOT"

copy_to_root() {
  local src="$1"
  local dst="${2:-$1}"
  [[ -e "${src}" || -L "${src}" ]] || return 0
  install -d -m 0755 "${OUTPUT_ROOT}$(dirname "${dst}")"
  cp -a "${src}" "${OUTPUT_ROOT}${dst}"
  if [[ -L "${src}" ]]; then
    local target link_value target_dst
    target="$(readlink -f "${src}" 2>/dev/null || true)"
    if [[ -n "${target}" ]]; then
      link_value="$(readlink "${src}")"
      if [[ "${link_value}" = /* ]]; then
        target_dst="${link_value}"
      else
        target_dst="$(readlink -m "$(dirname "${dst}")/${link_value}")"
      fi
      copy_to_root "${target}" "${target_dst}"
    fi
  fi
}

copy_elf_deps() {
  local elf="$1"
  [[ -e "${elf}" ]] || return 0
  ldd "${elf}" 2>/dev/null | \
    awk '/=> \// { print $3 } /^\// { print $1 }' | \
    sort -u | \
    while IFS= read -r dep; do
      copy_to_root "${dep}"
    done
}

copy_host_bin() {
  local bin="$1"
  [[ -e "${bin}" || -L "${bin}" ]] || return 0
  copy_to_root "${bin}" "${bin}"
  local resolved
  resolved="$(readlink -f "${bin}" 2>/dev/null || true)"
  if [[ -n "${resolved}" ]]; then
    copy_elf_deps "${resolved}"
  else
    copy_elf_deps "${bin}"
  fi
}

# Include vendor-independent GUI/SDK libraries and their transitive dependencies.
for library in libQt5Core.so.5 libQt5DBus.so.5 libQt5Gui.so.5 \
    libQt5Network.so.5 libQt5Widgets.so.5 libdbus-1.so.3 libGL.so.1 \
    libharfbuzz.so.0 libproxy.so.1 libwayland-client.so.0 libX11.so.6 \
    libXtst.so.6 libssl.so.3 libcrypto.so.3 libdl.so.2 libpthread.so.0 \
    librt.so.1 libutil.so.1 libresolv.so.2 libgio-2.0.so.0; do
  path="$(ldconfig -p | awk -v name="$library" '$1 == name && !found { print $NF; found=1 }')"
  [[ -n "$path" ]] || fail "base library not installed: $library"
  copy_to_root "$path"
  copy_elf_deps "$path"
done

for bin in \
  /bin/sh \
  /usr/bin/awk \
  /usr/bin/basename \
  /usr/bin/cat \
  /usr/bin/chmod \
  /usr/bin/cp \
  /usr/bin/date \
  /usr/bin/dirname \
  /usr/bin/dpkg-query \
  /usr/bin/env \
  /usr/bin/expr \
  /usr/bin/getent \
  /usr/bin/grep \
  /usr/bin/head \
  /usr/bin/hostname \
  /usr/bin/id \
  /usr/bin/kill \
  /usr/bin/ln \
  /usr/bin/mkdir \
  /usr/bin/mktemp \
  /usr/bin/pkill \
  /usr/bin/pgrep \
  /usr/bin/ps \
  /usr/bin/readlink \
  /usr/bin/rm \
  /usr/bin/sed \
  /usr/bin/sleep \
  /usr/bin/sort \
  /usr/bin/stat \
  /usr/bin/tail \
  /usr/bin/touch \
  /usr/bin/tr \
  /usr/bin/true \
  /usr/bin/uname \
  /usr/bin/wc \
  /usr/bin/xargs \
  /usr/sbin/ip \
  /usr/sbin/iptables \
  /usr/sbin/iptables-save \
  /usr/sbin/iptables-restore \
  /usr/sbin/xtables-legacy-multi \
  /usr/sbin/xtables-nft-multi; do
  copy_host_bin "${bin}"
done

sysctl_bin="$(readlink -f /usr/sbin/sysctl 2>/dev/null || true)"
if [[ -n "${sysctl_bin}" ]]; then
  copy_to_root "${sysctl_bin}" /usr/sbin/sysctl.real
  copy_elf_deps "${sysctl_bin}"
fi

copy_to_root /etc/nsswitch.conf
copy_to_root /etc/ssl/certs
if command -v dpkg-architecture >/dev/null 2>&1; then
  host_multiarch="$(dpkg-architecture -qDEB_HOST_MULTIARCH)"
else
  case "$(uname -m)" in
    x86_64|amd64) host_multiarch=x86_64-linux-gnu ;;
    aarch64|arm64) host_multiarch=aarch64-linux-gnu ;;
    *) fail "unsupported build architecture: $(uname -m)" ;;
  esac
fi

copy_to_root "/usr/lib/${host_multiarch}/gconv"
copy_to_root /usr/lib/locale/C.utf8
copy_to_root "/usr/lib/${host_multiarch}/libstdc++.so.6"
for loader in \
  /lib64/ld-linux-x86-64.so.2 \
  /lib/ld-linux-aarch64.so.1 \
  "/lib/${host_multiarch}/ld-linux-x86-64.so.2" \
  "/lib/${host_multiarch}/ld-linux-aarch64.so.1"; do
  copy_to_root "${loader}"
done

install -d -m 0755 \
  "${OUTPUT_ROOT}/dev" \
  "${OUTPUT_ROOT}/etc" \
  "${OUTPUT_ROOT}/home/sangfor" \
  "${OUTPUT_ROOT}/opt/tunlet" \
  "${OUTPUT_ROOT}/proc" \
  "${OUTPUT_ROOT}/root/.tunlet" \
  "${OUTPUT_ROOT}/run" \
  "${OUTPUT_ROOT}/sys" \
  "${OUTPUT_ROOT}/tmp" \
  "${OUTPUT_ROOT}/usr/bin" \
  "${OUTPUT_ROOT}/usr/local/bin" \
  "${OUTPUT_ROOT}/usr/sbin" \
  "${OUTPUT_ROOT}/var/lib/dbus"
chmod 1777 "${OUTPUT_ROOT}/tmp"

printf '0123456789abcdef0123456789abcdef\n' >"${OUTPUT_ROOT}/etc/machine-id"
cp "${OUTPUT_ROOT}/etc/machine-id" "${OUTPUT_ROOT}/var/lib/dbus/machine-id"
printf 'root:x:0:0:root:/root:/bin/sh\nsangfor:x:1234:1234:sangfor:/home/sangfor:/bin/sh\n' >"${OUTPUT_ROOT}/etc/passwd"
printf 'root:x:0:\nsangfor:x:1234:\n' >"${OUTPUT_ROOT}/etc/group"
printf 'localhost\n' >"${OUTPUT_ROOT}/etc/hostname"
printf '127.0.0.1 localhost\n' >"${OUTPUT_ROOT}/etc/hosts"
printf 'legacy\n' >"${OUTPUT_ROOT}/etc/iptables-type"
chown -R 1234:1234 "${OUTPUT_ROOT}/home/sangfor" 2>/dev/null || true

cat >"${OUTPUT_ROOT}/usr/bin/loginctl" <<'EOF'
#!/bin/sh
if [ "$*" = "--no-legend list-sessions" ]; then
  echo 10644 1234 sangfor seat0
  exit 0
fi
if [ "$1" = show-session ]; then
  cat <<SESSION
Id=10644
User=1234
Name=sangfor
Timestamp=Mon 2023-03-06 14:52:44 CST
TimestampMonotonic=1097012996679
VTNr=7
Seat=seat0
Display=:1
Remote=no
Service=sddm
Desktop=KDE
Scope=session-10644.scope
Leader=2268286
Audit=10644
Type=x11
Class=user
Active=yes
State=active
IdleHint=no
IdleSinceHint=0
IdleSinceHintMonotonic=0
LockedHint=no
SESSION
  exit 0
fi
exit 1
EOF
chmod 0755 "${OUTPUT_ROOT}/usr/bin/loginctl"

cat >"${OUTPUT_ROOT}/usr/bin/systemctl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "${OUTPUT_ROOT}/usr/bin/systemctl"

cat >"${OUTPUT_ROOT}/usr/sbin/xtables-echook-multi" <<'EOF'
#!/bin/sh
name="$(basename "$0")"
iptables_type="$(cat /etc/iptables-type 2>/dev/null || echo legacy)"
xtables_multi="xtables-${iptables_type}-multi"

if [ -z "${ECHACK_NOWARN:-}" ]; then
  echo "# warning: using ${iptables_type} iptables through the Tunlet hook" >&2
fi

case "$name" in
  iptables|iptables-legacy|iptables-nft)
    [ "$*" = "-t filter -A SANGFOR_VIRTUAL -j DROP" ] && exit 0
    subcommand=iptables
    ;;
  iptables-save|iptables-nft-save|iptables-legacy-save)
    subcommand=iptables-save
    ;;
  iptables-restore|iptables-nft-restore|iptables-legacy-restore)
    sed -E 's/ -j DNAT --to-destination 127\.0\.0\.1:4440$/ -j REDIRECT --to-ports 4440/' | "$xtables_multi" iptables-restore "$@"
    exit $?
    ;;
  *)
    echo "unknown xtables hook subcommand: $name" >&2
    exit 1
    ;;
esac

exec "$xtables_multi" "$subcommand" "$@"
EOF
chmod 0755 "${OUTPUT_ROOT}/usr/sbin/xtables-echook-multi"

cat >"${OUTPUT_ROOT}/usr/sbin/sysctl-hook" <<'EOF'
#!/bin/sh
if [ "x$*" = "x-w net.ipv4.conf.utun7.route_localnet=1" ]; then
  if [ "$(/usr/sbin/sysctl.real -n net.ipv4.conf.utun7.route_localnet 2>/dev/null || echo 0)" = "1" ] ||
     /usr/sbin/sysctl.real "$@"; then
    exit 0
  fi
  exit 1
fi
exec /usr/sbin/sysctl.real "$@"
EOF
chmod 0755 "${OUTPUT_ROOT}/usr/sbin/sysctl-hook"

ln -sf /usr/sbin/sysctl-hook "${OUTPUT_ROOT}/usr/sbin/sysctl"
for exec in \
  /usr/sbin/iptables /usr/sbin/iptables-legacy /usr/sbin/iptables-nft \
  /usr/sbin/iptables-save /usr/sbin/iptables-legacy-save /usr/sbin/iptables-nft-save \
  /usr/sbin/iptables-restore /usr/sbin/iptables-legacy-restore /usr/sbin/iptables-nft-restore; do
  ln -sf /usr/sbin/xtables-echook-multi "${OUTPUT_ROOT}${exec}"
done
for exec in \
  /usr/sbin/ip6tables /usr/sbin/ip6tables-legacy /usr/sbin/ip6tables-save \
  /usr/sbin/ip6tables-legacy-save /usr/sbin/ip6tables-restore \
  /usr/sbin/ip6tables-legacy-restore; do
  ln -sf /usr/sbin/xtables-legacy-multi "${OUTPUT_ROOT}${exec}"
done
for exec in \
  /usr/sbin/ip6tables-nft /usr/sbin/ip6tables-nft-save /usr/sbin/ip6tables-nft-restore; do
  ln -sf /usr/sbin/xtables-nft-multi "${OUTPUT_ROOT}${exec}"
done

# Preserve relative symlinks in Debian’s merged /usr layout.
for top_dir in bin lib sbin; do
  if [[ -d "${OUTPUT_ROOT}/${top_dir}" && ! -L "${OUTPUT_ROOT}/${top_dir}" ]]; then
    install -d -m 0755 "${OUTPUT_ROOT}/usr/${top_dir}"
    cp -a "${OUTPUT_ROOT}/${top_dir}/." "${OUTPUT_ROOT}/usr/${top_dir}/"
    rm -rf "${OUTPUT_ROOT:?}/${top_dir}"
    ln -s "usr/${top_dir}" "${OUTPUT_ROOT}/${top_dir}"
  fi
done
