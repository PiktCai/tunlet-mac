# Tunlet

在 Apple Silicon Mac 上运行轻量 aTrust 隧道。连接成功后，本机开放 SOCKS5 代理，供浏览器、代理客户端或其他程序访问受保护资源。

> 本项目不包含深信服 aTrust 安装包、许可证、账号、密码或预构建镜像。请确认所在机构允许使用相应客户端和网络服务。

## 原理

```text
应用程序 → SOCKS5 127.0.0.1:11080
                    ↓
             MicroVM 中的 Tunlet
                    ↓
             aTrust 隧道 → 受保护资源
```

Tunlet 从官方 Linux 安装包提取运行组件，在 macOS 原生虚拟机中运行。Rust supervisor 负责登录、短信验证和 SOCKS5，vsock 将接口转发到宿主机。压缩根文件系统只读挂载，运行时写入内存，停止后释放。

## 图形界面（推荐）

适用于 Apple Silicon Mac。当前图形版为预览发行版，在 macOS 27 上测试；发行包的最低系统版本见 Release 说明。

从 [GUI 预览发行版](https://github.com/PiktCai/tunlet-mac/releases/tag/v0.1.11) 下载 DMG，将 Tunlet 拖入“应用程序”。无需安装 Homebrew、Xcode 或其他代理客户端。

首次打开后依次下载运行环境、登录、选择密码保存方式。日常使用菜单栏图标连接或断开，默认随连接启用系统代理，断开时恢复原设置；高级用户可选择仅连接模式。

详见 [图形界面使用指南](docs/gui.md)。

## 命令行版

适用于 Apple Silicon Mac、macOS 13 或更高版本。需要 Swift Command Line Tools、SquashFS、zstd 和可用的 aTrust 账号：

```bash
xcode-select --install
brew install squashfs zstd
```

不熟悉命令行，或准备交给 AI Agent 操作，可阅读[一步步使用指南](docs/getting-started.md)。

### 安装

复制下面一行到终端：

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/PiktCai/tunlet-mac/main/install.sh)"
```

默认使用中文。需要英文界面时运行：

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/PiktCai/tunlet-mac/main/install.sh)" -- --lang en
```

安装器会把源码下载到临时目录，将程序安装到 `~/Library/Application Support/Tunlet`，并在 `~/.local/bin` 创建 `tunlet` 命令；结束后删除下载和构建临时文件，不保留仓库副本，也不需要 `sudo`。希望先审阅脚本时，可直接查看仓库中的 [install.sh](install.sh)。

