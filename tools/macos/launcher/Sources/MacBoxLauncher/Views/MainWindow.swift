import SwiftUI
import MacBoxLauncherCore

struct MainWindow: View {
    let model: any LauncherModel
    var updatesOffscreen = false
    var logsFolder = URL.libraryDirectory.appending(path: "Logs/MacBox Launcher", directoryHint: .isDirectory)
    @Environment(\.accessibilityReduceTransparency) private var opaque

    @ViewState private var frozen: WindowReadings?

    var body: some View {
        VStack(spacing: 14) {
            OptionsPanel(model: model)
                .disabled(model.session.isBusy)
            UsageBars(model: model, frozen: frozen)
            BottomBar(model: model, logsFolder: logsFolder, frozen: frozen)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            WindowVisibility { visible in
                guard !updatesOffscreen, visible == (frozen != nil) else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    frozen = visible ? nil : WindowReadings(model)
                }
            }
        }
        .containerBackground(opaque ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) :
                                AnyShapeStyle(.ultraThinMaterial), for: .window)
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) { languageMenu }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .primaryAction) { languageMenu }
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .environment(\.locale, model.language.locale)
    }

    private var languageMenu: some View {
        Menu {
            Picker(tr(.language, model.language), selection: Binding(
                get: { model.language },
                set: { newValue in
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { model.language = newValue }
                }
            )) {
                ForEach(UILanguage.allCases, id: \.self) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(model.language.rawValue.uppercased()).font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .controlSize(.small)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 22)
        .menuGlass()
        .help(tr(.language, model.language))
        .accessibilityLabel(tr(.language, model.language))
        .accessibilityValue(model.language.displayName)
    }
}

// Stop observing live values while occluded. The model's sampler keeps running.
struct WindowReadings {
    let usage: LiveUsage
    let verdict: Verdict?

    @MainActor init(_ model: any LauncherModel) {
        usage = model.usage
        verdict = model.verdict
    }
}

private struct WindowVisibility: NSViewRepresentable {
    let update: (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.update = update
        return view
    }

    func updateNSView(_ view: Observer, context: Context) {
        view.update = update
    }

    final class Observer: NSView {
        var update: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            guard let window else { return }
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }

        @objc private func visibilityChanged() {
            guard let window else { return }
            update?(window.occlusionState.contains(.visible))
        }
    }
}
