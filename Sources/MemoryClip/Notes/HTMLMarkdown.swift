import Foundation

/// Markdown from the `public.html` a browser or Electron app puts on the
/// pasteboard, in the flavour Obsidian produces when HTML is pasted into it:
/// ATX headings, `-` bullets, `*` and `**` emphasis, fenced code and GFM pipe
/// tables.
///
/// The HTML is read by a small tolerant parser rather than `XMLDocument`'s
/// tidy mode, which misreads UTF-8 that has no charset declaration, rejects
/// text with no tags around it, and skips tidying a fragment that already
/// happens to be well-formed XML. Nothing here touches WebKit or AppKit, so it
/// runs on any thread.
///
/// Formatting carried only by CSS (`font-weight: 700` on a span,
/// `white-space: pre` on a div) is not read: only the element names are.
enum HTMLMarkdown {
    /// Markdown rendering of an HTML fragment as found on the pasteboard, or nil
    /// when the data doesn't parse or yields no text.
    nonisolated static func markdown(fromHTML data: Data) -> String? {
        guard let html = decode(data) else { return nil }
        let root = HTMLTree.parse(html)
        let body = root.firstDescendant(named: "body") ?? root
        let markdown = MarkdownRenderer().blocks(body.children)
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return markdown.isEmpty ? nil : markdown
    }

    /// UTF-8, with a byte-order mark honoured when one is present.
    private nonisolated static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if bytes.starts(with: [0xFF, 0xFE]) {
            return String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        }
        if bytes.starts(with: [0xFE, 0xFF]) {
            return String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Tree

/// An element (`tag` set) or a run of text (`tag` nil).
private final class HTMLNode {
    let tag: String?
    let attributes: [String: String]
    var text: String
    var children: [HTMLNode] = []

    init(tag: String?, attributes: [String: String] = [:], text: String = "") {
        self.tag = tag
        self.attributes = attributes
        self.text = text
    }

    var isText: Bool { tag == nil }

    /// Whether a block-level element sits anywhere below this one, outside
    /// the subtrees that are never rendered.
    lazy var containsBlock: Bool = children.contains { child in
        guard let tag = child.tag, !HTMLTags.ignored.contains(tag) else { return false }
        return HTMLTags.block.contains(tag) || child.containsBlock
    }

    func firstDescendant(named name: String) -> HTMLNode? {
        for child in children {
            if child.tag == name { return child }
            if let found = child.firstDescendant(named: name) { return found }
        }
        return nil
    }

    func descendants(named name: String) -> [HTMLNode] {
        children.flatMap { child in
            (child.tag == name ? [child] : []) + child.descendants(named: name)
        }
    }

    var classes: [Substring] {
        (attributes["class"] ?? "").split(whereSeparator: \.isWhitespace)
    }
}

private enum HTMLTags {
    /// Elements whose content is never rendered.
    static let ignored: Set<String> = [
        "head", "script", "style", "title", "meta", "link", "template", "noscript",
        "textarea", "select", "option", "button", "svg", "canvas", "iframe",
        "object", "embed", "video", "audio", "map"
    ]

    static let block: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "caption", "center",
        "dd", "details", "dialog", "div", "dl", "dt", "fieldset", "figcaption",
        "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header",
        "hgroup", "hr", "html", "li", "main", "menu", "nav", "ol", "p", "pre",
        "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead",
        "tr", "ul"
    ]

    static let void: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link",
        "meta", "param", "source", "track", "wbr"
    ]

    /// Elements whose content is raw text up to the matching end tag.
    static let rawText: Set<String> = ["script", "style", "title", "textarea", "xmp"]

    /// Start tags that close an open `<p>`.
    static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "dd", "details", "div", "dl",
        "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2",
        "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "menu", "nav", "ol",
        "p", "pre", "section", "table", "ul"
    ]

    static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
}

// MARK: - Parsing

