import SwiftUI

struct ProjectsView: View {
    @EnvironmentObject var store: SidebarStore
    @State private var renamingSection: SidebarSection?
    @State private var newName = ""
    @State private var addingSection = false

    var body: some View {
        let byFolder = store.sessionsByFolder
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "pin")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(45))
                    SectionLabel(text: "已置顶")
                }
                .padding(.horizontal, Theme.rowPadding)
                .frame(height: 28, alignment: .leading)
                if store.pinned.isEmpty {
                    NoteRow(text: "在 Claude 里置顶的会话会显示在这里", leading: 0)
                }
                ForEach(store.pinned) { s in
                    SessionRow(session: s, leading: 0)
                        .transition(.disclosure)
                }
            }
            ForEach(store.sections) { section in
                SectionBlock(
                    section: section,
                    byFolder: byFolder,
                    onRename: { renamingSection = section; newName = section.name },
                    onAdd: { newName = ""; addingSection = true }
                )
            }
            if !store.archivedSessions.isEmpty {
                ArchivedBlock()
            }
        }
        .alert("重命名分区", isPresented: Binding(get: { renamingSection != nil }, set: { if !$0 { renamingSection = nil } })) {
            TextField("名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") { if let s = renamingSection { store.rename(section: s.id, to: newName) } }
        }
        .alert("新分区", isPresented: $addingSection) {
            TextField("名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("添加") { withAnimation(Theme.disclose) { store.addSection(named: newName) } }
        }
    }
}

/// A thin blue line marking where a dragged item will land.
private struct InsertionLine: View {
    var body: some View {
        Capsule().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 6)
    }
}

private struct SectionBlock: View {
    @EnvironmentObject var store: SidebarStore
    let section: SidebarSection
    let byFolder: [String: [Session]]
    let onRename: () -> Void
    let onAdd: () -> Void
    @State private var headerTargeted = false
    @State private var endTargeted = false

    private var isOthers: Bool { section.id == SidebarStore.othersID }
    private var isCollapsed: Bool { store.state.collapsed.contains(section.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !isCollapsed {
                VStack(alignment: .leading, spacing: 0) {
                    if section.folders.isEmpty {
                        NoteRow(text: "把文件夹拖到这里", leading: 0)
                            .dropDestination(for: String.self) { items, _ in drop(items, before: nil) } isTargeted: { endTargeted = $0 }
                    }
                    ForEach(section.folders, id: \.self) { folder in
                        FolderBlock(section: section.id, folder: folder, sessions: byFolder[folder] ?? [])
                    }
                    // A strip after the last folder: dropping here puts a folder last.
                    Color.clear
                        .frame(height: 8)
                        .overlay(alignment: .top) { InsertionLine().opacity(endTargeted ? 1 : 0) }
                        .contentShape(Rectangle())
                        .dropDestination(for: String.self) { items, _ in drop(items, before: nil) } isTargeted: { endTargeted = $0 }
                }
                .transition(.disclosure)
            }
        }
        .clipped()
    }

    private var header: some View {
        RowChrome(isTarget: headerTargeted) { hovering in
            HStack(spacing: 4) {
                SectionLabel(text: section.name, count: isCollapsed ? section.folders.count : nil)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
                    .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                    .opacity(hovering || isCollapsed ? 1 : 0)
                Spacer(minLength: 0)
                if hovering && !isOthers {
                    MoreMenu(help: "分区操作") { sectionMenu }
                        .transition(.opacity)
                }
            }
            .animation(Theme.hoverFade, value: hovering)
        }
        .frame(height: 28)
        .onTapGesture { withAnimation(Theme.disclose) { store.toggleSection(section.id) } }
        .draggable(DragItem.section(section.id)) { dragPreview(section.name, systemImage: "rectangle.stack") }
        .dropDestination(for: String.self) { items, _ in
            drop(items, before: section.folders.first, sectionBefore: section.id)
        } isTargeted: { headerTargeted = $0 }
        .contextMenu { if !isOthers { sectionMenu } }
    }

    @ViewBuilder private var sectionMenu: some View {
        Button("添加文件夹…") { store.addFolder(to: section.id) }
        Button("重命名…", action: onRename)
        Button("新分区…", action: onAdd)
        Divider()
        Button(section.folders.isEmpty ? "删除分区" : "删除分区（文件夹回到其他）", role: .destructive) {
            withAnimation(Theme.disclose) { store.delete(section: section.id) }
        }
    }

