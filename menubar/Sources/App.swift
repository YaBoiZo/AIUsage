import AppKit
import Combine
import SwiftUI

@main
struct AIUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The app is a status item only; this scene exists because App
        // requires one and Settings adds no window or Dock presence.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private let store = UsageStore()
    private let popover = NSPopover()
    private var observer: NSKeyValueObservation?
    private var cancellable: Any?
    private var animator: IconAnimator?
    private let sweep = RingShine()
    private var dashboard: NSWindow?
    private let history = HistoryStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `AIUsage --render-panel out.png` draws the panel and the menu bar
        // icon to PNGs and quits: a screenshot without clicking anything.
        if let flag = CommandLine.arguments.firstIndex(of: "--render-panel"),
           CommandLine.arguments.count > flag + 1 {
            let path = CommandLine.arguments[flag + 1]
            store.panelVisible = true
            for (suffix, name) in [("", NSAppearance.Name.darkAqua), (".light", .aqua)] {
                renderPanel(to: path.replacingOccurrences(of: ".png", with: "\(suffix).png"),
                            appearance: NSAppearance(named: name)!)
            }
            // The icon at 4x: at rest, open (coloured), and mid reset-refill.
            let dark = NSAppearance(named: .darkAqua)!
            let rest = StatusIcon.Frame(bars: StatusIcon.bars(for: store.snapshot), attention: nil)
            var open = rest
            open.colored = true
            var refill = rest
            if !refill.bars.isEmpty { refill.bars[0].flash = 0.8 }
            for (name, frame) in [("rest", rest), ("open", open), ("refill", refill)] {
                let image = StatusIcon.image(for: frame, appearance: dark)
                let scale: CGFloat = 4
                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(image.size.width * scale),
                    pixelsHigh: Int(image.size.height * scale), bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
                rep.size = image.size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSColor(white: 0.12, alpha: 1).setFill()
                NSRect(origin: .zero, size: image.size).fill()
                image.draw(in: NSRect(origin: .zero, size: image.size))
                NSGraphicsContext.restoreGraphicsState()
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: ".icon-\(name).png")))
            }
            NSApp.terminate(nil)
            return
        }

        // `AIUsage --render-dashboard out.png` draws the dashboard window.
        if let flag = CommandLine.arguments.firstIndex(of: "--render-dashboard"),
           CommandLine.arguments.count > flag + 1 {
            let path = CommandLine.arguments[flag + 1]
            history.loadNow()
            for (suffix, name) in [("", NSAppearance.Name.darkAqua), (".light", .aqua)] {
                renderDashboard(to: path.replacingOccurrences(of: ".png", with: "\(suffix).png"),
                                appearance: NSAppearance(named: name)!)
            }
            NSApp.terminate(nil)
            return
        }

        if CommandLine.arguments.contains("--test-alert") {
            Alerts.shared.prepare()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                Alerts.shared.postTest()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
            }
            return
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.target = self

        Alerts.shared.prepare()

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let hosting = NSHostingController(rootView: PanelView(store: store))
        // Size the popover to the content, so expanding a card or a provider
        // signing out never clips or leaves dead space.
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting

        // Redraw when the data changes, and when the menu bar switches between
        // light and dark so the bar track keeps its contrast.
        cancellable = store.$snapshot.sink { [weak self] snapshot in
            Task { @MainActor in self?.render(snapshot) }
        }
        observer = statusItem.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.render(self?.store.snapshot ?? .empty) }
        }

        render(store.snapshot)
        store.onOpenDashboard = { [weak self] in self?.showDashboard() }

        // Deep links from the Notification Center widget: aiusage://signin/<id>
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURLEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
    }

    /// Draws the panel inside a real window over the popover material, so
    /// native controls and vibrancy render as they do on screen.
    private func renderPanel(to path: String, appearance: NSAppearance) {
        let hosting = NSHostingView(rootView: PanelView(store: store, previewExpanded: true))
        let size = hosting.fittingSize
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effect.material = .popover
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        hosting.frame = effect.bounds
        effect.addSubview(hosting)
        let window = NSWindow(contentRect: effect.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = appearance
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = effect
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        effect.layoutSubtreeIfNeeded()
        // Let springs settle before capturing.
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        guard let rep = effect.bitmapImageRepForCachingDisplay(in: effect.bounds) else { return }
        effect.cacheDisplay(in: effect.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }

    private func renderDashboard(to path: String, appearance: NSAppearance) {
        let hosting = NSHostingView(rootView: DashboardView(store: store, history: history))
        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 980, height: 900))
        effect.material = .windowBackground
        effect.blendingMode = .withinWindow
        effect.state = .active
        hosting.frame = effect.bounds
        effect.addSubview(hosting)
        let window = NSWindow(contentRect: effect.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = effect
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        effect.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        guard let rep = effect.bitmapImageRepForCachingDisplay(in: effect.bounds) else { return }
        effect.cacheDisplay(in: effect.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }

    /// A normal window with history and pace. The app shows in the Dock and
    /// app switcher only while it is open, then goes back to menu-bar-only.
    func showDashboard() {
        popover.performClose(nil)
        if dashboard == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 720),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.title = "AI Usage"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: DashboardView(store: store, history: history))
            window.minSize = NSSize(width: 760, height: 480)
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("AIUsageDashboard")
            if window.frame.width < 900 {
                window.setContentSize(NSSize(width: 980, height: 760))
                window.center()
            }
            dashboard = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        dashboard?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === dashboard else { return }
        // Drop the view tree so nothing keeps ticking while it is closed.
        dashboard?.contentViewController = nil
        dashboard = nil
        NSApp.setActivationPolicy(.accessory)
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor,
                                      reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string),
              url.scheme == "aiusage"
        else { return }

        let id = url.lastPathComponent
        switch url.host {
        case "signin":
            // Route through the same confirm-then-Terminal path as a click in
            // the panel; a deep link must not silently spawn a process.
            guard let provider = store.snapshot.providers.first(where: { $0.id == id }),
                  let command = provider.authCommand
            else { showPanel(); return }
            confirmSignIn(provider: provider, command: command)
        case "dashboard":
            showDashboard()
        default:
            showPanel()
        }
    }

    private func showPanel() {
        guard let button = statusItem.button, !popover.isShown else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func confirmSignIn(provider: Provider, command: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Sign in to \(provider.name)?"
        alert.informativeText = "This opens Terminal and runs:\n\n    \(command)\n\n"
            + "You complete the sign-in there."
        alert.addButton(withTitle: "Run in Terminal")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            store.openSignIn(provider: provider, command: command)
        }
    }

    /// What the icon was last drawn from. Setting `button.image` makes AppKit
    /// re-snapshot the status item's menu bar replicants, and that snapshot
    /// fires the `effectiveAppearance` KVO even though the appearance did not
    /// change. Rendering a fresh image on every such fire was a feedback loop
    /// that pinned a CPU core, so only redraw when an input actually changed.
    private struct RenderKey: Equatable {
        let snapshot: Snapshot
        let stalled: Bool
        let dark: Bool
    }
    private var lastRendered: RenderKey?
    private var lastSnapshot: Snapshot?
    private var lastStalled = false

    private func render(_ snapshot: Snapshot) {
        guard let button = statusItem.button else { return }
        let appearance = button.effectiveAppearance
        let key = RenderKey(
            snapshot: snapshot,
            stalled: snapshot.collectorStalled,
            dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        guard key != lastRendered else { return }
        lastRendered = key

        if animator == nil {
            animator = IconAnimator { [weak self] frame in
                guard let button = self?.statusItem.button else { return }
                // Rasterise once per frame. A drawing-handler image is re-run
                // for every menu bar replica on every display, which made
                // each animation frame several times more expensive.
                let scale = button.window?.backingScaleFactor ?? 2
                let vector = StatusIcon.image(for: frame, appearance: button.effectiveAppearance)
                let image = StatusIcon.rasterized(vector, scale: scale)
                button.image = image
                button.imagePosition = .imageOnly
                self?.sweep.update(button: button, frame: frame, imageSize: image.size, scale: scale)
            }
        }
        if key.snapshot == lastSnapshot && key.stalled == lastStalled {
            animator?.redraw()  // appearance only
        } else {
            animator?.update(snapshot)
        }
        lastSnapshot = snapshot
        lastStalled = key.stalled

        var lines = snapshot.providers.map { provider -> String in
            if provider.needsSignIn {
                return "\(provider.name): \(provider.message ?? "sign in needed")"
            }
            guard provider.hasData else { return "\(provider.name): no data" }
            let weekly = provider.secondaryWindow.map {
                ", \($0.label.lowercased()) \(Format.percent($0.liveRemaining))" } ?? ""
            return "\(provider.name): \(Format.percent(provider.primaryRemaining)) left\(weekly)"
        }
        if snapshot.collectorStalled {
            lines.insert("Not updating - \(Format.age(snapshot.generatedDate))", at: 0)
        }
        button.toolTip = lines.isEmpty ? "AI Usage - no data yet" : lines.joined(separator: "\n")
    }

    func popoverWillShow(_ notification: Notification) {
        store.panelVisible = true
        animator?.setColored(true)
    }
    func popoverDidClose(_ notification: Notification) {
        store.panelVisible = false
        animator?.setColored(false)
    }

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            store.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

// MARK: - Status bar icon

/// Three small rings, one per provider, white like a system icon. Outer ring:
/// the 5-hour session left. Inner ring: the week. A dot of the provider's
/// colour in the middle says which AI is which. While the panel is open the
/// rings take on full colour, matching the panel.
enum StatusIcon {
    /// Total width. Matches the old bars-plus-number footprint.
    static let width: CGFloat = 56
    static let height: CGFloat = 18
    /// Padding so the refill bloom is not clipped by the image bounds.
    static let bleed: CGFloat = 3

    // Ring geometry, in points.
    static let outerRadius: CGFloat = 6.6
    static let outerWidth: CGFloat = 2.2
    static let innerRadius: CGFloat = 3.5
    static let innerWidth: CGFloat = 1.3
    static let dotRadius: CGFloat = 1.25
    static let spacing: CGFloat = 20

    struct Bar {
        let id: String
        /// Session budget LEFT, 0-1, as currently displayed (may be mid-animation).
        let fraction: CGFloat
        let color: NSColor
        let stale: Bool
        /// The weekly (secondary) budget left, 0-1: the inner ring.
        var cap: CGFloat? = nil
        /// 0-1: the white burst that plays when a window resets and refills.
        var flash: CGFloat = 0
    }

    /// One animation frame's worth of state.
    struct Frame {
        var bars: [Bar]
        var attention: NSColor?
        /// Full provider colour, used while the panel is open.
        var colored = false
    }

    /// Centre of ring `index`, in image coordinates (origin bottom-left).
    static func center(_ index: Int) -> CGPoint {
        CGPoint(x: bleed + 8 + CGFloat(index) * spacing, y: bleed + height / 2)
    }

    static func bars(for snapshot: Snapshot) -> [Bar] {
        // A provider whose credentials are gone has no honest ring to draw.
        snapshot.providers.filter { $0.hasData && !$0.needsSignIn }.prefix(3).map {
            Bar(id: $0.id, fraction: $0.primaryRemaining / 100,
                color: NSColor($0.accentColor), stale: $0.isStale,
                cap: $0.secondaryWindow.map { $0.liveRemaining / 100 })
        }
    }

    static func attention(for snapshot: Snapshot) -> NSColor? {
        // The menu bar carries the alert itself: always visible.
        snapshot.collectorStalled
            ? NSColor(Theme.warn)
            : (snapshot.providers.contains(where: { $0.needsSignIn }) ? NSColor(Theme.danger) : nil)
    }

    static func rasterized(_ image: NSImage, scale: CGFloat) -> NSImage {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(image.size.width * scale)),
            pixelsHigh: Int(ceil(image.size.height * scale)), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: image.size)
        out.addRepresentation(rep)
        out.isTemplate = false
        return out
    }

    static func image(for snapshot: Snapshot, appearance: NSAppearance, colored: Bool = false) -> NSImage {
        image(for: Frame(bars: bars(for: snapshot), attention: attention(for: snapshot), colored: colored),
              appearance: appearance)
    }

    static func image(for frame: Frame, appearance: NSAppearance) -> NSImage {
        let dotSize: CGFloat = 5
        let dotGap: CGFloat = 4
        let extraWidth = frame.attention == nil ? 0 : dotSize + dotGap
        let image = NSImage(size: NSSize(width: width + extraWidth + bleed * 2,
                                         height: height + bleed * 2),
                            flipped: false) { _ in
            appearance.performAsCurrentDrawingAppearance {
                if frame.bars.isEmpty {
                    drawTrack(at: center(0), radius: outerRadius, width: outerWidth)
                }
                // Fixed order left to right, so position is a second identity
                // cue alongside the centre dot.
                for (index, bar) in frame.bars.enumerated() {
                    drawRing(bar, at: center(index), colored: frame.colored)
                }
                if let attention = frame.attention {
                    attention.setFill()
                    NSBezierPath(ovalIn: NSRect(
                        x: bleed + width + dotGap, y: bleed + (height - dotSize) / 2,
                        width: dotSize, height: dotSize)).fill()
                }
            }
            return true
        }
        // Not a template image: the centre dots carry each provider's colour.
        image.isTemplate = false
        return image
    }

    /// A clockwise arc from 12 o'clock covering `fraction` of the circle, in
    /// a y-up space.
    static func arcPath(center c: CGPoint, radius r: CGFloat, fraction: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let f = max(0, min(0.9999, fraction))
        path.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 360 * f, clockwise: true)
        return path
    }

    private static func drawTrack(at c: CGPoint, radius: CGFloat, width w: CGFloat) {
        NSColor.labelColor.withAlphaComponent(0.18).setStroke()
        let track = NSBezierPath(ovalIn: NSRect(x: c.x - radius, y: c.y - radius,
                                                width: radius * 2, height: radius * 2))
        track.lineWidth = w
        track.stroke()
    }

    private static func drawRing(_ bar: Bar, at c: CGPoint, colored: Bool) {
        let staleFactor: CGFloat = 1  // stale data keeps full ink; the panel shows a clock badge instead
        let ink = colored ? bar.color : NSColor.labelColor

        drawTrack(at: c, radius: outerRadius, width: outerWidth)
        let session = max(0, min(1, bar.fraction))
        if session > 0.001 {
            let arc = arcPath(center: c, radius: outerRadius, fraction: max(session, 0.02))
            arc.lineWidth = outerWidth
            arc.lineCapStyle = .round
            if bar.flash > 0.01 {
                // Reset refill: the ring blooms in the provider's colour.
                NSGraphicsContext.saveGraphicsState()
                let bloom = NSShadow()
                bloom.shadowColor = bar.color.withAlphaComponent(0.95 * bar.flash)
                bloom.shadowBlurRadius = 2 + 3 * bar.flash
                bloom.shadowOffset = .zero
                bloom.set()
                bar.color.setStroke()
                arc.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
            ink.withAlphaComponent((colored ? 1 : 0.92) * staleFactor).setStroke()
            arc.stroke()
            if bar.flash > 0.01 {
                NSColor.white.withAlphaComponent(0.7 * bar.flash).setStroke()
                arc.stroke()
            }
        }

        if let cap = bar.cap {
            drawTrack(at: c, radius: innerRadius, width: innerWidth)
            let week = max(0, min(1, cap))
            if week > 0.001 {
                let arc = arcPath(center: c, radius: innerRadius, fraction: max(week, 0.03))
                arc.lineWidth = innerWidth
                arc.lineCapStyle = .round
                ink.withAlphaComponent((colored ? 0.6 : 0.5) * staleFactor).setStroke()
                arc.stroke()
            }
        }

        bar.color.withAlphaComponent(staleFactor).setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - dotRadius, y: c.y - dotRadius,
                                    width: dotRadius * 2, height: dotRadius * 2)).fill()
    }
}

