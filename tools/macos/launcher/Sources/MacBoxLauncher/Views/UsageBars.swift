import SwiftUI
import MacBoxLauncherCore

struct UsageBars: View {
    let model: any LauncherModel
    let frozen: WindowReadings?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var lastSettings: EffectiveSettings?
    @ViewState private var wasBusy = false
    private var language: UILanguage { model.language }

    var body: some View {
        let values = frozen ?? WindowReadings(model)
        let usage = values.usage
        let specs = model.specs
        let verdict = values.verdict
        let total = specs.unifiedMemoryBytes
        let game = usage.gameBytes ?? verdict?.estimatedGameBytes ?? 0
        let other = usage.otherAppsBytes
        let available = total - min(total, other)
        let free = usage.gameBytes != nil || verdict == nil ? usage.freeBytes : available - min(game, available)
        let source: L10nKey = usage.gameBytes != nil || verdict == nil ? .game :
            verdict?.isMeasured == true ? .gamePeak : .gameEstimate
        let used = game > available ? Double(game) + Double(other) : Double(total - min(total, free))
        let summary = language.number(used / 1_073_741_824) + " GB " + tr(.of, language) + " " + language.memory(total)

        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Text(tr(.memory, language)).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
                number(summary)
                    .help(game > available ? tr(.excess(language.memory(game - available)), language) : summary)
                Text("· " + specs.chipName)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            memory(game, other, total, specs.gpuWorkingSetLimitBytes)
            HStack(spacing: 0) {
                legend(.game, game, 86)
                    .help(tr(source, language))
                    .accessibilityLabel(tr(source, language) + " " + language.memory(game))
                legend(.other, other, 91)
                legend(.free, free, 78)
                number(tr(.gpuLimit, language) + " " + language.memory(specs.gpuWorkingSetLimitBytes))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .lineLimit(1)
            .font(.system(size: 11))
            .minimumScaleFactor(0.86)
            HStack(spacing: 16) {
                meter("CPU", usage.cpuLoad)
                meter("GPU", usage.gpuLoad)
            }
            .padding(.top, 4)
        }
        .font(.system(size: 12))
        .foregroundStyle(Color.primary.opacity(0.68))
        .monospacedDigit()
        .padding(14)
        .plate()
        .onChange(of: model.effective, initial: true) { lastSettings = model.effective }
        .onChange(of: model.session.isBusy, initial: true) { wasBusy = model.session.isBusy }
    }

    private func number(_ text: String) -> some View {
        // Roll digits on deliberate changes. Crossfade frequent telemetry to keep the
        // per-second refresh inexpensive even on a high refresh rate display.
        let roll = !reduced && (lastSettings != model.effective || wasBusy != model.session.isBusy)
        return Text(text)
            .contentTransition(roll ? .numericText() : .opacity)
            .animation(roll ? Motion.response : Motion.sample, value: text)
    }

    private func legend(_ label: L10nKey, _ bytes: UInt64, _ width: CGFloat) -> some View {
        number(tr(label, language) + " " + language.memory(bytes))
            .padding(.trailing, 4)
            .frame(width: width, alignment: .leading)
    }

    private func memory(_ game: UInt64, _ other: UInt64, _ total: UInt64, _ limit: UInt64) -> some View {
        let capacity = max(1, Double(total), Double(game) + Double(other))
        return ZStack(alignment: .leading) {
            Color.primary.opacity(0.10)
            fill((Double(game) + Double(other)) / capacity, opacity: 0.30)
            fill(Double(game) / capacity, opacity: 0.94)
            if limit > 0 {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: 2)
                        .offset(x: (proxy.size.width - 2) * Double(min(limit, total)) / capacity)
                }
            }
        }
        .frame(height: 8)
        .clipShape(.capsule)
        .accessibilityHidden(true)
    }

    private func fill(_ portion: Double, opacity: Double) -> some View {
        Color.primary.opacity(opacity)
            .scaleEffect(x: portion, anchor: .leading)
            .id(reduced ? portion : 0)
            .transition(.opacity)
            .animation(reduced ? Motion.fade : Motion.sample, value: portion)
    }

    private func meter(_ name: String, _ value: Double?) -> some View {
        let value = value.flatMap { $0.isFinite ? $0 : nil }
        let load = min(max(value ?? 0, 0), 1)
        return HStack(spacing: 8) {
            Text(name)
            ZStack(alignment: .leading) {
                Color.primary.opacity(0.1)
                fill(load, opacity: 0.62)
            }
            .frame(height: 4).clipShape(.capsule)
            .accessibilityHidden(true)
            number(value == nil ? "—" : language.number(load * 100, digits: 0) + "%")
                .frame(width: 36, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(value == nil ? tr(.na, language) : language.number(load * 100, digits: 0) + "%")
    }
}
