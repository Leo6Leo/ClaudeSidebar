import AppKit
import Foundation
import SwiftUI

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
    var actionTitle: String?
    var action: (() -> Void)?

    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

@MainActor
final class SidebarStore: ObservableObject {
    static let othersID = "__others"
    static let recentWindow: TimeInterval = 30 * 60

    @Published private(set) var sessions: [Session] = [] {
        // Grouped once per change; every folder row reads it on each redraw.
        didSet { regroup() }
    }
    private(set) var sessionsByFolder: [String: [Session]] = [:]

    private func regroup() {
        sessionsByFolder = Dictionary(grouping: sessions, by: \.folder).mapValues(sortedByActivity)
    }

    /// Where a session sits in a list. A working session's activity time moves
    /// every few seconds, so it keeps the time it started working instead, and
    /// a stopped one the time its last watched turn finished: lists then stay
    /// put while things run, and Claude bumping an old session's time (a PR
    /// update) does not lift it either.
    func sortDate(_ s: Session) -> Date {
        workingSince[s.id] ?? state.finishedAt[s.id].flatMap(Dates.parse) ?? s.lastActivity
    }

    func sortedByActivity(_ list: [Session]) -> [Session] {
        list.sorted { a, b in
            let x = sortDate(a), y = sortDate(b)
            return x != y ? x > y : a.id < b.id
        }
    }
    @Published private(set) var bridgeUpdatedAt: Date?
    @Published private(set) var loadError: String?
    @Published var state: SavedState
    @Published var now = Date()
    @Published var toast: Toast?
    @Published var renaming: Session?
    @Published var isSearching = false
    @Published private(set) var showingActivity = false

    /// The panel, so a shortcut can hand it the keyboard for typing a search.
    weak var panel: NSPanel?

    /// The session row under the pointer; read on a right-click, never drawn.
    var hoveredSession: Session?
    /// The sidebar's own right-click menu, where it opened in window points
    /// from the top left. Drawn by the sidebar rather than AppKit, because an
    /// AppKit menu takes a plain letter as type-to-select, not as a shortcut.
    @Published private(set) var rowMenu: (session: Session, point: CGPoint)?

    func showRowMenu(_ session: Session, at point: CGPoint) {
        rowMenu = (session, point)
        // Typing A must reach the menu, so the panel takes the keyboard while it shows.
        panel?.makeKey()
    }

    func closeRowMenu() {
        guard rowMenu != nil else { return }
        rowMenu = nil
        // A rename dialog or the search box keeps the keyboard; otherwise it goes back to Claude.
        if renaming == nil && !isSearching { returnKeyboardToClaude() }
    }

    /// Activity and Projects swap with a short fade: it is a change of page,
    /// not something to watch unfold.
    func setActivity(_ on: Bool) {
        withAnimation(.easeOut(duration: 0.12)) {
            showingActivity = on
            if on {
                isSearching = false
                showingMCP = false
            }
        }
    }

    /// The MCP page: which servers start in every session, and what they hold now.
    @Published private(set) var showingMCP = false

    func setMCP(_ on: Bool) {
        withAnimation(.easeOut(duration: 0.12)) {
            showingMCP = on
            if on {
                isSearching = false
                showingActivity = false
            }
        }
        if on {
            mcp.reload()
            scanProcesses()
        }
    }

    let mcp = MCPConfigStore()

    /// After typing in the sidebar, hand the keyboard back to Claude's window.
    func returnKeyboardToClaude() {
        NSRunningApplication.runningApplications(withBundleIdentifier: Dock.claudeBundleID).first?.activate()
    }

    func startSearch() {
        withAnimation(.easeOut(duration: 0.12)) {
            showingActivity = false
            showingMCP = false
            isSearching = true
        }
        // The panel never activates the app; becoming key is enough to type.
        panel?.makeKeyAndOrderFront(nil)
    }

    /// Changes sent to the mod but not yet reflected in the bridge.
    private var pendingArchive: Set<String> = []
    private var pendingTitles: [String: String] = [:]
    private var pendingPins: [String: Bool] = [:]
    private var sentCommands: [String: SessionCommand] = [:]
    private var announcedPending: Set<String> = []
    private var bestSchema = 0
    private var bestSchemaAt = Date.distantPast

