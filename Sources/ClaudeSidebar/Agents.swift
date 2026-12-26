import Foundation

/// Finds sessions still working in the background after their turn ended,
/// which Claude reports as stopped. Claude Code's own files say so:
/// - a sub-agent's `.meta.json` gains `"finished": true` only once it is done;
/// - a background command prints "running in background with ID: X" into the
///   transcript, and a `<task-notification>` naming `<task-id>X</task-id>`
///   follows when it ends.
actor AgentWatch {
    static let projects = URL(fileURLWithPath: "\(Paths.home)/.claude/projects")
    /// Work unfinished for longer than this was cut off, not still going.
    static let staleAfter: TimeInterval = 3 * 3600

    struct Running: Hashable {
        /// The transcript folder's name: the session's working folder, dashed.
        let project: String
        /// The session's title, as Claude Code saved it.
        let title: String
    }

    /// What has been read of one transcript so far; only new lines are read on later scans.
    private struct Transcript {
        var offset: UInt64 = 0
        var title: String?
        /// Background commands not yet reported done, with when each started.
        /// Servers and watchers are left out: they never finish.
        var pending: [String: Date] = [:]
        /// Background commands asked for, by the tool call's id: whether each
        /// starts something meant to stay up.
        var commands: [String: Bool] = [:]
    }

    /// A background command still going after this long is taken for something
    /// that stays up, not a job the session is waiting on.
    static let jobLimit: TimeInterval = 30 * 60

    private var transcripts: [String: Transcript] = [:]

    /// Claude Code names a working folder's transcript folder by dashing it.
    static func projectName(_ cwd: String) -> String {
        String(cwd.map { $0.isLetter && $0.isASCII || $0.isNumber || $0 == "-" ? $0 : "-" })
    }

    /// Sessions with background work left; true where a sub-agent is part of
    /// it, false where only background commands are.
    func scan() -> [Running: Bool] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Self.staleAfter)
        var found: [Running: Bool] = [:]
        var live: Set<String> = []
        for project in (try? fm.contentsOfDirectory(atPath: Self.projects.path)) ?? [] {
            let projectURL = Self.projects.appendingPathComponent(project)
            for name in (try? fm.contentsOfDirectory(atPath: projectURL.path)) ?? [] where name.hasSuffix(".jsonl") {
                let file = projectURL.appendingPathComponent(name)
                guard let modified = Self.modified(file), modified > cutoff else { continue }
                live.insert(file.path)
                var t = read(file)
                let folder = projectURL.appendingPathComponent(String(name.dropLast(".jsonl".count)))
                if t.title == nil { t.title = Self.savedTitle(folder) }
                guard let title = t.title else { continue }
                let hasAgent = Self.hasUnfinishedAgent(folder, cutoff: cutoff)
                guard hasAgent || t.pending.values.contains(where: { Date().timeIntervalSince($0) < Self.jobLimit })
                else { continue }
                let key = Running(project: project, title: title)
                found[key] = hasAgent || found[key] == true
            }
        }
        // Forget transcripts gone quiet, so their memory does not pile up.
        transcripts = transcripts.filter { live.contains($0.key) }
        return found
    }

    /// Reads the lines added to a transcript since the last scan.
    private func read(_ file: URL) -> Transcript {
        var t = transcripts[file.path] ?? Transcript()
        guard let handle = try? FileHandle(forReadingFrom: file) else { return t }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < t.offset { t = Transcript() }
        guard size > t.offset else { return t }
        try? handle.seek(toOffset: t.offset)
        guard let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else { return t }
        // Up to the last whole line; a line still being written is read next time.
        let whole = data[data.startIndex...lastNewline]
        t.offset += UInt64(whole.count)
        for line in whole.split(separator: UInt8(ascii: "\n")) {
            let text = String(decoding: line, as: UTF8.self)
            if text.contains("\"type\":\"custom-title\""),
               let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               let title = json["customTitle"] as? String {
                t.title = title
            }
            if text.contains("\"run_in_background\":true") {
                for (id, staysUp) in Self.backgroundCommands(line) { t.commands[id] = staysUp }
            }
            // Only the tool result itself: a transcript that merely quotes the text does not count.
            if text.contains("running in background"),
               let m = Self.launch.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let call = Range(m.range(at: 1), in: text), let id = Range(m.range(at: 2), in: text) {
                if t.commands.removeValue(forKey: String(text[call])) != true {
                    t.pending[String(text[id])] = Self.timestamp(text) ?? Date()
                }
            }
            for id in Self.matches(of: Self.done, marker: "<task-notification>", in: text) {
                t.pending.removeValue(forKey: id)
            }
        }
        transcripts[file.path] = t
        return t
    }

    private static let launch = try! NSRegularExpression(
        pattern: #""tool_use_id":"([A-Za-z0-9_]+)","type":"tool_result","content":"Command running in background with ID: ([A-Za-z0-9]+)"#)
    private static let stamp = try! NSRegularExpression(pattern: #""timestamp":"([0-9T:.\-]+Z)""#)

    /// Commands that start something meant to stay up: a dev server, a watcher,
    /// a tunnel, a log tail. The session is not waiting for these to end.
    private static let server = try! NSRegularExpression(pattern: [
        #"\b(npm|pnpm|yarn|bun)\s+(run\s+)?(dev|start|serve|server|preview|watch|storybook)\b"#,
        #"\b(next|vite|astro|nuxt|remix|wrangler|expo|turbo|nx)\s+(dev|start|serve|preview)\b"#,
        #"\bnode\s+\S*(server|index|app|main)\S*\.[cm]?[jt]s\b"#,
        #"\b(nodemon|vite|webpack-dev-server|http-server|live-server|serve|ngrok|cloudflared|caddy|nginx|redis-server|mongod|postgres)\b"#,
        #"\b(uvicorn|gunicorn|hypercorn|daphne|streamlit|gradio|jupyter)\b"#,
        #"\bflask\s+run\b|\bmanage\.py\s+runserver\b|\bhttp\.server\b|\bphp\s+-S\b|\brails\s+s(erver)?\b"#,
        #"\bdocker(\s+|-)compose\s+up\b|\bdocker\s+run\b|\bkubectl\s+port-forward\b"#,
        #"\btail\s+-[a-zA-Z]*[fF]\b|--watch\b|\s-w\b|\bcargo\s+watch\b|\bgo\s+run\b.*server"#,
        #"\bswift\s+run\b|\bopen\s+-W\b|\blocalhost:\d+|--port[ =]\d+|\bPORT=\d+"#,
    ].joined(separator: "|"), options: [.caseInsensitive])

    /// The same, told from Claude's own description of the command: "Start
    /// the dev server", "Launch the updated build". "Launch" alone is not
    /// enough, since an experiment run is launched too.
    private static let serverDescription = try! NSRegularExpression(pattern: [
        #"\b(re)?start(s|ing)?\b|\bserv(e|es|ing)\b|\bspin(s|ning)? up\b|\bbring(s|ing)? up\b|\bboot(s|ing)?\b"#,
        #"\b(re)?launch(es|ing)?\b[^.]*\b(app|build|server|frontend|backend|ui|window|simulator|browser|run\.sh)\b"#,
        #"\brelaunch(es|ing)?\b|\b(re)?build(s|ing)? and (re)?(launch|run|open)\b"#,
        #"\b(dev|local|preview|http|web|backend|api|mock|dashboard|static)\s+server\b|\bon port \d+|\blocalhost\b"#,
        #"\bwatch(er|es|ing)?\b|\btail(s|ing)?\b|\btunnel\b|\bkeep(s|ing)? (it )?running\b"#,
    ].joined(separator: "|"), options: [.caseInsensitive])

    private static func staysUp(command: String, description: String) -> Bool {
        server.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)) != nil
            || serverDescription.firstMatch(in: description, range: NSRange(description.startIndex..., in: description)) != nil
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func timestamp(_ text: String) -> Date? {
        guard let m = stamp.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text)
        else { return nil }
        return iso.date(from: String(text[r]))
    }

    /// The background commands an assistant line asks for, by tool call id.
    private static func backgroundCommands(_ line: Data.SubSequence) -> [(String, Bool)] {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]]
        else { return [] }
        return content.compactMap { block in
            guard block["type"] as? String == "tool_use", let id = block["id"] as? String,
                  let input = block["input"] as? [String: Any], input["run_in_background"] as? Bool == true,
                  let command = input["command"] as? String
            else { return nil }
            return (id, staysUp(command: command, description: input["description"] as? String ?? ""))
        }
    }
    private static let done = try! NSRegularExpression(pattern: #"<task-notification>\\n<task-id>([A-Za-z0-9]+)</task-id>"#)

    private static func matches(of regex: NSRegularExpression, marker: String, in text: String) -> [String] {
        guard text.contains(marker) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func hasUnfinishedAgent(_ folder: URL, cutoff: Date) -> Bool {
        let agents = folder.appendingPathComponent("subagents")
        guard let modified = modified(agents), modified > cutoff,
              let files = try? FileManager.default.contentsOfDirectory(atPath: agents.path)
        else { return false }
        return files.contains { name in
            guard name.hasSuffix(".meta.json") else { return false }
            let url = agents.appendingPathComponent(name)
            guard let at = Self.modified(url), at > cutoff,
                  let data = try? Data(contentsOf: url),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return false }
            return meta["finished"] as? Bool != true
        }
    }

    private static func savedTitle(_ folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("custom-title.json")) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["customTitle"] as? String
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