/// A forgiving HTML parser: unclosed elements are closed the way a browser
/// closes them (`<li>`, `<p>`, table cells), stray end tags are dropped, and a
/// `<` that does not start a tag is text.
private struct HTMLTree {
    private let scalars: [Unicode.Scalar]
    private var index = 0
    private let root = HTMLNode(tag: "#root")
    private var stack: [HTMLNode]
    private static let maxDepth = 256

    private init(_ html: String) {
        scalars = Array(html.unicodeScalars)
        stack = [root]
    }

    static func parse(_ html: String) -> HTMLNode {
        var tree = HTMLTree(html)
        tree.run()
        return tree.root
    }

    private enum Token {
        case start(String, [String: String], selfClosing: Bool)
        case end(String)
        case skip
    }

    private mutating func run() {
        var text = String.UnicodeScalarView()
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "<", let (token, next) = tag(at: index) {
                appendText(String(text))
                text.removeAll()
                index = next
                handle(token)
            } else {
                text.append(scalar)
                index += 1
            }
        }
        appendText(String(text))
    }

    private mutating func handle(_ token: Token) {
        switch token {
        case .skip:
            break
        case .start(let name, let attributes, let selfClosing):
            open(name, attributes: attributes, selfClosing: selfClosing)
            if HTMLTags.rawText.contains(name), !selfClosing {
                skipRawText(until: name)
            }
        case .end(let name):
            // `</br>` is read as `<br>` by browsers.
            if name == "br" {
                open("br", attributes: [:], selfClosing: true)
            } else if let position = stack.lastIndex(where: { $0.tag == name }), position > 0 {
                stack.removeSubrange(position...)
            }
        }
    }

    private mutating func open(_ name: String, attributes: [String: String], selfClosing: Bool) {
        closeImplied(by: name)
        let node = HTMLNode(tag: name, attributes: attributes)
        stack[stack.count - 1].children.append(node)
        // Past `maxDepth`, elements are kept but not opened, so their content
        // lands beside them and rendering never recurses deeper than this.
        if !HTMLTags.void.contains(name), !selfClosing, stack.count < Self.maxDepth {
            stack.append(node)
        }
    }

    /// Pops the open element a new `name` start tag implicitly ends.
    private mutating func closeImplied(by name: String) {
        switch name {
        case "li":
            close(["li"], within: ["ul", "ol", "menu"])
        case "dt", "dd":
            close(["dt", "dd"], within: ["dl"])
        case "tr":
            close(["tr"], within: ["table"])
        case "td", "th":
            close(["td", "th"], within: ["tr", "table"])
        case "thead", "tbody", "tfoot":
            close(["thead", "tbody", "tfoot"], within: ["table"])
        default:
            break
        }
        if HTMLTags.closesParagraph.contains(name) {
            close(["p"], within: ["td", "th", "table", "caption", "button"])
        }
        if HTMLTags.headings.contains(name), let top = stack.last?.tag, HTMLTags.headings.contains(top) {
            stack.removeLast()
        }
    }

    /// Pops up to and including the nearest open element in `targets`, unless
    /// an element in `boundaries` is open above it.
    private mutating func close(_ targets: Set<String>, within boundaries: Set<String>) {
        for position in stack.indices.reversed() where position > 0 {
            guard let tag = stack[position].tag else { continue }
            if targets.contains(tag) {
                stack.removeSubrange(position...)
                return
            }
            if boundaries.contains(tag) { return }
        }
    }

    private mutating func appendText(_ raw: String) {
        guard !raw.isEmpty else { return }
        let decoded = Entities.decode(raw)
        let parent = stack[stack.count - 1]
        if let last = parent.children.last, last.isText {
            last.text += decoded
        } else {
            parent.children.append(HTMLNode(tag: nil, text: decoded))
        }
    }

    private mutating func skipRawText(until name: String) {
        let closing = Array("</\(name)".unicodeScalars)
        var position = index
        while position + closing.count <= scalars.count {
            let candidate = scalars[position..<(position + closing.count)]
            if zip(candidate, closing).allSatisfy({ Self.lowercased($0) == $1 }) {
                var end = position + closing.count
                while end < scalars.count, scalars[end] != ">" { end += 1 }
                index = min(end + 1, scalars.count)
                return
            }
            position += 1
        }
        index = scalars.count
    }

    // MARK: Tokens

    /// The markup starting at the `<` at `start`, and the index after it; nil
    /// when the `<` is plain text.
    private func tag(at start: Int) -> (Token, Int)? {
        let count = scalars.count
        guard start + 1 < count else { return nil }
        let next = scalars[start + 1]

        if next == "!" {
            if scalars[(start + 1)...].starts(with: "!--".unicodeScalars) {
                return (.skip, end(of: "-->", from: start + 4))
            }
            return (.skip, end(of: ">", from: start + 2))
        }
        if next == "?" {
            return (.skip, end(of: ">", from: start + 2))
        }
        if next == "/" {
            guard start + 2 < count else { return nil }
            guard Self.isLetter(scalars[start + 2]) else {
                return (.skip, end(of: ">", from: start + 2))
            }
            let (name, afterName) = readName(from: start + 2)
            return (.end(name), end(of: ">", from: afterName))
        }
        guard Self.isLetter(next) else { return nil }

        let (name, afterName) = readName(from: start + 1)
        var position = afterName
        var attributes: [String: String] = [:]
        var selfClosing = false
        while position < count {
            let scalar = scalars[position]
            if Self.isSpace(scalar) {
                position += 1
                continue
            }
            if scalar == ">" {
                return (.start(name, attributes, selfClosing: selfClosing), position + 1)
            }
            if scalar == "/" {
                selfClosing = true
                position += 1
                continue
            }
            selfClosing = false

            var key = String.UnicodeScalarView()
            while position < count {
                let scalar = scalars[position]
                if Self.isSpace(scalar) || scalar == "=" || scalar == ">" || scalar == "/", !key.isEmpty { break }
                key.append(Self.lowercased(scalar))
                position += 1
            }
            while position < count, Self.isSpace(scalars[position]) { position += 1 }

            var value = String.UnicodeScalarView()
            if position < count, scalars[position] == "=" {
                position += 1
                while position < count, Self.isSpace(scalars[position]) { position += 1 }
                if position < count, scalars[position] == "\"" || scalars[position] == "'" {
                    let quote = scalars[position]
                    position += 1
                    while position < count, scalars[position] != quote {
                        value.append(scalars[position])
                        position += 1
                    }
                    position += 1
                } else {
                    while position < count, !Self.isSpace(scalars[position]), scalars[position] != ">" {
                        value.append(scalars[position])
                        position += 1
                    }
                }
            }
            let name = String(key)
            if attributes[name] == nil {
                attributes[name] = Entities.decode(String(value))
            }
        }
        // A tag still open at the end of the input is dropped, as a browser
        // drops it.
        return (.skip, count)
    }

    private func readName(from start: Int) -> (String, Int) {
        var name = String.UnicodeScalarView()
        var position = start
        while position < scalars.count {
            let scalar = scalars[position]
            if Self.isSpace(scalar) || scalar == ">" || scalar == "/" { break }
            name.append(Self.lowercased(scalar))
            position += 1
        }
        return (String(name), position)
    }

    /// The index just past the next `terminator` at or after `start`, or the
    /// end of the input.
    private func end(of terminator: String, from start: Int) -> Int {
        let pattern = Array(terminator.unicodeScalars)
        var position = start
        while position + pattern.count <= scalars.count {
            if scalars[position..<(position + pattern.count)].elementsEqual(pattern) {
                return position + pattern.count
            }
            position += 1
        }
        return scalars.count
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{0C}"
    }

    private static func lowercased(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        ("A"..."Z").contains(scalar) ? Unicode.Scalar(scalar.value + 32)! : scalar
    }
}

