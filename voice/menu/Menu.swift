import AppKit
import AVFoundation
import Speech

@main @MainActor
final class MenuApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let menu = NSMenu()
    private var installation: Installation?
    private var server: Child?
    private var test: Child?
    private var online = false
    private var stopping = false
    private var terminal: TerminalBridge?
    private var switching = false
    private var enabled = false
    private var preparing = false
    private enum LocalAction { case test, setup }
    private var waitingForPause: LocalAction?
    private var quitting = false
    private var status = "Bridge stopped"
    private var voice = ""
    private var problem: String?
    private var localText: String?
    private var localError: String?
    private var allowVoice: Bool {
        get {
            guard let folder = installation?.directory.path else { return false }
            return UserDefaults.standard.string(forKey: "voiceEnabledFor") == folder
        }
        set { UserDefaults.standard.set(newValue ? installation?.directory.path : nil, forKey: "voiceEnabledFor") }
    }

    static func main() throws {
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        if CommandLine.arguments.contains("--check") {
            guard FileManager.default.isExecutableFile(atPath: BundleFiles.worker.path),
                  FileManager.default.fileExists(atPath: BundleFiles.server.path),
                  Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true else {
                throw Failure("Incomplete app bundle.")
            }
            if let path = Bundle.main.object(forInfoDictionaryKey: "KOdexRuntime") as? String {
                let location = try Installation(URL(fileURLWithPath: path))
                print(location.input == nil ? "Paired installation found." : "Pairing and saved microphone found.")
            }
            print("Menu app verified without starting a service or opening the microphone.")
            return
        }
        let app = NSApplication.shared
        let delegate = MenuApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged), name: name, object: nil)
        }
        if let path = UserDefaults.standard.string(forKey: "bridgeDirectory")
            ?? Bundle.main.object(forInfoDictionaryKey: "KOdexRuntime") as? String {
            connect(URL(fileURLWithPath: path))
        } else {
            render()
            chooseFolder()
        }
    }

    @objc nonisolated private func devicesChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.render() }
    }

    private func connect(_ directory: URL) {
        do {
            installation = try Installation(directory)
            start()
        } catch {
            installation = nil
            terminal = nil
            status = "Bridge stopped"
            problem = (error as? Failure)?.message ?? "Choose the folder containing the paired bridge."
            render()
        }
    }

    @objc private func chooseFolder() {
        guard server == nil, test == nil, !preparing, !switching else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose your trusted KOdex installation containing start-bridge.command. KOdex will run the Node executable configured there."
        panel.prompt = "Use Bridge"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        connect(directory)
        if installation != nil { UserDefaults.standard.set(directory.path, forKey: "bridgeDirectory") }
    }

    @objc private func start() {
        guard let installation, server == nil, test == nil, !preparing else { return }
        guard !switching else { return }
        terminal = nil
        problem = nil
        let child = Child()
        child.onLine = { [weak self] line in self?.event(String(decoding: line, as: UTF8.self)) }
        child.onExit = { [weak self] _ in self?.disconnected() }
        do {
            try installation.checkPort()
            try child.launch(installation.node, [BundleFiles.server.path, "--menu-bar"], in: installation.directory)
            server = child
            status = "Starting bridge…"
            DispatchQueue.main.asyncAfter(deadline: .now()+30) { [weak self, weak child] in
                guard let self, let child, self.server === child, !self.online, !self.stopping else { return }
                self.problem = "Startup timed out. Check the network and Codex sign-in."
                child.stop()
            }
        } catch {
            problem = (error as? Failure)?.message ?? "Could not start Node. Check the paired installation."
            status = "Bridge stopped"
            if problem == Installation.portBusy { checkTerminal() }
        }
        render()
    }

    private func checkTerminal() {
        guard let installation else { return }
        switching = true
        problem = nil
        status = "Checking bridge port…"
        Task {
            terminal = await Task.detached { TerminalBridge.find(installation) }.value
            switching = false
            status = terminal == nil ? "Bridge stopped" : "Bridge running in Terminal"
            if terminal == nil { problem = Installation.portBusy }
            render()
        }
    }

    @objc private func switchToMenuBar() {
        guard let installation, let terminal, !switching, server == nil, test == nil, !preparing else { return }
        switching = true
        self.terminal = nil
        status = "Stopping Terminal bridge…"
        render()
        Task {
            do {
                try await terminal.stop(for: installation)
                switching = false
                start()
            } catch {
                switching = false
                status = "Bridge stopped"
                problem = (error as? Failure)?.message ?? "Could not switch bridges."
                render()
            }
        }
    }

    @objc private func stop() {
        guard let server else { return }
        stopping = true
        waitingForPause = nil
        status = "Stopping…"
        server.stop()
        render()
    }

    private func disconnected() {
        if !stopping && problem == nil { problem = "Bridge exited. Check your paired network and Codex sign-in." }
        server = nil
        online = false
        stopping = false
        enabled = false
        waitingForPause = nil
        status = "Bridge stopped"
        if test == nil { voice = "" }
        render()
        if !quitting && problem == Installation.portBusy { checkTerminal() }
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    private func resumeVoice() {
        guard online, !stopping else { return }
        let canListen = allowVoice && installation?.input != nil && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        server?.send(canListen ? "enable" : "disable")
    }

    private func event(_ word: String) {
        guard !stopping else { return }
        switch word {
        case "ready", "sign-in-required":
            online = true
            status = word == "ready" ? "Bridge running" : "Sign in to Codex and restart"
            resumeVoice()
        case "port-in-use": problem = Installation.portBusy
        case "enabled": enabled = true
        case "disabled": enabled = false
        case "setup-required": enabled = false; problem = "Set up your microphone again."
        case "starting": voice = "Connecting to microphone…"; problem = nil
        case "listening": voice = "Listening on Kobo"
        case "transcribing": voice = "Transcribing…"
        case "failed": voice = ""; problem = "Recording failed. Check the Kobo or test the microphone."
        case "complete", "cancelled": voice = ""
        case "paused":
            enabled = false
            if let action = waitingForPause {
                waitingForPause = nil
                runLocal(action)
            }
        case "busy":
            waitingForPause = nil
            problem = "Finish the Kobo recording first."
        default: return
        }
        render()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { render() }

    private func add(_ title: String, _ symbol: String? = nil, _ action: Selector? = nil,
                     available: Bool = true, key: String = "") {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        entry.isEnabled = action != nil && available
        if let symbol { entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        menu.addItem(entry)
    }

    private func render() {
        let input = installation?.input
        let device = input.flatMap { AVCaptureDevice(uniqueID: $0.uid) }
        let connected = device?.isConnected == true
        let active = !voice.isEmpty
        let busy = switching || active || preparing || waitingForPause != nil || stopping || (server != nil && !online)
        let detail = active ? voice : preparing ? "Preparing speech…" : status
        let offline = !active && !online
        let muted = !active && online && !(enabled && connected)
        let image = NSImage(size: BookMic.size, flipped: false) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            BookMic.draw(in: c, page: .black, mic: .black, bookOutline: offline, micOutline: muted)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "KOdex, " + detail
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        let caption = voice.hasPrefix("Preparing") || voice.hasPrefix("Connecting") ? "Wait…" :
            voice.hasPrefix("Transcribing") ? "Transcribing…" : test == nil ? "Listening" : "Test"
        item.button?.title = active ? " " + caption : ""
        item.button?.toolTip = "KOdex · " + detail
        menu.removeAllItems()
        menu.addItem(.sectionHeader(title: "KOdex"))
        add(detail, active ? "waveform" : online ? "checkmark.circle" : "circle")
        if let problem { add(problem, "exclamationmark.triangle") }
        if problem == Installation.portBusy { add("Check which app is using the port, then retry.") }
        if terminal != nil {
            add("Finish any reply or recording before switching.")
            add("Switch to Menu Bar", "arrow.right.circle", #selector(switchToMenuBar), available: !busy)
        }
        if active {
            add(test != nil ? "Cancel Test" : "Cancel Recording", "xmark.circle", #selector(cancel))
        }
        if server == nil {
            add("Start Bridge", "play.fill", #selector(start), available: installation != nil && !busy)
        } else {
            add("Stop Bridge", "stop.fill", #selector(stop), available: !stopping && test == nil && !preparing)
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Voice"))
        if let input {
            add(connected ? (device?.localizedName ?? "Selected microphone") : "Selected microphone disconnected",
                connected ? "mic" : "mic.slash")
            add(Locale.current.localizedString(forIdentifier: input.locale) ?? input.locale, "globe")
        }
        if online {
            add(enabled ? "Disable Kobo Microphone" : "Enable Kobo Microphone…",
                enabled ? "mic.slash" : "mic", #selector(toggleVoice), available: !busy)
        }
        add("Microphone and Language…", "slider.horizontal.3", #selector(setupVoice), available: installation != nil && terminal == nil && !busy)
        add("Test Microphone…", "waveform", #selector(requestTest), available: input != nil && terminal == nil && !busy)
        menu.addItem(.separator())
        add("Choose Bridge Folder…", "folder", #selector(chooseFolder), available: server == nil && !busy)
        add("Quit KOdex", nil, #selector(quit), key: "q")
    }

    @objc private func toggleVoice() {
        if enabled {
            allowVoice = false
            server?.send("disable")
        } else if installation?.input == nil {
            setupVoice()
        } else {
            Task {
                guard await authorize() else { return }
                allowVoice = true
                resumeVoice()
            }
        }
    }

    private func authorize() async -> Bool {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            alert("Microphone access is off", "Allow KOdex in System Settings → Privacy & Security → Microphone.")
            return false
        }
        return true
    }

    @objc private func setupVoice() {
        requestLocal(.setup)
    }

    private func requestLocal(_ action: LocalAction) {
        guard !preparing, waitingForPause == nil, voice.isEmpty, !stopping else { return }
        if online {
            waitingForPause = action
            server?.send("pause")
        } else { runLocal(action) }
        render()
    }

    private func runLocal(_ action: LocalAction) {
        guard let installation else { return }
        preparing = true
        render()
        Task {
            defer {
                preparing = false
                if test == nil { resumeVoice() }
                render()
            }
            if action == .test {
                if await authorize() { startTest() }
                return
            }
            let devices = microphones()
            let locales = await SpeechTranscriber.supportedLocales.sorted { label($0) < label($1) }
            guard !devices.isEmpty, !locales.isEmpty else {
                alert("Speech unavailable", "Connect the microphone and check that this Mac supports local speech recognition.")
                return
            }
            let saved = installation.input
            let selected = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: saved?.locale ?? Locale.current.identifier))
            let microphone = NSPopUpButton(frame: .zero, pullsDown: false)
            for device in devices { microphone.menu?.addItem(withTitle: device.localizedName, action: nil, keyEquivalent: "") }
            microphone.selectItem(at: devices.firstIndex { $0.uniqueID == saved?.uid }
                ?? devices.firstIndex { $0.localizedName.localizedCaseInsensitiveContains("airpods") } ?? 0)
            let language = NSPopUpButton(frame: .zero, pullsDown: false)
            for locale in locales { language.menu?.addItem(withTitle: label(locale), action: nil, keyEquivalent: "") }
            language.selectItem(at: locales.firstIndex { $0.identifier == selected?.identifier } ?? 0)
            let form = NSGridView(views: [[NSTextField(labelWithString: "Input"), microphone],
                                          [NSTextField(labelWithString: "Language"), language]])
            form.column(at: 1).width = 240
            form.frame.size = form.fittingSize
            let panel = NSAlert()
            panel.messageText = "Kobo voice questions"
            panel.informativeText = "Listen on your paired Kobo can activate this microphone. Speech is transcribed locally. Apple may download the language model."
            panel.accessoryView = form
            panel.addButton(withTitle: "Save and Enable")
            panel.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .alertFirstButtonReturn else { return }
            do {
                try await configure(devices[microphone.indexOfSelectedItem], locale: locales[language.indexOfSelectedItem],
                                    destination: installation.inputFile)
                allowVoice = true
                problem = nil
            } catch {
                alert("Microphone setup failed", (error as? Failure)?.message ?? "Check microphone access and the speech language download.")
            }
        }
    }

    private func label(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    @objc private func requestTest() {
        guard test == nil, waitingForPause == nil, voice.isEmpty else { return }
        let panel = NSAlert()
        panel.messageText = "Test the microphone"
        panel.informativeText = "Speak for six seconds when the menu bar shows Test. You’ll see the transcript here. Nothing is sent to Codex or the Kobo."
        panel.addButton(withTitle: "Start Test")
        panel.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .alertFirstButtonReturn else { return }
        requestLocal(.test)
    }

    private func startTest() {
        guard let installation else { return }
        let child = Child()
        localText = nil
        localError = nil
        child.onLine = { [weak self, weak child] data in
            guard let self, let child, self.test === child,
                  let event = try? JSONDecoder().decode([String:String].self, from: data) else { return }
            if event["status"] == "listening" {
                self.voice = "Listening for six seconds…"
                self.render()
                DispatchQueue.main.asyncAfter(deadline: .now()+6) { [weak self, weak child] in
                    guard let self, let child, self.test === child else { return }
                    self.voice = "Transcribing…"
                    self.render()
                    child.send("stop")
                }
            }
            if let text = event["text"] { self.localText = text }
            if let message = event["error"] { self.localError = message }
        }
        child.onExit = { [weak self] code in
            guard let self else { return }
            let result = code == 0 ? self.localText : nil
            let message = self.localError
            self.test = nil
            self.localText = nil
            self.localError = nil
            self.voice = ""
            self.resumeVoice()
            self.render()
            if !self.quitting { self.alert(result == nil ? "Microphone test failed" : "Local transcript",
                result ?? message ?? "Check the selected microphone and try again.") }
        }
        do {
            try child.launch(BundleFiles.worker, [installation.inputFile.path], in: installation.directory)
            test = child
            voice = "Preparing microphone…"
            DispatchQueue.main.asyncAfter(deadline: .now()+35) { [weak self, weak child] in
                guard let self, let child, self.test === child else { return }
                self.localError = "Test timed out. Reconnect your microphone."
                child.stop()
            }
        } catch {
            alert("Could not start the test", "Check that the app contains its voice helper.")
        }
    }

    @objc private func cancel() {
        if let test {
            test.onExit = { _ in }
            test.stop()
            self.test = nil
            localText = nil
            localError = nil
            voice = ""
            resumeVoice()
            render()
        } else { server?.send("cancel") }
    }

    private func alert(_ title: String, _ message: String) {
        let panel = NSAlert()
        panel.messageText = title
        panel.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        panel.runModal()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting = true
        test?.stop()
        guard server != nil else { return .terminateNow }
        stop()
        return .terminateLater
    }
}
