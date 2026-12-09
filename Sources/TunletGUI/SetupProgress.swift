import Foundation

enum SetupStage: String {
    case initializing, selecting, verifying, assembling, committing, complete, cancelled
    var description: String {
        switch self {
        case .initializing: return "正在准备运行环境…"
        case .selecting: return "正在选择最快的下载源…"
        case .verifying: return "正在校验下载文件…"
        case .assembling: return "正在组装本地运行环境…"
        case .committing: return "正在保存运行环境…"
        case .complete: return "运行环境准备完成"
        case .cancelled: return "正在还原…"
        }
    }
}
enum DownloadKind: String, CaseIterable {
    case client, kernel, base
    var title: String {
        switch self {
        case .client: return "aTrust 客户端"
        case .kernel: return "虚拟机内核"
        case .base: return "开源运行底座"
        }
    }
}
enum DownloadSource: String {
    case official, github, gitee
    var title: String {
        switch self {
        case .official: return "官方 CDN"
        case .github: return "GitHub"
        case .gitee: return "Gitee"
        }
    }
}
struct DownloadSample: Equatable {
    let kind: DownloadKind
    let source: DownloadSource
    let received: Int64
    let total: Int64
}
enum SetupEvent: Equatable {
    case stage(SetupStage), download(DownloadSample), plan([DownloadKind: Int64]), verified(DownloadKind)
}
struct SetupEventParser {
    private var tail = Data()
    mutating func feed(_ bytes: Data) -> [SetupEvent] {
        tail.append(bytes)
        var events: [SetupEvent] = []
        while let newline = tail.firstIndex(of: 10) {
            let line = String(decoding: tail[..<newline], as: UTF8.self)
            tail.removeSubrange(...newline)
            let fields = line.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard fields.first == "TUNLET_SETUP" else { continue }
            if fields.count == 3, fields[1] == "stage", let stage = SetupStage(rawValue: fields[2]) {
                events.append(.stage(stage))
            } else if fields.count == 5, fields[1] == "plan",
                      let client = Int64(fields[2]), let kernel = Int64(fields[3]), let base = Int64(fields[4]),
                      [client, kernel, base].allSatisfy({ $0 >= 0 && $0 < Int64.max / 3 }) {
                events.append(.plan([.client: client, .kernel: kernel, .base: base].filter { $0.value > 0 }))
            } else if fields.count == 3, fields[1] == "verified", let kind = DownloadKind(rawValue: fields[2]) {
                events.append(.verified(kind))
            } else if fields.count == 6, fields[1] == "download",
                      let kind = DownloadKind(rawValue: fields[2]), let source = DownloadSource(rawValue: fields[3]),
                      let received = Int64(fields[4]), let total = Int64(fields[5]),
                      received >= 0, total > 0, received <= total {
                events.append(.download(DownloadSample(kind: kind, source: source, received: received, total: total)))
            }
        }
        if tail.count > 4096 { tail.removeAll() }
        return events
    }
}
struct TransferProgress {
    let sample: DownloadSample
    let speed: Double
    private let time: TimeInterval
    init(sample: DownloadSample, at time: TimeInterval, previous: TransferProgress?) {
        self.sample = sample
        self.time = time
        if let previous, previous.sample.kind == sample.kind, previous.sample.source == sample.source,
           sample.received >= previous.sample.received, time > previous.time {
            let instantaneous = Double(sample.received - previous.sample.received) / (time - previous.time)
            speed = instantaneous == 0 ? 0 : (previous.speed > 0 ? previous.speed * 0.65 + instantaneous * 0.35 : instantaneous)
        } else { speed = 0 }
    }
    var fraction: Double { Double(sample.received) / Double(sample.total) }
    var remaining: TimeInterval? { speed > 0 ? Double(sample.total - sample.received) / speed : nil }
    var bytesLabel: String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return "\(f.string(fromByteCount: sample.received)) / \(f.string(fromByteCount: sample.total))"
    }
    var speedLabel: String {
        guard speed >= 1 else { return "正在等待数据…" }
        return ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
    }
    var remainingLabel: String {
        guard let remaining, remaining.isFinite, remaining < 86400 else { return "预计时间计算中" }
        let seconds = Int(ceil(remaining))
        if seconds < 60 { return "剩余约 \(seconds) 秒" }
        return "剩余约 \(seconds / 60) 分 \(seconds % 60) 秒"
    }
}

struct ParallelProgress {
    var plan: [DownloadKind: Int64] = [:]
    private(set) var transfers: [DownloadKind: TransferProgress] = [:]
    private(set) var verified: Set<DownloadKind> = []
    init(plan: [DownloadKind: Int64] = [:]) { self.plan = plan }
    mutating func update(_ sample: DownloadSample, at time: TimeInterval) {
        guard !verified.contains(sample.kind) else { return }
        plan[sample.kind] = sample.total
        transfers[sample.kind] = TransferProgress(sample: sample, at: time, previous: transfers[sample.kind])
    }
    mutating func finish(_ kind: DownloadKind) { verified.insert(kind) }
    var total: Int64 { plan.values.reduce(0, +) }
    func received(_ kind: DownloadKind) -> Int64 {
        verified.contains(kind) ? (plan[kind] ?? 0) : (transfers[kind]?.sample.received ?? 0)
    }
    var received: Int64 { plan.keys.map { received($0) }.reduce(0, +) }
    var fraction: Double { total > 0 ? Double(received) / Double(total) : 0 }
    var speed: Double { transfers.filter { !verified.contains($0.key) }.values.map(\.speed).reduce(0, +) }
    var remaining: TimeInterval? {
        let pending = plan.keys.filter { !verified.contains($0) }
        let estimates = pending.compactMap { transfers[$0]?.remaining }
        return estimates.count == pending.count ? estimates.max() : nil
    }
    var bytesLabel: String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return "\(f.string(fromByteCount: received)) / \(f.string(fromByteCount: total))"
    }
    var speedLabel: String {
        speed >= 1 ? ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s" : "正在等待数据…"
    }
    var remainingLabel: String {
        guard let remaining, remaining.isFinite, remaining < 86400 else { return "预计时间计算中" }
        let seconds = Int(ceil(remaining))
        return seconds < 60 ? "剩余约 \(seconds) 秒" : "剩余约 \(seconds / 60) 分 \(seconds % 60) 秒"
    }
}
