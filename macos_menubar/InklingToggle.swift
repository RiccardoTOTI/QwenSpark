import Cocoa
import Foundation

enum ServerState: Equatable {
    case stopped
    case starting
    case runningManaged
    case runningExternal
}

enum ContextPreset: Int, CaseIterable {
    case ctx64k = 65536
    case ctx32k = 32768

    var label: String {
        switch self {
        case .ctx64k: return "Context: 64K (q4_0 KV)"
        case .ctx32k: return "Context: 32K (q4_0 KV)"
        }
    }

    var shortLabel: String {
        switch self {
        case .ctx64k: return "64K"
        case .ctx32k: return "32K"
        }
    }
}

final class InklingAppDelegate: NSObject, NSApplicationDelegate {
    private let llamaServerPath = "/opt/homebrew/bin/llama-server"
    private let logPath = "/tmp/inkling-llama-server.log"
    private let port = 8080

    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var toggleMenuItem: NSMenuItem!
    private var preset64kItem: NSMenuItem!
    private var preset32kItem: NSMenuItem!

    private var serverProcess: Process?
    private var logFileHandle: FileHandle?
    private var pollTimer: Timer?
    private var selectedPreset: ContextPreset = .ctx64k
    private var state: ServerState = .stopped
    private var healthCheckInFlight = false

    func applicationDidFinishLaunching(_ notification: Notification) {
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

    private func setupMenu() {
        let menu = NSMenu()

        statusMenuItem = NSMenuItem(title: "Status: Checking...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        toggleMenuItem = NSMenuItem(
            title: "Start Inkling Server",
            action: #selector(toggleServer),
            keyEquivalent: "s"
        )
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        menu.addItem(.separator())

        preset64kItem = NSMenuItem(
            title: ContextPreset.ctx64k.label,
            action: #selector(select64k),
            keyEquivalent: ""
        )
        preset64kItem.target = self
        menu.addItem(preset64kItem)

        preset32kItem = NSMenuItem(
            title: ContextPreset.ctx32k.label,
            action: #selector(select32k),
            keyEquivalent: ""
        )
        preset32kItem.target = self
        menu.addItem(preset32kItem)

        menu.addItem(.separator())

        let openLogItem = NSMenuItem(
            title: "Open Server Log",
            action: #selector(openLog),
            keyEquivalent: "l"
        )
        openLogItem.target = self
        menu.addItem(openLogItem)

        let quitItem = NSMenuItem(
            title: "Quit Inkling Toggle",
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
            button.title = "○ Inkling"
            statusMenuItem.title = "Status: Stopped (port \(port))"
            toggleMenuItem.title = "Start Inkling (\(selectedPreset.shortLabel))"
            toggleMenuItem.isEnabled = true
        case .starting:
            button.title = "◐ Inkling"
            statusMenuItem.title = "Status: Loading \(selectedPreset.shortLabel) model..."
            toggleMenuItem.title = "Stop Inkling"
            toggleMenuItem.isEnabled = true
        case .runningManaged:
            button.title = "● Inkling"
            statusMenuItem.title = "Status: Running (\(selectedPreset.shortLabel), port \(port))"
            toggleMenuItem.title = "Stop Inkling"
            toggleMenuItem.isEnabled = true
        case .runningExternal:
            button.title = "● Inkling"
            statusMenuItem.title = "Status: Running (external, port \(port))"
            toggleMenuItem.title = "Stop External Server"
            toggleMenuItem.isEnabled = true
        }

        preset64kItem.state = (selectedPreset == .ctx64k) ? .on : .off
        preset32kItem.state = (selectedPreset == .ctx32k) ? .on : .off
    }

    @objc private func pollTimerFired() {
        checkHealth()
    }

    @objc private func toggleServer() {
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

    @objc private func select64k() {
        switchPreset(.ctx64k)
    }

    @objc private func select32k() {
        switchPreset(.ctx32k)
    }

    private func switchPreset(_ preset: ContextPreset) {
        guard selectedPreset != preset else { return }
        selectedPreset = preset
        updateUI()
        if state == .runningManaged || state == .starting {
            stopManagedProcessOnly()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.startServer()
            }
        }
    }

    private func startServer() {
        guard FileManager.default.isExecutableFile(atPath: llamaServerPath) else {
            statusMenuItem.title = "Error: llama-server not found"
            return
        }

        FileManager.default.createFile(atPath: logPath, contents: nil, attributes: nil)
        logFileHandle = FileHandle(forWritingAtPath: logPath)
        logFileHandle?.truncateFile(atOffset: 0)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: llamaServerPath)
        proc.arguments = [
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
            "--alias", "inkling-2-mini-pi",
            "--host", "127.0.0.1",
            "--port", String(port),
        ]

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
            state = .starting
            updateUI()
        } catch {
            statusMenuItem.title = "Start failed: \(error.localizedDescription)"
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
            FileManager.default.createFile(atPath: logPath, contents: Data("No log entries yet.\n".utf8), attributes: nil)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
    }

    @objc private func quitApp() {
        stopManagedProcessOnly()
        NSApplication.shared.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = InklingAppDelegate()
app.delegate = delegate
app.run()
