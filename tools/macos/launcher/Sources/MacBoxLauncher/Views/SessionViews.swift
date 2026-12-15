import SwiftUI
import MacBoxLauncherCore

extension SessionState {
    var isBusy: Bool {
        switch self {
        case .precompiling, .running, .stopping: true
        case .idle, .finished, .failed: false
        }
    }
}

struct FailureView: View {
    let code: Int32
    let tail: [String]
    let url: URL
    let language: UILanguage
    var storageMessage: String? = nil
    @Environment(\.dismiss) private var dismiss
    @ViewState private var couldNotOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr(.failed, language)).font(.headline)
                Text(tr(.exit(String(code)), language)).foregroundStyle(.secondary)
            }
            if let storageMessage {
                Text(storageMessage).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                Text(tail.isEmpty ? tr(.noLog, language) : tail.suffix(40).joined(separator: "\n"))
                    .font(.system(.callout, design: .monospaced))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .frame(height: 136)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
            if couldNotOpen {
                Text(tr(.logError, language) + " " + url.path)
                    .textSelection(.enabled)
            }
            HStack {
                Button(tr(.openLog, language)) {
                    couldNotOpen = !NSWorkspace.shared.open(url)
                }
                Spacer()
                Button(tr(.showOptions, language)) { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 410)
    }
}
