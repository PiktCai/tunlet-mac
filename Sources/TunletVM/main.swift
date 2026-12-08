import Darwin
import Foundation
import Virtualization

private enum RunnerError: Error, CustomStringConvertible {
    case invalidArguments(String)
    case missingFile(String)
    case runtimeFailure(String)

    var description: String {
        switch self {
        case .invalidArguments(let msg),
             .missingFile(let msg),
             .runtimeFailure(let msg):
            return msg
        }
    }
}

private struct PortForward {
    let hostAddress: String
    let hostPort: UInt16
    let guestPort: UInt32

    static func parse(_ spec: String) throws -> PortForward {
        let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            throw RunnerError.invalidArguments("Invalid --forward '\(spec)'. Expected host:hostPort:guestPort.")
        }
        let hostAddress = String(parts[0])
        guard hostAddress == "127.0.0.1" else {
            throw RunnerError.invalidArguments("Only 127.0.0.1 loopback forwards are allowed: '\(spec)'.")
        }
        guard let hostPort = UInt16(parts[1]), hostPort > 0 else {
            throw RunnerError.invalidArguments("Invalid host port in '\(spec)'.")
        }
        guard let guestPort = UInt32(parts[2]), guestPort > 0 else {
            throw RunnerError.invalidArguments("Invalid guest vsock port in '\(spec)'.")
        }
        return PortForward(hostAddress: hostAddress, hostPort: hostPort, guestPort: guestPort)
    }
}

private struct RunnerOptions {
    let kernelURL: URL
    let rootfsURL: URL
    let initrdURL: URL?
    let secretDirURL: URL?
    let pidFileURL: URL?
    let cpus: Int
    let memoryMB: UInt64
    let cmdline: String
    let forwards: [PortForward]

    static let usage = """
    Usage:
      tunlet-vm run --kernel <vmlinux> --rootfs <rootfs.sqsh> [options]

    Options:
      --initrd <path>                Optional initrd image
      --secret-dir <dir>             Optional host directory mounted read-only as virtiofs tag 'tunlet-secrets'
      --pid-file <path>              Lock the session and record the runner PID
      --cpus <n>                     vCPU count (default: 2)
      --memory-mb <n>                RAM size in MiB (default: 512)
      --cmdline <args>               Linux kernel command line
      --forward 127.0.0.1:<h>:<g>    Forward host loopback TCP port <h> to guest vsock port <g> (repeatable)
    """

    static func parse(_ arguments: [String]) throws -> RunnerOptions {
        guard let subcommand = arguments.first, subcommand == "run" else {
            throw RunnerError.invalidArguments(usage)
        }

        var kernelPath: String?
        var rootfsPath: String?
        var initrdPath: String?
        var secretDirPath: String?
        var pidFilePath: String?
        var cpus = 2
        var memoryMB: UInt64 = 512
        var cmdline = "console=hvc0 root=/dev/vda ro init=/opt/tunlet/vm-init.sh quiet"
        var forwards: [PortForward] = []

        var index = 1
        while index < arguments.count {
            let option = arguments[index]
            if option == "-h" || option == "--help" {
                throw RunnerError.invalidArguments(usage)
            }
            guard index + 1 < arguments.count else {
                throw RunnerError.invalidArguments("Missing value for \(option).")
            }
            let value = arguments[index + 1]
            switch option {
            case "--kernel":
                kernelPath = value
            case "--rootfs":
                rootfsPath = value
            case "--initrd":
                initrdPath = value
            case "--secret-dir":
                secretDirPath = value
            case "--pid-file":
                pidFilePath = value
            case "--cpus":
                guard let parsed = Int(value), parsed > 0 else {
                    throw RunnerError.invalidArguments("Invalid --cpus value: \(value)")
                }
                cpus = parsed
            case "--memory-mb":
                guard let parsed = UInt64(value), parsed >= 128,
                      parsed <= UInt64.max / (1024 * 1024) else {
                    throw RunnerError.invalidArguments("Invalid --memory-mb value (minimum 128): \(value)")
                }
                memoryMB = parsed
            case "--cmdline":
                cmdline = value
            case "--forward":
                forwards.append(try PortForward.parse(value))
            default:
                throw RunnerError.invalidArguments("Unknown option: \(option)")
            }
            index += 2
        }

        guard let kernelPath else {
            throw RunnerError.invalidArguments("--kernel is required.\n\(usage)")
        }
        guard let rootfsPath else {
            throw RunnerError.invalidArguments("--rootfs is required.\n\(usage)")
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: kernelPath) else {
            throw RunnerError.missingFile("Kernel not found: \(kernelPath)")
        }
        guard fm.fileExists(atPath: rootfsPath) else {
            throw RunnerError.missingFile("Rootfs not found: \(rootfsPath)")
        }

        let initrdURL: URL?
        if let initrdPath {
            guard fm.fileExists(atPath: initrdPath) else {
                throw RunnerError.missingFile("Initrd not found: \(initrdPath)")
            }
            initrdURL = URL(fileURLWithPath: initrdPath)
        } else {
            initrdURL = nil
        }

        let secretDirURL: URL?
        if let secretDirPath {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: secretDirPath, isDirectory: &isDir), isDir.boolValue else {
                throw RunnerError.missingFile("Secret directory not found: \(secretDirPath)")
            }
            secretDirURL = URL(fileURLWithPath: secretDirPath, isDirectory: true)
        } else {
            secretDirURL = nil
        }

