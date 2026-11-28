import Foundation

/// A flat, serialization-friendly snapshot of a `ClipItem`.
///
/// The SwiftData model is mapped to this record before export, so this layer
/// stays free of any SwiftData dependency. Binary payloads are carried as
/// Base64 strings; `richTextBase64`, `htmlBase64` and `imageBase64` are JSON-only — the CSV
/// format intentionally excludes them (see `ExportService.csv(from:)`).
struct ClipExport: Codable, Sendable {
    /// The export format this record's shape belongs to. Version 2 added
    /// `isScreenshot`, `originalText` and `screenshotSignature`; documents
    /// missing them decode as version 1 with the defaults below.
    static let formatVersion = 2

    var kind: String            // ClipKind.rawValue
    var text: String?
    var colorHex: String?
    var fileURLs: [String]
    var sourceAppBundleID: String?
    var sourceAppName: String?
    var createdAt: Date
    var lastUsedAt: Date?
    var isPinned: Bool
    /// The pinboard the clip was filed in, by name (PRD 06). nil means the
    /// clip sat in Pinned (when `isPinned`) or nowhere at all.
    var pinboard: String? = nil
    /// The board's colour, a `PinboardColor` raw value, exported so a board
    /// the top-level `pinboards` list does not describe can still be
    /// recreated faithfully. An unknown value is tolerated on import.
    var pinboardColor: String? = nil
    /// The clip's spot in its board's manual order. On import it is written
    /// back verbatim: merging into a board that already has members may tie,
    /// and the order comparator's createdAt tiebreak absorbs that.
    var pinboardOrder: Double? = nil
    /// Whether this clip is a screenshot reference (kind `.file`, pixels on
    /// disk). Without it an exported screenshot comes back as an ordinary
    /// file — permanently invisible to the OCR and thumbnail pipelines
    /// that `isScreenshot` is the membership card for.
    var isScreenshot: Bool = false
    /// The URL as copied, when `text` holds the cleaned version. Carried so
    /// an imported link restores the badge and the restore row, not just
    /// the cleaned text.
    var originalText: String? = nil
    /// The file signature the screenshot watcher tracks, so an imported
    /// screenshot's staleness bookkeeping survives the trip.
    var screenshotSignature: String? = nil
    // NOTE: richTextData/imageData are intentionally omitted from CSV;
    // they travel as Base64 in JSON ONLY (kept out of the CSV columns below).
    var richTextBase64: String? // JSON-only field; excluded from CSV columns
    var htmlBase64: String? = nil // JSON-only field; excluded from CSV columns
    var imageBase64: String?    // JSON-only field; excluded from CSV columns

    /// Decode a record from any format version: fields added in version 2
    /// are read when present and defaulted when a version-1 file lacks them.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(String.self, forKey: .kind)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        fileURLs = try container.decode([String].self, forKey: .fileURLs)
        sourceAppBundleID = try container.decodeIfPresent(String.self, forKey: .sourceAppBundleID)
        sourceAppName = try container.decodeIfPresent(String.self, forKey: .sourceAppName)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        isPinned = try container.decode(Bool.self, forKey: .isPinned)
        pinboard = try container.decodeIfPresent(String.self, forKey: .pinboard)
        pinboardColor = try container.decodeIfPresent(String.self, forKey: .pinboardColor)
        pinboardOrder = try container.decodeIfPresent(Double.self, forKey: .pinboardOrder)
        isScreenshot = try container.decodeIfPresent(Bool.self, forKey: .isScreenshot) ?? false
        originalText = try container.decodeIfPresent(String.self, forKey: .originalText)
        screenshotSignature = try container.decodeIfPresent(String.self, forKey: .screenshotSignature)
        richTextBase64 = try container.decodeIfPresent(String.self, forKey: .richTextBase64)
        htmlBase64 = try container.decodeIfPresent(String.self, forKey: .htmlBase64)
        imageBase64 = try container.decodeIfPresent(String.self, forKey: .imageBase64)
    }

    init(
        kind: String,
        text: String?,
        colorHex: String?,
        fileURLs: [String],
        sourceAppBundleID: String?,
        sourceAppName: String?,
        createdAt: Date,
        lastUsedAt: Date?,
        isPinned: Bool,
        pinboard: String? = nil,
        pinboardColor: String? = nil,
        pinboardOrder: Double? = nil,
        isScreenshot: Bool = false,
        originalText: String? = nil,
        screenshotSignature: String? = nil,
        richTextBase64: String? = nil,
        htmlBase64: String? = nil,
        imageBase64: String? = nil
    ) {
        self.kind = kind
        self.text = text
        self.colorHex = colorHex
        self.fileURLs = fileURLs
        self.sourceAppBundleID = sourceAppBundleID
        self.sourceAppName = sourceAppName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.isPinned = isPinned
        self.pinboard = pinboard
        self.pinboardColor = pinboardColor
        self.pinboardOrder = pinboardOrder
        self.isScreenshot = isScreenshot
        self.originalText = originalText
        self.screenshotSignature = screenshotSignature
        self.richTextBase64 = richTextBase64
        self.htmlBase64 = htmlBase64
        self.imageBase64 = imageBase64
    }
}

