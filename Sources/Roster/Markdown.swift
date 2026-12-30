import SwiftUI
import AppKit

/// The formatting Claude uses in replies: headings, lists, code, tables and quotes.
enum Markdown {
    enum Part: Equatable {
        case heading(Int, String), text(String), code(String, String), quote(String), rule
        case item(depth: Int, mark: String, String)
        case table([String], [[String]])
    }

    static func parts(_ source: String) -> [Part] {
        var out: [Part] = [], text: [String] = []
        func end() { if !text.isEmpty { out.append(.text(text.joined(separator: "\n"))); text = [] } }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i], t = line.trimmingCharacters(in: .whitespaces)
            i += 1
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                end()
                let fence = String(t.prefix { $0 == t.first }), indent = line.prefix { $0 == " " }.count
                var code: [String] = []
                while i < lines.count {
                    let l = lines[i], s = l.trimmingCharacters(in: .whitespaces); i += 1
                    if s.hasPrefix(fence), s.allSatisfy({ $0 == fence.first }) { break }
                    code.append(String(l.dropFirst(min(indent, l.prefix { $0 == " " }.count))))
                }
                out.append(.code(t.dropFirst(fence.count).trimmingCharacters(in: .whitespaces), code.joined(separator: "\n")))
            } else if t.isEmpty { end() }
            else if let level = heading(t) { end(); out.append(.heading(level, t.dropFirst(level).trimmingCharacters(in: CharacterSet(charactersIn: " #")))) }
            else if t.count >= 3, let c = t.first, "-*_".contains(c), t.allSatisfy({ $0 == c || $0 == " " }) { end(); out.append(.rule) }
            else if t.hasPrefix(">") {
                end()
                var quote = [t]
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") { quote.append(lines[i].trimmingCharacters(in: .whitespaces)); i += 1 }
                out.append(.quote(quote.map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")))
            } else if t.contains("|"), i < lines.count, isRuler(lines[i]) {
                end()
                let head = cells(t); var rows: [[String]] = []; i += 1
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    let r = cells(lines[i]); i += 1
                    rows.append((0..<head.count).map { $0 < r.count ? r[$0] : "" })
                }
                out.append(.table(head, rows))
            } else if let (mark, rest) = item(t) {
                end()
                out.append(.item(depth: min(line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 2, 5), mark: mark, rest))
            } else if text.isEmpty, line.hasPrefix("  "), case .item(let d, let m, let s)? = out.last, i >= 2, !lines[i - 2].trimmingCharacters(in: .whitespaces).isEmpty {
                out[out.count - 1] = .item(depth: d, mark: m, s + "\n" + t)  // A list item that runs over several lines.
            } else { text.append(t) }
        }
        end()
        return out
    }
    private static func heading(_ t: String) -> Int? {
        let n = t.prefix { $0 == "#" }.count
        return (1...6).contains(n) && t.dropFirst(n).first == " " ? n : nil
    }
    private static func item(_ t: String) -> (String, String)? {
        if let c = t.first, "-*+".contains(c), t.dropFirst().first == " " {
            let rest = t.dropFirst(2)
            if rest.hasPrefix("[ ] ") { return ("☐", String(rest.dropFirst(4))) }
            if rest.lowercased().hasPrefix("[x] ") { return ("☑", String(rest.dropFirst(4))) }
            return ("•", String(rest))
        }
        let n = t.prefix { $0.isASCII && $0.isNumber }
        guard (1...4).contains(n.count), let dot = t.dropFirst(n.count).first, ".)".contains(dot), t.dropFirst(n.count + 1).first == " " else { return nil }
        return (n + ".", String(t.dropFirst(n.count + 2)))
    }
    private static func isRuler(_ l: String) -> Bool {
        let t = l.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: ".contains($0) }
    }
    private static func cells(_ l: String) -> [String] {
        var t = l.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        var out = [""], code = false, escaped = false
        for c in t {
            if c == "`" { code.toggle() }
            if c == "|", !code, !escaped { out.append("") } else if c == "|", escaped { out[out.count - 1].removeLast(); out[out.count - 1].append(c) } else { out[out.count - 1].append(c) }
            escaped = c == "\\"
        }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }
    /// Bold, italics, links and `code` inside a line.
    static func inline(_ s: String, _ size: Double = 13) -> AttributedString {
        guard var a = try? AttributedString(markdown: s, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)) else { return AttributedString(s) }
        for r in a.runs where r.inlinePresentationIntent?.contains(.code) == true {
            a[r.range].font = .system(size: size - 1, design: .monospaced)
            a[r.range].backgroundColor = Color.primary.opacity(0.07)
        }
        // A link whose text names one site but leads to another says so.
        for (url, range) in a.runs[\.link].reversed() {
            guard let url, let real = url.host()?.lowercased() else { continue }
            let shown = String(a[range].characters).trimmingCharacters(in: .whitespaces).lowercased()
            let named = URL(string: shown.contains("://") ? shown : "https://" + shown)?.host()
            guard !shown.contains(" "), let named, named.contains("."), named.replacingOccurrences(of: "www.", with: "") != real.replacingOccurrences(of: "www.", with: "") else { continue }
            a.insert(AttributedString(" (\(real))"), at: range.upperBound)
        }
        return a
    }
}

/// Draws a reply. Only drawn again when the text changes.
struct MarkdownView: View, Equatable {
    let text: String
    @Environment(\.chatSize) private var size
    static func == (a: Self, b: Self) -> Bool { a.text == b.text }
    private func line(_ s: String) -> AttributedString { Markdown.inline(s, size) }
    var body: some View {
        let parts = Markdown.parts(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(parts.indices, id: \.self) { i in part(parts[i]).padding(.top, spaceAbove(i, parts)) }
        }
        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func spaceAbove(_ i: Int, _ p: [Markdown.Part]) -> CGFloat {
        guard i > 0 else { return 0 }
        if case .heading = p[i] { return 6 }
        if case .item = p[i], case .item = p[i - 1] { return -5 }
        return 0
    }
    @ViewBuilder private func part(_ p: Markdown.Part) -> some View {
        switch p {
        case .heading(let n, let s): Text(line(s)).font(.system(size: size + (n == 1 ? 4 : n == 2 ? 2 : 0))).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        case .text(let s): Text(line(s)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case .item(let depth, let mark, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mark).foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 14, alignment: .trailing)
                Text(line(s)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 14)
        case .code(let language, let s): CodeView(language: language, code: s)
        case .quote(let s):
            Text(line(s)).foregroundStyle(.secondary).lineSpacing(3).padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 3) }
        case .rule: Divider()
        case .table(let head, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 7) {
                    GridRow { ForEach(head.indices, id: \.self) { Text(line(head[$0])).fontWeight(.semibold) } }
                    ForEach(rows.indices, id: \.self) { r in
                        Divider().gridCellUnsizedAxes(.horizontal)
                        GridRow { ForEach(rows[r].indices, id: \.self) { Text(line(rows[r][$0])).frame(maxWidth: 320, alignment: .leading).fixedSize(horizontal: false, vertical: true) } }
                    }
                }
                .padding(12)
            }
            .card()
        }
    }
}

struct CodeView: View {
    let language, code: String
    @Environment(\.chatSize) private var size
    @State private var copied = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(language.isEmpty ? "Code" : language).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType: .string); copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption) }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(size: size - 1, design: .monospaced)).lineSpacing(2).fixedSize().padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .card()
    }
}