        if forwards.isEmpty {
            forwards = [
                try PortForward.parse("127.0.0.1:54680:54680"),
                try PortForward.parse("127.0.0.1:11080:11080")
            ]
        }
        guard Set(forwards.map(\.hostPort)).count == forwards.count else {
            throw RunnerError.invalidArguments("Duplicate host ports are not allowed.")
        }

        return RunnerOptions(
            kernelURL: URL(fileURLWithPath: kernelPath),
            rootfsURL: URL(fileURLWithPath: rootfsPath),
            initrdURL: initrdURL,
            secretDirURL: secretDirURL,
            pidFileURL: pidFilePath.map { URL(fileURLWithPath: $0) },
            cpus: cpus,
            memoryMB: memoryMB,
            cmdline: cmdline,
            forwards: forwards
        )
    }
}

private final class ProcessLease {
    private let file: FileHandle

    init(url: URL) throws {
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw RunnerError.runtimeFailure("Cannot open the session lock.")
        }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw RunnerError.runtimeFailure("A Tunlet VM session is already running.")
        }
        guard fchmod(fd, 0o600) == 0, ftruncate(fd, 0) == 0 else {
            throw RunnerError.runtimeFailure("Cannot update the session lock.")
        }
        try file.write(contentsOf: Data("\(getpid())\n".utf8))
    }
}

@available(macOS 13.0, *)
private final class LoopbackVsockForwarder {
    private let forward: PortForward
    private let vmQueue: DispatchQueue
    private weak var socketDevice: VZVirtioSocketDevice?
    private let acceptQueue: DispatchQueue
    private let relaySlots = DispatchSemaphore(value: 256)
    private var listenFd: Int32 = -1
    private let stateLock = NSLock()
    private var stoppedState = false
    private var stopped: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return stoppedState
        }
        set {
            stateLock.lock()
            stoppedState = newValue
            stateLock.unlock()
        }
    }

    init(forward: PortForward, vmQueue: DispatchQueue, socketDevice: VZVirtioSocketDevice) {
        self.forward = forward
        self.vmQueue = vmQueue
        self.socketDevice = socketDevice
        self.acceptQueue = DispatchQueue(
            label: "io.github.piktcai.tunlet.forward.\(forward.hostPort)",
            qos: .userInitiated
        )
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw RunnerError.runtimeFailure("socket() failed: \(String(cString: strerror(errno)))")
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = forward.hostPort.bigEndian
        inet_pton(AF_INET, forward.hostAddress, &addr.sin_addr)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = String(cString: strerror(errno))
            Darwin.close(fd)
            throw RunnerError.runtimeFailure("bind(\(forward.hostAddress):\(forward.hostPort)) failed: \(err)")
        }

        guard Darwin.listen(fd, 128) == 0 else {
            let err = String(cString: strerror(errno))
            Darwin.close(fd)
            throw RunnerError.runtimeFailure("listen(\(forward.hostPort)) failed: \(err)")
        }

        listenFd = fd
        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFd: fd)
        }
    }

    func stop() {
        stopped = true
        if listenFd >= 0 {
            Darwin.shutdown(listenFd, SHUT_RDWR)
            Darwin.close(listenFd)
            listenFd = -1
        }
    }

    private func acceptLoop(listenFd: Int32) {
        while !stopped {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFd, sockPtr, &clientLen)
                }
            }
            if clientFd < 0 {
                if errno == EINTR {
                    continue
                }
                break
            }
            handleClient(clientFd: clientFd)
        }
    }

    private func handleClient(clientFd: Int32) {
        guard relaySlots.wait(timeout: .now()) == .success else {
            Darwin.close(clientFd)
            return
        }
        let slots = relaySlots
        let guestPort = forward.guestPort
        vmQueue.async { [weak self] in
            guard let self, let device = self.socketDevice else {
                Darwin.close(clientFd)
                slots.signal()
                return
            }
            device.connect(toPort: guestPort) { result in
                switch result {
                case .success(let connection):
                    Self.pump(tcpFd: clientFd, vsockConnection: connection) { slots.signal() }
                case .failure:
                    Darwin.close(clientFd)
                    slots.signal()
                }
            }
        }
    }

    private static func pump(tcpFd: Int32, vsockConnection: VZVirtioSocketConnection, onClose: @escaping () -> Void) {
        SocketRelay(tcpFd: tcpFd, connection: vsockConnection, onClose: onClose).start()
    }
}

