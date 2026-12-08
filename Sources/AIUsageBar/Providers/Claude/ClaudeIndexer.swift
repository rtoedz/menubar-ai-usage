import Foundation

// Reads Claude Code transcripts (~/.claude/projects/**/*.jsonl) incrementally and
// keeps small per-5-minute token totals. The folder can be around a gigabyte, so:
//   • files not touched within the retention window are skipped entirely;
//   • each file remembers how many bytes were already read and only the new tail
//     is parsed;
//   • only lines that look like assistant messages with usage are JSON-decoded.
// One response is written as several lines sharing a message id, so records are
// de-duplicated by id (the last line wins, as it carries the final token counts).

private struct RecentRecord: Codable {
    let id: String
    let key: BucketKey
    let counts: TokenCounts
}

private struct FileState: Codable {
    var offset: Int = 0
    var recent: [RecentRecord] = []
}

private struct IndexFile: Codable {
    var version = 1
    var files: [String: FileState] = [:]
    var buckets: [Bucket] = []
}

actor ClaudeIndexer {
    private static let retention: TimeInterval = 10 * 86400
    private static let bucketSeconds = 300
    private static let recentLimit = 32
    private static let needles = [Data("\"usage\"".utf8)]

    private let root: URL
    private let storeURL: URL?
    private var files: [String: FileState] = [:]
    private var buckets: [BucketKey: TokenCounts] = [:]
    private var loaded = false
    private let dateParser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(persistent: Bool) {
        let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            .flatMap { $0.isEmpty ? nil : ($0 as NSString).expandingTildeInPath }
            ?? NSHomeDirectory() + "/.claude"
        root = URL(fileURLWithPath: configDir + "/projects", isDirectory: true).resolvingSymlinksInPath()
        storeURL = persistent ? Paths.file("claude-model-index.json") : nil
    }

    /// Indexes any new transcript data and returns all retained buckets.
    func refresh(progress: @Sendable (Double) -> Void) -> [Bucket] {
        loadIfNeeded()
        let cutoff = Date().addingTimeInterval(-Self.retention)
        let candidates = JSONLTail.changedFiles(under: root, since: cutoff) { self.files[$0]?.offset ?? 0 }

        let cutoffT = Int(cutoff.timeIntervalSince1970)
        for (i, c) in candidates.enumerated() {
            process(path: c.path, size: c.size, cutoffT: cutoffT)
            progress(Double(i + 1) / Double(candidates.count))
            if i % 25 == 24 { save() }
        }

        buckets = buckets.filter { $0.key.t >= cutoffT && $0.value.requests > 0 }
        if !candidates.isEmpty { save() }
        return buckets.map { Bucket(key: $0.key, counts: $0.value) }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let storeURL, let data = try? Data(contentsOf: storeURL),
              let file = try? JSONDecoder().decode(IndexFile.self, from: data), file.version == 1
        else { return }
        files = file.files
        buckets = Dictionary(file.buckets.map { ($0.key, $0.counts) }, uniquingKeysWith: { $1 })
    }

    private func save() {
        guard let storeURL else { return }
        let file = IndexFile(files: files, buckets: buckets.map { Bucket(key: $0.key, counts: $0.value) })
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: storeURL, options: .atomic)
        }
    }

    private func process(path: String, size: Int, cutoffT: Int) {
        var state = files[path] ?? FileState()
        if size < state.offset { state = FileState() }   // file was rewritten
        guard size > state.offset else { files[path] = state; return }

        let fallbackProject = Self.projectName(fromFolder: URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent)
        var batch: [String: RecentRecord] = [:]
        var order: [String] = []

        state.offset = JSONLTail.read(path: path, from: state.offset, needles: Self.needles) { line in
            guard let rec = record(from: line, fallbackProject: fallbackProject, cutoffT: cutoffT) else { return }
            if batch[rec.id] == nil { order.append(rec.id) }
            batch[rec.id] = rec
        }

        for id in order {
            guard let rec = batch[id] else { continue }
            if let i = state.recent.firstIndex(where: { $0.id == id }) {
                let old = state.recent.remove(at: i)
                buckets[old.key, default: TokenCounts()] -= old.counts
            }
            buckets[rec.key, default: TokenCounts()] += rec.counts
            state.recent.append(rec)
        }
        if state.recent.count > Self.recentLimit {
            state.recent.removeFirst(state.recent.count - Self.recentLimit)
        }
        files[path] = state
    }

    private func record(from line: Data, fallbackProject: String, cutoffT: Int) -> RecentRecord? {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              obj["type"] as? String == "assistant",
              let msg = obj["message"] as? [String: Any],
              let usage = msg["usage"] as? [String: Any],
              let model = msg["model"] as? String, model != "<synthetic>",
              let id = (msg["id"] as? String) ?? (obj["uuid"] as? String),
              let stamp = obj["timestamp"] as? String,
              let date = dateParser.date(from: stamp)
        else { return nil }

        let t = Int(date.timeIntervalSince1970)
        guard t >= cutoffT else { return nil }

        func n(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        let thinking = ((usage["output_tokens_details"] as? [String: Any])?["thinking_tokens"] as? NSNumber)?.intValue ?? 0
        let project = (obj["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? fallbackProject

        return RecentRecord(
            id: id,
            key: BucketKey(t: t / Self.bucketSeconds * Self.bucketSeconds, model: model, project: project),
            counts: TokenCounts(
                input: n("input_tokens"), output: n("output_tokens"),
                cacheRead: n("cache_read_input_tokens"), cacheCreate: n("cache_creation_input_tokens"),
                thinking: thinking, requests: 1,
                subagent: (obj["isSidechain"] as? Bool) == true ? 1 : 0))
    }

    /// Fallback when a transcript line carries no `cwd`. Claude Code encodes the
    /// project path by replacing "/" with "-", so a name that itself contains "-"
    /// cannot be split back reliably; strip the home-folder prefix and keep the rest.
    static func projectName(fromFolder folder: String) -> String {
        let home = NSHomeDirectory().replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        var name = folder
        if name.hasPrefix(home) { name.removeFirst(home.count) }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        // Drop common container folders so "Project-solo-project-app" reads as "solo-project-app".
        for prefix in ["Project-", "Projects-", "Developer-", "Documents-", "Code-", "src-", "dev-"]
        where name.hasPrefix(prefix) && name.count > prefix.count {
            name.removeFirst(prefix.count)
            break
        }
        return name.isEmpty ? folder : name
    }
}
