import Foundation

/// What one meeting cost. Transcription is estimated from streamed audio;
/// the AI summary cost is the exact amount OpenRouter reports.
struct MeetingCost: Codable, Hashable {
    /// Audio streamed to Soniox, both streams together (me + others).
    var transcriptionSeconds: Double = 0
    var transcriptionUSD: Double = 0
    /// Sum of all summaries generated for this meeting (regenerating adds up).
    var summaryUSD: Double = 0
    var summaryTokens = 0

    var totalUSD: Double { transcriptionUSD + summaryUSD }

    /// Soniox real-time: $0.12 per hour of streamed audio (soniox.com/pricing, Oct 2026).
    static let sonioxUSDPerHour = 0.12

    static func transcription(seconds: Double) -> Double {
        seconds / 3600 * sonioxUSDPerHour
    }
}

/// Totals over a set of meetings.
struct CostTotals {
    var transcription: Double = 0
    var summary: Double = 0
    var meetings = 0
    var total: Double { transcription + summary }

    init(_ meetings: some Sequence<MeetingRecord>) {
        for meeting in meetings {
            guard let cost = meeting.cost else { continue }
            transcription += cost.transcriptionUSD
            summary += cost.summaryUSD
            self.meetings += 1
        }
    }

    enum Period: String, CaseIterable, Identifiable {
        case today = "Today", week = "Last 7 days", month = "This month", all = "All time"
        var id: String { rawValue }

        func contains(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
            switch self {
            case .today: calendar.isDate(date, inSameDayAs: now)
            case .week: date >= calendar.date(byAdding: .day, value: -7, to: now)!
            case .month: calendar.isDate(date, equalTo: now, toGranularity: .month)
            case .all: true
            }
        }
    }

    static func period(_ period: Period, in meetings: [MeetingRecord]) -> CostTotals {
        CostTotals(meetings.filter { period.contains($0.startedAt) })
    }
}

extension Double {
    /// $0.004, $0.12, $3.40
    var usdString: String {
        if self == 0 { return "$0" }
        if self < 0.01 { return String(format: "$%.3f", self) }
        return String(format: "$%.2f", self)
    }
}
