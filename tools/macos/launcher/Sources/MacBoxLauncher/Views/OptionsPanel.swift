import SwiftUI
import MacBoxLauncherCore

@MainActor func chooseFolder(_ title: L10nKey, _ language: UILanguage) -> URL? {
    let panel = NSOpenPanel()
    panel.title = tr(title, language)
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = false
    return panel.runModal() == .OK ? panel.url : nil
}

struct OptionsPanel: View {
    let model: any LauncherModel
    @ViewState private var missingExecutable = false
    @ViewState private var badRepo = false
    private var language: UILanguage { model.language }

    var body: some View {
        gameFolder
        if model.repoRoot == nil {
            HStack {
                Text(tr(badRepo ? .badRepo : .repoHelp, language))
                Spacer()
                Button(tr(.locate, language)) {
                    if let url = chooseFolder(.locate, language) { badRepo = !model.locateRepo(url) }
                }
                .capsuleButton()
            }
        }
        if let options = model.options, let settings = model.effective {
            preset(options, settings)
            GlassGroup {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        tile(.fg, .fgHelp, "square.on.square", settings.frameGeneration) {
                            model.options?.frameGeneration = $0
                        }
                        let rt = model.specs.hardwareRayTracing
                        tile(.ray, rt ? .rayHelp : .rtWarning, "sun.max", rt && settings.rayTracing) {
                            model.options?.rayTracing = $0
                        }
                        .disabled(!rt)
                        .help(tr(rt ? .rayHelp : .rtWarning, language))
                    }
                    HStack(spacing: 10) {
                        tile(.hud, .hudHelp, "gauge.with.dots.needle.67percent", settings.fpsHUD) {
                            model.options?.fpsHUD = $0
                        }
                        tile(.shaders, .shadersHelp, "cube", options.precompileShaders) {
                            model.options?.precompileShaders = $0
                        }
                    }
                }
            }
            selectors(settings)
        } else {
            Text(tr(missingExecutable ? .noExeHelp : .empty, language))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectExecutable(_ url: URL) {
        // Recents and open menus can outlive the file they point to.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            model.options = nil
            missingExecutable = true
            return
        }
        model.chooseTitle(url)
        missingExecutable = model.options == nil
    }

    private var gameFolder: some View {
        let executable = model.options?.titleExecutable
        let name = executable?.deletingPathExtension().lastPathComponent
        let title: String = if let name {
            name.lowercased() == "main" ? tr(.myGame, language) : name
        } else {
            tr(.gameFolder, language)
        }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Menu {
                    Section(tr(.recent, language)) {
                        ForEach(model.recentTitles, id: \.self) { url in
                            Button(url.path) { selectExecutable(url) }
                        }
                    }
                } label: {
                    Text(title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .disabled(model.recentTitles.isEmpty)
                .fixedSize(horizontal: false, vertical: true)
                .help(tr(.recent, language) + (executable.map { "\n" + $0.path } ?? ""))
                .accessibilityLabel(title + ", " + tr(.recent, language))

                if let executable {
                    let directory = model.options?.gameDirectory ?? executable.deletingLastPathComponent()
                    let path = directory.lastPathComponent + " / " + executable.lastPathComponent
                    if model.executableCandidates.count > 1 {
                        Menu {
                            Picker(tr(.exe, language), selection: Binding(
                                get: { executable }, set: { selectExecutable($0) }
                            )) {
                                ForEach(model.executableCandidates, id: \.self) { url in
                                    Text(url.lastPathComponent).tag(url)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Text(path).lineLimit(1).truncationMode(.middle)
                        }
                        .menuStyle(.borderlessButton)
                        .help(tr(.exeHelp, language) + "\n" + executable.path)
                    } else {
                        Text(path).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary).help(executable.path)
                    }
                } else if missingExecutable {
                    Text(tr(.noExe, language)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(tr(executable == nil ? .choose : .change, language)) {
                guard let folder = chooseFolder(.gameFolder, language) else { return }
                model.chooseGameFolder(folder)
                missingExecutable = model.executableCandidates.isEmpty
            }
            .capsuleButton()
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .plate()
        .onChange(of: executable) { if executable != nil { missingExecutable = false } }
    }

    private func preset(_ options: LaunchOptions, _ settings: EffectiveSettings) -> some View {
        let base = presetName(settings.preset)
        let help: L10nKey = settings.isCustom ? .customHelp(base) :
            options.preset == .auto ? .autoHelp(base) : .presetHelp
        @MainActor func apply(_ preset: Preset) {
            var reset = LaunchOptions(titleExecutable: options.titleExecutable)
            reset.gameDirectory = options.gameDirectory
            reset.preset = preset
            reset.precompileShaders = options.precompileShaders
            model.options = reset
        }
        return VStack(spacing: 5) {
            HStack {
                caption(.preset)
                Spacer()
                if settings.isCustom {
                    Text(tr(.custom, language)).foregroundStyle(.secondary)
                    Button(tr(.reset, language)) { apply(options.preset) }.buttonStyle(.link)
                }
            }
            .font(.system(size: 11))
            .frame(height: 14)
            PresetControl(selection: options.preset, language: language, name: presetName, apply: apply)
            .help(tr(help, language))
        }
    }

    private func tile(_ key: L10nKey, _ help: L10nKey, _ icon: String, _ on: Bool,
                      set: @escaping @MainActor (Bool) -> Void) -> some View {
        let detail: L10nKey = switch key {
        case .fg: on ? .fgOn : .fgOff
        case .shaders: on ? .beforePlay : .disabled
        case .ray where !model.specs.hardwareRayTracing: .rtNo
        default: on ? .enabled : .disabled
        }
        return Button {
            Motion.perform { set(!on) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(on ? Color.white : Color.primary)
                    .frame(width: 32, height: 32)
                    .background(on ? Color.accentColor : Color(nsColor: .controlBackgroundColor).opacity(0.72), in: .circle)
                    .animation(Motion.fade, value: on)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr(key, language)).fontWeight(.semibold)
                    Text(tr(detail, language))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .contentTransition(.opacity).animation(Motion.fade, value: on)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .frame(height: 58)
        }
        .buttonStyle(TileStyle())
        .help(tr(help, language))
        .accessibilityLabel(tr(key, language))
        .accessibilityValue(tr(detail, language))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func caption(_ title: L10nKey) -> some View {
        Text(tr(title, language)).font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary).padding(.leading, 4)
    }

    private func selectors(_ settings: EffectiveSettings) -> some View {
        let resolution = switch settings.display {
        case .fullscreen: tr(.fullscreen, language)
        case .window(let width, let height): "\(width)×\(height) px"
        }
        let texture = settings.textureBudget == .unlimited ? tr(.unlimited, language) : "\(settings.textureBudget.rawValue) px"
        return GlassGroup {
            HStack(spacing: 10) {
                popUp(.console, .consoleHelp, settings.console == .seriesS ? "Series S" : "Series X", settings.console, set: { model.options?.console = $0 }) {
                    Text("Series S").tag(ConsoleProfile.seriesS)
                    Text("Series X").tag(ConsoleProfile.seriesX)
                }
                popUp(.resolution, .resolutionHelp, resolution, settings.display, set: { model.options?.display = $0 }) {
                    Text("1280 × 720 px").tag(DisplayMode.window(width: 1280, height: 720))
                    Text("1600 × 900 px").tag(DisplayMode.window(width: 1600, height: 900))
                    Text("1920 × 1080 px").tag(DisplayMode.window(width: 1920, height: 1080))
                    Text(tr(.fullscreen, language)).tag(DisplayMode.fullscreen)
                }
                popUp(.textures, .texturesHelp, texture, settings.textureBudget, set: { model.options?.textureBudget = $0 }) {
                    ForEach(TextureBudget.allCases, id: \.self) { budget in
                        Text(budget == .unlimited ? tr(.unlimited, language) : "\(budget.rawValue) px").tag(budget)
                    }
                }
            }
        }
    }

    private func popUp<Value: Hashable, Items: View>(_ title: L10nKey, _ help: L10nKey, _ label: String, _ value: Value,
        set: @escaping @MainActor @Sendable (Value) -> Void, @ViewBuilder items: () -> Items) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            caption(title)
            Menu {
                Picker(tr(title, language), selection: Binding(get: { value }, set: set), content: items)
                    .pickerStyle(.inline)
            } label: {
                Text(label)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary).padding(.trailing, 10).allowsHitTesting(false).accessibilityHidden(true)
            }
            .contentShape(.capsule)
            .menuGlass()
            .accessibilityLabel(tr(title, language))
            .accessibilityValue(label)
            .help(tr(help, language))
        }
        .frame(maxWidth: .infinity)
    }

    private func presetName(_ value: Preset) -> String {
        switch value {
        case .auto: tr(.auto, language)
        case .lowRAM: tr(.lowRAM, language)
        case .balanced: tr(.balanced, language)
        case .high: tr(.high, language)
        case .quality: tr(.quality, language)
        }
    }
}

private struct TileStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .background(Color.primary.opacity(enabled && hovered ? 0.06 : 0), in: .rect(cornerRadius: 18))
            .animation(Motion.feedback, value: hovered)
            .plate()
            .opacity(!enabled ? 0.58 : pressed ? 0.85 : 1)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(pressed || reduceMotion ? Motion.feedback : Motion.response, value: pressed)
            .contentShape(.rect(cornerRadius: 18))
            .onHover { hovered = $0 }
    }
}

