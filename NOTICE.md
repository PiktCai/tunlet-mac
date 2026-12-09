# 第三方说明

本仓库包含或改编了以下项目的代码：

## aTrust Lite Gateway

- 来源：<https://github.com/HomoLand/atrust-lite-gateway>
- 许可：MIT License
- 用途：aTrust runtime 初始化、Rust supervisor 与相关构建逻辑

原始 MIT 版权声明已保留在根目录 [LICENSE](LICENSE) 中。

## docker-easyconnect fake-getlogin

- 来源：<https://github.com/docker-easyconnect/docker-easyconnect/tree/master/fake-getlogin>
- 许可：WTFPL
- 用途：为无桌面会话的 Linux 环境提供 `getlogin` 兼容层

## Linux 与开源运行底座

Linux 内核按 GPL-2.0-only 分发，原始源码地址和构建配置随底座发行物提供。Debian 运行库和 BusyBox 等组件保留各自许可证；底座内的 `/usr/share/doc` 包含版权声明与软件包版本信息。本项目的 MIT 许可证不替代这些第三方许可证。

## macOS 应用内置压缩工具

GUI 发行包内置 SquashFS Tools（GPL-2.0-or-later）、Zstandard（BSD/GPL）、LZO（GPL-2.0-or-later）、LZ4（BSD-2-Clause）和 XZ Utils（0BSD/GPL 等）。各组件的许可证及确切版本位于应用内的 `Resources/core/tools/licenses`；发行页同时提供对应源码、Homebrew 构建配方和补丁。Tunlet 的 MIT 许可不替代这些许可。

## 深信服 aTrust

深信服 aTrust 是第三方闭源软件，不属于本项目，也不随源码、Release 或镜像分发。用户需自行从有权使用的机构或官方渠道取得安装包，并遵守相应许可和管理规定。