    /// Folders land in this section; a dragged section lands before this one.
    private func drop(_ items: [String], before folder: String?, sectionBefore: String? = nil) -> Bool {
        guard let item = items.first, let parsed = DragItem.parse(item) else { return false }
        withAnimation(Theme.disclose) {
            switch parsed.kind {
            case "folder":
                store.move(folder: parsed.value, to: section.id, before: folder)
            case "section":
                store.moveSection(parsed.value, before: isOthers ? nil : (sectionBefore ?? nextSectionID))
            default:
                break
            }
        }
        return true
    }

    private var nextSectionID: String? {
        let ids = store.state.config.sections.map(\.id)
        guard let i = ids.firstIndex(of: section.id), i + 1 < ids.count else { return nil }
        return ids[i + 1]
    }
}

func dragPreview(_ title: String, systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
        .font(.system(size: Theme.fontSize))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
}

private struct FolderBlock: View {
    @EnvironmentObject var store: SidebarStore
    let section: String
    let folder: String
    let sessions: [Session]
    @State private var targeted = false

    private static let previewCount = 5

    var body: some View {
        let isOpen = store.state.expanded.contains(folder)
        let busy = sessions.contains(where: store.isWorking)
        let flagged = sessions.contains(where: store.needsAttention)
        // Side sessions nest under the session that started them; the preview
        // counts whole groups, so a parent never shows without its children.
        let groups = SessionTree.groups(sessions)
        let shown = store.shownCount(folder, preview: Self.previewCount, total: groups.count)
        let visible = groups.prefix(shown).flatMap { $0 }

        VStack(alignment: .leading, spacing: 0) {
            PressableRow(isTarget: false, action: toggle) { hovering in
                HStack(spacing: Theme.iconGap) {
                    FolderIcon(isOpen: isOpen)
                    FadingText(text: Paths.name(folder))
                    if hovering && folder != Paths.noFolder {
                        HStack(spacing: 0) {
                            MoreMenu(help: "文件夹操作") { folderMenu }
                            HoverIconButton(systemName: "square.and.pencil", help: "在 \(Paths.name(folder)) 新建对话") {
                                store.newChat(in: folder)
                            }
                        }
                        .transition(.opacity)
                    } else if busy {
                        ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                    } else if flagged && !isOpen {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6).frame(width: 14)
                    }
                }
                .animation(Theme.hoverFade, value: hovering)
            }
            .overlay(alignment: .top) { InsertionLine().opacity(targeted ? 1 : 0).offset(y: -1) }
            .draggable(DragItem.folder(folder)) { dragPreview(Paths.name(folder), systemImage: "folder") }
            .dropDestination(for: String.self) { items, _ in
                guard let item = items.first, let parsed = DragItem.parse(item), parsed.kind == "folder" else { return false }
                withAnimation(Theme.disclose) {
                    store.move(folder: parsed.value, to: section, before: folder)
                }
                return true
            } isTargeted: { targeted = $0 }
            .contextMenu { folderMenu }
            .help(folder)

            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    if sessions.isEmpty {
                        NoteRow(text: "没有会话")
                    }
                    ForEach(visible) { item in
                        SessionRow(session: item.session, depth: item.depth)
                            .transition(.opacity)
                    }
                    if shown < groups.count {
                        NoteRow(text: "Show more (\(groups.count - shown))") {
                            withAnimation(Theme.disclose) { store.showMore(folder) }
                        }
                    }
                    if shown > Self.previewCount {
                        NoteRow(text: "Show less") {
                            withAnimation(Theme.disclose) { store.showLess(folder) }
                        }
                    }
                }
                .transition(.disclosure)
            }
        }
        .clipped()
    }

    private func toggle() {
        withAnimation(Theme.disclose) { store.toggleFolder(folder) }
    }

    @ViewBuilder private var folderMenu: some View {
        if folder != Paths.noFolder {
            Button("新建对话") { store.newChat(in: folder) }
            Button("在 Finder 中打开") { store.revealFolder(folder) }
            Divider()
            Menu("移到分区") {
                ForEach(store.state.config.sections.filter { $0.id != section }) { target in
                    Button(target.name) {
                        withAnimation(Theme.disclose) { store.move(folder: folder, to: target.id, before: nil) }
                    }
                }
            }
            if section != SidebarStore.othersID {
                Button("移出分区") {
                    withAnimation(Theme.disclose) { store.move(folder: folder, to: SidebarStore.othersID, before: nil) }
                }
            }
        }
    }
}

