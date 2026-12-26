import Foundation

/// One process from `ps`.
struct ProcInfo: Sendable {
    let pid: Int
    let ppid: Int
    /// Resident memory in KB. Memory swapped out is not counted.
    let rssKB: Int
    let command: String
}

/// What a group of processes holds: how many, and their resident memory.
struct ProcUsage: Hashable, Sendable {
    var count = 0
    var rssKB = 0

    static let none = ProcUsage()

    mutating func add(_ p: ProcInfo) {
        count += 1
        rssKB += p.rssKB
    }

    static func + (a: ProcUsage, b: ProcUsage) -> ProcUsage {
        ProcUsage(count: a.count + b.count, rssKB: a.rssKB + b.rssKB)
    }
}

enum ProcessScan {
    /// Every process on the machine, read with `ps`. Runs a child process, so
    /// call it off the main thread.
    static func snapshot() -> [ProcInfo] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        // `ww`: whole command lines, which the MCP matching needs.
        task.arguments = ["-axww", "-o", "pid=,ppid=,rss=,command="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap(parse)
    }

    static func parse(_ line: Substring) -> ProcInfo? {
        let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard fields.count == 4, let pid = Int(fields[0]), let ppid = Int(fields[1]), let rss = Int(fields[2]) else { return nil }
        return ProcInfo(pid: pid, ppid: ppid, rssKB: rss, command: String(fields[3]))
    }

    /// Each root's process with everything under it: a session's Claude Code
    /// process, its MCP servers, language servers and commands.
    static func treeUsage(roots: Set<Int>, in procs: [ProcInfo]) -> [Int: ProcUsage] {
        guard !roots.isEmpty else { return [:] }
        let parent = Dictionary(procs.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { a, _ in a })
        var out: [Int: ProcUsage] = [:]
        for p in procs {
            var x = p.pid
            var hops = 0
            // Walk up to the first root; launchd (1) ends the walk.
            while x > 1, hops < 64 {
                if roots.contains(x) {
                    out[x, default: .none].add(p)
                    break
                }
                guard let up = parent[x], up != x else { break }
                x = up
                hops += 1
            }
        }
        return out
    }
}

enum Bytes {
    /// "812M", "1.2G" from KB.
    static func format(kb: Int) -> String {
        let mb = Double(kb) / 1024
        if mb >= 1000 { return String(format: "%.1fG", mb / 1024) }
        return "\(Int(mb.rounded()))M"
    }
}
