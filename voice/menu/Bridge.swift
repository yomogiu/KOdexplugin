import Foundation
import Darwin

struct Installation {
    let directory: URL
    let node: URL
    let host: String
    let port: UInt16
    var inputFile: URL { directory.appendingPathComponent(".private/voice-input.json") }
    var input: Input? {
        guard let data = try? Data(contentsOf: inputFile) else { return nil }
        return try? JSONDecoder().decode(Input.self, from: data)
    }

    init(_ directory: URL) throws {
        struct Settings: Decodable {
            let nodeBinary: String
            let host: String
            let port: UInt16
        }
        let folder = directory.appendingPathComponent(".private")
        let config = folder.appendingPathComponent("bridge.json")
        for (path, type) in [(folder, FileAttributeType.typeDirectory), (config, .typeRegular)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
            guard attrs[.type] as? FileAttributeType == type,
                  attrs[.ownerAccountID] as? UInt32 == getuid(),
                  let mode = attrs[.posixPermissions] as? Int, mode & 0o077 == 0 else {
                throw Failure("Check the owner and permissions of the private bridge folder.")
            }
        }
        let settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: config))
        guard settings.nodeBinary.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: settings.nodeBinary) else {
            throw Failure("The paired installation’s Node 22 executable is missing.")
        }
        self.directory = directory
        node = URL(fileURLWithPath: settings.nodeBinary)
        host = settings.host
        port = settings.port
    }

    // Avoid opening a second working-chat database or Codex session while the
    // Terminal bridge owns the port. The HTTPS server still handles bind races.
    func checkPort() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure("Network access is unavailable.") }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { throw Failure("Check the paired IP address.") }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            if errno == EADDRINUSE { throw Failure(Self.portBusy) }
            if errno == EADDRNOTAVAIL { throw Failure("Connect to the paired Wi-Fi network and try again.") }
            throw Failure("Cannot open the paired network port.")
        }
    }
    static let portBusy = "Bridge port already in use."
}

enum BundleFiles {
    static let server = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/bridge/server.mjs")
    static let worker = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/voice-worker")
}

// Keep each process and its private pipes together. Read to EOF before
// reporting exit so the last line of a short-lived worker cannot be lost.
@MainActor final class Child {
    private let task = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var pending = Data()
    var onLine: (Data) -> Void = { _ in }
    var onExit: (Int32) -> Void = { _ in }

    func launch(_ executable: URL, _ arguments: [String], in directory: URL) throws {
        task.executableURL = executable
        task.arguments = arguments
        task.currentDirectoryURL = directory
        task.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                            "TMPDIR": NSTemporaryDirectory()]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        let reader = output.fileHandleForReading
        let process = task
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                DispatchQueue.main.async { [weak self] in self?.receive(chunk) }
            }
            process.waitUntilExit()
            DispatchQueue.main.async { [weak self] in self?.onExit(process.terminationStatus) }
        }
    }

    private func receive(_ chunk: Data) {
        pending.append(chunk)
        if pending.count > 65536 { stop(); return }
        while let end = pending.firstIndex(of: 10) {
            let line = pending.prefix(upTo: end)
            pending.removeSubrange(...end)
            onLine(line)
        }
    }

    func send(_ command: String) {
        guard task.isRunning else { return }
        do { try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8)) }
        catch { stop() }
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        if task.isRunning { task.terminate() }
    }
}
