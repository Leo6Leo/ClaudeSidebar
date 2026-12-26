import AppKit
import SwiftUI

/// The MCP page: every server Claude starts, where it is configured, and how
/// many processes and how much memory it holds right now.
struct MCPView: View {
    @EnvironmentObject var store: SidebarStore
    @ObservedObject var mcp: MCPConfigStore

    var body: some View {
        let servers = mcp.servers
        let usage = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, MCPConfigStore.usage(of: $0, in: store.procs)) })
        let user = servers.filter { $0.scope == .user }
        let local = servers.filter { $0.project != nil }
        let desktop = servers.filter { $0.scope == .desktop }
        let total = Self.total(servers, usage)

        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("全局的 server 在每个 Claude Code 会话里都会启动一份。改动只对之后新开的会话生效，旧会话归档或重启后才释放。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if total.count > 0 {
                    Text("本机 MCP 进程：\(total.count) 个 · \(Bytes.format(kb: total.rssKB))")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.text)
                }
                if let error = mcp.loadError {
                    Text(error).font(.system(size: 12)).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, Theme.rowPadding)

            group("全局 · 每个会话都启动", user, usage: usage, empty: "没有全局的 server")
            group("只在项目里", local, usage: usage, empty: "没有")
            if !desktop.isEmpty {
                group("Claude Desktop 聊天", desktop, usage: usage, empty: "")
            }
        }
    }

    /// Several entries can run the same command; those processes count once.
    static func total(_ servers: [MCPServer], _ usage: [String: ProcUsage]) -> ProcUsage {
        var bySignature: [String: ProcUsage] = [:]
        for s in servers { if let sig = s.signature { bySignature[sig] = usage[s.id] } }
        return bySignature.values.reduce(ProcUsage.none, +)
    }

    private func group(_ title: String, _ list: [MCPServer], usage: [String: ProcUsage], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionLabel(text: title, count: list.count)
                Spacer()
            }
            .padding(.horizontal, Theme.rowPadding)
            .frame(height: 28)
            if list.isEmpty { NoteRow(text: empty, leading: 0) }
            ForEach(list) { server in
                MCPRow(mcp: mcp, server: server, usage: usage[server.id] ?? .none)
            }
        }
    }
}

struct MCPRow: View {
    @EnvironmentObject var store: SidebarStore
    @ObservedObject var mcp: MCPConfigStore
    let server: MCPServer
    let usage: ProcUsage

    var body: some View {
        PressableRow(action: { store.show(server.summary, duration: 5) }) { hovering in
            HStack(spacing: 6) {
                Image(systemName: server.isRemote ? "globe" : "server.rack")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.icon)
                    .frame(width: Theme.iconWidth)
                FadingText(text: server.name)
                if let project = server.project {
                    Text(Paths.name(project))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                Spacer(minLength: 4)
                if mcp.busy.contains(server.id) {
                    ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                } else if hovering && server.scope != .desktop {
                    MoreMenu(help: "更多") { menu }
                        .transition(.opacity)
                } else {
                    Text(usageText)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(usage.count > 0 ? Theme.secondary : Theme.tertiary)
                        .fixedSize()
                }
            }
            .animation(Theme.hoverFade, value: hovering)
        }
        .contextMenu { menu }
        .help(server.summary)
    }

    private var usageText: String {
        if server.isRemote { return "远程" }
        if usage.count == 0 { return "未运行" }
        return "\(usage.count) 个 · \(Bytes.format(kb: usage.rssKB))"
    }

    @ViewBuilder private var menu: some View {
        switch server.scope {
        case .user:
            Button("只在某个项目里启动…") { moveToProject() }
            Divider()
            Button("从全局删除…") { remove() }
        case .local(let project):
            Button("在 Finder 中显示「\(Paths.name(project))」") { store.revealFolder(project) }
            Button("改为全局（每个会话都启动）…") { makeGlobal() }
            Divider()
            Button("从这个项目删除…") { remove() }
        case .desktop:
            Button("在 Finder 中显示配置文件") {
                NSWorkspace.shared.activateFileViewerSelecting([MCPConfigStore.desktopJSON])
            }
        }
    }

    private func moveToProject() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.prompt = "选择"
        picker.message = "「\(server.name)」只在这个文件夹里的会话中启动"
        picker.directoryURL = URL(fileURLWithPath: "\(Paths.home)/Documents")
        NSApp.activate()
        guard picker.runModal() == .OK, let folder = picker.url?.path else { return }
        guard confirm(
            "把「\(server.name)」移到「\(Paths.name(folder))」？",
            "之后只有在这个文件夹里开的会话才会启动它，其他会话不再启动。会先备份 ~/.claude.json。",
            action: "移过去"
        ) else { return }
        run(.moveToProject(folder))
    }

    private func makeGlobal() {
        guard confirm(
            "让「\(server.name)」在每个会话里都启动？",
            "会把它从这个项目挪到全局。会先备份 ~/.claude.json。",
            action: "改为全局"
        ) else { return }
        run(.makeGlobal)
    }

    private func remove() {
        let where_ = server.project.map { "「\(Paths.name($0))」" } ?? "全局配置"
        guard confirm(
            "从\(where_)删除「\(server.name)」？",
            "它的配置会被删掉（包括里面的环境变量）。删之前会备份 ~/.claude.json，可以从备份里找回。",
            action: "删除", destructive: true
        ) else { return }
        run(.remove)
    }

    private func run(_ change: MCPConfigStore.Change) {
        let server = server
        Task { @MainActor in
            let result = await mcp.apply(change, to: server)
            store.show(result.text, isError: !result.ok, duration: result.ok ? 5 : 8)
        }
    }

    private func confirm(_ title: String, _ detail: String, action: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let button = alert.addButton(withTitle: action)
        if destructive { button.hasDestructiveAction = true }
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
