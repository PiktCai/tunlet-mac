import Foundation

enum GUIEvent: String {
    case keychain, password, starting, authenticating, sms, save, connected, failed
}

/// The GUI never interprets human-facing output or retains it in its UI state.
struct GUIEventParser {
    private var tail = Data()
    mutating func feed(_ bytes: Data) -> [GUIEvent] {
        tail.append(bytes)
        var events: [GUIEvent] = []
        while let newline = tail.firstIndex(of: 10) {
            let line = String(decoding: tail[..<newline], as: UTF8.self)
            tail.removeSubrange(...newline)
            if line.hasPrefix("TUNLET_EVENT:"),
               let event = GUIEvent(rawValue: String(line.dropFirst("TUNLET_EVENT:".count))) {
                events.append(event)
            }
        }
        if tail.count > 4096 { tail.removeAll() }
        return events
    }
}

enum TunnelStatus: String {
    case stopped, disconnected, connected, unknown
    static func parse(_ text: String) -> TunnelStatus? {
        let statuses = text.split(whereSeparator: \.isNewline).compactMap { line -> TunnelStatus? in
            guard line.hasPrefix("TUNLET_STATUS:") else { return nil }
            return TunnelStatus(rawValue: String(line.dropFirst("TUNLET_STATUS:".count)))
        }
        return statuses.count == 1 ? statuses[0] : nil
    }
}
