import SwiftUI

// Select the property wrapper even on SDKs whose State macro requires full Xcode.
typealias ViewState<Value> = SwiftUI.State<Value>

enum Motion {
    static let feedback = Animation.easeOut(duration: 0.12)
    static let fade = Animation.easeOut(duration: 0.15)
    static let response = Animation.spring(duration: 0.26, bounce: 0)
    static let sample = Animation.easeOut(duration: 0.12)

    @MainActor static func perform(_ change: () -> Void) {
        let event = NSApp.currentEvent?.type
        if event == .keyDown || event == .keyUp {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, change)
        } else {
            change()
        }
    }
}

struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 4, content: content)
        } else {
            content()
        }
    }
}

extension View {
    @ViewBuilder func plate() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }

    @ViewBuilder func capsuleButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    @ViewBuilder func menuGlass() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.ultraThinMaterial, in: .capsule)
        }
    }
}
