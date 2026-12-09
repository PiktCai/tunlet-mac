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
    @Published var onboarding = false
    @Published var onboardingComplete = false
    @Published var tunnelOnly = UserDefaults.standard.bool(forKey: "tunnelOnly") {
        didSet { UserDefaults.standard.set(tunnelOnly, forKey: "tunnelOnly") }
    }
    @Published var phase: Phase = .idle
    @Published var connected = false
    @Published var running = false
    @Published var message = "正在检查连接状态…"
    @Published var failed = false
    @Published var proxyOwned = false
    @Published var proxyMessage = ""
    @Published var transfer: ParallelProgress?
    @Published var setupStage: SetupStage = .initializing
    @Published var cancellingSetup = false
    @Published var confirmUninstall = false
    @Published var confirmPasswordSave = false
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
    private var enableProxyOnSuccess = false
    private var enteredPasswordPending = false
    private let home = FileManager.default.homeDirectoryForCurrentUser

    var core: URL { Bundle.main.resourceURL!.appendingPathComponent("core") }
    var launcher: URL { core.appendingPathComponent("tunlet") }
    var state: URL { home.appendingPathComponent("Library/Application Support/Tunlet/state") }
    #if TUNLET_UI_PREVIEW
    private var previewRuntime: Bool?
    init(previewRuntime: Bool) {
        self.previewRuntime = previewRuntime
        onboarding = !previewRuntime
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
        onboarding = !runtimeReady || server.isEmpty || username.isEmpty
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
        for key in ["TUNLET_INSTALL_ROOT", "TUNLET_OPERATION_LOCK_PATH", "TUNLET_MICROVM_ASSETS", "ATRUST_SERVER_DEFAULT", "ATRUST_USERNAME_DEFAULT", "TUNLET_GUI_MANUAL_PASSWORD"] {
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
                    self.enableProxyOnSuccess = false
                    self.failed = true; self.message = "无法读取连接状态。"; return
                }
                self.running = status != .stopped
                self.connected = status == .connected
                self.proxyOwned = self.systemProxy.pending
                let shouldEnable = self.enableProxyOnSuccess
                self.enableProxyOnSuccess = false
                if self.connected && shouldEnable && !self.proxyOwned { self.toggleProxy() }
                if self.connected && self.onboarding {
                    self.onboarding = false
                    self.onboardingComplete = true
                }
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
            refreshing = false; enableProxyOnSuccess = false; message = "无法读取 Tunlet 状态。"; failed = true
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

    func connect(manualPassword: Bool = false) {
        guard canConnect, !server.contains("\n"), !username.contains("\n") else { return }
        guard !manualPassword || (!password.isEmpty && !password.contains(where: \.isNewline)) else { return }
        enableProxyOnSuccess = !tunnelOnly
        enteredPasswordPending = manualPassword
        failed = false; phase = .starting; message = "正在连接…"
        parser = GUIEventParser()
        let task = makeProcess("start")
        if manualPassword {
            var env = task.environment ?? [:]
            env["TUNLET_GUI_MANUAL_PASSWORD"] = "1"
            task.environment = env
        }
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
                self.confirmPasswordSave = false
                self.enteredPasswordPending = false
                if exitCode != 0 { self.enableProxyOnSuccess = false; self.failed = true; self.message = "连接未完成，请检查认证信息或停止当前会话后重试。" }
                self.refresh()
            }
        }
        do {
            try task.run()
            send(server + "\n" + username)
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            phase = .idle; process = nil; input = nil; password = ""; enteredPasswordPending = false; enableProxyOnSuccess = false; failed = true; message = "无法启动 Tunlet。"
        }
    }

    private func receive(_ data: Data) {
        guard phase != .idle else { return }
        for event in parser.feed(data) {
            switch event {
            case .keychain: if phase == .starting { message = "正在检查钥匙串…" }
            case .password:
                if phase == .starting {
                    phase = .password; message = "请输入 aTrust 密码"
                    if enteredPasswordPending {
                        enteredPasswordPending = false
                        submitPassword()
                    }
                }
            case .sms: if phase == .starting { phase = .sms; message = "请输入手机收到的验证码" }
            case .save: if phase == .starting { phase = .save; message = "选择密码保存方式"; confirmPasswordSave = true }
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
    func submitSave(_ choice: Int) { guard phase == .save else { return }; confirmPasswordSave = false; phase = .starting; send(String(choice)) }
    func cancelInput() {
        guard phase == .password || phase == .sms || phase == .save else { return }
        if phase == .save { submitSave(3); return }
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
        if FileManager.default.fileExists(atPath: state.appendingPathComponent("legacy-container-runtime").path) {
            settingsFailed = true
            settingsNotice = "检测到旧版容器运行环境，请先使用命令行版卸载。"
            failed = true; message = settingsNotice
            return
        }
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
                    self.onboarding = true
                    self.onboardingComplete = false
                    self.running = false; self.connected = false
                    self.proxyOwned = false; self.proxyMessage = ""
                    self.transfer = nil; self.cancellingSetup = false
                    UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "io.github.piktcai.tunlet.gui")
                    self.tunnelOnly = false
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

            if model.connected {
                TunletInsetGroup {
                    TunletInsetRow {
                        TunletIconBadge(systemImage: model.proxyOwned ? "globe" : "network")
                    } center: {
                        Text(model.proxyOwned ? "系统代理已启用" : (model.tunnelOnly ? "仅连接模式" : "系统代理未启用"))
                            .font(.callout)
                    } trailing: {
                        if !model.proxyOwned && !model.tunnelOnly {
                            Button("启用") { model.toggleProxy() }
                                .tunletSecondaryButton(controlSize: .small)
                                .disabled(model.busy)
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

            if !model.proxyMessage.isEmpty {
                TunletNoticeStrip(
                    systemImage: "exclamationmark.triangle.fill",
                    message: model.proxyMessage,
                    tone: .warn
                ) {
                    if model.proxyOwned && !model.connected && !model.busy {
                        Button("恢复") { model.toggleProxy() }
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

                Spacer()

                Button { model.quit() } label: {
                    Image(systemName: "rectangle.portrait.and.arrow.right").accessibilityLabel("退出 Tunlet")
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
                .accessibilityLabel(model.connected ? "Tunlet，已连接" : "Tunlet，未连接")
        }
        .menuBarExtraStyle(.window)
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
