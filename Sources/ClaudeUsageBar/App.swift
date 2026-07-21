import SwiftUI
import ServiceManagement

enum MenuLabelMode: String, CaseIterable, Identifiable {
    case cost      // today's estimated cost
    case session   // official session-limit percentage
    case live      // live tokens in the current 5h block

    var id: String { rawValue }
    var title: String {
        switch self {
        case .cost: return "Today's cost"
        case .session: return "Session %"
        case .live: return "Live tokens"
        }
    }
}

final class UsageStore: ObservableObject {
    @Published var summary = UsageSummary()
    @Published var isRefreshing = false
    @Published var limits: [OfficialLimit] = []
    @Published var limitsError: String?
    @Published var limitsFetchedAt: Date?
    @Published var tokensPerMin: Int = 0
    @Published var lastActivity: Date?
    @Published var activeModelTokens: [String: Int] = [:]  // model -> tokens in last minute

    private let scanner = TranscriptScanner()
    private let queue = DispatchQueue(label: "usage.scanner", qos: .utility)
    private var timers: [Timer] = []

    // Limits-endpoint throttling: the OAuth usage API rate-limits aggressive
    // polling (Claude Code itself polls it too), so keep a floor between
    // fetches and honor 429 Retry-After.
    private var limitsFetchInFlight = false
    private var lastLimitsFetch = Date.distantPast
    private var limitsBackoffUntil = Date.distantPast

    init() {
        loadCachedLimits()
        refresh()
        // Live tail: cheap incremental read of appended transcript bytes.
        timers.append(Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.tailTick()
        })
        // Official limits (throttled internally) + day-rollover recompute.
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refreshLimits()
            self?.recompute()
        })
        // Occasional full rescan to prune >30d entries and catch rewrites.
        timers.append(Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            self?.refresh()
        })
    }

    var sessionPercent: Double? {
        limits.first { $0.kind == "session" }?.percent
    }

    func menuTitle(for mode: MenuLabelMode) -> String {
        switch mode {
        case .cost:
            return Format.cost(summary.todayCost)
        case .session:
            if let p = sessionPercent { return "\(Int(p))%" }
            return Format.cost(summary.todayCost)
        case .live:
            let tokens = summary.activeBlock?.tokens ?? 0
            return tokensPerMin > 0
                ? "\(Format.tokens(tokens)) ↑\(Format.tokens(tokensPerMin))"
                : Format.tokens(tokens)
        }
    }

    /// Full rescan (launch, manual refresh, 15-min housekeeping).
    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            self.scanner.fullScan()
            let summary = UsageSummary.compute(from: self.scanner.entries)
            let live = Self.liveStats(from: self.scanner.entries)
            DispatchQueue.main.async {
                self.summary = summary
                (self.tokensPerMin, self.lastActivity, self.activeModelTokens) = live
                self.isRefreshing = false
            }
        }
        refreshLimits(force: true)
    }

    private func tailTick() {
        queue.async { [weak self] in
            guard let self else { return }
            let foundNew = self.scanner.tail()
            let live = Self.liveStats(from: self.scanner.entries)
            let summary = foundNew ? UsageSummary.compute(from: self.scanner.entries) : nil
            DispatchQueue.main.async {
                if let summary { self.summary = summary }
                (self.tokensPerMin, self.lastActivity, self.activeModelTokens) = live
            }
        }
    }

    private func recompute() {
        queue.async { [weak self] in
            guard let self else { return }
            let summary = UsageSummary.compute(from: self.scanner.entries)
            DispatchQueue.main.async { self.summary = summary }
        }
    }

    /// `force` (user-initiated) skips the polling floor but still honors an
    /// active 429 backoff — retrying while rate-limited only extends it.
    func refreshLimits(force: Bool = false) {
        let now = Date()
        guard !limitsFetchInFlight,
              now >= limitsBackoffUntil,
              force || now.timeIntervalSince(lastLimitsFetch) >= 150
        else { return }
        limitsFetchInFlight = true
        lastLimitsFetch = now

        Task {
            do {
                let limits = try await OfficialUsage.fetchLimits()
                await MainActor.run {
                    self.limits = limits
                    self.limitsError = nil
                    self.limitsFetchedAt = Date()
                    self.limitsFetchInFlight = false
                    self.saveCachedLimits()
                }
            } catch {
                let backoff: TimeInterval
                if case OfficialUsageError.rateLimited(let retryAfter) = error {
                    backoff = max(retryAfter ?? 300, 300)
                } else {
                    backoff = 120
                }
                await MainActor.run {
                    self.limitsBackoffUntil = Date().addingTimeInterval(backoff)
                    self.limitsError = error.localizedDescription
                    self.limitsFetchInFlight = false
                }
            }
        }
    }

    // Persist last-good limits so a failed fetch (or app restart during an
    // API backoff) never blanks the plan-limit bars.
    private func saveCachedLimits() {
        if let data = try? JSONEncoder().encode(limits) {
            UserDefaults.standard.set(data, forKey: "cachedLimits")
            UserDefaults.standard.set(limitsFetchedAt, forKey: "cachedLimitsAt")
        }
    }

    private func loadCachedLimits() {
        guard let data = UserDefaults.standard.data(forKey: "cachedLimits"),
              let cached = try? JSONDecoder().decode([OfficialLimit].self, from: data)
        else { return }
        limits = cached
        limitsFetchedAt = UserDefaults.standard.object(forKey: "cachedLimitsAt") as? Date
    }

    /// Tokens consumed in the last minute (total and per model) + timestamp
    /// of most recent activity.
    private static func liveStats(from entries: [UsageEntry]) -> (Int, Date?, [String: Int]) {
        let oneMinuteAgo = Date().addingTimeInterval(-60)
        var tokens = 0
        var perModel: [String: Int] = [:]
        for e in entries.reversed() {
            if e.date < oneMinuteAgo { break }
            tokens += e.totalTokens
            perModel[e.model, default: 0] += e.totalTokens
        }
        return (tokens, entries.last?.date, perModel)
    }
}

