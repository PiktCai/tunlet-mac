import AppKit
import Network

struct StatusMonitor {
    private(set) var confirmed: TunnelStatus = .stopped
    private(set) var failures = 0
    var uncertain: Bool { failures > 0 }
    var warning: String? {
        failures >= 3 ? "连续多次无法确认连接，已保留代理设置。请检查网络或打开网络诊断。" : nil
    }
    var interval: TimeInterval {
        switch failures {
        case 1: return 1
        case 2: return 2
        case 3...: return 10
        default: return confirmed == .stopped ? 60 : 25
        }
    }
    mutating func observe(_ result: TunnelStatus) {
        if result == .unknown {
            failures = min(failures + 1, 3)
        } else {
            confirmed = result
            failures = 0
        }
    }
}

// One timer shared by manual refreshes, retry backoff, wake and path changes.
// Authentication is driven by process events, so no polling while waiting for input.
@MainActor
final class StatusEvents {
    private let path = NWPathMonitor()
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var callback: (() -> Void)?

    func start(_ refresh: @escaping () -> Void) {
        callback = refresh
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.schedule(after: 0.3) }
        }
        path.pathUpdateHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.schedule(after: 0.3) }
        }
        path.start(queue: .main)
    }

    func schedule(after seconds: TimeInterval) {
        guard callback != nil else { return }
        timer?.invalidate()
        let next = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.callback?() }
        }
        next.tolerance = min(2, seconds * 0.1)
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    deinit {
        path.cancel()
        timer?.invalidate()
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}
