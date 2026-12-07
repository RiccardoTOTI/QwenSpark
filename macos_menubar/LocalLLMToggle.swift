import Cocoa
import Foundation
import Darwin
import ServiceManagement

// MARK: - Memory sampling helpers

private let kProcPidTaskInfo: Int32 = 4

// Mirrors struct proc_taskinfo from <libproc.h>
private struct ProcTaskInfoRaw {
    var pti_virtual_size: UInt64 = 0
    var pti_resident_size: UInt64 = 0
    var pti_total_user: UInt64 = 0
    var pti_total_system: UInt64 = 0
    var pti_threads_user: UInt64 = 0
    var pti_threads_system: UInt64 = 0
    var pti_policy: Int32 = 0
    var pti_faults: Int32 = 0
    var pti_pageins: Int32 = 0
    var pti_cow_faults: Int32 = 0
    var pti_messages_sent: Int32 = 0
    var pti_messages_received: Int32 = 0
    var pti_syscalls_mach: Int32 = 0
    var pti_syscalls_unix: Int32 = 0
    var pti_csw: Int32 = 0
    var pti_threadnum: Int32 = 0
    var pti_numrunning: Int32 = 0
    var pti_priority: Int32 = 0
}

/// Resident memory of a process (does NOT include Metal/GPU buffers or lazy mmap
/// pages; used as a lightweight fallback when the vmmap footprint is unavailable).
private func residentMemoryBytes(pid: Int32) -> UInt64? {
    var info = ProcTaskInfoRaw()
    let size = Int32(MemoryLayout<ProcTaskInfoRaw>.stride)
    let result = withUnsafeMutablePointer(to: &info) { ptr -> Int32 in
        proc_pidinfo(pid, kProcPidTaskInfo, 0, UnsafeMutableRawPointer(ptr), size)
    }
    return result == size ? info.pti_resident_size : nil
}

private struct SystemMemoryStats {
    var totalBytes: UInt64
    var availableBytes: UInt64 // free + inactive
    var usedBytes: UInt64
    var compressedBytes: UInt64
    var swapUsedBytes: UInt64
}

private func systemMemory() -> SystemMemoryStats? {
    var stats = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &stats) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }

    var pageSize: vm_size_t = 0
    host_page_size(mach_host_self(), &pageSize)
    let page = UInt64(pageSize)

    let total = ProcessInfo.processInfo.physicalMemory
    let available = (UInt64(stats.free_count) + UInt64(stats.inactive_count)) * page
    let compressed = UInt64(stats.compressor_page_count) * page
    let swapUsed = UInt64(stats.swapins) * page // rough: swap traffic, not current usage
    let used = total > available ? total - available : 0
    return SystemMemoryStats(
        totalBytes: total,
        availableBytes: available,
        usedBytes: used,
        compressedBytes: compressed,
        swapUsedBytes: swapUsed
    )
}

private func formatGB(_ bytes: UInt64) -> String {
    String(format: "%.1f GB", Double(bytes) / 1_079_241_920.0)
}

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
        case .qwen4IQ3XXS: return "Qwen4-35B-A3B (IQ3_XXS \u{B7} 14.0 GB \u{B7} Recommended)"
        case .qwen4IQ3S: return "Qwen4-35B-A3B (IQ3_S \u{B7} 15.1 GB)"
        case .inkling2Mini: return "Inkling-2-Mini (IQ3_S \u{B7} HF Auto)"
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
        case .ctx32k: return "Context: 32K (q4_0 KV \u{B7} Low RAM)"
        case .ctx64k: return "Context: 64K (q4_0 KV \u{B7} Recommended)"
        case .ctx128k: return "Context: 128K (q4_0 KV \u{B7} Qwen4 Hybrid)"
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

/// Parsed llama-server /metrics values (Prometheus exposition format).
private struct ServerMetrics {
    var promptTokensPerSecond: Double?
    var predictedTokensPerSecond: Double?
    var kvUsedTokens: Int?
}

