import Foundation

public enum GameFolderScanner {
    public static func executables(in folder: URL) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let executables = entries.filter { url in
            url.pathExtension.caseInsensitiveCompare("exe") == .orderedSame
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        let declared = manifestExecutableNames(in: folder, entries: entries)
        var ordered: [URL] = []
        var remaining = executables
        for name in declared {
            if let index = remaining.firstIndex(where: { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }) {
                ordered.append(remaining.remove(at: index))
            }
        }
        ordered += remaining.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return ordered
    }

    private static func manifestExecutableNames(in folder: URL, entries: [URL]) -> [String] {
        guard let manifest = entries.first(where: { $0.lastPathComponent.caseInsensitiveCompare("MicrosoftGame.config") == .orderedSame }),
              let parser = XMLParser(contentsOf: manifest) else {
            return []
        }
        parser.shouldResolveExternalEntities = false
        let delegate = ExecutableDelegate()
        parser.delegate = delegate
        parser.parse()
        return delegate.names
    }

    private final class ExecutableDelegate: NSObject, XMLParserDelegate {
        var names: [String] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            guard elementName.caseInsensitiveCompare("Executable") == .orderedSame else { return }
            if let name = attributeDict.first(where: { $0.key.caseInsensitiveCompare("Name") == .orderedSame })?.value {
                names.append(name)
            }
        }
    }
}
