import Foundation

struct Cue: Equatable { var start: Double; var end: Double; var text: String }

enum CaptionTools {
    static func words(_ s: String) -> [String] { s.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Which word is on at `f` (0...1) through the caption. Longer words get more time.
    static func activeWord(_ words: [String], at f: Double) -> Int {
        guard !words.isEmpty else { return 0 }
        let w = words.map { Double($0.count) + 2 }
        let total = w.reduce(0, +)
        var acc = 0.0
        for (i, x) in w.enumerated() {
            acc += x / total
            if f < acc { return i }
        }
        return words.count - 1
    }

    // MARK: SRT / VTT

    static func parse(_ raw: String) -> [Cue] {
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        var out: [Cue] = []
        let lines = s.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            guard let r = lines[i].range(of: "-->"),
                  let a = time(String(lines[i][..<r.lowerBound])),
                  let b = time(String(lines[i][r.upperBound...])) else { i += 1; continue }
            i += 1
            var text: [String] = []
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { text.append(lines[i]); i += 1 }
            let clean = text.joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
            if b > a, !clean.isEmpty { out.append(Cue(start: a, end: b, text: clean)) }
        }
        return out.sorted { $0.start < $1.start }
    }

    static func time(_ s: String) -> Double? {
        let first = s.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let p = first.replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
        guard (2...3).contains(p.count), !p.contains(where: { $0 == nil }) else { return nil }
        return p.reduce(0) { $0 * 60 + $1! }
    }

    static func srt(_ cues: [Cue]) -> String {
        func f(_ t: Double) -> String {
            let ms = Int((t * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return cues.enumerated().map { "\($0.offset + 1)\n\(f($0.element.start)) --> \(f($0.element.end))\n\($0.element.text)\n" }
            .joined(separator: "\n")
    }

    /// Breaks a script into caption-sized lines of at most `limit` words, keeping line breaks and sentence ends.
    static func lines(_ script: String, limit: Int) -> [String] {
        var out: [String] = []
        for para in script.components(separatedBy: .newlines) {
            var cur: [String] = []
            for w in words(para) {
                cur.append(w)
                if cur.count >= max(1, limit) || (w.last.map { ".!?".contains($0) } ?? false) {
                    out.append(cur.joined(separator: " ")); cur = []
                }
            }
            if !cur.isEmpty { out.append(cur.joined(separator: " ")) }
        }
        return out
    }
}
