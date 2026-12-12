import Foundation
@main
struct GUIEventTests {
    static func main() {
        var parser = GUIEventParser()
        precondition(parser.feed(Data("text TUNLET_EVENT:password\nTUNLET_EVENT:pass".utf8)).isEmpty)
        precondition(parser.feed(Data("word\nTUNLET_EVENT:sms\nunknown\n".utf8)) == [.password, .sms])
        precondition(parser.feed(Data("TUNLET_EVENT:save\nTUNLET_EVENT:connected\n".utf8)) == [.save, .connected])
        precondition(parser.feed(Data("TUNLET_EVENT:invalid\n".utf8)).isEmpty)
        precondition(TunnelStatus.parse("other output\nTUNLET_STATUS:connected\n") == .connected)
        precondition(TunnelStatus.parse("aTrust tunnel: connected") == nil)
        precondition(TunnelStatus.parse("TUNLET_STATUS:connected\nTUNLET_STATUS:stopped") == nil)
        precondition(TunnelStatus.parse("TUNLET_STATUS:unknown") == .unknown)
        precondition(TunnelStatus.parse("TUNLET_STATUS:disconnected") == .disconnected)
        var monitor = StatusMonitor()
        precondition(monitor.interval == 60)
        monitor.observe(.connected)
        precondition(monitor.interval == 25)
        for delay: TimeInterval in [1, 2, 10, 10] {
            monitor.observe(.unknown)
            precondition(monitor.confirmed == .connected && monitor.uncertain && monitor.interval == delay)
            precondition((monitor.warning != nil) == (delay == 10))
        }
        monitor.observe(.connected)
        precondition(!monitor.uncertain && monitor.warning == nil)
        monitor.observe(.disconnected)
        precondition(monitor.confirmed == .disconnected)
        monitor.observe(.stopped)
        precondition(monitor.interval == 60)
        print("GUI event and adaptive retry tests passed.")
    }
}
