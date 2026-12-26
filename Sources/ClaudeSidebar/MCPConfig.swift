import AppKit
import Foundation

/// One MCP server as Claude Code or the Claude desktop app has it configured.
struct MCPServer: Identifiable, Hashable, Sendable {
    enum Scope: Hashable, Sendable {
        /// `~/.claude.json` top level: started in every Claude Code session.
        case user
        /// `~/.claude.json` under one project: started only in sessions there.
        case local(project: String)
        /// `claude_desktop_config.json`: the desktop app's chat.
        case desktop
    }

    let name: String
    let scope: Scope
    /// stdio, http or sse.
    let transport: String
    /// The command line, or the URL.
    let summary: String
    /// Text that the server's processes carry in their command line, for counting them.
    let signature: String?
    /// The server's own entry, as `claude mcp add-json` takes it.
    let json: String

    var id: String { "\(scopeKey)|\(name)" }

    var scopeKey: String {
        switch scope {
        case .user: return "user"
        case .local(let project): return "local:\(project)"
        case .desktop: return "desktop"
        }
    }

    var isRemote: Bool { transport == "http" || transport == "sse" }

    var project: String? {
        if case .local(let p) = scope { return p }
        return nil
    }
}

/// Reads the MCP servers from Claude's config files and changes them through
/// the `claude mcp` command, so Claude's own code does the writing.
@MainActor
final class MCPConfigStore: ObservableObject {
    @Published private(set) var servers: [MCPServer] = []
    @Published private(set) var loadError: String?
    /// Servers with a change on its way.
    @Published private(set) var busy: Set<String> = []

    nonisolated static let claudeJSON = URL(fileURLWithPath: "\(Paths.home)/.claude.json")
    nonisolated static let desktopJSON = URL(fileURLWithPath: "\(Paths.home)/Library/Application Support/Claude/claude_desktop_config.json")
    nonisolated static let backups = Paths.stateDir.appendingPathComponent("backups")
    nonisolated static let keptBackups = 10

