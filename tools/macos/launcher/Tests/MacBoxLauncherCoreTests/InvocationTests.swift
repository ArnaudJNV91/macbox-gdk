import Foundation
import Testing
@testable import MacBoxLauncherCore

private let gib: UInt64 = 1_073_741_824

private func specs(_ memory: UInt64) -> MacSpecs {
    MacSpecs(
        chipName: "Synthetic Apple Silicon",
        performanceCores: 4,
        efficiencyCores: 4,
        gpuCores: 10,
        unifiedMemoryBytes: memory,
        gpuWorkingSetLimitBytes: memory * 3 / 4,
        hardwareRayTracing: true,
        osVersion: "test"
    )
}

private func repoRoot() -> URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { url.deleteLastPathComponent() }
    return url
}

private func hasPair(_ arguments: [String], _ flag: String, _ value: String) -> Bool {
    guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return false }
    return arguments[index + 1] == value
}

@Test func autoResolvesByRAM() {
    #expect(PresetTable.resolve(.auto, unifiedMemoryBytes: 16 * gib) == .lowRAM)
    #expect(PresetTable.resolve(.auto, unifiedMemoryBytes: 32 * gib) == .balanced)
    #expect(PresetTable.resolve(.auto, unifiedMemoryBytes: 48 * gib) == .high)
    #expect(PresetTable.resolve(.auto, unifiedMemoryBytes: 64 * gib) == .quality)
}

@Test func autoRunHasNoPresetFlag() {
    let title = URL(fileURLWithPath: "/T/My Games/a/title.exe")
    var options = LaunchOptions(titleExecutable: title)
    options.gameDirectory = title.deletingLastPathComponent()
    let repo = URL(fileURLWithPath: "/R/Mac Box")
    let invocation = runInvocation(for: options, mac: specs(16 * gib), repoRoot: repo)

    #expect(invocation.executable == repo.appendingPathComponent("macbox.sh"))
    #expect(invocation.arguments == ["run", "--game-dir", "/T/My Games/a", "/T/My Games/a/title.exe"])
    #expect(invocation.environment == [
        "MACBOX_FIDELITYFX_METALFX": "temporal",
        "MACBOX_FIDELITYFX_SPATIAL": "1",
        "MACBOX_FPS_HUD": "1",
        "MACBOX_FULLSCREEN": "0",
        "MACBOX_METALFX_FG": "0",
        "MACBOX_METAL_FPS_OVERLAY": "1",
        "MACBOX_METAL_HW_RT": "0",
        "MACBOX_METAL_HW_RT_SHADERS": "0",
        "MACBOX_METAL_MAX_TEX_DIM": "128",
        "MACBOX_METAL_RETINA": "0",
        "MACBOX_PAIRED_WAVES": "0",
        "MACBOX_WINDOW_MAX": "1280x720",
    ])
    #expect(invocation.unsetEnvironment == ["MACBOX_PAIRED_MAX_VGPRS"])
    #expect(invocation.workingDirectory == repo)
}

@Test func overrideBecomesCustom() {
    let title = URL(fileURLWithPath: "/T/My Games/a/title.exe")
    var options = LaunchOptions(titleExecutable: title)
    options.gameDirectory = title.deletingLastPathComponent()
    options.preset = .lowRAM
    options.console = .seriesX
    let effective = effectiveSettings(for: options, mac: specs(16 * gib))
    let invocation = runInvocation(for: options, mac: specs(16 * gib), repoRoot: URL(fileURLWithPath: "/R"))

    #expect(hasPair(invocation.arguments, "--preset", "low-ram"))
    #expect(hasPair(invocation.arguments, "--console", "series-x"))
    #expect(effective.isCustom)
    #expect(effective.textureBudget == .px128)
}

@Test func unlimitedTexturesPassZero() {
    let title = URL(fileURLWithPath: "/T/My Games/a/title.exe")
    var options = LaunchOptions(titleExecutable: title)
    options.textureBudget = .unlimited
    let invocation = runInvocation(for: options, mac: specs(16 * gib), repoRoot: URL(fileURLWithPath: "/R"))
    #expect(hasPair(invocation.arguments, "--max-tex-dim", "0"))
}

