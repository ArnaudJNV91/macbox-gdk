import SwiftUI
import MacBoxLauncherCore

struct VerdictBadge: View {
    let verdict: Verdict?
    let language: UILanguage

    @ViewState private var showingDetails = false

    var body: some View {
        if let verdict {
            let reasons = verdict.reasons.map(reasonText)
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
                Text(title).fontWeight(.semibold).fixedSize()
                Text(summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.90)
                    .help(reasons.joined(separator: " "))
                if !reasons.isEmpty {
                    Button(tr(.details, language), systemImage: "info.circle") { showingDetails = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .help(tr(.details, language))
                        .popover(isPresented: $showingDetails) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(title).font(.headline)
                                ForEach(reasons, id: \.self) { Text($0) }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 290, alignment: .leading)
                            .padding()
                        }
                }
            }
        } else {
            Text(tr(.awaitFolder, language)).foregroundStyle(.secondary)
        }
    }

    private var summary: String {
        switch verdict?.reasons.first {
        case .exceedsGPULimit: tr(.overGPU, language)
        case .exceedsMemory: tr(.overMemory, language)
        case let .some(reason): reasonText(reason)
        case nil: tr(.fits, language)
        }
    }

    private var title: String {
        switch verdict?.level {
        case .smooth: tr(.smooth, language)
        case .tight: tr(.tight, language)
        case .unstable: tr(.unstable, language)
        case nil: ""
        }
    }

    private var color: Color {
        switch verdict?.level {
        case .smooth: .green
        case .tight: .orange
        case .unstable: .red
        case nil: .secondary
        }
    }

    private var icon: String {
        switch verdict?.level {
        case .smooth: "checkmark.circle.fill"
        case .tight: "exclamationmark.triangle.fill"
        case .unstable: "exclamationmark.octagon.fill"
        case nil: "questionmark.circle"
        }
    }

    private func reasonText(_ reason: VerdictReason) -> String {
        switch reason {
        case .exceedsGPULimit(let needed, let limit): tr(.exGPU(language.memory(needed), language.memory(limit)), language)
        case .exceedsMemory(_, let available): tr(.exMemory(language.memory(available)), language)
        case .lowHeadroom(let percent): tr(.headroom(percent), language)
        case .rayTracingWithoutHardware: tr(.rtWarning, language)
        case .seriesXOnSmallGPU(let cores): tr(.heavy(cores), language)
        case .usingMeasuredPeak(let peak): tr(.measured(language.memory(peak)), language)
        }
    }
}
