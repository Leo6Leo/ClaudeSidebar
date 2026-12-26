import AppKit
import SwiftUI

/// What a drag carries: `folder:<path>` or `section:<id>`.
enum DragItem {
    static func folder(_ path: String) -> String { "folder:\(path)" }
    static func section(_ id: String) -> String { "section:\(id)" }

    static func parse(_ s: String) -> (kind: String, value: String)? {
        guard let cut = s.firstIndex(of: ":") else { return nil }
        return (String(s[..<cut]), String(s[s.index(after: cut)...]))
    }
}

/// The rounded line every row of the sidebar sits in. Its fill says what the
/// pointer is doing: nothing, hovering, pressing, or carrying something over it.
struct RowChrome<Content: View>: View {
    var isSelected = false
    var isTarget = false
    var showsPress = false
    var leading: CGFloat = 0
    @ViewBuilder var content: (_ hovering: Bool) -> Content
    @State private var hovering = false
    @ObservedObject private var mouse = MouseButton.shared

    private var isPressed: Bool { showsPress && hovering && mouse.isDown }

    var body: some View {
        content(hovering)
            .padding(.horizontal, Theme.rowPadding)
            .padding(.leading, leading)
            .frame(height: Theme.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                    .fill(fill)
                    .animation(isPressed ? nil : Theme.hoverFade, value: hovering)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        if isTarget { return Theme.dropTarget }
        if isPressed { return Theme.pressed }
        if isSelected { return Theme.selected }
        return hovering ? Theme.hover : .clear
    }
}

/// A row that reacts to a press like a button, without swallowing drags.
struct PressableRow<Content: View>: View {
    var isSelected = false
    var isTarget = false
    var leading: CGFloat = 0
    let action: () -> Void
    @ViewBuilder var content: (_ hovering: Bool) -> Content

    var body: some View {
        RowChrome(isSelected: isSelected, isTarget: isTarget, showsPress: true, leading: leading, content: content)
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}

/// Whether the left mouse button is down anywhere in the app. Rows read it to
/// draw their pressed look without a gesture of their own, which would compete
/// with the tap and the drag.
@MainActor
final class MouseButton: ObservableObject {
    static let shared = MouseButton()
    @Published private(set) var isDown = false

    private init() {
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
            let down = event.type == .leftMouseDown
            Task { @MainActor in MouseButton.shared.isDown = down }
            return event
        }
    }
}

/// One thing a session's menu can do; the same list fills the "…" menu and
/// the sidebar's own right-click menu.
struct SessionAction: Identifiable {
    let title: String
    /// A single key that runs it while the right-click menu is open.
    var key: Character?
    let run: () -> Void
    var id: String { title }
}

extension SidebarStore {
    /// The menu's items, in groups split by dividers.
    func actions(for session: Session) -> [[SessionAction]] {
        // Claude refuses pin changes from a background plugin, so they are made
        // in Claude; the sidebar reads Claude's pins and follows.
        let pinned = isPinned(session)
        var first = [
            SessionAction(title: pinned ? "在 Claude 中取消置顶…" : "在 Claude 中置顶…") { [weak self] in self?.openToPin(session, pin: !pinned) },
            SessionAction(title: "重命名…", key: "r") { [weak self] in self?.renaming = session },
        ]
        if needsAttention(session) {
            first.append(SessionAction(title: "标为已读", key: "u") { [weak self] in self?.markSeen([session]) })
        } else {
            first.append(SessionAction(title: "标为未读", key: "u") { [weak self] in self?.markUnread(session) })
        }
        first.append(SessionAction(title: isPendingReview(session) ? "移出待处理" : "移入待处理", key: "p") { [weak self] in
            self?.togglePendingReview(session)
        })
        var second = [SessionAction(title: "复制会话链接", key: "c") { [weak self] in self?.copyLink(session) }]
        if session.folder != Paths.noFolder {
            second.append(SessionAction(title: "在 Finder 中显示文件夹") { [weak self] in self?.revealFolder(session.folder) })
        }
        return [first, second, [SessionAction(title: "归档", key: "a") { [weak self] in self?.archive(session) }]]
    }
}

struct SessionMenu: View {
    @EnvironmentObject var store: SidebarStore
    let session: Session

