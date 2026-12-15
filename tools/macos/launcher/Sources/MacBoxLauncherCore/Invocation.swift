import Foundation

public struct Invocation: Equatable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL
    /// Variables removed from the inherited environment before `environment` is applied.
    public var unsetEnvironment: [String]

    public init(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL,
                unsetEnvironment: [String] = []) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.unsetEnvironment = unsetEnvironment
    }
}

public func runInvocation(for options: LaunchOptions, mac: MacSpecs, repoRoot: URL) -> Invocation {
    let effective = effectiveSettings(for: options, mac: mac)
    var arguments = ["run"]
    if options.preset != .auto {
        arguments += ["--preset", options.preset.rawValue]
    }
    if let console = options.console {
        arguments += ["--console", console.rawValue]
    }
    if let display = options.display {
        switch display {
        case .window(let width, let height):
            arguments += ["--window", "\(width)x\(height)"]
        case .fullscreen:
            arguments.append("--fullscreen")
        }
    }
    if let retina = options.retina {
        arguments.append(retina ? "--retina" : "--no-retina")
    }
    if let frameGeneration = options.frameGeneration {
        arguments.append(frameGeneration ? "--fg" : "--no-fg")
    }
    if let textureBudget = options.textureBudget {
        arguments += ["--max-tex-dim", String(textureBudget.rawValue)]
    }
    if let fpsHUD = options.fpsHUD {
        arguments.append(fpsHUD ? "--fps-hud" : "--no-fps-hud")
    }
    let gameDirectory = options.gameDirectory ?? options.titleExecutable.deletingLastPathComponent()
    arguments += ["--game-dir", gameDirectory.path, options.titleExecutable.path]

    let env = cacheEnvironment(for: effective)
    return Invocation(
        executable: repoRoot.appendingPathComponent("macbox.sh"),
        arguments: arguments,
        environment: env.environment,
        workingDirectory: repoRoot,
        unsetEnvironment: env.unset
    )
}

public func precompileInvocation(for options: LaunchOptions, mac: MacSpecs, repoRoot: URL) -> Invocation {
    let effective = effectiveSettings(for: options, mac: mac)
    let gameDirectory = options.gameDirectory ?? options.titleExecutable.deletingLastPathComponent()
    var arguments = ["precompile"]
    arguments.append(effective.pairedWaves ? "--paired-waves" : "--no-paired-waves")
    arguments.append(gameDirectory.path)
    let env = cacheEnvironment(for: effective)
    return Invocation(
        executable: repoRoot.appendingPathComponent("macbox.sh"),
        arguments: arguments,
        environment: env.environment,
        workingDirectory: repoRoot,
        unsetEnvironment: env.unset
    )
}

/// Explicit values for every environment variable the launcher's controls map to, so an
/// inherited value cannot contradict the effective settings (and the copied command).
/// `MACBOX_FIDELITYFX_METALFX` has no off value in the runtime (anything but spatial/bilinear
/// is temporal), so it is removed from the environment instead.
private func cacheEnvironment(for effective: EffectiveSettings) -> (environment: [String: String], unset: [String]) {
    var environment: [String: String] = [
        "MACBOX_FULLSCREEN": effective.display == .fullscreen ? "1" : "0",
        "MACBOX_METAL_HW_RT": effective.rayTracing ? "1" : "0",
        "MACBOX_METAL_HW_RT_SHADERS": effective.rayTracing ? "1" : "0",
        "MACBOX_METAL_RETINA": effective.retina ? "1" : "0",
        "MACBOX_METALFX_FG": effective.frameGeneration ? "1" : "0",
        "MACBOX_METAL_MAX_TEX_DIM": String(effective.textureBudget.rawValue),
        "MACBOX_FPS_HUD": effective.fpsHUD ? "1" : "0",
        "MACBOX_METAL_FPS_OVERLAY": effective.fpsHUD ? "1" : "0",
        "MACBOX_PAIRED_WAVES": effective.pairedWaves ? "1" : "0",
    ]
    var unset: [String] = []
    switch effective.display {
    case .window(let width, let height):
        environment["MACBOX_WINDOW_MAX"] = "\(width)x\(height)"
    case .fullscreen:
        unset.append("MACBOX_WINDOW_MAX")
    }
    if effective.pairedWaves, let vgprs = PresetTable.pairedMaxVGPRS(for: effective.preset) {
        environment["MACBOX_PAIRED_MAX_VGPRS"] = vgprs
    } else {
        unset.append("MACBOX_PAIRED_MAX_VGPRS")
    }
    switch effective.upscaler {
    case .off:
        environment["MACBOX_FIDELITYFX_SPATIAL"] = "0"
        unset.append("MACBOX_FIDELITYFX_METALFX")
    case .temporal, .spatial, .bilinear:
        environment["MACBOX_FIDELITYFX_SPATIAL"] = "1"
        environment["MACBOX_FIDELITYFX_METALFX"] = effective.upscaler.rawValue
    }
    return (environment, unset)
}

public func shellCommand(_ invocation: Invocation) -> String {
    var parts: [String] = []
    if !invocation.unsetEnvironment.isEmpty {
        parts.append("env")
        for key in invocation.unsetEnvironment.sorted() {
            parts.append("-u")
            parts.append(shellQuote(key))
        }
    }
    parts.append(contentsOf: invocation.environment.keys.sorted().map { key in
        "\(key)=\(shellQuote(invocation.environment[key] ?? ""))"
    })
    parts.append(shellQuote(invocation.executable.path))
    parts.append(contentsOf: invocation.arguments.map(shellQuote))
    return parts.joined(separator: " ")
}

private func shellQuote(_ value: String) -> String {
    if value.range(of: #"^[A-Za-z0-9_@%+=:,./-]+\z"#, options: .regularExpression) != nil {
        return value
    }
    return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
