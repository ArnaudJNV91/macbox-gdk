import Foundation
import MacBoxLauncherCore

enum L10nKey {
    case language
    case myGame
    case reset
    case disabled
    case enabled
    case fgOn
    case fgOff
    case beforePlay
    case displayMode
    case windowed
    case logs
    case repo
    case open
    case folderError
    case storageInRepo(String)
    case storageInGame(String)
    case viewLog
    case overGPU
    case overMemory
    case of
    case gameFolder
    case choose
    case change
    case recent
    case empty
    case noExe
    case noExeHelp
    case exe
    case exeHelp
    case locate
    case repoHelp
    case badRepo
    case preset
    case presetHelp
    case autoHelp(String)
    case customHelp(String)
    case auto
    case lowRAM
    case balanced
    case high
    case quality
    case custom
    case console
    case consoleHelp
    case resolution
    case resolutionHelp
    case fullscreen
    case fg
    case fgHelp
    case textures
    case texturesHelp
    case unlimited
    case shaders
    case shadersHelp
    case ray
    case rayHelp
    case advanced
    case retina
    case retinaHelp
    case upscaler
    case upscalerHelp
    case temporal
    case spatial
    case bilinear
    case off
    case hud
    case hudHelp
    case cores(Int)
    case pcores(Int, Int)
    case rtYes
    case rtNo
    case memory
    case gpuLimit
    case game
    case gameEstimate
    case gamePeak
    case excess(String)
    case other
    case free
    case details
    case na
    case fps
    case fpsHelp
    case noFPS
    case smooth
    case tight
    case unstable
    case fits
    case headroom(Int)
    case exGPU(String, String)
    case exMemory(String)
    case rtWarning
    case heavy(Int)
    case measured(String)
    case awaitFolder
    case copy
    case copied
    case copyFailed
    case play
    case stop
    case cancel
    case precompile
    case running
    case stopping
    case finished
    case failed
    case exit(String)
    case openLog
    case showOptions
    case noLog
    case logError
    case stopSlow
}

