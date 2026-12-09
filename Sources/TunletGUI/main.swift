import AppKit
import Foundation
import SwiftUI

@MainActor
final class ConnectionModel: ObservableObject {
    enum Phase { case idle, preparing, starting, password, sms, save, stopping, uninstalling }
    @Published var server = ""
    @Published var username = ""
    @Published var password = ""
    @Published var sms = ""
    @Published var saveMode = 1
    @Published var phase: Phase = .idle
    @Published var connected = false
    @Published var running = false
    @Published var message = "正在检查连接状态…"
    @Published var failed = false
    @Published var licenseAccepted = false
    @Published var proxyOwned = false
    @Published var proxyMessage = ""
    @Published var transfer: ParallelProgress?
    @Published var setupStage: SetupStage = .initializing
    @Published var cancellingSetup = false
    @Published var confirmUninstall = false
    @Published var settingsNotice = ""
    @Published var settingsFailed = false
    private var setupParser = SetupEventParser()
    private var setupCancelDirectory: URL?
    private lazy var systemProxy = SystemProxy(state: home.appendingPathComponent("Library/Application Support/TunletGUI"))
    private var process: Process?
    private var input: Pipe?
    private var parser = GUIEventParser()
    private var refreshing = false
    private var attemptedRecovery = false
    private var quitAfterStopping = false
    private let home = FileManager.default.homeDirectoryForCurrentUser

    var core: URL { Bundle.main.resourceURL!.appendingPathComponent("core") }
    var launcher: URL { core.appendingPathComponent("tunlet") }
    var state: URL { home.appendingPathComponent("Library/Application Support/Tunlet/state") }
    #if TUNLET_UI_PREVIEW
    private var previewRuntime: Bool?
    init(previewRuntime: Bool) {
        self.previewRuntime = previewRuntime
        server = "https://vpn.example.edu.cn"; username = "demo-user"
        message = "准备就绪"
    }
    #endif
    var runtimeReady: Bool {
        #if TUNLET_UI_PREVIEW
        if let previewRuntime { return previewRuntime }
        #endif
        return FileManager.default.fileExists(atPath: state.appendingPathComponent("microvm/rootfs.sqsh").path) &&
        FileManager.default.fileExists(atPath: state.appendingPathComponent("microvm/vmlinux").path) &&
        FileManager.default.isExecutableFile(atPath: state.appendingPathComponent("bin/tunlet-vm").path)
    }
    var busy: Bool { phase != .idle }
    var canConnect: Bool {
        runtimeReady && !busy && !running && !refreshing && !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var status: String {
        if busy {
            switch phase {
            case .preparing: return "正在准备"
            case .stopping: return "正在断开"
            case .uninstalling: return "正在卸载"
            default: return "正在连接"
            }
        }
        return connected ? "已连接" : (running ? "未连接" : "已断开")
    }

    init() {
        let state = home.appendingPathComponent("Library/Application Support/Tunlet/state")
        server = readSetting(state.appendingPathComponent("server"))
        username = readSetting(state.appendingPathComponent("username"))
        proxyOwned = systemProxy.pending
        if proxyOwned { proxyMessage = "上次代理设置尚未恢复。" }
        refresh()
        _ = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    private func readSetting(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func makeProcess(_ argument: String, extra: [String] = []) -> Process {
        let task = Process()
        task.executableURL = launcher
        task.arguments = ["--lang", "en", argument] + extra
        var env = ProcessInfo.processInfo.environment
        for key in ["TUNLET_INSTALL_ROOT", "TUNLET_OPERATION_LOCK_PATH", "TUNLET_MICROVM_ASSETS", "ATRUST_SERVER_DEFAULT", "ATRUST_USERNAME_DEFAULT"] {
            env.removeValue(forKey: key)
        }
        env["PATH"] = core.appendingPathComponent("tools/bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        env["TUNLET_STATE_DIR"] = state.path
        env["TUNLET_BUNDLED_BIN"] = core.appendingPathComponent("bundled-bin").path
        env["TUNLET_GUI_EVENTS"] = "1"
        env["TUNLET_RUNTIME"] = "microvm"
        env["TERM"] = "dumb"
        env["NO_COLOR"] = "1"
        task.environment = env
        return task
    }

    func refresh() {
        #if TUNLET_UI_PREVIEW
        if previewRuntime != nil { return }
        #endif
        guard !busy, !refreshing else { return }
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
            message = "应用内置组件不完整，请重新安装 Tunlet。"; failed = true; return
        }
        refreshing = true
        let task = makeProcess("status")
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] _ in
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshing = false
                guard let status = TunnelStatus.parse(text) else {
                    self.failed = true; self.message = "无法读取连接状态。"; return
                }
                self.running = status != .stopped
                self.connected = status == .connected
                self.proxyOwned = self.systemProxy.pending
                if self.proxyOwned && !self.connected && !self.attemptedRecovery {
                    self.attemptedRecovery = true
                    self.toggleProxy()
                    if self.proxyOwned { self.proxyMessage += " 请检查系统代理。" }
                }
                if self.connected { self.attemptedRecovery = false }
                if !self.failed || self.connected {
                    self.message = self.connected ? "本地 SOCKS5 代理可用" : (self.running ? "虚拟机已启动，隧道未连接" : (self.runtimeReady ? "准备就绪" : "首次使用需要准备运行环境"))
                }
            }
        }
        do { try task.run() } catch {
            refreshing = false; message = "无法读取 Tunlet 状态。"; failed = true
        }
    }

