import Foundation

// One assistant message's token usage, extracted from a Claude Code transcript line.
struct UsageEntry {
    let date: Date
    let model: String
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite5m: Int
    let cacheWrite1h: Int
    let cost: Double

    var totalTokens: Int { input + output + cacheRead + cacheWrite5m + cacheWrite1h }
}

// USD per million tokens.
struct Pricing {
    let input: Double
    let output: Double

    var cacheRead: Double { input * 0.1 }
    var cacheWrite5m: Double { input * 1.25 }
    var cacheWrite1h: Double { input * 2.0 }

    static func forModel(_ model: String) -> Pricing {
        let m = model.lowercased()
        if m.contains("fable") || m.contains("mythos") { return Pricing(input: 10, output: 50) }
        if m.contains("opus") { return Pricing(input: 5, output: 25) }
        if m.contains("sonnet") { return Pricing(input: 3, output: 15) }
        if m.contains("haiku") { return Pricing(input: 1, output: 5) }
        // Unknown model: assume Opus-tier so costs aren't silently undercounted.
        return Pricing(input: 5, output: 25)
    }
}

/// Scans Claude Code transcript files. Supports a full scan plus cheap
/// incremental "tail" reads that only parse bytes appended since the last
/// call — this is what makes the live ticker affordable.
final class TranscriptScanner {
    static let projectsDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects")

    private(set) var entries: [UsageEntry] = []
    private var seen = Set<String>()
    private var offsets: [String: UInt64] = [:]  // file path -> bytes consumed
    private let retainDays: Int

    private let isoParser: ISO8601DateFormatter
    private let isoParserNoFrac = ISO8601DateFormatter()

    init(retainDays: Int = 30) {
        self.retainDays = retainDays
        isoParser = ISO8601DateFormatter()
        isoParser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    private var cutoff: Date { Date().addingTimeInterval(-Double(retainDays) * 86400) }

    private func jsonlFiles() -> [(url: URL, size: UInt64)] {
        guard let enumerator = FileManager.default.enumerator(
            at: Self.projectsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        ) else { return [] }
        var files: [(URL, UInt64)] = []
        let cutoff = cutoff
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl" else { continue }
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let mtime = values.contentModificationDate, mtime >= cutoff
            else { continue }
            files.append((url, UInt64(values.fileSize ?? 0)))
        }
        return files
    }

    /// Re-reads everything from scratch. Call at launch and occasionally to
    /// prune old entries.
    func fullScan() {
        entries = []
        seen = []
        offsets = [:]
        for (url, _) in jsonlFiles() {
            guard let data = try? Data(contentsOf: url) else { continue }
            let consumed = parseChunk(data)
            offsets[url.path] = UInt64(consumed)
        }
        entries.sort { $0.date < $1.date }
    }

    /// Reads only bytes appended to known files (or new files) since the last
    /// scan. Returns true if any new entries were found.
    func tail() -> Bool {
        var found = false
        for (url, size) in jsonlFiles() {
            let offset = offsets[url.path] ?? 0
            if size < offset {
                // File truncated/rewritten — reread it fully (dedupe protects us).
                offsets[url.path] = 0
            }
            guard size > (offsets[url.path] ?? 0) else { continue }
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            let start = offsets[url.path] ?? 0
            do {
                try handle.seek(toOffset: start)
                guard let data = try handle.readToEnd(), !data.isEmpty else { continue }
                let consumed = parseChunk(data, countingFoundIn: &found)
                offsets[url.path] = start + UInt64(consumed)
            } catch { continue }
        }
        if found { entries.sort { $0.date < $1.date } }
        return found
    }

    /// Parses complete lines in `data`; returns the number of bytes consumed
    /// (up to and including the last newline, so partial trailing lines are
    /// left for the next tail).
    @discardableResult
    private func parseChunk(_ data: Data, countingFoundIn found: inout Bool) -> Int {
        let newline = UInt8(ascii: "\n")
        var consumed = 0
        var lineStart = data.startIndex
        for i in data.indices where data[i] == newline {
            let lineData = data[lineStart..<i]
            consumed = i - data.startIndex + 1
            lineStart = data.index(after: i)
            if let entry = parseLine(lineData) {
                entries.append(entry)
                found = true
            }
        }
        return consumed
    }

    private func parseChunk(_ data: Data) -> Int {
        var ignored = false
        return parseChunk(data, countingFoundIn: &ignored)
    }

    private func parseLine(_ lineData: Data.SubSequence) -> UsageEntry? {
        guard !lineData.isEmpty,
              let line = String(data: lineData, encoding: .utf8),
              line.contains("\"usage\""), line.contains("\"assistant\""),
              let obj = try? JSONSerialization.jsonObject(with: Data(lineData)) as? [String: Any],
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let timestampStr = obj["timestamp"] as? String
        else { return nil }

        let date = isoParser.date(from: timestampStr)
            ?? isoParserNoFrac.date(from: timestampStr)
            ?? Date.distantPast
        guard date >= cutoff else { return nil }

        let model = message["model"] as? String ?? "unknown"
        // Claude Code writes placeholder entries with model "<synthetic>" and no real usage.
        guard !model.hasPrefix("<") else { return nil }

        // Dedupe: streaming can write the same API message on multiple lines.
        let msgId = message["id"] as? String ?? ""
        let reqId = obj["requestId"] as? String ?? ""
        if !msgId.isEmpty || !reqId.isEmpty {
            let key = "\(msgId):\(reqId)"
            if seen.contains(key) { return nil }
            seen.insert(key)
        }

        let input = usage["input_tokens"] as? Int ?? 0
        let output = usage["output_tokens"] as? Int ?? 0
        let cacheRead = usage["cache_read_input_tokens"] as? Int ?? 0

        var write5m = 0
        var write1h = 0
        if let breakdown = usage["cache_creation"] as? [String: Any] {
            write5m = breakdown["ephemeral_5m_input_tokens"] as? Int ?? 0
            write1h = breakdown["ephemeral_1h_input_tokens"] as? Int ?? 0
        } else {
            write5m = usage["cache_creation_input_tokens"] as? Int ?? 0
        }

        let p = Pricing.forModel(model)
        let cost = (Double(input) * p.input
            + Double(output) * p.output
            + Double(cacheRead) * p.cacheRead
            + Double(write5m) * p.cacheWrite5m
            + Double(write1h) * p.cacheWrite1h) / 1_000_000

        return UsageEntry(
            date: date, model: model,
            input: input, output: output,
            cacheRead: cacheRead, cacheWrite5m: write5m, cacheWrite1h: write1h,
            cost: cost
        )
    }
}