/// One pinboard as the export lists it: a name, a colour and a place in the
/// chip strip.
struct PinboardExport: Codable, Sendable, Equatable {
    var name: String
    /// A `PinboardColor` raw value; tolerated when unknown on import.
    var color: String?
    /// Position in the chip strip at export time.
    var order: Int?
}

/// A whole export read back in: the boards, then the clips. Boards travel
/// at the top level rather than inside clip records because a board with
/// zero members is still a board.
struct ImportDocument: Sendable {
    var pinboards: [PinboardExport]
    var clips: [ClipExport]
}

/// Serializes clip history to JSON or CSV.
///
/// Pure functions only — no UI, no SwiftData, no pasteboard access. Dates are
/// rendered as whole-second ISO 8601 strings (`2026-08-07T12:34:56Z`) in both
/// formats; sub-second precision is deliberately dropped so JSON and CSV agree.
enum ExportService {
    /// Errors thrown while producing an export string.
    enum ExportError: Error {
        /// The encoder produced data that could not be interpreted as UTF-8.
        case utf8EncodingFailed
    }

    /// Errors thrown while reading an export back in.
    ///
    /// `LocalizedError` rather than a bare `Error`: each of these is shown to
    /// the person who picked the file, so each has to say, in their language,
    /// what is wrong with it.
    enum ImportError: LocalizedError, Equatable {
        /// Not the JSON array `json(from:)` writes.
        case malformedDocument
        /// A record names a `kind` no version of MemoryClip has written.
        case unknownKind(String)
        /// A Base64 payload does not decode.
        case malformedPayload

        var errorDescription: String? {
            switch self {
            case .malformedDocument:
                return loc("This is not a MemoryClip JSON export.")
            case .unknownKind(let kind):
                return loc("The file holds a clip of an unknown kind (%@).", kind)
            case .malformedPayload:
                return loc("The file holds a clip whose image or rich-text payload is damaged.")
            }
        }
    }

    // MARK: Mapping

    /// Flatten a stored clip into its export record.
    ///
    /// Kept here (rather than inline at the call site) so the field-by-field
    /// mapping — which is easy to get subtly wrong, e.g. swapping bundle id
    /// and app name — is covered by tests.
    static func export(from item: ClipItem) -> ClipExport {
        ClipExport(
            kind: item.kind.rawValue,
            text: item.text,
            colorHex: item.colorHex,
            fileURLs: item.fileURLStrings,
            sourceAppBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            createdAt: item.createdAt,
            lastUsedAt: item.lastUsedAt,
            isPinned: item.isPinned,
            pinboard: item.pinboard?.name,
            pinboardColor: item.pinboard?.colorName,
            pinboardOrder: item.pinboardOrder,
            isScreenshot: item.isScreenshot,
            originalText: item.originalText,
            screenshotSignature: item.screenshotSignature,
            richTextBase64: Self.base64(item.richTextData),
            htmlBase64: Self.base64(item.htmlData),
            imageBase64: Self.base64(item.imageData)
        )
    }