// A macOS segmented Picker sizes every segment to the longest translation. Use the
// same native glass lens for all five choices so they fit in 400 pt in both locales.
private struct PresetControl: View {
    let selection: Preset
    let language: UILanguage
    let name: (Preset) -> String
    let apply: @MainActor @Sendable (Preset) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Preset.allCases, id: \.self) { value in
                Button {
                    Motion.perform { apply(value) }
                } label: {
                    Text(name(value))
                        .font(.system(size: 12, weight: selection == value ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.92)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .background {
            GeometryReader { proxy in
                let values = Preset.allCases
                let width = proxy.size.width / CGFloat(values.count)
                let index = values.firstIndex(of: selection) ?? 0
                Color.clear
                    .frame(width: width)
                    .menuGlass()
                    .offset(x: width * CGFloat(index))
                    .id(reduced ? index : 0)
                    .transition(.opacity)
                    .animation(reduced ? Motion.fade : Motion.response, value: selection)
            }
            .allowsHitTesting(false)
        }
        .padding(3)
        .background(Color.primary.opacity(0.07), in: .capsule)
        .accessibilityRepresentation {
            Picker(tr(.preset, language), selection: Binding(get: { selection }, set: apply)) {
                ForEach(Preset.allCases, id: \.self) { value in
                    Text(name(value)).tag(value)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}
