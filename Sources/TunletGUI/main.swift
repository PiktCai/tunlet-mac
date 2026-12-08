import AppKit
import Foundation
import SwiftUI

@MainActor
final class ConnectionModel: ObservableObject {
    enum Phase { case idle, preparing, starting, password, sms, save, stopping }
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
    var runtimeReady: Bool {
        FileManager.default.fileExists(atPath: state.appendingPathComponent("microvm/rootfs.sqsh").path) &&
        FileManager.default.fileExists(atPath: state.appendingPathComponent("microvm/vmlinux").path) &&
        FileManager.default.isExecutableFile(atPath: state.appendingPathComponent("bin/tunlet-vm").path)
    }
    var busy: Bool { phase != .idle }
    var canConnect: Bool {
        runtimeReady && !busy && !running && !refreshing && !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var status: String {
        if busy { return phase == .preparing ? "正在准备" : (phase == .stopping ? "正在断开" : "正在连接") }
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

    func prepare(package: URL? = nil) {
        guard !busy, !running else { return }
        failed = false; phase = .preparing; message = "正在准备运行文件…"
        let task = makeProcess("setup", extra: package.map { [$0.path] } ?? [])
        let stdin = Pipe(), output = Pipe()
        task.standardInput = stdin; task.standardOutput = output; task.standardError = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
        }
        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self else { return }
                self.phase = .idle
                self.failed = task.terminationStatus != 0 || !self.runtimeReady
                self.message = self.failed ? "准备失败，请检查网络或选择机构提供的安装包。" : "运行环境准备完成"
                self.refresh()
            }
        }
        do {
            try task.run()
            // For an existing runtime answer the rebuild prompt; for a clean setup choose the official package.
            let lines = runtimeReady ? (package == nil ? "y\n1\n" : "y\n") : (package == nil ? "1\n" : "")
            try stdin.fileHandleForWriting.write(contentsOf: Data(lines.utf8))
            stdin.fileHandleForWriting.closeFile()
        } catch { phase = .idle; failed = true; message = "无法开始准备运行环境。" }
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
                proxyMessage = "已恢复原代理设置。"
            } else {
                guard connected else { return }
                try systemProxy.enable()
                proxyMessage = "系统 SOCKS 代理已开启。"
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
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: model.connected ? "checkmark.shield.fill" : "shield")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(model.connected ? Color.green : Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tunlet").font(.headline)
                    Text(model.status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
            }
            if !model.server.isEmpty {
                Text(model.server).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Button {
                if model.running { model.disconnect() }
                else if model.canConnect { model.connect() }
                else { openSettings() }
            } label: {
                Text(model.running ? "断开连接" : (model.runtimeReady ? "连接" : "开始设置"))
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy)
            Divider()
            Toggle("系统代理", isOn: Binding(get: { model.proxyOwned }, set: { _ in model.toggleProxy() }))
                .toggleStyle(.switch)
                .disabled(model.busy || (!model.connected && !model.proxyOwned))
            if !model.proxyMessage.isEmpty {
                Text(model.proxyMessage).font(.caption).foregroundStyle(.secondary)
            }
            if model.busy || model.failed {
                Text(model.message).font(.caption).foregroundStyle(model.failed ? Color.red : Color.secondary)
            }
            if [.password, .sms, .save].contains(model.phase) {
                Button("继续认证…") { openSettings() }
            }
            Divider()
            Button { openSettings() } label: { Label("设置…", systemImage: "gearshape") }
                .buttonStyle(.plain)
            Button { model.quit() } label: { Label("退出 Tunlet", systemImage: "power") }
                .buttonStyle(.plain).disabled(model.busy)
        }.padding(16).frame(width: 295)
        .onAppear { model.refresh() }
    }
    private func openSettings() {
        openWindow(id: "settings")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

struct SettingsView: View {
    @ObservedObject var model: ConnectionModel
    @FocusState private var focus: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 36, weight: .light)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tunlet").font(.largeTitle.weight(.semibold))
                    Text("安全、轻量的远程资源连接").foregroundStyle(.secondary)
                }
                Spacer()
            }
            if !model.runtimeReady || model.phase == .preparing {
                GroupBox("运行环境") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("首次使用需要在本机组装运行文件。Tunlet 不包含 aTrust 闭源安装包。")
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle("我有权使用并在本机运行机构提供的 aTrust 客户端", isOn: $model.licenseAccepted)
                            .toggleStyle(.checkbox)
                        HStack {
                            Button("下载并准备") { model.prepare() }.buttonStyle(.borderedProminent)
                                .disabled(!model.licenseAccepted || model.busy)
                            Button("选择安装包…") { choosePackage() }.disabled(!model.licenseAccepted || model.busy)
                        }
                    }.padding(8)
                }
            } else {
                GroupBox("账号与连接") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("服务器") { TextField("vpn.example.edu.cn", text: $model.server).labelsHidden() }
                        LabeledContent("账号") { TextField("账号", text: $model.username).labelsHidden() }
                    }.textFieldStyle(.roundedBorder).padding(8).disabled(model.busy || model.running)
                }
            }
            if model.phase == .password {
                SecureField("aTrust 密码", text: $model.password).textFieldStyle(.roundedBorder).focused($focus)
                HStack {
                    Button("取消") { model.cancelInput() }
                    Spacer()
                    Button("继续") { model.submitPassword() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            } else if model.phase == .sms {
                TextField("短信验证码", text: $model.sms).textFieldStyle(.roundedBorder).focused($focus)
                HStack {
                    Button("取消") { model.cancelInput() }
                    Spacer()
                    Button("验证") { model.submitSMS() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                }
            } else if model.phase == .save {
                Picker("保存密码", selection: $model.saveMode) {
                    Text("每次 Touch ID 确认（推荐）").tag(1)
                    Text("自动读取").tag(2)
                    Text("不保存").tag(3)
                }.pickerStyle(.radioGroup)
                Button("完成") { model.submitSave() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            } else if model.runtimeReady {
                HStack {
                    Text(model.status).foregroundStyle(.secondary)
                    Spacer()
                    Button(model.running ? "断开连接" : "连接") { model.running ? model.disconnect() : model.connect() }
                        .buttonStyle(.borderedProminent).disabled(model.busy || (!model.running && !model.canConnect))
                }
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.message).font(.callout).foregroundStyle(model.failed ? Color.red : Color.secondary)
                Spacer()
            }
            if model.runtimeReady {
                Divider()
                LabeledContent("本地代理") {
                    Button("127.0.0.1:11080") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("127.0.0.1:11080", forType: .string)
                    }.buttonStyle(.plain).font(.system(.body, design: .monospaced))
                        .help("复制 SOCKS5 地址")
                }
                Toggle("系统代理", isOn: Binding(get: { model.proxyOwned }, set: { _ in model.toggleProxy() }))
                    .disabled(model.busy || (!model.connected && !model.proxyOwned))
                if !model.proxyMessage.isEmpty { Text(model.proxyMessage).font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(24).frame(width: 440)
            .onChange(of: model.phase) { _ in focus = true }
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

@main
struct TunletGUI: App {
    @StateObject private var model = ConnectionModel()
    var body: some Scene {
        MenuBarExtra("Tunlet", systemImage: model.connected ? "checkmark.shield.fill" : "shield") {
            ConnectionPanel(model: model)
        }.menuBarExtraStyle(.window)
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
