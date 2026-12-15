import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

/// The kind of payload a clip carries.
enum ClipKind: String, Codable, CaseIterable, Sendable {
    case text
    case richText
    case image
    case file
    case link
    case color
}

/// One captured clipboard entry.
///
/// Note: do not add a property named `id` — `PersistentModel` already
/// satisfies `Identifiable` via `PersistentIdentifier`.
@Model
final class ClipItem {
    var uuid: UUID
    var kindRaw: String
    var text: String?
    var richTextData: Data?
    /// The `public.html` flavour copied beside the text, when the source
    /// offered one. Read only when a note is written, where it becomes the
    /// Markdown body, so it is held outside the row like `imageData`.
    ///
    /// Optional, so an existing store migrates in place.
    @Attribute(.externalStorage) var htmlData: Data?
    /// The full image payload, held OUTSIDE the row.
    ///
    /// Inline, SwiftData materialized every blob during a fetch — measured
    /// 527 MB resident (and 1281 ms) for a fetch of 500 retina screenshots,
    /// with touching the blobs afterwards costing 0 MB, i.e. no faulting to
    /// rely on. With external storage the same fetch is 18.7 MB / 29 ms and
    /// the bytes are read only when something actually asks for them.
    ///
    /// `.externalStorage` is a storage-strategy change, not a schema change:
    /// the attribute keeps its name, type and optionality, so the column and
    /// its version hash are unchanged and existing rows keep their inline
    /// bytes (verified by opening a copy of the real store). New writes go to
    /// the store's external-record directory, and the backfill rewrites old
    /// rows as it passes over them.
    @Attribute(.externalStorage) var imageData: Data?
    /// A tiny (row-sized) rendering of `imageData`, kept so the clip list can
    /// draw image rows without materializing the full blob.
    ///
    /// SwiftData materializes `Data` attributes eagerly during a fetch — a
    /// measured 1391 MB resident for 500 retina screenshots — so a list that
    /// reads `imageData` pays for every megabyte of every visible AND
    /// invisible row. A thumbnail is ~600x smaller.
    ///
    /// Optional, so an existing store migrates in place: SwiftData's
    /// lightweight migration can add a nullable column to rows that predate
    /// it, which a mandatory attribute without a default cannot.
    var thumbnailData: Data?
    var fileURLStrings: [String]
    var colorHex: String?
    var contentHash: String
    var sourceBundleID: String?
    var sourceAppName: String?
    var createdAt: Date
    var lastUsedAt: Date?
    var isPinned: Bool
    /// Text extracted from an image clip by OCRService (Phase 3). nil until
    /// recognition has run; empty when recognition found nothing legible.
    var ocrText: String?
    /// True once OCR has been attempted for this clip, successful or not —
    /// keeps the extractor from retrying the same image forever.
    ///
    /// The default value is what lets an existing (pre-Phase-3) store
    /// migrate in place: without it SwiftData rejects the new mandatory
    /// attribute on rows that predate it.
    var ocrAttempted: Bool = false
    /// True once a thumbnail has been generated for this clip, successful or
    /// not — keeps the backfill from re-decoding an undecodable blob forever.
    /// Defaults to false so pre-existing rows migrate in place and are then
    /// picked up by the lazy backfill.
    var thumbnailAttempted: Bool = false
    /// True when this clip is a screenshot MemoryClip picked up from the
    /// screenshot folder rather than from the pasteboard.
    ///
    /// Such a clip is a `.file` clip holding a REFERENCE: `fileURLStrings`
    /// points at the image on disk and `imageData` is deliberately empty, so
    /// a day of screenshots costs a few thumbnails rather than a few hundred
    /// megabytes. The flag is what lets the OCR and thumbnail backlogs treat
    /// it as an image even though its kind is `.file`, and what keeps
    /// ordinary file clips (a copied PDF, a folder) out of those backlogs.
    ///
    /// Defaulted, so a pre-existing store migrates in place.
    var isScreenshot: Bool = false
    /// A short title for the clip, produced by the local model.
    var refinedTitle: String?
    /// One or two sentences summarising the clip, from the local model.
    var refinedSummary: String?
    /// The cleaned-up version of `ocrText`: OCR slips corrected, wrapped
    /// lines rejoined, interface chrome dropped.
    ///
    /// Never replaces `ocrText`. The raw recognition stays the record of what
    /// was actually on screen, and every note carries it too — a 3B model is
    /// a convenience layer over the text, not a more authoritative copy of it.
    var refinedText: String?
    /// Topic tags suggested by the local model, used in note front matter.
    var refinedTags: [String] = []
    /// True once refinement has been attempted, successful or not — the same
    /// "never retry forever" contract as `ocrAttempted`.
    var refineAttempted: Bool = false
    /// The language `ocrText` was recognised in, as a BCP-47 identifier
    /// ("ar", "zh-Hans"), when it is not English and confident enough to act
    /// on. nil means English, undetectable, or too short to tell — see
    /// `LanguageDetector`.
    ///
    /// Optional, so an existing store migrates in place.
    var sourceLanguage: String?
    /// `ocrText` rendered into English by the on-device translator.
    ///
    /// Never replaces `ocrText`, exactly as `refinedText` never does: the
    /// text that was actually on screen is the record, and the translation is
    /// a second reading of it that the note carries underneath.
    var translatedText: String?
    /// The clip's own text rendered into the language the user picked for the
    /// preview pane, kept so re-opening a preview does not translate it again.
    ///
    /// Separate from `translatedText`, which is the note pipeline's English
    /// rendering of `ocrText` and belongs to a different feature with a
    /// different target — see `ClipTranslation`.
    ///
    /// All three of these are optional, so an existing store migrates in
    /// place: SwiftData's lightweight migration adds a nullable column to
    /// rows that predate it, which a mandatory attribute cannot.
    var clipTranslationText: String?
    /// What `clipTranslationText` was translated from, as a BCP-47
    /// identifier, for the "French → German" label over it.
    var clipTranslationSource: String?
    /// What it was translated INTO. Stored beside the text because the target
    /// is a setting the user can change, and a translation into the language
    /// they no longer read is stale rather than merely old.
    var clipTranslationTarget: String?
    /// Filesystem path (or, for non-file destinations, a human-readable
    /// locator) of the note written for this clip. Non-nil means "a note
    /// exists", which is what makes a second export update rather than
    /// duplicate.
    var notePath: String?
    /// When the note was last written.
    var noteExportedAt: Date?
    /// EventKit's identifier for the calendar event created from this clip.
    /// Non-nil means "an event exists", which is what stops the panel offering
    /// to create a second one for the same appointment.
    ///
    /// Recorded but never resolved: MemoryClip holds write-only calendar
    /// access, so nothing can look the event up again — see `EventKitSink`.
    ///
    /// Optional, so an existing store migrates in place: SwiftData's
    /// lightweight migration adds a nullable column to rows that predate it,
    /// which a mandatory attribute without a default cannot.
    var calendarEventID: String?
    /// The pinboard this clip is filed in (PRD 06), or nil. nil is what the
    /// panel's "Pinned" chip shows: `isPinned` and no board.
    ///
    /// Optional and nullable, so an existing store migrates in place:
    /// SwiftData's lightweight migration adds the nullable relationship
    /// column without rewriting pinned rows.
    var pinboard: Pinboard?
    /// Position inside the pinboard's manual order, maintained by
    /// `PinboardOrder`. nil means unordered: a clip that was never filed.
    /// Optional, so an existing store migrates in place.
    var pinboardOrder: Double? = nil