// MARK: - Entities

private enum Entities {
    static func decode(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        let scalars = Array(raw.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "&", let (decoded, next) = entity(in: scalars, at: index) {
                out.append(decoded)
                index = next
            } else {
                out.append(scalars[index])
                index += 1
            }
        }
        return String(out)
    }

    /// The character an entity at `start` stands for, and the index after it.
    private static func entity(in scalars: [Unicode.Scalar], at start: Int) -> (Unicode.Scalar, Int)? {
        var position = start + 1
        guard position < scalars.count else { return nil }

        if scalars[position] == "#" {
            position += 1
            let hex = position < scalars.count && (scalars[position] == "x" || scalars[position] == "X")
            if hex { position += 1 }
            var value: UInt32 = 0
            var digits = 0
            while position < scalars.count, let digit = Int(String(scalars[position]), radix: hex ? 16 : 10) {
                value = value &* (hex ? 16 : 10) &+ UInt32(digit)
                digits += 1
                position += 1
            }
            guard digits > 0 else { return nil }
            if position < scalars.count, scalars[position] == ";" { position += 1 }
            let scalar = value == 0 ? nil : Unicode.Scalar(value)
            return (scalar ?? "\u{FFFD}", position)
        }

        var name = String.UnicodeScalarView()
        while position < scalars.count, name.count < 32, isAlphanumeric(scalars[position]) {
            name.append(scalars[position])
            position += 1
        }
        let key = String(name)
        if position < scalars.count, scalars[position] == ";", let value = named[key] {
            return (value, position + 1)
        }
        if let value = named[key], legacy.contains(key) {
            return (value, position)
        }
        return nil
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
    }

