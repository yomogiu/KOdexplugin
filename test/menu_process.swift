// Exercise the real Swift process pipes and packaged Node control channel
// without a network listener, a paired reader, or microphone access.
import Foundation

@main @MainActor
struct PipeTest {
    static func main() async throws {
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        alarm(15)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bridge = URL(fileURLWithPath: "outputs/KOdex.app/Contents/Resources/bridge/menu-voice.mjs").absoluteString
        let config = root.appendingPathComponent("voice-input.json")
        try Data("{}".utf8).write(to: config)
        let script = #"""
        import { spawn } from 'node:child_process';
        import assert from 'node:assert/strict';
        const { menuVoice } = await import(process.argv[1]);
        const adapter = menuVoice(process.argv[2], () => adapter.close(), {
          spawnWorker(_path, _args, opts) {
            return spawn(process.execPath, ['-e', `
              console.log(JSON.stringify({status:'listening'}));
              process.stdin.once('data', b => {
                if (b.toString().trim()==='stop') console.log(JSON.stringify({text:'local only'}));
              });
            `], opts);
          }
        });
        adapter.connect();
        let id;
        process.stdin.setEncoding('utf8');
        process.stdin.on('data', chunk => {
          if (chunk.trim() === 'enable') id = adapter.command({action:'start'}).jobId;
          if (chunk.trim() === 'simulate-stop') adapter.command({action:'stop',jobId:id});
          if (chunk.trim() === 'verify') {
            assert.equal(adapter.command({action:'poll',jobId:id}).text,'local only');
            adapter.close();
          }
        });
        console.log('ready');
        """#
        let child = Child()
        var words: [String] = []
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void,Error>) in
            child.onLine = { line in
                let word = String(decoding: line, as: UTF8.self)
                words.append(word)
                switch word {
                case "ready": child.send("enable")
                case "listening": child.send("simulate-stop")
                case "complete": child.send("verify")
                default: break
                }
            }
            child.onExit = { code in
                precondition(code == 0 && words == ["ready","enabled","starting","listening","transcribing","complete"],
                             "Unexpected control events: \(words), exit: \(code)")
                done.resume()
            }
            do {
                try child.launch(URL(fileURLWithPath: CommandLine.arguments[1]),
                                 ["--input-type=module","-e",script,bridge,config.path], in: root)
            } catch { done.resume(throwing:error) }
        }
        print("Swift and packaged bridge passed the simulated voice session.")
    }
}
