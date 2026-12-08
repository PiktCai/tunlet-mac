import Foundation
import SystemConfiguration
import Security

/// Leases the active service proxy configuration after an explicit user action.
struct ProxyLease: Codable, Equatable {
    let serviceID: String
    let previous: Data
    let applied: Data
}

enum ProxyError: LocalizedError {
    case unavailable, conflict, authorization, changed, failed
    var errorDescription: String? {
        switch self {
        case .unavailable: return "没有可用的网络服务。"
        case .conflict: return "当前代理由其他网络服务管理，无法安全切换。"
        case .authorization: return "未获得修改系统网络设置的权限。"
        case .changed: return "代理设置已被其他应用改变，Tunlet 不会覆盖它。"
        case .failed: return "无法更新网络设置，请在系统设置中检查代理。"
        }
    }
}

enum ProxyPolicy {
    static let enableKeys = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "FTPEnable", "GopherEnable",
                            "RTSPEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
    static func hasProxy(_ config: [String: Any]) -> Bool {
        if enableKeys.contains(where: { (config[$0] as? NSNumber)?.boolValue == true }) { return true }
        // Scoped and supplemental configuration may belong to another proxy client.
        for value in config.values {
            if let nested = value as? [String: Any], hasProxy(nested) { return true }
            if let entries = value as? [[String: Any]], entries.contains(where: { hasProxy($0) }) { return true }
        }
        return false
    }
    static func proposed(_ config: [String: Any]) throws -> [String: Any] {
        // Only replace ordinary proxy switches on this service. Preserve all
        // addresses, exceptions, and unrelated settings for exact restoration.
        var next = config
        for key in enableKeys where config[key] != nil { next[key] = 0 }
        next["SOCKSEnable"] = 1
        next["SOCKSProxy"] = "127.0.0.1"
        next["SOCKSPort"] = 11080
        return next
    }
    static func equals(_ left: [String: Any], _ right: [String: Any]) -> Bool {
        NSDictionary(dictionary: left).isEqual(to: right)
    }
    static func isTunletSOCKS(_ config: [String: Any]) -> Bool {
        (config["SOCKSEnable"] as? NSNumber)?.boolValue == true &&
        config["SOCKSProxy"] as? String == "127.0.0.1" &&
        (config["SOCKSPort"] as? NSNumber)?.intValue == 11080
    }
    enum RestoreDecision { case unchanged, restore, relinquish, conflict }
    static func restoreDecision(current: [String: Any], previous: [String: Any], applied: [String: Any]) -> RestoreDecision {
        if equals(current, previous) { return .unchanged }
        if equals(current, applied) { return .restore }
        // A subsequent proxy client has fully taken over. Leave it alone.
        return isTunletSOCKS(current) ? .conflict : .relinquish
    }
    static func encode(_ value: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }
    static func decode(_ value: Data) throws -> [String: Any] {
        guard let dict = try PropertyListSerialization.propertyList(from: value, options: [], format: nil) as? [String: Any] else {
            throw ProxyError.failed
        }
        return dict
    }
}

/// Durable ownership journal, tested independently of system network settings.
final class ProxyLeaseJournal {
    private let file: URL
    init(state: URL) { file = state.appendingPathComponent("gui-proxy-lease.json") }
    var lease: ProxyLease? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(ProxyLease.self, from: data)
    }
    var pending: Bool { FileManager.default.fileExists(atPath: file.path) }
    func begin(serviceID: String, previous: [String: Any], apply: ([String: Any]) throws -> Void) throws {
        guard !pending else { throw ProxyError.changed }
        let next = try ProxyPolicy.proposed(previous)
        let record = ProxyLease(serviceID: serviceID, previous: try ProxyPolicy.encode(previous), applied: try ProxyPolicy.encode(next))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try apply(next)
    }
    func restore(serviceID: String, current: [String: Any], apply: ([String: Any]) throws -> Void) throws {
        guard pending, let record = lease, serviceID == record.serviceID else { throw ProxyError.changed }
        let previous = try ProxyPolicy.decode(record.previous), applied = try ProxyPolicy.decode(record.applied)
        switch ProxyPolicy.restoreDecision(current: current, previous: previous, applied: applied) {
        case .unchanged, .relinquish: break
        case .restore: try apply(previous)
        case .conflict: throw ProxyError.changed
        }
        try FileManager.default.removeItem(at: file)
        let directory = file.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

final class SystemProxy {
    private let journal: ProxyLeaseJournal
    init(state: URL) { journal = ProxyLeaseJournal(state: state) }
    var pending: Bool { journal.pending }

    private func primaryService() throws -> String {
        guard let store = SCDynamicStoreCreate(nil, "Tunlet" as CFString, nil, nil) else { throw ProxyError.unavailable }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
               let id = value["PrimaryService"] as? String { return id }
        }
        throw ProxyError.unavailable
    }

    private func protocolFor(_ prefs: SCPreferences, _ id: String) throws -> SCNetworkProtocol {
        guard let service = SCNetworkServiceCopy(prefs, id as CFString),
              let proxy = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies) else { throw ProxyError.unavailable }
        return proxy
    }

    private func authorized<T>(_ work: (SCPreferences) throws -> T) throws -> T {
        var authorization: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess,
              let authorization else { throw ProxyError.authorization }
        defer { AuthorizationFree(authorization, []) }
        guard let prefs = SCPreferencesCreateWithAuthorization(nil, "Tunlet" as CFString, nil, authorization),
              SCPreferencesLock(prefs, false) else { throw ProxyError.authorization }
        defer { SCPreferencesUnlock(prefs) }
        return try work(prefs)
    }

    private func config(_ proxy: SCNetworkProtocol) -> [String: Any] {
        (SCNetworkProtocolGetConfiguration(proxy) as? [String: Any]) ?? [:]
    }
    private func commit(_ config: [String: Any], proxy: SCNetworkProtocol, prefs: SCPreferences) throws {
        guard SCNetworkProtocolSetConfiguration(proxy, config as CFDictionary),
              SCPreferencesCommitChanges(prefs),
              SCPreferencesApplyChanges(prefs) else { throw ProxyError.failed }
    }
    func enable() throws {
        guard !pending else { throw ProxyError.changed }
        let id = try primaryService()
        try authorized { prefs in
            let proxy = try protocolFor(prefs, id)
            guard SCNetworkProtocolGetEnabled(proxy) else { throw ProxyError.unavailable }
            let previous = config(proxy)
            // A proxy managed outside the primary service is not ours to change.
            if let live = SCDynamicStoreCopyProxies(nil) as? [String: Any],
               ProxyPolicy.hasProxy(live), !ProxyPolicy.hasProxy(previous) {
                throw ProxyError.conflict
            }
            try journal.begin(serviceID: id, previous: previous) {
                try commit($0, proxy: proxy, prefs: prefs)
            }
        }
    }
    func restore() throws {
        guard pending else { return }
        guard let record = journal.lease else { throw ProxyError.changed }
        try authorized { prefs in
            let proxy = try protocolFor(prefs, record.serviceID)
            try journal.restore(serviceID: record.serviceID, current: config(proxy)) {
                try commit($0, proxy: proxy, prefs: prefs)
            }
        }
    }
}
