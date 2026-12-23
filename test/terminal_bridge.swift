// Run against a disposable Node process. Never signal a real reader bridge.
import Foundation

@main
struct TerminalBridgeTest {
    static func main() async throws {
        umask(0o077)
        alarm(20)
        let endpoint = "127.0.0.1:9443"
        for bad in ["", "p0\nn\(endpoint)", "p1\nn\(endpoint)", "p123\nn*:9443",
                    "p123\nn\(endpoint)\np124\nn\(endpoint)", "p123\nn127.0.0.1:9444"] {
            precondition(TerminalBridge.listener(bad, endpoint: endpoint) == nil)
        }
        precondition(TerminalBridge.listener("p123\nn\(endpoint)\n", endpoint: endpoint) == 123)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent(".private")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let node = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let config = try JSONSerialization.data(withJSONObject:
            ["host": "127.0.0.1", "port": 9443, "nodeBinary": node.path])
        try config.write(to: folder.appendingPathComponent("bridge.json"))
        let installation = try Installation(root)
        let script = "process.on('SIGTERM', () => process.exit(0)); console.log('ready'); setTimeout(()=>process.exit(1),15000)"
        for dir in [root, folder] {
            try Data(script.utf8).write(to: dir.appendingPathComponent("server.mjs"))
        }
        for (dir, args, valid) in [(folder, ["server.mjs"], false), (root, ["server.mjs","--menu-bar"], false),
                                   (root, ["server.mjs"], true)] {
            let task = Process()
            let pipe = Pipe()
            task.executableURL = node
            task.currentDirectoryURL = dir
            task.arguments = args
            task.standardOutput = pipe
            try task.run()
            defer { if task.isRunning { task.terminate() }; task.waitUntilExit() }
            precondition(pipe.fileHandleForReading.availableData == Data("ready\n".utf8))
            let match = TerminalBridge(pid: task.processIdentifier, installation: installation)
            precondition((match != nil) == valid, "Unexpected process identity for \(args), expected \(valid)")
            if let match {
                precondition(match.stillRunning)
                // The matching process owns no listener. It must survive a stale click.
                do { try await match.stop(for: installation); fatalError("Unverified stop") }
                catch is Failure { precondition(task.isRunning) }
                // Simulate the listener lookup only. Exercise real SIGTERM and exit polling.
                try await match.stop(for: installation) { TerminalBridge(pid: task.processIdentifier, installation: $0) }
                task.waitUntilExit()
                precondition(task.terminationStatus == 0 && !match.stillRunning)
            }
        }
        print("Terminal bridge identity, ambiguity and stale-switch tests passed.")
    }
}