func tr(_ key: L10nKey, _ language: UILanguage) -> String {
    switch language {
    case .english:
        switch key {
        case .language: "Language"
        case .myGame: "My game"
        case .reset: "Reset"
        case .disabled: "Off"
        case .enabled: "On"
        case .fgOn: "On"
        case .fgOff: "Off"
        case .beforePlay: "Before play"
        case .displayMode: "Display mode"
        case .windowed: "Windowed"
        case .logs: "Logs folder"
        case .repo: "MacBox folder"
        case .open: "Open"
        case .folderError: "Couldn’t open the folder."
        case .storageInRepo(let path): "Refusing to write inside a MacBox source tree (\(path))."
        case .storageInGame(let path): "Refusing to write inside the game folder (\(path))."
        case .viewLog: "View log"
        case .overGPU: "Exceeds the GPU limit"
        case .overMemory: "Not enough free memory"
        case .of: "of"
        case .gameFolder: "Game folder"
        case .choose: "Choose folder…"
        case .change: "Change…"
        case .recent: "Recent games"
        case .empty: "Choose the folder with your own game files — MacBox doesn't include games"
        case .noExe: "No executable found"
        case .noExeHelp: "Choose a folder containing a game executable (.exe)."
        case .exe: "Executable"
        case .exeHelp: "Choose the file that starts the game."
        case .locate: "Locate MacBox…"
        case .repoHelp: "Choose the macbox-gdk folder containing macbox.sh."
        case .badRepo: "No macbox.sh here. Choose another folder."
        case .preset: "Preset"
        case .presetHelp: "Applies a set of graphics options."
        case .autoHelp(let name): "\(name) selected based on your Mac’s memory."
        case .customHelp(let name): "Based on \(name). Choose a preset to reset."
        case .auto: "Auto"
        case .lowRAM: "Low RAM"
        case .balanced: "Balanced"
        case .high: "High"
        case .quality: "Quality"
        case .custom: "Custom"
        case .console: "Console"
        case .consoleHelp: "Series S uses less memory than Series X."
        case .resolution: "Resolution"
        case .resolutionHelp: "Lower resolutions reduce GPU load."
        case .fullscreen: "Fullscreen"
        case .fg: "Frame generation"
        case .fgHelp: "Adds frames when supported. Look for FG in the HUD."
        case .textures: "Textures"
        case .texturesHelp: "Max side in pixels. Smaller textures use less memory."
        case .unlimited: "No limit"
        case .shaders: "Compile shaders"
        case .shadersHelp: "Takes longer to start but can reduce stutter."
        case .ray: "Ray tracing"
        case .rayHelp: "More realistic lighting at a higher GPU cost."
        case .advanced: "More settings…"
        case .retina: "Retina"
        case .retinaHelp: "Render at the full pixel density of your display."
        case .upscaler: "Upscaler"
        case .upscalerHelp: "Choose how lower resolutions are scaled up."
        case .temporal: "MetalFX Temporal"
        case .spatial: "MetalFX Spatial"
        case .bilinear: "Bilinear"
        case .off: "Off"
        case .hud: "FPS HUD"
        case .hudHelp: "Show the frame rate in the game window."
        case .cores(let count): "\(count) cores"
        case .pcores(let p, let e): "\(p) performance and \(e) efficiency cores"
        case .rtYes: "Supported"
        case .rtNo: "Unsupported"
        case .memory: "Memory"
        case .gpuLimit: "GPU limit"
        case .game: "Game"
        case .gameEstimate: "Game (est.)"
        case .gamePeak: "Game (peak)"
        case .excess(let value): "\(value) over capacity"
        case .other: "Other"
        case .free: "Free"
        case .details: "Details"
        case .na: "Unavailable"
        case .fps: "Last average FPS"
        case .fpsHelp: "On this Mac with these settings"
        case .noFPS: "Not measured yet"
        case .smooth: "Should run smoothly"
        case .tight: "Tight"
        case .unstable: "Unstable"
        case .fits: "Within memory and GPU limits"
        case .headroom(let percent): "Only \(percent)% of available memory would remain."
        case .exGPU(let need, let limit): "The game needs \(need), above the \(limit) GPU limit."
        case .exMemory(let available): "Other apps leave only \(available) free."
        case .rtWarning: "This Mac lacks hardware ray tracing."
        case .heavy(let cores): "Series X may strain a \(cores)-core GPU."
        case .measured(let peak): "Based on a measured peak of \(peak)."
        case .awaitFolder: "Select a game folder to check memory usage."
        case .copy: "Copy command"
        case .copied: "Copied"
        case .copyFailed: "Copy failed"
        case .play: "Play"
        case .stop: "Stop"
        case .cancel: "Cancel"
        case .precompile: "Compiling shaders"
        case .running: "Running"
        case .stopping: "Stopping…"
        case .finished: "Session finished"
        case .failed: "Session failed"
        case .exit(let code): "Exit code \(code)"
        case .openLog: "Open log"
        case .showOptions: "Back to options"
        case .noLog: "No log output was recorded."
        case .logError: "Couldn’t open the log."
        case .stopSlow: "Still stopping after 30 s. Check the log."
        }
    case .portugueseBrazil:
        switch key {
        case .language: "Idioma"
        case .myGame: "Meu jogo"
        case .reset: "Redefinir"
        case .disabled: "Desligado"
        case .enabled: "Ligado"
        case .fgOn: "Ligada"
        case .fgOff: "Desligada"
        case .beforePlay: "Antes de jogar"
        case .displayMode: "Modo de exibição"
        case .windowed: "Em janela"
        case .logs: "Pasta de logs"
        case .repo: "Pasta do MacBox"
        case .open: "Abrir"
        case .folderError: "Não foi possível abrir a pasta."
        case .storageInRepo(let path): "Escrita recusada dentro de uma árvore-fonte do MacBox (\(path))."
        case .storageInGame(let path): "Escrita recusada dentro da pasta do jogo (\(path))."
        case .viewLog: "Ver log"
        case .overGPU: "Acima do limite da GPU"
        case .overMemory: "Memória livre insuficiente"
        case .of: "de"
        case .gameFolder: "Pasta do jogo"
        case .choose: "Escolher pasta…"
        case .change: "Alterar…"
        case .recent: "Jogos recentes"
        case .empty: "Escolha a pasta com seus próprios arquivos de jogo — o MacBox não inclui jogos"
        case .noExe: "Nenhum executável encontrado"
        case .noExeHelp: "Escolha uma pasta com o executável do jogo (.exe)."
        case .exe: "Executável"
        case .exeHelp: "Escolha o arquivo que inicia o jogo."
        case .locate: "Localizar MacBox…"
        case .repoHelp: "Escolha a pasta macbox-gdk que contém macbox.sh."
        case .badRepo: "Sem macbox.sh nesta pasta. Escolha outra."
        case .preset: "Predefinição"
        case .presetHelp: "Aplica um conjunto de ajustes gráficos."
        case .autoHelp(let name): "\(name), de acordo com a memória do Mac."
        case .customHelp(let name): "Baseada em \(name). Escolha um perfil para redefinir."
        case .auto: "Auto"
        case .lowRAM: "Leve"
        case .balanced: "Equilibrado"
        case .high: "Alto"
        case .quality: "Qualidade"
        case .custom: "Personalizada"
        case .console: "Console"
        case .consoleHelp: "O Series S usa menos memória que o Series X."
        case .resolution: "Resolução"
        case .resolutionHelp: "Resoluções menores aliviam a GPU."
        case .fullscreen: "Tela cheia"
        case .fg: "Geração de quadros"
        case .fgHelp: "Requer suporte do jogo. Confira o FG no HUD."
        case .textures: "Texturas"
        case .texturesHelp: "Lado máximo em pixels. Reduzir poupa memória."
        case .unlimited: "Sem limite"
        case .shaders: "Compilar shaders"
        case .shadersHelp: "Pode evitar engasgos, mas demora mais para iniciar."
        case .ray: "Traçado de raios"
        case .rayHelp: "Iluminação mais realista com maior uso da GPU."
        case .advanced: "Mais ajustes…"
        case .retina: "Retina"
        case .retinaHelp: "Usa a densidade total de pixels da tela."
        case .upscaler: "Ampliação de imagem"
        case .upscalerHelp: "Define como ampliar imagens de menor resolução."
        case .temporal: "MetalFX temporal"
        case .spatial: "MetalFX espacial"
        case .bilinear: "Bilinear"
        case .off: "Desativada"
        case .hud: "HUD de FPS"
        case .hudHelp: "Mostra os quadros por segundo durante o jogo."
        case .cores(let count): "\(count) núcleos"
        case .pcores(let p, let e): "\(p) núcleos de desempenho e \(e) de eficiência"
        case .rtYes: "Compatível"
        case .rtNo: "Incompatível"
        case .memory: "Memória"
        case .gpuLimit: "Limite GPU"
        case .game: "Jogo"
        case .gameEstimate: "Jogo (est.)"
        case .gamePeak: "Jogo (pico)"
        case .excess(let value): "Excede em \(value)"
        case .other: "Outros"
        case .free: "Livre"
        case .details: "Detalhes"
        case .na: "Indisponível"
        case .fps: "Última média de FPS"
        case .fpsHelp: "Neste Mac com estes ajustes"
        case .noFPS: "Ainda sem medição"
        case .smooth: "Deve rodar bem"
        case .tight: "Pouca margem"
        case .unstable: "Instável"
        case .fits: "Dentro dos limites de memória e GPU"
        case .headroom(let percent): "Sobrariam só \(percent)% da memória disponível."
        case .exGPU(let need, let limit): "O jogo requer \(need) e a GPU admite até \(limit)."
        case .exMemory(let available): "Os outros apps deixam só \(available) livres."
        case .rtWarning: "Este Mac não tem traçado de raios por hardware."
        case .heavy(let cores): "O Series X pode sobrecarregar uma GPU de \(cores) núcleos."
        case .measured(let peak): "Com base no pico medido de \(peak)."
        case .awaitFolder: "Escolha a pasta do jogo para avaliar o uso de memória."
        case .copy: "Copiar comando"
        case .copied: "Copiado"
        case .copyFailed: "Falha ao copiar"
        case .play: "Jogar"
        case .stop: "Parar"
        case .cancel: "Cancelar"
        case .precompile: "Compilando shaders"
        case .running: "Em execução"
        case .stopping: "Encerrando…"
        case .finished: "Sessão concluída"
        case .failed: "Falha na sessão"
        case .exit(let code): "Código de saída \(code)"
        case .openLog: "Abrir log"
        case .showOptions: "Voltar às opções"
        case .noLog: "O registro está vazio."
        case .logError: "Não foi possível abrir o log."
        case .stopSlow: "Ainda encerrando após 30 s. Confira o log."
        }
    }
}

extension UILanguage {
    var displayName: String {
        switch self {
        case .english: "English"
        case .portugueseBrazil: "Português (Brasil)"
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    func number(_ value: Double, digits: Int = 1) -> String {
        value.formatted(.number.locale(locale).precision(.fractionLength(0...digits)))
    }

    func memory(_ bytes: UInt64) -> String {
        number(Double(bytes) / 1_073_741_824) + " GB"
    }
}