    var canCancelSetup: Bool {
        phase == .preparing && !cancellingSetup && setupStage != .committing && setupStage != .complete
    }

    func cancelPreparation() {
        guard canCancelSetup, let directory = setupCancelDirectory else { return }
        do {
            try Data().write(to: directory.appendingPathComponent("cancel"), options: .atomic)
            cancellingSetup = true; message = "正在取消并清理临时文件…"
        } catch { message = "无法取消，请稍后重试。" }
    }

    func prepare(package: URL? = nil) {
        guard !busy, !running else { return }
        failed = false; settingsFailed = false; settingsNotice = ""; phase = .preparing; message = "正在准备运行文件…"
        setupParser = SetupEventParser(); transfer = nil; setupStage = .initializing; cancellingSetup = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tunlet-gui-cancel-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { phase = .idle; failed = true; message = "无法创建准备目录。"; settingsNotice = message; settingsFailed = true; return }
        setupCancelDirectory = directory
        let task = makeProcess("setup")
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [core.appendingPathComponent("scripts/gui-setup.sh").path] + (package.map { [$0.path] } ?? [])
        var env = task.environment ?? [:]
        env["TUNLET_SETUP_CANCEL_FILE"] = directory.appendingPathComponent("cancel").path
        task.environment = env
        let stdin = Pipe(), output = Pipe()
        task.standardInput = stdin; task.standardOutput = output; task.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receiveSetup(data) }
        }
        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self else { return }
                let cancelled = self.cancellingSetup && task.terminationStatus != 0
                self.phase = .idle; self.transfer = nil; self.cancellingSetup = false
                self.setupCancelDirectory = nil
                try? FileManager.default.removeItem(at: directory)
                self.failed = !cancelled && (task.terminationStatus != 0 || !self.runtimeReady)
                self.message = cancelled ? "已取消，原有运行环境保持不变。" :
                    (self.failed ? "准备失败，请检查网络或选择机构提供的安装包。" : "运行环境准备完成")
                self.settingsNotice = self.message; self.settingsFailed = self.failed
                // Keep cancellation feedback visible until the user retries.
                if !cancelled { self.refresh() }
            }
        }
        do {
            try task.run()
            // The transaction always prepares a fresh staged runtime.
            if package == nil { try stdin.fileHandleForWriting.write(contentsOf: Data("1\n".utf8)) }
            stdin.fileHandleForWriting.closeFile()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            setupCancelDirectory = nil; phase = .idle; failed = true; message = "无法开始准备运行环境。"; settingsNotice = message; settingsFailed = true
        }
    }

    private func receiveSetup(_ data: Data) {
        guard phase == .preparing else { return }
        for event in setupParser.feed(data) {
            switch event {
            case .stage(let stage):
                setupStage = stage
                if [.assembling, .committing, .complete, .cancelled].contains(stage) { transfer = nil }
                if !cancellingSetup { message = stage.description }
            case .plan(let plan):
                transfer = ParallelProgress(plan: plan)
            case .download(let sample):
                if transfer == nil { transfer = ParallelProgress() }
                transfer?.update(sample, at: ProcessInfo.processInfo.systemUptime)
                if !cancellingSetup { message = "正在下载运行资源…" }
            case .verified(let kind):
                transfer?.finish(kind)
            }
        }
    }

    func connect() {
        guard canConnect, !server.contains("\n"), !username.contains("\n") else { return }
        failed = false; phase = .starting; message = "正在检查钥匙串…"
        parser = GUIEventParser()
        let task = makeProcess("start")
        let pipe = Pipe(), output = Pipe()
        task.standardInput = pipe
        task.standardOutput = output
        task.standardError = output
        process = task; input = pipe
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        task.terminationHandler = { [weak self] task in
            let exitCode = task.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                self.input?.fileHandleForWriting.closeFile()
                self.input = nil; self.process = nil; self.password = ""; self.sms = ""
                self.phase = .idle
                if exitCode != 0 { self.failed = true; self.message = "连接未完成，请检查认证信息或停止当前会话后重试。" }
                self.refresh()
            }
        }
        do {
            try task.run()
            send(server + "\n" + username)
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            phase = .idle; process = nil; input = nil; failed = true; message = "无法启动 Tunlet。"
        }
    }

    private func receive(_ data: Data) {
        guard phase != .idle else { return }
        for event in parser.feed(data) {
            switch event {
            case .keychain: if phase == .starting { message = "正在检查钥匙串…" }
            case .password: if phase == .starting { phase = .password; message = "请输入 aTrust 密码" }
            case .sms: if phase == .starting { phase = .sms; message = "请输入手机收到的验证码" }
            case .save: if phase == .starting { phase = .save; message = "选择密码保存方式" }
            case .starting, .authenticating: if phase == .starting { message = "正在启动并认证…" }
            case .connected: message = "连接成功"
            case .failed: failed = true
            }
        }
    }

    private func send(_ line: String) {
        guard let input else { return }
        do { try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
        catch { failed = true; message = "连接输入通道已关闭。" }
    }
    func submitPassword() {
        guard phase == .password, !password.isEmpty, !password.contains("\n") else { return }
        let value = password; password = ""; phase = .starting; message = "正在认证…"; send(value)
    }
    func submitSMS() {
        guard phase == .sms, (4...8).contains(sms.count), sms.allSatisfy(\.isNumber) else { return }
        let value = sms; sms = ""; phase = .starting; message = "正在验证…"; send(value)
    }
    func submitSave() { guard phase == .save else { return }; phase = .starting; send(String(saveMode)) }
    func cancelInput() {
        guard phase == .password || phase == .sms || phase == .save else { return }
        if phase == .save { saveMode = 3; submitSave(); return }
        phase = .starting; send("")
    }
    func toggleProxy() {
        guard !busy else { return }
        do {
            if systemProxy.pending {
                try systemProxy.restore()
                proxyMessage = ""
            } else {
                guard connected else { return }
                try systemProxy.enable()
                proxyMessage = ""
            }
        } catch { proxyMessage = error.localizedDescription }
        proxyOwned = systemProxy.pending
    }

    func quit() {
        guard !busy else { return }
        if systemProxy.pending {
            toggleProxy()
            guard !proxyOwned else { return }
        }
        if running {
            quitAfterStopping = true
            disconnect()
        } else { NSApplication.shared.terminate(nil) }
    }

    func saveAccountSettings() {
        guard !busy, !running else { return }
        let cleanServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanServer.isEmpty, !cleanUser.isEmpty, !cleanServer.contains(where: \.isNewline),
              !cleanUser.contains(where: \.isNewline) else {
            settingsFailed = true; settingsNotice = "请填写有效的服务器和账号。"; return
        }
        do {
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            for (name, value) in [("server", cleanServer), ("username", cleanUser)] {
                let file = state.appendingPathComponent(name)
                try Data((value + "\n").utf8).write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            server = cleanServer; username = cleanUser; settingsFailed = false
            settingsNotice = "账号设置已保存。"
        } catch { settingsFailed = true; settingsNotice = "无法保存账号设置。" }
    }

    func uninstallRuntime() {
        guard !busy else { return }
        if systemProxy.pending {
            toggleProxy()
            guard !proxyOwned else {
                failed = true; message = "请先恢复系统代理，再卸载运行环境。"; settingsNotice = message; settingsFailed = true
                return
            }
        }
        phase = .uninstalling; message = "正在停止连接并删除运行环境…"; failed = false; settingsFailed = false; settingsNotice = ""
        let task = makeProcess("uninstall")
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [core.appendingPathComponent("scripts/gui-uninstall.sh").path]
        let output = Pipe()
        task.standardOutput = output; task.standardError = output
        output.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self else { return }
                self.phase = .idle
                self.failed = task.terminationStatus != 0
                if !self.failed {
                    self.server = ""; self.username = ""; self.password = ""; self.sms = ""
                    self.licenseAccepted = false; self.saveMode = 1
                    self.running = false; self.connected = false
                    self.proxyOwned = false; self.proxyMessage = ""
                    self.transfer = nil; self.cancellingSetup = false
                    UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "io.github.piktcai.tunlet.gui")
                    self.message = "运行环境和数据已删除，可重新开始使用。"
                    self.settingsNotice = self.message
                } else {
                    self.message = "卸载未完成，请检查系统代理或钥匙串权限后重试。"
                    self.settingsNotice = self.message; self.settingsFailed = true
                    self.refresh()
                }
            }
        }
        do { try task.run() } catch { phase = .idle; failed = true; message = "无法开始卸载。"; settingsNotice = message; settingsFailed = true }
    }

    func disconnect() {
        guard !busy, running else { return }
        if systemProxy.pending {
            toggleProxy()
            guard !proxyOwned else { return }
        }
        phase = .stopping; message = "正在停止虚拟机…"; failed = false
        let task = makeProcess("stop")
        let output = Pipe(); task.standardOutput = output; task.standardError = output
        task.terminationHandler = { [weak self] task in
            _ = output.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                guard let self else { return }
                self.phase = .idle; self.failed = task.terminationStatus != 0
                if self.failed { self.message = "断开失败，请重试。" }
                if self.quitAfterStopping && !self.failed {
                    self.quitAfterStopping = false
                    NSApplication.shared.terminate(nil)
                    return
                }
                self.quitAfterStopping = false
                self.refresh()
            }
        }
        do { try task.run() } catch { phase = .idle; failed = true; message = "无法执行断开操作。" }
    }
}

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

            if model.runtimeReady {
                TunletInsetGroup {
                    TunletInsetRow {
                        TunletIconBadge(
                            systemImage: "globe",
                            tone: model.proxyOwned ? .proxySolid : .neutral
                        )
                    } center: {
                        Text("系统代理")
                            .font(.system(size: 13, weight: .medium))
                    } trailing: {
                        Toggle("系统代理", isOn: Binding(get: { model.proxyOwned }, set: { _ in model.toggleProxy() }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(model.busy || (!model.connected && !model.proxyOwned))
                    }

                    TunletInsetDivider()

                    TunletInsetRow {
                        TunletIconBadge(
                            systemImage: "network",
                            tone: model.connected ? .accent : .neutral
                        )
                    } center: {
                        Text("127.0.0.1:11080")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .lineLimit(1)
                    } trailing: {
                        TunletCopyPill(text: "127.0.0.1:11080")
                    }
                }
            }

            if !model.proxyMessage.isEmpty {
                TunletNoticeStrip(
                    systemImage: "exclamationmark.triangle.fill",
                    message: model.proxyMessage,
                    tone: .warn
                ) {
                    if model.proxyOwned && !model.connected && !model.busy {
                        Button("恢复") { model.toggleProxy() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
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

            primaryActionButton

            HStack {
                Button { openSettings() } label: {
                    Label("设置…", systemImage: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(",", modifiers: .command)
                .foregroundStyle(.secondary)

                Spacer()

                Button("退出") { model.quit() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .disabled(model.busy)
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
        }
        .padding(12)
        .frame(width: 316)
        .onAppear { model.refresh() }
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        if authPending {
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
                    Text("连接")
                }
                .frame(maxWidth: .infinity)
            }
            .tunletPrimaryButton()
            .disabled(model.busy)
        }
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

    private struct SaveOption: Identifiable {
        let id: Int
        let title: String
        let tag: String?
        let subtitle: String
    }

    private let saveOptions: [SaveOption] = [
        SaveOption(id: 1, title: "Touch ID 确认", tag: "推荐", subtitle: "每次连接前请求生物或系统认证"),
        SaveOption(id: 2, title: "自动读取", tag: nil, subtitle: "连接时静默读取，无需确认"),
        SaveOption(id: 3, title: "不保存", tag: nil, subtitle: "仅本次使用，下次手动输入")
    ]

    var body: some View {
        VStack(spacing: 14) {
            switch model.phase {
            case .password:
                authHero(icon: "lock.fill", title: "输入 aTrust 密码", subtitle: accountSubtitle)

                SecureField("aTrust 密码", text: $model.password)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($focus)

                HStack(spacing: 10) {
                    Spacer()
                    Button("取消") { model.cancelInput() }
                        .keyboardShortcut(.cancelAction)
                        .tunletSecondaryButton(controlSize: .regular)
                    Button("继续") { model.submitPassword() }
                        .keyboardShortcut(.defaultAction)
                        .tunletPrimaryButton(controlSize: .regular)
                        .frame(minWidth: 72)
                }
                .padding(.top, 2)

            case .sms:
                authHero(
                    icon: "iphone",
                    title: "输入短信验证码",
                    subtitle: displayHost.isEmpty ? "4–8 位数字" : "\(displayHost) · 4–8 位数字"
                )

                TextField("验证码", text: $model.sms)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .monospacedDigit()
                    .focused($focus)

                HStack(spacing: 10) {
                    Spacer()
                    Button("取消") { model.cancelInput() }
                        .keyboardShortcut(.cancelAction)
                        .tunletSecondaryButton(controlSize: .regular)
                    Button("验证") { model.submitSMS() }
                        .keyboardShortcut(.defaultAction)
                        .tunletPrimaryButton(controlSize: .regular)
                        .frame(minWidth: 72)
                }
                .padding(.top, 2)

            case .save:
                authHero(icon: "touchid", title: "保存密码到钥匙串？", subtitle: "")

                Picker("密码保存方式", selection: $model.saveMode) {
                    ForEach(saveOptions) { option in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option.title + (option.tag.map { "（" + $0 + "）" } ?? ""))
                            Text(option.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(option.id)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack {
                    Spacer()
                    Button("完成") { model.submitSave() }
                        .keyboardShortcut(.defaultAction)
                        .tunletPrimaryButton(controlSize: .regular)
                        .frame(minWidth: 72)
                }
                .padding(.top, 2)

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
        .padding(18)
        .frame(width: 360)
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

struct SettingsView: View {
    @ObservedObject var model: ConnectionModel
    @StateObject private var savedFlash = TunletFlashFlag()

    private var headerStatusPill: TunletStatusPill {
        if model.phase == .preparing {
            return TunletStatusPill(
                title: model.setupStage == .committing ? "正在保存" : "下载中",
                tone: .accent
            )
        }
        if model.runtimeReady {
            return TunletStatusPill(
                title: "已就绪",
                dotColor: TunletColor.connected,
                tone: .connected
            )
        }
        return TunletStatusPill(title: "未初始化", tone: .neutral)
    }

    private var canSaveAccount: Bool {
        !model.busy && !model.running &&
        !model.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                Text("Tunlet")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                headerStatusPill
            }
            .padding(.horizontal, 4)

            // 账号 section
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("账号")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.saveAccountSettings()
                        if !model.settingsFailed {
                            savedFlash.trigger(duration: 1.3)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if savedFlash.active {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("已保存")
                            } else {
                                Text("保存")
                            }
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canSaveAccount)
                }
                .padding(.horizontal, 4)

                TunletInsetGroup {
                    TunletInsetRow {
                        TunletIconBadge(systemImage: "server.rack")
                    } center: {
                        HStack(spacing: 10) {
                            Text("服务器")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 48, alignment: .leading)
                            TextField("vpn.example.edu.cn", text: $model.server)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    TunletInsetDivider()

                    TunletInsetRow {
                        TunletIconBadge(systemImage: "person.fill")
                    } center: {
                        HStack(spacing: 10) {
                            Text("账号")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 48, alignment: .leading)
                            TextField("账号", text: $model.username)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
                .disabled(model.busy || model.running)
            }

            // 运行环境 section
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("运行环境")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.phase == .preparing {
                        setupProgressHeaderPill
                    } else if !model.runtimeReady {
                        TunletStatusPill(title: "本机准备 · 约 109 MB", tone: .neutral)
                    }
                }
                .padding(.horizontal, 4)

                if model.phase == .preparing {
                    setupProgressCard
                } else if model.runtimeReady {
                    TunletInsetGroup {
                        TunletInsetRow {
                            TunletIconBadge(systemImage: "checkmark.circle.fill", tone: .connected)
                        } center: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("MicroVM 已就绪")
                                    .font(.system(size: 13, weight: .medium))
                                Text("只读 SquashFS · 停止后自动释放内存")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        } trailing: {
                            TunletStatusPill(title: "109 MB")
                                .monospacedDigit()
                        }

                        TunletInsetDivider()

                        TunletInsetRow {
                            TunletIconBadge(systemImage: "network", tone: .accent)
                        } center: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("本地 SOCKS5")
                                    .font(.system(size: 13, weight: .medium))
                                Text("127.0.0.1:11080")
                                    .font(.system(size: 11, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        } trailing: {
                            TunletCopyPill(text: "127.0.0.1:11080")
                        }
                    }
                } else {
                    TunletInsetGroup {
                        HStack(spacing: 8) {
                            componentLabel(icon: "shippingbox.fill", title: "aTrust 客户端")
                            componentLabel(icon: "cpu", title: "精简内核")
                            componentLabel(icon: "square.stack.3d.up.fill", title: "开源底座")
                        }
                        .padding(.vertical, 8)

                        TunletInsetDivider(leadingInset: 0)

                        HStack(spacing: 10) {
                            Toggle("我有权使用并在本机运行机构提供的 aTrust 客户端", isOn: $model.licenseAccepted)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12))
                                .disabled(model.busy)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)

                        HStack(spacing: 8) {
                            Button { model.prepare() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text("下载并准备")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .tunletPrimaryButton(controlSize: .regular)
                            .disabled(!model.licenseAccepted || model.busy)

                            Button { choosePackage() } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12, weight: .medium))
                                    Text("本地安装包…")
                                }
                            }
                            .tunletSecondaryButton(controlSize: .regular)
                            .disabled(!model.licenseAccepted || model.busy)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .padding(.top, 2)
                    }
                }
            }

            // Danger zone
            TunletInsetGroup {
                Button {
                    model.confirmUninstall = true
                } label: {
                    TunletInsetRow {
                        TunletIconBadge(systemImage: "trash.fill", tone: .danger)
                    } center: {
                        Text("清除运行环境与数据…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(TunletColor.danger)
                    } trailing: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(model.busy)
            }

            if !model.busy && !model.settingsNotice.isEmpty {
                TunletNoticeStrip(
                    systemImage: model.settingsFailed ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                    message: model.settingsNotice,
                    tone: model.settingsFailed ? .danger : .connected
                )
            }
        }
        .padding(18)
        .frame(width: 460)
        .sheet(isPresented: $model.confirmUninstall) {
            uninstallConfirmationSheet
        }
        .onAppear { model.refresh() }
    }

    private var setupProgressHeaderPill: TunletStatusPill {
        if model.setupStage == .committing {
            return TunletStatusPill(title: "正在保存", tone: .accent)
        }
        if let progress = model.transfer, !progress.plan.isEmpty {
            return TunletStatusPill(
                title: "\(progress.verified.count) / \(progress.plan.count) · \(Int(progress.fraction * 100))%",
                tone: .accent
            )
        }
        return TunletStatusPill(title: model.setupStage.description, tone: .accent)
    }

    @ViewBuilder
    private var setupProgressCard: some View {
        let isCommitting = model.setupStage == .committing
        TunletInsetGroup {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if isCommitting {
                        TunletIconBadge(systemImage: "lock.fill", tone: .accent)
                    } else {
                        ProgressView().controlSize(.small)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.message)
                            .font(.system(size: 13, weight: .medium))
                        Text(
                            isCommitting
                                ? "短暂写入阶段，不可取消"
                                : (model.cancellingSetup ? "正在中止下载并清理临时文件" : "自动择优镜像并校验 SHA-256")
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                if isCommitting {
                    ProgressView(value: 0.96)
                        .tint(TunletColor.accent)
                } else if let progress = model.transfer {
                    ProgressView(value: progress.fraction)
                        .tint(TunletColor.accent)
                } else {
                    ProgressView()
                        .tint(TunletColor.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            if !isCommitting, let progress = model.transfer {
                ForEach(DownloadKind.allCases.filter { progress.plan[$0] != nil }, id: \.self) { kind in
                    TunletInsetDivider(leadingInset: 44)
                    HStack(spacing: 10) {
                        TunletIconBadge(systemImage: icon(for: kind), tone: .neutral, size: .compact)
                        Text(kind.title)
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        if let item = progress.transfers[kind] {
                            TunletStatusPill(title: item.sample.source.title)
                        }
                        if progress.verified.contains(kind) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(TunletColor.connected)
                                .frame(width: 34, alignment: .trailing)
                        } else if let item = progress.transfers[kind] {
                            Text("\(Int(item.fraction * 100))%")
                                .font(.system(size: 12, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        } else {
                            Text("等待中")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }

            TunletInsetDivider(leadingInset: 0)

            HStack(spacing: 8) {
                if isCommitting {
                    Text("SHA-256 全部通过")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else if let progress = model.transfer {
                    Text("\(progress.bytesLabel) · \(progress.speedLabel) · \(progress.remainingLabel)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(model.setupStage.description)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(model.cancellingSetup ? "正在取消…" : "取消") {
                    model.cancelPreparation()
                }
                .tunletSecondaryButton(controlSize: .small)
                .disabled(!model.canCancelSetup)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    private var uninstallConfirmationSheet: some View {
        let items: [(String, String)] = [
            ("cpu", "虚拟机与内核"),
            ("person.fill", "账号与服务器"),
            ("key.fill", "钥匙串密码"),
            ("doc.text", "日志与缓存")
        ]
        return VStack(spacing: 12) {
            TunletIconBadge(
                systemImage: "trash.fill",
                tone: .danger,
                size: .large
            )
            Text("清除运行环境与数据？")
                .font(.system(size: 15, weight: .semibold))

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(items, id: \.1) { icon, label in
                    HStack(spacing: 7) {
                        Image(systemName: icon)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text(label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                }
            }

            Text("先恢复系统代理并停止虚拟机，应用本身保留。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                Button {
                    model.confirmUninstall = false
                } label: {
                    Text("取消").frame(maxWidth: .infinity)
                }
                .tunletSecondaryButton(controlSize: .regular)
                .keyboardShortcut(.cancelAction)

                Button {
                    model.confirmUninstall = false
                    model.uninstallRuntime()
                } label: {
                    Text("清除").frame(maxWidth: .infinity)
                }
                .tunletDestructiveButton(controlSize: .regular)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 18)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(width: 316)
    }

    @ViewBuilder
    private func componentLabel(icon: String, title: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }

    private func icon(for kind: DownloadKind) -> String {
        switch kind {
        case .client: return "shippingbox.fill"
        case .kernel: return "cpu"
        case .base: return "square.stack.3d.up.fill"
        }
    }

    private func choosePackage() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "选择机构提供的 aTrust .deb 或 .zip 安装包"
        if panel.runModal() == .OK, let url = panel.url { model.prepare(package: url) }
    }
}

#if !TUNLET_UI_PREVIEW
@main
struct TunletGUI: App {
    @StateObject private var model = ConnectionModel()
    var body: some Scene {
        MenuBarExtra("Tunlet", systemImage: model.connected ? "checkmark.shield.fill" : "shield") {
            ConnectionPanel(model: model)
        }.menuBarExtraStyle(.window)
        Window("Tunlet 认证", id: "authentication") {
            AuthenticationView(model: model)
        }.windowResizability(.contentSize).defaultLaunchBehavior(.suppressed)
        Window("Tunlet 设置", id: "settings") {
            SettingsView(model: model)
        }.windowResizability(.contentSize)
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