    /// `ClipDisplayable`'s view of `pinboard`: the board's identifier,
    /// comparable without touching the relationship.
    var pinboardUUID: UUID? { pinboard?.uuid }

    /// The URL as it was copied, when `text` holds a cleaned version of it.
    /// nil on every clip that was not cleaned, which is what the badge and
    /// the preview's restore row read.
    ///
    /// Optional, so an existing store migrates in place: SwiftData's
    /// lightweight migration adds a nullable column to rows that predate it,
    /// which a mandatory attribute without a default cannot.
    var originalText: String?

    /// True when the row holds a sealed secret rather than a payload:
    /// `text`, `richTextData`, `htmlData`, `ocrText` and every field derived from them
    /// stay nil and `secretCipher` carries the only copy of the value.
    ///
    /// All five secret attributes are optional or defaulted, so a
    /// pre-existing store migrates in place exactly like the ones above.
    var isSecret: Bool = false
    /// `SecureEnclaveSealer`'s sealed payload: ephemeral public key ||
    /// nonce || ciphertext || tag. Never contains plaintext.
    var secretCipher: Data?
    /// The fixed English kind name ("AWS access key") — stored so a secret
    /// is identifiable and searchable without touching its ciphertext. A
    /// catalogue string, not user data, which is what makes storing it safe.
    var secretLabel: String?
    /// `SecretMask`'s rendering ("AKIA••••••••••••7Q2X") — the only
    /// plaintext-derived characters the row keeps.
    var secretMasked: String?
    /// When a one-time code is deleted; nil for every clip that does not
    /// expire, including a code the user pinned (pinning clears it).
    var expiresAt: Date?