@Test func rayTracingSetsEnv() {
    let title = URL(fileURLWithPath: "/T/My Games/a/title.exe")
    var options = LaunchOptions(titleExecutable: title)
    options.rayTracing = true
    let rt = runInvocation(for: options, mac: specs(16 * gib), repoRoot: URL(fileURLWithPath: "/R"))
    #expect(rt.environment["MACBOX_METAL_HW_RT"] == "1")
    #expect(rt.environment["MACBOX_METAL_HW_RT_SHADERS"] == "1")

    options.upscaler = .spatial
    let spatial = runInvocation(for: options, mac: specs(16 * gib), repoRoot: URL(fileURLWithPath: "/R"))
    #expect(spatial.environment["MACBOX_FIDELITYFX_SPATIAL"] == "1")
    #expect(spatial.environment["MACBOX_FIDELITYFX_METALFX"] == "spatial")

    options.upscaler = .off
    let off = runInvocation(for: options, mac: specs(16 * gib), repoRoot: URL(fileURLWithPath: "/R"))
    #expect(off.environment["MACBOX_FIDELITYFX_SPATIAL"] == "0")
    #expect(off.environment["MACBOX_FIDELITYFX_METALFX"] == nil)
    #expect(off.unsetEnvironment.contains("MACBOX_FIDELITYFX_METALFX"))
}

@Test func precompileMatchesPairedWaves() {
    let title = URL(fileURLWithPath: "/T/My Games/a/title.exe")
    let rows: [(preset: Preset, memory: UInt64, paired: Bool, vgprs: String?)] = [
        (.lowRAM, 16, false, nil),
        (.balanced, 32, true, "36"),
        (.high, 48, true, "36"),
        (.quality, 64, true, "64"),
    ]
    for row in rows {
        for useAuto in [false, true] {
            var options = LaunchOptions(titleExecutable: title)
            options.gameDirectory = title.deletingLastPathComponent()
            options.preset = useAuto ? .auto : row.preset
            options.rayTracing = true
            let mac = specs(row.memory * gib)
            let precompile = precompileInvocation(for: options, mac: mac, repoRoot: URL(fileURLWithPath: "/R"))
            let run = runInvocation(for: options, mac: mac, repoRoot: URL(fileURLWithPath: "/R"))

            #expect(precompile.arguments == ["precompile", row.paired ? "--paired-waves" : "--no-paired-waves", "/T/My Games/a"])
            for key in ["MACBOX_PAIRED_WAVES", "MACBOX_PAIRED_MAX_VGPRS", "MACBOX_METAL_HW_RT", "MACBOX_METAL_HW_RT_SHADERS"] {
                #expect(precompile.environment[key] == run.environment[key])
            }
            #expect(precompile.environment["MACBOX_PAIRED_WAVES"] == (row.paired ? "1" : "0"))
            #expect(precompile.environment["MACBOX_PAIRED_MAX_VGPRS"] == row.vgprs)
            #expect(precompile.environment["MACBOX_METAL_HW_RT"] == "1")
            #expect(precompile.environment["MACBOX_METAL_HW_RT_SHADERS"] == "1")
            if row.vgprs == nil {
                #expect(precompile.unsetEnvironment.contains("MACBOX_PAIRED_MAX_VGPRS"))
            }
        }
    }
}