    var body: some View {
        let groups = store.actions(for: session)
        ForEach(groups.indices, id: \.self) { i in
            if i > 0 { Divider() }
            ForEach(groups[i]) { action in Button(action.title, action: action.run) }
        }
    }
}

/// Marks the session under the pointer, for the sidebar's own right-click menu.
struct TracksHover: ViewModifier {
    @EnvironmentObject var store: SidebarStore
    let session: Session

    func body(content: Content) -> some View {
        content.onHover { inside in
            if inside { store.hoveredSession = session }
            else if store.hoveredSession?.id == session.id { store.hoveredSession = nil }
        }
    }
}

/// A borderless "…" menu that only shows on hover.
struct MoreMenu<Items: View>: View {
    let help: String
    @ViewBuilder var items: () -> Items
    @State private var hovering = false

    var body: some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.icon)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 22, height: 22)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : .clear))
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct SessionRow: View {
    @EnvironmentObject var store: SidebarStore
    let session: Session
    var showFolder = false
    var leading: CGFloat = Theme.childIndent
    /// How many levels this side session sits under the one that started it.
    var depth = 0

    private static let nestStep: CGFloat = 14

    var body: some View {
        let attention = store.needsAttention(session)
        let nested = depth > 0
        PressableRow(
            isSelected: store.currentSessionID == session.id,
            leading: leading + CGFloat(max(depth - 1, 0)) * Self.nestStep,
            action: { store.open(session) }
        ) { hovering in
            HStack(spacing: 6) {
                if nested {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 10)
                }
                FadingText(text: session.title, color: nested ? Theme.text.opacity(0.82) : Theme.text,
                           weight: attention ? .medium : .regular)
                if showFolder && !hovering {
                    Text(Paths.name(session.folder))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                if hovering {
                    MoreMenu(help: "更多") { SessionMenu(session: session) }
                        .transition(.opacity)
                } else if attention {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6).frame(width: 14)
                } else if store.isWaitingOnBackground(session) {
                    Image(systemName: "hourglass")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 14, height: 14)
                        .help("回复已写完，后台任务还在跑")
                } else if store.isWorking(session) {
                    ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                } else if store.isLingering(session) {
                    Image(systemName: "moon.zzz")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(ActivityStatus.lingering.color)
                        .frame(width: 14, height: 14)
                        .help(lingeringHelp)
                } else if attention {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6).frame(width: 14)
                } else if showFolder {
                    Text(Dates.ago(session.lastActivity, now: store.now))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.tertiary)
                        .monospacedDigit()
                }
            }
            .animation(Theme.hoverFade, value: hovering)
        }
        .modifier(TracksHover(session: session))
        .help(session.title)
    }

    private var lingeringHelp: String {
        let memory = store.sessionUsage[session.id].map { "，占 \(Bytes.format(kb: $0.rssKB))" } ?? ""
        return "闲置超过 1 天，进程还在后台\(memory)：在 Claude 里归档可以释放内存"
    }
}

/// A one-line note ("Show more", "No sessions") under a folder.
struct NoteRow: View {
    let text: String
    var leading: CGFloat = Theme.childIndent
    var action: (() -> Void)?

    var body: some View {
        PressableRow(leading: leading, action: { action?() }) { _ in
            Text(text)
                .font(.system(size: Theme.fontSize))
                .foregroundStyle(Theme.tertiary)
        }
    }
}

/// A gray section label, like Codex's 常用 / 学校.
struct SectionLabel: View {
    let text: String
    var count: Int?

    var body: some View {
        HStack(spacing: 5) {
            Text(text)
                .font(.system(size: Theme.sectionFontSize))
                .foregroundStyle(Theme.secondary)
            if let count, count > 0 {
                Text("\(count)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }
}