// MARK: - Icon animation

/// Drives the icon's own motion: rings glide to new values, and a ring that
/// resets refills from empty with a bloom. The recurring shine is separate
/// (RingShine), played by Core Animation so it costs the app nothing.
///
/// The menu bar shows a *snapshot* of the status item, so every frame here is
/// a real redraw. Motion runs only in short bursts, on a timer that exists
/// only while something is moving.
@MainActor
final class IconAnimator {
    private let draw: (StatusIcon.Frame) -> Void

    private struct Track {
        var from: CGFloat
        var to: CGFloat
        var start: CFTimeInterval
        var duration: CFTimeInterval
        var flashStart: CFTimeInterval?
        var current: CGFloat
    }
    private var tracks: [String: Track] = [:]
    private var colors: [String: (NSColor, Bool)] = [:]
    private var caps: [String: CGFloat?] = [:]
    private var order: [String] = []
    private var attention: NSColor?
    private(set) var colored = false

    private var frameTimer: Timer?
    private let fps: Double = 20
    private let flashDuration: CFTimeInterval = 1.1

    init(draw: @escaping (StatusIcon.Frame) -> Void) {
        self.draw = draw
    }

    /// New data: glide each ring to its new value. A ring that jumps UP has
    /// just reset, so it refills from empty with a bloom.
    func update(_ snapshot: Snapshot) {
        let now = CACurrentMediaTime()
        let bars = StatusIcon.bars(for: snapshot)
        attention = StatusIcon.attention(for: snapshot)
        order = bars.map(\.id)
        colors = Dictionary(uniqueKeysWithValues: bars.map { ($0.id, ($0.color, $0.stale)) })
        caps = Dictionary(uniqueKeysWithValues: bars.map { ($0.id, $0.cap) })

        for bar in bars {
            if var track = tracks[bar.id] {
                guard abs(track.to - bar.fraction) > 0.0005 else { continue }
                let refilled = bar.fraction - track.current > 0.15
                track.from = refilled ? 0 : track.current
                track.to = bar.fraction
                track.start = now
                track.duration = refilled ? 1.5 : 0.7
                track.flashStart = refilled ? now + 0.9 : nil
                tracks[bar.id] = track
            } else {
                // First sight: grow in from empty.
                tracks[bar.id] = Track(from: 0, to: bar.fraction, start: now,
                                       duration: 1.2, flashStart: nil, current: 0)
            }
        }
        tracks = tracks.filter { order.contains($0.key) }
        run()
    }

