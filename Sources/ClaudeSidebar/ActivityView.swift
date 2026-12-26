import SwiftUI

/// What a row in Activity is about, and the color its dot shows.
enum ActivityStatus {
    case pending, attention, running, stopped, recent
    /// Under 运行中 too, but only waiting on a sub-agent or background command.
    case background
    /// Idle for a day while Claude still keeps its process running.
    case lingering

    var color: Color {
        switch self {
        case .pending: return .purple
        // Not the accent color: with a green accent it would read as "stopped".
        case .attention: return .blue
        case .running, .background: return .orange
        case .stopped: return .green
        case .recent: return Theme.tertiary
        case .lingering: return .brown
        }
    }
}

/// A status dot; a running one breathes so it reads as live.
struct StatusDotView: View {
    let status: ActivityStatus
    @State private var breathe = false

    var body: some View {
        Circle()
            // Hollow while only background work is left: nothing is being written.
            .fill(status == .background ? Color.clear : status.color)
            .overlay {
                if status == .background { Circle().strokeBorder(status.color, lineWidth: 1.5) }
            }
            .frame(width: 7, height: 7)
            .overlay {
                if status == .running {
                    Circle()
                        .stroke(status.color.opacity(0.5), lineWidth: 1.5)
                        .scaleEffect(breathe ? 2.1 : 1)
                        .opacity(breathe ? 0 : 0.9)
                }
            }
            .frame(width: 14, height: 14)
            .onAppear {
                guard status == .running else { return }
                withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { breathe = true }
            }
    }
}

struct ActivityView: View {
    @EnvironmentObject var store: SidebarStore

    var body: some View {
        let order = store.activityOrder.map(\.id)
        VStack(alignment: .leading, spacing: 18) {
            // Shown only while something is parked in it.
            if !store.pendingReview.isEmpty {
                group("待处理", .pending, store.pendingReview, order: order, empty: "")
                    .transition(.disclosure)
            }
            group(
                "需要你查看", .attention, store.attention, order: order,
                empty: "都看过了",
                trailing: store.attention.isEmpty ? nil : ("全部已读", { withAnimation(Theme.disclose) { store.markSeen(store.attention) } })
            )
            group("运行中", .running, store.running, order: order, empty: "没有正在运行的会话")
            group("最近 5 分钟停下的", .stopped, store.justStopped, order: order, empty: "无")
            group("最近 30 分钟停下的", .stopped, store.recentlyStopped, order: order, empty: "无")
            group("最近的会话", .recent, store.recent, order: order, empty: "无")
            // Shown only while there is something to clean up.
            let lingering = store.lingering
            if !lingering.isEmpty {
                let usage = store.lingeringUsage
                group("闲置但还在后台运行", .lingering, lingering, order: order, empty: "",
                      note: usage.rssKB > 0 ? "共 \(Bytes.format(kb: usage.rssKB))" : nil)
                    .help("超过 1 天没动静，Claude 还开着它的进程和 MCP server。点开后在 Claude 里归档，内存就会释放。")
                    .transition(.disclosure)
            }
        }
    }

    private func group(
        _ title: String,
        _ status: ActivityStatus,
        _ list: [Session],
        order: [String],
        empty: String,
        trailing: (String, () -> Void)? = nil,
        note: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(status.color).frame(width: 6, height: 6)
                SectionLabel(text: title, count: list.count)
                Spacer()
                if let note {
                    Text(note)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.tertiary)
                }
                if let trailing {
                    Button(trailing.0, action: trailing.1)
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, Theme.rowPadding)
            .frame(height: 28)
            if status == .lingering {
                Text("点开后在 Claude 里右键 → 归档，释放内存")
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, Theme.rowPadding)
                    .padding(.bottom, 2)
            }
            if list.isEmpty {
                NoteRow(text: empty, leading: 0)
            }
            ForEach(list) { s in
                let index = order.firstIndex(of: s.id)
                // A parked row keeps its own status dot; the group says it is parked.
                let rowStatus = status == .pending ? store.activityStatus(s)
                    : status == .running && store.isWaitingOnBackground(s) ? .background : status
                ActivityRow(session: s, status: rowStatus, shortcut: index.flatMap { $0 < 9 ? $0 + 1 : nil })
                    .transition(.disclosure)
            }
        }
    }
}

