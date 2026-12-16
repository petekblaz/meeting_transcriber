import SwiftUI

/// Table: Today / Last 7 days / This month / All time × transcription, AI, total.
struct CostBreakdownView: View {
    let meetings: [MeetingRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Costs").font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("Meetings")
                    Text("Transcription")
                    Text("AI notes")
                    Text("Total")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(CostTotals.Period.allCases) { period in
                    let totals = CostTotals.period(period, in: meetings)
                    GridRow {
                        Text(period.rawValue)
                        Text("\(totals.meetings)").foregroundStyle(.secondary)
                        Text(totals.transcription.usdString)
                        Text(totals.summary.usdString)
                        Text(totals.total.usdString).bold()
                    }
                    .monospacedDigit()
                }
            }
            Text("Transcription is estimated: Soniox real-time costs $\(String(format: "%.2f", MeetingCost.sonioxUSDPerHour)) per hour per stream, and each call uses 2 streams (you + others). AI notes are the exact amounts reported by OpenRouter.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(width: 440)
    }
}

/// One line for a meeting: "$0.031 · transcription $0.030 · AI $0.001".
struct MeetingCostLine: View {
    let cost: MeetingCost?

    var body: some View {
        if let cost {
            Text("Cost \(cost.totalUSD.usdString) · transcription \(cost.transcriptionUSD.usdString) · AI notes \(cost.summaryUSD.usdString)")
                .monospacedDigit()
                .help("\(Int(cost.transcriptionSeconds / 60)) min of audio streamed (both streams), \(cost.summaryTokens) AI tokens")
        }
    }
}

/// Sidebar footer in the Meetings window: this month's total, click for the breakdown.
struct CostFooter: View {
    @Environment(AppState.self) private var state
    @State private var showBreakdown = false

    var body: some View {
        let month = CostTotals.period(.month, in: state.store.meetings)
        Button {
            showBreakdown.toggle()
        } label: {
            HStack {
                Image(systemName: "dollarsign.circle")
                Text("This month")
                Spacer()
                Text(month.total.usdString).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .popover(isPresented: $showBreakdown, arrowEdge: .top) {
            CostBreakdownView(meetings: state.store.meetings)
        }
    }
}