final class LocalLLMAppDelegate: NSObject, NSApplicationDelegate {
    private let llamaServerPaths = [
        "/opt/homebrew/bin/llama-server",
        "/usr/local/bin/llama-server",
    ]
    private let logPath = "/tmp/local-llm-llama-server.log"
    private static let defaultPort = 8080

    private let defaultsModelKey = "LocalLLMToggle.selectedModel"
    private let defaultsContextKey = "LocalLLMToggle.selectedContext"
    private let defaultsMtpKey = "LocalLLMToggle.enableMtp"
    private let defaultsGraphKey = "LocalLLMToggle.showMemoryGraph"
    private let defaultsPortKey = "LocalLLMToggle.port"

    private let totalPhysicalMemory = ProcessInfo.processInfo.physicalMemory
    private let maxMemorySamples = 72 // ~3 minutes at the 2.5 s poll interval
    private var memorySamples: [(model: UInt64, system: UInt64)] = []
    private var showMemoryGraph = true
    private var externalServerPid: Int32?

    // Physical footprint of llama-server via `vmmap --summary` (includes Metal/GPU
    // buffers, unlike proc_pidinfo resident_size which undercounts mmap/Metal memory).
    private var lastModelFootprintBytes: UInt64?
    private var footprintPid: Int32?
    private var footprintInFlight = false
    private var lastFootprintSample = Date.distantPast

    // Live metrics from llama-server /metrics (requires --metrics on the server).
    private var metrics = ServerMetrics()

    // Crash auto-restart bookkeeping.
    private var autoRestartEnabled = true
    private var autoRestartAttempts = 0
    private var lastLaunchDate = Date.distantPast

    private var modelMemoryItem: NSMenuItem!
    private var systemMemoryItem: NSMenuItem!
    private var graphToggleItem: NSMenuItem!
    private var metricsItem: NSMenuItem!
    private var contextItem: NSMenuItem!
    private var portMenuItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!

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
    private var port: Int = LocalLLMAppDelegate.defaultPort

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

