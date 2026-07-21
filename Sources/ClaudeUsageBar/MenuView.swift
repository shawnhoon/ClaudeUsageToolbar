import SwiftUI
import ServiceManagement

extension Color {
    /// Anthropic's brand terracotta ("Claude orange", #D97757).
    static let claude = Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255)
}

struct MenuView: View {
    @EnvironmentObject var store: UsageStore
    @AppStorage("menuLabelMode") private var labelMode = MenuLabelMode.cost.rawValue
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            limitsSection
            Divider()
            liveSection
            Divider()
            todaySection
            if let block = store.summary.activeBlock {
                Divider()
                blockSection(block)
            }
            Divider()
            historySection
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 310)
        .tint(.claude)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "asterisk")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.claude)
            Text("Claude Code Usage")
                .font(.headline)
            Spacer()
            if store.isRefreshing {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    store.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Refresh")
            }
        }
    }

    // MARK: Official plan limits

    private var limitsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Plan limits")
                    .font(.subheadline).fontWeight(.semibold)
                Spacer()
                if let at = store.limitsFetchedAt, Date().timeIntervalSince(at) > 180 {
                    Text("as of \(at.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if store.limits.isEmpty {
                Text(store.limitsError ?? "Loading…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.limits) { limit in
                    limitRow(limit)
                }
                if let error = store.limitsError {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func limitRow(_ limit: OfficialLimit) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(limit.label)
                    .font(.caption)
                Spacer()
                if let resets = limit.resetsAt {
                    Text("resets \(resetText(resets))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text("\(Int(limit.percent))%")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(limitColor(limit))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(limitColor(limit))
                        .frame(width: max(3, geo.size.width * min(limit.percent, 100) / 100))
                }
            }
            .frame(height: 5)
        }
    }

    private func limitColor(_ limit: OfficialLimit) -> Color {
        if limit.severity == "critical" || limit.percent >= 90 { return .red }
        if limit.severity == "warning" || limit.percent >= 70 { return .orange }
        return .claude
    }

    private func resetText(_ date: Date) -> String {
        let remaining = date.timeIntervalSinceNow
        let time = date.formatted(date: remaining > 86400 ? .abbreviated : .omitted,
                                  time: .shortened)
        if remaining <= 0 { return time }
        let hours = Int(remaining) / 3600
        let mins = (Int(remaining) % 3600) / 60
        let countdown = hours > 0 ? "\(hours)h \(mins)m" : "\(mins)m"
        return "\(time) (\(countdown))"
    }

    // MARK: Live ticker

    private var liveSection: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isActiveNow ? Color.green : Color.gray.opacity(0.5))
                .frame(width: 7, height: 7)
            if store.tokensPerMin > 0 {
                Text("\(Format.tokens(store.tokensPerMin)) tok/min")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .monospacedDigit()
            } else {
                Text("Idle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let last = store.lastActivity {
                Text("last activity \(last.formatted(date: .omitted, time: .standard))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var isActiveNow: Bool {
        guard let last = store.lastActivity else { return false }
        return Date().timeIntervalSince(last) < 120
    }

    // MARK: Today (cost estimate)

    private var todaySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today")
                    .font(.subheadline).fontWeight(.semibold)
                Text("est. API cost")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(Format.costPrecise(store.summary.todayCost))
                    .font(.title2).fontWeight(.bold)
                    .monospacedDigit()
                    .foregroundStyle(Color.claude)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                GridRow {
                    statCell("Input", store.summary.todayInput)
                    statCell("Output", store.summary.todayOutput)
                }
                GridRow {
                    statCell("Cache read", store.summary.todayCacheRead)
                    statCell("Cache write", store.summary.todayCacheWrite)
                }
            }

            if !store.summary.todayModels.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(store.summary.todayModels) { m in
                        modelRow(m)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func modelRow(_ m: ModelUsage) -> some View {
        let liveTokens = store.activeModelTokens[m.model] ?? 0
        let isActive = liveTokens > 0
        return HStack(spacing: 5) {
            ZStack {
                if isActive {
                    // Soft glow behind the dot for actively-consuming models.
                    Circle()
                        .fill(Color.green.opacity(0.3))
                        .frame(width: 11, height: 11)
                }
                Circle()
                    .fill(isActive ? Color.green : Color.claude.opacity(0.45))
                    .frame(width: 5, height: 5)
            }
            .frame(width: 11)
            Text(m.displayName)
                .font(.caption)
                .fontWeight(isActive ? .semibold : .regular)
            if isActive {
                Text("↑\(Format.tokens(liveTokens))/min")
                    .font(.system(size: 9, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.green)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }
            Spacer()
            Text("\(Format.tokens(m.tokens)) tok")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Format.costPrecise(m.cost))
                .font(.caption)
                .monospacedDigit()
        }
    }

    private func blockSection(_ block: BlockUsage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Current 5h block")
                    .font(.subheadline).fontWeight(.semibold)
                Spacer()
                Text(Format.costPrecise(block.cost))
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            HStack {
                Text("\(Format.tokens(block.tokens)) tokens")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("ends \(block.end.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Last 7 days")
                    .font(.subheadline).fontWeight(.semibold)
                Spacer()
                Text(Format.costPrecise(store.summary.cost7Days))
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            barChart
            HStack {
                Text("Last 30 days")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(Format.costPrecise(store.summary.cost30Days))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var barChart: some View {
        let days = store.summary.last7Days.sorted { $0.day < $1.day }
        let maxCost = max(days.map(\.cost).max() ?? 1, 0.01)
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(days) { d in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Calendar.current.isDateInToday(d.day) ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        .frame(height: max(4, 36 * d.cost / maxCost))
                        .help("\(d.day.formatted(date: .abbreviated, time: .omitted)): \(Format.costPrecise(d.cost))")
                    Text(d.day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 8))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 50)
    }

    private func statCell(_ label: String, _ value: Int) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Format.tokens(value))
                .font(.caption)
                .monospacedDigit()
        }
        .gridColumnAlignment(.leading)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("MENU BAR DISPLAY")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .kerning(0.5)
                Picker("", selection: $labelMode) {
                    ForEach(MenuLabelMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }
            HStack {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .font(.caption)
                    .toggleStyle(.checkbox)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Spacer()
                Text("updated \(store.summary.lastUpdated.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .font(.caption)
            }
        }
    }
}
