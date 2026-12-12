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
    @Published var phase: Phase = .idle {
        didSet {
            if phase != .idle { generation += 1 }
            else { events.schedule(after: 2) }
        }
    }
    @Published var connected = false
    @Published var running = false
    @Published var message = "正在检查连接状态…"
    @Published var failed = false
    var proxyPending: Bool { proxyState != .none }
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
    @Published private(set) var refreshing = false
    @Published private(set) var monitor = StatusMonitor()
    @Published private(set) var connectedSince: Date?
    @Published var proxyState = ProxyState.none
    private let events = StatusEvents()
    private var refreshPending = false
    private var generation = 0
    private var attemptedRecovery = false
    private var quitAfterStopping = false
    private var enableProxyOnSuccess = false
    private var enteredPasswordPending = false
    private let home = FileManager.default.homeDirectoryForCurrentUser

    var core: URL { Bundle.main.resourceURL!.appendingPathComponent("core") }
    private lazy var service = TunnelService(core: core, state: state)
    var state: URL { home.appendingPathComponent("Library/Application Support/Tunlet/state") }
    #if TUNLET_UI_PREVIEW
    private var previewRuntime: Bool?
    init(previewRuntime: Bool, connectedFor: TimeInterval? = nil) {
        if let connectedFor { connectedSince = Date().addingTimeInterval(-connectedFor) }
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
        runtimeReady && !busy && !running && !refreshing && !monitor.uncertain && !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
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
        if monitor.uncertain { return "状态未知" }
        return connected ? "已连接" : (running ? "未连接" : "已断开")
    }

    init() {
        let state = home.appendingPathComponent("Library/Application Support/Tunlet/state")
        server = readSetting(state.appendingPathComponent("server"))
        username = readSetting(state.appendingPathComponent("username"))
        onboarding = !runtimeReady || server.isEmpty || username.isEmpty
        checkProxy()
        events.start { [weak self] in self?.refresh() }
        refresh()
    }

    private func readSetting(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func refresh() {
        #if TUNLET_UI_PREVIEW
        if previewRuntime != nil { return }
        #endif
        guard !busy else { return }
        guard !refreshing else { refreshPending = true; return }
        let requestGeneration = generation
        refreshing = true
        service.status { [weak self] result in
            guard let self else { return }
            self.refreshing = false
            defer {
                if self.refreshPending || requestGeneration != self.generation {
                    self.refreshPending = false
                    self.events.schedule(after: 0.2)
                } else {
                    self.events.schedule(after: self.monitor.interval)
                }
            }
            guard !self.busy, requestGeneration == self.generation else { return }
            self.accept(result)
        }
    }

    private func accept(_ result: TunnelStatus) {
        monitor.observe(result)
        checkProxy()
        // A failed probe cannot revoke a lease, switch networks, or consume
        // the explicit request to enable the proxy after a successful login.
        guard !monitor.uncertain else { return }
        running = result != .stopped
        connected = result == .connected
        if !connected { connectedSince = nil }
        else if connectedSince == nil { connectedSince = Date() }
        let shouldEnable = enableProxyOnSuccess
        enableProxyOnSuccess = false
        if connected {
            attemptedRecovery = false
            failed = false
            if shouldEnable && !proxyPending { enableProxy() }
            if onboarding { onboarding = false; onboardingComplete = true }
        } else if proxyPending && !attemptedRecovery {
            attemptedRecovery = true
            restoreProxy()
        }
        if !failed {
            message = connected ? "本地 SOCKS5 代理可用" : (running ? "虚拟机已启动，隧道未连接" : (runtimeReady ? "准备就绪" : "首次使用需要准备运行环境"))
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
        guard !busy, !running, !monitor.uncertain else { return }
        failed = false; settingsFailed = false; settingsNotice = ""; phase = .preparing; message = "正在准备运行文件…"
        setupParser = SetupEventParser(); transfer = nil; setupStage = .initializing; cancellingSetup = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tunlet-gui-cancel-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { phase = .idle; failed = true; message = "无法创建准备目录。"; settingsNotice = message; settingsFailed = true; return }
        setupCancelDirectory = directory
        let task = service.makeProcess("setup")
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
        let task = service.makeProcess("start")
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
        guard phase == .password, !password.isEmpty, !password.contains(where: \.isNewline) else { return }
        let value = password; password = ""; phase = .starting; message = "正在认证…"; send(value)
    }
    func submitSMS() {
        guard phase == .sms, (4...8).contains(sms.count), sms.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        let value = sms; sms = ""; phase = .starting; message = "正在验证…"; send(value)
    }
    func submitSave(_ choice: Int) { guard phase == .save else { return }; confirmPasswordSave = false; phase = .starting; send(String(choice)) }
    func cancelInput() {
        guard phase == .password || phase == .sms || phase == .save else { return }
        if phase == .save { submitSave(3); return }
        phase = .starting; send("")
    }
    func checkProxy() {
        proxyState = systemProxy.inspect()
    }

    func restoreProxy() {
        guard !busy else { return }
        do {
            try systemProxy.restore()
            proxyMessage = ""
        } catch { proxyMessage = error.localizedDescription }
        checkProxy()
    }

    func enableProxy() {
        guard !busy, connected, !monitor.uncertain else { return }
        do {
            try systemProxy.enable()
            proxyMessage = ""
        } catch {
            // If a commit failed, re-read the persisted configuration under a
            // fresh preferences lock. Only the recorded settings may roll back.
            if case ProxyError.failed = error { try? systemProxy.restore() }
            proxyMessage = error.localizedDescription
        }
        checkProxy()
    }

    func discardInvalidRecord() {
        guard !busy else { return }
        do {
            try systemProxy.discardInvalidRecord()
            proxyMessage = ""
        } catch { proxyMessage = error.localizedDescription }
        checkProxy()
    }

    func quit() {
        guard !busy else { return }
        if systemProxy.pending {
            restoreProxy()
            guard !proxyPending else { return }
        }
        if running || monitor.uncertain {
            quitAfterStopping = true
            disconnect()
        } else { NSApplication.shared.terminate(nil) }
    }

    func saveAccountSettings() {
        guard !busy, !running, !monitor.uncertain else { return }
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
            restoreProxy()
            guard !proxyPending else {
                failed = true; message = "请先恢复系统代理，再卸载运行环境。"; settingsNotice = message; settingsFailed = true
                return
            }
        }
        phase = .uninstalling; message = "正在停止连接并删除运行环境…"; failed = false; settingsFailed = false; settingsNotice = ""
        let task = service.makeProcess("uninstall")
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
                    self.running = false; self.connected = false; self.connectedSince = nil
                    self.monitor = StatusMonitor(); self.proxyState = .none
                    self.proxyMessage = ""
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
        guard !busy, running || monitor.uncertain else { return }
        if systemProxy.pending {
            restoreProxy()
            guard !proxyPending else { return }
        }
        enableProxyOnSuccess = false
        phase = .stopping; message = "正在停止虚拟机…"; failed = false
        let task = service.makeProcess("stop")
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
        do { try task.run() } catch { quitAfterStopping = false; phase = .idle; failed = true; message = "无法执行断开操作。" }
    }
}