@main
struct ClaudeUsageBarApp: App {
    @StateObject private var store: UsageStore
    @AppStorage("menuLabelMode") private var labelMode = MenuLabelMode.cost.rawValue

    init() {
        // CLI verification modes.
        if CommandLine.arguments.contains("--dump") {
            let scanner = TranscriptScanner()
            scanner.fullScan()
            let s = UsageSummary.compute(from: scanner.entries)
            print("entries(30d): \(scanner.entries.count)")
            print("today: \(Format.costPrecise(s.todayCost))  in=\(Format.tokens(s.todayInput)) out=\(Format.tokens(s.todayOutput)) cacheRead=\(Format.tokens(s.todayCacheRead)) cacheWrite=\(Format.tokens(s.todayCacheWrite))")
            for m in s.todayModels {
                print("  \(m.displayName): \(Format.costPrecise(m.cost)) (\(Format.tokens(m.tokens)) tok)")
            }
            if let b = s.activeBlock {
                print("active 5h block: \(b.start) -> \(b.end)  \(Format.costPrecise(b.cost)) (\(Format.tokens(b.tokens)) tok)")
            }
            print("7d: \(Format.costPrecise(s.cost7Days))   30d: \(Format.costPrecise(s.cost30Days))")
            exit(0)
        }
        if CommandLine.arguments.contains("--limits") {
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                do {
                    for limit in try await OfficialUsage.fetchLimits() {
                        let reset = limit.resetsAt?.formatted(date: .abbreviated, time: .shortened) ?? "?"
                        print("\(limit.label): \(Int(limit.percent))% [\(limit.severity)] resets \(reset)")
                    }
                } catch {
                    print("ERROR: \(error.localizedDescription)")
                }
                semaphore.signal()
            }
            semaphore.wait()
            exit(0)
        }

        _store = StateObject(wrappedValue: UsageStore())
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(store)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "asterisk")
                Text(store.menuTitle(for: MenuLabelMode(rawValue: labelMode) ?? .cost))
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)
    }
}