// DispatchIO keeps idle connections off the global worker pool. Each direction
// has at most one 16 KiB read outstanding and waits for its writes to drain.
@available(macOS 13.0, *)
private final class SocketRelay {
    private let queue = DispatchQueue(label: "io.github.piktcai.tunlet.relay")
    private let tcp: DispatchIO
    private let vsock: DispatchIO
    private let tcpFd: Int32
    private let vsockFd: Int32
    private let onClose: () -> Void
    private var retainedSelf: SocketRelay?
    private var closed = false
    private var completedDirections = 0
    private let chunkSize = 16 * 1024

    init(tcpFd: Int32, connection: VZVirtioSocketConnection, onClose: @escaping () -> Void) {
        self.tcpFd = tcpFd
        self.vsockFd = connection.fileDescriptor
        self.onClose = onClose
        tcp = DispatchIO(type: .stream, fileDescriptor: tcpFd, queue: queue) { _ in
            Darwin.close(tcpFd)
        }
        vsock = DispatchIO(type: .stream, fileDescriptor: connection.fileDescriptor, queue: queue) { _ in
            connection.close()
        }
        tcp.setLimit(lowWater: 1)
        vsock.setLimit(lowWater: 1)
        tcp.setLimit(highWater: chunkSize)
        vsock.setLimit(highWater: chunkSize)
    }

    func start() {
        retainedSelf = self
        queue.async {
            self.forward(from: self.tcp, to: self.vsock, destinationFd: self.vsockFd)
            self.forward(from: self.vsock, to: self.tcp, destinationFd: self.tcpFd)
        }
    }

    private func forward(from source: DispatchIO, to destination: DispatchIO, destinationFd: Int32) {
        guard !closed else { return }
        var totalRead = 0
        var pendingWrites = 0
        var readCompleted = false

        func finishRead() {
            guard !self.closed, readCompleted, pendingWrites == 0 else { return }
            if totalRead == self.chunkSize {
                self.forward(from: source, to: destination, destinationFd: destinationFd)
            } else {
                Darwin.shutdown(destinationFd, SHUT_WR)
                self.completedDirections += 1
                if self.completedDirections == 2 {
                    self.close()
                }
            }
        }

        source.read(offset: 0, length: chunkSize, queue: queue) { done, data, error in
            guard !self.closed else { return }
            if error != 0 {
                self.close()
                return
            }
            if let data, !data.isEmpty {
                totalRead += data.count
                pendingWrites += 1
                destination.write(offset: 0, data: data, queue: self.queue) { written, _, writeError in
                    guard !self.closed else { return }
                    if writeError != 0 {
                        self.close()
                    } else if written {
                        pendingWrites -= 1
                        finishRead()
                    }
                }
            }
            if done {
                readCompleted = true
                finishRead()
            }
        }
    }

    private func close() {
        guard !closed else { return }
        closed = true
        tcp.close(flags: .stop)
        vsock.close(flags: .stop)
        onClose()
        retainedSelf = nil
    }
}

@available(macOS 13.0, *)
private final class VMController: NSObject, VZVirtualMachineDelegate {
    private let options: RunnerOptions
    private let vmQueue = DispatchQueue(label: "io.github.piktcai.tunlet.vm")
    private var vm: VZVirtualMachine?
    private var forwarders: [LoopbackVsockForwarder] = []
    private var signalSources: [DispatchSourceSignal] = []

    init(options: RunnerOptions) {
        self.options = options
    }

    func run() throws -> Never {
        let config = try buildConfiguration()
        try config.validate()

        let machine = VZVirtualMachine(configuration: config, queue: vmQueue)
        machine.delegate = self
        self.vm = machine

        installSignalHandlers()

        vmQueue.async { [weak self] in
            machine.start { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    do {
                        try self.startForwarders(machine: machine)
                    } catch {
                        fputs("tunlet-vm: \(error)\n", stderr)
                        self.shutdownAndExit(code: 1)
                    }
                case .failure(let error):
                    fputs("tunlet-vm: failed to start VM: \(error.localizedDescription)\n", stderr)
                    self.shutdownAndExit(code: 1)
                }
            }
        }

