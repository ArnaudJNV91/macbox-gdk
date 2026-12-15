import SwiftUI
import MacBoxLauncherCore

struct BottomBar: View {
    let model: any LauncherModel
    let logsFolder: URL
    let frozen: WindowReadings?
    @ViewState private var copied = false
    @ViewState private var copyFailed = false
    @ViewState private var showingMore = false
    @ViewState private var showingFailure = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var actions
    private var language: UILanguage { model.language }

    var body: some View {
        let command = model.commandLine()
        let verdict = if let frozen { frozen.verdict } else { model.verdict }
        VStack(spacing: 10) {
            status(verdict)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 20)
                .transition(.opacity)
                .animation(Motion.fade, value: verdict?.level)
                .animation(Motion.fade, value: model.session)
            if let log = (model as? LiveLauncherModel)?.stopWarningLog {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(tr(.stopSlow, language)).foregroundStyle(.secondary)
                    Spacer()
                    Button(tr(.openLog, language)) { NSWorkspace.shared.open(log) }.buttonStyle(.link)
                }
                .font(.system(size: 11))
            }
            GlassGroup {
                VStack(spacing: 10) {
                    primaryAction(available: command != nil && model.repoRoot != nil && model.options != nil)
                        .animation(reduced ? Motion.fade : Motion.response, value: model.session.isBusy)
                    HStack(spacing: 10) {
                        Button {
                            guard let command else { return }
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(command, forType: .string)
                            copyFailed = !copied
                        } label: {
                            Text(tr(copyFailed ? .copyFailed : copied ? .copied : .copy, language))
                                .frame(maxWidth: .infinity, minHeight: 18)
                        }
                        .disabled(command == nil)
                        .task(id: copied) {
                            guard copied else { return }
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            copied = false
                        }
                        .onChange(of: command) {
                            copied = false
                            copyFailed = false
                        }
                        Button { showingMore.toggle() } label: {
                            Text(tr(.advanced, language)).frame(maxWidth: .infinity, minHeight: 18)
                        }
                    }
                    .capsuleButton()
                    .popover(isPresented: $showingMore, attachmentAnchor: .point(.init(x: 0.55, y: 0)), arrowEdge: .top) {
                        MoreSettings(model: model, logsFolder: logsFolder, lastFPS: verdict?.lastAverageFPS,
                                     lastLog: (model as? LiveLauncherModel)?.lastLogURL)
                    }
                }
            }
        }
        .sheet(isPresented: $showingFailure) {
            if case let .failed(code, tail, url) = model.session {
                FailureView(code: code, tail: tail, url: url, language: language, storageMessage: storageMessage())
            }
        }
        .onChange(of: showingFailure) {
            if !showingFailure, case .failed = model.session {
                (model as? LiveLauncherModel)?.dismissResult()
            }
        }
    }

    private func storageMessage() -> String? {
        guard let error = (model as? LiveLauncherModel)?.storageError else { return nil }
        switch error {
        case .insideRepo(let root): return tr(.storageInRepo(root.path), language)
        case .insideGameFolder(let folder): return tr(.storageInGame(folder.path), language)
        }
    }

    @ViewBuilder private func status(_ verdict: Verdict?) -> some View {
        switch model.session {
        case .idle:
            VerdictBadge(verdict: verdict, language: language)
                .id(verdict?.level)
                .transition(.opacity)
        case .running:
            Label(tr(.running, language), systemImage: "play.fill")
        case .precompiling:
            Label(tr(.precompile, language), systemImage: "cube")
        case .stopping:
            Label(tr(.stopping, language), systemImage: "stop.fill")
        case .finished(let summary):
            HStack {
                Label(tr(.finished, language), systemImage: "checkmark.circle")
                if let fps = summary.averageFPS {
                    Text(language.number(fps) + " FPS").foregroundStyle(.secondary)
                        .help(tr(.fps, language))
                }
            }
        case .failed(let code, _, _):
            HStack {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                Text(tr(.failed, language)).fontWeight(.semibold)
                Text(tr(.exit(String(code)), language)).foregroundStyle(.secondary)
                Spacer()
                Button(tr(.viewLog, language)) { showingFailure = true }.buttonStyle(.link)
            }
        }
    }

    @ViewBuilder private func primaryAction(available: Bool) -> some View {
        let busy = model.session.isBusy
        let action = Button {
            Motion.perform {
                if busy { model.stop() } else { model.play() }
            }
        } label: {
            HStack(spacing: 12) {
                if case .precompiling = model.session {
                    ProgressView().controlSize(.small).tint(.white)
                        .accessibilityHidden(true)
                    Text(tr(.cancel, language))
                } else {
                    Text(tr(model.session == .stopping ? .stopping : busy ? .stop : .play, language))
                        .contentTransition(.opacity)
                }
            }
            .font(.system(size: 15, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .keyboardShortcut(busy ? nil : .defaultAction)
        .disabled(model.session == .stopping || (!busy && !available))
        .tint(model.session == .running || model.session == .stopping ? .red : Color.accentColor)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        if #available(macOS 26, *) {
            action.buttonStyle(.glassProminent).glassEffectID("session", in: actions)
        } else {
            action.buttonStyle(.borderedProminent)
        }
    }
}
