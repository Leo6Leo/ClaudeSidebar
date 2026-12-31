import Foundation

/// One Claude Code session, as the codex-sidebar mod reports it.
struct Session: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    let cwd: String
    var isRunning: Bool
    var lastActivityAt: String
    let link: String?
    var pinned: Bool?
    /// The session this one was started from, for a side session.
    var startedBy: String?
    /// Claude holds a Claude Code process for it, idle or working (bridge schema 4+).
    var live: Bool?
    /// That process's id.
    var pid: Int?

    var lastActivity: Date { Dates.parse(lastActivityAt) ?? .distantPast }
    var isPinned: Bool { pinned == true }
    var folder: String { Paths.folderKey(cwd) }
}

struct SidebarSection: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var folders: [String]
}

struct SidebarConfig: Codable, Hashable {
    var sections: [SidebarSection]
}

struct CommandResult: Codable {
    let ok: Bool
    let text: String
    let at: String
    /// An archive waiting on approval, shown in session `askedIn`.
    var pending: Bool?
    var askedIn: String?
}

/// The file the mod writes on every refresh.
struct Bridge: Codable {
    let version: Int
    /// Which copy of the mod wrote it; older copies leave it out (schema 1).
    let schema: Int?
    let updatedAt: String
    let sessions: [Session]
    let config: SidebarConfig?
    let seen: [String: String]?
    let commandResults: [String: CommandResult]?
    /// Folders Claude knows with no recent session: recent projects and presets.
    let folders: [String]?
}

/// A session's own word that its turn just started or ended, written the
/// moment it happens and so ahead of the bridge.
struct TurnReport: Codable {
    let id: String
    let isRunning: Bool
    let at: String
}

/// A request the mod carries out with Claude's own session tools.
struct SessionCommand: Codable {
    enum Action: String, Codable { case archive, rename, pin }
    let id: String
    let action: Action
    let sessionId: String
    var title: String?
    var pinned: Bool?
    let at: String
}

struct CommandFile: Codable {
    var commands: [SessionCommand]
}

/// What this app keeps between launches.
struct SavedState: Codable {
    var config: SidebarConfig
    var collapsed: Set<String> = []
    var expanded: Set<String> = []
    /// How many times "Show more" was pressed in each folder.
    var morePages: [String: Int] = [:]
    var seen: [String: String] = [:]
    var unread: Set<String> = []
    var firstLaunch: String = Dates.format(Date())
    var floatOnTop: Bool = false
    var adoptedConfig: Bool = false
    var lastOpened: String?
    var docked: Bool = true
    var dockWidth: CGFloat = 290
    /// Sessions pinned in this sidebar, newest pin last.
    var pinnedIDs: [String] = []
    /// Sessions archived in this sidebar only (Claude keeps them), with when.
    var archived: [String: String] = [:]
    /// When each session last finished a turn the sidebar watched run. Only a
    /// finish after the session was last looked at asks for attention, so an
    /// activity time Claude moves for other reasons does not.
    var finishedAt: [String: String] = [:]
    /// Sessions parked under Activity's 待处理 while being reviewed, oldest
    /// first. Only the user moves them in and out.
    var pendingReview: [String] = []

    init(config: SidebarConfig) { self.config = config }

    // Keys an older state file lacks fall back to their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        config = try c.decode(SidebarConfig.self, forKey: .config)
        collapsed = try c.decodeIfPresent(Set<String>.self, forKey: .collapsed) ?? []
        expanded = try c.decodeIfPresent(Set<String>.self, forKey: .expanded) ?? []
        morePages = try c.decodeIfPresent([String: Int].self, forKey: .morePages) ?? [:]
        seen = try c.decodeIfPresent([String: String].self, forKey: .seen) ?? [:]
        unread = try c.decodeIfPresent(Set<String>.self, forKey: .unread) ?? []
        firstLaunch = try c.decodeIfPresent(String.self, forKey: .firstLaunch) ?? Dates.format(Date())
        floatOnTop = try c.decodeIfPresent(Bool.self, forKey: .floatOnTop) ?? false
        adoptedConfig = try c.decodeIfPresent(Bool.self, forKey: .adoptedConfig) ?? false
        lastOpened = try c.decodeIfPresent(String.self, forKey: .lastOpened)
        docked = try c.decodeIfPresent(Bool.self, forKey: .docked) ?? true
        dockWidth = try c.decodeIfPresent(CGFloat.self, forKey: .dockWidth) ?? 290
        pinnedIDs = try c.decodeIfPresent([String].self, forKey: .pinnedIDs) ?? []
        archived = try c.decodeIfPresent([String: String].self, forKey: .archived) ?? [:]
        finishedAt = try c.decodeIfPresent([String: String].self, forKey: .finishedAt) ?? [:]
        pendingReview = try c.decodeIfPresent([String].self, forKey: .pendingReview) ?? []
    }
}

