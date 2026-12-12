import AppKit
import SwiftUI

@main
struct RenderGUI {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard CommandLine.arguments.count >= 2 else { exit(1) }
        if CommandLine.arguments.count == 3, let icon = NSImage(contentsOfFile: CommandLine.arguments[2]) {
            app.applicationIconImage = icon
        }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let ready = ConnectionModel(previewRuntime: true)

        let connected = ConnectionModel(previewRuntime: true, connectedFor: 4500)
        connected.running = true
        connected.connected = true
        connected.proxyState = .active
        connected.message = "本地 SOCKS5 代理可用"

        let initial = ConnectionModel(previewRuntime: false)
        let login = ConnectionModel(previewRuntime: true)
        login.onboarding = true
        login.password = "fixture-password"

        let progressModel = ConnectionModel(previewRuntime: false)
        progressModel.phase = .preparing
        progressModel.setupStage = .verifying
        progressModel.message = "正在并行下载运行资源…"
        var parallel = ParallelProgress(plan: [.client: 120_000_000, .kernel: 14_000_000, .base: 92_800_000])
        parallel.update(DownloadSample(kind: .client, source: .official, received: 74_400_000, total: 120_000_000), at: 10)
        parallel.update(DownloadSample(kind: .client, source: .official, received: 84_000_000, total: 120_000_000), at: 11)
        parallel.update(DownloadSample(kind: .kernel, source: .gitee, received: 14_000_000, total: 14_000_000), at: 10)
        parallel.finish(.kernel)
        parallel.update(DownloadSample(kind: .base, source: .gitee, received: 38_000_000, total: 92_800_000), at: 10)
        parallel.update(DownloadSample(kind: .base, source: .gitee, received: 46_800_000, total: 92_800_000), at: 11)
        progressModel.transfer = parallel

        let auth = ConnectionModel(previewRuntime: true)
        auth.phase = .sms
        auth.sms = "482916"
        auth.message = "请输入手机收到的验证码"

        let authSave = ConnectionModel(previewRuntime: true)
        authSave.phase = .save
        authSave.message = "选择密码保存方式"

        try render(NetworkDiagnostics(model: connected), to: dir.appendingPathComponent("diagnostics.png"), scheme: .light)
        try render(ConnectionPanel(model: ready), to: dir.appendingPathComponent("menu.png"), scheme: .light)
        try render(OnboardingCompletionView(model: connected), to: dir.appendingPathComponent("onboarding-done.png"), scheme: .light)
        try render(ConnectionPanel(model: connected), to: dir.appendingPathComponent("menu-connected.png"), scheme: .light)
        try render(ConnectionPanel(model: ready), to: dir.appendingPathComponent("menu-dark.png"), scheme: .dark)
        try render(OnboardingView(model: initial), to: dir.appendingPathComponent("settings.png"), scheme: .light)
        try render(OnboardingView(model: login), to: dir.appendingPathComponent("onboarding-login.png"), scheme: .light)
        try render(SettingsView(model: ready), to: dir.appendingPathComponent("settings-ready.png"), scheme: .light)
        try render(OnboardingView(model: progressModel), to: dir.appendingPathComponent("settings-progress.png"), scheme: .dark)
        try render(AuthenticationView(model: auth), to: dir.appendingPathComponent("auth.png"), scheme: .light)
        try render(AuthenticationView(model: authSave), to: dir.appendingPathComponent("auth-save.png"), scheme: .light)
    }

    @MainActor static func render<V: View>(_ view: V, to url: URL, scheme: ColorScheme) throws {
        let appearanceName: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)
        NSApplication.shared.appearance = appearance
        let host = NSHostingView(
            rootView: view
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
        )
        host.appearance = appearance
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        host.cacheDisplay(in: host.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url)
    }
}
