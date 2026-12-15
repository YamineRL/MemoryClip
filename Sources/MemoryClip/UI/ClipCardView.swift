import SwiftUI
import SwiftData
import AppKit

/// Source-app icons, resolved once per bundle identifier.
///
/// `NSWorkspace.icon(forFile:)` hits the filesystem, and the card strip asks
/// for the same handful of apps over and over as it scrolls — so the answer is
/// memoised rather than re-derived per card, per render.
@MainActor
enum AppIconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let cached = icons[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = icon
        return icon
    }
}

/// One clip, drawn as a square card in the panel's horizontal deck.
///
/// The shape is the point: a 200-point square split into a 40-point header
/// band (app icon, app name, relative time, type glyph) over a content well
/// that shows the clip itself and closes with a one-line stat ("66
/// characters"). A row of these reads as a *deck* you scan sideways, which is
/// the whole reason the panel stopped being a vertical list.
struct ClipCardView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorSchemeContrast) private var contrast

    let item: ClipItem
    let index: Int
    let isSelected: Bool
    /// 1-based place in the paste queue, or nil when not queued.
    let queuePosition: Int?
    /// Every pinboard, for the `Pin to ▸` menu (PRD 06).
    let pinboards: [Pinboard]
    /// True while this clip's note is being written.
    let isSavingNote: Bool
    let onPaste: (Bool) -> Void
    let onCopyOnly: () -> Void
    /// Open this clip's text for editing in the preview pane.
    let onEdit: () -> Void
    let onCopyExtractedText: () -> Void
    let onTransform: (Transform) -> Void
    let onShowQR: () -> Void
    let onToggleQueue: () -> Void
    let onSaveNote: () -> Void
    let onAddToCalendar: () -> Void
    let onOpenNote: () -> Void
    let onRevealInFinder: () -> Void
    /// Locked secret: the menu's Show — opens the cipher behind Touch ID.
    let onRevealSecret: () -> Void
    /// Secret row's "Not a Secret" — authenticates, then demotes it.
    let onDemoteSecret: () -> Void
    /// Ordinary text clip's "Mark as Secret".
    let onMarkSecret: () -> Void
    /// File the clip under a pinboard scope (PRD 06).
    let onFile: (PinboardScope) -> Void
    /// Open the board picker for this clip: the menu's `Pinboard…` item,
    /// for when the list of boards is longer than a submenu should carry.
    let onOpenPinboardPicker: () -> Void

    @State private var isHovering = false
    /// Cached instant-calc result. Computed once per content change off the
    /// main actor rather than on every body pass (hover, selection, scroll).
    @State private var calcSuffix: String?
    /// The transforms that do something to this clip, worked out off the
    /// main actor with `calcSuffix` and for the same reason: the menu is
    /// rebuilt on every body pass, and running 26 transforms on hover is
    /// what this cache is for. Empty until the first pass lands.
    @State private var applicableTransforms: Set<Transform> = []

    init(
        item: ClipItem,
        index: Int,
        isSelected: Bool,
        queuePosition: Int? = nil,
        pinboards: [Pinboard] = [],
        isSavingNote: Bool = false,
        onPaste: @escaping (Bool) -> Void,
        onCopyOnly: @escaping () -> Void,
        onEdit: @escaping () -> Void = {},
        onCopyExtractedText: @escaping () -> Void = {},
        onTransform: @escaping (Transform) -> Void,
        onShowQR: @escaping () -> Void,
        onToggleQueue: @escaping () -> Void = {},
        onSaveNote: @escaping () -> Void = {},
        onAddToCalendar: @escaping () -> Void = {},
        onOpenNote: @escaping () -> Void = {},
        onRevealInFinder: @escaping () -> Void = {},
        onRevealSecret: @escaping () -> Void = {},
        onDemoteSecret: @escaping () -> Void = {},
        onMarkSecret: @escaping () -> Void = {},
        onFile: @escaping (PinboardScope) -> Void = { _ in },
        onOpenPinboardPicker: @escaping () -> Void = {}
    ) {
        self.item = item
        self.index = index
        self.isSelected = isSelected
        self.queuePosition = queuePosition
        self.pinboards = pinboards
        self.isSavingNote = isSavingNote
        self.onPaste = onPaste
        self.onCopyOnly = onCopyOnly
        self.onEdit = onEdit
        self.onCopyExtractedText = onCopyExtractedText
        self.onTransform = onTransform
        self.onShowQR = onShowQR
        self.onToggleQueue = onToggleQueue
        self.onSaveNote = onSaveNote
        self.onAddToCalendar = onAddToCalendar
        self.onOpenNote = onOpenNote
        self.onRevealInFinder = onRevealInFinder
        self.onRevealSecret = onRevealSecret
        self.onDemoteSecret = onDemoteSecret
        self.onMarkSecret = onMarkSecret
        self.onFile = onFile
        self.onOpenPinboardPicker = onOpenPinboardPicker
    }

    var body: some View {
        // A secret card never drags out: its only payload is ciphertext, so
        // nothing an item provider could lawfully carry exists — and a
        // masked or empty drag would just paste the wrong thing.
        if item.isSecret {
            card
        } else {
            card.onDrag { ClipDragProvider.itemProvider(for: item) ?? NSItemProvider() }
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            header
            contentWell
        }
        .frame(width: Design.Size.card, height: Design.Size.card)
        .clipShape(RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous))
        // The wash sits *over* the card so it tints header and content well
        // alike; it must never intercept the tap that pastes the clip.
        .overlay {
            RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous)
                .fill(wash)
                .allowsHitTesting(false)
        }
        .overlay { selectionOutline }
        .shadow(color: Design.Palette.cardShadow, radius: 3, x: 0, y: 1)
        .onHover { isHovering = $0 }
        .task(id: contentKey) {
            await refreshCalc()
            await refreshTransforms()
        }
        .contextMenu {
            if item.isSecret {
                // A secret's menu is the four things that can lawfully act
                // on ciphertext plus the two that change what the row is.
                // Transform / Note / Calendar / QR / Copy Extracted Text are
                // all absent: every one of them would run on empty text or
                // demand plaintext the row does not have.
                Button(loc("Show")) { onRevealSecret() }
                Button(loc("Paste")) { onPaste(false) }
                if menuCommands.contains(.copy) {
                    Button(loc("Copy")) { onCopyOnly() }
                }
                Divider()
                if menuCommands.contains(.toggleQueue) {
                    Button(queuePosition == nil ? loc("Add to Queue") : loc("Remove from Queue")) {
                        onToggleQueue()
                    }
                }
                Button(item.isPinned ? loc("Unpin") : loc("Pin")) { togglePinned() }
                Divider()
                Button(loc("Not a Secret")) { onDemoteSecret() }
                Button(loc("Delete"), role: .destructive) { deleteItem() }
            } else {
                // The items `PaletteAction` also lists are gated on its
                // answer, so the menu and ⌘K offer the same set; the rest
                // (Paste, Edit, Delete, Pin…) are the menu's own.
                Button(loc("Paste")) { onPaste(false) }
                if menuCommands.contains(.pastePlain) {
                    Button(loc("Paste as Plain Text")) { onPaste(true) }
                }
                if menuCommands.contains(.copy) {
                    Button(loc("Copy Only")) { onCopyOnly() }
                }
                if canEdit {
                    Button(loc("Edit…")) { onEdit() }
                }
                Divider()
                if menuCommands.contains(.showQR) {
                    Button(loc("Show QR Code")) { onShowQR() }
                }
                if extractedText != nil {
                    Button(loc("Copy Extracted Text")) { onCopyExtractedText() }
                }
                if qrURL != nil {
                    Button(loc("Open QR Link")) { openQRLink() }
                }
                if !menuTransformGroups.isEmpty {
                    Menu(loc("Transform")) {
                        ForEach(menuTransformGroups, id: \.group) { entry in
                            Menu(entry.group.label) {
                                ForEach(entry.transforms) { transform in
                                    Button(transform.label) { onTransform(transform) }
                                }
                            }
                        }
                    }
                }
                if menuCommands.contains(.revealInFinder) {
                    Button(loc("Reveal in Finder")) { onRevealInFinder() }
                }
                if menuCommands.contains(.saveNote) {
                    Button(item.notePath == nil ? loc("Save as Note") : loc("Update Note")) { onSaveNote() }
                }
                if item.notePath != nil {
                    Button(loc("Open Note")) { onOpenNote() }
                }
                if menuCommands.contains(.addToCalendar) {
                    Button(calendarTitle) { onAddToCalendar() }
                }
                if canMarkSecret {
                    Button(loc("Mark as Secret")) { onMarkSecret() }
                }
                Divider()
                if menuCommands.contains(.toggleQueue) {
                    Button(queuePosition == nil ? loc("Add to Queue") : loc("Remove from Queue")) { onToggleQueue() }
                }
                Button(item.isPinned ? loc("Unpin") : loc("Pin")) { togglePinned() }
                // `Pin to ▸` files the clip under a board: the pinned sets are
                // listed flat (Pinned for no board at all, then every board)
                // with the clip's current filing checked. Picked from the clip
                // a selection cannot speak for, this is the one-clip menu.
                if menuCommands.contains(.pinTo) {
                    Menu(loc("Pin to")) {
                        Button {
                            onFile(.pinned)
                        } label: {
                            if item.isPinned, item.pinboard == nil {
                                Label(loc("Pinned"), systemImage: "checkmark")
                            } else {
                                Label(loc("Pinned"), systemImage: "pin")
                            }
                        }
                        ForEach(pinboards, id: \.uuid) { board in
                            Button {
                                onFile(.board(board.uuid))
                            } label: {
                                if item.pinboard?.uuid == board.uuid {
                                    Label(board.name, systemImage: "checkmark")
                                } else {
                                    Label(board.name, systemImage: "pin")
                                }
                            }
                        }
                        Divider()
                        Button(loc("Pinboard…")) { onOpenPinboardPicker() }
                    }
                }
                Button(loc("Delete"), role: .destructive) { deleteItem() }
            }
        }
        // One element per card: the default leaf-by-leaf exposure made a card
        // an unlabelled pile of glyphs.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: item.isPinned ? loc("Unpin") : loc("Pin")) { togglePinned() }
        .accessibilityAction(named: loc("Delete")) { deleteItem() }
        .accessibilityAction(named: queuePosition == nil ? loc("Add to Queue") : loc("Remove from Queue")) {
            onToggleQueue()
        }
        .accessibilityActions {
            if item.isSecret {
                Button(loc("Show")) { onRevealSecret() }
                Button(loc("Not a Secret")) { onDemoteSecret() }
            }
            if canMarkSecret {
                Button(loc("Mark as Secret")) { onMarkSecret() }
            }
            if menuCommands.contains(.saveNote) {
                Button(item.notePath == nil ? loc("Save as Note") : loc("Update Note")) { onSaveNote() }
            }
            if item.notePath != nil {
                Button(loc("Open Note")) { onOpenNote() }
            }
            if menuCommands.contains(.addToCalendar) {
                Button(calendarTitle) { onAddToCalendar() }
            }
        }
        .accessibilityActions {
            ForEach(menuTransformGroups.flatMap(\.transforms)) { transform in
                Button(transform.label) { onTransform(transform) }
            }
            if item.kind == .link {
                Button(loc("Show QR Code")) { onShowQR() }
            }
            if extractedText != nil {
                Button(loc("Copy Extracted Text")) { onCopyExtractedText() }
            }
            if let url = qrURL {
                Button(loc("Open %@", QRLink.displayText(for: url))) { openQRLink() }
            }
            Button(loc("Copy Only")) { onCopyOnly() }
            if canEdit {
                Button(loc("Edit…")) { onEdit() }
            }
        }
    }

    // MARK: Header band

    private var header: some View {
        HStack(spacing: Design.Space.normal) {
            if let icon = AppIconCache.icon(forBundleID: item.sourceBundleID) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: Design.Size.cardAppIcon, height: Design.Size.cardAppIcon)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 14, weight: .regular))
                    .frame(width: Design.Size.cardAppIcon, height: Design.Size.cardAppIcon)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(appName)
                    .font(Design.Typography.cardAppName)
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
                Text(item.createdAt, format: .relative(presentation: .named))
                    .font(Design.Typography.cardTime)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
            }

            Spacer(minLength: Design.Space.tight)

            headerTrailing
        }
        .padding(.horizontal, Design.Space.roomy)
        .padding(.vertical, Design.Space.snug)
        .frame(height: Design.Size.cardHeader)
        .background(Design.Palette.cardHeaderFill)
    }

    /// The header's trailing slot. At rest it carries the queue badge, the pin
    /// and the kind glyph; on hover or selection it becomes the pin/delete
    /// controls instead.
    ///
    /// Swapping in place rather than appearing beside them keeps the card's
    /// geometry fixed, and rendering for *selection* (not hover alone) is what
    /// keeps the controls reachable by keyboard, Full Keyboard Access and
    /// VoiceOver.
    @ViewBuilder
    private var headerTrailing: some View {
        if isHovering || isSelected {
            HStack(spacing: Design.Space.hair) {
                cardActionButton(
                    systemImage: item.isPinned ? "pin.slash" : "pin",
                    label: item.isPinned ? loc("Unpin") : loc("Pin"),
                    action: togglePinned
                )
                cardActionButton(systemImage: "trash", label: loc("Delete"), action: deleteItem)
            }
        } else {
            HStack(spacing: Design.Space.tight) {
                if let queuePosition {
                    Text("\(queuePosition)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        // Semantic pair: legible over every system accent,
                        // unlike a hardcoded white.
                        .foregroundStyle(Design.Palette.onAccent)
                        .frame(width: Design.Size.queueBadge, height: Design.Size.queueBadge)
                        .background(Circle().fill(Design.Palette.accent))
                        .help(loc("Queued at position %d", queuePosition))
                }
                if let board = item.pinboard {
                    // The pin takes the board's colour: at a glance the card
                    // says not just "pinned" but "pinned where". The board's
                    // name is in the card's accessibility label; a colour
                    // alone is not a label.
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(board.color)
                        .accessibilityHidden(true)
                } else if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        // The system orange, which macOS retunes per
                        // appearance — plain `.orange` is the same washed-out
                        // hue on white.
                        .foregroundStyle(Design.Palette.pin)
                        // "pinned" is part of the card label.
                        .accessibilityHidden(true)
                }
                Image(systemName: kindSymbol)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .accessibilityHidden(true)
            }
        }
    }

    private func cardActionButton(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(width: Design.Size.rowActionButton, height: Design.Size.rowActionButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }

    private var appName: String {
        let name = (item.sourceAppName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? loc("Unknown") : name
    }

    private var kindSymbol: String {
        if item.isSecret { return "lock.fill" }
        if item.isScreenshot { return "camera.viewfinder" }
        switch item.kind {
        case .text: return "text.alignleft"
        case .richText: return "textformat"
        case .image: return "photo"
        case .file: return "doc"
        case .link: return "link"
        case .color: return "paintpalette"
        }
    }

    // MARK: Content well

    private var contentWell: some View {
        VStack(alignment: .leading, spacing: Design.Space.snug) {
            kindContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack(spacing: Design.Space.snug) {
                Text(statLine)
                    .font(Design.Typography.cardStat)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
                if let calc = calcSuffix {
                    // Weight and label colour, not the accent: accent text on
                    // this background measures ~3.5:1 and would fail AA here.
                    Text("= \(calc)")
                        .font(Design.Typography.cardStat.weight(.semibold))
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .lineLimit(1)
                }
                if isCleanedLink {
                    Text(loc("Cleaned"))
                        .font(Design.Typography.cardStat)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .padding(.horizontal, Design.Space.tight)
                        .padding(.vertical, 1)
                        .background(Capsule(style: .continuous).fill(Design.Palette.surface))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Design.Palette.hairline, lineWidth: Design.Stroke.hairline)
                        )
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: Design.Space.tight)
                if index < 9 {
                    // A keycap rather than grey text: it reads as a key you
                    // can press.
                    KeyCap(text: "⌘\(index + 1)")
                }
            }
        }
        .padding(Design.Space.roomy)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Design.Palette.cardContentFill)
    }

    @ViewBuilder
    private var kindContent: some View {
        if item.isSecret {
            secretContent
        } else {
            switch item.kind {
            case .image:
                imageContent
                    .overlay(alignment: .bottom) { qrLinkButton }
            case .color:
                colorContent
            case .file:
                // A screenshot is a file clip that draws as its picture: the
                // thumbnail is already there (the backfill treats it as an
                // image), and a row showing only a path would waste it.
                if item.isScreenshot {
                    imageContent
                        .overlay(alignment: .bottom) { qrLinkButton }
                } else {
                    fileContent
                }
            default:
                Text(previewText)
                    .font(.system(size: Design.Typography.cardBodySize))
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(6)
                    .multilineTextAlignment(.leading)
            }
        }
    }

    /// What a secret card shows: the lock glyph, the catalogue label, and
    /// the mask — the only plaintext-derived characters the row keeps.
    /// Nothing else exists to draw: `text`, OCR, notes and translations are
    /// all nil by construction.
    private var secretContent: some View {
        VStack(alignment: .leading, spacing: Design.Space.snug) {
            HStack(spacing: Design.Space.snug) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemGray))
                    .accessibilityHidden(true)
                Text(item.secretLabel.map(loc) ?? loc("Token"))
                    .font(.system(size: Design.Typography.cardBodySize, weight: .medium))
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
            }
            Text(item.secretMasked ?? loc("Secret"))
                .font(.system(size: Design.Typography.cardBodySize, design: .monospaced))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .lineLimit(5)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    private var imageContent: some View {
        // Deliberately the THUMBNAIL, never `imageData`: SwiftData
        // materializes Data attributes on fetch, so reading the full blob
        // here costs the panel ~1.4 GB per 500 screenshots.
        if let data = item.thumbnailData, let nsImage = NSImage(data: data) {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Design.Radius.small, style: .continuous))
                .accessibilityHidden(true)
        } else {
            placeholder("photo")
        }
    }

    /// The link a QR code in the image carries, when the scan found one.
    private var qrURL: URL? {
        guard !item.isSecret, let link = item.qrLink else { return nil }
        return URL(string: link)
    }

    /// Opens the QR code's link. Labelled with where it goes, so the
    /// destination is read before the click rather than after it.
    @ViewBuilder
    private var qrLinkButton: some View {
        if let url = qrURL {
            Button { openQRLink() } label: {
                HStack(spacing: Design.Space.tight) {
                    Text(QRLink.displayText(for: url))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .truncationMode(.middle)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color(nsColor: .labelColor))
                .padding(.horizontal, Design.Space.snug)
                .padding(.vertical, Design.Space.tight)
                .background(.regularMaterial, in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Design.Palette.hairline, lineWidth: Design.Stroke.hairline)
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help(loc("Open %@", url.absoluteString))
            .padding(Design.Space.tight)
        }
    }

    private func openQRLink() {
        guard let url = qrURL else { return }
        NSWorkspace.shared.open(url)
    }

    @ViewBuilder
    private var colorContent: some View {
        RoundedRectangle(cornerRadius: Design.Radius.small, style: .continuous)
            .fill(colorFill)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: Design.Radius.small, style: .continuous)
                    .strokeBorder(Design.Palette.hairline, lineWidth: Design.Stroke.hairline)
            )
            .accessibilityHidden(true)
    }

    private var fileContent: some View {
        VStack(alignment: .leading, spacing: Design.Space.snug) {
            ForEach(item.fileURLStrings.prefix(4), id: \.self) { urlString in
                HStack(spacing: Design.Space.snug) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: ClipDisplay.displayPath(urlString)))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(ClipDisplay.displayName(urlString))
                        .font(.system(size: Design.Typography.cardBodySize))
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private func placeholder(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 24, weight: .light))
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }

    private var colorFill: Color {
        if let hex = item.colorHex, let nsColor = NSColor(hexString: hex) {
            return Color(nsColor: nsColor)
        }
        return .clear
    }

    // MARK: Text derivation

    /// What the card shows in its well. Bounded: a multi-megabyte clip must
    /// never be handed to a `Text` that only has room for six lines.
    private var previewText: String {
        String(summaryText.prefix(Self.previewPrefix))
    }

    private static let previewPrefix = 500

    private var summaryText: String {
        switch item.kind {
        case .file:
            return ClipDisplay.displayNames(item.fileURLStrings)
        case .color:
            return item.colorHex ?? ""
        default:
            return (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The card's closing stat line — Deck's "66 characters".
    ///
    /// "· saving…" and then "· noted" are the confirmation ⌘S gets: the
    /// export runs off the key press so the panel stays live, and only
    /// failure interrupts with an alert. The export can take seconds — a
    /// model pass, then a write — and "saving…" is what says so while it
    /// runs. Both are appended for every kind a note can be made from — not
    /// just screenshots, as it was — because the clip whose note went missing
    /// without a word was the pasted picture and the copied paragraph.
    ///
    /// It replaces "text found" rather than joining it: a clip that has been
    /// noted obviously had text in it, and a three-part stat line is a stat
    /// line that truncates on a narrow panel.
    ///
    /// "· in calendar" is the same confirmation for ⌘E, and it yields to
    /// "noted" for the same reason "noted" replaced "text found": the line has
    /// room for one suffix. A clip that is both keeps the note wording, which
    /// is the older promise and the one the user is more likely to go looking
    /// for on disk.
    ///
    /// "· not translated" ranks under all three of those and over "text
    /// found" — see `untranslated`.
    private var statLine: String {
        // A secret's stat line is the one piece of metadata worth keeping
        // on the row: for a one-time code, how long until it forgets itself.
        if item.isSecret {
            if let expiry = item.expiresAt {
                let minutes = max(1, Int(expiry.timeIntervalSinceNow / 60))
                return loc("Secret · forgets in %d min", minutes)
            }
            return loc("Secret")
        }
        let noted = item.notePath != nil
        let scheduled = item.calendarEventID != nil
        // Checked before the kind switch: a screenshot IS a file clip, and
        // "1 file" is the least informative thing the row could say about it.
        if item.isScreenshot {
            if isSavingNote { return loc("Screenshot · saving…") }
            if noted { return loc("Screenshot · noted") }
            if scheduled { return loc("Screenshot · in calendar") }
            if untranslated { return loc("Screenshot · not translated") }
            if !(item.ocrText ?? "").isEmpty { return loc("Screenshot · text found") }
            return loc("Screenshot")
        }
        switch item.kind {
        case .file:
            let count = item.fileURLStrings.count
            return count == 1 ? loc("1 file") : loc("%d files", count)
        case .color:
            return item.colorHex ?? loc("Color")
        case .image:
            if isSavingNote { return loc("Image · saving…") }
            if noted { return loc("Image · noted") }
            if scheduled { return loc("Image · in calendar") }
            if untranslated { return loc("Image · not translated") }
            if let ocr = item.ocrText, !ocr.isEmpty {
                return loc("Image · text found")
            }
            return loc("Image")
        default:
            let count = summaryText.count
            let characters = count == 1
                ? loc("1 character")
                : loc("%@ characters", count.formatted(.number.grouping(.automatic)))
            if isSavingNote { return loc("%@ · saving…", characters) }
            if noted { return loc("%@ · noted", characters) }
            return scheduled ? loc("%@ · in calendar", characters) : characters
        }
    }

    /// Whether the pipeline read this clip in another language and stored no
    /// translation of it — the assets are not on the Mac, or macOS cannot
    /// translate the pair at all. False while translation is switched off,
    /// where every foreign clip is untranslated by choice.
    ///
    /// Which languages are waiting for a download, and the button that
    /// fetches them, are in Settings → Translation.
    private var untranslated: Bool {
        NoteTranslation.isEnabled && item.sourceLanguage != nil && item.translatedText == nil
    }

    /// The image clip's OCR text, or nil when there is none worth offering.
    /// The shared action list's answer for this clip: what the menu may
    /// offer of the commands the palette also lists.
    private var menuCommands: Set<PaletteAction.Command> {
        Self.menuCommands(for: item, transforms: applicableTransforms)
    }

    /// Static so the palette's test can ask it the same question the menu
    /// does, without a view.
    static func menuCommands(for item: ClipItem, transforms: Set<Transform>) -> Set<PaletteAction.Command> {
        Set(PaletteAction.available(for: item, transforms: transforms).map(\.command))
    }

    /// The Transform submenu, minus the groups with nothing in them for
    /// this clip.
    private var menuTransformGroups: [(group: TransformGroup, transforms: [Transform])] {
        let offered = menuCommands
        return TransformGroup.allCases.compactMap { group in
            let transforms = group.transforms.filter { offered.contains(.transform($0)) }
            return transforms.isEmpty ? nil : (group, transforms)
        }
    }

    private var extractedText: String? {
        ClipDisplay.extractedText(for: item)
    }

    /// Whether this clip may be edited in place.
    ///
    /// Shared with the panel's ⌘I / `e` keys and the preview's Edit button:
    /// the one predicate, so menu, key and button agree about which clips
    /// show the action at all.
    private var canEdit: Bool {
        ClipDisplay.canEdit(item)
    }

    /// Whether "Mark as Secret" applies: any ordinary text clip with
    /// non-empty text. The store re-detects before sealing, so offering it
    /// on non-secret-looking text is safe — the menu is a shortcut for the
    /// judgement the detector would not make on its own.
    private var canMarkSecret: Bool {
        !item.isSecret && ClipDisplay.isTextBearing(item.kind)
            && !(item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The calendar item's title. A clip that already has an event keeps one
    /// menu item that says what a second press would do, the way the note
    /// item becomes "Update Note" rather than growing a neighbour.
    private var calendarTitle: String {
        item.calendarEventID == nil ? loc("Add to Calendar") : loc("Add to Calendar Again")
    }

    /// Whether this clip's URL was stored with its tracking parameters
    /// stripped, which is what the `Cleaned` badge says out loud.
    private var isCleanedLink: Bool {
        item.originalText != nil
    }

    /// Kinds that carry plain text — the only ones offered transforms.
    private var isTextBearing: Bool {
        ClipDisplay.isTextBearing(item.kind)
    }

    /// Identity of the card's *content*: re-running the calc scan when this
    /// changes (rather than every body pass) is the whole point.
    private var contentKey: String {
        "\(item.contentHash)-\(item.text?.count ?? 0)"
    }

    private func refreshTransforms() async {
        let text = item.isSecret || !isTextBearing ? nil : item.text
        let result = await Task.detached(priority: .utility) {
            PaletteAction.applicableTransforms(to: text)
        }.value
        guard !Task.isCancelled else { return }
        applicableTransforms = result
    }

    private func refreshCalc() async {
        let kind = item.kind
        let text = item.text
        let result = await Task.detached(priority: .utility) {
            ClipDisplay.calcResult(kind: kind, text: text)
        }.value
        guard !Task.isCancelled else { return }
        calcSuffix = result
    }

    // MARK: Accessibility

    private var accessibilityLabel: String {
        // A secret's label is spoken from its catalogue label, never its
        // mask — "Secret, AWS access key, from Terminal, 2 minutes ago,
        // locked" rather than a row of bullet characters.
        if item.isSecret {
            return ClipDisplay.secretRowLabel(
                label: item.secretLabel.map { loc($0) },
                appName: item.sourceAppName,
                relativeTime: item.createdAt.formatted(.relative(presentation: .named)),
                expiresAt: item.expiresAt
            )
        }
        return ClipDisplay.rowLabel(
            kind: item.kind,
            summary: summaryText,
            appName: item.sourceAppName,
            relativeTime: item.createdAt.formatted(.relative(presentation: .named)),
            isPinned: item.isPinned,
            queuePosition: queuePosition,
            hasExtractedText: !(item.ocrText ?? "").isEmpty,
            calcResult: calcSuffix,
            isScreenshot: item.isScreenshot,
            hasNote: item.notePath != nil,
            hasCalendarEvent: item.calendarEventID != nil,
            pinboardName: item.pinboard?.name
        )
    }

    // MARK: Selection presentation

    /// Deck draws selection as a neutral outline and nothing else. MemoryClip keeps
    /// the outline — it is the cue that survives greyscale — *and* adds an
    /// accent wash, because outline-only selection sits too close to MemoryClip's
    /// hover treatment to be read at a glance.
    @ViewBuilder
    private var selectionOutline: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: Design.Radius.card, style: .continuous)
                .strokeBorder(
                    Design.Palette.cardSelectedBorder(increasedContrast: contrast == .increased),
                    lineWidth: 2
                )
                .accessibilityHidden(true)
        }
    }

    private var wash: Color {
        let increased = contrast == .increased
        if isSelected {
            return Design.Palette.cardSelectedTint(increasedContrast: increased)
        }
        if isHovering {
            return Design.Palette.cardHover(increasedContrast: increased)
        }
        return .clear
    }

    // MARK: Mutations

    private func togglePinned() {
        // `unpin()` rather than a toggle: a clip that leaves the pinned set
        // also leaves its board: membership needs the pin (PRD 06). Pinning
        // goes through `togglePinned` so an expiring secret drops its timer.
        if item.isPinned {
            item.unpin()
        } else {
            item.togglePinned()
        }
        modelContext.saveLogged()
    }

    private func deleteItem() {
        modelContext.delete(item)
        modelContext.saveLogged()
    }
}
