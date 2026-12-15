import Foundation

public enum PresetTable {
    public static func resolve(_ preset: Preset, unifiedMemoryBytes: UInt64) -> Preset {
        guard preset == .auto else { return preset }
        let gib: UInt64 = 1_073_741_824
        switch unifiedMemoryBytes / gib {
        case 0:
            return .balanced
        case ...18:
            return .lowRAM
        case ...36:
            return .balanced
        case ...48:
            return .high
        default:
            return .quality
        }
    }

    public static func defaults(for preset: Preset) -> EffectiveSettings {
        switch preset {
        case .lowRAM:
            return make(preset: .lowRAM, console: .seriesS, display: .window(width: 1280, height: 720), textureBudget: .px128, frameGeneration: false, pairedWaves: false)
        case .balanced:
            return make(preset: .balanced, console: .seriesS, display: .window(width: 1280, height: 720), textureBudget: .px256, frameGeneration: true, pairedWaves: true)
        case .high:
            return make(preset: .high, console: .seriesS, display: .window(width: 1600, height: 900), textureBudget: .unlimited, frameGeneration: true, pairedWaves: true)
        case .quality:
            return make(preset: .quality, console: .seriesX, display: .window(width: 1920, height: 1080), textureBudget: .unlimited, frameGeneration: true, pairedWaves: true)
        case .auto:
            preconditionFailure("Auto must be resolved before reading preset defaults")
        }
    }

    /// `MACBOX_PAIRED_MAX_VGPRS` the preset's paired-wave shaders use in the cache key.
    public static func pairedMaxVGPRS(for preset: Preset) -> String? {
        switch preset {
        case .balanced, .high: return "36"
        case .quality: return "64"
        case .lowRAM, .auto: return nil
        }
    }

    private static func make(preset: Preset, console: ConsoleProfile, display: DisplayMode, textureBudget: TextureBudget, frameGeneration: Bool, pairedWaves: Bool) -> EffectiveSettings {
        EffectiveSettings(
            preset: preset,
            console: console,
            display: display,
            retina: false,
            frameGeneration: frameGeneration,
            textureBudget: textureBudget,
            upscaler: .temporal,
            fpsHUD: true,
            pairedWaves: pairedWaves,
            rayTracing: false,
            isCustom: false
        )
    }
}

public func effectiveSettings(for options: LaunchOptions, mac: MacSpecs) -> EffectiveSettings {
    let resolved = PresetTable.resolve(options.preset, unifiedMemoryBytes: mac.unifiedMemoryBytes)
    var effective = PresetTable.defaults(for: resolved)
    var isCustom = false

    if let console = options.console { effective.console = console; isCustom = true }
    if let display = options.display { effective.display = display; isCustom = true }
    if let retina = options.retina { effective.retina = retina; isCustom = true }
    if let frameGeneration = options.frameGeneration { effective.frameGeneration = frameGeneration; isCustom = true }
    if let textureBudget = options.textureBudget { effective.textureBudget = textureBudget; isCustom = true }
    if let upscaler = options.upscaler { effective.upscaler = upscaler; isCustom = true }
    if let fpsHUD = options.fpsHUD { effective.fpsHUD = fpsHUD; isCustom = true }
    effective.rayTracing = options.rayTracing
    if options.rayTracing { isCustom = true }
    effective.isCustom = isCustom
    return effective
}