@Test func shellCommandQuotesSpaces() throws {
    let title = URL(fileURLWithPath: "/T/My Games/a/title.exe")
    var options = LaunchOptions(titleExecutable: title)
    options.gameDirectory = title.deletingLastPathComponent()
    options.rayTracing = true
    let invocation = runInvocation(for: options, mac: specs(16 * gib), repoRoot: URL(fileURLWithPath: "/R"))
    let command = shellCommand(invocation)
    #expect(command.hasPrefix("env -u MACBOX_PAIRED_MAX_VGPRS "))
    #expect(command.contains("MACBOX_METAL_HW_RT=1"))
    #expect(command.contains("'/T/My Games/a/title.exe'"))

    let quoted = shellCommand(Invocation(
        executable: URL(fileURLWithPath: "/bin/echo"),
        arguments: ["/T/it's here.exe"],
        environment: [:],
        workingDirectory: URL(fileURLWithPath: "/")
    ))
    #expect(quoted.contains("'/T/it'\\''s here.exe'"))

    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = temp.appendingPathComponent("Pasta áé it's \n", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let executable = folder.appendingPathComponent("title.exe")
    FileManager.default.createFile(atPath: executable.path, contents: Data())
    let receiver = temp.appendingPathComponent("receiver.sh")
    try """
    #!/bin/sh
    printf '%s' "$#" > receiver-count
    printf '%s' "$1" > receiver-one
    printf '%s' "$2" > receiver-two
    printf '%s' "$3" > receiver-three
    """.write(to: receiver, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: receiver.path)

    let pasted = shellCommand(Invocation(
        executable: receiver,
        arguments: ["--game-dir", folder.path, executable.path],
        environment: [:],
        workingDirectory: temp
    ))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", pasted]
    process.currentDirectoryURL = temp
    try process.run()
    process.waitUntilExit()

    #expect(process.terminationStatus == 0)
    #expect(try String(contentsOf: temp.appendingPathComponent("receiver-count"), encoding: .utf8) == "3")
    #expect(try String(contentsOf: temp.appendingPathComponent("receiver-one"), encoding: .utf8) == "--game-dir")
    #expect(try String(contentsOf: temp.appendingPathComponent("receiver-two"), encoding: .utf8) == folder.path)
    #expect(try String(contentsOf: temp.appendingPathComponent("receiver-three"), encoding: .utf8) == executable.path)
}

@Test func manifestExecutableComesFirst() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try """
    <Application><Executable Name="MAIN.exe" /><Executable Name="ghost.exe" /><!-- <Executable Name="data.bin" /> --></Application>
    """.write(to: folder.appendingPathComponent("MicrosoftGame.config"), atomically: true, encoding: .utf8)
    for name in ["aux.exe", "main.exe", "data.bin"] {
        FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data())
    }

    #expect(GameFolderScanner.executables(in: folder).map(\.lastPathComponent) == ["main.exe", "aux.exe"])
}

@Test func singleExeWithoutManifest() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    FileManager.default.createFile(atPath: folder.appendingPathComponent("solo.exe").path, contents: Data())
    #expect(GameFolderScanner.executables(in: folder).map(\.lastPathComponent) == ["solo.exe"])
}

@Test func emptyFolderFindsNothing() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(GameFolderScanner.executables(in: folder).isEmpty)
}

@Test func effectiveSettingsMatchMacboxDryRun() throws {
    let repo = repoRoot()
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let title = temp.appendingPathComponent("title.exe")
    FileManager.default.createFile(atPath: title.path, contents: Data())

    for preset in [Preset.lowRAM, .balanced, .high, .quality] {
        let process = Process()
        process.executableURL = repo.appendingPathComponent("macbox.sh")
        process.arguments = ["run", "--preset", preset.rawValue, "--dry-run", title.path]
        process.currentDirectoryURL = repo
        process.environment = ["HOME": temp.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(process.terminationStatus == 0)

        var values: [String: String] = [:]
        var console: String?
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let equals = trimmed.firstIndex(of: "="), trimmed.hasPrefix("MACBOX_") {
                values[String(trimmed[..<equals])] = String(trimmed[trimmed.index(after: equals)...])
            }
            if trimmed.hasPrefix("sh "), let range = trimmed.range(of: "--console ") {
                console = trimmed[range.upperBound...].split(separator: " ").first.map(String.init)
            }
        }

        let expected = PresetTable.defaults(for: preset)
        #expect(console == expected.console.rawValue)
        if case .window(let width, let height) = expected.display {
            #expect(values["MACBOX_WINDOW_MAX"] == "\(width)x\(height)")
        } else {
            Issue.record("expected every preset to use a window")
        }
        #expect(values["MACBOX_METAL_RETINA"] == (expected.retina ? "1" : "0"))
        #expect(values["MACBOX_METAL_MAX_TEX_DIM"] == String(expected.textureBudget.rawValue))
        #expect(values["MACBOX_METALFX_FG"] == (expected.frameGeneration ? "1" : "0"))
        #expect(values["MACBOX_PAIRED_WAVES"] == (expected.pairedWaves ? "1" : "0"))
        #expect(values["MACBOX_PAIRED_MAX_VGPRS"] == PresetTable.pairedMaxVGPRS(for: preset))

        var options = LaunchOptions(titleExecutable: title)
        options.gameDirectory = temp
        options.preset = preset
        let precompile = precompileInvocation(for: options, mac: specs(16 * gib), repoRoot: repo)
        #expect(precompile.environment["MACBOX_PAIRED_WAVES"] == values["MACBOX_PAIRED_WAVES"])
        #expect(precompile.environment["MACBOX_PAIRED_MAX_VGPRS"] == values["MACBOX_PAIRED_MAX_VGPRS"])
    }
}
