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

private enum TunletLayout {
    static let spacing: CGFloat = 12
    static let sectionSpacing: CGFloat = 18
    static let padding: CGFloat = 20
}
private extension View {
    @ViewBuilder
    func tunletPrimaryButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { self.buttonStyle(.glassProminent).controlSize(.large) }
        else { self.buttonStyle(.borderedProminent).controlSize(.large) }
        #else
        self.buttonStyle(.borderedProminent).controlSize(.large)
        #endif
    }
}
private struct TunletHeading: View {
    let title: String
    let subtitle: String
    let active: Bool
    var body: some View {
        HStack(spacing: TunletLayout.spacing) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 42, height: 42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                HStack(spacing: 5) {
                    if active {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct ConnectionPanel: View {
    @ObservedObject var model: ConnectionModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: TunletLayout.spacing) {
            TunletHeading(title: "Tunlet", subtitle: model.status, active: model.connected)
            if !model.server.isEmpty {
                Text(model.server).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            }
            if [.password, .sms, .save].contains(model.phase) {
                Button { openAuthentication() } label: {
                    Label("继续认证", systemImage: "person.badge.key").frame(maxWidth: .infinity)
                }.tunletPrimaryButton()
            } else {
                Button {
                    if model.running { model.disconnect() }
                    else if model.canConnect { model.connect(); if model.busy || model.failed { openAuthentication() } }
                    else { openSettings() }
                } label: {
                    Label(model.running ? "断开连接" : (model.runtimeReady ? "连接" : "开始设置"),
                          systemImage: model.running ? "pause.circle" : "power")
                        .frame(maxWidth: .infinity)
                }.tunletPrimaryButton().disabled(model.busy)
            }
            Divider()
            HStack {
                Label("系统代理", systemImage: "network")
                Spacer()
                Toggle("系统代理", isOn: Binding(get: { model.proxyOwned }, set: { _ in model.toggleProxy() }))
                    .labelsHidden().toggleStyle(.switch)
                    .disabled(model.busy || (!model.connected && !model.proxyOwned))
            }
            if !model.proxyMessage.isEmpty {
                Text(model.proxyMessage).font(.caption).foregroundStyle(.secondary)
            }
            if model.busy || model.failed {
                HStack(alignment: .top, spacing: 6) {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text(model.message).font(.caption).foregroundStyle(model.failed ? Color.red : Color.secondary)
                }
            }
            Divider()
            HStack {
                Button { openSettings() } label: { Label("设置…", systemImage: "gearshape") }
                    .buttonStyle(.borderless)
                Spacer()
                Button { model.quit() } label: { Label("退出", systemImage: "power") }
                    .buttonStyle(.borderless).disabled(model.busy)
            }
        }.padding(TunletLayout.padding).frame(width: 310)
        .onAppear { model.refresh() }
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
    var body: some View {
        VStack(alignment: .leading, spacing: TunletLayout.sectionSpacing) {
            TunletHeading(title: "连接认证", subtitle: model.server, active: model.connected)
            switch model.phase {
            case .password:
                SecureField("aTrust 密码", text: $model.password).textFieldStyle(.roundedBorder).focused($focus)
                HStack {
                    Button("取消") { model.cancelInput() }
                    Spacer()
                    Button("继续") { model.submitPassword() }.keyboardShortcut(.defaultAction).tunletPrimaryButton()
                }
            case .sms:
                TextField("短信验证码", text: $model.sms).textFieldStyle(.roundedBorder).focused($focus)
                HStack {
                    Button("取消") { model.cancelInput() }
                    Spacer()
                    Button("验证") { model.submitSMS() }.keyboardShortcut(.defaultAction).tunletPrimaryButton()
                }
            case .save:
                Picker("保存密码", selection: $model.saveMode) {
                    Text("每次 Touch ID 确认（推荐）").tag(1)
                    Text("自动读取").tag(2)
                    Text("不保存").tag(3)
                }.pickerStyle(.radioGroup)
                HStack {
                    Spacer()
                    Button("完成") { model.submitSave() }.keyboardShortcut(.defaultAction).tunletPrimaryButton()
                }
            default:
                HStack {
                    if model.busy { ProgressView().controlSize(.small) }
                    Text(model.message).foregroundStyle(model.failed ? Color.red : Color.secondary)
                }
                if !model.busy {
                    HStack { Spacer(); Button("关闭") { dismissWindow(id: "authentication") }.keyboardShortcut(.defaultAction) }
                }
            }
        }.padding(TunletLayout.padding).frame(width: 380)
        .onChange(of: model.phase) { focus = true }
        .onChange(of: model.connected) {
            if model.connected { dismissWindow(id: "authentication") }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: ConnectionModel
    var body: some View {
        VStack(alignment: .leading, spacing: TunletLayout.sectionSpacing) {
            TunletHeading(title: "Tunlet 设置", subtitle: "账号与运行环境", active: false)
            GroupBox("账号") {
                VStack(alignment: .leading, spacing: TunletLayout.spacing) {
                    LabeledContent("服务器") { TextField("vpn.example.edu.cn", text: $model.server).labelsHidden() }
                    LabeledContent("账号") { TextField("账号", text: $model.username).labelsHidden() }
                    HStack {
                        Text("连接与代理在菜单栏操作。").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("保存") { model.saveAccountSettings() }.tunletPrimaryButton()
                            .disabled(model.busy || model.running || model.server.isEmpty || model.username.isEmpty)
                    }
                }.textFieldStyle(.roundedBorder).padding(8).disabled(model.busy || model.running)
            }
            GroupBox("运行环境") {
                VStack(alignment: .leading, spacing: TunletLayout.spacing) {
                    if model.runtimeReady && model.phase != .preparing {
                        Label("运行环境已就绪", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                        Text("使用菜单栏图标连接或断开。").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("首次使用需要在本机组装运行文件。Tunlet 不包含 aTrust 闭源安装包。")
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle("我有权使用并在本机运行机构提供的 aTrust 客户端", isOn: $model.licenseAccepted)
                            .toggleStyle(.checkbox).disabled(model.busy)
                        if model.phase == .preparing {
                            if let progress = model.transfer {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("下载进度").font(.subheadline.weight(.medium))
                                        Spacer()
                                        Text("\(progress.verified.count) / \(progress.plan.count)").foregroundStyle(.secondary)
                                    }
                                    ProgressView(value: progress.fraction)
                                    ForEach(DownloadKind.allCases.filter { progress.plan[$0] != nil }, id: \.self) { kind in
                                        HStack {
                                            Text(kind.title)
                                            Spacer()
                                            if progress.verified.contains(kind) {
                                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                            } else if let item = progress.transfers[kind] {
                                                Text(item.sample.source.title + " · \(Int(item.fraction * 100))%")
                                            } else { Text("等待中") }
                                        }.font(.caption).foregroundStyle(.secondary)
                                    }
                                    HStack {
                                        Text(progress.bytesLabel)
                                        Spacer()
                                        Text("\(Int(progress.fraction * 100))%")
                                    }.monospacedDigit().font(.caption).foregroundStyle(.secondary)
                                    HStack {
                                        Text(progress.speedLabel)
                                        Spacer()
                                        Text(progress.remainingLabel)
                                    }.monospacedDigit().font(.caption).foregroundStyle(.secondary)
                                }
                            } else { ProgressView().controlSize(.small) }
                            HStack {
                                Spacer()
                                Button(model.cancellingSetup ? "正在取消…" : "取消") { model.cancelPreparation() }
                                    .disabled(!model.canCancelSetup)
                            }
                        } else {
                            HStack {
                                Button("下载并准备") { model.prepare() }.tunletPrimaryButton()
                                    .disabled(!model.licenseAccepted || model.busy)
                                Button("选择安装包…") { choosePackage() }.disabled(!model.licenseAccepted || model.busy)
                            }
                        }
                    }
                    if model.phase == .preparing || model.phase == .uninstalling {
                        Text(model.message).font(.caption).foregroundStyle(model.failed ? Color.red : Color.secondary)
                    }
                }.padding(8)
            }
            if model.runtimeReady {
                GroupBox("高级") {
                    LabeledContent("本地 SOCKS5") {
                        Button("127.0.0.1:11080") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("127.0.0.1:11080", forType: .string)
                        }.buttonStyle(.plain).font(.system(.body, design: .monospaced))
                            .help("复制 SOCKS5 地址")
                    }.padding(8)
                }
            }
            Divider()
            HStack {
                Text("数据管理").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("卸载运行环境与数据…", role: .destructive) { model.confirmUninstall = true }
                    .buttonStyle(.borderless).font(.caption).disabled(model.busy)
            }
            if !model.busy && !model.settingsNotice.isEmpty {
                Text(model.settingsNotice).font(.caption).foregroundStyle(model.settingsFailed ? Color.red : Color.secondary)
            }
        }.padding(TunletLayout.padding).frame(width: 440)
            .alert("卸载运行环境与数据？", isPresented: $model.confirmUninstall) {
                Button("取消", role: .cancel) {}
                Button("卸载", role: .destructive) { model.uninstallRuntime() }
            } message: {
                Text("将停止连接并删除虚拟机、下载文件、账号设置、日志和钥匙串密码。命令行共享的运行数据也会清除，但应用本身仍可重新初始化。")
            }
            .onAppear { model.refresh() }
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
