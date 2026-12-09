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
        print("GUI event tests passed.")
    }
}