    /// Flatten a pinboard into its export record.
    static func export(from board: Pinboard) -> PinboardExport {
        PinboardExport(name: board.name, color: board.colorName, order: board.order)
    }

    /// Base64 for a payload, treating empty as absent.
    ///
    /// `imageData` carries `@Attribute(.externalStorage)`. Rows written before
    /// that attribute existed, whose column was NULL, read back through the
    /// external-storage accessor as an EMPTY `Data` rather than `nil` — so a
    /// plain `?.base64EncodedString()` would emit `""` for every pre-existing
    /// text clip instead of `null`. Every other consumer already guards with
    /// `!isEmpty`; this keeps the export format honest too.
    private static func base64(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        return data.base64EncodedString()
    }

    /// Flatten a history, preserving order.
    static func exports(from items: [ClipItem]) -> [ClipExport] {
        items.map(export(from:))
    }

    /// The CSV header row, in exact column order.
    static let csvHeader = [
        "kind",
        "text", // loc:skip - a CSV column name, not the type:text filter phrase
        "colorHex",
        "fileURLs",
        "sourceAppName",
        "createdAt",
        "lastUsedAt",
        "isPinned",
        "pinboard",
        "isScreenshot",
    ].joined(separator: ",")

    // MARK: Streaming

    /// Emits an export document one clip at a time.
    ///
    /// Building the whole document first is an out-of-memory risk: 500 image
    /// clips (642 MB of blobs) become ~856 MB of Base64 strings, all live at
    /// once, plus the encoded document on top. A caller that fetches clips in
    /// pages and appends each `chunk` to a file never holds more than one page.
    ///
    /// The output is byte-identical to `json(from:)` / `csv(from:)` — those
    /// are implemented on top of this type so the two cannot drift apart.
    struct Stream {
        enum Format { case json, csv }

        let format: Format
        private var wroteAny = false
        private let encoder: JSONEncoder
        private let dateFormatter = ISO8601DateFormatter()
        /// For a JSON export that carries pinboards: the document's opening
        /// `{"pinboards":…,"clips":` prefix. nil keeps the legacy bare-array
        /// shape, so a board-less export still reads in older builds.
        private let pinboardsPrefix: String?

        init(format: Format, pinboards: [PinboardExport] = []) {
            self.format = format
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            self.encoder = encoder
            if format == .json, !pinboards.isEmpty,
               let data = try? encoder.encode(pinboards),
               let text = String(data: data, encoding: .utf8) {
                let indented = text
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .enumerated()
                    .map { index, line in index == 0 ? line : "  " + line }
                    .joined(separator: "\n")
                pinboardsPrefix = "{\n  \"formatVersion\": \(ClipExport.formatVersion),\n  \"pinboards\": " + indented + ",\n  \"clips\": "
            } else {
                pinboardsPrefix = nil
            }
        }

        /// Text to write before any clip: the CSV header row; for JSON, the
        /// pinboard prefix when the export carries boards, else nothing
        /// (whose opening bracket rides along with the first record so an
        /// empty export can still be the canonical `[]`).
        var header: String {
            switch format {
            case .json: return pinboardsPrefix ?? ""
            case .csv: return csvHeader
            }
        }

        /// Text for the next clip, including whatever separator precedes it.
        mutating func chunk(for clip: ClipExport) throws -> String {
            defer { wroteAny = true }
            switch format {
            case .json:
                let data = try encoder.encode(clip)
                guard let object = String(data: data, encoding: .utf8) else {
                    throw ExportError.utf8EncodingFailed
                }
                // Objects nested in a pretty-printed array carry one extra
                // level of indentation.
                let indented = object
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { "  " + $0 }
                    .joined(separator: "\n")
                return (wroteAny ? ",\n" : "[\n") + indented
            case .csv:
                let fields = [
                    clip.kind,
                    clip.text ?? "",
                    clip.colorHex ?? "",
                    clip.fileURLs.joined(separator: "; "),
                    clip.sourceAppName ?? "",
                    dateFormatter.string(from: clip.createdAt),
                    clip.lastUsedAt.map(dateFormatter.string(from:)) ?? "",
                    clip.isPinned ? "true" : "false",
                    clip.pinboard ?? "",
                    clip.isScreenshot ? "true" : "false",
                ]
                return "\n" + fields.map { csvEscaped(csvDefused($0)) }.joined(separator: ",")
            }
        }