    /// Version of the clip's payload and everything derived from it.
    ///
    /// Bumped whenever the row's content changes in a way that invalidates
    /// work captured earlier — an edit, a secret conversion either way, an
    /// edit undo. A background job (OCR, refinement, thumbnailing, note
    /// export) snapshots the revision it was launched against; the
    /// write-back commits only when the row still carries that revision,
    /// which is what keeps a result computed from the OLD text from being
    /// stamped onto the new.
    ///
    /// Defaulted to 0, so a pre-existing store migrates in place like every
    /// field above.
    var contentRevision: Int = 0

    /// Signature of the screenshot file at capture time (size + modification
    /// date), used to notice the file at `fileURLStrings` having been
    /// overwritten in place: a screenshot rewritten on disk must have its
    /// OCR text and thumbnail rebuilt rather than served stale.
    /// nil for rows captured before this field existed and for non-screenshot
    /// clips — both are simply re-signed the next time the file is seen.
    ///
    /// Optional, so a pre-existing store migrates in place.
    var screenshotSignature: String?

    /// The openable link a QR code in the image encodes, as `QRLink` accepts
    /// it. nil when the image holds no QR code or none that opens anywhere.
    ///
    /// Optional, so a pre-existing store migrates in place.
    var qrLink: String?
    /// True once the image has been scanned for a QR code, found or not:
    /// the same "never retry forever" contract as `ocrAttempted`.
    ///
    /// Defaulted, so a pre-existing store migrates in place and its images
    /// are picked up by the scan backlog.
    var qrScanned: Bool = false

    var kind: ClipKind {
        get { ClipKind(rawValue: kindRaw) ?? .text }
        set { kindRaw = newValue.rawValue }
    }

    /// True while OCR has yet to attempt this clip; matches `ClipStore.pendingOCR`.
    var isAwaitingOCR: Bool {
        (isScreenshot || kind == .image) && !ocrAttempted
    }

    init(
        uuid: UUID = UUID(),
        kind: ClipKind,
        text: String? = nil,
        richTextData: Data? = nil,
        htmlData: Data? = nil,
        imageData: Data? = nil,
        thumbnailData: Data? = nil,
        fileURLStrings: [String] = [],
        colorHex: String? = nil,
        contentHash: String,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        createdAt: Date = .now,
        lastUsedAt: Date? = nil,
        isPinned: Bool = false,
        ocrText: String? = nil,
        ocrAttempted: Bool = false,
        thumbnailAttempted: Bool = false,
        isScreenshot: Bool = false,
        refinedTitle: String? = nil,
        refinedSummary: String? = nil,
        refinedText: String? = nil,
        refinedTags: [String] = [],
        refineAttempted: Bool = false,
        sourceLanguage: String? = nil,
        translatedText: String? = nil,
        clipTranslationText: String? = nil,
        clipTranslationSource: String? = nil,
        clipTranslationTarget: String? = nil,
        notePath: String? = nil,
        noteExportedAt: Date? = nil,
        calendarEventID: String? = nil,
        originalText: String? = nil,
        isSecret: Bool = false,
        secretCipher: Data? = nil,
        secretLabel: String? = nil,
        secretMasked: String? = nil,
        expiresAt: Date? = nil,
        contentRevision: Int = 0,
        screenshotSignature: String? = nil
    ) {
        self.uuid = uuid
        self.kindRaw = kind.rawValue
        self.text = text
        self.richTextData = richTextData
        self.htmlData = htmlData
        self.imageData = imageData
        self.thumbnailData = thumbnailData
        self.fileURLStrings = fileURLStrings
        self.colorHex = colorHex
        self.contentHash = contentHash
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.isPinned = isPinned
        self.ocrText = ocrText
        self.ocrAttempted = ocrAttempted
        self.thumbnailAttempted = thumbnailAttempted
        self.isScreenshot = isScreenshot
        self.refinedTitle = refinedTitle
        self.refinedSummary = refinedSummary
        self.refinedText = refinedText
        self.refinedTags = refinedTags
        self.refineAttempted = refineAttempted
        self.sourceLanguage = sourceLanguage
        self.translatedText = translatedText
        self.clipTranslationText = clipTranslationText
        self.clipTranslationSource = clipTranslationSource
        self.clipTranslationTarget = clipTranslationTarget
        self.notePath = notePath
        self.noteExportedAt = noteExportedAt
        self.calendarEventID = calendarEventID
        self.originalText = originalText
        self.isSecret = isSecret
        self.secretCipher = secretCipher
        self.secretLabel = secretLabel
        self.secretMasked = secretMasked
        self.expiresAt = expiresAt
        self.contentRevision = contentRevision
        self.screenshotSignature = screenshotSignature
    }

