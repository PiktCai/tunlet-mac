# Tunlet MicroVM 架构设计（macOS 优先，面向跨平台）

## 整体结构

Tunlet 使用 macOS 原生 `Virtualization.framework`、只读 SquashFS 和 `virtio-vsock`，无需额外安装容器引擎。ARM64 运行文件约 109 MiB，精简内核保留通用网络和虚拟设备支持。

已在 Apple Silicon、macOS 27 上验证真实 aTrust 登录、SOCKS5 和受保护资源访问。macOS 13 为编译部署下限；Intel Mac 尚未实机验证。

```text
Host (macOS 13+, arm64 / x86_64)
├── tunlet-vm        (Swift + Virtualization.framework, ~150 KB)
│   ├── 127.0.0.1:54680 ──(virtio-vsock)──▶ Guest: vsock-bridge ──▶ 127.0.0.1:54680 (helper API)
│   ├── 127.0.0.1:11080 ──(virtio-vsock)──▶ Guest: vsock-bridge ──▶ 127.0.0.1:1080  (SOCKS5)
│   ├── virtiofs (ro)   ──────────────────▶ Guest: /run/tunlet-secrets
│   └── VZNATNetwork    ──────────────────▶ Guest: eth0 (DHCP) ──▶ aTrust tun0 ──▶ 受保护资源
├── vmlinux          (Linux 内核，当前 ARM64 构建约 24 MiB)
└── rootfs.sqsh      (只读 SquashFS，约 85 MiB；运行时写入 tmpfs，停止后释放)
```

## 为什么把“开源底座”与“闭源 `.deb`”拆开

为了在不分发深信服闭源二进制的前提下，让用户本机直接构建 `rootfs.sqsh`：

1. **CI 构建开源底座（参考 [构建流程](../.github/workflows/build-microvm-base.yml)）**：在 GitHub Actions 中针对 `arm64` 和 `amd64` 分别构建：
   - 精简内核 `vmlinux-<arch>`（以通用 ARM64 配置为基础，裁剪物理平台驱动，保留 `TUN`、Virtio、SquashFS、Netfilter 等虚拟机依赖）
   - 开源运行底座 `tunlet-base-<arch>.tar.zst`（包含 `tunlet-supervisor`、`vsock-bridge`、`fake-getlogin.so`、`vm-init.sh`、精简 `busybox/ip/iptables` 及 Debian 基础运行库，**不含任何深信服文件**）
2. **本机秒级拼装（`scripts/assemble-rootfs.sh`）**：用户本机直接用 `ar` + `tar` 解包官方 `.deb`，把 `resources/{bin,lib}` 合并进开源底座后，用 `mksquashfs` 压成只读 `rootfs.sqsh`。

## 转发与回归验证（当前源码版）

Guest 的 vsock 桥接和 SOCKS 转发共用 `scripts/relay.rs`。每层每条连接使用一个工作线程，借助 Linux `poll` 等待双向读写。各方向最多缓冲 16 KiB，写完才读取下一块。单向 EOF 只关闭对端写入方向，反向流量仍可继续。空闲时间按两个方向最后一次进展计算。

在 Linux 上可运行独立的线程数回归测试。它在本机回环建立 64 条 SOCKS 连接，检查线程增量不超过 65（含监听线程），并验证断开后回收连接。

```bash
rustc --edition=2021 --test scripts/supervisor.rs -o /tmp/tunlet-tests
/tmp/tunlet-tests --ignored --exact tests::socks_worker_budget --nocapture
```

在 macOS 上，`scripts/test-microvm-smoke.sh` 可选的第四个参数是本地编译的同架构 Linux 转发器。测试仅在临时镜像中替换组件，使用模拟认证和真实网络转发。常规安装仍使用锁定的已发布底座，更新 Guest 代码需要构建并校验新底座后再发布，不能覆盖既有版本。

## 跨平台演进契约

Guest 侧（`tunlet-supervisor` + `rootfs` 拼装）与宿主机完全解耦，宿主机只需要实现极简隔离后端并将两个端点（控制面 `54680` + 代理面 `11080`）暴露到本机回环：

| 宿主机平台 | 隔离后端 | 传输通道 | 备注 |
| --- | --- | --- | --- |
| macOS (arm64 / x86_64) | `Virtualization.framework` (`Sources/TunletVM`) | `virtio-vsock` → `127.0.0.1` | 优先实现，免 `sudo`、免容器引擎 |
| Linux (arm64 / x86_64) | User/Mount/Net Namespace + `pasta` / `slirp4netns` | Unix Socket / Loopback | 复用宿主机内核，无需 VM |
| Windows (x86_64 / arm64) | 独立极简 WSL2 实例（或后续 WHP） | `AF_VSOCK` / Localhost | 复用同一份 `rootfs` 拼装流程 |
