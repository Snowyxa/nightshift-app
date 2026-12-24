import Foundation

/// A piece of an answer that is drawn in its own way. Bold, links and so on stay in the text.
public enum Block: Equatable, Sendable {
    case text(String)
    case heading(Int, String)
    /// marker is "•" or "1."
    case item(depth: Int, marker: String, text: String)
    case code(language: String, text: String)
    case quote(String)
    case table([[String]])
    case line
}

public enum Markdown {
    /// Also works on half an answer: a code block that isn't closed yet is already a code block.
    public static func blocks(_ source: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        func flush() {
            if !paragraph.isEmpty { blocks.append(.text(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1

            if let fence = fence(trimmed) {
                flush()
                let indent = line.prefix { $0 == " " }.count
                var code: [String] = []
                while index < lines.count {
                    let next = lines[index]
                    index += 1
                    let end = next.trimmingCharacters(in: .whitespaces)
                    if end.hasPrefix(fence.mark), end.allSatisfy({ $0 == fence.mark.first }) { break }
                    code.append(String(next.dropFirst(min(indent, next.prefix { $0 == " " }.count))))
                }
                blocks.append(.code(language: fence.language, text: code.joined(separator: "\n")))
            } else if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if isRule(trimmed) {
                flush()
                blocks.append(.line)
            } else if let item = item(line) {
                flush()
                blocks.append(item)
            } else if trimmed.hasPrefix(">") {
                flush()
                var quote = [unquote(trimmed)]
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quote.append(unquote(lines[index].trimmingCharacters(in: .whitespaces)))
                    index += 1
                }
                blocks.append(.quote(quote.joined(separator: "\n")))
            } else if trimmed.contains("|"), index < lines.count, isDivider(lines[index]) {
                flush()
                var rows = [cells(trimmed)]
                index += 1
                while index < lines.count, lines[index].contains("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                let width = rows[0].count
                blocks.append(.table(rows.map { Array(($0 + Array(repeating: "", count: width)).prefix(width)) }))
            } else if paragraph.isEmpty, line.hasPrefix("  "), case let .item(depth, marker, text)? = blocks.last {
                // The rest of a list item, on its own line.
                blocks[blocks.count - 1] = .item(depth: depth, marker: marker, text: text + "\n" + trimmed)
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        return blocks
    }

    /// For reading aloud: no signs, no code, no web addresses.
    public static func spoken(_ source: String) -> String {
        blocks(source).compactMap { block -> String? in
            switch block {
            case .text(let text), .heading(_, let text), .quote(let text): return plain(text)
            case .item(_, let marker, let text): return (marker == "•" ? "" : marker + " ") + plain(text)
            case .table(let rows): return rows.map { $0.map(plain).joined(separator: ", ") }.joined(separator: ".\n")
            case .code, .line: return nil
            }
        }.joined(separator: "\n")
    }

    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[*`~]+|(?<!\w)_+|_+(?!\w)"#, with: "", options: .regularExpression)
    }

    private static func fence(_ line: String) -> (mark: String, language: String)? {
        for sign in ["`", "~"] {
            let count = line.prefix { String($0) == sign }.count
            let rest = line.dropFirst(count).trimmingCharacters(in: .whitespaces)
            if count >= 3, !rest.contains("`") {
                return (String(repeating: sign, count: count), rest.components(separatedBy: " ")[0])
            }
        }
        return nil
    }

    private static func heading(_ line: String) -> Block? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).hasPrefix(" ") else { return nil }
        return .heading(level, line.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    private static func item(_ line: String) -> Block? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let body = line.trimmingCharacters(in: .whitespaces)
        let depth = min(indent / 2, 4)
        if let sign = body.first, "-*+•".contains(sign), body.dropFirst().hasPrefix(" ") {
            return .item(depth: depth, marker: "•", text: body.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        let rest = body.dropFirst(digits.count)
        if (1...3).contains(digits.count), rest.hasPrefix(". ") || rest.hasPrefix(") ") {
            return .item(depth: depth, marker: digits + ".", text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func isRule(_ line: String) -> Bool {
        let signs = line.filter { $0 != " " }
        guard signs.count >= 3, let first = signs.first, "-*_".contains(first) else { return false }
        return signs.allSatisfy { $0 == first }
    }

    private static func unquote(_ line: String) -> String {
        line.dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func isDivider(_ line: String) -> Bool {
        line.contains("-") && line.contains("|") && line.allSatisfy { "|-: \t".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|").map {
            $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces)
        }
    }
}
