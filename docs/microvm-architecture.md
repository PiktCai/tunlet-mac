# Tunlet MicroVM 架构设计（macOS 优先，面向跨平台）

## 背景与目标

当前 `main` 分支基于 Apple Container 运行轻量 aTrust 容器，虽已避免在宿主机安装 aTrust，但在实际使用中仍有三项明显限制：

1. **磁盘占用大**：OCI 压缩镜像约 100 MB，但 Apple Container 解包快照约 1.4 GB，加上基础运行组件约 1.5 GB，合计约 3 GB。
2. **宿主机门槛高**：强制要求 Apple Silicon + macOS 26 及以上，且需要额外安装 Apple Container。
3. **跨平台扩展受限**：运行时强绑定 Apple Container CLI。

本分支探索以 **macOS 原生 `Virtualization.framework` + 只读 SquashFS 根文件系统 + `virtio-vsock` 转发** 替代 Apple Container，将整套占用压到约 **150–200 MB**，同时把系统门槛放宽到 **macOS 13+（支持 Apple Silicon 与 Intel Mac）**，并为后续扩展至 Linux / Windows 预留清晰边界。

## 整体结构

> 本分支的安装和启停命令已接入 MicroVM。在 Apple Silicon、macOS 27 上已验证真实 VM 启动、DHCP、API 和 SOCKS/DNS/TLS，以及模拟的登录与短信交互；真实账号登录仍待用户验证。macOS 13 为编译部署下限，Intel Mac 尚待实机验证。

```text
Host (macOS 13+, arm64 / x86_64)
├── tunlet-vm        (Swift + Virtualization.framework, ~150 KB)
│   ├── 127.0.0.1:54680 ──(virtio-vsock)──▶ Guest: vsock-bridge ──▶ 127.0.0.1:54680 (helper API)
│   ├── 127.0.0.1:11080 ──(virtio-vsock)──▶ Guest: vsock-bridge ──▶ 127.0.0.1:1080  (SOCKS5)
│   ├── virtiofs (ro)   ──────────────────▶ Guest: /run/tunlet-secrets
│   └── VZNATNetwork    ──────────────────▶ Guest: eth0 (DHCP) ──▶ aTrust tun0 ──▶ 受保护资源
├── vmlinux          (Linux 内核，当前 ARM64 构建约 62 MiB)
└── rootfs.sqsh      (只读 SquashFS，约 84 MiB；运行时写入 tmpfs，停止后释放)
```

## 为什么把“开源底座”与“闭源 `.deb`”拆开

为了在不分发深信服闭源二进制的前提下，让用户本机**无需安装 Docker 或 Apple Container** 就能构建 `rootfs.sqsh`：

1. **CI 构建开源底座（参考 [构建流程](../.github/workflows/build-microvm-base.yml)）**：在 GitHub Actions 中针对 `arm64` 和 `amd64` 分别构建：
   - 精简内核 `vmlinux-<arch>`（仅开启 `TUN`、`virtio-blk`、`virtio-net`、`virtio-vsock`、`virtio-fs`、`squashfs`、`netfilter`）
   - 开源运行底座 `tunlet-base-<arch>.tar.zst`（包含 `tunlet-supervisor`、`vsock-bridge`、`fake-getlogin.so`、`vm-init.sh`、精简 `busybox/ip/iptables` 及 Debian 基础运行库，**不含任何深信服文件**）
2. **本机秒级拼装（`scripts/assemble-rootfs.sh`）**：用户本机直接用 `ar` + `tar` 解包官方 `.deb`，把 `resources/{bin,lib}` 合并进开源底座后，用 `mksquashfs` 压成只读 `rootfs.sqsh`。

## 跨平台演进契约

Guest 侧（`tunlet-supervisor` + `rootfs` 拼装）与宿主机完全解耦，宿主机只需要实现极简隔离后端并将两个端点（控制面 `54680` + 代理面 `11080`）暴露到本机回环：

| 宿主机平台 | 隔离后端 | 传输通道 | 备注 |
| --- | --- | --- | --- |
| macOS (arm64 / x86_64) | `Virtualization.framework` (`Sources/TunletVM`) | `virtio-vsock` → `127.0.0.1` | 优先实现，免 `sudo`、免容器引擎 |
| Linux (arm64 / x86_64) | User/Mount/Net Namespace + `pasta` / `slirp4netns` | Unix Socket / Loopback | 复用宿主机内核，无需 VM |
| Windows (x86_64 / arm64) | 独立极简 WSL2 实例（或后续 WHP） | `AF_VSOCK` / Localhost | 复用同一份 `rootfs` 拼装流程 |
