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
if [[ "$output_arch" == arm64 ]]; then
  # A Virtualization.framework guest sees virtio devices, not physical SoCs.
  # Keep generic ARM64, PCI, GIC, PSCI, EFI, and all networking/security features.
  for option in ARCH_ACTIONS ARCH_AIROHA ARCH_SUNXI ARCH_ALPINE ARCH_APPLE \
      ARCH_BCM ARCH_BERLIN ARCH_EXYNOS ARCH_SPARX5 ARCH_K3 ARCH_LG1K \
      ARCH_HISI ARCH_KEEMBAY ARCH_MEDIATEK ARCH_MESON ARCH_MVEBU ARCH_NXP \
      ARCH_MXC ARCH_S32 ARCH_MA35 ARCH_NPCM ARCH_QCOM ARCH_REALTEK \
      ARCH_RENESAS ARCH_ROCKCHIP ARCH_SEATTLE ARCH_INTEL_SOCFPGA \
      ARCH_STM32 ARCH_SYNQUACER ARCH_TEGRA ARCH_TESLA_FSD ARCH_SPRD \
      ARCH_THUNDER ARCH_THUNDER2 ARCH_UNIPHIER ARCH_VISCONTI \
      ARCH_XGENE ARCH_ZYNQMP ETHERNET MTD BLK_DEV_NVME SCSI ATA MMC \
      MEDIA_SUPPORT FB HID I2C SPI GPIOLIB PINCTRL KVM; do
    ./scripts/config --disable "$option"
  done
  ./scripts/config --disable CC_OPTIMIZE_FOR_PERFORMANCE
  ./scripts/config --enable CC_OPTIMIZE_FOR_SIZE
fi
make olddefconfig
# Fail before compilation if a required built-in disappeared through dependencies.
for option in TUN VIRTIO_BLK VIRTIO_NET VIRTIO_CONSOLE VIRTIO_VSOCKETS \
    VIRTIO_FS VIRTIO_PCI VSOCKETS SQUASHFS SQUASHFS_ZSTD DEVTMPFS \
    BINFMT_ELF BINFMT_SCRIPT PROC_FS SYSFS TMPFS UNIX INET IPV6 \
    NETFILTER NETFILTER_XTABLES IP_NF_IPTABLES IP_NF_NAT NF_NAT \
    NETFILTER_XT_TARGET_REDIRECT NETFILTER_XT_MATCH_OWNER; do
  grep -qx "CONFIG_${option}=y" .config || { echo "Missing built-in: $option" >&2; exit 1; }
done
if [[ "$output_arch" == arm64 ]]; then
  for option in ARM_GIC ARM_GIC_V3 ARM_ARCH_TIMER ARM_PSCI_FW PCI_HOST_GENERIC PCI_MSI CC_OPTIMIZE_FOR_SIZE; do
    grep -qx "CONFIG_${option}=y" .config || { echo "Missing ARM64 guest feature: $option" >&2; exit 1; }
  done
fi
make -j"$(nproc)" "$target"
cp "arch/${arch}/boot/${target}" "$output/vmlinux-${output_arch}"
cp .config "$output/kernel-config-${output_arch}"
