import Foundation

// Reads Codex session logs (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl)
// incrementally into per-5-minute token buckets, like ClaudeIndexer.
//
// Each model response is logged as a `token_usage_record` with its model and
// usage. Older CLI versions only log `event_msg/token_count` with
// `info.last_token_usage`; those are used for files that have no records.
// OpenAI counts cached tokens inside `input_tokens` and reasoning inside
// `output_tokens`, so input is reduced by the cached part here to match the
// Claude meaning (input = uncached input).

private struct FileState: Codable {
    var offset: Int = 0
    var project: String?
    var model: String?
    var hasRecords = false
}

private struct IndexFile: Codable {
    var version = 1
    var files: [String: FileState] = [:]
    var buckets: [Bucket] = []
}

actor CodexIndexer {
    private static let retention: TimeInterval = 10 * 86400
    private static let bucketSeconds = 300
    private static let needles = ["token_usage_record", "token_count", "turn_context", "session_meta"]
        .map { Data($0.utf8) }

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
        root = URL(fileURLWithPath: CodexProvider.home + "/sessions", isDirectory: true).resolvingSymlinksInPath()
        storeURL = persistent ? Paths.file("codex-model-index.json") : nil
    }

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

        var records: [(BucketKey, TokenCounts)] = []
        var legacy: [(BucketKey, TokenCounts)] = []

        state.offset = JSONLTail.read(path: path, from: state.offset, needles: Self.needles) { line in
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = obj["type"] as? String,
                  let payload = obj["payload"] as? [String: Any]
            else { return }

            switch type {
            case "session_meta":
                if let cwd = payload["cwd"] as? String { state.project = Self.project(cwd) }
            case "turn_context":
                if let cwd = payload["cwd"] as? String { state.project = Self.project(cwd) }
                if let model = payload["model"] as? String { state.model = model }
            case "token_usage_record":
                state.hasRecords = true
                guard let usage = payload["usage"] as? [String: Any],
                      let t = time(obj), t >= cutoffT else { return }
                let model = (payload["model"] as? String) ?? state.model ?? "unknown"
                records.append((key(t, model, state), Self.counts(usage)))
            case "event_msg":
                guard payload["type"] as? String == "token_count",
                      let info = payload["info"] as? [String: Any],
                      let usage = info["last_token_usage"] as? [String: Any],
                      let t = time(obj), t >= cutoffT else { return }
                legacy.append((key(t, state.model ?? "unknown", state), Self.counts(usage)))
            default:
                return
            }
        }

        for (k, c) in state.hasRecords ? records : legacy {
            buckets[k, default: TokenCounts()] += c
        }
        files[path] = state
    }

    private func time(_ obj: [String: Any]) -> Int? {
        (obj["timestamp"] as? String).flatMap { dateParser.date(from: $0) }.map { Int($0.timeIntervalSince1970) }
    }

    private func key(_ t: Int, _ model: String, _ state: FileState) -> BucketKey {
        BucketKey(t: t / Self.bucketSeconds * Self.bucketSeconds, model: model, project: state.project ?? "Unknown")
    }

    private static func project(_ cwd: String) -> String {
        URL(fileURLWithPath: cwd).lastPathComponent
    }

    private static func counts(_ u: [String: Any]) -> TokenCounts {
        func n(_ key: String) -> Int { (u[key] as? NSNumber)?.intValue ?? 0 }
        let cached = n("cached_input_tokens")
        return TokenCounts(
            input: max(0, n("input_tokens") - cached),
            output: n("output_tokens"),
            cacheRead: cached,
            cacheCreate: n("cache_write_input_tokens"),
            thinking: n("reasoning_output_tokens"),
            requests: 1,
            subagent: 0)
    }
}