    /// Entities a browser accepts without the closing semicolon.
    private static let legacy: Set<String> = ["amp", "lt", "gt", "quot", "nbsp", "copy", "reg"]

    /// The Latin-1 entities, named in code-point order from U+00A0.
    private static let latin1 = [
        "nbsp", "iexcl", "cent", "pound", "curren", "yen", "brvbar", "sect", "uml",
        "copy", "ordf", "laquo", "not", "shy", "reg", "macr", "deg", "plusmn",
        "sup2", "sup3", "acute", "micro", "para", "middot", "cedil", "sup1",
        "ordm", "raquo", "frac14", "frac12", "frac34", "iquest", "Agrave",
        "Aacute", "Acirc", "Atilde", "Auml", "Aring", "AElig", "Ccedil", "Egrave",
        "Eacute", "Ecirc", "Euml", "Igrave", "Iacute", "Icirc", "Iuml", "ETH",
        "Ntilde", "Ograve", "Oacute", "Ocirc", "Otilde", "Ouml", "times",
        "Oslash", "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig",
        "agrave", "aacute", "acirc", "atilde", "auml", "aring", "aelig", "ccedil",
        "egrave", "eacute", "ecirc", "euml", "igrave", "iacute", "icirc", "iuml",
        "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml", "divide",
        "oslash", "ugrave", "uacute", "ucirc", "uuml", "yacute", "thorn", "yuml"
    ]

    private static let named: [String: Unicode.Scalar] = {
        var table: [String: UInt32] = [
            "amp": 0x26, "lt": 0x3C, "gt": 0x3E, "quot": 0x22, "apos": 0x27,
            "ensp": 0x2002, "emsp": 0x2003, "thinsp": 0x2009, "zwnj": 0x200C,
            "zwj": 0x200D, "ndash": 0x2013, "mdash": 0x2014, "lsquo": 0x2018,
            "rsquo": 0x2019, "sbquo": 0x201A, "ldquo": 0x201C, "rdquo": 0x201D,
            "bdquo": 0x201E, "dagger": 0x2020, "Dagger": 0x2021, "bull": 0x2022,
            "hellip": 0x2026, "prime": 0x2032, "Prime": 0x2033, "lsaquo": 0x2039,
            "rsaquo": 0x203A, "euro": 0x20AC, "trade": 0x2122, "larr": 0x2190,
            "uarr": 0x2191, "rarr": 0x2192, "darr": 0x2193, "harr": 0x2194,
            "lArr": 0x21D0, "rArr": 0x21D2, "hArr": 0x21D4, "minus": 0x2212,
            "infin": 0x221E, "asymp": 0x2248, "ne": 0x2260, "le": 0x2264,
            "ge": 0x2265, "check": 0x2713, "tab": 0x09, "newline": 0x0A
        ]
        for (offset, name) in latin1.enumerated() {
            table[name] = 0xA0 + UInt32(offset)
        }
        return table.compactMapValues { Unicode.Scalar($0) }
    }()
}

