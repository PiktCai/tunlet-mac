# 原理与排障

## 运行结构

Virtualization.framework 提供 Linux 虚拟机与 TUN 网络环境。Rust supervisor 调用 aTrust SDK，管理登录、短信验证、Core、Xtunnel 和 SOCKS5 服务。vsock 将接口转发到宿主机回环地址，应用程序通过 `127.0.0.1:11080` 进入隧道。

SOCKS5 只在隧道连接成功后可用。停止脚本会通知 supervisor 断开连接，再停止虚拟机。

## 镜像构建

构建脚本从官方 ARM64 `.deb` 中提取运行文件，并完成以下处理：

- 与已校验的开源运行底座合并，补齐 Linux 动态库
- 使用系统 `libstdc++`
- 加入 `fake-getlogin` 兼容层
- 使用预编译的 Rust supervisor 和 vsock 桥接器
- 构建只读 SquashFS，运行时将写入目录挂载到内存

官方安装包只作为本地构建输入，不会进入 Git 仓库或生成的源码发行包。

## 本机端口

| 地址 | 用途 |
| --- | --- |
| `127.0.0.1:11080` | SOCKS5 代理 |
| `127.0.0.1:54680` | 启停脚本调用的辅助接口 |

## 常见问题

### 安装包校验失败

自动下载使用固定版本和 SHA-256 校验值。校验失败时文件会被删除，不会继续构建。可以稍后重试，或从所在机构的 aTrust 接入页面下载 ARM64 安装包，再选择本地文件安装。

本地安装包可以是 `.deb`，也可以是包含 `aTrustInstaller_arm64.deb` 的 `.zip`。如果机构没有提供适用的版本，可以参考项目已验证的 [aTrust 2.5.16.20 ARM64 安装包](https://atrustcdn.sangfor.com/standard/linux/2.5.16.20/uos/arm64/aTrustInstaller_arm64.deb)（SHA-256：`c8c0c0add77c21abb72ae912b1ac01c2cad6cf0fc439a4b64545100153b0cf31`）。不同机构可能要求不同客户端版本。

### 缺少打包工具或 Swift

图形版已内置这些工具。如果图形版提示缺失，请重新下载安装包。命令行版安装所需工具后重试：

```bash
xcode-select --install
brew install squashfs zstd
```

### 找不到镜像

图形版在设置中重新准备运行环境。

长期安装的用户运行：

```bash
tunlet install
```

源码模式的用户在仓库目录运行：

```bash
./tunlet setup
```

### 登录成功但无法访问目标

图形版先确认菜单栏显示已启用系统代理；仅连接模式以及命令行版需要确认目标程序使用 SOCKS5 代理 `127.0.0.1:11080`，并检查目标资源是否在当前账号的授权范围内。可以直接测试代理：

```bash
curl --socks5-hostname 127.0.0.1:11080 -I https://example.com
```

普通公网资源可能不经过 aTrust 隧道；即使使用 Clash 全局配置，也无法保证目标网站识别为机构 IP。若目标是机构订购的数据库，请优先使用机构提供的正式数据库访问入口。

### 提示密码登录失败

服务器地址需要是完整的 HTTP(S) URL。当前版本允许只输入域名，并会自动补全为 HTTPS，例如 `vpn.example.edu.cn` 会变成 `https://vpn.example.edu.cn`。旧版本遇到 `sdkCode 20001` 时，先运行 `tunlet stop`，更新 Tunlet，再重新输入服务器地址、账号和密码。

`sdkCode 20001` 不是唯一对应某一种错误的代码。地址正确后仍失败，应继续确认账号、密码、所属认证域和服务端允许的客户端版本。

### 没有钥匙串或 Touch ID 功能

安装时会使用系统 Swift 编译器构建本机钥匙串辅助程序。如果安装输出提示找不到 Swift，可以安装 Command Line Tools 后重新运行安装：

```bash
xcode-select --install
tunlet install
```

通过 `tunlet credentials status` 检查当前账号是否保存了密码。Touch ID 被取消、锁定或不可用时，Tunlet 会回退到手动输入密码；不会绕过系统认证。

### 查看磁盘占用

查看已安装运行文件的磁盘占用：

```bash
du -sh "$HOME/Library/Application Support/Tunlet/state/microvm"
```

MicroVM 直接挂载压缩文件，没有解包快照。运行时的可写目录在内存中，停止后释放。安装器留下的内核和根文件系统约 109 MiB，实际大小随构建变化。

只想临时腾出 Tunlet 镜像空间，同时保留命令、账号设置和钥匙串密码：

```bash
tunlet reclaim --dry-run
tunlet reclaim
```

下次使用前运行 `tunlet install` 恢复运行文件。不使用时，`tunlet stop` 会释放虚拟机及其内存。

曾从 Apple Container 版本迁移的用户，若图形版提示存在旧版运行环境，请先使用命令行版卸载，以免遗留旧容器和镜像。

完整删除本项目时，可以运行 `tunlet uninstall`。该命令会删除已安装命令、程序、运行数据和钥匙串密码。

### 虚拟机无法启动

运行 `tunlet status`，然后查看本次日志：

```bash
tail -n 80 "$HOME/Library/Application Support/Tunlet/state/vm.log"
```

源码模式的日志位于 `.local/vm.log`。端口被占用时，先停止另一个 Tunlet 会话。若内核与镜像不匹配，应重新准备运行文件，不要替换成任意容器内核。

## 已知限制

- 只验证了 Apple Silicon 和 ARM64 aTrust 安装包。
- 支持账号密码和短信验证码，其他认证方式尚未实现。
- aTrust 升级后可能需要重新验证兼容性。
- SOCKS5 不支持 UDP 转发。

### 开源底座下载缓慢

安装器默认同时探测 GitHub 和 Gitee 的已校验清单，选择响应更快的来源；下载失败会尝试另一可用来源。两者均需匹配程序内置的 SHA-256 校验值。CLI 用户可以临时设置 `TUNLET_DOWNLOAD_SOURCE=github` 或 `gitee` 指定来源。