        // Block-based timer: no retain cycle, no @objc selector needed.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            self?.pollTimerFired()
        }
        RunLoop.main.add(pollTimer!, forMode: .common)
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
        if defaults.object(forKey: defaultsGraphKey) != nil {
            showMemoryGraph = defaults.bool(forKey: defaultsGraphKey)
        }
        let storedPort = defaults.integer(forKey: defaultsPortKey)
        if storedPort >= 1024, storedPort <= 65535 {
            port = storedPort
        }
    }

    private func savePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(selectedModel.rawValue, forKey: defaultsModelKey)
        defaults.set(selectedPreset.rawValue, forKey: defaultsContextKey)
        defaults.set(enableMtp, forKey: defaultsMtpKey)
        defaults.set(showMemoryGraph, forKey: defaultsGraphKey)
        defaults.set(port, forKey: defaultsPortKey)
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

        let serverHeader = NSMenuItem(title: "Server", action: nil, keyEquivalent: "")
        serverHeader.isEnabled = false
        menu.addItem(serverHeader)

        portMenuItem = NSMenuItem(
            title: "Port: \(port)",
            action: #selector(changePort),
            keyEquivalent: ""
        )
        portMenuItem.target = self
        menu.addItem(portMenuItem)

        metricsItem = NSMenuItem(title: "Throughput: \u{2014}", action: nil, keyEquivalent: "")
        metricsItem.isEnabled = false
        menu.addItem(metricsItem)

        contextItem = NSMenuItem(title: "KV context: \u{2014}", action: nil, keyEquivalent: "")
        contextItem.isEnabled = false
        menu.addItem(contextItem)

        menu.addItem(.separator())

        let memoryHeader = NSMenuItem(title: "Memory Usage", action: nil, keyEquivalent: "")
        memoryHeader.isEnabled = false
        menu.addItem(memoryHeader)

        modelMemoryItem = NSMenuItem(title: "Model memory: \u{2014}", action: nil, keyEquivalent: "")
        modelMemoryItem.isEnabled = false
        menu.addItem(modelMemoryItem)

        systemMemoryItem = NSMenuItem(title: "System memory: \u{2014}", action: nil, keyEquivalent: "")
        systemMemoryItem.isEnabled = false
        menu.addItem(systemMemoryItem)

        graphToggleItem = NSMenuItem(
            title: "Show Memory Graph in Menu Bar",
            action: #selector(toggleMemoryGraph),
            keyEquivalent: ""
        )
        graphToggleItem.target = self
        menu.addItem(graphToggleItem)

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

        let launchItem = NSMenuItem(
            title: "Start at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchItem.target = self
        menu.addItem(launchItem)
        launchAtLoginItem = launchItem

        let quitItem = NSMenuItem(
            title: "Quit LocalLLM Toggle",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateStatusBarImage()
    }

    private func updateUI() {
        switch state {
        case .stopped:
            statusMenuItem.title = lastErrorMessage ?? "Status: Stopped (port \(port))"
            toggleMenuItem.title = "Start \(selectedModel.shortLabel) (\(selectedPreset.shortLabel))"
            toggleMenuItem.isEnabled = true
        case .starting:
            statusMenuItem.title = "Status: Loading \(selectedModel.shortLabel) (\(selectedPreset.shortLabel))..."
            toggleMenuItem.title = "Stop Server"
            toggleMenuItem.isEnabled = true
        case .runningManaged:
            statusMenuItem.title = "Status: Running \(selectedModel.shortLabel) (\(selectedPreset.shortLabel), port \(port))"
            toggleMenuItem.title = "Stop Server"
            toggleMenuItem.isEnabled = true
        case .runningExternal:
            statusMenuItem.title = "Status: Running (external, port \(port))"
            toggleMenuItem.title = "Stop External Server"
            toggleMenuItem.isEnabled = true
        }

        refreshButtonTitle()

        if selectedModel.isQwen4 {
            let ngramNote = resolveQwen4NgramPath() != nil ? "SSD mmap+lazy" : "n-gram missing"
            let mtpNote = enableMtp ? " \u{B7} MTP on" : ""
            detailMenuItem.title = "Mode: \(ngramNote)\(mtpNote) \u{B7} alias: \(selectedModel.alias)"
        } else {
            detailMenuItem.title = "Mode: HF cache \u{B7} alias: \(selectedModel.alias)"
        }

        for (profile, item) in modelItems {
            item.state = (selectedModel == profile) ? .on : .off
        }
        for (preset, item) in presetItems {
            item.state = (selectedPreset == preset) ? .on : .off
        }
        mtpMenuItem.state = enableMtp ? .on : .off
        mtpMenuItem.isEnabled = selectedModel.isQwen4
        graphToggleItem.state = showMemoryGraph ? .on : .off
        portMenuItem.title = "Port: \(port)"
        launchAtLoginItem.state = isLaunchAtLoginEnabled() ? .on : .off

        if state == .stopped {
            memorySamples.removeAll()
            externalServerPid = nil
            lastModelFootprintBytes = nil
            footprintPid = nil
            lastFootprintSample = Date.distantPast
            metrics = ServerMetrics()
            modelMemoryItem.title = "Model memory: \u{2014}"
            systemMemoryItem.title = "System memory: \u{2014}"
            metricsItem.title = "Throughput: \u{2014}"
            contextItem.title = "KV context: \u{2014}"
        }
        updateStatusBarImage()
    }

    private func pollTimerFired() {
        checkHealth()
        sampleMemory()
        fetchMetrics()
    }

    // MARK: - Memory sampling & graphs

    private func pidListeningOnPort() -> Int32? {
        return runWithTimeout(seconds: 3) {
            let lsof = Process()
            lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            lsof.arguments = ["-tiTCP:\(self.port)", "-sTCP:LISTEN"]
            let pipe = Pipe()
            lsof.standardOutput = pipe
            do {
                try lsof.run()
            } catch {
                return nil
            }
            lsof.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let output = String(data: data, encoding: .utf8) else { return nil }
            for line in output.split(separator: "\n") {
                if let pid = Int32(line.trimmingCharacters(in: .whitespaces)) {
                    return pid
                }
            }
            return nil
        }
    }

    /// Runs `body` on a background queue with a wall-clock timeout; returns nil if
    /// the body does not finish in time. Never blocks the main thread.
    private func runWithTimeout<T>(seconds: TimeInterval, body: @escaping () -> T?) -> T? {
        let semaphore = DispatchSemaphore(value: 0)
        let box = NSLock()
        var result: T?
        DispatchQueue.global(qos: .utility).async {
            result = body()
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + seconds) == .timedOut {
            return nil
        }
        box.lock()
        defer { box.unlock() }
        return result
    }

    private func currentServerPid() -> Int32? {
        if let proc = serverProcess, proc.isRunning {
            return proc.processIdentifier
        }
        if state == .runningExternal {
            if externalServerPid == nil {
                externalServerPid = pidListeningOnPort()
            }
            return externalServerPid
        }
        externalServerPid = nil
        return nil
    }

    /// Runs `vmmap --summary <pid>` in the background and parses the physical footprint.
    private func sampleFootprintAsync(pid: Int32) {
        guard !footprintInFlight else { return }
        footprintInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var bytes: UInt64?
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
            proc.arguments = ["--summary", String(pid)]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let text = String(data: data, encoding: .utf8) ?? ""
                for line in text.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard trimmed.hasPrefix("Physical footprint:") else { continue }
                    let token = trimmed.dropFirst("Physical footprint:".count)
                        .trimmingCharacters(in: .whitespaces)
                    var num = ""
                    var unit: Character = " "
                    for ch in token {
                        if ch.isNumber || ch == "." {
                            num.append(ch)
                        } else {
                            unit = ch
                            break
                        }
                    }
                    if let value = Double(num) {
                        let mult: Double
                        switch unit {
                        case "T": mult = 1_099_511_627_776
                        case "G": mult = 1_073_741_824
                        case "M": mult = 1_048_576
                        case "K": mult = 1024
                        default: mult = 1
                        }
                        bytes = UInt64(value * mult)
                    }
                    break
                }
            } catch {
                bytes = nil
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.footprintInFlight = false
                if let b = bytes {
                    self.footprintPid = pid
                    self.lastModelFootprintBytes = b
                }
            }
        }
    }

    private func sampleMemory() {
        let pid = currentServerPid()

        guard let sys = systemMemory() else { return }

        if let pid = pid,
           Date().timeIntervalSince(lastFootprintSample) >= 10 {
            lastFootprintSample = Date()
            sampleFootprintAsync(pid: pid)
        }

        var modelBytes: UInt64?
        if let pid = pid {
            if footprintPid == pid, let fp = lastModelFootprintBytes {
                modelBytes = fp
            } else {
                modelBytes = residentMemoryBytes(pid: pid)
            }
        }

        if let m = modelBytes {
            memorySamples.append((model: m, system: sys.usedBytes))
            if memorySamples.count > maxMemorySamples {
                memorySamples.removeFirst(memorySamples.count - maxMemorySamples)
            }
        }

        let memPressure = sys.usedBytes * 100 / max(sys.totalBytes, 1) >= 85

        if let m = modelBytes {
            let pct = Int(Double(m) / Double(sys.totalBytes) * 100)
            let warn = memPressure ? " \u{26A0}\u{FE0F}" : ""
            modelMemoryItem.title = "Model memory: \(formatGB(m)) of \(formatGB(sys.totalBytes)) (\(pct)%)\(warn)"
        } else {
            modelMemoryItem.title = "Model memory: \u{2014}"
        }

        let warn = memPressure ? " \u{26A0}\u{FE0F} high pressure" : ""
        systemMemoryItem.title = "System: \(formatGB(sys.usedBytes)) used \u{B7} \(formatGB(sys.availableBytes)) free \u{B7} \(formatGB(sys.compressedBytes)) compressed\(warn)"

        updateStatusBarImage()
    }

    /// Base status title without the memory suffix.
    private func baseStateTitle() -> String {
        switch state {
        case .stopped: return "\u{25CB} LLM"
        case .starting: return "\u{25D0} \(selectedModel.shortLabel)"
        case .runningManaged: return "\u{25CF} \(selectedModel.shortLabel)"
        case .runningExternal: return "\u{25CF} LLM"
        }
    }

    /// Menu bar title, e.g. "\u{25CF} Qwen4 XXS \u{B7} 10.5 GB".
    private func refreshButtonTitle() {
        guard let button = statusItem?.button else { return }
        var title = baseStateTitle()
        if let last = memorySamples.last {
            title += " \u{B7} " + formatGB(last.model)
        }
        button.title = title
    }

    private func updateStatusBarImage() {
        guard let button = statusItem?.button else { return }
        refreshButtonTitle()
        if !showMemoryGraph || memorySamples.isEmpty {
            button.image = nil
            return
        }
        button.image = sparklineImage()
        button.imagePosition = .imageRight
    }

    /// Compact filled-bar chart of model memory usage drawn into the menu bar.
    private func sparklineImage() -> NSImage {
        let width: CGFloat = 52
        let height: CGFloat = 16
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()

        let rect = NSRect(x: 0, y: 0, width: width, height: height).insetBy(dx: 1.5, dy: 2)
        let denom = Double(totalPhysicalMemory)
        let bars = Array(memorySamples.suffix(18))
        let count = bars.count
        guard count > 0 else {
            image.unlockFocus()
            return image
        }

        // Baseline
        let base = NSBezierPath()
        base.move(to: NSPoint(x: rect.minX, y: rect.minY))
        base.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        base.lineWidth = 0.5
        NSColor.secondaryLabelColor.setStroke()
        base.stroke()

        let slot = rect.width / CGFloat(count)
        let barWidth = max(slot - 1.0, 1.5)
        let barColor = (state == .starting) ? NSColor.systemOrange : NSColor.systemGreen

        for (i, sample) in bars.enumerated() {
            let ratio = min(Double(sample.model) / denom, 1.0)
            let h = max(CGFloat(ratio) * rect.height, 1.5)
            let x = rect.minX + CGFloat(i) * slot
            let barRect = NSRect(x: x, y: rect.minY, width: barWidth, height: h)
            let path = NSBezierPath(roundedRect: barRect, xRadius: 1.0, yRadius: 1.0)
            barColor.withAlphaComponent(0.9).setFill()
            path.fill()
        }

        image.unlockFocus()
        return image
    }

    @objc private func toggleMemoryGraph() {
        showMemoryGraph.toggle()
        savePreferences()
        graphToggleItem.state = showMemoryGraph ? .on : .off
        updateStatusBarImage()
    }

    // MARK: - Live metrics (llama-server /metrics, requires --metrics flag)

    private func fetchMetrics() {
        guard state == .runningManaged || state == .runningExternal else { return }
        guard let url = URL(string: "http://127.0.0.1:\(port)/metrics") else { return }

        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  let data = data,
                  let body = String(data: data, encoding: .utf8) else { return }
            let parsed = Self.parsePrometheus(body)
            DispatchQueue.main.async {
                self.metrics = parsed
                self.updateMetricsLabels()
            }
        }.resume()
    }

    private func updateMetricsLabels() {
        var throughput = "\u{2014}"
        if let t = metrics.promptTokensPerSecond {
            throughput = String(format: "%.1f tok/s prompt", t)
            if let p = metrics.predictedTokensPerSecond {
                throughput += String(format: " \u{B7} %.1f tok/s gen", p)
            }
        }
        metricsItem.title = "Throughput: \(throughput)"

        // llama.cpp 1.1.x doesn't expose a KV-usage gauge; we use n_tokens_max
        // (largest observed sequence length) against the configured context size.
        var ctx = "\u{2014}"
        if let used = metrics.kvUsedTokens {
            let total = selectedPreset.rawValue
            let ratio = Double(used) / Double(total)
            let warn = ratio >= 0.9 ? " \u{26A0}\u{FE0F}" : ""
            ctx = "\(used) / \(total) tokens" + String(format: " (%.0f%%)%@", ratio * 100, warn)
        }
        contextItem.title = "KV context: \(ctx)"
    }

    /// Minimal Prometheus exposition parser.
    ///
    /// llama.cpp 1.1.x exposes gauges under the namespace `llamacpp:`
    /// (the prefix is concatenated at runtime, so older builds may use
    /// a bare name). The relevant metrics:
    ///   llamacpp:prompt_tokens_seconds   - average prompt throughput (tok/s)
    ///   llamacpp:predicted_tokens_seconds - average generation throughput (tok/s)
    ///   llamacpp:n_tokens_max            - largest observed sequence length
    private static func parsePrometheus(_ body: String) -> ServerMetrics {
        var m = ServerMetrics()
        for rawLine in body.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            // Sample lines look like: llamacpp:prompt_tokens_seconds 12.34
            // or with labels: llamacpp:foo{bar="x"} 1.0
            guard let braceIndex = line.firstIndex(of: "{") else {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 2, let value = Double(parts[1]) else { continue }
                apply(&m, name: stripNamespace(String(parts[0])), value: value)
                continue
            }
            let name = String(line[line.startIndex..<braceIndex])
            let rest = line[line.index(after: braceIndex)...]
            guard let closeIndex = rest.lastIndex(of: "}"),
                  let value = Double(rest[rest.index(after: closeIndex)...].trimmingCharacters(in: .whitespaces)) else { continue }
            apply(&m, name: stripNamespace(name), value: value)
        }
        return m
    }

    private static func stripNamespace(_ name: String) -> String {
        // Accept both "llamacpp:foo" (current) and bare "foo" (older builds).
        if let colonIndex = name.firstIndex(of: ":") {
            return String(name[name.index(after: colonIndex)...])
        }
        return name
    }

    private static func apply(_ m: inout ServerMetrics, name: String, value: Double) {
        switch name {
        case "prompt_tokens_seconds":
            m.promptTokensPerSecond = value
        case "predicted_tokens_seconds":
            m.predictedTokensPerSecond = value
        case "n_tokens_max":
            m.kvUsedTokens = Int(value)
        default:
            break
        }
    }

    // MARK: - Launch at login

    private func isLaunchAtLoginEnabled() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    @objc private func toggleLaunchAtLogin() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if isLaunchAtLoginEnabled() {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            lastErrorMessage = "Launch at login failed: \(error.localizedDescription)"
        }
        updateUI()
    }

    // MARK: - Server control

    @objc private func toggleServer() {
        lastErrorMessage = nil
        switch state {
        case .stopped:
            autoRestartAttempts = 0
            startServer()
        case .starting, .runningManaged:
            autoRestartEnabled = false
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

    @objc private func changePort() {
        let alert = NSAlert()
        alert.messageText = "Change llama-server port"
        alert.informativeText = "The server will restart on the new port."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.stringValue = String(port)
        alert.accessoryView = field

        alert.window.initialFirstResponder = field
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return }

        guard let newPort = Int(field.stringValue.trimmingCharacters(in: .whitespaces)),
              newPort >= 1024, newPort <= 65535, newPort != port else { return }
        port = newPort
        savePreferences()
        lastErrorMessage = nil
        memorySamples.removeAll()
        externalServerPid = nil
        restartIfManaged()
        updateUI()
    }

    private func restartIfManaged() {
        updateUI()
        if state == .runningManaged || state == .starting {
            stopManagedProcessOnly()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self = self else { return }
                self.autoRestartAttempts = 0
                self.startServer()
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
                "--metrics",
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
                "--metrics",
                "--host", "127.0.0.1",
                "--port", String(port),
            ])
        }

        return .success(args)
    }

    /// Appends one line to the log file (never truncates).
    private func writeLogMessage(_ message: String) {
        let url = URL(fileURLWithPath: logPath)
        if !FileManager.default.fileExists(atPath: logPath) {
            try? Data().write(to: url)
        }
        if let fh = try? FileHandle(forWritingTo: url) {
            fh.seekToEndOfFile()
            fh.write(Data((message + "\n").utf8))
            fh.closeFile()
        }
    }

    private func startServer() {
        guard let llamaServerPath = resolveLlamaServerPath() else {
            lastErrorMessage = "Error: llama-server not found (brew install llama.cpp)"
            writeLogMessage("[\(Date())] \(lastErrorMessage!)")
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

        // Truncate the server log once per launch; app-level messages append.
        FileManager.default.createFile(atPath: logPath, contents: nil, attributes: nil)
        logFileHandle = FileHandle(forWritingAtPath: logPath)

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

        lastLaunchDate = Date()
        autoRestartAttempts = 0

        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.serverProcess = nil
                // Close the log handle exactly once (guard: stopManagedProcessOnly may
                // have already closed it during a user-initiated stop).
                if let fh = self.logFileHandle {
                    self.logFileHandle = nil
                    fh.closeFile()
                }
                if self.state == .starting || self.state == .runningManaged {
                    self.handleUnexpectedExit()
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

    /// Auto-restart with backoff after an unexpected crash (max 3 attempts).
    private func handleUnexpectedExit() {
        guard autoRestartEnabled else {
            state = .stopped
            lastErrorMessage = "Server exited unexpectedly."
            updateUI()
            return
        }

        let backoff: TimeInterval
        if autoRestartAttempts < 3 && Date().timeIntervalSince(lastLaunchDate) >= 30 {
            // Quick crash-loop protection: don't restart more than 3 times within 30 s.
            backoff = 2.0 * Double(autoRestartAttempts + 1)
        } else {
            state = .stopped
            lastErrorMessage = "Server exited unexpectedly (auto-restart disabled after repeated crashes)."
            updateUI()
            return
        }

        autoRestartAttempts += 1
        state = .starting
        updateUI()
        writeLogMessage("[\(Date())] Unexpected exit; auto-restart attempt \(autoRestartAttempts) in \(Int(backoff))s")
        DispatchQueue.main.asyncAfter(deadline: .now() + backoff) { [weak self] in
            guard let self = self else { return }
            guard self.autoRestartEnabled, self.state == .starting else { return }
            self.startServer()
        }
    }

    private func stopManagedProcessOnly() {
        autoRestartEnabled = false
        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
        serverProcess = nil
        if let fh = logFileHandle {
            logFileHandle = nil
            fh.closeFile()
        }
    }

    /// Stops an externally started server: SIGTERM, verify, escalate to SIGKILL.
    private func stopExternalServerOnPort() {
        guard let pids = pidListeningOnPort(), pids != 0 else { return }

        kill(pids, SIGTERM)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            // Verify termination for up to 3 s.
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 0.2)
                if self.pidListeningOnPort() == nil {
                    return
                }
            }
            // Still listening: escalate.
            if let pid = self.pidListeningOnPort() {
                kill(pid, SIGKILL)
            }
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