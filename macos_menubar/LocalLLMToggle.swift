import Cocoa
import Foundation

enum ServerState: Equatable {
    case stopped
    case starting
    case runningManaged
    case runningExternal
}

enum ModelProfile: String, CaseIterable {
    case qwen4IQ3XXS = "qwen4-iq3-xxs"
    case qwen4IQ3S = "qwen4-iq3-s"
    case inkling2Mini = "inkling-2-mini"

    var label: String {
        switch self {
        case .qwen4IQ3XXS: return "Qwen4-35B-A3B (IQ3_XXS · 14.0 GB · Recommended)"
        case .qwen4IQ3S: return "Qwen4-35B-A3B (IQ3_S · 15.1 GB)"
        case .inkling2Mini: return "Inkling-2-Mini (IQ3_S · HF Auto)"
        }
    }

    var shortLabel: String {
        switch self {
        case .qwen4IQ3XXS: return "Qwen4 XXS"
        case .qwen4IQ3S: return "Qwen4 S"
        case .inkling2Mini: return "Inkling"
        }
    }

    var alias: String {
        switch self {
        case .qwen4IQ3XXS, .qwen4IQ3S: return "qwen4-35b-a3b"
        case .inkling2Mini: return "inkling-2-mini-pi"
        }
    }

    var isQwen4: Bool {
        switch self {
        case .qwen4IQ3XXS, .qwen4IQ3S: return true
        case .inkling2Mini: return false
        }
    }

    var ggufFilename: String? {
        switch self {
        case .qwen4IQ3XXS: return "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"
        case .qwen4IQ3S: return "Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00001-of-00002.gguf"
        case .inkling2Mini: return nil
        }
    }
}

enum ContextPreset: Int, CaseIterable {
    case ctx32k = 32768
    case ctx64k = 65536
    case ctx128k = 131072

    var label: String {
        switch self {
        case .ctx32k: return "Context: 32K (q4_0 KV · Low RAM)"
        case .ctx64k: return "Context: 64K (q4_0 KV · Recommended)"
        case .ctx128k: return "Context: 128K (q4_0 KV · Qwen4 Hybrid)"
        }
    }

    var shortLabel: String {
        switch self {
        case .ctx32k: return "32K"
        case .ctx64k: return "64K"
        case .ctx128k: return "128K"
        }
    }
}

final class LocalLLMAppDelegate: NSObject, NSApplicationDelegate {
    private let llamaServerPaths = [
        "/opt/homebrew/bin/llama-server",
        "/usr/local/bin/llama-server",
    ]
    private let logPath = "/tmp/local-llm-llama-server.log"
    private let port = 8080

    private let defaultsModelKey = "LocalLLMToggle.selectedModel"
    private let defaultsContextKey = "LocalLLMToggle.selectedContext"
    private let defaultsMtpKey = "LocalLLMToggle.enableMtp"

    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var detailMenuItem: NSMenuItem!
    private var toggleMenuItem: NSMenuItem!
    private var modelItems: [ModelProfile: NSMenuItem] = [:]
    private var presetItems: [ContextPreset: NSMenuItem] = [:]
    private var mtpMenuItem: NSMenuItem!

    private var serverProcess: Process?
    private var logFileHandle: FileHandle?
    private var pollTimer: Timer?
    private var selectedModel: ModelProfile = .qwen4IQ3XXS
    private var selectedPreset: ContextPreset = .ctx64k
    private var enableMtp: Bool = false
    private var state: ServerState = .stopped
    private var healthCheckInFlight = false
    private var lastErrorMessage: String?

    private var qwen4ModelsDir: String {
        if let custom = ProcessInfo.processInfo.environment["LOCAL_LLM_MODELS_DIR"], !custom.isEmpty {
            return (custom as NSString).expandingTildeInPath
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".local/share/local-llm/models/qwen4-35b-a3b")
    }

