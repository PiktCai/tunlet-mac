import Foundation

@main
struct ProxyPolicyTests {
    static func main() throws {
        let previous: [String: Any] = ["ExceptionsList": ["localhost", "*.local"], "SOCKSEnable": 0]
        let applied = try ProxyPolicy.proposed(previous)
        precondition(ProxyPolicy.hasProxy(applied))
        precondition(ProxyPolicy.containsTunletSOCKS(["__SCOPED__": ["en0": applied]]))
        precondition(!ProxyPolicy.containsTunletSOCKS(["__SCOPED__": ["en0": previous]]))
        precondition(applied["SOCKSProxy"] as? String == "127.0.0.1")
        precondition(applied["SOCKSPort"] as? Int == 11080)
        precondition(applied["ExceptionsList"] as? [String] == ["localhost", "*.local"])
        let existing: [String: Any] = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7890,
                                       "HTTPSEnable": 1, "ProxyAutoConfigEnable": true,
                                       "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7890]
        let takeover = try ProxyPolicy.proposed(existing)
        precondition(ProxyPolicy.isTunletSOCKS(takeover))
        precondition(takeover["HTTPEnable"] as? Int == 0 && takeover["HTTPSEnable"] as? Int == 0)
        precondition(takeover["ProxyAutoConfigEnable"] as? Int == 0)
        precondition(takeover["HTTPPort"] as? Int == 7890)
        precondition(ProxyPolicy.restoreDecision(current: takeover, previous: existing, applied: takeover) == .restore)
        let thirdParty: [String: Any] = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7891]
        precondition(ProxyPolicy.restoreDecision(current: thirdParty, previous: existing, applied: takeover) == .relinquish)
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
        try reopened.begin(serviceID: "fixture", previous: existing) { current = $0 }
        try reopened.restore(serviceID: "fixture", current: thirdParty) { _ in preconditionFailure("Overwrote new proxy owner") }
        precondition(!reopened.pending)
        try reopened.begin(serviceID: "fixture", previous: existing) { current = $0 }
        try reopened.restore(serviceID: "fixture", current: current) { current = $0 }
        precondition(!reopened.pending && ProxyPolicy.equals(current, existing))
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let file = temp.appendingPathComponent("gui-proxy-lease.json")
        try Data("invalid".utf8).write(to: file)
        precondition(reopened.pending && reopened.validRecord == nil)
        do {
            try reopened.discardInvalidRecord(hasTunletProxy: true)
            preconditionFailure("Cannot forget an active proxy")
        } catch ProxyError.changed {}
        precondition(reopened.pending)
        try reopened.discardInvalidRecord(hasTunletProxy: false)
        precondition(!reopened.pending)
        try reopened.begin(serviceID: "wifi", previous: previous) { current = $0 }
        do {
            try reopened.discardInvalidRecord(hasTunletProxy: false)
            preconditionFailure("Cannot discard a valid record")
        } catch ProxyError.changed {}
        do {
            try reopened.restore(serviceID: "ethernet", current: current) { _ in preconditionFailure("Wrong service") }
            preconditionFailure("Must not restore onto another service")
        } catch ProxyError.changed {}
        precondition(reopened.pending)
        print("Proxy policy and durable ownership tests passed without changing any system settings.")
    }
}
