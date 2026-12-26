import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// Started straight through AppKit: the sidebar is a panel the delegate makes,
/// and a SwiftUI App would open a window of its own besides.
@main
enum ClaudeSidebarMain {
    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

/// A panel that takes clicks without making this app active, so Claude stays
/// the frontmost app and its window stays right under the sidebar. It still
/// becomes key when a text field needs typing.
final class SidebarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Acts on the first click even though the panel's app is not active, which
/// with a non-activating panel is every click.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: SidebarStore!
    private var dock: Dock!
    private var panel: SidebarPanel!
    private var hotKeys: HotKeys?
    private var activityKeys: HotKeys?
    private var activityWatch: AnyCancellable?
    private var menuMonitor: Any?
    private var appearanceWatch: NSKeyValueObservation?
    private var menuObserver: NSObjectProtocol?
    /// Set while the panel holds the keyboard only for an open right-click menu.
    private var keyForMenu = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched as a bare binary there is no bundle to say so: be a regular app.
        NSApp.setActivationPolicy(.regular)
        store = SidebarStore()
        dock = Dock(store: store)

        panel = SidebarPanel(
            contentRect: NSRect(x: 80, y: 120, width: 290, height: 760),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 240, height: 360)
        panel.collectionBehavior = [.managed, .fullScreenAuxiliary]
        panel.contentView = FirstClickHostingView(rootView:
            SidebarView()
                .environmentObject(store)
                .environmentObject(dock)
        )
        dock.attach(panel)
        store.panel = panel
        panel.orderFront(nil)