    /// Full colour while the panel is open, white otherwise.
    func setColored(_ value: Bool) {
        guard value != colored else { return }
        colored = value
        redraw()
    }

    /// Redraw the resting state, e.g. after a light/dark switch.
    func redraw() { drawFrame(at: CACurrentMediaTime()) }

    private func run() {
        drawFrame(at: CACurrentMediaTime())
        guard frameTimer == nil, isMoving(at: CACurrentMediaTime()) else { return }
        frameTimer = Timer.scheduledTimer(withTimeInterval: 1 / fps, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        drawFrame(at: now)
        if !isMoving(at: now) {
            frameTimer?.invalidate()
            frameTimer = nil
            drawFrame(at: now)
        }
    }

    private func isMoving(at now: CFTimeInterval) -> Bool {
        tracks.values.contains { track in
            now - track.start < track.duration
                || (track.flashStart.map { now - $0 < flashDuration } ?? false)
        }
    }

    private func drawFrame(at now: CFTimeInterval) {
        var bars: [StatusIcon.Bar] = []
        for id in order {
            guard var track = tracks[id], let (color, stale) = colors[id] else { continue }
            let t = min(1, max(0, (now - track.start) / track.duration))
            track.current = track.from + (track.to - track.from) * Self.easeOutBack(t)
            tracks[id] = track
            var bar = StatusIcon.Bar(id: id, fraction: track.current, color: color, stale: stale,
                                     cap: caps[id] ?? nil)
            if let flashStart = track.flashStart {
                let f = (now - flashStart) / flashDuration
                // Quick rise, slow fade.
                if f >= 0 && f < 1 { bar.flash = CGFloat(f < 0.15 ? f / 0.15 : pow(1 - (f - 0.15) / 0.85, 2)) }
            }
            bars.append(bar)
        }
        draw(StatusIcon.Frame(bars: bars, attention: attention, colored: colored))
    }

    /// Settles with a slight overshoot, so a refill feels like it lands.
    private static func easeOutBack(_ t: Double) -> CGFloat {
        let c1 = 1.2, c3 = c1 + 1
        return CGFloat(1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2))
    }
}