    private var rawSessions: [Session] = []
    /// The bridge's own list, before `turnReports` are laid over it.
    private var bridgeSessions: [Session] = []
    /// Each session's latest word on its own turn, until a list made
    /// `reportLead` after it has caught up.
    private var turnReports: [String: (running: Bool, at: Date)] = [:]
    static let reportLead: TimeInterval = 3
    private var folderWatch: FolderWatch?
    private var lastReload = Date.distantPast
    private var lastFinish = Date.distantPast
    /// Each session's running flag and activity time at the last look.
    private var lastLook: [String: (running: Bool, activity: Date)] = [:]
    /// When a stopped session's activity last moved: sub-agents and background
    /// tasks keep working after the turn while Claude reports it stopped.
    private var quietMoves: [String: Date] = [:]
    /// Sessions working now: running a turn, a sub-agent, or a background
    /// job right after a turn. Held a few seconds past the last sign of work so
    /// one odd reading does not move a row between sections.
    @Published private(set) var working: Set<String> = [] {
        didSet { regroup() }
    }
    private var workingSince: [String: Date] = [:]
    private var lastWorkingAt: [String: Date] = [:]
    /// Turns just seen finishing, until a scan started after that has said
    /// whether background work is left; if none is, the settle time is skipped.
    private var justFinished: Set<String> = []
    static let backgroundWindow: TimeInterval = 45
    static let workingSettle: TimeInterval = 8
    /// Activity moving after a turn counts as background work only this soon
    /// after the turn; later moves are Claude touching an idle session.
    static let afterTurnWindow: TimeInterval = 20 * 60
    /// Sessions with a background sub-agent still at work.
    @Published private(set) var agentBusy: Set<String> = []
    private var agentsRunning: [AgentWatch.Running: Bool] = [:]
    /// Those of them with a sub-agent at work, not only background commands.
    @Published private(set) var subagentBusy: Set<String> = []
    private var agentTimer: Timer?
    private let agentWatch = AgentWatch()
    @Published private(set) var knownFolders: [String] = []
    /// Sessions archived in this sidebar, newest first.
    @Published private(set) var archivedSessions: [Session] = []
    private var timer: Timer?
    private var focusTimer: Timer?
    /// The session open in Claude's window, highlighted in the list; nil while
    /// Claude shows something else.
    @Published private(set) var currentSessionID: String?
    /// A session just opened from here wins over the focus file until the file
    /// has had time to catch up, so the highlight does not jump back.
    private var openedAt = Date.distantPast
    private var lastBridgeStamp = ""
    private var hasState: Bool