enum Dates {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    /// Parsing ISO dates is slow and the same stamps come up on every sort and
    /// redraw, so each one is parsed once.
    nonisolated(unsafe) private static var cache: [String: Date] = [:]

    static func parse(_ s: String) -> Date? {
        if let hit = cache[s] { return hit }
        guard let date = fractional.date(from: s) ?? plain.date(from: s) else { return nil }
        if cache.count > 5000 { cache.removeAll(keepingCapacity: true) }
        cache[s] = date
        return date
    }

    static func format(_ d: Date) -> String { fractional.string(from: d) }

    static func ago(_ d: Date, now: Date = Date()) -> String {
        let min = Int(now.timeIntervalSince(d) / 60)
        if min < 1 { return "now" }
        if min < 60 { return "\(min)m" }
        let hr = min / 60
        if hr < 24 { return "\(hr)h" }
        let day = hr / 24
        if day < 7 { return "\(day)d" }
        return "\(day / 7)w"
    }
}

/// The mod's answer to a search of conversation contents.
struct ContentSearchAnswer: Decodable {
    struct Hit: Decodable {
        let sessionId: String
        let snippet: String
    }
    let id: String
    let hits: [Hit]
    let error: String?
}

/// What the mod reads from Claude's window layout.
struct Focus: Decodable {
    var focused: String?
    var tab: String?
    var updatedAt: String
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let bridge = URL(fileURLWithPath: "\(home)/.claude/mods/codex-sidebar-bridge.json")
    static let mods = "\(home)/.claude/mods"
    /// Where each session reports its turns, one `TurnReport` file each.
    static let live = "\(mods)/codex-sidebar-live"
    static let commands = URL(fileURLWithPath: "\(home)/.claude/mods/codex-sidebar-commands.json")
    static let results = URL(fileURLWithPath: "\(home)/.claude/mods/codex-sidebar-results.json")
    /// The session Claude's window shows focused, written by the mod each second.
    static let focus = URL(fileURLWithPath: "\(home)/.claude/mods/codex-sidebar-focus.json")
    /// A search of conversation contents for the mod to run, and its answer.
    static let search = URL(fileURLWithPath: "\(home)/.claude/mods/codex-sidebar-search.json")
    static let searchResults = URL(fileURLWithPath: "\(home)/.claude/mods/codex-sidebar-search-results.json")
    static let stateDir = URL(fileURLWithPath: "\(home)/Library/Application Support/ClaudeSidebar")
    static let state = stateDir.appendingPathComponent("state.json")

    /// Sessions in the app's throwaway folders are shown together as "No folder".
    static let scratchMarker = "/scratch-workspaces/"
    static let noFolder = "(No folder)"

    /// Claude puts a session's own worktree inside its project at this path.
    static let worktreeMarker = "/.claude/worktrees/"

    static func folderKey(_ cwd: String) -> String {
        if cwd.contains(scratchMarker) { return noFolder }
        // A worktree session belongs with the project it was cut from.
        if let range = cwd.range(of: worktreeMarker) { return String(cwd[..<range.lowerBound]) }
        return cwd
    }

    static func name(_ folder: String) -> String {
        folder == noFolder ? "No folder" : (folder as NSString).lastPathComponent
    }
}

/// A session in a folder's list, with how deep it sits under the sessions
/// that started it.
struct NestedSession: Identifiable {
    let session: Session
    let depth: Int
    var id: String { session.id }
}

enum SessionTree {
    /// Orders `list` (newest first) as top-level sessions, each followed by
    /// the side sessions it started, nested up to `maxDepth`. A side session
    /// whose starter is not in `list` stands at the top level. Each group is
    /// one entry of the result's outer array, so a preview can cut by group.
    static func groups(_ list: [Session], maxDepth: Int = 3) -> [[NestedSession]] {
        let ids = Set(list.map(\.id))
        var children: [String: [Session]] = [:]
        for s in list {
            if let parent = s.startedBy, ids.contains(parent), parent != s.id {
                children[parent, default: []].append(s)
            }
        }
        func walk(_ s: Session, _ depth: Int, _ seen: inout Set<String>) -> [NestedSession] {
            guard seen.insert(s.id).inserted else { return [] }
            var out = [NestedSession(session: s, depth: depth)]
            for child in children[s.id] ?? [] {
                out += walk(child, min(depth + 1, maxDepth), &seen)
            }
            return out
        }
        var seen = Set<String>()
        return list
            .filter { s in !(s.startedBy.map { ids.contains($0) && $0 != s.id } ?? false) }
            .map { walk($0, 0, &seen) }
    }
}