安装程序会校验下载的[开源内核和底座](https://github.com/PiktCai/tunlet-mac/releases/tag/microvm-base-v2)，再与官方 aTrust 安装包在本机拼装。开源底座自动选择 GitHub 或 Gitee，并以程序内置的 SHA-256 校验值验证。Apple Silicon 可以自动下载已验证版本，也可以使用本地 `.deb` 或 `.zip`；Intel Mac 需要提供机构的 AMD64 `.deb`，尚待实机验证。

也可以克隆仓库后安装：

```bash
git clone --branch main https://github.com/PiktCai/tunlet-mac.git
cd tunlet-mac
./tunlet install
```

重新运行 one-liner 即可更新程序。安装器会编译小型虚拟机启动器和钥匙串辅助程序；已有运行文件可以保留；要使用新版精简内核，请在更新时选择重新构建。

只想临时使用、不安装全局命令，可以在源码目录运行：

```bash
git clone --branch main https://github.com/PiktCai/tunlet-mac.git
cd tunlet-mac
./tunlet setup
./tunlet start
```

使用结束后运行 `./tunlet uninstall`，再删除源码目录。源码模式的数据留在 `.local`，长期安装的数据在应用目录中；两种模式共用本机端口，不能同时连接。

### 安装包来源

优先使用所在机构的 aTrust 接入页面提供的 Linux、UOS 或 ARM64 客户端。如果接入页面没有提供，可以使用项目验证过的 [aTrust 2.5.16.20 ARM64 安装包](https://atrustcdn.sangfor.com/standard/linux/2.5.16.20/uos/arm64/aTrustInstaller_arm64.deb)：

```text
SHA-256: c8c0c0add77c21abb72ae912b1ac01c2cad6cf0fc439a4b64545100153b0cf31
大小：198207056 字节
```

不同服务端可能要求不同客户端版本。已验证版本无法登录时，应改用所在机构提供的安装包。

### 使用

```bash
tunlet start
tunlet status
tunlet stop
```

首次启动时按提示输入服务器、账号、密码和短信验证码。服务器可以输入完整 URL，也可以只输入域名；未写协议时会自动补全为 HTTPS，例如 `vpn.example.edu.cn` 会变成 `https://vpn.example.edu.cn`。服务器与账号保存在本机应用数据目录；短信验证码不会保存。

界面默认使用中文，可以随时切换并保存语言偏好：

```bash
tunlet language en
tunlet language zh
```

只想临时使用另一种语言，可以把 `--lang zh|en` 放在命令前，例如 `tunlet --lang en status`。连接后，将需要访问受保护资源的程序设置为：

```text
类型：SOCKS5
地址：127.0.0.1
端口：11080
```

兼容 Clash 配置格式的客户端可以把下面的地址作为远程配置或订阅导入：

```text
https://raw.githubusercontent.com/PiktCai/tunlet-mac/main/tunlet.yaml
```

GitHub Raw 无法访问时，可以改用 `https://cdn.jsdelivr.net/gh/PiktCai/tunlet-mac@main/tunlet.yaml`。客户端不支持 URL 导入时，再下载 [tunlet.yaml](tunlet.yaml) 作为本地配置。该配置将全部请求交给 Tunlet，不会和原有代理节点合并；实际进入 aTrust 隧道的流量仍由机构的资源访问策略决定。请先连接 Tunlet，再切换到这个配置。

### 密码与 Touch ID

第一次手动登录成功后，Tunlet 会询问是否把密码保存到 macOS 登录钥匙串：

- 默认模式每次读取时请求 Touch ID；不可用时回退到系统登录认证。
- 无感模式无需确认，需要用户明确选择。
- 也可以不保存，每次手动输入。

```bash
tunlet credentials status
tunlet credentials forget
```

### 空间管理

MicroVM 直接挂载压缩文件，不保留解包快照。当前 ARM64 构建的根文件系统约 85 MiB、内核约 24 MiB（合计约 109 MiB），另有很小的启动器和账号设置。运行时分配的内存会在停止后释放，不计入磁盘占用。

急需空间时，可以保留命令、服务器、账号和钥匙串密码，只移除 Tunlet 镜像及临时数据：

```bash
tunlet reclaim --dry-run
tunlet reclaim
```

下次使用前运行 `tunlet install` 恢复运行文件。下载、解包和编译产生的临时文件会自动清理。

### 卸载

```bash
tunlet uninstall --dry-run
tunlet uninstall
```

完整卸载会停止虚拟机，删除 Tunlet 命令、程序、运行文件、本地状态和钥匙串密码。其他程序的数据不会被删除。

## 镜像分发

公开发行物包含 Tunlet 应用、开源内核和运行底座；完整运行镜像只在用户本机组装。迁移方法见[镜像分发](docs/image-distribution.md)。

## 安全与拓展

- 密码通过只读临时共享文件传入虚拟机，读取后立即删除；验证码只用于当次认证。
- 保存的密码位于 macOS 钥匙串，默认读取前需要 Touch ID 或系统认证。
- SOCKS5 和辅助接口只映射到本机回环地址。
- 项目不绕过 MFA、授权或访问控制。

Tunlet 当前只支持 aTrust。这种“隔离环境中运行厂商 Linux 客户端、宿主机使用本地 SOCKS5”的结构也可能适用于其他客户端，感兴趣的开发者可参考[移植思路](docs/porting.md)自行适配。

遇到问题请参阅[原理与排障](docs/troubleshooting.md)。项目基于 [HomoLand/atrust-lite-gateway](https://github.com/HomoLand/atrust-lite-gateway) 的 MIT 许可代码，并参考 [docker-easyconnect/docker-easyconnect](https://github.com/docker-easyconnect/docker-easyconnect) 的 `fake-getlogin` 实现，详见 [NOTICE.md](NOTICE.md)。项目代码采用 [MIT License](LICENSE)，深信服 aTrust 不随仓库分发。
