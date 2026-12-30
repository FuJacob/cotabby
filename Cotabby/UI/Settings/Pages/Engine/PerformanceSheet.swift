import Charts
import SwiftUI

/// File overview:
/// "Speed, memory and accepted suggestions": what Cotabby uses right now, how its suggestions fared, and
/// how long recent ones took. The Mac is measured only while this is open.
struct PerformanceSheet: View {
    @ObservedObject var settings: SuggestionSettingsModel
    @ObservedObject var system: SystemMetricsStore
    @ObservedObject var quality: SuggestionQualityMetricsStore
    @ObservedObject var requests: PerformanceMetricsStore

    @State private var isConfirmingReset = false
    @State private var isConfirmingClear = false

    var body: some View {
        SettingsSheet(title: "Performance", contentHeight: 440) {
            systemGroup
            countsGroup
            responseGroup
        }
        .onAppear(perform: system.beginSampling)
        .onDisappear(perform: system.endSampling)
    }

    // MARK: - Right now

    private var systemGroup: some View {
        let readings = SystemReadings(samples: system.samples)
        return SettingsGroup(title: "Right now", isFirst: true) {
            PerformanceLine(title: "CPU", value: readings.cpuLabel, points: readings.cpu, minimumTop: 100)
            PerformanceLine(title: "Memory", value: readings.memoryLabel, points: readings.memory, minimumTop: 128)
            PerformanceLine(
                title: "GPU", value: readings.gpuLabel, points: readings.gpu, minimumTop: 100, note: readings.allAppsNote
            )
            EngineNote(text: "Cotabby's own use, measured every second while this is open. CPU can pass 100% when several " +
                "cores are busy. Apple Intelligence and endpoints run outside Cotabby, so they don't show here.")
        }
    }

    // MARK: - Accepted suggestions

    private var countsGroup: some View {
        let words = SuggestionCountWords(counters: quality.counters)
        return SettingsGroup(title: words.title) {
            if words.isEmpty {
                EngineNote(text: "Counts appear after your first suggestion.")
            } else {
                EngineRow(title: "Shown") { Text(quality.counters.shown.formatted()) }
                EngineRow(title: "Accepted") { Text(words.accepted) }
                EngineRow(title: "Written by the model") { Text(quality.counters.generated.formatted()) }
                if quality.counters.suppressedTotal > 0 {
                    EngineRow(title: "Held back", note: words.heldBackReasons) {
                        Text(quality.counters.suppressedTotal.formatted())
                    }
                }
                EngineRow(title: "Start counting again") {
                    Button("Reset…") { isConfirmingReset = true }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("Reset suggestion counts")
                }
            }
        }
        .confirmationDialog("Start counting again?", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("Reset Counts", role: .destructive, action: quality.reset)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All of these counts go back to zero. This can't be undone.")
        }
    }

    // MARK: - Response times

    private var responseGroup: some View {
        SettingsGroup(title: "Response times, last \(PerformanceMetricsStore.maximumEntries)") {
            SettingsSwitchRow(
                item: .performanceTracking,
                isOn: settings.binding(\.isPerformanceTrackingEnabled) { $0.setPerformanceTrackingEnabled($1) }
            )
            if let latest = requests.entries.last {
                PerformanceLine(
                    title: "Latest", value: "\(latest.latencyMs) ms", points: responsePoints, minimumTop: 100
                )
                requestTable
                EngineRow(title: "\(requests.entries.count) recorded") {
                    Button("Clear list…") { isConfirmingClear = true }.buttonStyle(.designQuiet)
                }
            } else {
                EngineNote(text: settings.isPerformanceTrackingEnabled
                    ? "Nothing recorded yet. Type somewhere to get a suggestion."
                    : "Turn this on to see how fast each suggestion was.")
            }
        }
        .confirmationDialog("Clear the list of response times?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear List", role: .destructive, action: requests.clear)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }

    private var responsePoints: [PerformancePoint] {
        requests.entries.map { .init(id: $0.id.uuidString, date: $0.timestamp, value: Double($0.latencyMs)) }
    }

    private var requestTable: some View {
        VStack(spacing: 0) {
            RequestTableRow(time: "Time", model: "Model", took: "Took")
                .font(DesignFont.caption)
                .foregroundStyle(DesignColor.textSecondary)
                .accessibilityHidden(true)
            // Newest first, which is the one somebody opening this wants.
            ForEach(requests.entries.reversed()) { entry in
                RequestTableRow(
                    time: entry.timestamp.formatted(date: .omitted, time: .standard),
                    model: RuntimeModelCatalog.displayName(for: entry.modelName), took: "\(entry.latencyMs) ms"
                )
                .font(DesignFont.body)
                .foregroundStyle(DesignColor.text)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct RequestTableRow: View {
    let time: String
    let model: String
    let took: String

    var body: some View {
        HStack(spacing: DesignSpacing.medium) {
            Text(time).monospacedDigit().frame(width: 118, alignment: .leading)
            Text(model).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            Text(took).monospacedDigit().frame(width: 90, alignment: .trailing)
        }
        .frame(minHeight: 28)
    }
}

/// A name, its latest value, and a line of how it got there.
private struct PerformanceLine: View {
    let title: String
    let value: String
    let points: [PerformancePoint]
    /// The top of the scale is at least this, so small changes do not look like spikes.
    let minimumTop: Double
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer(minLength: DesignSpacing.medium)
                Text(value).monospacedDigit()
            }
            .font(DesignFont.body)
            .foregroundStyle(DesignColor.text)
            if !points.isEmpty { chart }
            if let note {
                Text(note).font(DesignFont.caption).monospacedDigit().foregroundStyle(DesignColor.textSecondary)
            }
        }
        .padding(.vertical, DesignSpacing.small)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([value, note].compactMap { $0 }.joined(separator: ". "))
    }

    private var chart: some View {
        Chart {
            ForEach(points) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value(title, point.value),
                    series: .value("Segment", point.segment)
                )
                .foregroundStyle(DesignColor.brand)
                .interpolationMethod(.monotone)
            }
            // A line needs two points. Without a dot, a first reading leaves the chart empty.
            ForEach(PerformancePoint.alone(in: points)) { point in
                PointMark(x: .value("Time", point.date), y: .value(title, point.value))
                    .foregroundStyle(DesignColor.brand)
                    .symbolSize(16)
            }
        }
        .chartYScale(domain: 0...top)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 2)) { _ in
                AxisGridLine().foregroundStyle(DesignColor.divider)
                AxisValueLabel().font(DesignFont.footnote).foregroundStyle(DesignColor.textSecondary)
            }
        }
        .frame(height: 64)
    }

    private var top: Double { max(minimumTop, (points.map(\.value).max() ?? 0) * 1.2) }
}