        /// Text closing the document.
        var footer: String {
            switch format {
            // The pretty-printing encoder renders an empty array as "[\n\n]";
            // emit the canonical compact form instead. A pinboard document
            // closes its own brace after the clips array.
            case .json:
                let close = wroteAny ? "\n]" : "[]"
                return pinboardsPrefix == nil ? close : close + "\n}"
            case .csv: return ""
            }
        }
    }

    /// Render a whole batch through `Stream`, for callers small enough not to
    /// care (tests, and the in-memory `json`/`csv` entry points).
    static func document(
        from clips: [ClipExport],
        format: Stream.Format,
        pinboards: [PinboardExport] = []
    ) throws -> String {
        var stream = Stream(format: format, pinboards: pinboards)
        var output = stream.header
        for clip in clips {
            output += try stream.chunk(for: clip)
        }
        return output + stream.footer
    }

    // MARK: JSON

    /// Pretty-printed JSON with stable (alphabetically sorted) keys and
    /// ISO 8601 dates. Includes `richTextBase64` / `imageBase64` when present.
    static func json(from clips: [ClipExport]) throws -> String {
        try document(from: clips, format: .json)
    }

    /// The whole-history variant: clips plus the pinboards they belong to,
    /// as a `{"pinboards":…,"clips":…}` document. A board-less history still
    /// exports the original bare array, so a file an older build wrote and
    /// a file this build writes look the same when there is nothing to add.
    static func json(from clips: [ClipExport], pinboards: [PinboardExport]) throws -> String {
        try document(from: clips, format: .json, pinboards: pinboards)
    }

    // MARK: Import

