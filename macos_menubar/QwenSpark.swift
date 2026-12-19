import Cocoa
import Foundation
import Darwin
import ServiceManagement
import UserNotifications
import UniformTypeIdentifiers

// MARK: - Memory sampling helpers

/// Returns the process memory footprint in bytes using a single zero-overhead
/// `proc_pid_rusage` syscall (taking the max of physical footprint and resident
/// size so both Metal/KV allocations and mmap-resident GGUF pages are reflected).
private func processMemoryBytes(pid: Int32) -> UInt64? {
    var usage = rusage_info_v4()
    let rc = withUnsafeMutablePointer(to: &usage) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    guard rc == 0 else { return nil }
    return max(usage.ri_phys_footprint, usage.ri_resident_size)
}

/// Lists direct child PIDs of `pid` using libproc (zero subprocess overhead).
private func childPids(of pid: Int32) -> [Int32] {
    var children = [Int32](repeating: 0, count: 32)
    let count = children.withUnsafeMutableBytes { buf in
        proc_listchildpids(pid, buf.baseAddress, Int32(buf.count))
    }
    guard count > 0 else { return [] }
    return Array(children.prefix(min(Int(count), children.count))).filter { $0 > 0 }
}

/// Sums memory of `rootPid` and its direct children (captures `strata` Metal child
/// processes spawned by Strata's Python `serve.server`).
private func processTreeMemoryBytes(rootPid: Int32) -> UInt64? {
    var total: UInt64 = 0
    var found = false
    if let root = processMemoryBytes(pid: rootPid) {
        total += root
        found = true
    }
    for child in childPids(of: rootPid) {
        if let m = processMemoryBytes(pid: child) {
            total += m
            found = true
        }
    }
    return found ? total : nil
}

/// Sends a signal to direct children first, then to `rootPid`.
private func signalProcessTree(rootPid: Int32, signal: Int32) {
    for child in childPids(of: rootPid) {
        kill(child, signal)
    }
    kill(rootPid, signal)
}

private struct SystemMemoryStats {
    var totalBytes: UInt64
    var availableBytes: UInt64 // free + inactive
    var usedBytes: UInt64
    var compressedBytes: UInt64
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
    let used = total > available ? total - available : 0
    return SystemMemoryStats(
        totalBytes: total,
        availableBytes: available,
        usedBytes: used,
        compressedBytes: compressed
    )
}

private func formatGB(_ bytes: UInt64) -> String {
    String(format: "%.1f GB", Double(bytes) / 1_073_741_824.0)
}

// MARK: - Dropdown Memory History Graph View

private struct MemorySample {
    var model: UInt64
    var system: UInt64
}

private final class MemoryHistoryGraphView: NSView {
    private var samples: [MemorySample] = []
    private var totalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    private var isStarting: Bool = false
    private var isServerRunning: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        autoresizingMask = [.width]
    }

    func update(samples: [MemorySample], totalBytes: UInt64, isStarting: Bool, isServerRunning: Bool) {
        self.samples = samples
        self.totalBytes = max(totalBytes, 1)
        self.isStarting = isStarting
        self.isServerRunning = isServerRunning
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Symmetric horizontal insets aligned with standard macOS NSMenuItem margins.
        let cardRect = bounds.insetBy(dx: 16, dy: 4)
        guard cardRect.width > 80, cardRect.height > 48 else { return }

        // Adaptive card background + subtle border.
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        cardPath.fill()
        NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
        cardPath.lineWidth = 0.75
        cardPath.stroke()

        let legendHeight: CGFloat = 22
        let innerPadX: CGFloat = 10
        let plotTopPad: CGFloat = 8
        let plotRect = NSRect(
            x: cardRect.minX + innerPadX,
            y: cardRect.minY + legendHeight + 2,
            width: cardRect.width - innerPadX * 2,
            height: cardRect.height - legendHeight - plotTopPad - 4
        )
        guard plotRect.width > 20, plotRect.height > 20 else { return }

        // Horizontal gridlines (25%, 50%, 75%, 100%).
        let gridColor = NSColor.separatorColor.withAlphaComponent(0.30)
        gridColor.setStroke()
        for frac in [0.25, 0.50, 0.75, 1.0] {
            let y = plotRect.minY + plotRect.height * CGFloat(frac)
            let line = NSBezierPath()
            line.move(to: NSPoint(x: plotRect.minX, y: y))
            line.line(to: NSPoint(x: plotRect.maxX, y: y))
            line.lineWidth = 0.5
            line.stroke()
        }

        // Right-aligned Y-axis scale labels (max and 50%).
        let axisAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let maxLabel = formatGB(totalBytes) as NSString
        let maxSize = maxLabel.size(withAttributes: axisAttrs)
        maxLabel.draw(
            at: NSPoint(x: plotRect.maxX - maxSize.width - 2, y: plotRect.maxY - maxSize.height - 1),
            withAttributes: axisAttrs
        )
        let midLabel = formatGB(totalBytes / 2) as NSString
        let midSize = midLabel.size(withAttributes: axisAttrs)
        midLabel.draw(
            at: NSPoint(x: plotRect.maxX - midSize.width - 2, y: plotRect.midY - midSize.height / 2),
            withAttributes: axisAttrs
        )

        let systemColor = NSColor.systemOrange
        let modelColor = isStarting ? NSColor.systemYellow : NSColor.systemGreen

        if samples.count >= 2 {
            drawSeries(
                values: samples.map { Double($0.system) / Double(totalBytes) },
                in: plotRect,
                stroke: systemColor,
                fillAlpha: 0.14
            )
            if isServerRunning {
                drawSeries(
                    values: samples.map { Double($0.model) / Double(totalBytes) },
                    in: plotRect,
                    stroke: modelColor,
                    fillAlpha: 0.24
                )
            }
        } else if let single = samples.last {
            let sysRatio = min(max(Double(single.system) / Double(totalBytes), 0), 1)
            let sysY = plotRect.minY + CGFloat(sysRatio) * plotRect.height
            let sysLine = NSBezierPath()
            sysLine.move(to: NSPoint(x: plotRect.minX, y: sysY))
            sysLine.line(to: NSPoint(x: plotRect.maxX, y: sysY))
            sysLine.lineWidth = 1.5
            systemColor.setStroke()
            sysLine.stroke()

            if isServerRunning {
                let modRatio = min(max(Double(single.model) / Double(totalBytes), 0), 1)
                let modY = plotRect.minY + CGFloat(modRatio) * plotRect.height
                let modLine = NSBezierPath()
                modLine.move(to: NSPoint(x: plotRect.minX, y: modY))
                modLine.line(to: NSPoint(x: plotRect.maxX, y: modY))
                modLine.lineWidth = 1.5
                modelColor.setStroke()
                modLine.stroke()
            }
        } else {
            let emptyText = "Collecting memory samples\u{2026}" as NSString
            let emptySize = emptyText.size(withAttributes: axisAttrs)
            emptyText.draw(
                at: NSPoint(x: plotRect.midX - emptySize.width / 2, y: plotRect.midY - emptySize.height / 2),
                withAttributes: axisAttrs
            )
        }

        // Bottom legend strip inside the card (generous clearance, never clipped).
        let legendY = cardRect.minY + 4
        let dotSize: CGFloat = 7
        let legendAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.85),
        ]

        let modelText: String
        if isServerRunning, let last = samples.last {
            modelText = "Model \(formatGB(last.model))"
        } else {
            modelText = "Model \u{2014}"
        }
        let sysText: String
        if let last = samples.last {
            sysText = "System \(formatGB(last.system))"
        } else {
            sysText = "System \u{2014}"
        }

        var cursorX = plotRect.minX
        let textH = (modelText as NSString).size(withAttributes: legendAttrs).height
        let dotY = legendY + (textH - dotSize) / 2

        modelColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: cursorX, y: dotY, width: dotSize, height: dotSize)).fill()
        cursorX += dotSize + 5
        (modelText as NSString).draw(at: NSPoint(x: cursorX, y: legendY), withAttributes: legendAttrs)
        cursorX += (modelText as NSString).size(withAttributes: legendAttrs).width + 14

        systemColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: cursorX, y: dotY, width: dotSize, height: dotSize)).fill()
        cursorX += dotSize + 5
        (sysText as NSString).draw(at: NSPoint(x: cursorX, y: legendY), withAttributes: legendAttrs)
    }

    private func drawSeries(values: [Double], in rect: NSRect, stroke: NSColor, fillAlpha: CGFloat) {
        guard values.count >= 2 else { return }
        let stepX = rect.width / CGFloat(values.count - 1)

        let linePath = NSBezierPath()
        let fillPath = NSBezierPath()

        for (i, raw) in values.enumerated() {
            let ratio = min(max(raw, 0.0), 1.0)
            let x = rect.minX + CGFloat(i) * stepX
            let y = rect.minY + CGFloat(ratio) * rect.height
            let pt = NSPoint(x: x, y: y)
            if i == 0 {
                linePath.move(to: pt)
                fillPath.move(to: NSPoint(x: x, y: rect.minY))
                fillPath.line(to: pt)
            } else {
                linePath.line(to: pt)
                fillPath.line(to: pt)
            }
        }

        fillPath.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        fillPath.close()

        stroke.withAlphaComponent(fillAlpha).setFill()
        fillPath.fill()

        stroke.setStroke()
        linePath.lineWidth = 1.5
        linePath.lineJoinStyle = .round
        linePath.stroke()
    }
}

enum ServerState: Equatable {
    case stopped
    case starting
    case runningManaged
    case runningExternal
}

enum EngineBackend: String, CaseIterable {
    case strataT1 = "strata-t1"
    case strataT3 = "strata-t3"
    case nemochonk = "nemochonk"

    var label: String {
        switch self {
        case .strataT1: return "Qwen4-35B \u{B7} Strata T=1 (135+ tok/s \u{B7} 512K \u{B7} Default)"
        case .strataT3: return "Qwen4-35B \u{B7} Strata Looped T=3 (92+ tok/s \u{B7} 7.5 GB \u{B7} 512K)"
        case .nemochonk: return "NemoChonk-Nano-95B (27 tok/s \u{B7} 128K \u{B7} SSD Stream)"
        }
    }

    var shortLabel: String {
        switch self {
        case .strataT1: return "Strata T1"
        case .strataT3: return "Strata T3"
        case .nemochonk: return "NemoChonk 95B"
        }
    }

    var isNemoChonk: Bool {
        return self == .nemochonk
    }

    var strataMode: String {
        switch self {
        case .strataT1: return "t1"
        case .strataT3: return "t3"
        case .nemochonk: return "nemochonk"
        }
    }
}

enum NemoChonkContext: Int, CaseIterable {
    case ctx32k = 32768
    case ctx64k = 65536
    case ctx128k = 131072

