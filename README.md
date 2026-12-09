<p align="center">
  <img src="docs/images/icon.png" width="100" alt="Tunlet">
</p>

<h1 align="center">Tunlet</h1>

<p align="center">轻量、原生的 macOS aTrust 连接工具。</p>

<p align="center">
  <a href="https://github.com/PiktCai/tunlet-mac/releases/latest"><strong>下载 Tunlet</strong></a>
  &nbsp; · &nbsp;
  <a href="docs/gui.md">使用指南</a>
  &nbsp; · &nbsp;
  <a href="docs/getting-started.md">命令行版</a>
</p>

<p align="center">Apple Silicon · macOS 27.2+ · MIT License</p>

Tunlet 让你直接从 Mac 菜单栏连接 aTrust，访问机构授权的内部资源。无需安装厂商 macOS 客户端，也无需 Docker、Apple Container 或额外的代理软件。

## 界面预览

<p align="center">
  <img src="docs/images/onboarding.png" width="50%" alt="首次登录界面">
  <img src="docs/images/menu.png" width="36%" alt="菜单栏连接面板">
</p>
<p align="center"><sub>首次登录与日常连接 · 界面示例数据</sub></p>

## 特点

- **轻巧独立**：DMG 约 2 MB，首次使用自动准备运行环境，常规运行文件约 109 MiB。
- **使用简单**：原生 macOS 界面，连接和断开都在菜单栏完成。
- **代理可控**：默认随连接启用系统代理，断开时恢复原设置；也支持仅连接模式。
- **本地凭据**：密码可选择保存在 macOS 钥匙串中，默认使用 Touch ID 确认。
- **不留多余文件**：配置结束后清理安装包及临时文件，应用内可清除运行环境和数据。

## 安装与使用

1. 从 [最新发行版](https://github.com/PiktCai/tunlet-mac/releases/latest) 下载 `Tunlet-*-arm64.dmg`，将 Tunlet 拖入“应用程序”。
2. 打开应用，按引导下载运行环境；也可以选择机构提供的 Linux 安装包。
3. 输入服务器、账号和密码，根据提示完成身份验证。
4. 连接成功后，点击屏幕顶部的 Tunlet 图标即可管理连接。

<p align="center">
  <img src="docs/images/download.png" width="54%" alt="下载运行环境的进度界面">
</p>

> 当前 DMG 适用于 Apple 芯片及 macOS 27.2 或更高版本。应用未经过 Apple 公证，首次打开时系统可能显示安全提示。请从本仓库发行页下载，核对文件校验值；如有疑虑，不要运行。详见 [Apple 的说明](https://support.apple.com/zh-cn/102445)。

## 命令行版

命令行版支持 macOS 13+，适合终端用户或需要自定义代理配置的场景。请先安装 Swift Command Line Tools、SquashFS 和 zstd，然后运行：

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/PiktCai/tunlet-mac/main/install.sh)"
```

```bash
tunlet start    # 连接
tunlet status   # 查看状态
tunlet stop     # 断开
```

详细安装、临时使用、代理配置和卸载方式见[命令行入门指南](docs/getting-started.md)。

## 工作原理

Tunlet 使用 macOS 自带的 Virtualization.framework，在隔离的 Linux 虚拟机中运行 aTrust，并通过本机 SOCKS5 代理（`127.0.0.1:11080`）提供连接。运行文件使用只读压缩格式，不需要额外的容器引擎。

aTrust 安装包不会随本项目分发，而是在用户本机下载并组装。实际可访问的资源由机构的网络策略决定；Tunlet 不绕过身份认证或访问控制。

## 更多信息

- [图形界面使用指南](docs/gui.md)
- [命令行入门指南](docs/getting-started.md)
- [常见问题与排障](docs/troubleshooting.md)
- [运行文件分发](docs/image-distribution.md) · [技术架构](docs/microvm-architecture.md) · [移植思路](docs/porting.md)

## 许可与致谢

项目采用 [MIT License](LICENSE)。感谢 [atrust-lite-gateway](https://github.com/HomoLand/atrust-lite-gateway) 和 [docker-easyconnect](https://github.com/docker-easyconnect/docker-easyconnect) 等开源项目，详见 [NOTICE.md](NOTICE.md)。

Tunlet 是独立开源项目，与深信服无隶属关系。请确认所在机构允许使用相关客户端和服务。