    private func resolveLlamaServerPath() -> String? {
        for path in llamaServerPaths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private func resolveQwen4NgramPath() -> String? {
        let dir = qwen4ModelsDir
        let candidates = [
            (dir as NSString).appendingPathComponent("ngram/Qwen4-35B-A3B-ngram-BF16.gguf"),
            (dir as NSString).appendingPathComponent("ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf"),
            (dir as NSString).appendingPathComponent("Qwen4-35B-A3B-ngram-BF16.gguf"),
            (dir as NSString).appendingPathComponent("Qwen4-35B-A3B-ngram-Q8_0.gguf"),
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return path
        }
        return nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadPreferences()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setupMenu()
        updateUI()
        checkHealth()

        pollTimer = Timer.scheduledTimer(
            timeInterval: 2.5,
            target: self,
            selector: #selector(pollTimerFired),
            userInfo: nil,
            repeats: true
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
        stopManagedProcessOnly()
    }

    private func loadPreferences() {
        let defaults = UserDefaults.standard
        if let rawModel = defaults.string(forKey: defaultsModelKey),
           let parsed = ModelProfile(rawValue: rawModel) {
            selectedModel = parsed
        }
        let rawCtx = defaults.integer(forKey: defaultsContextKey)
        if let parsedCtx = ContextPreset(rawValue: rawCtx) {
            selectedPreset = parsedCtx
        }
        enableMtp = defaults.bool(forKey: defaultsMtpKey)
    }

    private func savePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(selectedModel.rawValue, forKey: defaultsModelKey)
        defaults.set(selectedPreset.rawValue, forKey: defaultsContextKey)
        defaults.set(enableMtp, forKey: defaultsMtpKey)
    }

    private func setupMenu() {
        let menu = NSMenu()

        statusMenuItem = NSMenuItem(title: "Status: Checking...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        detailMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        detailMenuItem.isEnabled = false
        menu.addItem(detailMenuItem)

        menu.addItem(.separator())

        toggleMenuItem = NSMenuItem(
            title: "Start Local LLM",
            action: #selector(toggleServer),
            keyEquivalent: "s"
        )
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        menu.addItem(.separator())

        let modelHeader = NSMenuItem(title: "Model Profile", action: nil, keyEquivalent: "")
        modelHeader.isEnabled = false
        menu.addItem(modelHeader)

        for profile in ModelProfile.allCases {
            let item = NSMenuItem(
                title: profile.label,
                action: #selector(selectModelItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = profile.rawValue
            menu.addItem(item)
            modelItems[profile] = item
        }

        menu.addItem(.separator())

        let ctxHeader = NSMenuItem(title: "Context Window", action: nil, keyEquivalent: "")
        ctxHeader.isEnabled = false
        menu.addItem(ctxHeader)

        for preset in ContextPreset.allCases {
            let item = NSMenuItem(
                title: preset.label,
                action: #selector(selectPresetItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = preset.rawValue
            menu.addItem(item)
            presetItems[preset] = item
        }

        menu.addItem(.separator())

        mtpMenuItem = NSMenuItem(
            title: "Qwen4 Speculative MTP (+0.5 GB VRAM)",
            action: #selector(toggleMtp),
            keyEquivalent: ""
        )
        mtpMenuItem.target = self
        menu.addItem(mtpMenuItem)

        menu.addItem(.separator())

        let openLogItem = NSMenuItem(
            title: "Open Server Log",
            action: #selector(openLog),
            keyEquivalent: "l"
        )
        openLogItem.target = self
        menu.addItem(openLogItem)

        let openModelsDirItem = NSMenuItem(
            title: "Open Models Folder",
            action: #selector(openModelsFolder),
            keyEquivalent: ""
        )
        openModelsDirItem.target = self
        menu.addItem(openModelsDirItem)

        let quitItem = NSMenuItem(
            title: "Quit LocalLLM Toggle",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func updateUI() {
        guard let button = statusItem.button else { return }

        switch state {
        case .stopped:
            button.title = "○ LLM"
            statusMenuItem.title = lastErrorMessage ?? "Status: Stopped (port \(port))"
            toggleMenuItem.title = "Start \(selectedModel.shortLabel) (\(selectedPreset.shortLabel))"
            toggleMenuItem.isEnabled = true
        case .starting:
            button.title = "◐ \(selectedModel.shortLabel)"
            statusMenuItem.title = "Status: Loading \(selectedModel.shortLabel) (\(selectedPreset.shortLabel))..."
            toggleMenuItem.title = "Stop Server"
            toggleMenuItem.isEnabled = true
        case .runningManaged:
            button.title = "● \(selectedModel.shortLabel)"
            statusMenuItem.title = "Status: Running \(selectedModel.shortLabel) (\(selectedPreset.shortLabel), port \(port))"
            toggleMenuItem.title = "Stop Server"
            toggleMenuItem.isEnabled = true
        case .runningExternal:
            button.title = "● LLM"
            statusMenuItem.title = "Status: Running (external, port \(port))"
            toggleMenuItem.title = "Stop External Server"
            toggleMenuItem.isEnabled = true
        }

        if selectedModel.isQwen4 {
            let ngramNote = resolveQwen4NgramPath() != nil ? "SSD mmap+lazy" : "n-gram missing"
            let mtpNote = enableMtp ? " · MTP on" : ""
            detailMenuItem.title = "Mode: \(ngramNote)\(mtpNote) · alias: \(selectedModel.alias)"
        } else {
            detailMenuItem.title = "Mode: HF cache · alias: \(selectedModel.alias)"
        }

        for (profile, item) in modelItems {
            item.state = (selectedModel == profile) ? .on : .off
        }
        for (preset, item) in presetItems {
            item.state = (selectedPreset == preset) ? .on : .off
        }
        mtpMenuItem.state = enableMtp ? .on : .off
        mtpMenuItem.isEnabled = selectedModel.isQwen4
    }

    @objc private func pollTimerFired() {
        checkHealth()
    }

    @objc private func toggleServer() {
        lastErrorMessage = nil
        switch state {
        case .stopped:
            startServer()
        case .starting, .runningManaged:
            stopManagedProcessOnly()
            state = .stopped
            updateUI()
        case .runningExternal:
            stopExternalServerOnPort()
            state = .stopped
            updateUI()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.checkHealth()
            }
        }
    }

    @objc private func selectModelItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let profile = ModelProfile(rawValue: raw),
              selectedModel != profile else { return }
        selectedModel = profile
        lastErrorMessage = nil
        savePreferences()
        restartIfManaged()
    }

    @objc private func selectPresetItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let preset = ContextPreset(rawValue: raw),
              selectedPreset != preset else { return }
        selectedPreset = preset
        lastErrorMessage = nil
        savePreferences()
        restartIfManaged()
    }

    @objc private func toggleMtp() {
        enableMtp.toggle()
        savePreferences()
        restartIfManaged()
    }

    private func restartIfManaged() {
        updateUI()
        if state == .runningManaged || state == .starting {
            stopManagedProcessOnly()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.startServer()
            }
        }
    }

    private func buildServerArguments() -> Result<[String], NSError> {
        var args: [String] = []

        if selectedModel.isQwen4, let filename = selectedModel.ggufFilename {
            let modelPath = (qwen4ModelsDir as NSString).appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: modelPath) else {
                let quantFlag = (selectedModel == .qwen4IQ3XXS) ? "iq3_xxs" : "iq3_s"
                let msg = "Missing \(filename). Run: ./scripts/download_qwen4.sh --quant \(quantFlag)"
                return .failure(NSError(domain: "LocalLLMToggle", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]))
            }
            guard let ngramPath = resolveQwen4NgramPath() else {
                let msg = "Missing Qwen4 n-gram shard in \(qwen4ModelsDir)/ngram/. Run: ./scripts/download_qwen4.sh"
                return .failure(NSError(domain: "LocalLLMToggle", code: 2, userInfo: [NSLocalizedDescriptionKey: msg]))
            }

            args.append(contentsOf: [
                "-m", modelPath,
                "--ple", ngramPath,
                "--load-mode", "mmap",
                "--lazy-mode", "on",
                "-ngl", "99",
                "-fa", "on",
                "-c", String(selectedPreset.rawValue),
                "-ctk", "q4_0",
                "-ctv", "q4_0",
                "-ub", "128",
                "-b", "512",
                "-np", "1",
                "--jinja",
                "--no-mmproj",
                "--no-reasoning-preserve",
                "--reasoning-effort", "high",
                "--temp", "1.0",
                "--top-p", "0.95",
                "--top-k", "20",
                "--alias", selectedModel.alias,
                "--host", "127.0.0.1",
                "--port", String(port),
            ])

            if enableMtp {
                args.append(contentsOf: [
                    "--spec-type", "draft-mtp",
                    "--spec-draft-n-max", "2",
                ])
            }
        } else {
            args.append(contentsOf: [
                "-hf", "metazero/Inkling-2-Mini-pi-adapted-GSQ-RCO-GGUF:IQ3_S",
                "-fa", "on",
                "-c", String(selectedPreset.rawValue),
                "-ctk", "q4_0",
                "-ctv", "q4_0",
                "-ub", "128",
                "-b", "512",
                "-np", "1",
                "--jinja",
                "--no-mmproj",
                "--no-reasoning-preserve",
                "--chat-template-kwargs", "{\"reasoning_effort\":\"high\"}",
                "--temp", "0.8",
                "--top-p", "1.0",
                "--min-p", "0.05",
                "--alias", selectedModel.alias,
                "--host", "127.0.0.1",
                "--port", String(port),
            ])
        }

        return .success(args)
    }