    func reload() {
        Task.detached(priority: .utility) {
            let result = Self.load()
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let list):
                    if list != self.servers { self.servers = list }
                    self.loadError = nil
                case .failure(let error):
                    self.loadError = error.message
                }
            }
        }
    }

    struct LoadError: Error { let message: String }

    nonisolated static func load() -> Result<[MCPServer], LoadError> {
        var out: [MCPServer] = []
        guard let data = try? Data(contentsOf: claudeJSON),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .failure(LoadError(message: "读不了 ~/.claude.json")) }
        if let user = root["mcpServers"] as? [String: Any] {
            out += servers(user, scope: .user)
        }
        if let projects = root["projects"] as? [String: Any] {
            for (path, value) in projects {
                guard let project = value as? [String: Any], let list = project["mcpServers"] as? [String: Any] else { continue }
                out += servers(list, scope: .local(project: path))
            }
        }
        if let data = try? Data(contentsOf: desktopJSON),
           let desktop = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = desktop["mcpServers"] as? [String: Any] {
            out += servers(list, scope: .desktop)
        }
        return .success(out.sorted { a, b in
            a.name.localizedStandardCompare(b.name) == .orderedAscending || (a.name == b.name && a.scopeKey < b.scopeKey)
        })
    }

    nonisolated static func servers(_ list: [String: Any], scope: MCPServer.Scope) -> [MCPServer] {
        list.compactMap { name, value in
            guard let entry = value as? [String: Any] else { return nil }
            let url = entry["url"] as? String
            let command = entry["command"] as? String
            let args = (entry["args"] as? [Any])?.compactMap { $0 as? String } ?? []
            let transport = (entry["type"] as? String) ?? (url != nil ? "http" : "stdio")
            let summary = url ?? ([command ?? ""] + args).joined(separator: " ")
            let json = (try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return MCPServer(
                name: name, scope: scope, transport: transport, summary: summary,
                signature: url == nil ? signature(command: command, args: args) : nil, json: json
            )
        }
    }

    /// Launchers say nothing about which server runs: `npx -y hevy-mcp` is
    /// found by `hevy-mcp`, `node /path/index.js` by its path. The longest
    /// word left is the most telling one.
    nonisolated static func signature(command: String?, args: [String]) -> String? {
        let launchers: Set<String> = ["npx", "node", "bun", "bunx", "deno", "uv", "uvx", "python", "python3",
                                      "npm", "pnpm", "yarn", "exec", "run", "dlx", "x", "docker"]
        var words = args.filter { !$0.hasPrefix("-") && !launchers.contains($0) }
        if let command, !launchers.contains((command as NSString).lastPathComponent) { words.append(command) }
        return words.filter { $0.count >= 3 }.max { $0.count < $1.count }
    }

    /// The running processes whose command line names this server.
    nonisolated static func usage(of server: MCPServer, in procs: [ProcInfo]) -> ProcUsage {
        guard let signature = server.signature else { return .none }
        var usage = ProcUsage.none
        for p in procs where p.command.contains(signature) && !p.command.hasPrefix("/bin/ps ") {
            usage.add(p)
        }
        return usage
    }

    // MARK: Changes

    enum Change {
        /// From every session to one project's sessions only.
        case moveToProject(String)
        /// From one project to every session.
        case makeGlobal
        case remove
    }

    /// Makes a change and says how it went. Every change backs up
    /// ~/.claude.json first.
    func apply(_ change: Change, to server: MCPServer) async -> (ok: Bool, text: String) {
        busy.insert(server.id)
        defer { busy.remove(server.id) }
        let result = await Task.detached(priority: .userInitiated) { Self.run(change, server) }.value
        reload()
        return result
    }

    nonisolated static func run(_ change: Change, _ server: MCPServer) -> (ok: Bool, text: String) {
        guard server.scope != .desktop else { return (false, "Desktop 聊天的 MCP 要在它的配置文件里改") }
        guard let backup = backUp() else { return (false, "备份 ~/.claude.json 失败，没有改动") }
        let kept = "已备份到 \(backup.lastPathComponent)"
        switch change {
        case .moveToProject(let folder):
            guard server.scope == .user else { return (false, "只有全局的 server 能移到项目里") }
            let add = claude(["mcp", "add-json", "-s", "local", server.name, server.json], in: folder)
            guard add.ok else { return (false, "加到项目失败：\(add.output)") }
            let remove = claude(["mcp", "remove", server.name, "-s", "user"], in: nil)
            guard remove.ok else { return (false, "已加到项目，但没能从全局删掉：\(remove.output)") }
            return (true, "「\(server.name)」现在只在「\(Paths.name(folder))」里启动。\(kept)")
        case .makeGlobal:
            guard let project = server.project else { return (false, "这个 server 已经是全局的") }
            let add = claude(["mcp", "add-json", "-s", "user", server.name, server.json], in: nil)
            guard add.ok else { return (false, "改为全局失败：\(add.output)") }
            let remove = claude(["mcp", "remove", server.name, "-s", "local"], in: project)
            guard remove.ok else { return (false, "已改为全局，但项目里那份没删掉：\(remove.output)") }
            return (true, "「\(server.name)」现在每个会话都会启动。\(kept)")
        case .remove:
            let result = server.project.map { claude(["mcp", "remove", server.name, "-s", "local"], in: $0) }
                ?? claude(["mcp", "remove", server.name, "-s", "user"], in: nil)
            guard result.ok else { return (false, "删除失败：\(result.output)") }
            return (true, "已删除「\(server.name)」。\(kept)")
        }
    }

    /// Copies ~/.claude.json aside, keeping the last few copies.
    nonisolated static func backUp() -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: backups, withIntermediateDirectories: true)
        let stamp = Dates.format(Date()).replacingOccurrences(of: ":", with: "-")
        let target = backups.appendingPathComponent("claude.json-\(stamp)")
        do { try fm.copyItem(at: claudeJSON, to: target) } catch { return nil }
        let all = ((try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("claude.json-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in all.dropFirst(keptBackups) { try? fm.removeItem(at: old) }
        return target
    }

    /// The `claude` command. An app opened from Finder gets no shell PATH, so
    /// look where the installers put it.
    nonisolated static var claudeExecutable: String? {
        let candidates = ["\(Paths.home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                          "\(Paths.home)/.claude/local/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static func claude(_ args: [String], in folder: String?) -> (ok: Bool, output: String) {
        guard let exe = claudeExecutable else { return (false, "找不到 claude 命令") }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: exe)
        task.arguments = args
        if let folder { task.currentDirectoryURL = URL(fileURLWithPath: folder) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ["\(Paths.home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"]
            .joined(separator: ":")
        task.environment = env
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        task.standardInput = FileHandle.nullDevice
        do { try task.run() } catch { return (false, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let output = (String(data: data, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = output.split(separator: "\n").first.map(String.init) ?? output
        return (task.terminationStatus == 0, String(firstLine.prefix(160)))
    }
}