// MARK: - Rendering

private struct MarkdownRenderer {
    /// Stands in for `<br>` until a paragraph's spacing is settled.
    private static let lineBreak: Character = "\u{E000}"

    /// Renders `nodes` as Markdown blocks, gathering consecutive inline content
    /// into paragraphs.
    func blocks(_ nodes: [HTMLNode]) -> [String] {
        var out: [String] = []
        var run = ""
        func flush() {
            let paragraph = Self.paragraph(run)
            if !paragraph.isEmpty { out.append(paragraph) }
            run = ""
        }
        for node in nodes {
            if let tag = node.tag, HTMLTags.ignored.contains(tag) { continue }
            if let tag = node.tag, HTMLTags.block.contains(tag) || node.containsBlock {
                flush()
                out += block(node, tag: tag)
            } else {
                run += inline(node)
            }
        }
        flush()
        return out
    }

    private func block(_ node: HTMLNode, tag: String) -> [String] {
        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let text = flat(node.children)
            guard !text.isEmpty else { return [] }
            let level = Int(String(tag.dropFirst())) ?? 1
            return [String(repeating: "#", count: level) + " " + text]
        case "hr":
            return ["---"]
        case "pre":
            return codeBlock(node)
        case "blockquote":
            let inner = blocks(node.children).joined(separator: "\n\n")
            guard !inner.isEmpty else { return [] }
            return [inner.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> " + $0 }
                .joined(separator: "\n")]
        case "ul", "ol", "menu":
            return list(node)
        case "li":
            return list(HTMLNode(tag: "ul", attributes: [:]).adopting([node]))
        case "table":
            return table(node)
        default:
            return blocks(node.children)
        }
    }

    /// Block content flattened onto one line, for headings and table cells.
    private func flat(_ nodes: [HTMLNode]) -> String {
        blocks(nodes).joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: Blocks

    private func codeBlock(_ pre: HTMLNode) -> [String] {
        let codes = pre.descendants(named: "code")
        let source = codes.count == 1 ? codes[0] : pre
        var text = Self.rawText(source)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\u{A0}", with: " ")
        if text.hasPrefix("\n") { text.removeFirst() }
        while text.hasSuffix("\n") { text.removeLast() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let language = (source.classes + pre.classes).lazy.compactMap { name -> Substring? in
            for prefix in ["language-", "lang-"] where name.hasPrefix(prefix) {
                return name.dropFirst(prefix.count)
            }
            return nil
        }.first ?? ""
        let fence = String(repeating: "`", count: max(3, Self.longestRun(of: "`", in: text) + 1))
        return [fence + language + "\n" + text + "\n" + fence]
    }

    private func list(_ node: HTMLNode) -> [String] {
        let ordered = node.tag == "ol"
        let start = Int(node.attributes["start"]?.trimmingCharacters(in: .whitespaces) ?? "") ?? 1

        var items: [[String]] = []
        for child in node.children {
            if let tag = child.tag, HTMLTags.ignored.contains(tag) { continue }
            switch child.tag {
            case "li":
                items.append(blocks(child.children))
            case "ul", "ol":
                // A list nested straight inside a list belongs to the item
                // before it.
                if items.isEmpty {
                    items.append(list(child))
                } else {
                    items[items.count - 1] += list(child)
                }
            default:
                let content = blocks([child])
                if !content.isEmpty { items.append(content) }
            }
        }
        guard !items.isEmpty else { return [] }

        let lines = items.enumerated().map { offset, content -> String in
            let marker = ordered ? "\(start + offset). " : "- "
            let body = content.joined(separator: "\n")
            guard !body.isEmpty else { return String(marker.dropLast()) }
            let indent = String(repeating: " ", count: marker.count)
            return body.split(separator: "\n", omittingEmptySubsequences: false)
                .enumerated()
                .map { index, line in
                    if index == 0 { return marker + line }
                    return line.isEmpty ? "" : indent + line
                }
                .joined(separator: "\n")
        }
        return [lines.joined(separator: "\n")]
    }

    private func table(_ node: HTMLNode) -> [String] {
        var rows: [[String]] = []
        var captions: [String] = []
        func collect(_ section: HTMLNode) {
            for child in section.children {
                switch child.tag {
                case "tr":
                    rows.append(cells(of: child))
                case "thead", "tbody", "tfoot":
                    collect(child)
                case "caption":
                    let caption = flat(child.children)
                    if !caption.isEmpty { captions.append(caption) }
                default:
                    break
                }
            }
        }
        collect(node)

        let columns = rows.map(\.count).max() ?? 0
        guard columns > 0 else { return captions }
        let padded = rows.map { $0 + Array(repeating: "", count: columns - $0.count) }
        func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        let table = [line(padded[0]), line(Array(repeating: "---", count: columns))]
            + padded.dropFirst().map(line)
        return captions + [table.joined(separator: "\n")]
    }

    private func cells(of row: HTMLNode) -> [String] {
        var cells: [String] = []
        for cell in row.children where cell.tag == "td" || cell.tag == "th" {
            cells.append(flat(cell.children).replacingOccurrences(of: "|", with: "\\|"))
            let span = Int(cell.attributes["colspan"] ?? "") ?? 1
            if span > 1 { cells += Array(repeating: "", count: min(span, 100) - 1) }
        }
        return cells
    }

    // MARK: Inline

    private func inline(_ node: HTMLNode, inside active: Set<String> = []) -> String {
        guard let tag = node.tag else { return Self.collapse(node.text) }
        switch tag {
        case _ where HTMLTags.ignored.contains(tag):
            return ""
        case "br":
            return String(Self.lineBreak)
        case "strong", "b":
            let style = (node.attributes["style"] ?? "").replacingOccurrences(of: " ", with: "")
            // Google Docs wraps a whole copied selection in a bold that isn't.
            if style.contains("font-weight:normal") || style.contains("font-weight:400") {
                return children(node, inside: active)
            }
            return wrap(node, in: "**", inside: active)
        case "em", "i":
            return wrap(node, in: "*", inside: active)
        case "del", "s", "strike":
            return wrap(node, in: "~~", inside: active)
        case "mark":
            return wrap(node, in: "==", inside: active)
        case "code", "kbd", "samp", "tt":
            return codeSpan(node)
        case "a":
            return link(node, inside: active)
        case "img":
            guard let src = node.attributes["src"], !src.isEmpty else { return "" }
            let alt = Self.collapse(node.attributes["alt"] ?? "").trimmingCharacters(in: .whitespaces)
            return "![\(alt)](\(Self.destination(src)))"
        case "input":
            guard node.attributes["type"]?.lowercased() == "checkbox" else { return "" }
            return node.attributes["checked"] == nil ? "[ ] " : "[x] "
        default:
            return children(node, inside: active)
        }
    }

    private func children(_ node: HTMLNode, inside active: Set<String>) -> String {
        node.children.map { inline($0, inside: active) }.joined()
    }

    /// `delimiter` around the element's content, with surrounding spaces moved
    /// outside it so `<b> x </b>` reads ` **x** `.
    private func wrap(_ node: HTMLNode, in delimiter: String, inside active: Set<String>) -> String {
        let content = children(node, inside: active.union([delimiter]))
        guard !active.contains(delimiter) else { return content }
        let (lead, core, trail) = Self.split(content)
        guard !core.isEmpty, core != String(Self.lineBreak) else { return content }
        return lead + delimiter + core + delimiter + trail
    }

    private func codeSpan(_ node: HTMLNode) -> String {
        let content = Self.collapse(Self.rawText(node))
            .replacingOccurrences(of: "\u{A0}", with: " ")
        guard !content.trimmingCharacters(in: .whitespaces).isEmpty else { return content.isEmpty ? "" : " " }
        let fence = String(repeating: "`", count: Self.longestRun(of: "`", in: content) + 1)
        let pad = content.hasPrefix("`") || content.hasSuffix("`") ? " " : ""
        return fence + pad + content + pad + fence
    }

    private func link(_ node: HTMLNode, inside active: Set<String>) -> String {
        let content = children(node, inside: active)
            .replacingOccurrences(of: String(Self.lineBreak), with: " ")
        let href = (node.attributes["href"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let (lead, core, trail) = Self.split(content)
        guard !href.isEmpty, !href.lowercased().hasPrefix("javascript:"), !core.isEmpty else { return content }
        if href.contains(":"), !href.contains(" "), core == href || "mailto:" + core == href {
            return lead + "<" + href + ">" + trail
        }
        return lead + "[" + core + "](" + Self.destination(href) + ")" + trail
    }

    // MARK: Text

    /// A paragraph's inline run with HTML spacing settled: whitespace collapsed,
    /// lines trimmed, at most one blank line in a row.
    private static func paragraph(_ run: String) -> String {
        let text = squeeze(run, spaces: [" "]).replacingOccurrences(of: "\u{A0}", with: " ")
        var lines: [String] = []
        for line in text.split(separator: lineBreak, omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(trimmed)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Runs of HTML whitespace as one space. A non-breaking space is kept.
    private static func collapse(_ text: String) -> String {
        squeeze(text, spaces: [" ", "\t", "\n", "\r", "\u{0C}"])
    }

    /// Each run of `spaces` as a single space.
    private static func squeeze(_ text: String, spaces: Set<Unicode.Scalar>) -> String {
        var out = String.UnicodeScalarView()
        var inRun = false
        for scalar in text.unicodeScalars {
            if spaces.contains(scalar) {
                if !inRun { out.append(" ") }
                inRun = true
            } else {
                out.append(scalar)
                inRun = false
            }
        }
        return String(out)
    }

    /// Leading spaces, the rest, and trailing spaces.
    private static func split(_ text: String) -> (String, String, String) {
        let isSpace: (Character) -> Bool = { $0 == " " || $0 == "\u{A0}" }
        let lead = text.prefix(while: isSpace)
        let rest = text.dropFirst(lead.count)
        let trailCount = rest.reversed().prefix(while: isSpace).count
        return (String(lead), String(rest.dropLast(trailCount)), String(rest.suffix(trailCount)))
    }

    /// Text content with whitespace kept, `<br>` as a newline and each block
    /// child ending its own line.
    private static func rawText(_ node: HTMLNode) -> String {
        var out = ""
        for child in node.children {
            guard let tag = child.tag else {
                out += child.text
                continue
            }
            if HTMLTags.ignored.contains(tag) { continue }
            if tag == "br" {
                out += "\n"
            } else {
                out += rawText(child)
                if HTMLTags.block.contains(tag), !out.hasSuffix("\n") { out += "\n" }
            }
        }
        return out
    }

    private static func longestRun(of character: Character, in text: String) -> Int {
        var longest = 0
        var current = 0
        for scalar in text {
            current = scalar == character ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    /// A link or image destination CommonMark reads back intact.
    private static func destination(_ url: String) -> String {
        var url = url.replacingOccurrences(of: " ", with: "%20")
        if url.count(where: { $0 == "(" }) != url.count(where: { $0 == ")" }) {
            url = url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        }
        return url
    }
}

private extension HTMLNode {
    func adopting(_ nodes: [HTMLNode]) -> HTMLNode {
        children = nodes
        return self
    }
}
