#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
[[ $# == 1 ]] || { echo 'Usage: build-microvm-base.sh <output-directory>' >&2; exit 2; }
output="$(realpath -m "$1")"
case "$(uname -m)" in
  aarch64) arch=arm64 ;;
  x86_64) arch=amd64 ;;
  *) echo 'Unsupported build architecture' >&2; exit 1 ;;
esac
work="$(mktemp -d /tmp/tunlet-base.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
root="${work}/root"
bash "${ROOT_DIR}/scripts/init-runtime.sh" --base-only --output-root "$root"
mkdir -p "$root/opt/tunlet" "$root/usr/local/lib" "$root/dev/pts" \
  "$root/usr/share/sangfor/.aTrust"
cc --shared -fPIC -O2 -o "$root/usr/local/lib/fake-getlogin.so" "${ROOT_DIR}/scripts/fake-getlogin.c"
bash "${ROOT_DIR}/scripts/build-supervisor.sh" --runtime-root "$root" --output "$root/opt/tunlet/tunlet-supervisor"
rustc --edition=2021 -C opt-level=z -C strip=symbols \
  "${ROOT_DIR}/scripts/vsock-bridge.rs" -o "$root/opt/tunlet/vsock-bridge"
install -m 0755 "${ROOT_DIR}/scripts/vm-init.sh" "${ROOT_DIR}/scripts/udhcpc.sh" "$root/opt/tunlet/"
install -m 0755 /bin/busybox "$root/usr/bin/busybox"
for applet in mount mknod udhcpc chown; do
  ln -sf busybox "$root/usr/bin/$applet"
done
mkdir -p "$root/usr/share/doc/tunlet-base"
cp "${ROOT_DIR}/LICENSE" "${ROOT_DIR}/NOTICE.md" "$root/usr/share/doc/tunlet-base/"
for copyright in /usr/share/doc/*/copyright; do
  package="$(basename "$(dirname "$copyright")")"
  install -Dm644 "$copyright" "$root/usr/share/doc/${package}/copyright"
done
dpkg-query -W -f='${Package}\t${Version}\t${Architecture}\n' > "$root/usr/share/doc/tunlet-base/packages.tsv"
mkdir -p "$output"
tar -C "$root" -cf - . | zstd -T0 -10 -o "$output/tunlet-base-${arch}.tar.zst"
echo "Built open-source MicroVM base: $output/tunlet-base-${arch}.tar.zst"
