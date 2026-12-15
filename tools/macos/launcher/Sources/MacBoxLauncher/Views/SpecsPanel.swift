import SwiftUI
import MacBoxLauncherCore

struct MoreSettings: View {
    let model: any LauncherModel
    let logsFolder: URL
    let lastFPS: Double?
    let lastLog: URL?
    @ViewState private var badRepo = false
    @ViewState private var openFailed = false
    @ViewState private var lastWindow: DisplayMode?
    private var language: UILanguage { model.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let options = model.options, let settings = model.effective {
                VStack(spacing: 10) {
                    HStack {
                        Text(tr(.upscaler, language))
                        Spacer()
                        Picker(tr(.upscaler, language), selection: Binding(
                            get: { settings.upscaler }, set: { model.options?.upscaler = $0 }
                        )) {
                            Text(tr(.temporal, language)).tag(Upscaler.temporal)
                            Text(tr(.spatial, language)).tag(Upscaler.spatial)
                            Text(tr(.bilinear, language)).tag(Upscaler.bilinear)
                            Text(tr(.off, language)).tag(Upscaler.off)
                        }
                        .labelsHidden()
                        .help(tr(.upscalerHelp, language))
                    }
                    toggle(.retina, .retinaHelp, settings.retina) { model.options?.retina = $0 }
                    HStack {
                        Text(tr(.displayMode, language))
                        Spacer()
                        Picker(tr(.displayMode, language), selection: Binding(
                            get: { settings.display == .fullscreen },
                            set: { fullscreen in
                                if fullscreen {
                                    lastWindow = options.display
                                    model.options?.display = .fullscreen
                                } else {
                                    model.options?.display = lastWindow
                                    if model.effective?.display == .fullscreen {
                                        model.options?.display = .window(width: 1280, height: 720)
                                    }
                                }
                            }
                        )) {
                            Text(tr(.windowed, language)).tag(false)
                            Text(tr(.fullscreen, language)).tag(true)
                        }
                        .labelsHidden()
                    }
                }
                .disabled(model.session.isBusy)
                LabeledContent(tr(.fps, language),
                               value: lastFPS.map { language.number($0) + " FPS" } ?? tr(.noFPS, language))
                    .help(tr(.fpsHelp, language))
                Divider()
            }
            HStack {
                Text(tr(.logs, language))
                Spacer()
                Button(tr(.open, language)) {
                    do {
                        let resolved = LauncherPaths.resolved(logsFolder)
                        let gameDirectory = model.options?.gameDirectory
                            ?? model.options?.titleExecutable.deletingLastPathComponent()
                            ?? model.recentTitles.first?.deletingLastPathComponent()
                        guard LauncherPaths.refusal(for: resolved, gameDirectory: gameDirectory) == nil else {
                            openFailed = true
                            return
                        }
                        try FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
                        openFailed = !NSWorkspace.shared.open(resolved)
                    } catch {
                        openFailed = true
                    }
                }
                .help(logsFolder.path)
                if let lastLog {
                    Button(tr(.openLog, language)) {
                        openFailed = !NSWorkspace.shared.open(lastLog)
                    }
                    .buttonStyle(.link)
                    .help(lastLog.path)
                }
            }
            HStack {
                Text(tr(.repo, language))
                Spacer()
                if let url = model.repoRoot {
                    Text(url.lastPathComponent)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(url.path)
                }
                Button(tr(model.repoRoot == nil ? .locate : .change, language)) {
                    if let url = chooseFolder(.locate, language) { badRepo = !model.locateRepo(url) }
                }
                .disabled(model.session.isBusy)
            }
            if badRepo { Text(tr(.badRepo, language)) }
            if openFailed { Text(tr(.folderError, language)) }
            if let storageError = (model as? LiveLauncherModel)?.storageError {
                switch storageError {
                case .insideRepo(let root):
                    Text(tr(.storageInRepo(root.path), language)).foregroundStyle(.red)
                case .insideGameFolder(let folder):
                    Text(tr(.storageInGame(folder.path), language)).foregroundStyle(.red)
                }
            }
            Divider()
            SpecsPanel(specs: model.specs, language: language)
        }
        .labeledContentStyle(SettingsRow())
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.system(size: 12))
        .padding(20)
        .frame(width: 364)
        .presentationBackground(Color(nsColor: .windowBackgroundColor))
    }

    private func toggle(_ title: L10nKey, _ help: L10nKey, _ value: Bool,
                        set: @escaping @MainActor @Sendable (Bool) -> Void) -> some View {
        HStack {
            Text(tr(title, language))
            Spacer()
            Toggle(tr(title, language), isOn: Binding(get: { value }, set: set)).labelsHidden()
        }
        .help(tr(help, language))
    }
}

struct SpecsPanel: View {
    let specs: MacSpecs
    let language: UILanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(specs.chipName).fontWeight(.semibold)
                Spacer()
                Text("macOS " + specs.osVersion)
            }
            HStack {
                Text("CPU " + tr(.cores(specs.performanceCores + specs.efficiencyCores), language)
                      + " (\(specs.performanceCores)P + \(specs.efficiencyCores)E)")
                    .help(tr(.pcores(specs.performanceCores, specs.efficiencyCores), language))
                Spacer()
                Text("GPU " + (specs.gpuCores.map { tr(.cores($0), language) } ?? tr(.na, language)))
            }
            .foregroundStyle(.secondary)
            LabeledContent(tr(.ray, language), value: tr(specs.hardwareRayTracing ? .rtYes : .rtNo, language))
        }
    }
}

private struct SettingsRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            configuration.content.foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