/// One session in Activity: its status dot, title and folder, and the ⌘
/// number that opens it.
struct ActivityRow: View {
    @EnvironmentObject var store: SidebarStore
    let session: Session
    let status: ActivityStatus
    let shortcut: Int?

    var body: some View {
        PressableRow(isSelected: store.currentSessionID == session.id, action: {
            if status == .lingering { store.openToArchive(session) } else { store.open(session) }
        }) { hovering in
            HStack(spacing: 8) {
                StatusDotView(status: status)
                FadingText(text: session.title, weight: status == .attention ? .medium : .regular)
                if hovering {
                    MoreMenu(help: "更多") { SessionMenu(session: session) }
                        .transition(.opacity)
                } else if status == .lingering {
                    // What archiving it would free, and how long it has sat.
                    if let usage = store.sessionUsage[session.id] {
                        Text(Bytes.format(kb: usage.rssKB))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(ActivityStatus.lingering.color)
                            .fixedSize()
                    }
                    Text(Dates.ago(store.sortDate(session), now: store.now))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize()
                } else {
                    if store.isWaitingOnBackground(session) {
                        Text("后台")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ActivityStatus.background.color)
                            .fixedSize()
                    }
                    Text(Paths.name(session.folder))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                    if let shortcut {
                        Text("⌘\(shortcut)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.hover))
                    }
                }
            }
            .animation(Theme.hoverFade, value: hovering)
        }
        .modifier(TracksHover(session: session))
        .help(session.title)
    }
}

/// Results for the search box's text. The text lives in the box, not the
/// shared store, so typing redraws this list alone rather than every row.
/// Title matches show at once; matches inside conversations follow when the
/// mod has searched them.
struct SearchResultsView: View {
    @EnvironmentObject var store: SidebarStore
    let query: String

    var body: some View {
        let results = store.searchResults(for: query)
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let shown = Set(results.map(\.id))
        let content = store.contentQuery == trimmed ? store.contentHits.filter { !shown.contains($0.id) } : []
        VStack(alignment: .leading, spacing: 0) {
            if trimmed.isEmpty {
                NoteRow(text: "按标题、文件夹名或对话内容搜索", leading: 0)
            } else if results.isEmpty && content.isEmpty && !store.contentSearching {
                NoteRow(text: "没有匹配的会话", leading: 0)
                    .transition(.opacity)
            }
            ForEach(results) { s in
                SessionRow(session: s, showFolder: true, leading: 0)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
            if trimmed.count >= 2 && (store.contentSearching || !content.isEmpty) {
                HStack(spacing: 6) {
                    SectionLabel(text: "对话内容", count: content.count)
                    if store.contentSearching {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer()
                }
                .padding(.horizontal, Theme.rowPadding)
                .frame(height: 28)
                .padding(.top, results.isEmpty ? 0 : 10)
                ForEach(content) { hit in
                    ContentHitRow(hit: hit, query: trimmed)
                        .transition(.opacity)
                }
            }
        }
        // Rows filter in and out as letters are typed.
        .animation(.easeOut(duration: 0.14), value: results.map(\.id) + content.map(\.id))
        .onAppear { store.searchContents(query) }
        .onChange(of: query) { _, text in store.searchContents(text) }
    }
}

/// A session whose conversation matched: its title, folder and the passage
/// around the match, with the matched text in bold.
struct ContentHitRow: View {
    @EnvironmentObject var store: SidebarStore
    let hit: SidebarStore.ContentHit
    let query: String
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                FadingText(text: hit.session.title)
                Text(Paths.name(hit.session.folder))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Text(snippet)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.rowPadding)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                .fill(hovering ? Theme.hover : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
        .onHover { hovering = $0 }
        .animation(Theme.hoverFade, value: hovering)
        .onTapGesture { store.open(hit.session) }
        .modifier(TracksHover(session: hit.session))
        .accessibilityAddTraits(.isButton)
        .help(hit.session.title)
    }

    private var snippet: AttributedString {
        var text = AttributedString(hit.snippet)
        if let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].foregroundColor = Theme.text
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }
}