        let store = self.store!
        hotKeys = HotKeys(signature: OSType(0x434C5354), [ // 'CLST'
            .init(keyCode: kVK_ANSI_T, modifiers: cmdKey) { store.setActivity(!store.showingActivity) },
            .init(keyCode: kVK_ANSI_P, modifiers: cmdKey | shiftKey) { store.togglePendingReviewForCurrent() },
        ])
        // ⌘1–⌘9 open Activity's rows, and are held only while Activity shows.
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        let numberKeys = HotKeys(signature: OSType(0x434C534E), digits.enumerated().map { index, key in // 'CLSN'
            HotKeys.Binding(keyCode: key, modifiers: cmdKey) { store.openActivity(index + 1) }
        })
        numberKeys.isEnabled = false
        activityKeys = numberKeys
        activityWatch = store.$showingActivity.sink { on in numberKeys.isEnabled = on }
        watchContextMenus()
        applyIcon()
        appearanceWatch = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.applyIcon() }
        }
    }

    /// The Dock icon follows the system's light or dark appearance. Only while
    /// the app runs: Finder shows the bundle's own icon, the light one.
    private func applyIcon() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let url = Bundle.main.url(forResource: dark ? "AppIconDark" : "AppIconLight", withExtension: "png")
        NSApp.applicationIconImage = url.flatMap { NSImage(contentsOf: $0) }
    }

    /// A right-click menu reads keys (⌘⌫ to archive) only if its window has the
    /// keyboard, and this panel normally leaves it with Claude. Take it while
    /// the menu is open and hand it back after, unless the menu opened
    /// something that needs typing.
    private func watchContextMenus() {
        menuMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self, event.window === self.panel,
                  event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            else { return event }
            // On a session row the sidebar draws its own menu.
            if let session = self.store.hoveredSession, let view = self.panel.contentView {
                let p = event.locationInWindow
                self.store.showRowMenu(session, at: CGPoint(x: p.x, y: view.bounds.height - p.y))
                return nil
            }
            if !self.panel.isKeyWindow {
                self.panel.makeKey()
                self.keyForMenu = true
            }
            return event
        }
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.keyForMenu else { return }
                self.keyForMenu = false
                // After the chosen item has run: a rename dialog keeps the keyboard.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    MainActor.assumeIsolated {
                        if self.store.renaming == nil && !self.store.isSearching {
                            self.store.returnKeyboardToClaude()
                        }
                    }
                }
            }
        }
    }

    /// Clicking the Dock icon brings the sidebar back if it was closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        panel.orderFront(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct SidebarView: View {
    @EnvironmentObject var store: SidebarStore
    @EnvironmentObject var dock: Dock
    @State private var renameText = ""
    @State private var searchQuery = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            titleRow
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if store.isSearching {
                        SearchResultsView(query: searchQuery)
                    } else if store.showingMCP {
                        MCPView(mcp: store.mcp)
                    } else {
                        if !store.showingActivity {
                            newChatRow
                        }
                        statusLine
                        if store.showingActivity {
                            ActivityView()
                        } else {
                            ProjectsView()
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 20)
                // No blanket animation on session data: a running session's
                // timestamp ticks every few seconds and would animate the whole
                // list each time. The person's own actions animate themselves.
            }
            .scrollIndicators(.never)
            .overlay(alignment: .bottom) {
                // The No folder drop-up floats over the list like a menu; a click
                // anywhere else on the list closes it.
                if store.isNoFolderOpen && !store.isSearching && !store.showingActivity && !store.showingMCP {
                    ZStack(alignment: .bottom) {
                        Color.white.opacity(0.001)
                            .onTapGesture { store.closeNoFolder() }
                        NoFolderDropUp()
                            .padding(.horizontal, 8)
                            .padding(.bottom, 4)
                            .transition(.asymmetric(
                                insertion: .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity),
                                removal: .opacity
                            ))
                    }
                }
            }
            if !store.isSearching && !store.showingActivity && !store.showingMCP {
                NoFolderFooter()
            }
        }
        .overlay {
            if let menu = store.rowMenu {
                RowMenuOverlay(session: menu.session, point: menu.point)
                    .id(menu.session.id + "\(menu.point)")
            }
        }
        .overlay(alignment: .bottom) { toastView }
        .overlay(alignment: .trailing) {
            if store.state.docked { WidthHandle() }
        }
        .modifier(GlassPanel())
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowAccessor { window in
            // The window itself is invisible: the glass panel is the shape you see.
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            dock.attach(window)
            if !store.state.docked {
                window.level = store.state.floatOnTop ? .floating : .normal
            }
        })
        .alert("重命名会话", isPresented: Binding(get: { store.renaming != nil }, set: { if !$0 { store.renaming = nil } })) {
            TextField("标题", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") { if let s = store.renaming { store.rename(s, to: renameText) } }
        }
        .onChange(of: store.renaming) { _, s in if let s { renameText = s.title } }
        .onChange(of: store.isSearching) { _, on in searchFocused = on }
    }

    /// The strip the traffic lights sit in, with the pin on the right.
    /// The strip the traffic lights sit in (empty of them while docked).
    private var toolbar: some View {
        HStack(spacing: 2) {
            Spacer()
            if !store.state.docked {
                HoverIconButton(
                    systemName: store.state.floatOnTop ? "pin.fill" : "pin",
                    help: store.state.floatOnTop ? "取消置顶窗口" : "置顶窗口"
                ) { store.setFloatOnTop(!store.state.floatOnTop) }
            }
            HoverIconButton(
                systemName: store.state.docked ? "rectangle.lefthalf.inset.filled" : "rectangle.lefthalf.inset.filled.arrow.left",
                help: store.state.docked ? "改为自由窗口" : "贴在 Claude 左边"
            ) { dock.setDocked(!store.state.docked) }
        }
        .padding(.horizontal, 10)
        .frame(height: store.state.docked ? 30 : 38)
    }

    private var titleRow: some View {
        HStack(spacing: 4) {
            if store.isSearching {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.icon)
                TextField("搜索会话", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: Theme.fontSize))
                    .focused($searchFocused)
                    .onExitCommand { closeSearch() }
                HoverIconButton(systemName: "xmark", help: "关闭搜索") { closeSearch() }
            } else if store.showingMCP {
                HoverIconButton(systemName: "chevron.left", help: "返回") {
                    store.setMCP(false)
                }
                .padding(.leading, -6)
                Text("MCP")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
            } else if store.showingActivity {
                HoverIconButton(systemName: "chevron.left", help: "返回") {
                    store.setActivity(false)
                }
                .padding(.leading, -6)
                Text("Activity")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
            } else {
                Text("Claude")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
            }
            if !store.isSearching {
                HoverIconButton(systemName: "bell", help: "Activity  ⌘T") {
                    store.setActivity(!store.showingActivity)
                }
                .overlay(alignment: .topTrailing) {
                    if store.anyNeedsAttention {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6).offset(x: -4, y: 4)
                    }
                }
                HoverIconButton(systemName: "server.rack", help: "MCP server") {
                    store.setMCP(!store.showingMCP)
                }
                HoverIconButton(systemName: "magnifyingglass", help: "搜索") {
                    store.startSearch()
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 36)
        .padding(.bottom, 4)
    }

    private func closeSearch() {
        withAnimation(Theme.hoverFade) {
            store.isSearching = false
            searchQuery = ""
        }
        store.returnKeyboardToClaude()
    }

    private var newChatRow: some View {
        PressableRow(action: { store.newChat(in: nil) }) { _ in
            HStack(spacing: Theme.iconGap) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.icon)
                    .frame(width: Theme.iconWidth)
                Text("New chat")
                    .font(.system(size: Theme.fontSize))
                    .foregroundStyle(Theme.text)
            }
        }
    }

    @ViewBuilder private var statusLine: some View {
        if let error = store.loadError {
            Text(error)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, Theme.rowPadding)
        } else if store.isStale {
            Label("数据暂停更新：没有开着的 Claude 会话", systemImage: "pause.circle")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, Theme.rowPadding)
        }
    }

    @ViewBuilder private var toastView: some View {
        if let toast = store.toast {
            HStack(spacing: 6) {
                Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(toast.isError ? Color.orange : Color.green)
                Text(toast.text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                if let title = toast.actionTitle, let action = toast.action {
                    Button(title) {
                        action()
                        withAnimation(.easeIn(duration: 0.2)) { store.toast = nil }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(.bottom, 14)
            .padding(.horizontal, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
        }
    }
}

/// Hands the hosting NSWindow to `configure` once the view is in one.
struct WindowAccessor: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let window = view.window { configure(window) } }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { if let window = view.window { configure(window) } }
    }
}
