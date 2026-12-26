import AppKit
import SwiftUI

/// Keeps the sidebar window glued to the left of Claude's main window: same
/// top and height, moving and resizing with it, hidden while Claude is.
/// Reads window bounds only, which needs no permission.
@MainActor
final class Dock: ObservableObject {
    static let claudeBundleID = "com.anthropic.claudefordesktop"
    /// Room left uncovered at the top of Claude's window when overlaying it,
    /// so Claude's own window buttons stay clickable.
    static let overlayTopInset: CGFloat = 40
    static let widthRange: ClosedRange<CGFloat> = 220...420
    static let gap: CGFloat = 8

    @Published private(set) var isOverlaying = false
    @Published private(set) var claudeVisible = false

    weak var window: NSWindow?
    private var timer: Timer?
    private var isClaudeActive = false
    private var observers: [NSObjectProtocol] = []
    private let store: SidebarStore

    init(store: SidebarStore) {
        self.store = store
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in self?.activated(app) }
        })
        isClaudeActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.claudeBundleID
        // Screen rate, so a dragged Claude window is followed frame by frame;
        // each tick asks for Claude's one window, which is cheap.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The Claude window being followed, found by a full scan now and then.
    private var claudeWindowID: CGWindowID?
    private var lastScan = Date.distantPast
    /// Fast ticks only while Claude's window is moving; one in six otherwise.
    private var lastMove = Date.distantPast
    private var lastClaudeFrame: CGRect?
    private var tick = 0
    private var misses = 0

    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        applyChrome()
        follow()
    }

    func setDocked(_ on: Bool) {
        store.state.docked = on
        store.save()
        applyChrome()
        if on {
            follow()
        } else {
            window?.level = store.state.floatOnTop ? .floating : .normal
            window?.orderFront(nil)
        }
    }

    func setWidth(_ width: CGFloat) {
        store.state.dockWidth = min(max(width, Self.widthRange.lowerBound), Self.widthRange.upperBound)
        follow()
    }

    func commitWidth() { store.save() }

    /// Docked, the window drops its own traffic lights and cannot be dragged:
    /// Claude's window decides where it sits.
    private func applyChrome() {
        guard let window else { return }
        let docked = store.state.docked
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = docked
        }
        window.isMovableByWindowBackground = !docked
        window.isMovable = !docked
        if docked { window.level = .normal }
    }

    private func activated(_ app: NSRunningApplication?) {
        isClaudeActive = app?.bundleIdentifier == Self.claudeBundleID
        // Claude coming forward lifts its window over ours: rejoin it at once.
        if isClaudeActive { stayAboveClaude() }
    }

    /// Keeps the sidebar directly above Claude's window in the window stack,
    /// so whatever covers Claude covers the sidebar too. Left alone while the
    /// sidebar's own app is in front, where the person is using it.
    private func stayAboveClaude() {
        guard store.state.docked, let window, let claude = claudeWindowID,
              NSApp.isActive == false
        else { return }
        // Windows above Claude, front first; walking back from Claude, the first
        // real window must be ours. Claude's own extra windows, invisible ones
        // and overlays outside the normal layer (some apps keep a transparent
        // one over everything) do not count.
        let above = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, claude) as? [[String: Any]] ?? []
        let claudePID = NSRunningApplication.runningApplications(withBundleIdentifier: Self.claudeBundleID).first?.processIdentifier
        let justAbove = above.reversed().first { info in
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            let owner = info[kCGWindowOwnerPID as String] as? pid_t
            return layer == 0 && alpha > 0 && owner != claudePID
        }?[kCGWindowNumber as String] as? Int
        if justAbove != window.windowNumber {
            window.order(.above, relativeTo: Int(claude))
        }
    }

    /// Claude's main window, in AppKit screen coordinates. Most ticks ask the
    /// window server about that one window; once a second, or when it is gone,
    /// every window is scanned for Claude's largest.
    private func claudeFrame() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.claudeBundleID).first,
              !app.isHidden
        else { claudeWindowID = nil; return nil }
        if let id = claudeWindowID, Date().timeIntervalSince(lastScan) < 1,
           let bounds = Self.bounds(of: id) {
            return Self.appKitRect(bounds)
        }
        lastScan = Date()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let windows = list.compactMap { info -> (CGWindowID, CGRect)? in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = Self.rect(info),
                  bounds.width > 400, bounds.height > 300
            else { return nil }
            return (id, bounds)
        }
        guard let top = windows.max(by: { $0.1.width * $0.1.height < $1.1.width * $1.1.height })
        else { claudeWindowID = nil; return nil }
        claudeWindowID = top.0
        return Self.appKitRect(top.1)
    }

    private static func bounds(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let info = list.first,
              (info[kCGWindowIsOnscreen as String] as? Bool) == true
        else { return nil }
        return rect(info)
    }

    private static func rect(_ info: [String: Any]) -> CGRect? {
        guard let raw = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: raw)
    }

    /// Window-server bounds count y down from the top of the primary screen.
    private static func appKitRect(_ r: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    private func follow() {
        guard store.state.docked, let window else { return }
        tick += 1
        let isMoving = Date().timeIntervalSince(lastMove) < 0.6
        if !isMoving && tick % 6 != 0 { return }
        guard let claude = claudeFrame() else {
            // One failed look is not Claude gone: wait for a few in a row.
            misses += 1
            if claudeVisible && misses >= 4 { claudeVisible = false; window.orderOut(nil) }
            return
        }
        misses = 0
        if !claudeVisible {
            claudeVisible = true
            window.orderFront(nil)
        }
        // The stacking check lists windows, which costs more than a move: ~3 a second.
        if tick % 18 == 0 { stayAboveClaude() }
        if claude != lastClaudeFrame {
            lastClaudeFrame = claude
            lastMove = Date()
        }
        let width = store.state.dockWidth
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(claude) }) ?? NSScreen.main
        let leftEdge = screen?.visibleFrame.minX ?? 0
        let overlay = claude.minX - width - Self.gap < leftEdge
        if overlay != isOverlaying {
            isOverlaying = overlay
            applyChrome()
        }
        // Beside Claude the glass panel keeps a small gap from its window;
        // over Claude it sits inset, clear of Claude's window buttons.
        let gap = Self.gap
        let target = overlay
            ? CGRect(x: claude.minX + gap, y: claude.minY + gap, width: width, height: claude.height - Self.overlayTopInset - gap)
            : CGRect(x: claude.minX - width - gap, y: claude.minY, width: width, height: claude.height)
        if !window.frame.equalTo(target) {
            window.setFrame(target, display: true, animate: false)
        }
    }
}

/// A strip on the window's trailing edge that drags the docked width.
struct WidthHandle: View {
    @EnvironmentObject var dock: Dock
    @EnvironmentObject var store: SidebarStore
    @State private var start: CGFloat?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(hovering || start != nil ? 0.12 : 0))
            .frame(width: 4)
            .contentShape(Rectangle().inset(by: -3))
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = start ?? store.state.dockWidth
                        if start == nil { start = base }
                        dock.setWidth(base + value.translation.width)
                    }
                    .onEnded { _ in
                        start = nil
                        dock.commitWidth()
                    }
            )
            .animation(Theme.hoverFade, value: hovering)
    }
}
