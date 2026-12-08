import Foundation

@main
struct SetupProgressTests {
    static func main() {
        var parser = SetupEventParser()
        precondition(parser.feed(Data("untrusted output\nTUNLET_SETUP:down".utf8)).isEmpty)
        let events = parser.feed(Data("load:client:official:10:100\nTUNLET_SETUP:stage:selecting\nTUNLET_SETUP:download:kernel:gitee:101:100\n".utf8))
        let first = DownloadSample(kind: .client, source: .official, received: 10, total: 100)
        precondition(events == [.download(first), .stage(.selecting)])
        let p1 = TransferProgress(sample: first, at: 1, previous: nil)
        let p2 = TransferProgress(sample: .init(kind: .client, source: .official, received: 30, total: 100), at: 3, previous: p1)
        precondition(p2.fraction == 0.3 && p2.speed == 10 && p2.remaining == 7)
        let stalled = TransferProgress(sample: p2.sample, at: 4, previous: p2)
        precondition(stalled.remaining == nil)
        let retry = TransferProgress(sample: .init(kind: .kernel, source: .gitee, received: 0, total: 200), at: 5, previous: p2)
        precondition(retry.speed == 0 && retry.remaining == nil)
        print("Setup event, transfer speed and ETA tests passed.")
    }
}
