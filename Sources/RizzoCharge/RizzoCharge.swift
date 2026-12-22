import AppKit
import Combine
import SwiftUI

@main enum RizzoChargeLauncher {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--snapshot" {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                print(String(decoding: try encoder.encode(BatteryReader.sample()), as: UTF8.self))
            } catch {
                fputs("RizzoCharge could not encode the battery snapshot.\n", stderr)
                exit(EXIT_FAILURE)
            }
            return
        }
        let app = NSApplication.shared
        let delegate = RizzoChargeDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor private final class RizzoChargeDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let monitor = BatteryMonitor()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var update: AnyCancellable?
    private var lavaTimer: Timer?
    private var dashboard: NSWindow?
    private let dashboardActivity = SurfaceActivity()
    private let menuActivity = SurfaceActivity()
    private let frames = StatusFrameCache()
    private var displayedIcon: StatusIconKey?
    private var lastFrame: Int?
    private var isLocked = false
    private let previewAppearance: NSAppearance? = {
        switch ProcessInfo.processInfo.environment["RIZZOCHARGE_PREVIEW_APPEARANCE"] {
        case "light": return NSAppearance(named: .aqua)
        case "dark": return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let previewAppearance { NSApp.appearance = previewAppearance }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "RizzoCharge.Power"
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.delegate = self
        if let previewAppearance { popover.appearance = previewAppearance }
        update = monitor.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.updateItem() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        let sessionNotifications = NSWorkspace.shared.notificationCenter
        sessionNotifications.addObserver(self, selector: #selector(sessionResigned),
                                         name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        sessionNotifications.addObserver(self, selector: #selector(sessionResumed),
                                         name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        sessionNotifications.addObserver(self, selector: #selector(sessionResigned),
                                         name: NSWorkspace.screensDidSleepNotification, object: nil)
        sessionNotifications.addObserver(self, selector: #selector(sessionResumed),
                                         name: NSWorkspace.screensDidWakeNotification, object: nil)
        updateItem()
        if CommandLine.arguments.contains("--show-popover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.togglePopover() }
        } else if CommandLine.arguments.contains("--show-dashboard") {
            showDashboard()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return false
    }

    func popoverDidShow(_ notification: Notification) {
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        menuActivity.visible = false
        popover.contentViewController = nil
        updatePresentation()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard (notification.object as? NSWindow) === dashboard else { return }
        dashboardActivity.visible = dashboard?.occlusionState.contains(.visible) == true
        updatePresentation()
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === dashboard else { return }
        dashboardActivity.visible = false
        dashboard = nil
        updatePresentation()
    }

    private func updatePresentation() {
        monitor.setPresentationVisible(!isLocked && (dashboardActivity.visible || menuActivity.visible))
    }

    @objc private func sessionResigned() {
        isLocked = true
        menuActivity.visible = false
        dashboardActivity.visible = false
        updatePresentation()
        updateItem()
    }

    @objc private func sessionResumed() {
        isLocked = false
        menuActivity.visible = popover.isShown
        dashboardActivity.visible = dashboard?.occlusionState.contains(.visible) == true
        monitor.refresh()
        updatePresentation()
        updateItem()
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = statusItem?.button else { return }
        menuActivity.visible = true
        updatePresentation()
        monitor.refresh()
        popover.contentViewController = NSHostingController(rootView: MenuContent(
            monitor: monitor,
            onDashboard: { [weak self] in self?.showDashboard() },
            onDismiss: { [weak self] in self?.popover.close() }
        ).environmentObject(menuActivity))
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    @objc private func accessibilityOptionsChanged() {
        updateItem()
    }

    private var freshSample: BatterySample? {
        monitor.reading?.fresh(at: .now, suspended: monitor.suspended, maxAge: PerformancePolicy.statusMaxAge)
    }

    private func shouldAnimate(_ sample: BatterySample?) -> Bool {
        !isLocked && sample?.state == .charging && (sample?.percent ?? 0) > 0
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func updateItem() {
        let sample = freshSample
        let animate = shouldAnimate(sample)
        let key = StatusIconKey(sample)
        let button = statusItem?.button
        if displayedIcon != key {
            displayedIcon = key
            lastFrame = nil
            button?.setAccessibilityLabel("RizzoCharge, \(sample?.percent.map { "\($0) percent" } ?? "charge unavailable"), \(sample?.state.label ?? "readings unavailable")")
            button?.toolTip = "RizzoCharge"
        }
        if animate {
            drawAnimationFrame(sample)
            startLavaTimer()
        } else {
            lavaTimer?.invalidate()
            lavaTimer = nil
            if lastFrame != -1 {
                button?.image = frames.image(sample, frame: nil)
                lastFrame = -1
            }
        }
    }

    private func drawAnimationFrame(_ sample: BatterySample?) {
        let seconds = ProcessInfo.processInfo.systemUptime
        let frame = Int(seconds * Double(PerformancePolicy.lavaFPS)) % PerformancePolicy.lavaFrameCount
        guard lastFrame != frame else { return }
        statusItem?.button?.image = frames.image(sample, frame: frame)
        lastFrame = frame
    }

    private func startLavaTimer() {
        guard lavaTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / Double(PerformancePolicy.lavaFPS), repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let sample = self.freshSample
                guard self.shouldAnimate(sample) else { self.updateItem(); return }
                if self.displayedIcon != StatusIconKey(sample) { self.updateItem(); return }
                self.drawAnimationFrame(sample)
            }
        }
        timer.tolerance = 0.025
        RunLoop.main.add(timer, forMode: .common)
        lavaTimer = timer
    }

    private func showDashboard() {
        popover.close()
        if dashboard == nil {
            let controller = NSHostingController(rootView: Dashboard(monitor: monitor).environmentObject(dashboardActivity))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 758),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.contentViewController = controller
            window.setContentSize(NSSize(width: 720, height: 758))
            window.contentMinSize = NSSize(width: 492, height: 420)
            window.title = "RizzoCharge"
            window.delegate = self
            if let previewAppearance { window.appearance = previewAppearance }
            window.isReleasedWhenClosed = false
            window.center()
            dashboard = window
        }
        NSApp.activate(ignoringOtherApps: true)
        dashboard?.makeKeyAndOrderFront(nil)
        dashboardActivity.visible = dashboard?.occlusionState.contains(.visible) == true
        updatePresentation()
        monitor.refresh()
    }
}

struct StatusIconKey: Equatable {
    let percent: Int?
    let state: PowerState?
    init(_ sample: BatterySample?) {
        percent = sample?.percent
        state = sample?.state
    }
}

@MainActor final class StatusFrameCache {
    private var key: StatusIconKey?
    private var images: [Int: NSImage] = [:]

    func image(_ sample: BatterySample?, frame: Int?) -> NSImage {
        let requested = StatusIconKey(sample)
        if key != requested {
            key = requested
            images.removeAll(keepingCapacity: true)
        }
        let index = sample?.state == .charging
            ? frame.map { ($0 % PerformancePolicy.lavaFrameCount + PerformancePolicy.lavaFrameCount) % PerformancePolicy.lavaFrameCount } ?? -1
            : -1
        if let hit = images[index] { return hit }
        let vector = statusItemImage(sample, lavaPhase: index < 0 ? nil : Double(index) / Double(PerformancePolicy.lavaFrameCount))
        let image = NSImage(size: vector.size)
        // Build representations once per battery state and phase. Reassigning a
        // cached bitmap does not rerun the wave/path/text drawing closures.
        for scale in [1, 2] {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(vector.size.width) * scale,
                                                pixelsHigh: Int(vector.size.height) * scale, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let rect = CGRect(origin: .zero, size: vector.size)
            context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.cgContext.clear(rect)
            vector.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            bitmap.size = vector.size
            image.addRepresentation(bitmap)
        }
        let result = image.representations.isEmpty ? vector : image
        images[index] = result
        return result
    }
}

func batteryFillRect(in interior: CGRect, percent: Int?) -> CGRect {
    var fill = interior
    fill.size.width *= CGFloat(min(100, max(0, percent ?? 0))) / 100
    return fill
}

func batteryFillColor(charging: Bool, percent: Int?) -> NSColor {
    switch (charging, percent ?? 0) {
    case (_, 0...10): return NSColor(srgbRed: 0.69, green: 0.16, blue: 0.21, alpha: 1)
    case (_, 11...20): return NSColor(srgbRed: 0.82, green: 0.15, blue: 0.20, alpha: 1)
    case (true, _): return NSColor(srgbRed: 0.04, green: 0.49, blue: 0.29, alpha: 1)
    default: return NSColor(srgbRed: 0.08, green: 0.39, blue: 0.62, alpha: 1)
    }
}

func statusItemImage(_ sample: BatterySample?, lavaPhase: Double? = nil) -> NSImage {
    let charging = sample?.state == .charging
    let percent = sample?.percent
    let text = (percent.map { "\($0)%" } ?? "?") as NSString
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
        .foregroundColor: NSColor.white
    ]
    let fillColor = batteryFillColor(charging: charging, percent: percent)

    let body = CGRect(x: 1, y: 3, width: 48, height: 16)
    let interior = body.insetBy(dx: 1.5, dy: 1.5)
    return NSImage(size: NSSize(width: 53, height: 22), flipped: false) { _ in
        let border = NSColor(srgbRed: 0.60, green: 0.64, blue: 0.67, alpha: 1)
        border.setFill()
        NSBezierPath(roundedRect: body, xRadius: 4, yRadius: 4).fill()
        NSBezierPath(roundedRect: CGRect(x: 49.5, y: 8, width: 2.5, height: 6),
                     xRadius: 1.25, yRadius: 1.25).fill()
        let track = NSBezierPath(roundedRect: interior, xRadius: 2.5, yRadius: 2.5)
        NSColor(srgbRed: 0.15, green: 0.18, blue: 0.21, alpha: 1).setFill()
        track.fill()
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        fillColor.setFill()
        let fill = batteryFillRect(in: interior, percent: percent)
        NSBezierPath.fill(fill)
        if charging, let lavaPhase, !fill.isEmpty {
            NSBezierPath(rect: fill).addClip()
            drawLava(in: fill, color: fillColor, phase: lavaPhase)
        }
        NSGraphicsContext.restoreGraphicsState()

        let textSize = text.size(withAttributes: attributes)
        let startX = body.midX - (textSize.width + (charging ? 10 : 0)) / 2
        if charging {
            let bolt = NSBezierPath()
            bolt.move(to: CGPoint(x: startX + 5, y: 16))
            bolt.line(to: CGPoint(x: startX, y: 10))
            bolt.line(to: CGPoint(x: startX + 3, y: 10))
            bolt.line(to: CGPoint(x: startX + 2, y: 6))
            bolt.line(to: CGPoint(x: startX + 7, y: 12))
            bolt.line(to: CGPoint(x: startX + 4, y: 12))
            bolt.close()
            NSColor.white.setFill()
            bolt.fill()
        }
        text.draw(at: CGPoint(x: startX + (charging ? 10 : 0), y: body.midY - textSize.height / 2),
                  withAttributes: attributes)
        return true
    }
}

private func drawLava(in fill: CGRect, color: NSColor, phase: Double) {
    let cycle = phase.truncatingRemainder(dividingBy: 1)
    let angle = cycle * 2 * .pi
    let glow = color.blended(withFraction: 0.34, of: .white) ?? color

    // Draw two currents moving in opposite directions under the rising droplets.
    for layer in 0..<2 {
        let wave = NSBezierPath()
        wave.move(to: CGPoint(x: fill.minX, y: fill.minY))
        let segments = max(2, Int(ceil(fill.width)))
        for segment in 0...segments {
            let x = fill.width * CGFloat(segment) / CGFloat(segments)
            let ripple = layer == 0
                ? sin(x * 0.27 - angle) + 0.28 * sin(x * 0.54 + angle)
                : sin(x * 0.34 + angle)
            let height = layer == 0 ? 6.0 : 3.4
            wave.line(to: CGPoint(x: fill.minX + x, y: fill.minY + height + 2.1 * ripple))
        }
        wave.line(to: CGPoint(x: fill.maxX, y: fill.minY))
        wave.close()
        glow.withAlphaComponent(layer == 0 ? 0.48 : 0.28).setFill()
        wave.fill()
    }

    let dropletColor = color.blended(withFraction: 0.64, of: .white) ?? glow
    for drop in 0..<3 {
        let rise = (cycle + 0.12 + Double(drop) / 3).truncatingRemainder(dividingBy: 1)
        let swell = sin(rise * .pi)
        let fraction = 0.22 + Double(drop) * 0.28
        let x = fill.minX + fill.width * fraction + sin(rise * 2 * .pi) * min(2.6, fill.width * 0.14)
        let y = fill.minY + 1.3 + rise * 10.2
        let width = 2.6 + 2.5 * swell
        let height = width * (1.0 + rise * 0.29)
        dropletColor.withAlphaComponent(0.94 * swell).setFill()
        NSBezierPath(ovalIn: CGRect(x: x - width / 2, y: y - height / 2,
                                   width: width, height: height)).fill()
    }
}
