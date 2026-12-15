import AppKit

enum AppIcon {
    @MainActor static func install() {
        let symbol = NSImage(systemSymbolName: "play.square.stack.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.controlAccentColor]))
        NSApp.applicationIconImage = NSImage(size: .init(width: 256, height: 256), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 25, dy: 25), xRadius: 49, yRadius: 49).fill()
            symbol?.draw(in: rect.insetBy(dx: 64, dy: 64))
            return true
        }
    }
}
