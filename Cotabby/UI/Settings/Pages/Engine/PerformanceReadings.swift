import Foundation

/// File overview:
/// Turns the stores behind the Performance sheet into points to draw and words to show. Pure, so gaps,
/// rounding and names are tested without drawing a chart.

/// One point of a line.
struct PerformancePoint: Identifiable, Equatable {
    /// Text, so a sample's number and a request's UUID both fit without shortening either.
    let id: String
    let date: Date
    let value: Double
    /// Points are joined only within a segment, so time that was not measured shows as a gap.
    var segment = 0

    /// The points a line cannot show, because they have nothing to be joined to.
    static func alone(in points: [Self]) -> [Self] {
        let sizes = points.reduce(into: [Int: Int]()) { $0[$1.segment, default: 0] += 1 }
        return points.filter { sizes[$0.segment] == 1 }
    }
}

struct SystemReadings {
    let samples: [SystemMetricSample]

    var cpu: [PerformancePoint] {
        samples.map { PerformancePoint(id: String($0.id), date: $0.timestamp, value: $0.cpuPercent) }
    }

    var memory: [PerformancePoint] {
        samples.map { PerformancePoint(id: String($0.id), date: $0.timestamp, value: Self.megabytes($0.footprintBytes)) }
    }

    /// A sample without a reading is left out rather than drawn as zero, and starts a new segment.
    var gpu: [PerformancePoint] {
        var segment = 0
        var points: [PerformancePoint] = []
        for sample in samples {
            guard let percent = sample.gpuPercent else {
                segment += 1
                continue
            }
            points.append(.init(id: String(sample.id), date: sample.timestamp, value: percent, segment: segment))
        }
        return points
    }

    var cpuLabel: String { samples.last.map { Self.percent($0.cpuPercent) } ?? "Measuring…" }

    var memoryLabel: String {
        samples.last.map { "\(Int(Self.megabytes($0.footprintBytes).rounded()).formatted()) MB" } ?? "Measuring…"
    }

    /// The first reading only sets a starting point, so having none is normal for a moment.
    var gpuLabel: String {
        if let percent = samples.last?.gpuPercent { return Self.percent(percent) }
        return samples.count >= 3 ? "No reading" : "Measuring…"
    }

    /// The whole Mac, to tell Cotabby's share from another app's.
    var allAppsNote: String? {
        guard let latest = samples.last else { return nil }
        let share = latest.deviceGPUPercent.map(Self.percent)
        let memory = latest.gpuMemoryBytes.map {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .memory) + " of graphics memory"
        }
        let parts = [share, memory].compactMap { $0 }
        return parts.isEmpty ? nil : "All apps: " + parts.joined(separator: ", ")
    }

    private static func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }
    private static func megabytes(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576 }
}

/// How suggestions fared, from counts that hold no text.
struct SuggestionCountWords {
    let counters: SuggestionQualityMetricsStore.Counters

    var isEmpty: Bool { counters.shown == 0 && counters.generated == 0 && counters.suppressedTotal == 0 }

    var title: String {
        guard let since = counters.firstRecordedAt else { return "Suggestions" }
        return "Suggestions since \(since.formatted(date: .abbreviated, time: .omitted))"
    }

    var accepted: String {
        let count = counters.acceptedSuggestions.formatted()
        guard let rate = counters.acceptanceRate else { return count }
        return "\(count) (\(Int((rate * 100).rounded()))%)"
    }

    /// The most common reasons, "low confidence 812, misspelled word 96".
    var heldBackReasons: String {
        // Several of the app's reasons read the same to a person, so those are counted together.
        var totals: [String: Int] = [:]
        for (key, count) in counters.suppressedByReason { totals[Self.reason(key), default: 0] += count }
        let ranked = totals.sorted { first, second in
            first.value == second.value ? first.key < second.key : first.value > second.value
        }
        return ranked.prefix(4).map { "\($0.key) \($0.value.formatted())" }.joined(separator: ", ")
    }

    static func reason(_ key: String) -> String {
        switch key {
        case "emptyGeneration", "normalizedToEmpty", "emptyUnattributed": return "nothing to add"
        case "duplicatesTrailingText", "echoesPrecedingText", "copiesPrecedingText": return "text already there"
        case "discardedStaleContext", "discardedAcceptEcho": return "you kept typing"
        case "discardedSelection": return "text was selected"
        case "explicitDismissal": return "dismissed"
        case "seamMisspelling", "leadingWordMisspelling": return "misspelled word"
        case "punctuationAfterSpace", "punctuationAfterTypedSpace", "seamJunkPunctuationRun": return "stray punctuation"
        default: return spelledOut(key)
        }
    }

    /// "lowConfidence" as "low confidence", so a reason added later still reads as words.
    private static func spelledOut(_ key: String) -> String {
        key.reduce(into: "") { words, character in
            if character.isUppercase, !words.isEmpty { words += " " }
            words += character.lowercased()
        }
    }
}