// MARK: - Ring shine (Core Animation)

/// Every few seconds a comet of light runs around each ring's filled arc: a
/// white head with a tail in that AI's colour, rings going one after another
/// left to right. It travels only over what is left, never the empty track.
///
/// Done as Core Animation layers on the status item's button, so the render
/// server plays it and the app does no per-frame work: redrawing the icon per
/// frame costs real CPU, because AppKit re-snapshots every menu bar copy. A
/// timer fires one-shot animations, so nothing composites in the idle gap.
@MainActor
final class RingShine {
    static let period: CFTimeInterval = 5
    /// One ring's pass.
    static let pass: CFTimeInterval = 1.0
    /// Delay between neighbouring rings.
    static let stagger: CFTimeInterval = 0.14
    /// Comet length, as a fraction of a full circle.
    static let cometLength: CGFloat = 0.28

    private struct Ring {
        let group = CALayer()
        /// Tail segments, longest and faintest first; stacked they fade out.
        var tails: [CAShapeLayer] = []
        let head = CAShapeLayer()
        var fraction: CGFloat = 0
    }
    private var rings: [Ring] = []
    private var timer: Timer?
    private weak var host: CALayer?
    private var signature: [String] = []

    func update(button: NSButton, frame: StatusIcon.Frame, imageSize: NSSize, scale: CGFloat) {
        button.wantsLayer = true
        guard let host = button.layer else { return }
        self.host = host

        let origin = CGPoint(x: ((button.bounds.width - imageSize.width) / 2).rounded(),
                             y: ((button.bounds.height - imageSize.height) / 2).rounded())
        let yDown = host.isGeometryFlipped
        // Rebuild only when the geometry changes, not on every animation frame.
        let sig = frame.bars.enumerated().map { i, b in
            "\(b.id):\(Int(b.fraction * 400)):\(b.color.description)" } + ["\(origin)", "\(yDown)", "\(scale)"]
        guard sig != signature else { return }
        signature = sig

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rings.forEach { $0.group.removeFromSuperlayer() }
        rings = frame.bars.enumerated().map { index, bar in
            var ring = Ring()
            ring.fraction = max(0, min(1, bar.fraction))
            let c = StatusIcon.center(index)
            // Image coords are y-up; flip into the button's space if needed.
            let center = CGPoint(x: origin.x + c.x,
                                 y: yDown ? origin.y + (imageSize.height - c.y) : origin.y + c.y)
            let path = Self.arc(center: center, radius: StatusIcon.outerRadius,
                                fraction: ring.fraction, yDown: yDown)

            ring.group.frame = host.bounds
            ring.group.contentsScale = scale
            ring.group.shadowColor = bar.color.cgColor
            ring.group.shadowOpacity = 1
            ring.group.shadowRadius = 1.8
            ring.group.shadowOffset = .zero
            ring.group.opacity = 0

            // Four overlapping tail segments of falling length: where they
            // overlap the colour builds up, so the tail fades toward its end.
            for k in 0..<4 {
                let tail = CAShapeLayer()
                tail.frame = host.bounds
                tail.contentsScale = scale
                tail.path = path
                tail.fillColor = nil
                tail.strokeColor = bar.color.withAlphaComponent(0.42).cgColor
                tail.lineWidth = StatusIcon.outerWidth + 0.2
                tail.lineCap = k == 3 ? .round : .butt
                tail.strokeStart = 0
                tail.strokeEnd = 0
                ring.group.addSublayer(tail)
                ring.tails.append(tail)
            }
            ring.head.frame = host.bounds
            ring.head.contentsScale = scale
            ring.head.path = path
            ring.head.fillColor = nil
            ring.head.strokeColor = NSColor.white.cgColor
            ring.head.lineWidth = StatusIcon.outerWidth + 0.2
            ring.head.lineCap = .round
            ring.head.strokeStart = 0
            ring.head.strokeEnd = 0
            ring.group.addSublayer(ring.head)
            host.addSublayer(ring.group)
            return ring
        }
        CATransaction.commit()

        if timer == nil {
            let timer = Timer(timeInterval: Self.period, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.fire() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.fire() }
        }
    }

