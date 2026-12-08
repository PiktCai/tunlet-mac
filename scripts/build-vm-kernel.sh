#!/usr/bin/env bash
set -euo pipefail

[[ $# == 2 ]] || { echo 'Usage: build-vm-kernel.sh <linux-source.tar.xz> <output-directory>' >&2; exit 2; }
source_archive="$(readlink -f "$1")"
output="$(realpath -m "$2")"
mkdir -p "$output"
work="$(mktemp -d /tmp/tunlet-kernel.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
tar -xJf "$source_archive" --strip-components=1 -C "$work"
cd "$work"
case "$(uname -m)" in
  aarch64) arch=arm64; target=Image; output_arch=arm64 ;;
  x86_64) arch=x86; target=bzImage; output_arch=amd64 ;;
  *) echo 'Unsupported build architecture' >&2; exit 1 ;;
esac
make defconfig
for option in TUN NETFILTER NETFILTER_XTABLES IP_NF_IPTABLES IP_NF_NAT NF_NAT \
    NETFILTER_XT_TARGET_REDIRECT NETFILTER_XT_MATCH_OWNER \
    VIRTIO VIRTIO_PCI VIRTIO_MMIO VIRTIO_BLK VIRTIO_NET VIRTIO_CONSOLE \
    HW_RANDOM_VIRTIO VSOCKETS VIRTIO_VSOCKETS FUSE_FS VIRTIO_FS \
    SQUASHFS SQUASHFS_ZSTD SQUASHFS_ZLIB DEVTMPFS DEVTMPFS_MOUNT; do
  ./scripts/config --enable "$option"
done
for option in MODULES SOUND DRM USB_SUPPORT WIRELESS; do
  ./scripts/config --disable "$option"
done
make olddefconfig
# Fail before compilation if a required built-in disappeared through dependencies.
for option in TUN VIRTIO_BLK VIRTIO_NET VIRTIO_CONSOLE VIRTIO_VSOCKETS VIRTIO_FS SQUASHFS SQUASHFS_ZSTD; do
  grep -qx "CONFIG_${option}=y" .config || { echo "Missing built-in: $option" >&2; exit 1; }
done
make -j"$(nproc)" "$target"
cp "arch/${arch}/boot/${target}" "$output/vmlinux-${output_arch}"
cp .config "$output/kernel-config-${output_arch}"
