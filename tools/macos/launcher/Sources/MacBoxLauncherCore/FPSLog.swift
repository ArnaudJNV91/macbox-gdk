import Foundation

public enum FPSLog {
    private static let ansiRegex = try! NSRegularExpression(pattern: "\u{1b}\\[[0-9;]*m")
    private static let fpsRegex = try! NSRegularExpression(pattern: #"(?:^|\s)fps=([0-9]+(?:\.[0-9]+)?)"#)

    public static func windowFPS(in line: String) -> Double? {
        guard line.contains("metal frame summary") else { return nil }
        let clean = stripANSI(line)
        let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
        guard let match = fpsRegex.firstMatch(in: clean, range: range),
              let valueRange = Range(match.range(at: 1), in: clean) else {
            return nil
        }
        return Double(clean[valueRange])
    }

    public static func average(of lines: [String]) -> Double? {
        var sum = 0.0
        var count = 0
        for line in lines {
            if let value = windowFPS(in: line) {
                sum += value
                count += 1
            }
        }
        return count == 0 ? nil : sum / Double(count)
    }

    /// Reads the log once, decoding invalid UTF-8 with replacement, and keeps only the
    /// running sum, the sample count and the last `tailCount` lines.
    public static func summarize(contentsOf url: URL, tailCount: Int = 40) -> (average: Double?, tail: [String]) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (nil, []) }
        defer { try? handle.close() }
        var buffer = Data()
        var sum = 0.0
        var count = 0
        var tail: [String] = []
        tail.reserveCapacity(tailCount)
        func consume(_ bytes: Data) {
            let line = String(decoding: bytes, as: UTF8.self)
            if let value = windowFPS(in: line) {
                sum += value
                count += 1
            }
            if tail.count == tailCount { tail.removeFirst() }
            tail.append(line)
        }
        while true {
            let chunk = (try? handle.read(upToCount: 64 * 1024)) ?? nil
            guard let chunk, !chunk.isEmpty else { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                consume(buffer.subdata(in: buffer.startIndex..<newline))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        if !buffer.isEmpty { consume(buffer) }
        if tail.last == "" { tail.removeLast() }
        return (count == 0 ? nil : sum / Double(count), tail)
    }

    private static func stripANSI(_ line: String) -> String {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return ansiRegex.stringByReplacingMatches(in: line, range: range, withTemplate: "")
    }
}
