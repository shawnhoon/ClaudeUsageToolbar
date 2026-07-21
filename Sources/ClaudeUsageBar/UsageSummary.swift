import Foundation

struct ModelUsage: Identifiable {
    let model: String
    var cost: Double
    var tokens: Int
    var id: String { model }

    // "claude-opus-4-8" -> "Opus 4.8", "claude-haiku-4-5-20251001" -> "Haiku 4.5"
    var displayName: String {
        var name = model
        if name.hasPrefix("claude-") { name.removeFirst("claude-".count) }
        var words: [String] = []
        var version: [String] = []
        for part in name.split(separator: "-") {
            if part.first?.isNumber == true {
                if part.count < 8 { version.append(String(part)) }  // skip date suffixes
            } else {
                words.append(part.capitalized)
            }
        }
        if !version.isEmpty { words.append(version.joined(separator: ".")) }
        return words.joined(separator: " ")
    }
}

struct DayUsage: Identifiable {
    let day: Date
    var cost: Double
    var tokens: Int
    var id: Date { day }
}

struct BlockUsage {
    let start: Date
    let end: Date
    var cost: Double
    var tokens: Int
}

struct UsageSummary {
    var todayCost: Double = 0
    var todayInput: Int = 0
    var todayOutput: Int = 0
    var todayCacheRead: Int = 0
    var todayCacheWrite: Int = 0
    var todayModels: [ModelUsage] = []
    var activeBlock: BlockUsage?
    var last7Days: [DayUsage] = []
    var cost7Days: Double = 0
    var cost30Days: Double = 0
    var lastUpdated: Date = .distantPast

    static func compute(from entries: [UsageEntry], now: Date = Date()) -> UsageSummary {
        var summary = UsageSummary()
        summary.lastUpdated = now
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)

        var models: [String: ModelUsage] = [:]
        var days: [Date: DayUsage] = [:]

        for e in entries {
            summary.cost30Days += e.cost

            let day = cal.startOfDay(for: e.date)
            if now.timeIntervalSince(day) < 7 * 86400 + 86400 {
                days[day, default: DayUsage(day: day, cost: 0, tokens: 0)].cost += e.cost
                days[day]?.tokens += e.totalTokens
            }

            if e.date >= todayStart {
                summary.todayCost += e.cost
                summary.todayInput += e.input
                summary.todayOutput += e.output
                summary.todayCacheRead += e.cacheRead
                summary.todayCacheWrite += e.cacheWrite5m + e.cacheWrite1h
                models[e.model, default: ModelUsage(model: e.model, cost: 0, tokens: 0)].cost += e.cost
                models[e.model]?.tokens += e.totalTokens
            }
        }

        summary.todayModels = models.values.sorted { $0.cost > $1.cost }
        let sortedDays = days.values.sorted { $0.day > $1.day }.prefix(7)
        summary.last7Days = Array(sortedDays)
        summary.cost7Days = sortedDays.reduce(0) { $0 + $1.cost }
        summary.activeBlock = Self.activeBlock(entries: entries, now: now)
        return summary
    }

    /// Claude Code rate limits work in 5-hour blocks anchored to the start of
    /// activity (floored to the hour). Walk entries and keep the block that is
    /// still open at `now`, if any.
    private static func activeBlock(entries: [UsageEntry], now: Date) -> BlockUsage? {
        let blockLength: TimeInterval = 5 * 3600
        let cal = Calendar.current

        var blockStart: Date?
        var lastDate: Date?
        var cost: Double = 0
        var tokens = 0

        for e in entries {
            if let bs = blockStart, let ld = lastDate,
               e.date.timeIntervalSince(bs) < blockLength,
               e.date.timeIntervalSince(ld) < blockLength {
                cost += e.cost
                tokens += e.totalTokens
            } else {
                // Start a new block at this entry, floored to the hour.
                var comps = cal.dateComponents([.year, .month, .day, .hour], from: e.date)
                comps.minute = 0
                blockStart = cal.date(from: comps) ?? e.date
                cost = e.cost
                tokens = e.totalTokens
            }
            lastDate = e.date
        }

        guard let bs = blockStart, let ld = lastDate,
              now.timeIntervalSince(bs) < blockLength,
              now.timeIntervalSince(ld) < blockLength
        else { return nil }

        return BlockUsage(start: bs, end: bs.addingTimeInterval(blockLength), cost: cost, tokens: tokens)
    }
}

enum Format {
    static func cost(_ value: Double) -> String {
        value < 10 ? String(format: "$%.2f", value) : String(format: "$%.0f", value.rounded())
    }

    static func costPrecise(_ value: Double) -> String {
        String(format: "$%.2f", value)
    }

    static func tokens(_ value: Int) -> String {
        switch value {
        case 1_000_000...: return String(format: "%.1fM", Double(value) / 1_000_000)
        case 1_000...: return String(format: "%.1fK", Double(value) / 1_000)
        default: return "\(value)"
        }
    }
}