        dispatchMain()
    }

    private func buildConfiguration() throws -> VZVirtualMachineConfiguration {
        let config = VZVirtualMachineConfiguration()

        let minCPUs = VZVirtualMachineConfiguration.minimumAllowedCPUCount
        let maxCPUs = VZVirtualMachineConfiguration.maximumAllowedCPUCount
        config.cpuCount = max(minCPUs, min(options.cpus, maxCPUs))

        let requestedMem = options.memoryMB * 1024 * 1024
        let minMem = VZVirtualMachineConfiguration.minimumAllowedMemorySize
        let maxMem = VZVirtualMachineConfiguration.maximumAllowedMemorySize
        config.memorySize = max(minMem, min(requestedMem, maxMem))

        let bootLoader = VZLinuxBootLoader(kernelURL: options.kernelURL)
        bootLoader.initialRamdiskURL = options.initrdURL
        bootLoader.commandLine = options.cmdline
        config.bootLoader = bootLoader

        let diskAttachment = try VZDiskImageStorageDeviceAttachment(url: options.rootfsURL, readOnly: true)
        config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: diskAttachment)]

        let netDevice = VZVirtioNetworkDeviceConfiguration()
        netDevice.attachment = VZNATNetworkDeviceAttachment()
        config.networkDevices = [netDevice]

        let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
        serial.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: nil,
            fileHandleForWriting: FileHandle.standardError
        )
        config.serialPorts = [serial]

        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        config.socketDevices = [VZVirtioSocketDeviceConfiguration()]

        if let secretDirURL = options.secretDirURL {
            let sharedDir = VZSharedDirectory(url: secretDirURL, readOnly: true)
            let share = VZSingleDirectoryShare(directory: sharedDir)
            let fsConfig = VZVirtioFileSystemDeviceConfiguration(tag: "tunlet-secrets")
            fsConfig.share = share
            config.directorySharingDevices = [fsConfig]
        }

        return config
    }

    private func startForwarders(machine: VZVirtualMachine) throws {
        guard let socketDevice = machine.socketDevices.first as? VZVirtioSocketDevice else {
            throw RunnerError.runtimeFailure("Virtio socket device unavailable.")
        }
        for forward in options.forwards {
            let forwarder = LoopbackVsockForwarder(
                forward: forward,
                vmQueue: vmQueue,
                socketDevice: socketDevice
            )
            try forwarder.start()
            forwarders.append(forwarder)
        }
    }

    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: vmQueue)
            source.setEventHandler { [weak self] in
                self?.requestGracefulStop()
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func requestGracefulStop() {
        for forwarder in forwarders {
            forwarder.stop()
        }
        guard let vm else {
            Darwin.exit(0)
        }
        if vm.canRequestStop {
            try? vm.requestStop()
            vmQueue.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.shutdownAndExit(code: 0)
            }
        } else {
            shutdownAndExit(code: 0)
        }
    }

    private func shutdownAndExit(code: Int32) {
        for forwarder in forwarders {
            forwarder.stop()
        }
        if let vm, vm.canStop {
            vm.stop { _ in
                Darwin.exit(code)
            }
        } else {
            Darwin.exit(code)
        }
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        for forwarder in forwarders {
            forwarder.stop()
        }
        Darwin.exit(0)
    }

    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        fputs("tunlet-vm: guest stopped with error: \(error.localizedDescription)\n", stderr)
        for forwarder in forwarders {
            forwarder.stop()
        }
        Darwin.exit(1)
    }
}

@main
private struct TunletVMMain {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--help"] || arguments == ["-h"] ||
            arguments == ["run", "--help"] || arguments == ["run", "-h"] {
            print(RunnerOptions.usage)
            return
        }
        guard #available(macOS 13.0, *) else {
            fputs("tunlet-vm: macOS 13.0 or later is required.\n", stderr)
            Darwin.exit(1)
        }
        do {
            let options = try RunnerOptions.parse(arguments)
            let lease = try options.pidFileURL.map { try ProcessLease(url: $0) }
            let controller = VMController(options: options)
            try withExtendedLifetime((controller, lease)) {
                try controller.run()
            }
        } catch {
            fputs("tunlet-vm: \(error)\n", stderr)
            Darwin.exit(1)
        }
    }
}
