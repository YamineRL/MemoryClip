import AppKit
import XCTest

@testable import MemoryClip

final class QRLinkTests: XCTestCase {
    private func url(_ payload: String, canOpen: Bool = true) -> String? {
        QRLink.url(from: payload, canOpen: { _ in canOpen })?.absoluteString
    }

    func testWebLinkIsAccepted() {
        XCTAssertEqual(url("https://home-ground-arena.pages.dev"), "https://home-ground-arena.pages.dev")
        XCTAssertEqual(url("  http://example.com/a?b=1 \n"), "http://example.com/a?b=1")
    }

    func testBareDomainIsReadAsWebLink() throws {
        let link = try XCTUnwrap(url("example.com/page"))
        XCTAssertTrue(link.hasPrefix("http"), link)
        XCTAssertTrue(link.hasSuffix("example.com/page"), link)
    }

    func testOtherSchemesNeedAHandler() {
        XCTAssertEqual(url("mailto:someone@example.com"), "mailto:someone@example.com")
        XCTAssertNil(url("mailto:someone@example.com", canOpen: false))
    }

    func testFileURLsAreNeverOpened() {
        XCTAssertNil(url("file:///Applications/Calculator.app"))
    }

    func testDataPayloadsAreNotLinks() {
        XCTAssertNil(url("WIFI:S:Home;T:WPA;P:secret;;", canOpen: false))
        XCTAssertNil(url("BEGIN:VCARD\nVERSION:3.0\nFN:Someone\nEND:VCARD"))
        XCTAssertNil(url("just some words"))
        XCTAssertNil(url(""))
        XCTAssertNil(url("https://"))
    }

    func testDisplayTextShowsHostAndPath() throws {
        func display(_ string: String) throws -> String {
            QRLink.displayText(for: try XCTUnwrap(URL(string: string)))
        }
        XCTAssertEqual(try display("https://home-ground-arena.pages.dev"), "home-ground-arena.pages.dev")
        XCTAssertEqual(try display("https://www.example.com/"), "example.com")
        XCTAssertEqual(try display("https://example.com/play/now?x=1"), "example.com/play/now")
        XCTAssertEqual(try display("mailto:someone@example.com"), "mailto:someone@example.com")
    }
}

final class QRScannerTests: XCTestCase {
    /// A PNG of `string` as a QR code, drawn inside a white margin the way
    /// one sits in a screenshot.
    private func qrPNG(_ string: String) throws -> Data {
        let code = try XCTUnwrap(QRService.image(for: string, size: 240))
        let canvas = NSSize(width: 480, height: 320)
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(canvas.width),
                pixelsHigh: Int(canvas.height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: canvas).fill()
        code.draw(in: NSRect(x: 40, y: 40, width: 240, height: 240))
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testReadsTheLinkInAQRCode() async throws {
        let data = try qrPNG("https://home-ground-arena.pages.dev")
        let payloads = await QRScanner.payloads(in: .data(data))
        XCTAssertEqual(payloads, ["https://home-ground-arena.pages.dev"])
        let link = await QRScanner.link(in: .data(data))
        XCTAssertEqual(link?.absoluteString, "https://home-ground-arena.pages.dev")
    }

    func testImageWithoutACodeHasNoLink() async throws {
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0
            )
        )
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let link = await QRScanner.link(in: .data(data))
        XCTAssertNil(link)
    }

    func testUndecodableBytesHaveNoLink() async {
        let payloads = await QRScanner.payloads(in: .data(Data("not an image".utf8)))
        XCTAssertEqual(payloads, [])
    }
}

@MainActor
final class ClipStoreQRTests: XCTestCase {
    private func makeStore() throws -> ClipStore {
        UserDefaults.standard.set(1000, forKey: SettingsKeys.historyCap)
        UserDefaults.standard.set(0, forKey: SettingsKeys.retentionDays)
        return try ClipStore(inMemory: true)
    }

    private func imageClip(_ marker: String) -> CapturedClip {
        CapturedClip(
            kind: .image,
            text: nil,
            richTextData: nil,
            imageData: Data(marker.utf8),
            fileURLStrings: [],
            colorHex: nil,
            hash: ContentParser.hashText("image:\(marker)")
        )
    }

    private func textClip(_ text: String) -> CapturedClip {
        CapturedClip(
            kind: .text,
            text: text,
            richTextData: nil,
            imageData: nil,
            fileURLStrings: [],
            colorHex: nil,
            hash: ContentParser.hashText("text:\(text)")
        )
    }

    func testPendingQRScanReturnsOnlyUnscannedImages() throws {
        let store = try makeStore()
        store.insert(imageClip("a"), sourceBundleID: nil, sourceAppName: nil)
        store.insert(textClip("not an image"), sourceBundleID: nil, sourceAppName: nil)
        XCTAssertEqual(store.pendingQRScan().map(\.kind), [.image])
    }

    func testApplyQRScanStoresLinkAndStopsRequeueing() throws {
        let store = try makeStore()
        store.insert(imageClip("a"), sourceBundleID: nil, sourceAppName: nil)
        let uuid = try XCTUnwrap(store.pendingQRScan().first?.uuid)

        store.applyQRScan(URL(string: "https://example.com"), toClipWith: uuid, revision: 0)

        XCTAssertTrue(store.pendingQRScan().isEmpty)
        let item = try XCTUnwrap(store.item(withUUID: uuid))
        XCTAssertEqual(item.qrLink, "https://example.com")
        XCTAssertTrue(item.qrScanned)
    }

    func testApplyQRScanWithNoLinkStillMarksScanned() throws {
        let store = try makeStore()
        store.insert(imageClip("a"), sourceBundleID: nil, sourceAppName: nil)
        let uuid = try XCTUnwrap(store.pendingQRScan().first?.uuid)

        store.applyQRScan(nil, toClipWith: uuid, revision: 0)

        XCTAssertTrue(store.pendingQRScan().isEmpty)
        XCTAssertNil(store.item(withUUID: uuid)?.qrLink)
    }

    func testStaleRevisionIsDropped() throws {
        let store = try makeStore()
        store.insert(imageClip("a"), sourceBundleID: nil, sourceAppName: nil)
        let item = try XCTUnwrap(store.pendingQRScan().first)
        item.contentRevision = 1

        store.applyQRScan(URL(string: "https://example.com"), toClipWith: item.uuid, revision: 0)

        XCTAssertNil(item.qrLink)
        XCTAssertFalse(item.qrScanned)
    }

    func testSecretRowAcceptsNoLink() throws {
        let store = try makeStore()
        store.insert(imageClip("a"), sourceBundleID: nil, sourceAppName: nil)
        let item = try XCTUnwrap(store.pendingQRScan().first)
        item.isSecret = true

        store.applyQRScan(URL(string: "https://example.com"), toClipWith: item.uuid, revision: 0)

        XCTAssertNil(item.qrLink)
    }

    func testCoordinatorScansTheBacklog() async throws {
        let store = try makeStore()
        store.insert(imageClip("not a picture"), sourceBundleID: nil, sourceAppName: nil)
        let coordinator = QRScanCoordinator(store: store)

        coordinator.processPending()
        for _ in 0..<200 where !store.pendingQRScan().isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertTrue(store.pendingQRScan().isEmpty)
    }
}