    init() {
        if let data = try? Data(contentsOf: Paths.state),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
            hasState = true
        } else {
            state = SavedState(config: SidebarConfig(sections: []))
            hasState = false
        }
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        folderWatch = FolderWatch(path: Paths.mods) { [weak self] paths in
            MainActor.assumeIsolated { self?.filesChanged(paths) }
        }
        currentSessionID = state.lastOpened
        readFocus()
        focusTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readFocus() }
        }
        scanAgents()
        agentTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickAgents() }
        }
        scanProcesses()
        procTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickProcesses() }
        }
    }

    // MARK: Memory

    /// Each live session's process with everything under it, from the last scan.
    @Published private(set) var sessionUsage: [String: ProcUsage] = [:]
    /// Every process at the last scan, for the MCP page.
    @Published private(set) var procs: [ProcInfo] = []
    private var procTimer: Timer?
    private var lastProcScan = Date.distantPast
    private var scanningProcs = false
    /// How often to look while only Activity needs it, and while the MCP page shows.
    static let procScanSlow: TimeInterval = 30
    static let procScanFast: TimeInterval = 5

    private func tickProcesses() {
        let every = showingMCP ? Self.procScanFast : Self.procScanSlow
        if Date().timeIntervalSince(lastProcScan) >= every { scanProcesses() }
    }

    func scanProcesses() {
        guard !scanningProcs else { return }
        scanningProcs = true
        lastProcScan = Date()
        Task.detached(priority: .utility) {
            let snapshot = ProcessScan.snapshot()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.scanningProcs = false
                self.procs = snapshot
                self.updateSessionUsage()
            }
        }
    }

    private func updateSessionUsage() {
        // A pid is only trusted while the process there is a Claude Code one;
        // after a reboot the number may belong to anything.
        let claude = Set(procs.filter { Self.isClaudeCode($0.command) }.map(\.pid))
        var byPID: [Int: String] = [:]
        for s in rawSessions where s.live == true {
            if let pid = s.pid, claude.contains(pid) { byPID[pid] = s.id }
        }
        let tree = ProcessScan.treeUsage(roots: Set(byPID.keys), in: procs)
        var next: [String: ProcUsage] = [:]
        for (pid, usage) in tree { if let id = byPID[pid] { next[id] = usage } }
        if next != sessionUsage { sessionUsage = next }
    }

    /// The path can hold spaces ("Application Support"), so look for the
    /// executable's name rather than splitting off the first word.
    static func isClaudeCode(_ command: String) -> Bool {
        command.contains("/MacOS/claude") || command.contains("/bin/claude") || command.hasPrefix("claude")
            || command.contains("/claude ") || command.hasSuffix("/claude")
    }

    /// Idle this long and still holding a process: worth archiving.
    static let lingerAfter: TimeInterval = 24 * 3600

    /// Nothing happening for a day, nothing to read, yet Claude still keeps its
    /// process (and that process's MCP servers) running.
    func isLingering(_ s: Session) -> Bool {
        s.live == true && !isWorking(s) && !needsAttention(s) && !isPendingReview(s)
            && now.timeIntervalSince(sortDate(s)) >= Self.lingerAfter
    }

    /// Lingering sessions, the most memory first.
    var lingering: [Session] {
        sessions.filter(isLingering).sorted { a, b in
            let x = sessionUsage[a.id]?.rssKB ?? 0, y = sessionUsage[b.id]?.rssKB ?? 0
            return x != y ? x > y : sortDate(a) < sortDate(b)
        }
    }

    var lingeringUsage: ProcUsage {
        lingering.reduce(.none) { $0 + (sessionUsage[$1.id] ?? .none) }
    }

    /// Archiving stays in Claude, which asks the person itself: open the
    /// session there. The group's caption says where the command is, so no
    /// toast covers the list.
    func openToArchive(_ s: Session) {
        open(s)
    }

    private func readFocus() {
        guard Date().timeIntervalSince(openedAt) > 2.5,
              let data = try? Data(contentsOf: Paths.focus),
              let focus = try? JSONDecoder().decode(Focus.self, from: data),
              let at = Dates.parse(focus.updatedAt),
              // An old file means no session with the mod is running to report.
              Date().timeIntervalSince(at) < 10
        else { return }
        if focus.focused != currentSessionID { currentSessionID = focus.focused }
    }

    // MARK: Loading

    /// Files say when they change, so with nothing working this does next to
    /// nothing; a reload every half minute covers a change that went unheard.
    private func tick() {
        if !working.isEmpty || !quietMoves.isEmpty { updateWorking() }
        if loadError != nil || !sentCommands.isEmpty || Date().timeIntervalSince(lastReload) > 30 { reload() }
    }

    /// Background work only outlives a turn, so look while something works and
    /// for a little after a turn ends.
    private func tickAgents() {
        if !working.isEmpty || !agentBusy.isEmpty || Date().timeIntervalSince(lastFinish) < 30 { scanAgents() }
    }

    private func filesChanged(_ paths: [String]) {
        var reported = false
        for path in Set(paths) where path.hasPrefix(Paths.live + "/") {
            // Gone again, or half written: another change follows that one.
            guard let data = FileManager.default.contents(atPath: path),
                  let report = try? JSONDecoder().decode(TurnReport.self, from: data),
                  let at = Dates.parse(report.at), at > turnReports[report.id]?.at ?? .distantPast
            else { continue }
            turnReports[report.id] = (report.isRunning, at)
            reported = true
        }
        if reported { takeSessions() }
        if paths.contains(where: { $0 == Paths.bridge.path || $0 == Paths.results.path }) { reload() }
    }

    /// Lays the turn reports over the bridge's list and shows the result.
    private func takeSessions() {
        let listed = bridgeUpdatedAt ?? .distantPast
        turnReports = turnReports.filter { listed < $0.value.at.addingTimeInterval(Self.reportLead) }
        rawSessions = bridgeSessions.map { s in
            guard let report = turnReports[s.id] else { return s }
            var s = s
            s.isRunning = report.running
            if report.at > s.lastActivity { s.lastActivityAt = Dates.format(report.at) }
            return s
        }
        watchTurns(rawSessions)
        applyPending()
    }

    func reload() {
        lastReload = Date()
        // "3m ago" labels only need minutes; refreshing the clock on every
        // reload would redraw the whole list every second and a half.
        if Date().timeIntervalSince(now) > 30 { now = Date() }
        updateWorking()
        guard let data = try? Data(contentsOf: Paths.bridge) else {
            loadError = "还没有数据：打开任意一个 Claude 会话后会自动出现"
            return
        }
        // The mod may be mid-write; keep the last good list until the file parses.
        guard let bridge = try? JSONDecoder().decode(Bridge.self, from: data) else { return }
        // Several sessions write this file. One still on an older copy of the mod
        // would flip the list back and forth, so trust the newest copy while it
        // keeps writing.
        let schema = bridge.schema ?? 1
        if schema < bestSchema, Date().timeIntervalSince(bestSchemaAt) < 30 { return }
        if schema >= bestSchema {
            bestSchema = schema
            bestSchemaAt = Date()
        }
        loadError = nil
        bridgeUpdatedAt = Dates.parse(bridge.updatedAt)
        if !sentCommands.isEmpty {
            // Results come in a file of their own, which older copies of the mod never overwrite.
            let fromFile = (try? Data(contentsOf: Paths.results))
                .flatMap { try? JSONDecoder().decode([String: CommandResult].self, from: $0) } ?? [:]
            settleCommands(fromFile.merging(bridge.commandResults ?? [:]) { a, _ in a })
        }
        guard bridge.updatedAt != lastBridgeStamp else { return }
        lastBridgeStamp = bridge.updatedAt
        bridgeSessions = bridge.sessions
        takeSessions()
        updateSessionUsage()
        matchAgents()
        if let folders = bridge.folders, !folders.isEmpty, folders != knownFolders {
            knownFolders = folders.filter { !$0.contains(Paths.scratchMarker) }
        }
        if !hasState {
            state.seen = bridge.seen ?? [:]
            hasState = true
            save()
        }
        // Start from the sections the mod already has, once it reports some.
        if !state.adoptedConfig, let config = bridge.config, !config.sections.isEmpty {
            state.config = config
            state.adoptedConfig = true
            save()
        }
        mergeSeen(bridge.seen ?? [:])
        checkNewChatLanding()
        applyPending()
    }

    /// The bridge's list with what is still on its way applied on top.
    private func applyPending() {
        let ids = Set(rawSessions.map(\.id))
        pendingArchive.formIntersection(ids)
        for (id, title) in pendingTitles where rawSessions.first(where: { $0.id == id })?.title == title {
            pendingTitles[id] = nil
        }
        for (id, pin) in pendingPins where rawSessions.first(where: { $0.id == id })?.isPinned == pin {
            pendingPins[id] = nil
        }
        // Archived here: hidden until the session runs again after that. A
        // running turn counts, not Claude bumping its time for other reasons.
        var unarchived = false
        for (id, stamp) in state.archived {
            guard let s = rawSessions.first(where: { $0.id == id }), let at = Dates.parse(stamp) else { continue }
            let ranSince = s.isRunning || (state.finishedAt[id].flatMap(Dates.parse).map { $0 > at } ?? false)
            if ranSince && s.lastActivity > at.addingTimeInterval(5) {
                state.archived[id] = nil
                unarchived = true
            }
        }
        if unarchived { save() }
        let hidden = rawSessions.filter { state.archived[$0.id] != nil }.sorted { $0.lastActivity > $1.lastActivity }
        if hidden.map(\.id) != archivedSessions.map(\.id) { archivedSessions = hidden }
        let next = rawSessions
            .filter { !pendingArchive.contains($0.id) && state.archived[$0.id] == nil }
            .map { s -> Session in
                var s = s
                if let title = pendingTitles[s.id] { s.title = title }
                if let pin = pendingPins[s.id] { s.pinned = pin }
                return s
            }
        // Several sessions write the list, each in its own order (each lists
        // itself last). A fixed order keeps a mere reshuffle from redrawing and
        // re-animating everything; every view sorts for itself.
        let sorted = next.sorted { $0.id < $1.id }
        if sorted != sessions { sessions = sorted }
    }

    private func settleCommands(_ results: [String: CommandResult]) {
        for (id, command) in sentCommands {
            guard let result = results[id] else {
                // No answer in time: undo what the list shows. An archive waits
                // on the person approving it in Claude, so it gets longer.
                let limit: TimeInterval = command.action == .archive ? 180 : 20
                if let at = Dates.parse(command.at), Date().timeIntervalSince(at) > limit {
                    sentCommands[id] = nil
                    revert(command)
                    show(command.action == .archive
                        ? "归档没有被确认：Claude 里的确认框可能在另一个会话中"
                        : "没有会话执行这个操作：新开一个 Claude 会话后再试", isError: true)
                }
                continue
            }
            if result.pending == true {
                // Waiting on approval: point at the session that shows the dialog, once.
                if !announcedPending.contains(id), let asked = result.askedIn {
                    announcedPending.insert(id)
                    let name = sessions.first(where: { $0.id == asked })?.title ?? "另一个会话"
                    show("确认框在「\(name)」里", duration: 12, actionTitle: "打开") { [weak self] in
                        self?.openSession(id: asked)
                    }
                }
                continue
            }
            sentCommands[id] = nil
            if result.ok {
                switch command.action {
                case .archive: show("已归档")
                case .rename: show("已重命名")
                case .pin: show(command.pinned == true ? "已置顶" : "已取消置顶")
                }
            } else {
                revert(command)
                show(Self.shorten(result.text), isError: true)
            }
        }
    }

    private func revert(_ command: SessionCommand) {
        switch command.action {
        case .archive: pendingArchive.remove(command.sessionId)
        case .rename: pendingTitles[command.sessionId] = nil
        case .pin: pendingPins[command.sessionId] = nil
        }
        applyPending()
    }

    private static func shorten(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.count > 90 ? String(line.prefix(90)) + "…" : line
    }

    private func mergeSeen(_ other: [String: String]) {
        var changed = false
        for (id, stamp) in other where !state.unread.contains(id) {
            let mine = state.seen[id].flatMap(Dates.parse) ?? .distantPast
            if let theirs = Dates.parse(stamp), theirs > mine {
                state.seen[id] = stamp
                changed = true
            }
        }
        if changed { save() }
    }

    func save() {
        try? FileManager.default.createDirectory(at: Paths.stateDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: Paths.state, options: .atomic)
        }
    }

    var isStale: Bool {
        guard let at = bridgeUpdatedAt else { return true }
        // With nothing running the mod lists only once a minute.
        return Date().timeIntervalSince(at) > 150
    }

    // MARK: Layout

    /// Pins are Claude's own (its sidebar's Pinned group), with a change sent
    /// from here showing at once until Claude reports it.
    func isPinned(_ s: Session) -> Bool { s.isPinned }

    var pinned: [Session] { sortedByActivity(sessions.filter(isPinned)) }

    /// The user's sections, then 其他 with every folder no section claims.
    var sections: [SidebarSection] {
        let byFolder = sessionsByFolder
        let claimed = Set(state.config.sections.flatMap(\.folders))
        let latest: (String) -> Date = { byFolder[$0]?.first?.lastActivity ?? .distantPast }
        // Folders with sessions, newest first; then the ones Claude knows but
        // that have none yet, by name. "No folder" has its own footer.
        let others = Set(byFolder.keys).union(knownFolders)
            .filter { !claimed.contains($0) && $0 != Paths.noFolder }
            .sorted { a, b in
                let (da, db) = (latest(a), latest(b))
                if da != db { return da > db }
                return Paths.name(a).localizedStandardCompare(Paths.name(b)) == .orderedAscending
            }
        var all = state.config.sections
        if !others.isEmpty {
            all.append(SidebarSection(id: Self.othersID, name: "其他", folders: others))
        }
        return all
    }

    /// Sessions whose title or folder name holds `text`, newest first, at most 40.
    struct ContentHit: Identifiable {
        let session: Session
        let snippet: String
        var id: String { session.id }
    }

    /// Sessions whose conversation contains the search text, from the mod.
    @Published private(set) var contentHits: [ContentHit] = []
    /// The text the hits above were found for; hits for older text are not shown.
    @Published private(set) var contentQuery = ""
    @Published private(set) var contentSearching = false
    private var contentRequest: (id: String, query: String, at: Date)?
    private var contentDebounce: DispatchWorkItem?
    private var contentTimer: Timer?
    /// Answers already fetched, by search text, reused for a few minutes.
    private var contentCache: [String: (hits: [ContentSearchAnswer.Hit], at: Date)] = [:]
    static let contentCacheLife: TimeInterval = 180

    /// Asks the mod to search conversation contents once typing pauses.
    func searchContents(_ text: String) {
        contentDebounce?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else {
            contentRequest = nil
            contentHits = []
            contentQuery = ""
            contentSearching = false
            return
        }
        guard query != contentRequest?.query else { return }
        if let cached = contentCache[query], Date().timeIntervalSince(cached.at) < Self.contentCacheLife {
            contentRequest = nil
            contentTimer?.invalidate()
            show(cached.hits, for: query)
            contentSearching = false
            return
        }
        // Until the answer comes, earlier hits whose passage holds the new text
        // stay up, so typing on does not empty the section.
        let still = contentHits.filter { $0.snippet.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        contentHits = still
        contentQuery = query
        contentSearching = true
        let work = DispatchWorkItem { [weak self] in self?.sendContentSearch(query) }
        contentDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func show(_ hits: [ContentSearchAnswer.Hit], for query: String) {
        let byID = Dictionary(rawSessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        contentHits = hits.compactMap { hit in
            byID[hit.sessionId].map { ContentHit(session: $0, snippet: Self.tidy(hit.snippet)) }
        }
        contentQuery = query
    }

    private func sendContentSearch(_ query: String) {
        let id = UUID().uuidString
        contentRequest = (id, query, Date())
        contentSearching = true
        let data = try? JSONSerialization.data(withJSONObject: ["id": id, "query": query])
        try? data?.write(to: Paths.search, options: .atomic)
        contentTimer?.invalidate()
        contentTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readContentAnswer() }
        }
    }

    private func readContentAnswer() {
        guard let request = contentRequest else { contentTimer?.invalidate(); return }
        if let data = try? Data(contentsOf: Paths.searchResults),
           let answer = try? JSONDecoder().decode(ContentSearchAnswer.self, from: data),
           answer.id == request.id {
            if answer.error == nil { contentCache[request.query] = (answer.hits, Date()) }
            contentCache = contentCache.filter { Date().timeIntervalSince($0.value.at) < Self.contentCacheLife }
            show(answer.hits, for: request.query)
            contentSearching = false
            contentTimer?.invalidate()
        } else if Date().timeIntervalSince(request.at) > 10 {
            // No session running the mod answered.
            contentSearching = false
            contentTimer?.invalidate()
        }
    }

    /// A snippet on one line, without the ellipses the search adds at its ends.
    private static func tidy(_ snippet: String) -> String {
        snippet.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "… ").union(.whitespacesAndNewlines))
    }

    /// Sessions matching the search box, best match first. Every word typed
    /// must appear in the title or the folder name, in any order, ignoring
    /// case, accents and full-width forms. A title starting with the words beats
    /// a word inside it, which beats a folder-only match; ties go to the most
    /// recent. With no such match, letters typed in order anywhere in the title
    /// count ("cdx" finds "Codex"). Sessions archived in the sidebar come last.
    func searchResults(for text: String) -> [Session] {
        let words = Self.fold(text).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let pool = sessions + archivedSessions
        func rank(_ score: (Session) -> Int?) -> [Session] {
            let live = Set(sessions.map(\.id))
            return pool.compactMap { s in score(s).map { (s, $0 + (live.contains(s.id) ? 0 : 100)) } }
                .sorted { a, b in
                    if a.1 != b.1 { return a.1 < b.1 }
                    let x = sortDate(a.0), y = sortDate(b.0)
                    return x != y ? x > y : a.0.id < b.0.id
                }
                .prefix(40)
                .map(\.0)
        }
        let exact = rank { s in
            let title = Self.fold(s.title), folder = Self.fold(Paths.name(s.folder))
            var worst = 0
            for word in words {
                if title.hasPrefix(word) { continue }
                if title.contains(" " + word) || title.contains(word) && !word.first!.isASCII { worst = max(worst, 1) }
                else if title.contains(word) { worst = max(worst, 2) }
                else if folder.contains(word) { worst = max(worst, 3) }
                else { return nil }
            }
            return worst
        }
        if !exact.isEmpty { return exact }
        let letters = words.joined()
        return rank { s in Self.inOrder(letters, in: Self.fold(s.title)) ? 4 : nil }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func inOrder(_ letters: String, in text: String) -> Bool {
        var rest = Substring(text)
        for c in letters {
            guard let i = rest.firstIndex(of: c) else { return false }
            rest = rest[rest.index(after: i)...]
        }
        return true
    }

    /// Notes each turn that finishes, and stopped sessions whose activity keeps moving.
    private func watchTurns(_ list: [Session]) {
        var finished = false
        for s in list {
            if let before = lastLook[s.id], !s.isRunning {
                if before.running {
                    state.finishedAt[s.id] = Dates.format(s.lastActivity)
                    finished = true
                    justFinished.insert(s.id)
                } else if s.lastActivity > before.activity,
                          // Not the list settling on its own time for the turn that just ended.
                          s.lastActivity.timeIntervalSince(state.finishedAt[s.id].flatMap(Dates.parse) ?? .distantPast) > 5 {
                    quietMoves[s.id] = Date()
                }
            }
            lastLook[s.id] = (s.isRunning, s.lastActivity)
        }
        if finished {
            save()
            lastFinish = Date()
            scanAgents()
        }
        updateWorking()
    }

    private func updateWorking() {
        let now = Date()
        quietMoves = quietMoves.filter { now.timeIntervalSince($0.value) < Self.backgroundWindow }
        for s in rawSessions {
            let afterTurn = state.finishedAt[s.id].flatMap(Dates.parse)
                .map { now.timeIntervalSince($0) < Self.afterTurnWindow } ?? false
            let busy = s.isRunning || agentBusy.contains(s.id) || (quietMoves[s.id] != nil && afterTurn)
            guard busy else { continue }
            lastWorkingAt[s.id] = now
            if workingSince[s.id] == nil { workingSince[s.id] = now }
        }
        lastWorkingAt = lastWorkingAt.filter { now.timeIntervalSince($0.value) < Self.workingSettle }
        let set = Set(lastWorkingAt.keys)
        workingSince = workingSince.filter { set.contains($0.key) }
        if set != working { working = set }
    }

    /// Reads the sub-agents' files off the main thread.
    private func scanAgents() {
        // Only turns that ended before this scan began can be settled by it.
        let ended = justFinished
        justFinished = []
        Task.detached(priority: .utility) { [agentWatch] in
            let running = await agentWatch.scan()
            await MainActor.run { [weak self] in
                self?.agentsRunning = running
                self?.matchAgents()
                self?.settleFinished(ended)
            }
        }
    }

    /// Moves sessions whose turn ended with nothing left behind out of
    /// `working` at once, rather than after `workingSettle`.
    private func settleFinished(_ ended: Set<String>) {
        guard !ended.isEmpty else { return }
        let running = Set(rawSessions.filter(\.isRunning).map(\.id))
        for id in ended where !running.contains(id) && !agentBusy.contains(id) {
            lastWorkingAt[id] = nil
        }
        updateWorking()
    }

    private func matchAgents() {
        var busy: Set<String> = [], withAgent: Set<String> = []
        for s in rawSessions {
            guard let hasAgent = agentsRunning[.init(project: AgentWatch.projectName(s.cwd), title: s.title)] else { continue }
            busy.insert(s.id)
            if hasAgent { withAgent.insert(s.id) }
        }
        if withAgent != subagentBusy { subagentBusy = withAgent }
        if busy != agentBusy {
            agentBusy = busy
            updateWorking()
        }
    }

    /// Running a turn, or still working in the background after one.
    func isWorking(_ s: Session) -> Bool { working.contains(s.id) }

    /// Its reply is written, and a sub-agent or background command is still
    /// going: Claude picks the session up again when that ends.
    func isWaitingOnBackground(_ s: Session) -> Bool {
        isWorking(s) && !s.isRunning && agentBusy.contains(s.id)
    }

    func needsAttention(_ s: Session) -> Bool {
        if state.unread.contains(s.id) { return true }
        // A reply written while only background commands are left is ready to
        // read; with a sub-agent still at work the reply is yet to come.
        let onlyCommands = !s.isRunning && agentBusy.contains(s.id) && !subagentBusy.contains(s.id)
        if isWorking(s) && !onlyCommands { return false }
        // Only a turn seen finishing counts, not any move of the activity time.
        guard let finished = state.finishedAt[s.id].flatMap(Dates.parse) else { return false }
        if let mark = state.seen[s.id].flatMap(Dates.parse) { return finished > mark }
        return true
    }

    /// Parked under 待处理: shown there above every other group, in the order
    /// they were put in. Their own status (unread, running…) is kept and shows
    /// on the row, and they go back to their group once taken out.
    var pendingReview: [Session] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return state.pendingReview.compactMap { byID[$0] }
    }

    func isPendingReview(_ s: Session) -> Bool { state.pendingReview.contains(s.id) }

    /// Any session needing a look, parked or not: what the bell's dot shows.
    var anyNeedsAttention: Bool { sessions.contains(where: needsAttention) }

    var attention: [Session] { sortedByActivity(sessions.filter { needsAttention($0) && !isPendingReview($0) }) }
    var running: [Session] { sortedByActivity(sessions.filter { isWorking($0) && !needsAttention($0) && !isPendingReview($0) }) }
    /// Activity's rows top to bottom, each session once: what ⌘1–⌘9 open.
    var activityOrder: [Session] { pendingReview + attention + running + justStopped + recentlyStopped + recent + lingering }

    /// The status a session would show outside 待处理.
    func activityStatus(_ s: Session) -> ActivityStatus {
        if needsAttention(s) { return .attention }
        if isWorking(s) { return isWaitingOnBackground(s) ? .background : .running }
        if now.timeIntervalSince(sortDate(s)) < Self.recentWindow { return .stopped }
        if s.live == true && now.timeIntervalSince(sortDate(s)) >= Self.lingerAfter { return .lingering }
        return .recent
    }

    /// Puts a session in 待处理, or takes it out.
    func togglePendingReview(_ s: Session) {
        let adding = !isPendingReview(s)
        withAnimation(Theme.disclose) {
            if adding { state.pendingReview.append(s.id) } else { state.pendingReview.removeAll { $0 == s.id } }
        }
        save()
        show(adding ? "已移入待处理「\(s.title)」" : "已移出待处理「\(s.title)」")
    }

    /// ⌘⇧P: toggles the session open in Claude.
    func togglePendingReviewForCurrent() {
        guard let id = currentSessionID, let s = sessions.first(where: { $0.id == id }) else {
            show("没有选中的会话", isError: true)
            return
        }
        togglePendingReview(s)
    }

    func openActivity(_ number: Int) {
        let order = activityOrder
        guard showingActivity, order.indices.contains(number - 1) else { return }
        open(order[number - 1])
    }

    /// Stopped in the last few minutes, the ones most likely still on your mind.
    static let justStoppedWindow: TimeInterval = 5 * 60

    /// Stopped and already seen within `window`; unseen ones are under 需要你查看.
    private func stopped(in window: Range<TimeInterval>) -> [Session] {
        sessions
            .filter { !isWorking($0) && !needsAttention($0) && !isPendingReview($0) && window.contains(now.timeIntervalSince(sortDate($0))) }
            .sorted { sortDate($0) != sortDate($1) ? sortDate($0) > sortDate($1) : $0.id < $1.id }
    }

    /// 最近 5 分钟停下的.
    var justStopped: [Session] { stopped(in: -.infinity..<Self.justStoppedWindow) }

    /// 最近 30 分钟停下的, past the first five minutes.
    var recentlyStopped: [Session] { stopped(in: Self.justStoppedWindow..<Self.recentWindow) }

    /// How many earlier sessions Activity keeps under 最近的.
    static let recentCount = 8

    /// The latest sessions that stopped before the 30-minute window, so they
    /// are still at hand after a break away from the computer. Lingering ones
    /// have their own group.
    var recent: [Session] {
        Array(sessions
            .filter { !isWorking($0) && !needsAttention($0) && !isPendingReview($0) && !isLingering($0)
                && now.timeIntervalSince(sortDate($0)) >= Self.recentWindow }
            .sorted { sortDate($0) != sortDate($1) ? sortDate($0) > sortDate($1) : $0.id < $1.id }
            .prefix(Self.recentCount))
    }

    // MARK: Session actions

    var isNoFolderOpen: Bool { state.expanded.contains(Paths.noFolder) }

    /// Opens or closes the No folder drop-up; closing forgets "Show more", so
    /// it always reopens with the latest three.
    func toggleNoFolder() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            if isNoFolderOpen {
                state.expanded.remove(Paths.noFolder)
                state.morePages[Paths.noFolder] = nil
            } else {
                state.expanded.insert(Paths.noFolder)
            }
        }
        save()
    }

    func closeNoFolder() {
        if isNoFolderOpen { toggleNoFolder() }
    }

    func open(_ s: Session) {
        closeNoFolder()
        state.lastOpened = s.id
        currentSessionID = s.id
        openedAt = Date()
        markSeen([s])
        if let link = s.link, let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    /// The last chat started from the sidebar in a folder, to notice when
    /// Claude starts it somewhere else.
    private var pendingNewChat: (folder: String, at: Date)?
    /// Every session id seen so far, so a new one can be told apart.
    private var seenSessionIDs: Set<String>?

    /// Claude sometimes drops the folder from a "new session here" link after
    /// its trust dialog and starts the chat in a temporary workspace instead.
    /// Such a chat works in that temporary folder, so say so and offer a retry.
    private func checkNewChatLanding() {
        let ids = Set(rawSessions.map(\.id))
        defer { seenSessionIDs = (seenSessionIDs ?? []).union(ids) }
        guard let known = seenSessionIDs, let pending = pendingNewChat else { return }
        if Date().timeIntervalSince(pending.at) > 300 { pendingNewChat = nil; return }
        for s in rawSessions where !known.contains(s.id) {
            if s.folder == pending.folder {
                pendingNewChat = nil
            } else if s.folder == Paths.noFolder {
                pendingNewChat = nil
                let folder = pending.folder
                show("新对话没有进入「\(Paths.name(folder))」，而是在临时文件夹里（Claude 的问题）",
                     isError: true, duration: 10, actionTitle: "重试") { [weak self] in self?.newChat(in: folder) }
            }
        }
    }

    /// The Claude app's own "New Claude Code Session Here" link.
    func newChat(in folder: String?) {
        if let folder, folder != Paths.noFolder { pendingNewChat = (folder, Date()) }
        var parts = URLComponents(string: "claude://code/new")!
        if let folder, folder != Paths.noFolder {
            parts.queryItems = [URLQueryItem(name: "folder", value: folder), URLQueryItem(name: "source", value: "services")]
        }
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }

    func markSeen(_ list: [Session]) {
        for s in list {
            // The turn's end as the session reported it can be a moment past the list's time.
            let finished = state.finishedAt[s.id].flatMap(Dates.parse) ?? .distantPast
            state.seen[s.id] = finished > s.lastActivity ? state.finishedAt[s.id] : s.lastActivityAt
            state.unread.remove(s.id)
        }
        save()
    }

    func markUnread(_ s: Session) {
        state.unread.insert(s.id)
        save()
    }

    /// Archives in this sidebar only: Claude keeps the session. It comes back
    /// on its own once it is used again, or by 恢复 / 撤销.
    func archive(_ s: Session) {
        withAnimation(.easeOut(duration: 0.2)) {
            state.archived[s.id] = Dates.format(Date())
            applyPending()
        }
        save()
        show("已归档「\(s.title)」", duration: 5, actionTitle: "撤销") { [weak self] in self?.restore(s) }
    }

    func restore(_ s: Session) {
        withAnimation(.easeOut(duration: 0.2)) {
            state.archived[s.id] = nil
            applyPending()
        }
        save()
    }

    func rename(_ s: Session, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != s.title else { return }
        pendingTitles[s.id] = trimmed
        applyPending()
        send(SessionCommand(id: UUID().uuidString, action: .rename, sessionId: s.id, title: trimmed, at: Dates.format(Date())))
    }

    /// Opens the session in Claude, where the pin is set; the sidebar shows
    /// Claude's pins, so it follows within a few seconds.
    func openToPin(_ s: Session, pin: Bool) {
        open(s)
        show(pin ? "在 Claude 侧边栏右键这个会话 → 置顶" : "在 Claude 侧边栏右键这个会话 → 取消置顶", duration: 5)
    }

    func copyLink(_ s: Session) {
        guard let link = s.link else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        show("已复制链接")
    }

    func revealFolder(_ folder: String) {
        guard folder != Paths.noFolder else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
    }

    /// Appends to the command file the mod reads, dropping entries old enough
    /// that every mod has seen them.
    private func send(_ command: SessionCommand) {
        sentCommands[command.id] = command
        var file = (try? Data(contentsOf: Paths.commands)).flatMap { try? JSONDecoder().decode(CommandFile.self, from: $0) }
            ?? CommandFile(commands: [])
        file.commands.removeAll { (Dates.parse($0.at) ?? .distantPast) < Date().addingTimeInterval(-300) }
        file.commands.append(command)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: Paths.commands, options: .atomic)
        }
    }

    /// Opens a session by id, whether or not it is in the list.
    func openSession(id: String) {
        if let s = sessions.first(where: { $0.id == id }) {
            open(s)
        } else if let url = URL(string: "claude://claude.ai/epitaxy/\(id)") {
            NSWorkspace.shared.open(url)
        }
    }

    func show(
        _ text: String,
        isError: Bool = false,
        duration: TimeInterval? = nil,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        let t = Toast(text: text, isError: isError, actionTitle: actionTitle, action: action)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { toast = t }
        DispatchQueue.main.asyncAfter(deadline: .now() + (duration ?? (isError ? 4 : 2))) { [weak self] in
            guard let self, self.toast == t else { return }
            withAnimation(.easeIn(duration: 0.2)) { self.toast = nil }
        }
    }

    // MARK: Layout actions

    func toggleSection(_ id: String) { toggle(&state.collapsed, id) }
    func toggleFolder(_ folder: String) { toggle(&state.expanded, folder) }

    /// How many more rows each press of "Show more" adds.
    static let moreStep = 5

    /// How many of a folder's `total` rows show, starting from `preview`.
    func shownCount(_ folder: String, preview: Int, total: Int) -> Int {
        min(total, preview + (state.morePages[folder] ?? 0) * Self.moreStep)
    }

    func showMore(_ folder: String) {
        state.morePages[folder, default: 0] += 1
        save()
    }

    func showLess(_ folder: String) {
        state.morePages[folder] = nil
        save()
    }

    private func toggle(_ set: inout Set<String>, _ value: String) {
        if set.contains(value) { set.remove(value) } else { set.insert(value) }
        save()
    }

    /// Puts `folder` in `section` before `before` (or last there). 其他 means no section.
    func move(folder: String, to section: String, before: String?) {
        guard folder != Paths.noFolder, folder != before else { return }
        for i in state.config.sections.indices {
            state.config.sections[i].folders.removeAll { $0 == folder }
        }
        if section != Self.othersID, let i = state.config.sections.firstIndex(where: { $0.id == section }) {
            var folders = state.config.sections[i].folders
            if let before, let at = folders.firstIndex(of: before) {
                folders.insert(folder, at: at)
            } else {
                folders.append(folder)
            }
            state.config.sections[i].folders = folders
        }
        save()
    }

    /// Puts section `id` just before section `before` (or last).
    func moveSection(_ id: String, before: String?) {
        guard id != Self.othersID, id != before,
              let from = state.config.sections.firstIndex(where: { $0.id == id }) else { return }
        let moving = state.config.sections.remove(at: from)
        if let before, let at = state.config.sections.firstIndex(where: { $0.id == before }) {
            state.config.sections.insert(moving, at: at)
        } else {
            state.config.sections.append(moving)
        }
        save()
    }

    /// Lets the person pick any folder on disk and files it under `section`.
    func addFolder(to section: String) {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = true
        picker.prompt = "添加"
        picker.message = "选择要放进这个分区的文件夹"
        // The sidebar never makes this app active on its own; the picker needs it.
        NSApp.activate()
        guard picker.runModal() == .OK else { return }
        withAnimation(Theme.disclose) {
            for url in picker.urls { move(folder: url.path, to: section, before: nil) }
        }
    }

    func addSection(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        state.config.sections.append(SidebarSection(id: "s\(Int(Date().timeIntervalSince1970))", name: trimmed, folders: []))
        save()
    }

    func rename(section id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let i = state.config.sections.firstIndex(where: { $0.id == id }) else { return }
        state.config.sections[i].name = trimmed
        save()
    }

    /// Removes a section; its folders fall back to 其他.
    func delete(section id: String) {
        state.config.sections.removeAll { $0.id == id }
        save()
    }

    func setFloatOnTop(_ on: Bool) {
        state.floatOnTop = on
        save()
        for window in NSApp.windows where window.isVisible {
            window.level = on ? .floating : .normal
        }
    }
}
