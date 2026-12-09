# macOS 图形界面

Tunlet GUI 是菜单栏优先的独立 macOS 应用。与命令行版本共享运行数据目录、钥匙串服务和登录流程，但应用不依赖全局 `tunlet` 命令。

## 安装与使用

从 [最新发行版](https://github.com/PiktCai/tunlet-mac/releases/latest) 下载 DMG。当前 DMG 适用于 Apple Silicon、macOS 27.2+，使用临时签名，未经过 Apple 公证。请只从本仓库发行页下载，并核对发行页中的 SHA-256 校验值。若首次打开时系统提示无法验证开发者，请参阅 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)，自行判断是否信任该应用。

1. 打开 Tunlet DMG，将 `Tunlet.app` 拖入 Applications 并打开。
2. 首次使用先下载并准备运行环境，也可选择机构提供的本地安装包。下载显示总进度、速度和预计剩余时间，可取消并清理临时文件。开源底座自动选择可信来源并校验文件；最终保存阶段不可取消。
3. 填写服务器、账号和密码，点击“连接并启用系统代理”。首次认证成功后通过系统弹窗选择是否将密码保存到 macOS 钥匙串（推荐 Touch ID）。
4. 完成后点击菜单栏的隧道图标连接或断开，也可打开设置。断开或正常退出时恢复原来的系统代理。若使用其他代理客户端，打开“仅连接模式”，并使用本地 SOCKS5。

系统代理只会在明确选择连接并启用代理、或单独启用代理后接管当前网络服务；不会退出其他代理程序。如果其他应用随后改变设置，Tunlet 不会覆盖它。意外结束后重新打开应用可恢复残留的设置。系统可能要求网络设置授权。

设置窗口底部的“清除数据…”会先恢复 Tunlet 持有的系统代理并停止虚拟机，再删除运行文件、账号设置、日志和 Tunlet 钥匙串密码。应用本身不会被删除，可以重新初始化；若还要移除应用，将 Tunlet.app 拖入废纸篓即可。

## 开发者构建

仅构建者需要支持 macOS 26 SDK 的 Swift Command Line Tools、Homebrew 提供的 squashfs、zstd 及其库，以及 uv（临时构建 DMG 布局）。应用将这些工具和签名后的本机辅助组件内置，不需要用户另行安装 Homebrew 或完整 Xcode。

```bash
bash scripts/build-gui-dmg.sh
open .local/dist/Tunlet.dmg
bash scripts/test-gui.sh
python3 scripts/collect-gui-sources.py .local/dist/Tunlet-third-party-sources.tar.gz
```

GUI 源码部署下限为 macOS 15；实际应用最低系统版本由构建工具链及打包工具共同决定，并写入应用信息。CLI 的 macOS 13 下限不受影响。发行包在 macOS 27 上验证，同时提供第三方组件的对应源码、许可证和构建配方。
