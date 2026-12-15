import AppKit
import Foundation
import Vision

/// Finds QR codes in image clips and reads the link they carry.
///
/// Runs on-device through Vision's barcode detector, off the main actor; the
/// caller writes the result back on @MainActor, as with `OCRService`.
enum QRScanner {
    /// The payload of every QR code Vision finds in the image, in its order.
    /// Empty when there is none, or when the image cannot be read.
    static func payloads(in payload: ImagePayload) async -> [String] {
        var request = DetectBarcodesRequest()
        request.symbologies = [.qr, .microQR]
        do {
            let observations: [BarcodeObservation]
            switch payload {
            case .data(let data):
                guard !data.isEmpty else { return [] }
                observations = try await request.perform(on: data)
            case .fileURL(let url):
                observations = try await request.perform(on: url)
            }
            return observations.compactMap(\.payloadString)
        } catch {
            log.error("QR scan failed: \(error.localizedDescription)")
            return []
        }
    }

    /// The first openable link among the image's QR codes, or nil.
    static func link(in payload: ImagePayload) async -> URL? {
        let found = await payloads(in: payload)
        return await MainActor.run {
            found.lazy.compactMap { QRLink.url(from: $0) }.first
        }
    }
}

/// What counts as a link worth a button, and how the card names it.
enum QRLink {
    /// Schemes never opened from a scanned code, whatever handles them: a
    /// `file:` URL in a picture could launch something on this Mac.
    static let blockedSchemes: Set<String> = ["file"]

    /// The URL a QR payload opens, or nil when it is not a link.
    ///
    /// Any scheme an installed app handles qualifies (https, mailto, tel,
    /// app deep links). A bare "example.com" is read as a web link. Payloads
    /// that are data rather than links (Wi-Fi joins, contact cards, plain
    /// text) either fail to parse or have no app to open them, and are
    /// dropped by `canOpen`.
    static func url(
        from payload: String,
        canOpen: (URL) -> Bool = { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil }
    ) -> URL? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else { return nil }

        let candidate: URL
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           trimmed.lowercased().hasPrefix(scheme + ":") {
            if ["http", "https"].contains(scheme), (url.host() ?? "").isEmpty { return nil }
            candidate = url
        } else if let url = bareWebLink(trimmed) {
            candidate = url
        } else {
            return nil
        }

        guard let scheme = candidate.scheme?.lowercased(), !blockedSchemes.contains(scheme) else {
            return nil
        }
        return canOpen(candidate) ? candidate : nil
    }

    /// What the card shows so the destination is known before the click:
    /// host and path for a web link, the whole string for anything else.
    static func displayText(for url: URL) -> String {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              var host = url.host(), !host.isEmpty
        else { return url.absoluteString }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path(percentEncoded: false)
        if path == "/" { path = "" }
        return host + path
    }

    /// "example.com/page" read as https, when the whole string is one link.
    private static func bareWebLink(_ string: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let range = NSRange(string.startIndex..., in: string)
        guard let match = detector.firstMatch(in: string, range: range),
              match.range == range,
              let url = match.url,
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme)
        else { return nil }
        return url
    }
}
