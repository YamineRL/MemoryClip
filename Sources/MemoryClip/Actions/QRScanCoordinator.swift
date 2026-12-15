import Foundation

/// Scans image clips for QR codes in the background, so a card can offer the
/// link a code carries.
///
/// Separate from `OCRCoordinator` on purpose: text extraction is a setting
/// the user can switch off, and a QR scan is a few milliseconds of barcode
/// detection rather than seconds of recognition, so it needs neither the
/// setting nor the OCR drain's concurrency and pacing. Clips cross the actor
/// boundary as (uuid, revision, payload) for the same reason as there.
@MainActor
final class QRScanCoordinator {
    /// Clips fetched per batch, bounding how much image data is resident.
    static let batchSize = 8

    private let store: ClipStore
    private var task: Task<Void, Never>?

    init(store: ClipStore) {
        self.store = store
    }

    /// Scan every image clip not scanned yet. Ignored while a run is in
    /// flight: that run re-fetches as it loops and picks up new captures.
    func processPending() {
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            await self?.drain()
            self?.task = nil
        }
    }

    /// Cancel any in-flight scan (app teardown).
    func stop() {
        task?.cancel()
        task = nil
    }

    private func drain() async {
        var seen = Set<UUID>()
        while !Task.isCancelled {
            let pending: [(uuid: UUID, revision: Int, payload: ImagePayload)] = store
                .pendingQRScan(limit: Self.batchSize)
                .compactMap { item in
                    guard !seen.contains(item.uuid) else { return nil }
                    seen.insert(item.uuid)
                    guard let payload = item.imagePayload else {
                        item.qrScanned = true
                        return nil
                    }
                    return (item.uuid, item.contentRevision, payload)
                }
            store.save()
            guard !pending.isEmpty else { return }

            for entry in pending {
                guard !Task.isCancelled else { return }
                let link = await QRScanner.link(in: entry.payload)
                store.applyQRScan(link, toClipWith: entry.uuid, revision: entry.revision)
            }
        }
    }
}