    private func writeLogMessage(_ message: String) {
        let data = Data((message + "\n").utf8)
        FileManager.default.createFile(atPath: logPath, contents: data, attributes: nil)
    }

    private func startServer() {
        guard let llamaServerPath = resolveLlamaServerPath() else {
            lastErrorMessage = "Error: llama-server not found (brew install llama.cpp)"
            writeLogMessage(lastErrorMessage!)
            updateUI()
            return
        }

        let argsResult = buildServerArguments()
        let args: [String]
        switch argsResult {
        case .success(let built):
            args = built
        case .failure(let err):
            lastErrorMessage = err.localizedDescription
            writeLogMessage("[\(Date())] \(err.localizedDescription)")
            state = .stopped
            updateUI()
            return
        }

        FileManager.default.createFile(atPath: logPath, contents: nil, attributes: nil)
        logFileHandle = FileHandle(forWritingAtPath: logPath)
        logFileHandle?.truncateFile(atOffset: 0)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: llamaServerPath)
        proc.arguments = args

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        proc.environment = env

        if let fh = logFileHandle {
            proc.standardOutput = fh
            proc.standardError = fh
        }

        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.serverProcess = nil
                self.logFileHandle?.closeFile()
                self.logFileHandle = nil
                if self.state == .starting || self.state == .runningManaged {
                    self.state = .stopped
                    self.updateUI()
                }
            }
        }

        do {
            try proc.run()
            serverProcess = proc
            lastErrorMessage = nil
            state = .starting
            updateUI()
        } catch {
            lastErrorMessage = "Start failed: \(error.localizedDescription)"
            state = .stopped
            updateUI()
        }
    }

    private func stopManagedProcessOnly() {
        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
        serverProcess = nil
        logFileHandle?.closeFile()
        logFileHandle = nil
    }

    private func stopExternalServerOnPort() {
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-tiTCP:\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        do {
            try lsof.run()
            lsof.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let output = String(data: data, encoding: .utf8) {
                for line in output.split(separator: "\n") {
                    if let pid = Int32(line.trimmingCharacters(in: .whitespaces)) {
                        kill(pid, SIGTERM)
                    }
                }
            }
        } catch {
            return
        }
    }

    private func checkHealth() {
        guard !healthCheckInFlight else { return }
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return }

        healthCheckInFlight = true
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            let isHealthy: Bool
            if error == nil,
               let http = response as? HTTPURLResponse,
               http.statusCode == 200,
               let data = data,
               let body = String(data: data, encoding: .utf8),
               body.contains("ok") {
                isHealthy = true
            } else {
                isHealthy = false
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.healthCheckInFlight = false
                let managedAlive = self.serverProcess?.isRunning == true

                if isHealthy {
                    self.lastErrorMessage = nil
                    self.state = managedAlive ? .runningManaged : .runningExternal
                } else if managedAlive {
                    self.state = .starting
                } else {
                    self.state = .stopped
                }
                self.updateUI()
            }
        }.resume()
    }

    @objc private func openLog() {
        if !FileManager.default.fileExists(atPath: logPath) {
            writeLogMessage("No log entries yet.")
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
    }

    @objc private func openModelsFolder() {
        let dirURL = URL(fileURLWithPath: qwen4ModelsDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dirURL)
    }

    @objc private func quitApp() {
        stopManagedProcessOnly()
        NSApplication.shared.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = LocalLLMAppDelegate()
app.delegate = delegate
app.run()
