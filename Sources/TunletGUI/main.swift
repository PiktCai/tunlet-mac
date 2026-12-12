import AppKit
import Foundation
import SwiftUI

struct ConnectionPanel: View {
    @ObservedObject var model: ConnectionModel
    @Environment(\.openWindow) private var openWindow

    private var displayHost: String {
        tunletDisplayHost(model.server)
    }

    private var subtitleText: String {
        if !model.runtimeReady { return "尚未初始化" }
        return displayHost.isEmpty ? "未配置服务器" : displayHost
    }

    private var authPending: Bool {
        [.password, .sms, .save].contains(model.phase)
    }

    private var statusPill: TunletStatusPill {
        if !model.runtimeReady {
            return TunletStatusPill(title: "首次使用", tone: .accent)
        }
        if authPending {
            return TunletStatusPill(title: "等待认证", dotColor: TunletColor.warn, tone: .warn)
        }
        if model.busy {
            return TunletStatusPill(title: model.status, dotColor: TunletColor.accent, tone: .accent)
        }
        if model.monitor.uncertain {
            return TunletStatusPill(title: "状态未知", dotColor: TunletColor.warn, tone: .warn)
        }
        if model.connected {
            return TunletStatusPill(title: "已连接", dotColor: TunletColor.connected, tone: .connected)
        }
        if model.running {
            return TunletStatusPill(title: "未连接", dotColor: TunletColor.warn, tone: .warn)
        }
        return TunletStatusPill(title: "已断开", dotColor: .secondary.opacity(0.55), tone: .neutral)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Tunlet")
                        .font(.system(size: 13, weight: .semibold))
                    Text(subtitleText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)
                statusPill
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .padding(.bottom, 2)

            if model.connected {
                TunletInsetGroup {
                    TunletInsetRow {
                        TunletIconBadge(systemImage: model.proxyState == .active ? "globe" : "network")
                    } center: {
                        Text(model.proxyState == .active ? "系统代理已启用" : (model.proxyPending ? "代理待核对" : (model.tunnelOnly ? "仅连接模式" : "系统代理未启用")))
                            .font(.callout)
                    } trailing: {
                        if let since = model.connectedSince, !model.monitor.uncertain {
                            Text(since, style: .timer)
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .help("本次打开应用后持续确认连接的时长")
                        }
                        if !model.proxyPending && !model.tunnelOnly {
                            Button("启用") { model.enableProxy() }
                                .tunletSecondaryButton(controlSize: .small)
                                .disabled(model.busy || model.monitor.uncertain)
                        }
                    }
                    if model.tunnelOnly {
                        TunletInsetDivider()
                        TunletInsetRow {
                            TunletIconBadge(systemImage: "network")
                        } center: {
                            Text("127.0.0.1:11080").monospacedDigit()
                        } trailing: {
                            TunletCopyPill(text: "127.0.0.1:11080")
                        }
                    }
                }
            }

            if let warning = model.monitor.warning ?? model.proxyState.warning ?? (model.proxyMessage.isEmpty ? nil : model.proxyMessage) {
                TunletNoticeStrip(
                    systemImage: "exclamationmark.triangle.fill",
                    message: warning,
                    tone: .warn
                ) {
                    if !model.busy {
                        Button("诊断") { openDiagnostics() }
                            .tunletSecondaryButton(controlSize: .small)
                    }
                }
            } else if model.busy || model.failed {
                TunletNoticeStrip(
                    systemImage: model.failed ? "exclamationmark.circle.fill" : nil,
                    showsSpinner: model.busy,
                    message: model.message,
                    tone: model.failed ? .danger : .neutral
                )
            }

            VStack(spacing: 8) {
                primaryActionButton
                if model.runtimeReady && !model.onboarding && !model.running && !model.busy {
                    TunnelOnlyModeRow(model: model)
                }
            }

            TunletActions {
                Button { openSettings() } label: {
                    Image(systemName: "gearshape")
                        .accessibilityLabel("设置")
                }
                .tunletSecondaryButton(controlSize: .regular)
                .help("设置")
                .keyboardShortcut(",", modifiers: .command)
                .foregroundStyle(.secondary)

                Button { openDiagnostics() } label: {
                    Label("网络诊断", systemImage: "stethoscope").font(.callout)
                }
                .tunletSecondaryButton()
                .foregroundStyle(.secondary)
                .help("网络诊断与修复")
                Spacer()

                Button { model.quit() } label: {
                    Text("退出").font(.callout).accessibilityLabel("退出 Tunlet")
                }
                    .tunletSecondaryButton(controlSize: .regular)
                    .help("退出 Tunlet")
                    .disabled(model.busy)
            }
        }
        .padding(16)
        .frame(width: 316)
        .onAppear { model.refresh() }
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        if model.onboarding {
            Button { openSettings() } label: {
                Text("开始使用").frame(maxWidth: .infinity)
            }
            .tunletPrimaryButton()
        } else if authPending {
            Button { openAuthentication() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.badge.key.fill")
                        .font(.system(size: 13, weight: .medium))
                    Text("继续认证")
                }
                .frame(maxWidth: .infinity)
            }
            .tunletPrimaryButton()
        } else if !model.runtimeReady {
            Button { openSettings() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 13, weight: .medium))
                    Text("开始设置")
                }
                .frame(maxWidth: .infinity)
            }
            .tunletPrimaryButton()
            .disabled(model.busy)
        } else if model.running {
            Button { model.disconnect() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.circle")
                        .font(.system(size: 13, weight: .medium))
                    Text("断开连接")
                }
                .frame(maxWidth: .infinity)
            }
            .tunletSecondaryButton()
            .disabled(model.busy)
        } else {
            Button {
                if model.canConnect {
                    model.connect()
                    if model.busy || model.failed { openAuthentication() }
                } else {
                    openSettings()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "power")
                        .font(.system(size: 13, weight: .medium))
                    Text(model.tunnelOnly ? "仅连接" : "连接并启用系统代理")
                }
                .frame(maxWidth: .infinity)
            }
            .tunletPrimaryButton()
            .disabled(model.busy || model.refreshing || model.monitor.uncertain)
        }
    }

    private func openDiagnostics() {
        openWindow(id: "diagnostics")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private func openSettings() {
        openWindow(id: "settings")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    private func openAuthentication() {
        openWindow(id: "authentication")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

struct AuthenticationView: View {
    @ObservedObject var model: ConnectionModel
    @Environment(\.dismissWindow) private var dismissWindow
    @FocusState private var focus: Bool

    private var displayHost: String {
        tunletDisplayHost(model.server)
    }

    private var accountSubtitle: String {
        [model.username, displayHost]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 14) {
            switch model.phase {
            case .password:
                authHero(icon: "lock.fill", title: "输入 aTrust 密码", subtitle: accountSubtitle)

                SecureField("aTrust 密码", text: $model.password)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($focus)

                TunletActions {
                    Button { model.cancelInput() } label: {
                        Text("取消").frame(maxWidth: .infinity)
                    }
                    .keyboardShortcut(.cancelAction)
                    .tunletSecondaryButton(controlSize: .large)
                    Button { model.submitPassword() } label: {
                        Text("继续").frame(maxWidth: .infinity)
                    }
                    .keyboardShortcut(.defaultAction)
                    .tunletPrimaryButton(controlSize: .large)
                }

            case .sms:
                authHero(
                    icon: "iphone",
                    title: "输入短信验证码",
                    subtitle: displayHost
                )

                TextField("验证码", text: $model.sms)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .monospacedDigit()
                    .focused($focus)

                TunletActions {
                    Button { model.cancelInput() } label: {
                        Text("取消").frame(maxWidth: .infinity)
                    }
                    .keyboardShortcut(.cancelAction)
                    .tunletSecondaryButton(controlSize: .large)
                    Button { model.submitSMS() } label: {
                        Text("验证").frame(maxWidth: .infinity)
                    }
                    .keyboardShortcut(.defaultAction)
                    .tunletPrimaryButton(controlSize: .large)
                }

            case .save:
                authHero(icon: "checkmark.shield", title: "已连接", subtitle: accountSubtitle)
            default:
                VStack(spacing: 12) {
                    if model.failed {
                        TunletIconBadge(
                            systemImage: "exclamationmark.triangle.fill",
                            tone: .danger,
                            size: .large
                        )
                    } else {
                        ProgressView().controlSize(.regular)
                    }

                    VStack(spacing: 4) {
                        Text(model.message)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(model.failed ? TunletColor.danger : .primary)
                            .multilineTextAlignment(.center)
                        if !accountSubtitle.isEmpty {
                            Text(accountSubtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    if model.busy {
                        TunletStatusPill(
                            title: "可能需要 Touch ID 确认",
                            systemImage: "touchid",
                            tone: .neutral
                        )
                    } else {
                        Button("关闭") { dismissWindow(id: "authentication") }
                            .keyboardShortcut(.defaultAction)
                            .tunletSecondaryButton(controlSize: .regular)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
        .padding(24)
        .frame(width: 360)
        .modifier(PasswordSavePrompt(model: model))
        .onAppear { focus = true }
        .onChange(of: model.phase) { focus = true }
        .onChange(of: model.connected) {
            if model.connected { dismissWindow(id: "authentication") }
        }
    }

    @ViewBuilder
    private func authHero(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            TunletIconBadge(
                systemImage: icon,
                tone: .accent,
                size: .large
            )
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .padding(.top, 2)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }
}

@MainActor
private final class ModeHelpPresentation: ObservableObject {
    @Published var visible = false
}

struct TunnelOnlyModeRow: View {
    @ObservedObject var model: ConnectionModel
    @StateObject private var help = ModeHelpPresentation()

    var body: some View {
        HStack(spacing: 8) {
            Text("仅连接模式")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Toggle("仅连接模式", isOn: $model.tunnelOnly)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(model.running || model.busy)
            Button {
                help.visible.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("仅连接模式说明")
            .help("仅连接模式说明")
            .popover(isPresented: $help.visible, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("仅连接模式").font(.headline)
                    Text("关闭（推荐）：连接时启用系统代理，断开后恢复。")
                    Text("开启：仅建立连接，适合自行配置代理的用户。")
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
                .frame(width: 270)
            }
        }
    }
}

struct OnboardingCompletionView: View {
    @ObservedObject var model: ConnectionModel
    @Environment(\.dismissWindow) private var dismissWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(TunletColor.connected)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.connected ? "连接成功" : "设置完成").font(.title2.weight(.semibold))
                    Text("Tunlet 已准备就绪").foregroundStyle(.secondary)
                }
                Spacer()
            }
            TunletInsetGroup {
                HStack(spacing: 12) {
                    Image(nsImage: TunletMenuIcon.image(connected: model.connected))
                        .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("在菜单栏管理连接").font(.headline)
                        Text("点击屏幕顶部的 Tunlet 隧道图标，即可连接、断开或打开设置。")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
            if !model.proxyMessage.isEmpty {
                TunletNoticeStrip(systemImage: "exclamationmark.triangle", message: model.proxyMessage, tone: .warn)
            }
            Button {
                model.onboardingComplete = false
                dismissWindow(id: "settings")
            } label: { Text("完成").frame(maxWidth: .infinity) }
                .tunletPrimaryButton(controlSize: .large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 440)
    }
}

struct PasswordSavePrompt: ViewModifier {
    @ObservedObject var model: ConnectionModel
    func body(content: Content) -> some View {
        content
            .onAppear { if model.phase == .save { model.confirmPasswordSave = true } }
            .alert("连接成功，保存密码？", isPresented: $model.confirmPasswordSave) {
                Button("使用 Touch ID") { model.submitSave(1) }.keyboardShortcut(.defaultAction)
                Button("自动读取") { model.submitSave(2) }
                Button("不保存", role: .cancel) { model.submitSave(3) }
            } message: {
                Text("密码可保存在 macOS 钥匙串中。推荐每次连接时使用 Touch ID 确认。")
            }
    }
}

struct OnboardingView: View {
    @ObservedObject var model: ConnectionModel
    @FocusState private var focus: Bool
    private var hasAccount: Bool {
        !model.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.runtimeReady ? "连接 Tunlet" : "欢迎使用 Tunlet").font(.title2.weight(.semibold))
                    Text(model.runtimeReady ? "第二步 · 登录" : "第一步 · 准备运行环境").foregroundStyle(.secondary)
                }
                Spacer()
            }
            if !model.runtimeReady || model.phase == .preparing {
                if model.phase == .preparing {
                    SetupProgressView(model: model)
                } else {
                    TunletActions {
                        Button { model.prepare() } label: { Text("开始下载").frame(maxWidth: .infinity) }
                            .tunletPrimaryButton(controlSize: .large)
                            .disabled(model.busy)
                        Button { chooseTunletPackage(model) } label: {
                            Image(systemName: "folder").accessibilityLabel("选择本地安装包")
                        }.tunletSecondaryButton(controlSize: .large).help("选择本地安装包").disabled(model.busy)
                    }
                }
            } else if model.phase == .sms || model.phase == .password {
                VStack(alignment: .leading, spacing: 8) {
                    if model.phase == .sms {
                        Text("输入短信验证码").font(.headline)
                        TextField("验证码", text: $model.sms).textFieldStyle(.roundedBorder).controlSize(.large).focused($focus)
                    } else {
                        Text("输入密码").font(.headline)
                        SecureField("密码", text: $model.password).textFieldStyle(.roundedBorder).controlSize(.large).focused($focus)
                    }
                    TunletActions {
                        Button { model.cancelInput() } label: { Text("取消").frame(maxWidth: .infinity) }
                            .tunletSecondaryButton(controlSize: .large).keyboardShortcut(.cancelAction)
                        Button {
                            if model.phase == .sms { model.submitSMS() } else { model.submitPassword() }
                        } label: { Text("继续").frame(maxWidth: .infinity) }
                            .tunletPrimaryButton(controlSize: .large).keyboardShortcut(.defaultAction)
                    }
                }
            } else if model.busy {
                HStack {
                    if model.phase == .save { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    else { ProgressView().controlSize(.small) }
                    Text(model.phase == .save ? "连接成功" : model.message)
                }
            } else {
                TunletInsetGroup {
                    TunletInsetRow { TunletIconBadge(systemImage: "server.rack") } center: {
                        TextField("vpn.example.edu.cn", text: $model.server).textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel("服务器")
                    }
                    TunletInsetDivider()
                    TunletInsetRow { TunletIconBadge(systemImage: "person") } center: {
                        TextField("账号", text: $model.username).textFieldStyle(.roundedBorder).controlSize(.large)
                    }
                    TunletInsetDivider()
                    TunletInsetRow { TunletIconBadge(systemImage: "lock") } center: {
                        SecureField("密码", text: $model.password).textFieldStyle(.roundedBorder).controlSize(.large)
                    }
                }
                Button {
                    model.connect(manualPassword: true)
                } label: {
                    Text(model.tunnelOnly ? "仅连接" : "连接并启用系统代理").frame(maxWidth: .infinity)
                }
                .tunletPrimaryButton(controlSize: .large)
                .keyboardShortcut(.defaultAction)
                .disabled(!hasAccount || model.password.isEmpty || !model.canConnect)
                TunnelOnlyModeRow(model: model)
                if model.running {
                    Button("停止当前会话并重试") { model.disconnect() }.tunletSecondaryButton()
                }
            }
            if model.failed {
                TunletNoticeStrip(systemImage: "exclamationmark.circle", message: model.message, tone: .danger)
            } else if !model.runtimeReady && !model.busy && !model.settingsNotice.isEmpty {
                Text(model.settingsNotice).font(.caption).foregroundStyle(.secondary)
            }
            if model.runtimeReady && !model.busy {
                Button { model.confirmUninstall = true } label: {
                    Label("清除数据…", systemImage: "trash")
                }
                .tunletSecondaryButton(controlSize: .small)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(24)
        .frame(width: 440)
        .modifier(PasswordSavePrompt(model: model))
        .onChange(of: model.phase) { focus = true }
        .alert("清除运行环境与数据？", isPresented: $model.confirmUninstall) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { model.uninstallRuntime() }
        } message: {
            Text("将删除运行环境、账号、钥匙串密码和缓存。应用本身保留。")
        }
    }
}

@MainActor
private func chooseTunletPackage(_ model: ConnectionModel) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.message = "选择机构提供的 aTrust .deb 或 .zip 安装包"
    if panel.runModal() == .OK, let url = panel.url { model.prepare(package: url) }
}

struct SettingsView: View {
    @ObservedObject var model: ConnectionModel
    @StateObject private var savedFlash = TunletFlashFlag()

    private var canSaveAccount: Bool {
        !model.busy && !model.running &&
        !model.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("账号").font(.headline)
                    Spacer()
                    Button {
                        model.saveAccountSettings()
                        if !model.settingsFailed { savedFlash.trigger() }
                    } label: {
                        if savedFlash.active {
                            Image(systemName: "checkmark").accessibilityLabel("已保存")
                        } else {
                            Text("保存")
                        }
                    }
                    .tunletSecondaryButton(controlSize: .regular)
                    .disabled(!canSaveAccount)
                }
                TunletInsetGroup {
                    TunletInsetRow {
                        TunletIconBadge(systemImage: "server.rack")
                    } center: {
                        TextField("vpn.example.edu.cn", text: $model.server)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.large)
                            .accessibilityLabel("服务器")
                    }
                    TunletInsetDivider()
                    TunletInsetRow {
                        TunletIconBadge(systemImage: "person")
                    } center: {
                        TextField("账号", text: $model.username)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.large)
                            .accessibilityLabel("账号")
                    }
                }
                .disabled(model.busy || model.running)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("运行环境").font(.headline)
                    Spacer()

                }

                if model.phase == .preparing {
                    SetupProgressView(model: model)
                } else if model.runtimeReady {
                    TunletInsetGroup {
                        HStack {
                            Image(systemName: "checkmark.shield")
                                .foregroundStyle(TunletColor.connected)
                            Text("已就绪")
                            Spacer()
                            Menu("重新准备") {
                                Button("下载官方安装包并更新") { model.prepare() }
                                Button("选择本地安装包…") { chooseTunletPackage(model) }
                            }
                            .fixedSize()
                            .disabled(model.busy || model.running || model.refreshing || model.monitor.uncertain)
                            .help("请先停止连接。重新准备会保留账号和钥匙串密码。")
                        }
                    }
                } else {
                    TunletActions {
                        Button { model.prepare() } label: {
                            Text("下载并准备").frame(maxWidth: .infinity)
                        }
                        .tunletPrimaryButton(controlSize: .large)
                        .disabled(model.busy)
                        Button { chooseTunletPackage(model) } label: {
                            Image(systemName: "folder")
                                .frame(width: 22)
                                .accessibilityLabel("本地安装包")
                        }
                        .tunletSecondaryButton(controlSize: .large)
                        .help("选择本地安装包")
                        .disabled(model.busy)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("连接方式").font(.headline)
                TunnelOnlyModeRow(model: model)
            }

            Divider()

            HStack {
                if !model.busy && !model.settingsNotice.isEmpty {
                    Image(systemName: model.settingsFailed ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(model.settingsFailed ? TunletColor.danger : TunletColor.connected)
                    Text(model.settingsNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button { model.confirmUninstall = true } label: {
                    Label("清除数据…", systemImage: "trash")
                }
                .tunletSecondaryButton()
                .disabled(model.busy)
            }
        }
        .padding(24)
        .frame(width: 440)
        .alert("清除运行环境与数据？", isPresented: $model.confirmUninstall) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { model.uninstallRuntime() }
        } message: {
            Text("将删除运行环境、账号、钥匙串密码和缓存。应用本身保留。")
        }
        .onAppear { model.refresh() }
    }

}

struct SetupProgressView: View {
    @ObservedObject var model: ConnectionModel
    private var progressTitle: String {
        if model.cancellingSetup { return "正在取消…" }
        switch model.setupStage {
        case .committing: return "正在保存…"
        case .assembling: return "正在准备…"
        case .verifying: return model.transfer == nil ? "正在准备…" : "正在下载…"
        default: return model.transfer == nil ? "正在准备…" : "正在下载…"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TunletInsetGroup {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(progressTitle)
                        Spacer()
                        if let progress = model.transfer {
                            Text("\(Int(progress.fraction * 100))%").monospacedDigit()
                        }
                    }
                    .font(.callout.weight(.medium))
                    if let progress = model.transfer {
                        ProgressView(value: progress.fraction)
                        HStack {
                            Text(progress.bytesLabel)
                            Spacer()
                            Text(progress.speedLabel)
                            Spacer()
                            Text(progress.remainingLabel)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    } else {
                        ProgressView()
                    }
                    Button { model.cancelPreparation() } label: {
                        Text(model.cancellingSetup ? "正在取消…" : "取消").frame(minWidth: 76)
                    }
                    .tunletSecondaryButton(controlSize: .large)
                    .disabled(!model.canCancelSetup)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

}


#if !TUNLET_UI_PREVIEW
@main
struct TunletGUI: App {
    @StateObject private var model = ConnectionModel()
    var body: some Scene {
        MenuBarExtra {
            ConnectionPanel(model: model)
        } label: {
            Image(nsImage: TunletMenuIcon.image(connected: model.connected))
                .accessibilityLabel("Tunlet，" + model.status)
        }
        .menuBarExtraStyle(.window)
        Window("网络诊断与修复", id: "diagnostics") {
            NetworkDiagnostics(model: model)
        }.windowResizability(.contentSize).defaultLaunchBehavior(.suppressed)
        Window("Tunlet 认证", id: "authentication") {
            AuthenticationView(model: model)
        }.windowStyle(.hiddenTitleBar).windowResizability(.contentSize).defaultLaunchBehavior(.suppressed)
        Window("Tunlet 设置", id: "settings") {
            if model.onboardingComplete {
                OnboardingCompletionView(model: model)
            } else if model.onboarding {
                OnboardingView(model: model)
            } else {
                SettingsView(model: model)
            }
        }.windowStyle(.hiddenTitleBar).windowResizability(.contentSize)
            .commands {
                CommandGroup(replacing: .appTermination) {
                    Button("退出 Tunlet") { model.quit() }.keyboardShortcut("q")
                }
            }
            .defaultLaunchBehavior((!model.runtimeReady || model.server.isEmpty || model.username.isEmpty ||
                                    ProcessInfo.processInfo.arguments.contains("--settings")) ? .presented : .suppressed)
    }
}

#endif
