# 运行文件分发

MicroVM 不依赖 OCI 仓库。公开 MicroVM 底座发行物分为两部分：

- `vmlinux-<arch>`：Linux 内核。
- `tunlet-base-<arch>.tar.zst`：开源动态库、supervisor、vsock 桥接器和启动脚本。

安装器自动择优使用 GitHub 或 Gitee，并按内置的清单 SHA-256 验证全部下载文件，再与用户提供或从官方 CDN 下载的 aTrust 安装包合并，生成本机的 `rootfs.sqsh`。公开底座不包含深信服文件，最终运行镜像不会公开上传。

## 在自己的设备间迁移

许可允许且芯片架构相同时，可以复制已经组装的运行文件：

```text
~/Library/Application Support/Tunlet/state/microvm/
  vmlinux
  rootfs.sqsh
```

另一台设备仍需安装 Tunlet 图形应用或命令行版及宿主机启动器。账号设置与钥匙串密码应单独配置。不要复制会话令牌、临时凭据或运行日志。

## 维护者构建

[Build MicroVM Base](../.github/workflows/build-microvm-base.yml) 支持手动构建 ARM64 和 AMD64 底座。默认只上传 CI 产物；显式选择 `publish` 才会创建配套发行版，已有发行版不会被覆盖。

本地 Linux 构建使用同一组脚本：

```bash
bash scripts/build-microvm-base.sh dist
bash scripts/build-vm-kernel.sh linux-source.tar.xz dist
```

同架构的 CI 产物需要放入同一目录，包括 `SHA256SUMS-<arch>.txt`。维护者可用本地产物验证源码模式：

```bash
TUNLET_MICROVM_ASSETS=/absolute/path/to/assets ./tunlet setup /absolute/path/to/aTrust.deb
```

一般用户使用 README 中的安装入口即可。

## 国内发行镜像

[Gitee 镜像](https://gitee.com/pikt/tunlet-mac/releases)只同步公开开源底座，不包含 aTrust 文件。维护者可以在本地终端临时设置 `GITEE_TOKEN`，然后运行 `bash scripts/sync-gitee-base.sh microvm-base-v2`。脚本校验 GitHub 的发行资产、同步公开主分支和标签，并在上传后重新读取公开下载文件进行比对。

如需自动同步，可以在 GitHub 仓库 Actions Secrets 中设置 `GITEE_TOKEN`，然后手动运行 “Sync open-source base to Gitee” 工作流；由普通发布事件触发的正式底座发行版也会同步。未设置令牌时工作流不执行写入。