/// Sessions with no project folder: one row pinned under the list. Clicking it
/// opens `NoFolderDropUp`, a glass card floating over the bottom of the list.
struct NoFolderFooter: View {
    @EnvironmentObject var store: SidebarStore

    var body: some View {
        let sessions = store.sessionsByFolder[Paths.noFolder] ?? []
        let isOpen = store.isNoFolderOpen
        let busy = sessions.contains(where: store.isWorking)
        let flagged = sessions.contains(where: store.needsAttention)

        if !sessions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                PressableRow(isSelected: isOpen, action: { store.toggleNoFolder() }) { _ in
                    HStack(spacing: Theme.iconGap) {
                        Image(systemName: "tray")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.icon)
                            .frame(width: Theme.iconWidth)
                        FadingText(text: "No folder")
                        Text("\(sessions.count)")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.tertiary)
                        if busy {
                            ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                        } else if flagged && !isOpen {
                            Circle().fill(Color.accentColor).frame(width: 6, height: 6).frame(width: 14)
                        }
                        Image(systemName: "chevron.up")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }
}

/// The No folder sessions in a glass card over the list: the latest three,
/// and five more with each "Show more". A clear edge and shadow set it apart.
struct NoFolderDropUp: View {
    @EnvironmentObject var store: SidebarStore

    private static let maxListHeight: CGFloat = 280
    private static let previewCount = 3

    var body: some View {
        let sessions = store.sessionsByFolder[Paths.noFolder] ?? []
        let shown = store.shownCount(Paths.noFolder, preview: Self.previewCount, total: sessions.count)
        let visible = Array(sessions.prefix(shown))
        let hasMore = shown < sessions.count
        let hasLess = shown > Self.previewCount
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let height = min(Self.maxListHeight, CGFloat(visible.count + (hasMore ? 1 : 0) + (hasLess ? 1 : 0)) * Theme.rowHeight + 8)

        let card = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visible) { s in SessionRow(session: s, leading: 0) }
                if hasMore {
                    NoteRow(text: "Show more (\(sessions.count - shown))", leading: 0) {
                        withAnimation(Theme.disclose) { store.showMore(Paths.noFolder) }
                    }
                }
                if hasLess {
                    NoteRow(text: "Show less", leading: 0) {
                        withAnimation(Theme.disclose) { store.showLess(Paths.noFolder) }
                    }
                }
            }
            .padding(4)
        }
        .scrollIndicators(.never)
        .frame(height: height)
        .background(Theme.background.opacity(GlassPanel.veil))
        .clipShape(shape)

        Group {
            if #available(macOS 26.0, *) {
                card.glassEffect(.regular, in: shape)
            } else {
                card.background(.regularMaterial, in: shape)
            }
        }
        .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }
}

/// Sessions archived in this sidebar, folded away at the end of the list.
private struct ArchivedBlock: View {
    @EnvironmentObject var store: SidebarStore
    private static let key = "__archived"

    var body: some View {
        let isOpen = store.state.expanded.contains(Self.key)
        VStack(alignment: .leading, spacing: 0) {
            RowChrome { hovering in
                HStack(spacing: 5) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                    SectionLabel(text: "已归档", count: store.archivedSessions.count)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                        .opacity(hovering || !isOpen ? 1 : 0)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 28)
            .onTapGesture { withAnimation(Theme.disclose) { store.toggleFolder(Self.key) } }
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.archivedSessions) { s in ArchivedRow(session: s) }
                }
                .transition(.disclosure)
            }
        }
    }
}

private struct ArchivedRow: View {
    @EnvironmentObject var store: SidebarStore
    let session: Session

    var body: some View {
        PressableRow(leading: 0, action: { store.open(session) }) { hovering in
            HStack(spacing: 6) {
                FadingText(text: session.title, color: Theme.secondary)
                if hovering {
                    HoverIconButton(systemName: "arrow.uturn.backward", help: "恢复") { store.restore(session) }
                        .transition(.opacity)
                } else {
                    Text(Paths.name(session.folder))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
            }
            .animation(Theme.hoverFade, value: hovering)
        }
        .contextMenu { Button("恢复") { store.restore(session) } }
        .help(session.title)
    }
}
