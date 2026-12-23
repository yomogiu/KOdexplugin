import Foundation
import Darwin

// Existing Terminal installations have no control socket. Identify the exact
// local listener and revalidate it at click time before requesting shutdown.
struct TerminalBridge: Equatable, Sendable {
    let pid: pid_t
    private let seconds: UInt64
    private let micros: UInt64

    static func find(_ installation: Installation) -> Self? {
        let endpoint = "\(installation.host):\(installation.port)"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-a", "-u", String(getuid()), "-i4TCP@\(endpoint)", "-sTCP:LISTEN", "-Fpn"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0,
              let pid = listener(String(decoding: data, as: UTF8.self), endpoint: endpoint) else { return nil }
        return Self(pid: pid, installation: installation)
    }

    static func listener(_ output: String, endpoint: String) -> pid_t? {
        let fields = output.split(separator: "\n")
        guard fields.count == 2, fields[0].first == "p", fields[1] == "n" + endpoint,
              let pid = pid_t(fields[0].dropFirst()), pid > 1 else { return nil }
        return pid
    }

    init?(pid: pid_t, installation: Installation) {
        guard pid > 1, let info = Self.info(pid), info.pbi_uid == getuid() else { return nil }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var paths = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: paths))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              String(cString: path) == installation.node.resolvingSymlinksInPath().path,
              proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size else { return nil }
        let cwd = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == installation.directory.resolvingSymlinksInPath().path,
              Self.isTerminalCommand(pid) else { return nil }
        self.pid = pid
        seconds = info.pbi_start_tvsec
        micros = info.pbi_start_tvusec
    }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    // KERN_PROCARGS2 starts with argc, executable path, padding, then argv.
    // Only accept "node server.mjs". In particular, exclude --menu-bar.
    private static func isTerminalCommand(_ pid: pid_t) -> Bool {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 1_048_576 else { return false }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4,
              buffer.withUnsafeBytes({ $0.loadUnaligned(as: Int32.self) }) == 2 else { return false }
        let fields = buffer[4..<size].split(separator: 0, maxSplits: 3)
        return fields.count >= 3 && fields[2].elementsEqual("server.mjs".utf8)
    }

    var stillRunning: Bool {
        guard let info = Self.info(pid) else { return false }
        return info.pbi_start_tvsec == seconds && info.pbi_start_tvusec == micros
    }

    func stop(for installation: Installation, lookup: (Installation) -> Self? = Self.find) async throws {
        guard lookup(installation) == self, stillRunning, kill(pid, SIGTERM) == 0 else {
            throw Failure("Bridge changed or could not be stopped. Choose Start Bridge to check again.")
        }
        for _ in 0..<80 {
            if !stillRunning { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure("Still waiting for the Terminal bridge to exit. Try Start Bridge again later.")
    }
}
