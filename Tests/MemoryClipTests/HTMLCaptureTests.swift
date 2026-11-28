import AppKit
import XCTest

@testable import MemoryClip

/// The `public.html` flavour of a copy: kept beside text clips, carried
/// through edits and exports, and turned into the note body.
@MainActor
final class HTMLCaptureTests: XCTestCase {
    private static let html = Data("<h2>Steps</h2><p>Run <code>swift build</code></p>".utf8)

    private var savedDestination: Any?

    override func setUp() async throws {
        savedDestination = UserDefaults.standard.object(forKey: NoteSettingsKeys.destination)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(savedDestination, forKey: NoteSettingsKeys.destination)
    }

    private func makePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("memoryclip-tests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    private func textClip(html: Data? = html) -> CapturedClip {
        var clip = try! XCTUnwrap(ContentParser.parseText("Steps\nRun swift build"))
        clip.htmlData = html
        return clip
    }

    // MARK: - Capture

    func testPlainTextKeepsTheHTMLFlavour() {
        let pasteboard = makePasteboard()
        pasteboard.declareTypes([.string, .html], owner: nil)
        pasteboard.setString("Steps\nRun swift build", forType: .string)
        pasteboard.setData(Self.html, forType: .html)

        let clip = ContentParser.parse(pasteboard)

        XCTAssertEqual(clip?.kind, .text)
        XCTAssertEqual(clip?.htmlData, Self.html)
    }

    func testALinkDropsTheHTMLFlavour() {
        let pasteboard = makePasteboard()
        pasteboard.declareTypes([.string, .html], owner: nil)
        pasteboard.setString("https://example.com/page", forType: .string)
        pasteboard.setData(Data("<a href=\"https://example.com/page\">page</a>".utf8), forType: .html)

        let clip = ContentParser.parse(pasteboard)

        XCTAssertEqual(clip?.kind, .link)
        XCTAssertNil(clip?.htmlData)
    }

    func testOversizedHTMLIsNotKept() {
        let pasteboard = makePasteboard()
        pasteboard.declareTypes([.string, .html], owner: nil)
        pasteboard.setString("text", forType: .string)
        pasteboard.setData(Data(count: ContentParser.maxHTMLBytes + 1), forType: .html)

        XCTAssertNil(ContentParser.parse(pasteboard)?.htmlData)
    }

    // MARK: - Store

    func testInsertStoresTheHTML() throws {
        let store = try ClipStore(inMemory: true)
        store.insert(textClip(), sourceBundleID: nil, sourceAppName: nil)

        let item = try XCTUnwrap(store.fetchByHash(textClip().hash).first)
        XCTAssertEqual(item.htmlData, Self.html)
    }

    func testARepeatCopyFillsInMissingHTML() throws {
        let store = try ClipStore(inMemory: true)
        store.insert(textClip(html: nil), sourceBundleID: nil, sourceAppName: nil)
        store.insert(textClip(), sourceBundleID: nil, sourceAppName: nil)

        let items = store.fetchByHash(textClip().hash)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.htmlData, Self.html)
    }

    func testEditClearsTheHTMLAndUndoRestoresIt() throws {
        let store = try ClipStore(inMemory: true)
        store.insert(textClip(), sourceBundleID: nil, sourceAppName: nil)
        let item = try XCTUnwrap(store.fetchByHash(textClip().hash).first)

        let snapshot = try XCTUnwrap(store.applyEdit(item, newText: "something else"))
        XCTAssertNil(item.htmlData)

        store.restoreEdit(snapshot)
        XCTAssertEqual(item.htmlData, Self.html)
    }

    // MARK: - Export

    func testJSONExportRoundTripsTheHTML() throws {
        let item = ClipItem(
            kind: .text, text: "Steps", htmlData: Self.html,
            contentHash: ContentParser.hashText("text:Steps")
        )
        let record = ExportService.export(from: item)
        XCTAssertEqual(record.htmlBase64, Self.html.base64EncodedString())

        let restored = try ExportService.item(from: record)
        XCTAssertEqual(restored.htmlData, Self.html)
    }

    // MARK: - Note body

    func testTheNoteBodyIsMarkdownFromTheHTML() throws {
        UserDefaults.standard.set(NoteDestination.markdownVault.rawValue, forKey: NoteSettingsKeys.destination)
        let store = try ClipStore(inMemory: true)
        store.insert(textClip(), sourceBundleID: nil, sourceAppName: nil)
        let item = try XCTUnwrap(store.fetchByHash(textClip().hash).first)

        let draft = try XCTUnwrap(NoteCoordinator.draft(for: item))

        XCTAssertEqual(draft.body, "## Steps\n\nRun `swift build`")
        XCTAssertFalse(draft.title.contains("#"), draft.title)
    }

    func testAppleNotesKeepsThePlainText() throws {
        UserDefaults.standard.set(NoteDestination.notesApp.rawValue, forKey: NoteSettingsKeys.destination)
        let store = try ClipStore(inMemory: true)
        store.insert(textClip(), sourceBundleID: nil, sourceAppName: nil)
        let item = try XCTUnwrap(store.fetchByHash(textClip().hash).first)

        let draft = try XCTUnwrap(NoteCoordinator.draft(for: item))

        XCTAssertEqual(draft.body, "Steps\nRun swift build")
    }

    func testAClipWithoutHTMLKeepsItsText() throws {
        UserDefaults.standard.set(NoteDestination.markdownVault.rawValue, forKey: NoteSettingsKeys.destination)
        let store = try ClipStore(inMemory: true)
        store.insert(textClip(html: nil), sourceBundleID: nil, sourceAppName: nil)
        let item = try XCTUnwrap(store.fetchByHash(textClip().hash).first)

        let draft = try XCTUnwrap(NoteCoordinator.draft(for: item))

        XCTAssertEqual(draft.body, "Steps\nRun swift build")
    }
}