    /// Clockwise from 12 o'clock, `fraction` of the way round.
    private static func arc(center c: CGPoint, radius r: CGFloat, fraction: CGFloat, yDown: Bool) -> CGPath {
        let path = CGMutablePath()
        let f = max(0.001, min(0.9999, fraction))
        let steps = max(8, Int(f * 64))
        for i in 0...steps {
            let a = 2 * CGFloat.pi * f * CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: c.x + r * sin(a), y: yDown ? c.y - r * cos(a) : c.y + r * cos(a))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }

    private func fire() {
        guard host != nil, ProcessInfo.processInfo.environment["AIUSAGE_NO_SWEEP"] == nil else { return }
        let rate = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        let begin = CACurrentMediaTime()
        for (index, ring) in rings.enumerated() where ring.fraction > 0.03 {
            // Travel in units of this ring's filled arc. The head runs a bit
            // past the end so the tail drains out instead of stopping dead.
            let len = Self.cometLength / ring.fraction
            let samples = 24
            func keyframes(lag: CGFloat, start: Bool) -> CAKeyframeAnimation {
                var values: [CGFloat] = []
                for i in 0...samples {
                    let t = CGFloat(i) / CGFloat(samples)
                    let eased = 1 - pow(1 - t, 2.2)
                    let headPos = eased * (1 + len)
                    let v = start ? headPos - lag : headPos
                    values.append(max(0, min(1, v)))
                }
                let anim = CAKeyframeAnimation(keyPath: start ? "strokeStart" : "strokeEnd")
                anim.values = values
                anim.calculationMode = .linear
                anim.duration = Self.pass
                anim.beginTime = begin + Double(index) * Self.stagger
                anim.fillMode = .both
                anim.isRemovedOnCompletion = true
                anim.preferredFrameRateRange = rate
                return anim
            }
            for (k, tail) in ring.tails.enumerated() {
                let lag = len * [1.0, 0.72, 0.46, 0.22][k]
                tail.add(keyframes(lag: lag, start: false), forKey: "end")
                tail.add(keyframes(lag: lag, start: true), forKey: "start")
            }
            let headLag = min(0.9, 0.045 / ring.fraction)
            ring.head.add(keyframes(lag: headLag, start: false), forKey: "end")
            ring.head.add(keyframes(lag: headLag, start: true), forKey: "start")

            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.08, 0.8, 1]
            fade.duration = Self.pass
            fade.beginTime = begin + Double(index) * Self.stagger
            fade.fillMode = .both
            fade.preferredFrameRateRange = rate
            ring.group.add(fade, forKey: "fade")
        }
    }
}