    var label: String {
        switch self {
        case .ctx32k: return "32K (32,768 tokens)"
        case .ctx64k: return "64K (65,536 tokens)"
        case .ctx128k: return "128K (131,072 tokens \u{B7} Default)"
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

enum NemoChonkArena: String, CaseIterable {
    case fast11 = "11.0"
    case low8 = "8.0"
    case auto = "auto"

    var label: String {
        switch self {
        case .fast11: return "11.0 GB (Fastest \u{B7} 24 GB Mac \u{B7} Default)"
        case .low8: return "8.0 GB (Low RAM)"
        case .auto: return "Auto (Dynamic Cap)"
        }
    }

    var shortLabel: String {
        switch self {
        case .fast11: return "Arena 11 GB"
        case .low8: return "Arena 8 GB"
        case .auto: return "Arena Auto"
        }
    }

    var cliValue: String? {
        switch self {
        case .fast11: return "11.0"
        case .low8: return "8.0"
        case .auto: return nil
        }
    }
}

enum StrataArenaProfile: String, CaseIterable {
    case resident = "resident"
    case balanced = "balanced"

    var label: String {
        switch self {
        case .resident: return "Resident Zero-Cut (12.7 GB \u{B7} ~135 tok/s \u{B7} Lossless)"
        case .balanced: return "Balanced (9.5 GB \u{B7} ~12.5 GB RSS)"
        }
    }

    var shortLabel: String {
        switch self {
        case .resident: return "Zero-Cut 12.7 GB"
        case .balanced: return "Balanced 9.5 GB"
        }
    }

    var arenaGB: String {
        switch self {
        case .resident: return "12.7"
        case .balanced: return "9.5"
        }
    }
}

enum StrataVisionMode: String, CaseIterable {
    case off = "off"
    case gpu = "gpu"
    case cpu = "cpu"

    var label: String {
        switch self {
        case .off: return "Off (Text only)"
        case .gpu: return "Metal GPU \u{B7} Elastic (~0.45s/img \u{B7} 0 GB idle)"
        case .cpu: return "CPU \u{B7} Elastic (0 Metal VRAM \u{B7} 0 GB idle)"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: return "Off"
        case .gpu: return "Vision GPU"
        case .cpu: return "Vision CPU"
        }
    }

    var isEnabled: Bool {
        return self != .off
    }

    var usesGpu: Bool {
        return self == .gpu
    }
}

/// Parsed Strata-Metal JSON `/metrics` values.
private struct ServerMetrics {
    var promptTokensPerSecond: Double?
    var predictedTokensPerSecond: Double?
    var kvUsedTokens: Int?
    var kvMaxTokens: Int?
}

/// Latest GitHub release metadata for `strata-metal`.
private struct StrataReleaseInfo {
    var tag: String
    var publishedAt: Date?
    var htmlURL: String
    var summary: String?
}

final class QwenSparkAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private let logPath = "/tmp/qwenspark-strata-server.log"
    private let nemoLogPath = "/tmp/qwenspark-nemochonk-server.log"
    private static let defaultPort = 8080
    private static let legacyIQ3XXSFilename = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"
    private static let nemoModelFilename = "NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf"
    private static let nemoModelURL = "https://huggingface.co/unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF/resolve/main/NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf"

    private let defaultsEngineKey = "QwenSpark.selectedEngine"
    private let defaultsStrataBoostKey = "QwenSpark.enableMetal4Boost"
    private let defaultsStrataArenaKey = "QwenSpark.selectedStrataArena"
    private let defaultsStrataVisionKey = "QwenSpark.selectedStrataVision"
    private let defaultsNemoContextKey = "QwenSpark.selectedNemoContext"
    private let defaultsNemoArenaKey = "QwenSpark.selectedNemoArena"
    private let defaultsNemoSpecKey = "QwenSpark.enableNemoSpec"
    private let defaultsNemoModelPathKey = "QwenSpark.customNemoModelPath"
    private let defaultsTokInBarKey = "QwenSpark.showAvgTokensInMenuBar"
    private let defaultsPortKey = "QwenSpark.port"
    private let defaultsLastNotifiedReleaseKey = "QwenSpark.lastNotifiedStrataRelease"

    private let totalPhysicalMemory = ProcessInfo.processInfo.physicalMemory
    private let maxMemorySamples = 72 // ~3 minutes at the 2.5 s poll interval
    private var memorySamples: [MemorySample] = []
    private var showAvgTokensInMenuBar = true
    private var externalServerPid: Int32?
    private var externalPidLookupInFlight = false

    // Live metrics from Strata-Metal JSON `/metrics`.
    private var metrics = ServerMetrics()

    // Strata-Metal GitHub Release update checker state.
    private var installedStrataTag: String?
    private var installedStrataBinaryDate: Date?
    private var latestStrataRelease: StrataReleaseInfo?
    private var strataUpdateAvailable = false
    private var updateCheckInFlight = false
    private var updateCheckTimer: Timer?

    // Crash auto-restart bookkeeping.
    private var autoRestartEnabled = true
    private var autoRestartAttempts = 0
    private var lastLaunchDate = Date.distantPast

    private var memoryGraphView: MemoryHistoryGraphView!
    private var modelMemoryItem: NSMenuItem!
    private var systemMemoryItem: NSMenuItem!
    private var avgTokensToggleItem: NSMenuItem!
    private var metricsItem: NSMenuItem!
    private var contextItem: NSMenuItem!
    private var portMenuItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!

    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var detailMenuItem: NSMenuItem!
    private var toggleMenuItem: NSMenuItem!
    private var updateBannerItem: NSMenuItem!
    private var engineItems: [EngineBackend: NSMenuItem] = [:]
    private var strataOptionsItem: NSMenuItem!
    private var metal4BoostMenuItem: NSMenuItem!
    private var strataArenaItems: [StrataArenaProfile: NSMenuItem] = [:]
    private var strataVisionItems: [StrataVisionMode: NSMenuItem] = [:]
    private var strataVisionSetupItem: NSMenuItem!
    private var nemoOptionsItem: NSMenuItem!
    private var nemoContextItems: [NemoChonkContext: NSMenuItem] = [:]
    private var nemoArenaItems: [NemoChonkArena: NSMenuItem] = [:]
    private var nemoSpecMenuItem: NSMenuItem!
    private var nemoSelectModelItem: NSMenuItem!
    private var nemoPackExpertsItem: NSMenuItem!
    private var nemoInstallModelItem: NSMenuItem!
    private var toolsMenuItem: NSMenuItem!
    private var installStrataMenuItem: NSMenuItem!
    private var checkUpdatesMenuItem: NSMenuItem!

    private var serverProcess: Process?
    private var logFileHandle: FileHandle?
    private var pollTimer: Timer?
    private var selectedEngine: EngineBackend = .strataT1
    private var enableMetal4Boost: Bool = true
    private var selectedStrataArena: StrataArenaProfile = .resident
    private var selectedStrataVision: StrataVisionMode = .off
    private var selectedNemoContext: NemoChonkContext = .ctx128k
    private var selectedNemoArena: NemoChonkArena = .fast11
    private var enableNemoSpec: Bool = false
    private var customNemoModelPath: String?
    private var state: ServerState = .stopped
    private var healthCheckInFlight = false
    private var lastErrorMessage: String?
    private var port: Int = QwenSparkAppDelegate.defaultPort

    private var qwen4ModelsDir: String {
        if let custom = ProcessInfo.processInfo.environment["LOCAL_LLM_MODELS_DIR"], !custom.isEmpty {
            return (custom as NSString).expandingTildeInPath
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".local/share/local-llm/models/qwen4-35b-a3b")
    }

    private var strataRepoSlug: String {
        let raw = ProcessInfo.processInfo.environment["STRATA_METAL_REPO"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "RiccardoTOTI/strata-metal" : raw
    }

    private var strataBranch: String {
        let raw = ProcessInfo.processInfo.environment["STRATA_METAL_BRANCH"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "main" : raw
    }

    private let strataMmprojURL = "https://huggingface.co/alesha-pro/Qwen4-35B-A3B-GSQ-RCO-Uncensored-GGUF/resolve/main/mmproj-F16.gguf"

    private func resolveStrataBinary(in dir: String) -> String? {
        let fm = FileManager.default
        let candidates = [
            (dir as NSString).appendingPathComponent("bin/strata"),
            (dir as NSString).appendingPathComponent("build-q4-metal/strata"),
        ].filter { fm.isExecutableFile(atPath: $0) }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        return candidates.max { a, b in
            let da = (try? fm.attributesOfItem(atPath: a)[.modificationDate] as? Date) ?? .distantPast
            let db = (try? fm.attributesOfItem(atPath: b)[.modificationDate] as? Date) ?? .distantPast
            return da < db
        }
    }

    private func resolveStrataVisionBinary(in dir: String) -> String? {
        let fm = FileManager.default
        let candidates = [
            (dir as NSString).appendingPathComponent("bin/strata-vision"),
            (dir as NSString).appendingPathComponent("build-vision/bin/strata-vision"),
        ].filter { fm.isExecutableFile(atPath: $0) }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        return candidates.max { a, b in
            let da = (try? fm.attributesOfItem(atPath: a)[.modificationDate] as? Date) ?? .distantPast
            let db = (try? fm.attributesOfItem(atPath: b)[.modificationDate] as? Date) ?? .distantPast
            return da < db
        }
    }

    private func isNonEmptyFile(_ path: String) -> Bool {
        let fm = FileManager.default
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard fm.fileExists(atPath: resolved),
              let attrs = try? fm.attributesOfItem(atPath: resolved),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.uint64Value > 0
    }

    private func findMmprojGguf(in directory: String) -> String? {
        let fm = FileManager.default
        let canonical = (directory as NSString).appendingPathComponent("mmproj-F16.gguf")
        if isNonEmptyFile(canonical) {
            return canonical
        }
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return nil }
        let matches = entries
            .filter { name in
                let lower = name.lowercased()
                return lower.hasPrefix("mmproj") && lower.hasSuffix(".gguf")
            }
            .sorted()
        for name in matches {
            let full = (directory as NSString).appendingPathComponent(name)
            if isNonEmptyFile(full) {
                return full
            }
        }
        return nil
    }

    private func resolveStrataMmprojPath(in strataDir: String, baseConfig: [String: Any]? = nil) -> String? {
        if let custom = ProcessInfo.processInfo.environment["STRATA_MMPROJ_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            if isNonEmptyFile(expanded) {
                return expanded
            }
        }
        let strataModelDir = (strataDir as NSString).appendingPathComponent("models/qwen4-gsq-iq3xxs")
        if let found = findMmprojGguf(in: strataModelDir) {
            return found
        }
        if let found = findMmprojGguf(in: qwen4ModelsDir) {
            return found
        }
        if let visionCfg = baseConfig?["vision"] as? [String: Any],
           let existing = visionCfg["mmproj"] as? String,
           !existing.isEmpty,
           isNonEmptyFile(existing) {
            return existing
        }
        return nil
    }

    private func strataVisionMissingAssets(in strataDir: String) -> [String] {
        var missing: [String] = []
        if resolveStrataVisionBinary(in: strataDir) == nil {
            missing.append("strata-vision binary")
        }
        if resolveStrataMmprojPath(in: strataDir) == nil {
            missing.append("mmproj-F16.gguf")
        }
        return missing
    }

    private func resolveNemoChonkBinary(in dir: String) -> String? {
        let fm = FileManager.default
        let candidates = [
            (dir as NSString).appendingPathComponent("bin/strata-nemochonk"),
            (dir as NSString).appendingPathComponent("build-q4-metal/strata-nemochonk"),
        ].filter { fm.isExecutableFile(atPath: $0) }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        return candidates.max { a, b in
            let da = (try? fm.attributesOfItem(atPath: a)[.modificationDate] as? Date) ?? .distantPast
            let db = (try? fm.attributesOfItem(atPath: b)[.modificationDate] as? Date) ?? .distantPast
            return da < db
        }
    }

    private func resolveNemoChonkModelPath(in strataDir: String?) -> String? {
        if let custom = customNemoModelPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            if isNonEmptyFile(expanded) {
                return expanded
            }
        }
        if let envPath = ProcessInfo.processInfo.environment["STRATA_NEMOCHONK_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            let expanded = (envPath as NSString).expandingTildeInPath
            if isNonEmptyFile(expanded) {
                return expanded
            }
        }

        let fm = FileManager.default
        var scanRoots: [String] = []
        if let dir = strataDir {
            scanRoots.append((dir as NSString).appendingPathComponent("models"))
        }
        scanRoots.append((NSHomeDirectory() as NSString).appendingPathComponent(".local/share/local-llm/models"))

        var found: [String] = []
        for root in scanRoots {
            guard let topEntries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in topEntries.sorted() {
                let full = (root as NSString).appendingPathComponent(entry)
                let lower = entry.lowercased()
                if lower.hasSuffix(".gguf"), !lower.hasSuffix(".part"), lower.contains("nemochonk"), isNonEmptyFile(full) {
                    found.append(full)
                    continue
                }
                var isDir: ObjCBool = false
                if lower.contains("nemochonk"), fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue,
                   let subEntries = try? fm.contentsOfDirectory(atPath: full) {
                    for sub in subEntries.sorted() {
                        let subLower = sub.lowercased()
                        if subLower.hasSuffix(".gguf"), !subLower.hasSuffix(".part"), subLower.contains("nemochonk") {
                            let subFull = (full as NSString).appendingPathComponent(sub)
                            if isNonEmptyFile(subFull) {
                                found.append(subFull)
                            }
                        }
                    }
                }
            }
        }
        if let preferred = found.first(where: { $0.lowercased().contains("ud-iq2_xxs") }) {
            return preferred
        }
        return found.first
    }

    private func hasPackedNemoExperts(for modelPath: String) -> Bool {
        return isNonEmptyFile(modelPath + ".experts")
    }

    private func nemoProfilePath(for modelPath: String) -> String {
        let dir = (modelPath as NSString).deletingLastPathComponent
        return (dir as NSString).appendingPathComponent("nc_profile.bin")
    }

    private func resolveStrataDir() -> String? {
        var candidates: [String] = []
        if let custom = ProcessInfo.processInfo.environment["STRATA_METAL_DIR"], !custom.isEmpty {
            candidates.append((custom as NSString).expandingTildeInPath)
        }
        let home = NSHomeDirectory() as NSString
        candidates.append(contentsOf: [
            home.appendingPathComponent("Desktop/strata-metal"),
            home.appendingPathComponent(".local/share/qwenspark/strata-metal"),
            home.appendingPathComponent("strata-metal"),
        ])
        let fm = FileManager.default
        for dir in candidates {
            let py = (dir as NSString).appendingPathComponent(".venv/bin/python")
            let hasStrata = resolveStrataBinary(in: dir) != nil && fm.isExecutableFile(atPath: py)
            let hasNemo = resolveNemoChonkBinary(in: dir) != nil
            if hasStrata || hasNemo {
                return dir
            }
        }
        return nil
    }

    private func strataConfigPath(in strataDir: String, mode: String) -> String {
        return (strataDir as NSString).appendingPathComponent("models/qwen4-gsq-iq3xxs/configs/config-\(mode).json")
    }

    private func activeLogPath() -> String {
        if selectedEngine.isNemoChonk {
            return nemoLogPath
        }
        if let dir = resolveStrataDir() {
            let mode = selectedEngine.strataMode
            let logNames = (mode == "t3")
                ? ["gsq-iq3xxs-looped-t3.log", "gsq-iq3xxs-t3.log"]
                : ["gsq-iq3xxs-\(mode).log"]
            for name in logNames {
                let engineLog = (dir as NSString).appendingPathComponent("models/qwen4-gsq-iq3xxs/logs/\(name)")
                if FileManager.default.fileExists(atPath: engineLog) {
                    return engineLog
                }
            }
        }
        return logPath
    }

    /// Generates a temporary runtime Strata config overlaying Metal 4 Boost flags,
    /// selected T=1 expert arena size, optional mmproj Vision sidecar, and the resolved
    /// `strata` binary path without mutating the user's on-disk `config-<mode>.json`.
    private func prepareStrataRuntimeConfig(baseConfigPath: String, strataDir: String, mode: String) -> Result<String, NSError> {
        guard let raw = try? Data(contentsOf: URL(fileURLWithPath: baseConfigPath)),
              var cfg = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            return .success(baseConfigPath)
        }
        if let bin = resolveStrataBinary(in: strataDir) {
            cfg["exe"] = bin
        }
        var cfgEnv = (cfg["env"] as? [String: Any]) ?? [:]
        if enableMetal4Boost {
            cfgEnv["STRATA_METAL_ZERO_CUT"] = "1"
            cfgEnv["STRATA_METAL_KV_HOT_NOCUT"] = "1"
            cfgEnv["STRATA_METAL_HC_MMA"] = "2"
            cfgEnv["STRATA_METAL_DENSE_MMA"] = "1"
            cfgEnv["STRATA_METAL_MOE_F16"] = "1"
            cfgEnv["STRATA_METAL_MOE_OPT"] = "1"
            cfgEnv["STRATA_METAL_XPREP_OPT"] = "1"
            cfgEnv["STRATA_METAL_FLAT"] = "1"
            cfgEnv["STRATA_METAL_DENSE_OPT"] = "1"
            cfgEnv["STRATA_METAL_CACHE"] = "1"
        } else {
            cfgEnv["STRATA_METAL_ZERO_CUT"] = "0"
            cfgEnv["STRATA_METAL_KV_HOT_NOCUT"] = "0"
            cfgEnv["STRATA_METAL_HC_MMA"] = "0"
            cfgEnv["STRATA_METAL_DENSE_MMA"] = "0"
            cfgEnv["STRATA_METAL_MOE_F16"] = "0"
            cfgEnv["STRATA_METAL_MOE_OPT"] = "0"
            cfgEnv["STRATA_METAL_XPREP_OPT"] = "0"
            cfgEnv["STRATA_METAL_FLAT"] = "0"
            cfgEnv["STRATA_METAL_DENSE_OPT"] = "0"
        }
        let ramGiB = Double(totalPhysicalMemory) / (1024.0 * 1024.0 * 1024.0)
        if mode == "t1" && ramGiB >= 22.0 {
            cfgEnv["STRATA_METAL_ARENA_GB"] = selectedStrataArena.arenaGB
        }
        cfg["env"] = cfgEnv

        var cfgArgs = (cfg["args"] as? [String]) ?? []
        if selectedStrataVision.isEnabled {
            guard let visionBin = resolveStrataVisionBinary(in: strataDir) else {
                let msg = "Missing strata-vision binary. Open Strata-Metal Options \u{2192} Install / Download Vision (mmproj)\u{2026}"
                return .failure(NSError(domain: "QwenSpark", code: 10, userInfo: [NSLocalizedDescriptionKey: msg]))
            }
            guard let mmprojPath = resolveStrataMmprojPath(in: strataDir, baseConfig: cfg) else {
                let msg = "Missing mmproj-F16.gguf. Open Strata-Metal Options \u{2192} Install / Download Vision (mmproj)\u{2026}"
                return .failure(NSError(domain: "QwenSpark", code: 11, userInfo: [NSLocalizedDescriptionKey: msg]))
            }
            if !cfgArgs.contains("--vision") {
                cfgArgs.append("--vision")
            }
            var trunkPath = (strataDir as NSString).appendingPathComponent("models/qwen4-gsq-iq3xxs/trunk40.gguf")
            if let nativeIdx = cfgArgs.firstIndex(of: "--native"), nativeIdx + 1 < cfgArgs.count {
                trunkPath = cfgArgs[nativeIdx + 1]
            }
            let existingVision = cfg["vision"] as? [String: Any]
            var visionCfg: [String: Any] = [
                "exe": visionBin,
                "mmproj": mmprojPath,
                "model": trunkPath,
                "gpu": selectedStrataVision.usesGpu,
                "threads": (existingVision?["threads"] as? Int) ?? 8,
                "max_tokens": (existingVision?["max_tokens"] as? Int) ?? 512,
                "elastic": true,
                "elastic_idle_s": (existingVision?["elastic_idle_s"] as? Int) ?? 120,
            ]
            if selectedStrataVision.usesGpu {
                visionCfg["cpu_exe"] = visionBin
            }
            cfg["vision"] = visionCfg
        } else {
            cfg.removeValue(forKey: "vision")
            var strippedArgs: [String] = []
            var idx = 0
            while idx < cfgArgs.count {
                if cfgArgs[idx] == "--vision" {
                    if idx + 1 < cfgArgs.count && !cfgArgs[idx + 1].hasPrefix("--") {
                        idx += 2
                    } else {
                        idx += 1
                    }
                    continue
                }
                strippedArgs.append(cfgArgs[idx])
                idx += 1
            }
            cfgArgs = strippedArgs
        }
        cfg["args"] = cfgArgs

        let outPath = "/tmp/qwenspark-strata-config-\(mode).json"
        if let encoded = try? JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted, .sortedKeys]) {
            do {
                try encoded.write(to: URL(fileURLWithPath: outPath), options: .atomic)
                return .success(outPath)
            } catch {
                return .success(baseConfigPath)
            }
        }
        return .success(baseConfigPath)
    }

    // MARK: - Strata-Metal release version detection & GitHub update check

    private func runQuickCommand(_ executable: String, arguments: [String], timeout: TimeInterval = 2.0) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return out.isEmpty ? nil : out
    }

    /// Reads the locally installed `strata-metal` release tag from `<dir>/bin/.strata-release`,
    /// falling back to git tags if it is a source checkout, plus the active binary's modification date.
    private func refreshInstalledStrataVersion() {
        guard let dir = resolveStrataDir() else {
            installedStrataTag = nil
            installedStrataBinaryDate = nil
            recomputeUpdateAvailability()
            return
        }
        let fm = FileManager.default
        if let bin = resolveStrataBinary(in: dir),
           let attrs = try? fm.attributesOfItem(atPath: bin),
           let mdate = attrs[.modificationDate] as? Date {
            installedStrataBinaryDate = mdate
        } else {
            installedStrataBinaryDate = nil
        }

        let markerPath = (dir as NSString).appendingPathComponent("bin/.strata-release")
        if let raw = try? String(contentsOfFile: markerPath, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                installedStrataTag = trimmed
                recomputeUpdateAvailability()
                return
            }
        }

        let gitDir = (dir as NSString).appendingPathComponent(".git")
        if fm.fileExists(atPath: gitDir) {
            if let exact = runQuickCommand("/usr/bin/git", arguments: ["-C", dir, "describe", "--tags", "--exact-match", "HEAD"]) {
                installedStrataTag = exact
                recomputeUpdateAvailability()
                return
            }
            if let nearest = runQuickCommand("/usr/bin/git", arguments: ["-C", dir, "describe", "--tags", "--abbrev=0"]) {
                installedStrataTag = nearest
                recomputeUpdateAvailability()
                return
            }
        }

        installedStrataTag = nil
        recomputeUpdateAvailability()
    }

    /// Extracts numeric version components from tags like `v0.2.28-metal.2` -> `[0, 2, 28, 2]`.
    private static func numericVersionComponents(_ tag: String) -> [Int] {
        var nums: [Int] = []
        var current = ""
        for ch in tag {
            if ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                if let val = Int(current) { nums.append(val) }
                current.removeAll()
            }
        }
        if !current.isEmpty, let val = Int(current) { nums.append(val) }
        return nums
    }

    private static func compareReleaseTags(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let va = numericVersionComponents(a)
        let vb = numericVersionComponents(b)
        let count = max(va.count, vb.count)
        for i in 0..<count {
            let na = i < va.count ? va[i] : 0
            let nb = i < vb.count ? vb[i] : 0
            if na != nb { return na < nb ? -1 : 1 }
        }
        return a.compare(b, options: .numeric).rawValue
    }

    private func recomputeUpdateAvailability() {
        guard resolveStrataDir() != nil, let latest = latestStrataRelease else {
            strataUpdateAvailable = false
            return
        }
        if let installed = installedStrataTag, !installed.isEmpty {
            strataUpdateAvailable = Self.compareReleaseTags(latest.tag, installed) > 0
            return
        }
        // Existing install without `.strata-release` marker or git tag: compare release date vs binary mtime.
        if let published = latest.publishedAt, let binDate = installedStrataBinaryDate {
            strataUpdateAvailable = published.timeIntervalSince(binDate) > 120
        } else {
            strataUpdateAvailable = true
        }
    }

    private func configureNotifications() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        DispatchQueue.main.async { [weak self] in
            self?.installStrataMetal()
        }
        completionHandler()
    }

    private func postEngineUpdateNotification(release: StrataReleaseInfo) {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: defaultsLastNotifiedReleaseKey) == release.tag {
            return
        }
        defaults.set(release.tag, forKey: defaultsLastNotifiedReleaseKey)

        let installedText = installedStrataTag ?? "installed version"
        let title = "Strata-Metal Update Available"
        let subtitle = "\(release.tag) is ready"
        let body = "Installed: \(installedText). Click to update via QwenSpark."

        if Bundle.main.bundleURL.pathExtension == "app" {
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.subtitle = subtitle
                    content.body = body
                    content.sound = .default
                    let req = UNNotificationRequest(
                        identifier: "qwenspark.strata.update.\(release.tag)",
                        content: content,
                        trigger: nil
                    )
                    center.add(req, withCompletionHandler: nil)
                } else {
                    Self.postAppleScriptNotification(title: title, subtitle: subtitle, body: body)
                }
            }
        } else {
            Self.postAppleScriptNotification(title: title, subtitle: subtitle, body: body)
        }
    }

    private static func postAppleScriptNotification(title: String, subtitle: String, body: String) {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        let script = "display notification \"\(esc(body))\" with title \"\(esc(title))\" subtitle \"\(esc(subtitle))\""
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
        }
    }

    private static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: raw) { return d }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: raw)
    }

    private func fetchLatestReleaseViaRedirect(repoSlug: String, completion: @escaping (StrataReleaseInfo?) -> Void) {
        guard let url = URL(string: "https://github.com/\(repoSlug)/releases/latest") else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 8
        req.setValue("QwenSpark", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { _, response, error in
            guard error == nil,
                  let finalURL = response?.url?.absoluteString,
                  let range = finalURL.range(of: "/releases/tag/") else {
                completion(nil)
                return
            }
            let tag = String(finalURL[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            guard !tag.isEmpty else {
                completion(nil)
                return
            }
            completion(StrataReleaseInfo(tag: tag, publishedAt: nil, htmlURL: finalURL, summary: nil))
        }.resume()
    }

    private func checkForStrataUpdate(manual: Bool = false) {
        guard !updateCheckInFlight else { return }
        updateCheckInFlight = true
        let repoSlug = strataRepoSlug
        refreshInstalledStrataVersion()

        let handleResult: (StrataReleaseInfo?) -> Void = { [weak self] info in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.updateCheckInFlight = false
                if let info = info {
                    self.latestStrataRelease = info
                    self.recomputeUpdateAvailability()
                    self.updateUI()
                    if self.strataUpdateAvailable {
                        self.postEngineUpdateNotification(release: info)
                    }
                    if manual {
                        self.presentManualUpdateCheckResult(release: info)
                    }
                } else {
                    self.updateUI()
                    if manual {
                        NSApp.activate(ignoringOtherApps: true)
                        let alert = NSAlert()
                        alert.messageText = "Could Not Check for Updates"
                        alert.informativeText = "Unable to reach GitHub releases for \(repoSlug). Check your internet connection and try again."
                        alert.runModal()
                    }
                }
            }
        }

        guard let apiURL = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest") else {
            handleResult(nil)
            return
        }
        var req = URLRequest(url: apiURL)
        req.timeoutInterval = 8
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("QwenSpark", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            if error == nil,
               let http = response as? HTTPURLResponse,
               http.statusCode == 200,
               let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let tag = json["tag_name"] as? String,
               !tag.isEmpty {
                let published = Self.parseISO8601Date(json["published_at"] as? String)
                let htmlURL = (json["html_url"] as? String) ?? "https://github.com/\(repoSlug)/releases/tag/\(tag)"
                let rawBody = (json["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let firstLine = rawBody?.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
                handleResult(StrataReleaseInfo(tag: tag, publishedAt: published, htmlURL: htmlURL, summary: firstLine))
                return
            }
            self?.fetchLatestReleaseViaRedirect(repoSlug: repoSlug, completion: handleResult)
        }.resume()
    }

    private func presentManualUpdateCheckResult(release: StrataReleaseInfo) {
        NSApp.activate(ignoringOtherApps: true)
        if strataUpdateAvailable {
            installStrataMetal()
            return
        }
        let alert = NSAlert()
        if resolveStrataDir() == nil {
            alert.messageText = "Strata-Metal Not Installed"
            alert.informativeText = "Latest release available on GitHub: \(release.tag).\nInstall Strata-Metal now?"
            alert.addButton(withTitle: "Install Strata-Metal\u{2026}")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                installStrataMetal()
            }
        } else {
            alert.messageText = "Strata-Metal Is Up to Date"
            let current = installedStrataTag ?? release.tag
            alert.informativeText = "You are running the latest Strata-Metal release (\(current))."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    @objc private func checkForStrataUpdateManual() {
        checkForStrataUpdate(manual: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadPreferences()
        configureNotifications()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setupMenu()
        refreshInstalledStrataVersion()
        sampleMemory()
        updateUI()
        checkHealth()

        // Block-based timer: no retain cycle, no @objc selector needed.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            self?.pollTimerFired()
        }
        RunLoop.main.add(pollTimer!, forMode: .common)

        // Check GitHub for new Strata-Metal releases shortly after launch and every 4 hours.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.checkForStrataUpdate(manual: false)
        }
        updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { [weak self] _ in
            self?.checkForStrataUpdate(manual: false)
        }
        RunLoop.main.add(updateCheckTimer!, forMode: .common)
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
        updateCheckTimer?.invalidate()
        stopManagedProcessOnly()
    }

    private func loadPreferences() {
        let defaults = UserDefaults.standard
        if let rawEngine = defaults.string(forKey: defaultsEngineKey),
           let parsedEngine = EngineBackend(rawValue: rawEngine) {
            selectedEngine = parsedEngine
        } else {
            selectedEngine = .strataT1
        }
        if defaults.object(forKey: defaultsStrataBoostKey) != nil {
            enableMetal4Boost = defaults.bool(forKey: defaultsStrataBoostKey)
        } else {
            enableMetal4Boost = true
        }
        if let rawArena = defaults.string(forKey: defaultsStrataArenaKey),
           let parsedArena = StrataArenaProfile(rawValue: rawArena) {
            selectedStrataArena = parsedArena
        } else {
            let ramGiB = Double(totalPhysicalMemory) / (1024.0 * 1024.0 * 1024.0)
            selectedStrataArena = (ramGiB >= 22.0) ? .resident : .balanced
        }
        if let rawVision = defaults.string(forKey: defaultsStrataVisionKey),
           let parsedVision = StrataVisionMode(rawValue: rawVision) {
            selectedStrataVision = parsedVision
        } else {
            selectedStrataVision = .off
        }
        let rawNemoCtx = defaults.integer(forKey: defaultsNemoContextKey)
        if let parsedCtx = NemoChonkContext(rawValue: rawNemoCtx) {
            selectedNemoContext = parsedCtx
        } else {
            selectedNemoContext = .ctx128k
        }
        if let rawNemoArena = defaults.string(forKey: defaultsNemoArenaKey),
           let parsedNemoArena = NemoChonkArena(rawValue: rawNemoArena) {
            selectedNemoArena = parsedNemoArena
        } else {
            let ramGiB = Double(totalPhysicalMemory) / (1024.0 * 1024.0 * 1024.0)
            selectedNemoArena = (ramGiB >= 22.0) ? .fast11 : .low8
        }
        if defaults.object(forKey: defaultsNemoSpecKey) != nil {
            enableNemoSpec = defaults.bool(forKey: defaultsNemoSpecKey)
        } else {
            enableNemoSpec = false
        }
        customNemoModelPath = defaults.string(forKey: defaultsNemoModelPathKey)
        if defaults.object(forKey: defaultsTokInBarKey) != nil {
            showAvgTokensInMenuBar = defaults.bool(forKey: defaultsTokInBarKey)
        }
        let storedPort = defaults.integer(forKey: defaultsPortKey)
        if storedPort >= 1024, storedPort <= 65535 {
            port = storedPort
        }
    }

    private func savePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(selectedEngine.rawValue, forKey: defaultsEngineKey)
        defaults.set(enableMetal4Boost, forKey: defaultsStrataBoostKey)
        defaults.set(selectedStrataArena.rawValue, forKey: defaultsStrataArenaKey)
        defaults.set(selectedStrataVision.rawValue, forKey: defaultsStrataVisionKey)
        defaults.set(selectedNemoContext.rawValue, forKey: defaultsNemoContextKey)
        defaults.set(selectedNemoArena.rawValue, forKey: defaultsNemoArenaKey)
        defaults.set(enableNemoSpec, forKey: defaultsNemoSpecKey)
        if let path = customNemoModelPath, !path.isEmpty {
            defaults.set(path, forKey: defaultsNemoModelPathKey)
        } else {
            defaults.removeObject(forKey: defaultsNemoModelPathKey)
        }
        defaults.set(showAvgTokensInMenuBar, forKey: defaultsTokInBarKey)
        defaults.set(port, forKey: defaultsPortKey)
    }

    private func sfIcon(_ name: String, tint: NSColor? = nil) -> NSImage? {
        if #available(macOS 11.0, *) {
            guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
            if let tint = tint, #available(macOS 12.0, *) {
                let cfg = NSImage.SymbolConfiguration(paletteColors: [tint])
                if let tinted = img.withSymbolConfiguration(cfg) {
                    tinted.isTemplate = false
                    return tinted
                }
            }
            img.isTemplate = true
            return img
        }
        return nil
    }

    private func setupMenu() {
        let menu = NSMenu()
        menu.delegate = self

        // 1. Compact Status + Primary Action
        statusMenuItem = NSMenuItem(title: "Status: Checking...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        detailMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        detailMenuItem.isEnabled = false
        menu.addItem(detailMenuItem)

        toggleMenuItem = NSMenuItem(
            title: "Start QwenSpark",
            action: #selector(toggleServer),
            keyEquivalent: "s"
        )
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        updateBannerItem = NSMenuItem(
            title: "Update Strata-Metal\u{2026}",
            action: #selector(installStrataMetal),
            keyEquivalent: ""
        )
        updateBannerItem.target = self
        updateBannerItem.image = sfIcon("arrow.down.circle.fill", tint: .systemOrange)
        updateBannerItem.isHidden = true
        menu.addItem(updateBannerItem)

        menu.addItem(.separator())

        // 2. Strata-Metal Engine Mode & Options
        let engineHeader = NSMenuItem(title: "Strata-Metal Engine", action: nil, keyEquivalent: "")
        engineHeader.isEnabled = false
        menu.addItem(engineHeader)

        for engine in EngineBackend.allCases {
            let item = NSMenuItem(
                title: engine.label,
                action: #selector(selectEngineItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = engine.rawValue
            menu.addItem(item)
            engineItems[engine] = item
        }

        let strataSubmenu = NSMenu()
        let boostHeader = NSMenuItem(title: "Metal 4 Optimizations", action: nil, keyEquivalent: "")
        boostHeader.isEnabled = false
        strataSubmenu.addItem(boostHeader)

        metal4BoostMenuItem = NSMenuItem(
            title: "Metal 4 Boost (Zero-Cut + MMA + MoE/Dense Opts)",
            action: #selector(toggleMetal4Boost),
            keyEquivalent: ""
        )
        metal4BoostMenuItem.target = self
        strataSubmenu.addItem(metal4BoostMenuItem)

        strataSubmenu.addItem(.separator())
        let arenaHeader = NSMenuItem(title: "T=1 Expert Arena (24 GB+ RAM)", action: nil, keyEquivalent: "")
        arenaHeader.isEnabled = false
        strataSubmenu.addItem(arenaHeader)
        for arena in StrataArenaProfile.allCases {
            let item = NSMenuItem(
                title: arena.label,
                action: #selector(selectStrataArenaItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = arena.rawValue
            strataSubmenu.addItem(item)
            strataArenaItems[arena] = item
        }

        strataSubmenu.addItem(.separator())
        let visionHeader = NSMenuItem(title: "Vision (mmproj \u{B7} Elastic)", action: nil, keyEquivalent: "")
        visionHeader.isEnabled = false
        strataSubmenu.addItem(visionHeader)
        for mode in StrataVisionMode.allCases {
            let item = NSMenuItem(
                title: mode.label,
                action: #selector(selectStrataVisionItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            strataSubmenu.addItem(item)
            strataVisionItems[mode] = item
        }
        strataSubmenu.addItem(.separator())
        strataVisionSetupItem = NSMenuItem(
            title: "Install / Download Vision (mmproj)\u{2026}",
            action: #selector(installStrataVision),
            keyEquivalent: ""
        )
        strataVisionSetupItem.target = self
        strataVisionSetupItem.image = sfIcon("eye")
        strataSubmenu.addItem(strataVisionSetupItem)

        strataOptionsItem = NSMenuItem(title: "Strata-Metal Options", action: nil, keyEquivalent: "")
        strataOptionsItem.image = sfIcon("slider.horizontal.3")
        strataOptionsItem.submenu = strataSubmenu
        menu.addItem(strataOptionsItem)

        // Contextual NemoChonk-Nano-95B options submenu
        let nemoSubmenu = NSMenu()
        let nemoCtxHeader = NSMenuItem(title: "Context Window", action: nil, keyEquivalent: "")
        nemoCtxHeader.isEnabled = false
        nemoSubmenu.addItem(nemoCtxHeader)
        for ctx in NemoChonkContext.allCases {
            let item = NSMenuItem(
                title: ctx.label,
                action: #selector(selectNemoContextItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = ctx.rawValue
            nemoSubmenu.addItem(item)
            nemoContextItems[ctx] = item
        }

        nemoSubmenu.addItem(.separator())
        let nemoArenaHeader = NSMenuItem(title: "Expert Arena (SSD Streaming)", action: nil, keyEquivalent: "")
        nemoArenaHeader.isEnabled = false
        nemoSubmenu.addItem(nemoArenaHeader)
        for arena in NemoChonkArena.allCases {
            let item = NSMenuItem(
                title: arena.label,
                action: #selector(selectNemoArenaItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = arena.rawValue
            nemoSubmenu.addItem(item)
            nemoArenaItems[arena] = item
        }

        nemoSubmenu.addItem(.separator())
        nemoSpecMenuItem = NSMenuItem(
            title: "Lossless Speculative Decoding (--spec 6 \u{B7} Copy/Edit)",
            action: #selector(toggleNemoSpec),
            keyEquivalent: ""
        )
        nemoSpecMenuItem.target = self
        nemoSubmenu.addItem(nemoSpecMenuItem)

        nemoSubmenu.addItem(.separator())
        nemoSelectModelItem = NSMenuItem(
            title: "Select NemoChonk GGUF Model\u{2026}",
            action: #selector(selectNemoChonkModel),
            keyEquivalent: ""
        )
        nemoSelectModelItem.target = self
        nemoSelectModelItem.image = sfIcon("folder")
        nemoSubmenu.addItem(nemoSelectModelItem)

        nemoPackExpertsItem = NSMenuItem(
            title: "Pack STRX Experts (.experts)\u{2026}",
            action: #selector(packNemoChonkExperts),
            keyEquivalent: ""
        )
        nemoPackExpertsItem.target = self
        nemoPackExpertsItem.image = sfIcon("shippingbox")
        nemoSubmenu.addItem(nemoPackExpertsItem)

        nemoInstallModelItem = NSMenuItem(
            title: "Download / Setup NemoChonk-Nano-95B\u{2026}",
            action: #selector(installNemoChonkModel),
            keyEquivalent: ""
        )
        nemoInstallModelItem.target = self
        nemoInstallModelItem.image = sfIcon("arrow.down.circle")
        nemoSubmenu.addItem(nemoInstallModelItem)

        nemoOptionsItem = NSMenuItem(title: "NemoChonk Options", action: nil, keyEquivalent: "")
        nemoOptionsItem.image = sfIcon("slider.horizontal.3")
        nemoOptionsItem.submenu = nemoSubmenu
        menu.addItem(nemoOptionsItem)

        menu.addItem(.separator())

        // 3. Telemetry & Memory Chart
        let telemetryHeader = NSMenuItem(title: "Telemetry & Memory", action: nil, keyEquivalent: "")
        telemetryHeader.isEnabled = false
        menu.addItem(telemetryHeader)

        memoryGraphView = MemoryHistoryGraphView(frame: NSRect(x: 0, y: 0, width: 340, height: 112))
        let graphMenuItem = NSMenuItem()
        graphMenuItem.view = memoryGraphView
        menu.addItem(graphMenuItem)

        metricsItem = NSMenuItem(title: "Throughput: \u{2014}", action: nil, keyEquivalent: "")
        metricsItem.isEnabled = false
        menu.addItem(metricsItem)

        contextItem = NSMenuItem(title: "KV context: \u{2014}", action: nil, keyEquivalent: "")
        contextItem.isEnabled = false
        menu.addItem(contextItem)

        modelMemoryItem = NSMenuItem(title: "Model: \u{2014}", action: nil, keyEquivalent: "")
        modelMemoryItem.isEnabled = false
        menu.addItem(modelMemoryItem)

        systemMemoryItem = NSMenuItem(title: "System: \u{2014}", action: nil, keyEquivalent: "")
        systemMemoryItem.isEnabled = false
        menu.addItem(systemMemoryItem)

        menu.addItem(.separator())

        // 4. Clean Submenus: Tools & Setup + Preferences
        let toolsSubmenu = NSMenu()

        let openLogItem = NSMenuItem(
            title: "Open Server Log",
            action: #selector(openLog),
            keyEquivalent: "l"
        )
        openLogItem.target = self
        openLogItem.image = sfIcon("doc.text")
        toolsSubmenu.addItem(openLogItem)

        let openModelsDirItem = NSMenuItem(
            title: "Open Models Folder",
            action: #selector(openModelsFolder),
            keyEquivalent: ""
        )
        openModelsDirItem.target = self
        openModelsDirItem.image = sfIcon("folder")
        toolsSubmenu.addItem(openModelsDirItem)

        toolsSubmenu.addItem(.separator())

        installStrataMenuItem = NSMenuItem(
            title: "Install / Update Strata-Metal\u{2026}",
            action: #selector(installStrataMetal),
            keyEquivalent: ""
        )
        installStrataMenuItem.target = self
        installStrataMenuItem.image = sfIcon("bolt.fill")
        toolsSubmenu.addItem(installStrataMenuItem)

        checkUpdatesMenuItem = NSMenuItem(
            title: "Check for Engine Updates",
            action: #selector(checkForStrataUpdateManual),
            keyEquivalent: ""
        )
        checkUpdatesMenuItem.target = self
        checkUpdatesMenuItem.image = sfIcon("arrow.clockwise")
        toolsSubmenu.addItem(checkUpdatesMenuItem)

        toolsMenuItem = NSMenuItem(title: "Tools & Setup", action: nil, keyEquivalent: "")
        toolsMenuItem.image = sfIcon("wrench.and.screwdriver")
        toolsMenuItem.submenu = toolsSubmenu
        menu.addItem(toolsMenuItem)

        let prefsSubmenu = NSMenu()

        portMenuItem = NSMenuItem(
            title: "Port: \(port)\u{2026}",
            action: #selector(changePort),
            keyEquivalent: ""
        )
        portMenuItem.target = self
        portMenuItem.image = sfIcon("network")
        prefsSubmenu.addItem(portMenuItem)

        avgTokensToggleItem = NSMenuItem(
            title: "Show Avg tok/s in Menu Bar",
            action: #selector(toggleAvgTokensInMenuBar),
            keyEquivalent: ""
        )
        avgTokensToggleItem.target = self
        prefsSubmenu.addItem(avgTokensToggleItem)

        let launchItem = NSMenuItem(
            title: "Start at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchItem.target = self
        prefsSubmenu.addItem(launchItem)
        launchAtLoginItem = launchItem

        let prefsItem = NSMenuItem(title: "Preferences", action: nil, keyEquivalent: "")
        prefsItem.image = sfIcon("gearshape")
        prefsItem.submenu = prefsSubmenu
        menu.addItem(prefsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit QwenSpark",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.image = sfIcon("power")
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateStatusBarImage()
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshInstalledStrataVersion()
        sampleMemory()
        updateUI()
    }

    private func activeRunLabel() -> String {
        if selectedEngine.isNemoChonk {
            let specSuffix = enableNemoSpec ? " \u{B7} Spec" : ""
            return "NemoChonk 95B (\(selectedNemoContext.shortLabel)\(specSuffix))"
        }
        let visionSuffix = selectedStrataVision.isEnabled ? " \u{B7} Vision" : ""
        return "\(selectedEngine.shortLabel) (512K\(visionSuffix))"
    }

    private func updateUI() {
        let runLabel = activeRunLabel()
        switch state {
        case .stopped:
            statusMenuItem.title = lastErrorMessage ?? "\u{25CB} Stopped \u{B7} port \(port)"
            toggleMenuItem.title = "Start \(runLabel)"
            toggleMenuItem.image = sfIcon("play.fill")
            toggleMenuItem.isEnabled = true
        case .starting:
            statusMenuItem.title = "\u{25D0} Loading \(runLabel)\u{2026}"
            toggleMenuItem.title = "Stop Server"
            toggleMenuItem.image = sfIcon("stop.fill")
            toggleMenuItem.isEnabled = true
        case .runningManaged:
            statusMenuItem.title = "\u{25CF} Running \(runLabel) \u{B7} port \(port)"
            toggleMenuItem.title = "Stop Server"
            toggleMenuItem.image = sfIcon("stop.fill")
            toggleMenuItem.isEnabled = true
        case .runningExternal:
            statusMenuItem.title = "\u{25CF} Running (external) \u{B7} port \(port)"
            toggleMenuItem.title = "Stop External Server"
            toggleMenuItem.image = sfIcon("stop.fill")
            toggleMenuItem.isEnabled = true
        }

        let strataDir = resolveStrataDir()
        let isNemo = selectedEngine.isNemoChonk
        strataOptionsItem.isHidden = isNemo
        nemoOptionsItem.isHidden = !isNemo

        if isNemo {
            let versionNote = installedStrataTag.map { " \u{B7} \($0)" } ?? ""
            if let dir = strataDir, resolveNemoChonkBinary(in: dir) != nil {
                if let modelPath = resolveNemoChonkModelPath(in: dir) {
                    let packNote = hasPackedNemoExperts(for: modelPath) ? "STRX" : "GGUF (unpacked)"
                    let specNote = enableNemoSpec ? " \u{B7} Spec 6" : ""
                    detailMenuItem.title = "strata-nemochonk\(versionNote) \u{B7} \(packNote) \u{B7} \(selectedNemoArena.shortLabel)\(specNote) \u{B7} \(selectedNemoContext.shortLabel)"
                    nemoPackExpertsItem.title = hasPackedNemoExperts(for: modelPath)
                        ? "Re-pack STRX Experts (.experts)\u{2026}"
                        : "Pack STRX Experts (.experts)\u{2026}"
                } else {
                    detailMenuItem.title = "NemoChonk GGUF not found (NemoChonk Options \u{2192} Download or Select GGUF\u{2026})"
                    nemoPackExpertsItem.title = "Pack STRX Experts (.experts)\u{2026}"
                }
            } else {
                detailMenuItem.title = "strata-nemochonk missing (Tools & Setup \u{2192} Update Strata-Metal\u{2026})"
            }
        } else if let dir = strataDir,
                  FileManager.default.fileExists(atPath: strataConfigPath(in: dir, mode: selectedEngine.strataMode)) {
            let depthNote = (selectedEngine == .strataT3) ? "Looped T=3" : "Stock T=1"
            let boostNote = enableMetal4Boost ? " \u{B7} Metal 4 Boost" : ""
            let arenaNote = (selectedEngine == .strataT1) ? " \u{B7} \(selectedStrataArena.shortLabel)" : ""
            let versionNote = installedStrataTag.map { " \u{B7} \($0)" } ?? ""
            let visionNote: String
            if selectedStrataVision.isEnabled {
                let missing = strataVisionMissingAssets(in: dir)
                visionNote = missing.isEmpty
                    ? " \u{B7} \(selectedStrataVision.shortLabel)"
                    : " \u{B7} Vision (missing files)"
            } else {
                visionNote = ""
            }
            detailMenuItem.title = "Strata-Metal\(versionNote) \u{B7} \(depthNote)\(boostNote)\(arenaNote)\(visionNote) \u{B7} 512K"
        } else if strataDir != nil {
            detailMenuItem.title = "Missing config-\(selectedEngine.strataMode).json (Tools & Setup \u{2192} Install / Update Strata-Metal\u{2026})"
        } else {
            detailMenuItem.title = "Strata-Metal not installed (Tools & Setup \u{2192} Install Strata-Metal\u{2026})"
        }

        // Update notification UI (top-level banner, Tools & Setup parent badge, and Install / Update item)
        if strataUpdateAvailable, let latest = latestStrataRelease {
            updateBannerItem.isHidden = false
            updateBannerItem.title = "Update Available: Strata-Metal \(latest.tag)\u{2026}"
            updateBannerItem.image = sfIcon("arrow.down.circle.fill", tint: .systemOrange)

            toolsMenuItem.title = "Tools & Setup  \u{2022}  Update"
            toolsMenuItem.image = sfIcon("wrench.and.screwdriver.fill", tint: .systemOrange)

            let fromPart = installedStrataTag.map { "\($0) \u{2192} " } ?? ""
            installStrataMenuItem.title = "Update Strata-Metal (\(fromPart)\(latest.tag))\u{2026}"
            installStrataMenuItem.image = sfIcon("arrow.down.circle.fill", tint: .systemOrange)
        } else {
            updateBannerItem.isHidden = true
            toolsMenuItem.title = "Tools & Setup"
            toolsMenuItem.image = sfIcon("wrench.and.screwdriver")

            if strataDir == nil {
                if let latest = latestStrataRelease {
                    installStrataMenuItem.title = "Install Strata-Metal (\(latest.tag))\u{2026}"
                } else {
                    installStrataMenuItem.title = "Install / Update Strata-Metal\u{2026}"
                }
                installStrataMenuItem.image = sfIcon("bolt.fill")
            } else if let tag = installedStrataTag {
                installStrataMenuItem.title = "Install / Update Strata-Metal (\(tag) \u{B7} Up to date)\u{2026}"
                installStrataMenuItem.image = sfIcon("bolt.fill")
            } else {
                installStrataMenuItem.title = "Install / Update Strata-Metal\u{2026}"
                installStrataMenuItem.image = sfIcon("bolt.fill")
            }
        }
        checkUpdatesMenuItem.title = updateCheckInFlight ? "Checking for Engine Updates\u{2026}" : "Check for Engine Updates"
        checkUpdatesMenuItem.isEnabled = !updateCheckInFlight

        for (engine, item) in engineItems {
            item.state = (selectedEngine == engine) ? .on : .off
        }
        metal4BoostMenuItem.state = enableMetal4Boost ? .on : .off
        let isT1 = (selectedEngine == .strataT1)
        for (arena, item) in strataArenaItems {
            item.state = (selectedStrataArena == arena) ? .on : .off
            item.isEnabled = isT1
        }
        for (mode, item) in strataVisionItems {
            item.state = (selectedStrataVision == mode) ? .on : .off
        }
        for (ctx, item) in nemoContextItems {
            item.state = (selectedNemoContext == ctx) ? .on : .off
        }
        for (arena, item) in nemoArenaItems {
            item.state = (selectedNemoArena == arena) ? .on : .off
        }
        nemoSpecMenuItem.state = enableNemoSpec ? .on : .off
        nemoPackExpertsItem.isEnabled = (strataDir.flatMap { resolveNemoChonkBinary(in: $0) } != nil) &&
                                        (resolveNemoChonkModelPath(in: strataDir) != nil)
        if let dir = strataDir, strataVisionMissingAssets(in: dir).isEmpty {
            strataVisionSetupItem.title = "Vision Ready (Reinstall / Update mmproj\u{2026})"
            strataVisionSetupItem.image = sfIcon("eye.fill")
        } else {
            strataVisionSetupItem.title = "Install / Download Vision (mmproj-F16.gguf)\u{2026}"
            strataVisionSetupItem.image = sfIcon("arrow.down.circle")
        }
        avgTokensToggleItem.state = showAvgTokensInMenuBar ? .on : .off
        portMenuItem.title = "Port: \(port)\u{2026}"
        launchAtLoginItem.state = isLaunchAtLoginEnabled() ? .on : .off

        if state == .stopped {
            externalServerPid = nil
            metrics = ServerMetrics()
            modelMemoryItem.title = "Model: \u{2014}"
            metricsItem.title = "Throughput: \u{2014}"
            contextItem.title = "KV context: \u{2014}"
        }
        updateMemoryGraphView()
        updateStatusBarImage()
    }

    private func updateMemoryGraphView() {
        memoryGraphView?.update(
            samples: memorySamples,
            totalBytes: totalPhysicalMemory,
            isStarting: state == .starting,
            isServerRunning: state != .stopped
        )
    }

    private func pollTimerFired() {
        checkHealth()
        sampleMemory()
        fetchMetrics()
    }

    // MARK: - Memory sampling & graphs

    private func queryPidListeningOnPortSync(port: Int) -> Int32? {
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-tiTCP:\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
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

    private func resolveExternalPidAsync() {
        guard !externalPidLookupInFlight else { return }
        externalPidLookupInFlight = true
        let targetPort = port
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let pid = self?.queryPidListeningOnPortSync(port: targetPort)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.externalPidLookupInFlight = false
                if self.port == targetPort, self.state == .runningExternal {
                    self.externalServerPid = pid
                }
            }
        }
    }

    private func currentServerPid() -> Int32? {
        if let proc = serverProcess, proc.isRunning {
            return proc.processIdentifier
        }
        if state == .runningExternal {
            if let pid = externalServerPid, kill(pid, 0) == 0 {
                return pid
            }
            externalServerPid = nil
            resolveExternalPidAsync()
            return nil
        }
        externalServerPid = nil
        return nil
    }

    private func sampleMemory() {
        guard let sys = systemMemory() else { return }

        let pid = currentServerPid()
        let modelBytes: UInt64? = pid.flatMap { processTreeMemoryBytes(rootPid: $0) }

        memorySamples.append(MemorySample(model: modelBytes ?? 0, system: sys.usedBytes))
        if memorySamples.count > maxMemorySamples {
            memorySamples.removeFirst(memorySamples.count - maxMemorySamples)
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

        updateMemoryGraphView()
        updateStatusBarImage()
    }

    /// Base status title without the memory suffix.
    private func baseStateTitle() -> String {
        let activeName = selectedEngine.shortLabel
        let idleName = selectedEngine.isNemoChonk ? "NemoChonk" : "Qwen4"
        switch state {
        case .stopped: return "\u{25CB} \(idleName)"
        case .starting: return "\u{25D0} \(activeName)"
        case .runningManaged: return "\u{25CF} \(activeName)"
        case .runningExternal: return "\u{25CF} \(idleName)"
        }
    }

    /// Menu bar title, e.g. "\u{25CF} Strata T1 \u{B7} 16.5 GB \u{B7} 135.3 tok/s" (with " \u{2191}" when a Strata-Metal update is available).
    private func refreshButtonTitle() {
        guard let button = statusItem?.button else { return }
        var title = baseStateTitle()
        if state != .stopped {
            if let last = memorySamples.last, last.model > 0 {
                title += " \u{B7} " + formatGB(last.model)
            }
            if showAvgTokensInMenuBar, let avgTok = metrics.predictedTokensPerSecond {
                title += String(format: " \u{B7} %.1f tok/s", avgTok)
            }
        }
        if strataUpdateAvailable, let latest = latestStrataRelease {
            title += " \u{2191}"
            button.toolTip = "Strata-Metal update available: \(latest.tag)"
        } else {
            button.toolTip = "QwenSpark — Strata-Metal Control Center"
        }
        button.title = title
        button.image = nil
    }

    private func updateStatusBarImage() {
        refreshButtonTitle()
    }

    @objc private func toggleAvgTokensInMenuBar() {
        showAvgTokensInMenuBar.toggle()
        savePreferences()
        avgTokensToggleItem.state = showAvgTokensInMenuBar ? .on : .off
        refreshButtonTitle()
    }

    // MARK: - Live metrics (Strata-Metal JSON `/metrics`)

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
                  let data = data else { return }
            let parsed = Self.parseStrataMetrics(data)
            DispatchQueue.main.async {
                if let p = parsed.promptTokensPerSecond, p > 0 {
                    self.metrics.promptTokensPerSecond = p
                } else if self.metrics.promptTokensPerSecond == nil {
                    self.metrics.promptTokensPerSecond = parsed.promptTokensPerSecond
                }
                if let g = parsed.predictedTokensPerSecond, g > 0 {
                    self.metrics.predictedTokensPerSecond = g
                } else if self.metrics.predictedTokensPerSecond == nil {
                    self.metrics.predictedTokensPerSecond = parsed.predictedTokensPerSecond
                }
                if let kv = parsed.kvUsedTokens, kv > 0 {
                    self.metrics.kvUsedTokens = kv
                } else if self.metrics.kvUsedTokens == nil {
                    self.metrics.kvUsedTokens = parsed.kvUsedTokens
                }
                if let maxCtx = parsed.kvMaxTokens, maxCtx > 0 {
                    self.metrics.kvMaxTokens = maxCtx
                }
                self.updateMetricsLabels()
                self.refreshButtonTitle()
            }
        }.resume()
    }

    private static func jsonDouble(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        return nil
    }

    private static func jsonInt(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        return nil
    }

    private static func parseStrataMetrics(_ data: Data) -> ServerMetrics {
        var m = ServerMetrics()
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return m
        }
        if let engine = root["engine"] as? [String: Any],
           let maxCtx = jsonInt(engine["max_context"]) {
            m.kvMaxTokens = maxCtx
        }

        // Default to 0.0 / 0 while idle before the first request.
        m.promptTokensPerSecond = 0.0
        m.predictedTokensPerSecond = 0.0
        m.kvUsedTokens = 0

        if let live = root["live"] as? [String: Any] {
            if let liveTok = jsonDouble(live["tok_s"]), liveTok > 0 {
                m.predictedTokensPerSecond = liveTok
            }
            if let livePrompt = jsonDouble(live["prefill_tok_s_mean"]), livePrompt > 0 {
                m.promptTokensPerSecond = livePrompt
            }
            if let pt = jsonInt(live["prompt_tokens"]), pt > 0 {
                m.kvUsedTokens = pt
            }
        }
        if let totals = root["totals"] as? [String: Any] {
            if (m.predictedTokensPerSecond ?? 0) <= 0,
               let outTok = jsonDouble(totals["output_tokens"]),
               let decMs = jsonDouble(totals["decode_ms"]),
               outTok > 0, decMs > 0 {
                m.predictedTokensPerSecond = outTok / (decMs / 1000.0)
            }
            if (m.promptTokensPerSecond ?? 0) <= 0,
               let inTok = jsonDouble(totals["prompt_tokens"]),
               let prMs = jsonDouble(totals["prompt_ms"]),
               inTok > 0, prMs > 0 {
                m.promptTokensPerSecond = inTok / (prMs / 1000.0)
            }
        }
        if let requests = root["requests"] as? [[String: Any]], let latest = requests.first {
            if (m.predictedTokensPerSecond ?? 0) <= 0,
               let dec = jsonDouble(latest["decode_tok_s"]), dec > 0 {
                m.predictedTokensPerSecond = dec
            }
            if (m.promptTokensPerSecond ?? 0) <= 0,
               let prRead = jsonDouble(latest["prompt_read"]),
               let prMs = jsonDouble(latest["prompt_ms"]),
               prRead > 0, prMs > 0 {
                m.promptTokensPerSecond = prRead / (prMs / 1000.0)
            }
            if (m.kvUsedTokens ?? 0) <= 0,
               let pt = jsonInt(latest["prompt_total"]), pt > 0 {
                m.kvUsedTokens = pt
            }
        }
        if (m.kvUsedTokens ?? 0) <= 0,
           let cache = root["conversation_cache"] as? [String: Any],
           let lastPrompt = jsonInt(cache["last_prompt"]), lastPrompt > 0 {
            m.kvUsedTokens = lastPrompt
        }
        return m
    }

    private func updateMetricsLabels() {
        var throughput = "\u{2014}"
        if let t = metrics.promptTokensPerSecond {
            throughput = String(format: "%.1f tok/s prompt", t)
            if let p = metrics.predictedTokensPerSecond {
                throughput += String(format: " \u{B7} %.1f tok/s gen", p)
            }
        } else if let p = metrics.predictedTokensPerSecond {
            throughput = String(format: "%.1f tok/s gen", p)
        }
        metricsItem.title = "Throughput: \(throughput)"

        var ctx = "\u{2014}"
        if let used = metrics.kvUsedTokens {
            let fallbackTotal = selectedEngine.isNemoChonk ? selectedNemoContext.rawValue : 524288
            let total = metrics.kvMaxTokens ?? fallbackTotal
            let ratio = Double(used) / Double(max(total, 1))
            let warn = ratio >= 0.9 ? " \u{26A0}\u{FE0F}" : ""
            ctx = "\(used) / \(total) tokens" + String(format: " (%.0f%%)%@", ratio * 100, warn)
        }
        contextItem.title = "KV context: \(ctx)"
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

    @objc private func selectEngineItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let engine = EngineBackend(rawValue: raw),
              selectedEngine != engine else { return }
        selectedEngine = engine
        lastErrorMessage = nil
        metrics = ServerMetrics()
        savePreferences()
        restartIfManaged()
    }

    @objc private func toggleMetal4Boost() {
        enableMetal4Boost.toggle()
        savePreferences()
        restartIfManaged()
    }

    @objc private func selectStrataArenaItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let arena = StrataArenaProfile(rawValue: raw),
              selectedStrataArena != arena else { return }
        selectedStrataArena = arena
        lastErrorMessage = nil
        savePreferences()
        restartIfManaged()
    }

    @objc private func selectNemoContextItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let ctx = NemoChonkContext(rawValue: raw),
              selectedNemoContext != ctx else { return }
        selectedNemoContext = ctx
        lastErrorMessage = nil
        savePreferences()
        restartIfManaged()
    }

    @objc private func selectNemoArenaItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let arena = NemoChonkArena(rawValue: raw),
              selectedNemoArena != arena else { return }
        selectedNemoArena = arena
        lastErrorMessage = nil
        savePreferences()
        restartIfManaged()
    }

    @objc private func toggleNemoSpec() {
        enableNemoSpec.toggle()
        lastErrorMessage = nil
        savePreferences()
        restartIfManaged()
    }

    @objc private func selectNemoChonkModel() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Select NemoChonk GGUF Model"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if let ggufType = UTType(filenameExtension: "gguf") {
            panel.allowedContentTypes = [ggufType]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        customNemoModelPath = url.path
        lastErrorMessage = nil
        savePreferences()
        restartIfManaged()
    }

    @objc private func selectStrataVisionItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = StrataVisionMode(rawValue: raw),
              selectedStrataVision != mode else { return }
        selectedStrataVision = mode
        lastErrorMessage = nil
        savePreferences()

        if mode.isEnabled, let strataDir = resolveStrataDir() {
            let missing = strataVisionMissingAssets(in: strataDir)
            if !missing.isEmpty {
                updateUI()
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Strata Vision Assets Required"
                alert.informativeText = "To enable Vision (\(mode.shortLabel)), QwenSpark needs:\n\u{2022} \(missing.joined(separator: "\n\u{2022} "))\n\nDownload mmproj-F16.gguf (~858 MB) and install strata-vision in Terminal now?"
                alert.addButton(withTitle: "Install Vision in Terminal")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn {
                    launchStrataVisionInstallScript(strataDir: strataDir)
                }
                return
            }
        }
        restartIfManaged()
    }

    @objc private func changePort() {
        let alert = NSAlert()
        alert.messageText = "Change Strata-Metal server port"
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

    private func recentLogSnippet(maxLines: Int = 6) -> String? {
        for path in [logPath, activeLogPath()] {
            guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let lines = content
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            var snippet = lines.suffix(maxLines).joined(separator: "\n")
            if snippet.count > 600 {
                snippet = String(snippet.suffix(600))
            }
            return snippet
        }
        return nil
    }

    private func presentStartErrorAlert(
        title: String,
        message: String,
        offerInstall: Bool = false,
        offerOpenLog: Bool = false
    ) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message

        var buttonActions: [NSApplication.ModalResponse: () -> Void] = [:]
        if offerInstall {
            let btn = alert.addButton(withTitle: "Install / Update Strata-Metal\u{2026}")
            buttonActions[NSApplication.ModalResponse(rawValue: btn.tag)] = { [weak self] in
                self?.installStrataMetal()
            }
        }
        if offerOpenLog {
            let btn = alert.addButton(withTitle: "Open Server Log")
            buttonActions[NSApplication.ModalResponse(rawValue: btn.tag)] = { [weak self] in
                self?.openLog()
            }
        }
        alert.addButton(withTitle: "OK")

        let response = alert.runModal()
        buttonActions[response]?()
    }

    private func startServer(isAutoRestart: Bool = false) {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

        if selectedEngine.isNemoChonk {
            guard let strataDir = resolveStrataDir(),
                  let ncBin = resolveNemoChonkBinary(in: strataDir) else {
                lastErrorMessage = "strata-nemochonk missing. Update Strata-Metal (v0.3.00-metal.1+) via Tools & Setup."
                writeLogMessage("[\(Date())] \(lastErrorMessage!)")
                state = .stopped
                updateUI()
                if !isAutoRestart {
                    presentStartErrorAlert(
                        title: "strata-nemochonk Not Found",
                        message: "The standalone NemoChonk-Nano-95B binary (strata-nemochonk) was not found.\n\nRun Tools & Setup \u{2192} Install / Update Strata-Metal\u{2026} to install v0.3.00-metal.1 or newer.",
                        offerInstall: true
                    )
                }
                return
            }
            guard let modelPath = resolveNemoChonkModelPath(in: strataDir) else {
                lastErrorMessage = "NemoChonk GGUF not found. Open NemoChonk Options \u{2192} Download or Select GGUF\u{2026}"
                writeLogMessage("[\(Date())] \(lastErrorMessage!)")
                state = .stopped
                updateUI()
                if !isAutoRestart {
                    NSApp.activate(ignoringOtherApps: true)
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "NemoChonk GGUF Model Not Found"
                    alert.informativeText = "Download NemoChonk-Nano-95B-A7B-Preview (UD-IQ2_XXS, ~25 GB + ~22 GB STRX pack) or select an existing GGUF file."
                    alert.addButton(withTitle: "Download / Setup\u{2026}")
                    alert.addButton(withTitle: "Select GGUF\u{2026}")
                    alert.addButton(withTitle: "Cancel")
                    let resp = alert.runModal()
                    if resp == .alertFirstButtonReturn {
                        installNemoChonkModel()
                    } else if resp == .alertSecondButtonReturn {
                        selectNemoChonkModel()
                    }
                }
                return
            }

            var ncArgs = [
                "--model", modelPath,
                "--context", String(selectedNemoContext.rawValue),
                "--prompt-chunk", "1024",
                "--host", "127.0.0.1",
                "--port", String(port),
                "--nfcheck",
            ]
            if let arenaVal = selectedNemoArena.cliValue {
                ncArgs.append(contentsOf: ["--arena-gb", arenaVal])
            }
            if enableNemoSpec {
                ncArgs.append(contentsOf: ["--spec", "6"])
            }
            let profPath = nemoProfilePath(for: modelPath)
            if isNonEmptyFile(profPath) {
                ncArgs.append(contentsOf: ["--expert-profile", profPath])
            }
            ncArgs.append(contentsOf: ["--dump-profile", profPath])

            FileManager.default.createFile(atPath: nemoLogPath, contents: nil, attributes: nil)
            logFileHandle = FileHandle(forWritingAtPath: nemoLogPath)

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ncBin)
            proc.arguments = ncArgs
            proc.environment = env
            proc.currentDirectoryURL = URL(fileURLWithPath: strataDir, isDirectory: true)
            if let fh = logFileHandle {
                proc.standardOutput = fh
                proc.standardError = fh
            }

            lastLaunchDate = Date()
            autoRestartEnabled = true
            if !isAutoRestart {
                autoRestartAttempts = 0
            }

            proc.terminationHandler = { [weak self] p in
                let status = p.terminationStatus
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.serverProcess = nil
                    if let fh = self.logFileHandle {
                        self.logFileHandle = nil
                        fh.closeFile()
                    }
                    if self.state == .starting || self.state == .runningManaged {
                        self.handleUnexpectedExit(exitStatus: status)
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
                writeLogMessage("[\(Date())] \(lastErrorMessage!)")
                state = .stopped
                updateUI()
                if !isAutoRestart {
                    presentStartErrorAlert(
                        title: "Failed to Start strata-nemochonk",
                        message: error.localizedDescription,
                        offerOpenLog: true
                    )
                }
            }
            return
        }

        let strataMode = selectedEngine.strataMode
        guard let strataDir = resolveStrataDir() else {
            lastErrorMessage = "Strata-Metal not installed. Open Tools & Setup \u{2192} Install / Update Strata-Metal\u{2026}"
            writeLogMessage("[\(Date())] \(lastErrorMessage!)")
            state = .stopped
            updateUI()
            if !isAutoRestart {
                presentStartErrorAlert(
                    title: "Strata-Metal Not Installed",
                    message: "Strata-Metal is not installed yet.\n\nRun Tools & Setup \u{2192} Install / Update Strata-Metal\u{2026} to download the engine and generate configs.",
                    offerInstall: true
                )
            }
            return
        }
        let cfgPath = strataConfigPath(in: strataDir, mode: strataMode)
        guard FileManager.default.fileExists(atPath: cfgPath) else {
            lastErrorMessage = "Missing Strata config \(cfgPath). Run Install / Update Strata-Metal\u{2026}"
            writeLogMessage("[\(Date())] \(lastErrorMessage!)")
            state = .stopped
            updateUI()
            if !isAutoRestart {
                presentStartErrorAlert(
                    title: "Missing Strata-Metal Config",
                    message: "Could not find:\n\(cfgPath)\n\nSetup may have been interrupted before generating config files. Run Install / Update Strata-Metal\u{2026} to generate them.",
                    offerInstall: true,
                    offerOpenLog: true
                )
            }
            return
        }
        let runtimeCfgPath: String
        switch prepareStrataRuntimeConfig(baseConfigPath: cfgPath, strataDir: strataDir, mode: strataMode) {
        case .success(let path):
            runtimeCfgPath = path
        case .failure(let err):
            lastErrorMessage = err.localizedDescription
            writeLogMessage("[\(Date())] \(err.localizedDescription)")
            state = .stopped
            updateUI()
            if !isAutoRestart {
                presentStartErrorAlert(
                    title: "Cannot Start Strata-Metal",
                    message: err.localizedDescription,
                    offerOpenLog: true
                )
            }
            return
        }
        let executablePath = (strataDir as NSString).appendingPathComponent(".venv/bin/python")
        let args = [
            "-m", "serve.server",
            "--engine", "strata",
            "--config", runtimeCfgPath,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--no-api-key",
        ]
        let workingDir: String? = strataDir
        env["PYTHONPATH"] = (strataDir as NSString).appendingPathComponent("terminal")

        // Truncate the server log once per launch; app-level messages append.
        FileManager.default.createFile(atPath: logPath, contents: nil, attributes: nil)
        logFileHandle = FileHandle(forWritingAtPath: logPath)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = args
        proc.environment = env
        if let wd = workingDir {
            proc.currentDirectoryURL = URL(fileURLWithPath: wd, isDirectory: true)
        }

        if let fh = logFileHandle {
            proc.standardOutput = fh
            proc.standardError = fh
        }

        lastLaunchDate = Date()
        autoRestartEnabled = true
        if !isAutoRestart {
            autoRestartAttempts = 0
        }

        proc.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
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
                    self.handleUnexpectedExit(exitStatus: status)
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
            writeLogMessage("[\(Date())] \(lastErrorMessage!)")
            state = .stopped
            updateUI()
            if !isAutoRestart {
                presentStartErrorAlert(
                    title: "Failed to Start Strata-Metal",
                    message: error.localizedDescription,
                    offerOpenLog: true
                )
            }
        }
    }

    /// Auto-restart with backoff after an unexpected crash (max 3 attempts).
    private func handleUnexpectedExit(exitStatus: Int32) {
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
            lastErrorMessage = "Server exited unexpectedly (code \(exitStatus))."
            updateUI()
            var alertBody = "Strata-Metal exited with status \(exitStatus) shortly after launch."
            if let snippet = recentLogSnippet() {
                alertBody += "\n\nLast log output:\n\(snippet)"
            }
            presentStartErrorAlert(
                title: "Strata-Metal Exited Unexpectedly",
                message: alertBody,
                offerOpenLog: true
            )
            return
        }

        autoRestartAttempts += 1
        state = .starting
        updateUI()
        writeLogMessage("[\(Date())] Unexpected exit; auto-restart attempt \(autoRestartAttempts) in \(Int(backoff))s")
        DispatchQueue.main.asyncAfter(deadline: .now() + backoff) { [weak self] in
            guard let self = self else { return }
            guard self.autoRestartEnabled, self.state == .starting else { return }
            self.startServer(isAutoRestart: true)
        }
    }

    private func stopManagedProcessOnly() {
        autoRestartEnabled = false
        if let proc = serverProcess, proc.isRunning {
            signalProcessTree(rootPid: proc.processIdentifier, signal: SIGTERM)
        }
        serverProcess = nil
        if let fh = logFileHandle {
            logFileHandle = nil
            fh.closeFile()
        }
    }

    /// Stops an externally started server: SIGTERM, verify, escalate to SIGKILL.
    private func stopExternalServerOnPort() {
        let targetPort = port
        let cachedPid = externalServerPid
        externalServerPid = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            guard let pid = cachedPid ?? self.queryPidListeningOnPortSync(port: targetPort), pid != 0 else { return }
            signalProcessTree(rootPid: pid, signal: SIGTERM)

            // Verify termination for up to 3 s.
            for _ in 0..<15 {
                Thread.sleep(forTimeInterval: 0.2)
                if self.queryPidListeningOnPortSync(port: targetPort) == nil {
                    return
                }
            }
            // Still listening: escalate.
            if let remainingPid = self.queryPidListeningOnPortSync(port: targetPort) {
                signalProcessTree(rootPid: remainingPid, signal: SIGKILL)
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
        let path = activeLogPath()
        if !FileManager.default.fileExists(atPath: path) {
            writeLogMessage("No log entries yet.")
            NSWorkspace.shared.open(URL(fileURLWithPath: logPath))
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func installStrataMetal() {
        NSApp.activate(ignoringOtherApps: true)
        refreshInstalledStrataVersion()
        let targetDir = resolveStrataDir() ?? (NSHomeDirectory() as NSString).appendingPathComponent(".local/share/qwenspark/strata-metal")
        let repoSlug = strataRepoSlug
        let branch = strataBranch
        let alert = NSAlert()
        if strataUpdateAvailable, let latest = latestStrataRelease {
            alert.messageText = "Update Strata-Metal to \(latest.tag)"
            let installedLine = installedStrataTag.map { "Installed: \($0)  \u{2192}  Latest: \(latest.tag)\n\n" } ?? "Latest release: \(latest.tag)\n\n"
            alert.informativeText = "\(installedLine)Updates \(repoSlug) (\(branch)) into:\n\(targetDir)\n\nDownloads the prebuilt macOS arm64 Metal 4 binary from GitHub Releases (falls back to source build if unavailable) and preserves all existing model weights and configs."
        } else {
            alert.messageText = "Install / Update Strata-Metal"
            let versionLine = latestStrataRelease.map { "Latest release: \($0.tag)\(installedStrataTag.map { " (installed: \($0))" } ?? "")\n\n" } ?? ""
            alert.informativeText = "\(versionLine)Installs or updates \(repoSlug) (\(branch) — Metal 4 fork with Zero-Cut, simdgroup_matrix HC/Dense, FP16 IQ MoE, SwiGLU fusion, flat dispatch, and pipeline cache) into:\n\(targetDir)\n\nDownloads the latest prebuilt macOS arm64 Metal 4 binary from GitHub Releases (falls back to source build if unavailable), downloads PLE-Q4 + DFlash 2 + Looped v4, and preserves any existing models/ or Qwen4 IQ3_XXS GGUF."
        }
        let visionCheckbox = NSButton(
            checkboxWithTitle: "Include Vision mmproj-F16.gguf (~858 MB, elastic sidecar)",
            target: nil,
            action: nil
        )
        visionCheckbox.state = selectedStrataVision.isEnabled ? .on : .off
        visionCheckbox.frame = NSRect(x: 0, y: 0, width: 380, height: 22)
        alert.accessoryView = visionCheckbox
        alert.addButton(withTitle: strataUpdateAvailable ? "Update in Terminal" : "Run Setup in Terminal")
        if latestStrataRelease != nil {
            alert.addButton(withTitle: "Release Notes")
        }
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        if latestStrataRelease != nil && response == .alertSecondButtonReturn {
            if let urlStr = latestStrataRelease?.htmlURL, let url = URL(string: urlStr) {
                NSWorkspace.shared.open(url)
            }
            return
        }
        guard response == .alertFirstButtonReturn else { return }

        let includeVision = (visionCheckbox.state == .on)
        let existingGguf = (qwen4ModelsDir as NSString).appendingPathComponent(Self.legacyIQ3XXSFilename)
        let existingMmproj = findMmprojGguf(in: qwen4ModelsDir) ?? ""
        let escapedTarget = targetDir.replacingOccurrences(of: "'", with: "'\\''")
        let escapedGguf = existingGguf.replacingOccurrences(of: "'", with: "'\\''")
        let escapedMmproj = existingMmproj.replacingOccurrences(of: "'", with: "'\\''")
        let escapedRepo = repoSlug.replacingOccurrences(of: "'", with: "'\\''")
        let escapedBranch = branch.replacingOccurrences(of: "'", with: "'\\''")
        let commandPath = "/tmp/qwenspark-install-strata.command"
        let includeVisionFlag = includeVision ? "1" : "0"
        let scriptContent = """
        #!/usr/bin/env bash
        set -euo pipefail
        export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
        TARGET='\(escapedTarget)'
        REPO_SLUG='\(escapedRepo)'
        REPO_URL="https://github.com/${REPO_SLUG}.git"
        BRANCH='\(escapedBranch)'
        INCLUDE_VISION='\(includeVisionFlag)'

        if [[ ! -d "$TARGET/.git" ]]; then
          mkdir -p "$(dirname "$TARGET")"
          git clone --depth 1 -b "$BRANCH" "$REPO_URL" "$TARGET"
        else
          echo "Updating existing Strata-Metal checkout at $TARGET -> $REPO_URL ($BRANCH)..."
          git -C "$TARGET" remote set-url origin "$REPO_URL"
          git -C "$TARGET" config remote.origin.fetch "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
          git -C "$TARGET" fetch --depth 1 origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
          git -C "$TARGET" checkout -B "$BRANCH" "refs/remotes/origin/$BRANCH"
          git -C "$TARGET" branch --set-upstream-to="origin/$BRANCH" "$BRANCH" >/dev/null 2>&1 || true
        fi
        cd "$TARGET"

        EXTRA_ARGS=()
        if [[ "$INCLUDE_VISION" -eq 0 ]]; then
          EXTRA_ARGS+=(--no-vision)
        elif [[ -n '\(escapedMmproj)' && -f '\(escapedMmproj)' ]]; then
          EXTRA_ARGS+=(--existing-mmproj '\(escapedMmproj)')
        fi
        if [[ -f '\(escapedGguf)' ]]; then
          EXTRA_ARGS+=(--existing-gguf '\(escapedGguf)')
        fi

        PREBUILT_OK=0
        RELEASE_TAG="${STRATA_METAL_RELEASE:-}"
        if [[ -z "$RELEASE_TAG" ]]; then
          LATEST_URL="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/${REPO_SLUG}/releases/latest" 2>/dev/null || true)"
          if [[ "$LATEST_URL" == */releases/tag/* ]]; then
            RELEASE_TAG="${LATEST_URL##*/}"
          fi
        fi

        if [[ -n "$RELEASE_TAG" ]]; then
          PKG_NAME="strata-metal-${RELEASE_TAG}-macos-arm64-metal4"
          RELEASE_BASE="https://github.com/${REPO_SLUG}/releases/download/${RELEASE_TAG}"
          TMP_DL="$(mktemp -d)"
          trap 'rm -rf "$TMP_DL"' EXIT
          echo "Downloading latest prebuilt Metal 4 release (${RELEASE_TAG})..."
          if curl -fsSL "${RELEASE_BASE}/${PKG_NAME}.tar.gz" -o "$TMP_DL/${PKG_NAME}.tar.gz"; then
            if curl -fsSL "${RELEASE_BASE}/${PKG_NAME}.sha256" -o "$TMP_DL/${PKG_NAME}.sha256"; then
              if (cd "$TMP_DL" && shasum -a 256 -c "${PKG_NAME}.sha256"); then
                tar -xzf "$TMP_DL/${PKG_NAME}.tar.gz" -C "$TMP_DL"
                if [[ -x "$TMP_DL/${PKG_NAME}/bin/strata" ]]; then
                  rm -rf "$TARGET/bin"
                  cp -R "$TMP_DL/${PKG_NAME}/bin" "$TARGET/bin"
                  chmod +x "$TARGET/bin/strata"
                  [[ -f "$TARGET/bin/strata-nemochonk" ]] && chmod +x "$TARGET/bin/strata-nemochonk"
                  [[ -f "$TARGET/bin/strata-vision" ]] && chmod +x "$TARGET/bin/strata-vision"
                  xattr -dr com.apple.quarantine "$TARGET/bin" 2>/dev/null || true
                  PREBUILT_OK=1
                  printf '%s\\n' "$RELEASE_TAG" > "$TARGET/bin/.strata-release"
                  echo "Installed prebuilt Metal 4 binary (${RELEASE_TAG}) to $TARGET/bin/strata"
                fi
              fi
            fi
          fi
        fi
        if [[ "$PREBUILT_OK" -eq 0 ]]; then
          echo "Prebuilt release unavailable; falling back to local source build..."
        fi

        if [[ "$PREBUILT_OK" -eq 1 ]]; then
          if [[ "$INCLUDE_VISION" -eq 1 && -x "$TARGET/bin/strata-vision" ]]; then
            BUILD_DIR="$TARGET/bin" VISION_BIN="$TARGET/bin/strata-vision" ./presets/qwen4-gsq-iq3xxs-metal/setup.sh --skip-build --skip-vision-build "${EXTRA_ARGS[@]}"
          elif [[ "$INCLUDE_VISION" -eq 1 ]]; then
            BUILD_DIR="$TARGET/bin" ./presets/qwen4-gsq-iq3xxs-metal/setup.sh --skip-build "${EXTRA_ARGS[@]}"
          else
            BUILD_DIR="$TARGET/bin" ./presets/qwen4-gsq-iq3xxs-metal/setup.sh --skip-build --skip-vision-build "${EXTRA_ARGS[@]}"
          fi
        else
          ./presets/qwen4-gsq-iq3xxs-metal/setup.sh "${EXTRA_ARGS[@]}"
          mkdir -p "$TARGET/bin"
          SRC_TAG="$(git -C "$TARGET" describe --tags --exact-match HEAD 2>/dev/null || echo "${RELEASE_TAG:-}")"
          if [[ -n "$SRC_TAG" ]]; then
            printf '%s\\n' "$SRC_TAG" > "$TARGET/bin/.strata-release"
          fi
        fi
        echo ""
        echo "Strata-Metal (${RELEASE_TAG:-source}) is ready! You can close this window and start Strata T1 from QwenSpark."
        """

        do {
            try scriptContent.write(toFile: commandPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: commandPath)
            NSWorkspace.shared.open(URL(fileURLWithPath: commandPath))
            // Re-check local version a few times while the Terminal update finishes so the badge clears automatically.
            for delay in [15.0, 45.0, 90.0, 150.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.refreshInstalledStrataVersion()
                    self?.updateUI()
                }
            }
        } catch {
            lastErrorMessage = "Failed to launch Strata setup: \(error.localizedDescription)"
            updateUI()
        }
    }

    @objc private func installStrataVision() {
        guard let strataDir = resolveStrataDir() else {
            NSApp.activate(ignoringOtherApps: true)
            let errAlert = NSAlert()
            errAlert.messageText = "Strata-Metal not installed"
            errAlert.informativeText = "Install Strata-Metal first via Tools & Setup \u{2192} Install / Update Strata-Metal\u{2026}, then enable Vision (mmproj)."
            errAlert.runModal()
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Install / Download Strata Vision (mmproj)"
        alert.informativeText = "Installs the strata-vision encoder (prebuilt from GitHub Releases or compiled locally with Metal support) and downloads mmproj-F16.gguf (~858 MB) into:\n\(strataDir)/models/qwen4-gsq-iq3xxs/\n\nVision runs elastically (0 GB idle RAM, auto-unloads after 120s idle)."
        alert.addButton(withTitle: "Run Setup in Terminal")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        launchStrataVisionInstallScript(strataDir: strataDir)
    }

    private func launchStrataVisionInstallScript(strataDir: String) {
        let repoSlug = strataRepoSlug
        let existingMmproj = findMmprojGguf(in: qwen4ModelsDir) ?? ""
        let escapedTarget = strataDir.replacingOccurrences(of: "'", with: "'\\''")
        let escapedRepo = repoSlug.replacingOccurrences(of: "'", with: "'\\''")
        let escapedMmprojURL = strataMmprojURL.replacingOccurrences(of: "'", with: "'\\''")
        let escapedExistingMmproj = existingMmproj.replacingOccurrences(of: "'", with: "'\\''")
        let commandPath = "/tmp/qwenspark-install-strata-vision.command"
        let scriptContent = """
        #!/usr/bin/env bash
        set -euo pipefail
        export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
        TARGET='\(escapedTarget)'
        REPO_SLUG='\(escapedRepo)'
        MMPROJ_URL='\(escapedMmprojURL)'
        EXISTING_MMPROJ='\(escapedExistingMmproj)'
        DATA_DIR="$TARGET/models/qwen4-gsq-iq3xxs"
        MMPROJ_FILE="$DATA_DIR/mmproj-F16.gguf"

        echo "=== QwenSpark: Setting up Strata-Metal Vision (mmproj) ==="
        mkdir -p "$DATA_DIR" "$TARGET/bin"

        # 1. Ensure strata-vision binary exists (prefer prebuilt release, fallback to local Metal build)
        VISION_BIN=""
        if [[ -x "$TARGET/bin/strata-vision" ]]; then
          VISION_BIN="$TARGET/bin/strata-vision"
          echo "Found existing vision binary: $VISION_BIN"
        elif [[ -x "$TARGET/build-vision/bin/strata-vision" ]]; then
          VISION_BIN="$TARGET/build-vision/bin/strata-vision"
          echo "Found existing vision binary: $VISION_BIN"
        fi

        if [[ -z "$VISION_BIN" ]]; then
          RELEASE_TAG="${STRATA_METAL_RELEASE:-}"
          if [[ -z "$RELEASE_TAG" ]]; then
            LATEST_URL="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/${REPO_SLUG}/releases/latest" 2>/dev/null || true)"
            if [[ "$LATEST_URL" == */releases/tag/* ]]; then
              RELEASE_TAG="${LATEST_URL##*/}"
            fi
          fi
          if [[ -n "$RELEASE_TAG" ]]; then
            PKG_NAME="strata-metal-${RELEASE_TAG}-macos-arm64-metal4"
            RELEASE_BASE="https://github.com/${REPO_SLUG}/releases/download/${RELEASE_TAG}"
            TMP_DL="$(mktemp -d)"
            trap 'rm -rf "$TMP_DL"' EXIT
            echo "Checking prebuilt Metal 4 release (${RELEASE_TAG}) for strata-vision..."
            if curl -fsSL "${RELEASE_BASE}/${PKG_NAME}.tar.gz" -o "$TMP_DL/${PKG_NAME}.tar.gz" && \
               curl -fsSL "${RELEASE_BASE}/${PKG_NAME}.sha256" -o "$TMP_DL/${PKG_NAME}.sha256" && \
               (cd "$TMP_DL" && shasum -a 256 -c "${PKG_NAME}.sha256"); then
              tar -xzf "$TMP_DL/${PKG_NAME}.tar.gz" -C "$TMP_DL"
              if [[ -x "$TMP_DL/${PKG_NAME}/bin/strata-vision" ]]; then
                cp -p "$TMP_DL/${PKG_NAME}/bin/strata-vision" "$TARGET/bin/strata-vision"
                chmod +x "$TARGET/bin/strata-vision"
                xattr -dr com.apple.quarantine "$TARGET/bin/strata-vision" 2>/dev/null || true
                VISION_BIN="$TARGET/bin/strata-vision"
                echo "Installed prebuilt strata-vision (${RELEASE_TAG}) to $VISION_BIN"
              fi
            fi
          fi
        fi

        if [[ -z "$VISION_BIN" ]]; then
          echo "Building strata-vision locally with Metal support..."
          CMAKE_BIN="$(command -v cmake || true)"
          if [[ -z "$CMAKE_BIN" && -x "$TARGET/.venv/bin/cmake" ]]; then
            CMAKE_BIN="$TARGET/.venv/bin/cmake"
          fi
          if [[ -z "$CMAKE_BIN" ]]; then
            echo "ERROR: cmake not found. Install via 'brew install cmake' or run Install / Update Strata-Metal first." >&2
            exit 1
          fi
          "$CMAKE_BIN" -S "$TARGET/terminal/tools/vision" -B "$TARGET/build-vision" -DCMAKE_BUILD_TYPE=Release
          "$CMAKE_BIN" --build "$TARGET/build-vision" -j"$(sysctl -n hw.ncpu)"
          VISION_BIN="$TARGET/build-vision/bin/strata-vision"
          chmod +x "$VISION_BIN"
          echo "Built strata-vision at $VISION_BIN"
        fi

        # 2. Ensure mmproj-F16.gguf exists
        if [[ -f "$MMPROJ_FILE" && -s "$MMPROJ_FILE" ]]; then
          echo "Found existing mmproj: $MMPROJ_FILE"
        elif [[ -n "$EXISTING_MMPROJ" && -f "$EXISTING_MMPROJ" && -s "$EXISTING_MMPROJ" ]]; then
          echo "Linking existing local mmproj: $EXISTING_MMPROJ -> $MMPROJ_FILE"
          ln -sf "$EXISTING_MMPROJ" "$MMPROJ_FILE"
        else
          echo "Downloading mmproj-F16.gguf (~858 MB) -> $MMPROJ_FILE"
          curl -fL -C - --retry 5 --retry-delay 3 -o "$MMPROJ_FILE.part" "$MMPROJ_URL"
          SIZE="$(stat -f%z "$MMPROJ_FILE.part" 2>/dev/null || echo 0)"
          MAGIC="$(head -c 4 "$MMPROJ_FILE.part" 2>/dev/null || true)"
          if (( SIZE < 100000000 )) || [[ "$MAGIC" != "GGUF" ]]; then
            echo "ERROR: downloaded mmproj looks invalid (size=$SIZE, magic=$MAGIC). Re-run setup." >&2
            exit 1
          fi
          mv "$MMPROJ_FILE.part" "$MMPROJ_FILE"
        fi

        echo ""
        echo "Strata-Metal Vision is ready!"
        echo "  Encoder: $VISION_BIN"
        echo "  mmproj:  $MMPROJ_FILE"
        echo "You can close this window and start/restart Strata-Metal from QwenSpark."
        """

        do {
            try scriptContent.write(toFile: commandPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: commandPath)
            NSWorkspace.shared.open(URL(fileURLWithPath: commandPath))
        } catch {
            lastErrorMessage = "Failed to launch Vision setup: \(error.localizedDescription)"
            updateUI()
        }
    }

    @objc private func packNemoChonkExperts() {
        guard let strataDir = resolveStrataDir(),
              let ncBin = resolveNemoChonkBinary(in: strataDir) else {
            presentStartErrorAlert(
                title: "strata-nemochonk Not Found",
                message: "Install or update Strata-Metal first via Tools & Setup \u{2192} Install / Update Strata-Metal\u{2026}",
                offerInstall: true
            )
            return
        }
        guard let modelPath = resolveNemoChonkModelPath(in: strataDir) else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "NemoChonk GGUF Not Found"
            alert.informativeText = "Select or download the NemoChonk GGUF model before packing STRX experts."
            alert.runModal()
            return
        }
        let outPath = modelPath + ".experts"
        let escapedBin = ncBin.replacingOccurrences(of: "'", with: "'\\''")
        let escapedModel = modelPath.replacingOccurrences(of: "'", with: "'\\''")
        let escapedOut = outPath.replacingOccurrences(of: "'", with: "'\\''")
        let commandPath = "/tmp/qwenspark-pack-nemochonk.command"
        let scriptContent = """
        #!/usr/bin/env bash
        set -euo pipefail
        echo "=== QwenSpark: Packing NemoChonk STRX Experts ==="
        echo "Model:  '\(escapedModel)'"
        echo "Output: '\(escapedOut)'"
        '\(escapedBin)' --model '\(escapedModel)' --pack-experts '\(escapedOut)'
        echo ""
        echo "STRX pack complete! You can close this window and start NemoChonk 95B from QwenSpark."
        """
        do {
            try scriptContent.write(toFile: commandPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: commandPath)
            NSWorkspace.shared.open(URL(fileURLWithPath: commandPath))
        } catch {
            lastErrorMessage = "Failed to launch STRX packer: \(error.localizedDescription)"
            updateUI()
        }
    }

    @objc private func installNemoChonkModel() {
        guard let strataDir = resolveStrataDir(),
              let ncBin = resolveNemoChonkBinary(in: strataDir) else {
            presentStartErrorAlert(
                title: "strata-nemochonk Not Found",
                message: "Install or update Strata-Metal (v0.3.00-metal.1+) first via Tools & Setup \u{2192} Install / Update Strata-Metal\u{2026}",
                offerInstall: true
            )
            return
        }
        let destDir = (strataDir as NSString).appendingPathComponent("models/nemochonk-nano-95b-ud-iq2xxs")
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Download / Setup NemoChonk-Nano-95B"
        alert.informativeText = "Downloads NemoChonk-Nano-95B-A7B-Preview (UD-IQ2_XXS, ~25 GB) from Hugging Face into:\n\(destDir)\n\nand packs the contiguous STRX v1 expert file (~22 GB) for fast SSD streaming at 128K context.\n\nEnsure ~50 GB of free SSD space."
        alert.addButton(withTitle: "Run Setup in Terminal")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let modelFile = (destDir as NSString).appendingPathComponent(Self.nemoModelFilename)
        let escapedBin = ncBin.replacingOccurrences(of: "'", with: "'\\''")
        let escapedDir = destDir.replacingOccurrences(of: "'", with: "'\\''")
        let escapedModel = modelFile.replacingOccurrences(of: "'", with: "'\\''")
        let escapedURL = Self.nemoModelURL.replacingOccurrences(of: "'", with: "'\\''")
        let commandPath = "/tmp/qwenspark-install-nemochonk.command"
        let scriptContent = """
        #!/usr/bin/env bash
        set -euo pipefail
        BIN='\(escapedBin)'
        DEST_DIR='\(escapedDir)'
        MODEL_FILE='\(escapedModel)'
        MODEL_URL='\(escapedURL)'
        mkdir -p "$DEST_DIR"

        echo "=== QwenSpark: Setting up NemoChonk-Nano-95B-A7B (UD-IQ2_XXS) ==="
        if [[ -f "$MODEL_FILE" && -s "$MODEL_FILE" ]]; then
          echo "Found existing GGUF: $MODEL_FILE"
        else
          echo "Downloading GGUF (~25 GB) -> $MODEL_FILE"
          curl -fL -C - --retry 5 --retry-delay 3 -o "$MODEL_FILE.part" "$MODEL_URL"
          SIZE="$(stat -f%z "$MODEL_FILE.part" 2>/dev/null || echo 0)"
          MAGIC="$(head -c 4 "$MODEL_FILE.part" 2>/dev/null || true)"
          if (( SIZE < 1000000000 )) || [[ "$MAGIC" != "GGUF" ]]; then
            echo "ERROR: downloaded GGUF looks invalid (size=$SIZE, magic=$MAGIC)." >&2
            exit 1
          fi
          mv "$MODEL_FILE.part" "$MODEL_FILE"
        fi

        if [[ -f "${MODEL_FILE}.experts" && -s "${MODEL_FILE}.experts" ]]; then
          echo "Found existing STRX expert pack: ${MODEL_FILE}.experts"
        else
          echo "Packing contiguous STRX v1 experts (~22 GB)..."
          "$BIN" --model "$MODEL_FILE" --pack-experts "${MODEL_FILE}.experts"
        fi

        echo ""
        echo "NemoChonk-Nano-95B is ready! You can close this window and start NemoChonk 95B from QwenSpark."
        """
        do {
            try scriptContent.write(toFile: commandPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: commandPath)
            NSWorkspace.shared.open(URL(fileURLWithPath: commandPath))
        } catch {
            lastErrorMessage = "Failed to launch NemoChonk setup: \(error.localizedDescription)"
            updateUI()
        }
    }

    @objc private func openModelsFolder() {
        let dirPath: String
        let strataDir = resolveStrataDir()
        if selectedEngine.isNemoChonk {
            if let modelPath = resolveNemoChonkModelPath(in: strataDir) {
                dirPath = (modelPath as NSString).deletingLastPathComponent
            } else if let sDir = strataDir {
                dirPath = (sDir as NSString).appendingPathComponent("models")
            } else {
                dirPath = (NSHomeDirectory() as NSString).appendingPathComponent(".local/share/local-llm/models")
            }
        } else if let sDir = strataDir {
            dirPath = (sDir as NSString).appendingPathComponent("models/qwen4-gsq-iq3xxs")
        } else {
            dirPath = qwen4ModelsDir
        }
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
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
let delegate = QwenSparkAppDelegate()
app.delegate = delegate
app.run()