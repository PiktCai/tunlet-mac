import Foundation

@main
struct ProxyPolicyTests {
    static func main() throws {
        let previous: [String: Any] = ["ExceptionsList": ["localhost", "*.local"], "SOCKSEnable": 0]
        let applied = try ProxyPolicy.proposed(previous)
        precondition(ProxyPolicy.hasProxy(applied))
        precondition(applied["SOCKSProxy"] as? String == "127.0.0.1")
        precondition(applied["SOCKSPort"] as? Int == 11080)
        precondition(applied["ExceptionsList"] as? [String] == ["localhost", "*.local"])
        for config: [String: Any] in [["HTTPEnable": 1], ["ProxyAutoConfigEnable": true], ["__SCOPED__": ["en0": ["SOCKSEnable": 1]]]] {
            do { _ = try ProxyPolicy.proposed(config); preconditionFailure("Overwrote another proxy") }
            catch ProxyError.conflict {}
        }
        precondition(ProxyPolicy.restoreDecision(current: previous, previous: previous, applied: applied) == .unchanged)
        precondition(ProxyPolicy.restoreDecision(current: applied, previous: previous, applied: applied) == .restore)
        var newer = applied
        newer["HTTPEnable"] = 1
        precondition(ProxyPolicy.restoreDecision(current: newer, previous: previous, applied: applied) == .conflict)
        let data = try ProxyPolicy.encode(previous)
        let decoded = try ProxyPolicy.decode(data)
        precondition(ProxyPolicy.equals(previous, decoded))
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let journal = ProxyLeaseJournal(state: temp)
        var current = previous
        try journal.begin(serviceID: "fixture", previous: current) { current = $0 }
        precondition(journal.pending && ProxyPolicy.equals(current, applied))
        let reopened = ProxyLeaseJournal(state: temp)
        // A different application's configuration must not be overwritten.
        do {
            try reopened.restore(serviceID: "fixture", current: newer) { _ in preconditionFailure("Changed another proxy") }
            preconditionFailure("Accepted a conflict")
        } catch ProxyError.changed {}
        precondition(reopened.pending)
        do {
            try reopened.restore(serviceID: "fixture", current: current) { _ in throw ProxyError.failed }
            preconditionFailure("Unexpected commit")
        } catch ProxyError.failed {}
        precondition(reopened.pending)
        try reopened.restore(serviceID: "fixture", current: current) { current = $0 }
        precondition(!reopened.pending && ProxyPolicy.equals(current, previous))
        do {
            try reopened.begin(serviceID: "fixture", previous: current) { _ in throw ProxyError.failed }
            preconditionFailure("Unexpected commit")
        } catch ProxyError.failed {}
        precondition(reopened.pending)
        try reopened.restore(serviceID: "fixture", current: current) { _ in preconditionFailure("No change needed") }
        precondition(!reopened.pending)
        print("Proxy policy and durable ownership tests passed without changing any system settings.")
    }
}