    /// Pin or unpin the clip. Pinning a secret that expires clears its
    /// expiry: "pinned" and "scheduled to die" cannot both be true, and the
    /// pin is the thing the user did last.
    func togglePinned() {
        isPinned.toggle()
        if isPinned { expiresAt = nil }
    }

    // MARK: - Image payloads

    /// The screenshot this clip references, when it is one.
    ///
    /// `fileURLStrings` holds `URL.absoluteString`, so this round-trips
    /// through `URL(string:)` rather than treating the entry as a path.
    var screenshotURL: URL? {
        guard isScreenshot else { return nil }
        return fileURLStrings.first.flatMap(URL.init(string:))
    }

    /// Where the pixels for this clip live, if it has any.
    ///
    /// Unifies the two shapes an image clip now comes in — pasteboard bytes
    /// in the row, or a screenshot referenced on disk — so thumbnailing and
    /// OCR have one thing to consume instead of branching on `isScreenshot`
    /// at every call site.
    ///
    /// Note the `isEmpty` check: rows written before `imageData` gained
    /// `.externalStorage` read back as empty `Data` rather than nil.
    var imagePayload: ImagePayload? {
        if let data = imageData, !data.isEmpty { return .data(data) }
        if let url = screenshotURL { return .fileURL(url) }
        return nil
    }

    /// Indexes, all measured:
    /// - `contentHash` — the dedup lookup on every capture (6.6x at 10k rows,
    ///   31x at 50k against the same query without it).
    /// - `createdAt` — every list fetch sorts on it, and the cap trim now
    ///   fetches only the oldest `overflow` rows in that order.
    /// - `uuid` — `items(withUUIDs:)` resolves queue ids one indexed row at
    ///   a time (a `Set.contains` inside a `#Predicate` is NOT translated to
    ///   SQL and scanned the whole table: 15.1 ms at 50k).
    /// - `kindRaw` + the two attempted flags — the OCR and thumbnail backlogs
    ///   (`pendingOCR` scanned 25.8 ms at 50k).
    #Index<ClipItem>(
        [\.contentHash],
        [\.createdAt],
        [\.uuid],
        [\.kindRaw, \.ocrAttempted],
        [\.kindRaw, \.thumbnailAttempted],
        [\.isScreenshot, \.ocrAttempted],
        [\.isScreenshot, \.thumbnailAttempted],
        [\.refineAttempted]
    )
}

/// Image bytes, either held inline or referenced on disk.
///
/// `Sendable` on purpose: it crosses to a background task for thumbnailing
/// and recognition, both of which happen off the main actor.
enum ImagePayload: Sendable {
    case data(Data)
    case fileURL(URL)
}

/// Row-sized renderings of image clips.
///
/// Deliberately nonisolated and free of SwiftData/AppKit view types: the
/// backfill runs it off the main actor over `Data`, which is Sendable.
enum ClipThumbnail {
    /// Longest edge in pixels. The row draws at 34pt, the preview uses the
    /// thumbnail only as a placeholder, so 128px covers both at 2x.
    static let maxPixelSize = 128

    /// A small PNG rendering of whatever the clip's pixels are, inline or
    /// on disk.
    static func make(from payload: ImagePayload, maxPixelSize: Int = maxPixelSize) -> Data? {
        switch payload {
        case .data(let data): return make(from: data, maxPixelSize: maxPixelSize)
        case .fileURL(let url): return make(fromFileAt: url, maxPixelSize: maxPixelSize)
        }
    }

    /// A small PNG rendering of `data`, or nil when it does not decode as an
    /// image. ImageIO's thumbnail path decodes at the target size rather than
    /// decompressing the full bitmap first.
    static func make(from data: Data, maxPixelSize: Int = maxPixelSize) -> Data? {
        guard !data.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { return nil }

        return encodedThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    /// A small PNG rendering of an image file, or nil when it is missing or
    /// undecodable.
    ///
    /// `CGImageSourceCreateWithURL` reads only the bytes it needs, so a 12 MB
    /// retina screenshot becomes a 10 KB thumbnail without the full bitmap
    /// ever being resident — which is the whole reason screenshot clips hold
    /// a path instead of a blob.
    static func make(fromFileAt url: URL, maxPixelSize: Int = maxPixelSize) -> Data? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { return nil }

        return encodedThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    /// Shared tail of both entry points: ask ImageIO for a thumbnail and
    /// encode it as PNG.
    private static func encodedThumbnail(from source: CGImageSource, maxPixelSize: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