    /// Decode the document `json(from:)` writes.
    ///
    /// Two shapes exist: the original bare array of clips, and the pinboard
    /// document (`{"pinboards":…,"clips":…}`) a history with boards exports
    /// as. Both read back the same way; anything else fails the whole file.
    ///
    /// All-or-nothing: one record the decoder cannot read fails the whole
    /// file. A partial import is the worst outcome on offer — a history that
    /// looks restored, is not, and says nothing about where it stopped.
    static func imports(fromJSON json: String) throws -> ImportDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = Data(json.utf8)
        // The bare array first: an object never decodes as one, and the
        // legacy shape stays the fast path.
        if let clips = try? decoder.decode([ClipExport].self, from: data) {
            return ImportDocument(pinboards: [], clips: clips)
        }
        struct Document: Codable {
            /// Present from format version 2 onward; absent means a
            /// version-1 document. Parsed so a future version bump has
            /// somewhere to be checked — today every version reads the same.
            var formatVersion: Int?
            var pinboards: [PinboardExport]?
            var clips: [ClipExport]
        }
        guard let document = try? decoder.decode(Document.self, from: data) else {
            throw ImportError.malformedDocument
        }
        return ImportDocument(pinboards: document.pinboards ?? [], clips: document.clips)
    }

    /// Rebuild a stored clip from its export record.
    ///
    /// The inverse of `export(from:)`, with one asymmetry: `contentHash` is
    /// DERIVED rather than read, because the export format has never carried
    /// it. Deriving it under `ContentParser`'s rules is what lands an imported
    /// clip on the identity the Mac it came from captured it with, so a clip
    /// this history already holds is recognised as the same clip.
    @MainActor
    static func item(from clip: ClipExport) throws -> ClipItem {
        guard let kind = ClipKind(rawValue: clip.kind) else {
            throw ImportError.unknownKind(clip.kind)
        }
        let richTextData = try payload(clip.richTextBase64)
        let imageData = try payload(clip.imageBase64)
        return ClipItem(
            kind: kind,
            text: clip.text,
            richTextData: richTextData,
            htmlData: try payload(clip.htmlBase64),
            imageData: imageData,
            fileURLStrings: clip.fileURLs,
            colorHex: clip.colorHex,
            contentHash: contentHash(
                for: clip, kind: kind, richTextData: richTextData, imageData: imageData
            ),
            sourceBundleID: clip.sourceAppBundleID,
            sourceAppName: clip.sourceAppName,
            createdAt: clip.createdAt,
            lastUsedAt: clip.lastUsedAt,
            isPinned: clip.isPinned,
            isScreenshot: clip.isScreenshot,
            originalText: clip.originalText,
            screenshotSignature: clip.screenshotSignature
        )
    }

    /// Rebuild a whole history, preserving order.
    @MainActor
    static func items(from clips: [ClipExport]) throws -> [ClipItem] {
        try clips.map(item(from:))
    }

    /// Bytes for a Base64 field, treating absent and empty alike as no payload
    /// — the same equivalence `base64(_:)` writes them out under.
    private static func payload(_ base64: String?) throws -> Data? {
        guard let base64, !base64.isEmpty else { return nil }
        guard let data = Data(base64Encoded: base64) else { throw ImportError.malformedPayload }
        return data
    }

    /// The identity an imported clip is deduplicated on.
    ///
    /// One branch per branch of `ContentParser.parse`, and it has to stay that
    /// way: the prefixes ("text:", "link:", …) are inside the hash, so a clip
    /// hashed here under a rule other than the one it was captured with lands
    /// in the history as a second copy of itself.
    @MainActor
    static func contentHash(
        for clip: ClipExport,
        kind: ClipKind,
        richTextData: Data?,
        imageData: Data?
    ) -> String {
        switch kind {
        case .file:
            return ContentParser.hashText("file:" + clip.fileURLs.joined(separator: "\n"))
        case .color:
            return ContentParser.hashText("color:" + (clip.colorHex ?? clip.text ?? ""))
        case .link:
            return ContentParser.hashText("link:" + (clip.text ?? ""))
        case .text:
            return ContentParser.hashText("text:" + (clip.text ?? ""))
        case .richText:
            guard let richTextData else { return recordHash(clip) }
            return ContentParser.hashData(richTextData)
        case .image:
            guard let imageData else { return recordHash(clip) }
            return ContentParser.hashData(imageData)
        }
    }

    /// The identity for a clip whose payload the file did not carry: an image
    /// or rich-text record with its Base64 stripped out.
    ///
    /// There are no bytes to match a capture against, so it hashes the fields
    /// the record does hold. That is enough for the property that matters —
    /// importing the same file twice adds it once.
    @MainActor
    private static func recordHash(_ clip: ClipExport) -> String {
        ContentParser.hashText([
            clip.kind,
            clip.text ?? "",
            clip.colorHex ?? "",
            clip.fileURLs.joined(separator: "\n"),
            ISO8601DateFormatter().string(from: clip.createdAt),
        ].joined(separator: "\u{1F}"))
    }

    // MARK: CSV

    /// RFC-4180-ish CSV: header row, records separated by `\n`, fields
    /// containing comma/quote/newline wrapped in double quotes with internal
    /// quotes doubled. Columns match `csvHeader`; binary payloads are omitted.
    /// `nil` optional fields become empty columns; full text is emitted
    /// (never truncated).
    static func csv(from clips: [ClipExport]) -> String {
        // The CSV branch of `Stream.chunk` cannot throw (only the JSON
        // encoder can), so this stays non-throwing.
        (try? document(from: clips, format: .csv)) ?? csvHeader
    }

    /// Leading characters that make Excel / Numbers / LibreOffice treat a
    /// cell as a formula rather than text.
    static let formulaTriggers: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]

    /// Neutralise CSV formula injection: a clip such as `=HYPERLINK("http://evil")`
    /// would otherwise execute when the export is opened in a spreadsheet.
    /// Prefixing with an apostrophe forces the cell to be read as text.
    /// (Side effect: a field like `-5` exports as `'-5`.)
    static func csvDefused(_ field: String) -> String {
        guard let first = field.first, formulaTriggers.contains(first) else { return field }
        return "'" + field
    }

    /// Quote a CSV field when it contains a comma, double quote, CR or LF;
    /// double any embedded quotes per RFC 4180.
    static func csvEscaped(_ field: String) -> String {
        let needsQuoting = field.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard needsQuoting else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
