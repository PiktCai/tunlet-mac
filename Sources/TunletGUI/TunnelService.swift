import Foundation

struct TunnelService {
    let core: URL
    let state: URL
    var launcher: URL { core.appendingPathComponent("tunlet") }

    func makeProcess(_ argument: String, extra: [String] = []) -> Process {
        let task = Process()
        task.executableURL = launcher
        task.arguments = ["--lang", "en", argument] + extra
        var env = ProcessInfo.processInfo.environment
        for key in ["TUNLET_INSTALL_ROOT", "TUNLET_OPERATION_LOCK_PATH", "TUNLET_MICROVM_ASSETS", "ATRUST_SERVER_DEFAULT", "ATRUST_USERNAME_DEFAULT", "TUNLET_GUI_MANUAL_PASSWORD"] {
            env.removeValue(forKey: key)
        }
        env["PATH"] = core.appendingPathComponent("tools/bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        env["TUNLET_STATE_DIR"] = state.path
        env["TUNLET_BUNDLED_BIN"] = core.appendingPathComponent("bundled-bin").path
        env["TUNLET_GUI_EVENTS"] = "1"
        env["TERM"] = "dumb"
        env["NO_COLOR"] = "1"
        task.environment = env
        return task
    }

    @MainActor func status(_ completion: @escaping @MainActor (TunnelStatus) -> Void) {
        let task = makeProcess("status")
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { task in
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let status = task.terminationStatus == 0 ? TunnelStatus.parse(text) : nil
            DispatchQueue.main.async { completion(status ?? .unknown) }
        }
        do { try task.run() } catch { completion(.unknown) }
    }
}
