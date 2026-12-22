@preconcurrency import AgentBarCore
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

@MainActor
final class AppViewModel: ObservableObject {
    @Published var state: BarState?
    @Published var previewImage: NSImage?
    @Published var isSleeping: Bool = false

    @Published var brightness: Double
    @Published var theme: String
    @Published var fps: Double
    @Published var idleSleepMinutes: Double
    @Published var calibration: ColorCalibration
    @Published var enableAntigravity: Bool
    @Published var enableCodex: Bool
    @Published var enableClaude: Bool
    @Published var demoMode: Bool = false
    @Published var launchAtLogin: Bool = false

    private let controller: MasterController
    private var config: AppConfig
    private var brightnessWorkItem: DispatchWorkItem?
    static let launchAgentLabel = Bundle.main.bundleIdentifier ?? "org.agentbar.agent-bar"
    private static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    init() {
        let cfg = AppConfig.load()
        self.config = cfg
        self.brightness = Double(cfg.display.brightness)
        self.theme = cfg.ui.theme
        self.fps = cfg.display.fps
        self.idleSleepMinutes = cfg.display.idleSleepMinutes
        self.calibration = cfg.display.calibration
        self.enableAntigravity = cfg.providers.antigravity
        self.enableCodex = cfg.providers.codex
        self.enableClaude = cfg.providers.claudeCode
        self.launchAtLogin = FileManager.default.fileExists(atPath: Self.launchAgentURL.path)

        let driver = JungleLeopardDriver(
            port: cfg.display.port,
            width: cfg.display.width,
            height: cfg.display.height,
            rotation: cfg.display.rotation,
            jpegQuality: cfg.display.jpegQuality,
            maxJPEGKB: cfg.display.maxJpegKB,
            brightness: cfg.display.brightness,
            calibration: cfg.display.calibration
        )
        let renderer = BarRenderer(width: cfg.display.width, height: cfg.display.height, maxCards: cfg.ui.maxCards)
        let providers = Self.makeProviders(cfg: cfg, demo: false)
        self.controller = MasterController(config: cfg, driver: driver, renderer: renderer, providers: providers,
                                           reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)

        self.controller.onFrameUpdate = { [weak self] newState, cgImage, sleeping in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.state = newState
                self.previewImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                self.isSleeping = sleeping
            }
        }
        self.controller.startInBackground()

        DistributedNotificationCenter.default().addObserver(
            forName: DashboardWindowController.openNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                DashboardWindowController.shared.show(vm: self)
            }
        }

        if CommandLine.arguments.contains("--open-panel") {
            Task { @MainActor [weak self] in
                guard let self else { return }
                DashboardWindowController.shared.show(vm: self)
            }
        }
    }

    private static func makeProviders(cfg: AppConfig, demo: Bool) -> [AgentProvider] {
        if demo { return [DemoProvider()] }
        var list: [AgentProvider] = []
        if cfg.providers.antigravity { list.append(AntigravityProvider()) }
        if cfg.providers.codex { list.append(CodexProvider()) }
        if cfg.providers.claudeCode { list.append(ClaudeCodeProvider()) }
        return list
    }

    func applyBrightness(_ value: Double) {
        let level = max(0, min(100, Int(value.rounded())))
        guard Int(brightness.rounded()) != level || brightnessWorkItem == nil else { return }
        brightness = Double(level)
        config.display.brightness = level
        config.save()

        brightnessWorkItem?.cancel()
        let ctrl = controller
        let item = DispatchWorkItem {
            ctrl.setBrightness(level)
        }
        brightnessWorkItem = item
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.09, execute: item)
    }

    func applyTheme(_ name: String) {
        theme = name
        config.ui.theme = name
        config.save()
        controller.setTheme(name)
    }

    func applyIdleSleep(_ minutes: Double) {
        idleSleepMinutes = minutes
        config.display.idleSleepMinutes = minutes
        config.save()
        controller.setIdleSleepMinutes(minutes)
    }

    func applyFPS(_ value: Double) {
        fps = value
        config.display.fps = value
        config.save()
        controller.setFPS(value)
    }

    func applyCalibration(_ cal: ColorCalibration) {
        calibration = cal
        config.display.calibration = cal
        config.save()
        controller.setColorCalibration(cal)
    }

    func startReplyTest(_ scenario: ReplyEffectTest.Scenario, row: Int) {
        controller.startReplyTest(scenario, row: row)
    }

    func stopReplyTest() {
        controller.stopReplyTest()
    }

    func toggleSleep() {
        DispatchQueue.global(qos: .userInitiated).async { [controller, isSleeping] in
            if isSleeping {
                controller.wakeNow()
            } else {
                controller.sleepNow()
            }
        }
    }

    func rebuildProviders() {
        config.providers.antigravity = enableAntigravity
        config.providers.codex = enableCodex
        config.providers.claudeCode = enableClaude
        config.save()
        let next = Self.makeProviders(cfg: config, demo: demoMode)
        DispatchQueue.global(qos: .userInitiated).async { [controller] in
            controller.replaceProviders(next)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = enabled
        let plistURL = Self.launchAgentURL
        if !enabled {
            runLaunchctl(["unload", plistURL.path])
            try? FileManager.default.removeItem(at: plistURL)
            return
        }

        let execPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>\(Self.launchAgentLabel)</string>
          <key>ProgramArguments</key>
          <array>
            <string>\(execPath)</string>
          </array>
          <key>ProcessType</key>
          <string>Interactive</string>
          <key>RunAtLoad</key>
          <true/>
          <key>KeepAlive</key>
          <false/>
        </dict>
        </plist>
        """
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? plist.write(to: plistURL, atomically: true, encoding: .utf8)
        runLaunchctl(["unload", plistURL.path])
        runLaunchctl(["load", "-w", plistURL.path])
    }

    private func runLaunchctl(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    func shutdown() {
        controller.stop()
    }

    var menuBarSymbol: String {
        if isSleeping { return "moon.zzz.fill" }
        if (state?.counts.waitingInput ?? 0) > 0 { return "exclamationmark.bubble.fill" }
        if (state?.counts.active ?? 0) > 0 { return "rectangle.split.3x1.fill" }
        return "rectangle.split.3x1"
    }

    var menuBarTitle: String {
        let active = state?.counts.active ?? 0
        if active > 0 && !isSleeping {
            return "\(active)"
        }
        return ""
    }
}
