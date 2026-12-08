import AppKit
import SwiftUI

@main
struct RenderGUI {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard CommandLine.arguments.count >= 2 else { exit(1) }
        if CommandLine.arguments.count == 3, let icon = NSImage(contentsOfFile: CommandLine.arguments[2]) { app.applicationIconImage = icon }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ready = ConnectionModel(previewRuntime: true)
        let initial = ConnectionModel(previewRuntime: false)
        let auth = ConnectionModel(previewRuntime: true)
        auth.phase = .sms
        auth.message = "请输入手机收到的验证码"
        try render(ConnectionPanel(model: ready), to: dir.appendingPathComponent("menu.png"))
        try render(SettingsView(model: initial), to: dir.appendingPathComponent("settings.png"))
        try render(AuthenticationView(model: auth), to: dir.appendingPathComponent("auth.png"))
    }
    @MainActor static func render<V: View>(_ view: V, to url: URL) throws {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
        host.cacheDisplay(in: host.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }
}
