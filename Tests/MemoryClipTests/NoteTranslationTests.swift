import AppKit
import XCTest

@testable import MemoryClip

/// A translator with no language assets behind it, so the pipeline can be
/// tested without depending on which pairs happen to be downloaded on the
/// machine running the suite — which varies from Mac to Mac and changes
/// under you when macOS fetches one.
private struct StubTranslator: NoteTranslator {
    /// Applied to the text to stand in for the engine.
    let translate: @Sendable (String) -> String?
    /// What this Mac is pretending to have installed.
    let readiness: TranslationReadiness

    init(
        readiness: TranslationReadiness = .ready,
        translate: @escaping @Sendable (String) -> String? = { "English of: \($0)" }
    ) {
        self.readiness = readiness
        self.translate = translate
    }

    func supportedLanguages() async -> [Locale.Language] { [Locale.Language(identifier: "ar")] }

    func readiness(for language: Locale.Language) async -> TranslationReadiness { readiness }

    func translate(_ text: String, from language: Locale.Language) async -> TranslatedText? {
        guard let translated = translate(text) else { return nil }
        return TranslatedText(text: translated, sourceLanguage: LanguageDetector.identifier(for: language))
    }
}

/// Every target a translator was asked about, in order.
private actor AskedTargets {
    private(set) var codes: [String] = []
    func record(_ code: String) { codes.append(code) }
}

/// A translator that answers per target rather than per source, so the walk
/// from the chosen language down to English can be driven without any assets
/// on the machine running the suite.
private struct TargetAwareTranslator: NoteTranslator {
    /// Target language codes this Mac is pretending to have assets for.
    let installed: Set<String>
    let asked = AskedTargets()

    func supportedLanguages() async -> [Locale.Language] { [] }

    func readiness(for language: Locale.Language) async -> TranslationReadiness {
        await readiness(from: language, to: NoteTranslation.target)
    }

    func readiness(from source: Locale.Language, to target: Locale.Language) async -> TranslationReadiness {
        installed.contains(target.languageCode?.identifier ?? "") ? .ready : .needsDownload
    }

    func translate(_ text: String, from language: Locale.Language) async -> TranslatedText? {
        await translate(text, from: language, to: NoteTranslation.target)
    }

    func translate(
        _ text: String,
        from source: Locale.Language,
        to target: Locale.Language
    ) async -> TranslatedText? {
        let code = target.languageCode?.identifier ?? ""
        await asked.record(code)
        guard installed.contains(code) else { return nil }
        return TranslatedText(
            text: "The meeting is on Tuesday at three, in \(code)",
            sourceLanguage: LanguageDetector.identifier(for: source)
        )
    }
}

/// A refiner that reads only English, the way the on-device model does.
private struct EnglishOnlyRefiner: NoteRefiner {
    let isAvailable = true

    func supportsLanguage(_ language: Locale.Language?) -> Bool {
        guard let code = language?.languageCode?.identifier else { return true }
        return code == "en"
    }

    func refine(_ input: RefinementInput) async -> RefinedNote {
        guard supportsLanguage(input.language) else {
            return await PassthroughRefiner().refine(input)
        }
        return RefinedNote(
            title: "Tuesday meeting",
            summary: "Notes from the meeting.",
            tags: ["meeting"],
            cleanedText: input.rawText.replacingOccurrences(of: "  ", with: " "),
            wasRefined: true
        )
    }
}

private let arabic = """
مرحبا بالعالم
هذا اختبار للتعرف الضوئي على الحروف
الاجتماع يوم الثلاثاء الساعة الثالثة
"""

/// The bug this suite's script rules were written for: a photographed jar of
/// Laoganma chilli crisp, as Vision reads it.
///
/// The line order is the order the text boxes came back in, not reading
/// order — on a curved jar the two are not the same, and the front label,
/// the back label and the recycling marks interleave. A quarter of the
/// letters are Han; the rest are a barcode, two net weights and a brand
/// name shouted in capitals. Handed the whole string, `NLLanguageRecognizer`
/// calls it **Portuguese at 0.76** — comfortably past `minimumConfidence`,
/// which is how MemoryClip came to translate a Chinese label out of
/// Portuguese.
private let laoganmaLabel = """
开盖后请冷藏
NET WT
净含量 670 克
670 g
BPA
PVC
Net wt. 23.63 oz (670 g)
LAOGANMA
菜籽油 辣椒 豆豉 大豆油 食用盐 味精 白砂糖
6923555200041
23.63 OZ
Calories
LAO GAN MA
PRODUCT OF CHINA
SPICY CHILI CRISP
Nutrition Facts
"""

/// The same jar with the boxes in reading order, which the old detector got
/// wrong the other way: the Latin fragments split the probability four ways,
/// nothing cleared the floor, and a Chinese label was left untranslated.
private let laoganmaLabelInReadingOrder = """
LAOGANMA
LAO GAN MA
SPICY CHILI CRISP
老干妈
风味豆豉油制辣椒
NET WT 23.63 OZ
Net wt. 23.63 oz (670 g)
净含量 670 克
菜籽油 辣椒 豆豉 大豆油 食用盐 味精 白砂糖
开盖后请冷藏
Nutrition Facts
Calories 80
GB/T 20293
PVC
BPA
6923555200041
"""

private let portuguese = """
A reunião de terça-feira foi adiada para a próxima semana porque o
diretor precisa viajar para o Porto e ainda não temos o relatório.
"""

private let japanese = """
こんにちは世界
これは光学文字認識のテストです
会議は火曜日の午後三時からです
"""

private let chinese = "今天的会议改到下星期二下午三点开始，请大家提前准备好相关的材料。"

// MARK: - Detection

final class LanguageDetectorTests: XCTestCase {
    /// Pinned: the target is a setting, and a value left in the test
    /// runner's defaults would otherwise decide these answers.
    private let targetKey = NoteSettingsKeys.clipTranslationTarget
    private var storedTarget: Any?

    override func setUp() {
        super.setUp()
        storedTarget = UserDefaults.standard.storedObject(forKey: targetKey)
        UserDefaults.standard.set("en", forKey: targetKey)
    }

    override func tearDown() {
        UserDefaults.standard.set(storedTarget, forKey: targetKey)
        super.tearDown()
    }

    func testIdentifiesArabic() {
        let language = LanguageDetector.dominantLanguage(of: arabic)
        XCTAssertEqual(language?.languageCode?.identifier, "ar")
    }

    func testIdentifiesEnglish() {
        let text = "The quick brown fox jumps over the lazy dog and keeps running."
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: text)?.languageCode?.identifier, "en")
    }

    /// A button label or a menu title is not evidence of a language, and
    /// acting on it would translate text that was already readable.
    func testShortTextIsNotIdentified() {
        XCTAssertNil(LanguageDetector.dominantLanguage(of: "Sign in"))
        XCTAssertNil(LanguageDetector.dominantLanguage(of: "OK"))
        XCTAssertNil(LanguageDetector.dominantLanguage(of: "   "))
    }

    func testOnlyNonEnglishNeedsTranslation() {
        XCTAssertTrue(LanguageDetector.needsTranslation(Locale.Language(identifier: "ar")))
        XCTAssertTrue(LanguageDetector.needsTranslation(Locale.Language(identifier: "ja")))
        XCTAssertFalse(LanguageDetector.needsTranslation(Locale.Language(identifier: "en")))
        // Region is not a language: en-GB text is already readable.
        XCTAssertFalse(LanguageDetector.needsTranslation(Locale.Language(identifier: "en-GB")))
        XCTAssertFalse(LanguageDetector.needsTranslation(nil))
    }

    func testDisplayNameFallsBackToTheIdentifier() {
        XCTAssertEqual(LanguageDetector.displayName(forIdentifier: "ar"), "Arabic")
        XCTAssertEqual(LanguageDetector.displayName(forIdentifier: "zzz"), "zzz")
    }
}

// MARK: - The length floor

/// Which floor a text has to clear, and why there is more than one.
///
/// `minimumCharacters` is a count of an alphabet's letters, and only the
/// alphabet needs it: Latin-script languages are mistaken for each other in
/// short fragments. A non-Latin script names itself from its first character,
/// so it clears a floor of one — the recognizer had already named nineteen
/// characters of Chinese at 1.00 while the twenty-character floor turned them
/// away, and seven were turned away for the same non-reason.
final class LanguageFloorTests: XCTestCase {
    /// Four Traditional Chinese phrases: nineteen characters, one under the
    /// alphabet's floor.
    private let phrase = "若主願之 如主所願 萬贊歸主 祈主恕饒"

    func testTheFloorFollowsTheScript() {
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: phrase), 1)
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: arabic), 1)
        // The reported screenshot: seven ideographs, seven words.
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: "这条裙子好美啊"), 1)
        // A script outside the census's model is still a script, not an
        // alphabet: Tamil and Georgian name themselves just as plainly.
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: "நன்றி"), 1)
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: "გამარჯობა"), 1)
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: "Paste as plain text"),
                       LanguageDetector.minimumCharacters)
        // A Latin page quoting a few ideographs is a Latin page, and holding
        // it to the alphabet's floor is how a logo becomes a language.
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: "Buy 老干妈 crisp"),
                       LanguageDetector.minimumCharacters)
        // Text with no letters in it names no script, so the floor stands.
        XCTAssertEqual(LanguageDetector.minimumCharacters(for: "670 23.63 (%)"),
                       LanguageDetector.minimumCharacters)
    }

    func testShortIdeographicTextIsIdentified() {
        XCTAssertLessThan(phrase.count, LanguageDetector.minimumCharacters)
        let language = LanguageDetector.dominantLanguage(of: phrase)
        XCTAssertEqual(language?.languageCode?.identifier, "zh")
        XCTAssertEqual(language?.script?.identifier, "Hant")
    }

    func testShortTextInOtherScriptsIsIdentified() {
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "Спасибо большое")?
            .languageCode?.identifier, "ru")
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "ありがとうございます")?
            .languageCode?.identifier, "ja")
    }

    /// The floor the measurements justify: under it, Latin fragments come
    /// back confident and wrong — "Bio" as Croatian at 0.81, "TODO" as
    /// Spanish at 0.81 — and each one is a translation of text that needed
    /// none.
    func testShortLatinTextIsStillTurnedAway() {
        for fragment in ["Bio", "TODO", "Nike", "Ubuntu", "npm install", "Sign in"] {
            XCTAssertNil(LanguageDetector.dominantLanguage(of: fragment), fragment)
        }
    }

    /// With no Latin prose for them to hide in, a couple of ideographs are a
    /// word rather than a logo, and the recognizer names them at 1.00.
    func testAShortPhraseInAScriptIsIdentified() {
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "谢谢")?
            .languageCode?.identifier, "zh")
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "这条裙子好美啊")?
            .languageCode?.identifier, "zh")
    }

    /// Scripts the census does not model reach the recognizer without a
    /// script prior in front of them, and are named just as plainly: a
    /// Tamil, Bengali, Georgian or Lao phrase of a few characters is not
    /// Latin, so no alphabet's count stands in its way.
    func testShortTextInUnmodelledScriptsIsIdentified() {
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "நன்றி")?
            .languageCode?.identifier, "ta")
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "নমস্কার")?
            .languageCode?.identifier, "bn")
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "გამარჯობა")?
            .languageCode?.identifier, "ka")
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: "ສະບາຍດີ")?
            .languageCode?.identifier, "lo")
    }
}

// MARK: - Mixed-script detection

/// The Laoganma bug and the guards written for it.
final class LanguageScriptGuardTests: XCTestCase {
    /// The report itself: a Chinese label read as Portuguese and translated
    /// out of it. Both halves are asserted, because "not Portuguese" would
    /// also be satisfied by giving up, and giving up leaves a jar the user
    /// cannot read sitting untranslated in their vault.
    func testLaoganmaLabelIsChineseAndNotPortuguese() {
        let language = LanguageDetector.dominantLanguage(of: laoganmaLabel)
        XCTAssertNotEqual(language?.languageCode?.identifier, "pt")
        XCTAssertEqual(language?.languageCode?.identifier, "zh")
    }

    /// The same label with the boxes in reading order, where the failure was
    /// a shrug rather than a wrong answer.
    func testLaoganmaLabelInReadingOrderIsAlsoChinese() {
        let language = LanguageDetector.dominantLanguage(of: laoganmaLabelInReadingOrder)
        XCTAssertEqual(language?.languageCode?.identifier, "zh")
    }

    /// The guard has to survive the user's own settings being applied to it:
    /// hinting the languages someone picked must bias detection, not close
    /// the ballot to everything else.
    func testLaoganmaLabelIsChineseWhateverTheUserPicked() {
        XCTAssertEqual(
            LanguageDetector.dominantLanguage(of: laoganmaLabel, preferring: ["zh-Hans", "ar-Arab"])?
                .languageCode?.identifier,
            "zh"
        )
        XCTAssertEqual(
            LanguageDetector.dominantLanguage(of: laoganmaLabel, preferring: ["pt-Latn", "es-Latn"])?
                .languageCode?.identifier,
            "zh"
        )
    }

    /// Text that really is Portuguese still is, which is the half of this
    /// that a script rule could easily have broken.
    func testPortugueseIsStillPortuguese() {
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: portuguese)?.languageCode?.identifier, "pt")
    }

    /// And still is when the user's picked languages do not include it.
    /// Hints are a prior, not a filter — a language left out of the
    /// dictionary would otherwise be driven to zero and the sentence would
    /// come back as English.
    func testPortugueseSurvivesLanguagePreferencesItIsNotIn() {
        XCTAssertEqual(
            LanguageDetector.dominantLanguage(of: portuguese, preferring: ["zh-Hans", "ar-Arab"])?
                .languageCode?.identifier,
            "pt"
        )
    }

    /// Han alone does not tell Chinese from Japanese. Kana does, and it is
    /// the reason the script prior can override rather than only reject.
    func testJapaneseIsNotCalledChinese() {
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: japanese)?.languageCode?.identifier, "ja")
    }

    /// A Japanese headline written entirely in Han — no kana to settle it —
    /// falls to the recognizer, which is shown only the ideographs and
    /// weighs their vocabulary.
    func testKanaFreeJapaneseIsNotCalledChinese() {
        let headline = "東京株式市場今日午後株価急落経済産業省発表新型半導体輸出規制強化方針"
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: headline)?.languageCode?.identifier, "ja")
    }

    func testChineseIsStillChinese() {
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: chinese)?.languageCode?.identifier, "zh")
    }

    /// A paragraph of English quoting a Chinese name is English. The share
    /// threshold is set where the two scripts contribute the same number of
    /// words, and three ideographs in a paragraph are nowhere near it.
    func testEnglishQuotingChineseIsStillEnglish() {
        let text = "The jar is labelled 老干妈, which the importer translates as Old Godmother chilli crisp."
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: text)?.languageCode?.identifier, "en")
    }

    func testArabicSurvivesTheScriptGuard() {
        XCTAssertEqual(LanguageDetector.dominantLanguage(of: arabic)?.languageCode?.identifier, "ar")
    }
}

// MARK: - The rules the guards are built from

final class LanguageDetectorRuleTests: XCTestCase {
    /// The margin rule, exercised directly: real text almost never lands in
    /// the narrow band where it bites, so the thresholds are tested on the
    /// numbers rather than hunted for in a corpus.
    func testANearTieIsNotADecision() {
        XCTAssertNil(LanguageDetector.decisiveLanguage(in: ["pt": 0.66, "es": 0.64]))
        XCTAssertNil(LanguageDetector.decisiveLanguage(in: ["pt": 0.70, "es": 0.40]))
    }

    func testAClearWinnerIsADecision() {
        XCTAssertEqual(LanguageDetector.decisiveLanguage(in: ["pt": 0.90, "es": 0.05]), "pt")
        // The tightest pair the two thresholds together let through.
        XCTAssertEqual(LanguageDetector.decisiveLanguage(in: ["pt": 0.65, "es": 0.30]), "pt")
    }

    /// A confident single hypothesis has no runner-up to beat.
    func testASoleHypothesisIsJudgedOnConfidenceAlone() {
        XCTAssertEqual(LanguageDetector.decisiveLanguage(in: ["ar": 0.99]), "ar")
        XCTAssertNil(LanguageDetector.decisiveLanguage(in: ["ar": 0.40]))
        XCTAssertNil(LanguageDetector.decisiveLanguage(in: [:]))
    }

    func testPrefilterDropsWhatCarriesNoLanguage() {
        let filtered = LanguageDetector.signalBearingText(in: "LAOGANMA Net wt. 23.63 oz (670 g) PVC 6923555200041")
        XCTAssertFalse(filtered.contains("LAOGANMA"))
        XCTAssertFalse(filtered.contains("PVC"))
        XCTAssertFalse(filtered.contains("6923555200041"))
        XCTAssertFalse(filtered.contains("23.63"))
        // What is left is the prose: lower-case words the model can read.
        XCTAssertTrue(filtered.contains("Net"))
        XCTAssertTrue(filtered.contains("wt."))
    }

    /// The filter must never touch a script that is not written with spaces.
    /// A Chinese sentence is one whitespace-delimited token, and
    /// `Character.isNumber` is true of 三 and 千 — so the obvious rule would
    /// delete the paragraph the guard exists to protect.
    func testPrefilterKeepsUnspacedScriptsWhole() {
        XCTAssertEqual(LanguageDetector.signalBearingText(in: chinese), chinese)
        XCTAssertTrue(LanguageDetector.signalBearingText(in: laoganmaLabel).contains("菜籽油"))
    }

    /// Filtering must not be allowed to starve a short capture. An all-caps
    /// interface is nothing but tokens the filter would drop, and judging
    /// the remnant is worse than judging the original.
    func testPrefilterFallsBackWhenItStripsTooMuch() {
        let shouted = "FILE EDIT VIEW WINDOW HELP EXPORT SETTINGS"
        XCTAssertTrue(LanguageDetector.signalBearingText(in: shouted).isEmpty)
        // Whatever the recognizer makes of it, it is not read as a language
        // of another script, and it does not crash on an empty sample.
        let language = LanguageDetector.dominantLanguage(of: shouted)
        XCTAssertNotEqual(language?.languageCode?.identifier, "zh")
    }

    func testDominantScriptReadsWordsRatherThanCharacters() {
        XCTAssertEqual(LanguageDetector.dominantScript(of: laoganmaLabel), .cjk)
        XCTAssertEqual(LanguageDetector.dominantScript(of: portuguese), .latin)
        XCTAssertEqual(LanguageDetector.dominantScript(of: arabic), .arabic)
        XCTAssertEqual(LanguageDetector.dominantScript(of: japanese), .cjk)
        XCTAssertNil(LanguageDetector.dominantScript(of: "670 23.63 (%) 6923555200041"))
    }

    /// A handful of ideographs in a caption clears the share threshold on a
    /// ratio alone; the character floor is what stops a logo being read as a
    /// language.
    func testAFewIdeographsAreNotEnoughToOverruleTheRecognizer() {
        XCTAssertEqual(LanguageDetector.dominantScript(of: "Buy 老干妈 crisp"), .latin)
    }

    func testLanguageScriptsComeFromTheSystemNotATableOfOurOwn() {
        XCTAssertEqual(LanguageDetector.script(of: Locale.Language(identifier: "pt")), .latin)
        XCTAssertEqual(LanguageDetector.script(of: Locale.Language(identifier: "ja")), .cjk)
        XCTAssertEqual(LanguageDetector.script(of: Locale.Language(identifier: "zh-Hant")), .cjk)
        XCTAssertEqual(LanguageDetector.script(of: Locale.Language(identifier: "ko")), .hangul)
        XCTAssertEqual(LanguageDetector.script(of: Locale.Language(identifier: "ar")), .arabic)
        XCTAssertEqual(LanguageDetector.script(of: Locale.Language(identifier: "ru")), .cyrillic)
    }
}

// MARK: - Bounds and pending downloads

final class NoteTranslationBoundsTests: XCTestCase {
    func testShortTextIsSentWhole() {
        let (sent, remainder) = NoteTranslation.bounded("one\ntwo")
        XCTAssertEqual(sent, "one\ntwo")
        XCTAssertTrue(remainder.isEmpty)
    }

    /// The remainder is carried, never dropped: losing the second half of a
    /// long note silently is worse than not translating it.
    func testLongTextIsCutOnALineBoundaryAndKeepsTheRemainder() {
        let line = String(repeating: "a", count: 99) + "\n"
        let text = String(repeating: line, count: 60)  // 6000 characters
        let (sent, remainder) = NoteTranslation.bounded(text)

        XCTAssertLessThanOrEqual(sent.count, NoteTranslation.characterBudget)
        XCTAssertFalse(remainder.isEmpty)
        // Whole lines only, on both sides of the cut: a translator handed
        // half a sentence completes it.
        XCTAssertTrue(sent.split(separator: "\n").allSatisfy { $0.count == 99 })
        XCTAssertTrue(remainder.split(separator: "\n").allSatisfy { $0.count == 99 })
        XCTAssertTrue(text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(remainder))
    }

    func testPendingDownloadsDedupeAndClear() {
        let key = NoteSettingsKeys.translationPending
        let original = UserDefaults.standard.stringArray(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        NoteTranslation.pendingDownloads = []
        NoteTranslation.notePendingDownload("ar")
        NoteTranslation.notePendingDownload("ar")
        NoteTranslation.notePendingDownload("th")
        XCTAssertEqual(NoteTranslation.pendingDownloads, ["ar", "th"])

        NoteTranslation.clearPendingDownload("ar")
        XCTAssertEqual(NoteTranslation.pendingDownloads, ["th"])

        for code in ["a", "b", "c", "d", "e", "f"] { NoteTranslation.notePendingDownload(code) }
        XCTAssertEqual(NoteTranslation.pendingDownloads.count, NoteTranslation.pendingDownloadLimit)
    }

    /// Dismiss means told-once: the pending list empties AND the same
    /// language stays silent afterwards — otherwise a screenshot in it
    /// would re-raise the banner the user just cleared. Ticking the
    /// language lifts the dismissal, because that is the user saying the
    /// download question matters again.
    func testDismissedPendingDownloadsStayQuietUntilTicked() {
        let pendingKey = NoteSettingsKeys.translationPending
        let dismissedKey = NoteSettingsKeys.translationDismissed
        let originalPending = UserDefaults.standard.stringArray(forKey: pendingKey)
        let originalDismissed = UserDefaults.standard.stringArray(forKey: dismissedKey)
        defer {
            UserDefaults.standard.set(originalPending, forKey: pendingKey)
            UserDefaults.standard.set(originalDismissed, forKey: dismissedKey)
        }

        NoteTranslation.pendingDownloads = []
        NoteTranslation.dismissedDownloads = []

        NoteTranslation.notePendingDownload("id")
        NoteTranslation.notePendingDownload("ar")
        NoteTranslation.dismissPendingDownloads()
        XCTAssertEqual(NoteTranslation.pendingDownloads, [])

        // Already-told languages stay silent; a new one still speaks.
        NoteTranslation.notePendingDownload("id")
        NoteTranslation.notePendingDownload("ar")
        NoteTranslation.notePendingDownload("th")
        XCTAssertEqual(NoteTranslation.pendingDownloads, ["th"])

        // Ticking Arabic lifts its dismissal; Indonesian stays quiet.
        NoteTranslation.undismissPendingDownloads(matching: "ar-Arab")
        NoteTranslation.notePendingDownload("id")
        NoteTranslation.notePendingDownload("ar")
        XCTAssertEqual(NoteTranslation.pendingDownloads, ["th", "ar"])
    }
}

// MARK: - The target

/// Which language a note is translated INTO, resolved from the one setting
/// the preview pane already uses.
final class NoteTranslationTargetTests: XCTestCase {
    private let key = NoteSettingsKeys.clipTranslationTarget
    private var stored: Any?

    override func setUp() {
        super.setUp()
        stored = UserDefaults.standard.storedObject(forKey: key)
    }

    override func tearDown() {
        UserDefaults.standard.set(stored, forKey: key)
        super.tearDown()
    }

    /// Nothing stored is the state of a Mac whose defaults have never been
    /// registered. English, not this machine's language: an answer that moved
    /// with the tester's locale would be untestable, and English is what the
    /// pipeline is built around.
    func testAnAbsentSettingIsEnglish() {
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertEqual(NoteTranslation.targetIdentifier, "en")
    }

    /// The registered default is this Mac's own language, and `registerDefaults`
    /// makes `string(forKey:)` return it as though somebody had chosen it. A
    /// note must not change language, nor an English screenshot start taking
    /// the slow path through the translator, until the language is picked by
    /// hand.
    func testARegisteredDefaultIsNotAChoice() {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.register(defaults: [key: "fr"])
        XCTAssertEqual(
            UserDefaults.standard.string(forKey: key),
            "fr",
            "precondition: the merged domain answers with the registered default"
        )
        XCTAssertNil(NoteTranslation.chosenTargetIdentifier, "nothing was chosen")
        XCTAssertEqual(NoteTranslation.targetIdentifier, "en", "so notes stay English")
    }

    /// Choosing the same language the default suggested still counts, because
    /// it lands in the persistent domain.
    func testChoosingALanguageOverridesTheRegisteredDefault() {
        UserDefaults.standard.register(defaults: [key: "fr"])
        UserDefaults.standard.set("de", forKey: key)
        XCTAssertEqual(NoteTranslation.chosenTargetIdentifier, "de")
        XCTAssertEqual(NoteTranslation.targetIdentifier, "de")
    }

    func testAnEmptySettingIsEnglish() {
        UserDefaults.standard.set("", forKey: key)
        XCTAssertEqual(NoteTranslation.targetIdentifier, "en")
    }

    /// A stored value that names no language at all — a key written by hand,
    /// or left behind by a build that spelled targets differently.
    func testAnUnreadableSettingIsEnglish() {
        for nonsense in ["und", "!!!", "   "] {
            UserDefaults.standard.set(nonsense, forKey: key)
            XCTAssertEqual(NoteTranslation.targetIdentifier, "en", nonsense)
        }
    }

    func testAPickedLanguageIsTheTarget() {
        UserDefaults.standard.set("fr", forKey: key)
        XCTAssertEqual(NoteTranslation.targetIdentifier, "fr")
        XCTAssertEqual(NoteTranslation.target.languageCode?.identifier, "fr")
    }

    /// The same rule `ClipTranslation` stores a target by: a region the engine
    /// does not translate differently for goes, a script that names another
    /// language stays.
    func testTheTargetKeepsAScriptAndDropsARegion() {
        UserDefaults.standard.set("zh-Hant", forKey: key)
        XCTAssertEqual(NoteTranslation.targetIdentifier, "zh-Hant")

        UserDefaults.standard.set("pt-BR", forKey: key)
        XCTAssertEqual(NoteTranslation.targetIdentifier, "pt")
    }

    /// The two are one answer read two ways, so nothing downstream can be
    /// told one language and write down another.
    func testTheIdentifierAndTheLanguageAlwaysAgree() {
        for value in ["", "und", "fr", "zh-Hant", "pt-BR", "en-US", "ja"] {
            UserDefaults.standard.set(value, forKey: key)
            let identifier = NoteTranslation.targetIdentifier
            XCTAssertEqual(NoteTranslation.target, Locale.Language(identifier: identifier), value)
            XCTAssertEqual(
                NoteTranslation.target.languageCode?.identifier,
                Locale.Language(identifier: identifier).languageCode?.identifier,
                value
            )
        }
    }

    /// English is the second target, tried when the chosen pair has no assets.
    func testAnyOtherTargetFallsBackToEnglish() {
        UserDefaults.standard.set("fr", forKey: key)
        let preference = NoteTranslation.targetPreference
        XCTAssertEqual(preference.map(\.minimalIdentifier), ["fr", "en"])
    }

    /// Nothing to fall back to when English is already the choice: offering
    /// it twice would ask the framework the same question twice.
    func testEnglishHasNoSecondTarget() {
        for value in ["en", "en-US", ""] {
            UserDefaults.standard.set(value, forKey: key)
            XCTAssertEqual(NoteTranslation.targetPreference.count, 1, value)
            XCTAssertEqual(NoteTranslation.targetPreference.first?.languageCode?.identifier, "en", value)
        }
    }

    /// Both targets are hinted to the recognizer — the chosen one and the
    /// English it falls back to — and a hint is a prior, not a verdict: text
    /// that really is in another language still comes back as that language.
    func testAChosenTargetDoesNotOverruleDetection() {
        UserDefaults.standard.set("fr", forKey: key)
        let detected = LanguageDetector.dominantLanguage(of: portuguese, preferring: ["pt-Latn"])
        XCTAssertEqual(detected?.languageCode?.identifier, "pt")
    }
}

// MARK: - Chunks

private enum ChunkFixture {
    /// One whole sentence, 89 characters, so a handful of them cross a chunk.
    static let line = "La réunion de mardi porte sur le budget, le calendrier et les nouvelles règles du service."
    /// Six paragraphs of two lines each, blank line between.
    static let paragraphs = (0..<6).map { "Paragraphe \($0).\n\(line)" }.joined(separator: "\n\n")
}

/// How a clip is cut up for the engine, which is what lets the preview pane
/// fill in instead of staying blank until the last word arrives.
final class TranslationChunkTests: XCTestCase {
    /// The ordinary clip is one piece, exactly as it was before there were
    /// pieces at all.
    func testShortTextIsOneChunk() throws {
        let text = "Bonjour à tous.\nLa réunion est mardi."
        let chunks = NoteTranslation.chunks(text)

        XCTAssertEqual(chunks.count, 1)
        let chunk = try XCTUnwrap(chunks.first)
        XCTAssertEqual(chunk.text, text)
        XCTAssertEqual(chunk.separator, "")
    }

    func testTextWithNothingInItHasNoChunks() {
        XCTAssertTrue(NoteTranslation.chunks("").isEmpty)
        XCTAssertTrue(NoteTranslation.chunks("\n\n\n").isEmpty)
    }

    /// The invariant the rest of this rests on: the pieces, put back together,
    /// are the text the engine would have been handed whole.
    func testChunksReassembleIntoTheOriginal() {
        let rebuilt = NoteTranslation.chunks(ChunkFixture.paragraphs)
            .map { $0.text + $0.separator }
            .joined()
        XCTAssertEqual(rebuilt, ChunkFixture.paragraphs)
    }

    /// Cut between lines, never inside one: half a sentence translates as half
    /// a sentence.
    func testChunksAreCutOnLineBoundaries() {
        let lines = ChunkFixture.paragraphs.split(separator: "\n").map(String.init)
        for chunk in NoteTranslation.chunks(ChunkFixture.paragraphs) {
            for line in chunk.text.split(separator: "\n") {
                XCTAssertTrue(lines.contains(String(line)), "\(line) is not a whole line of the original")
            }
        }
    }

    /// A chunk holds back at the budget, so the pane gets its next piece at a
    /// predictable interval rather than whenever a paragraph happens to end.
    func testChunksStayInsideTheBudget() {
        let chunks = NoteTranslation.chunks(ChunkFixture.paragraphs)
        XCTAssertGreaterThan(chunks.count, 1)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.text.count, NoteTranslation.chunkBudget)
        }
    }

    /// A line with no boundary inside it goes whole: the budget is where to
    /// cut, not permission to cut anywhere.
    func testALineLongerThanTheBudgetIsSentWhole() throws {
        let line = String(repeating: "un mot de plus ", count: 40)
        let chunks = NoteTranslation.chunks(line)

        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(try XCTUnwrap(chunks.first).text, line)
        XCTAssertGreaterThan(line.count, NoteTranslation.chunkBudget)
    }

    /// The blank line between two paragraphs travels with the piece it
    /// followed, so the translation reads in the paragraphs the clip had.
    func testTheBreakBetweenParagraphsIsCarried() {
        let text = (0..<4).map { "Paragraphe \($0). \(ChunkFixture.line)" }.joined(separator: "\n\n")
        let chunks = NoteTranslation.chunks(text)

        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.dropLast().allSatisfy { $0.separator == "\n\n" })
        XCTAssertEqual(chunks.last?.separator, "")
        XCTAssertEqual(chunks.map { $0.text + $0.separator }.joined(), text)
    }

    /// Chunking is inside the character budget, not a way around it: the
    /// remainder and the marker over it are still `bounded`'s business, and
    /// nothing the engine sees mentions either.
    func testChunkingHappensWithinTheCharacterBudget() {
        let text = String(repeating: ChunkFixture.line + "\n", count: 80)
        let (sent, remainder) = NoteTranslation.bounded(text)
        let chunks = NoteTranslation.chunks(sent)

        XCTAssertFalse(remainder.isEmpty)
        XCTAssertEqual(chunks.map { $0.text + $0.separator }.joined(), sent)
        XCTAssertLessThanOrEqual(chunks.map(\.text.count).reduce(0, +), NoteTranslation.characterBudget)
        XCTAssertFalse(chunks.contains { $0.text.contains(NoteTranslation.truncationMarker) })
    }
}

// MARK: - Kept sessions

/// Which translation session a request lands on, and when an unused one goes.
final class TranslationSessionRegistryTests: XCTestCase {
    /// Pinned: the target is a setting, and a value left in the test
    /// runner's defaults would otherwise decide these answers.
    private let targetKey = NoteSettingsKeys.clipTranslationTarget
    private var storedTarget: Any?

    override func setUp() {
        super.setUp()
        storedTarget = UserDefaults.standard.storedObject(forKey: targetKey)
        UserDefaults.standard.set("en", forKey: targetKey)
    }

    override func tearDown() {
        UserDefaults.standard.set(storedTarget, forKey: targetKey)
        super.tearDown()
    }

    private let french = Locale.Language(identifier: "fr")
    private let english = Locale.Language(identifier: "en")
    private let german = Locale.Language(identifier: "de")

    private func key(_ source: Locale.Language, _ target: Locale.Language) -> TranslationSessionKey {
        TranslationSessionKey(from: source, to: target)
    }

    /// The point of the whole thing: the second clip of a French page finds
    /// the session the first one paid to build.
    func testASecondClipInTheSamePairFindsTheSessionAgain() {
        var registry = TranslationSessionRegistry<String>()
        registry.insert("fr-en", for: key(french, english))
        XCTAssertEqual(registry.session(for: key(french, english)), "fr-en")
    }

    /// Both halves of the pair are the key. A session is built for one
    /// direction of one pair and is no use for any other.
    func testEachPairHasItsOwnSession() {
        var registry = TranslationSessionRegistry<String>()
        registry.insert("fr-en", for: key(french, english))

        XCTAssertNil(registry.session(for: key(french, german)))
        XCTAssertNil(registry.session(for: key(german, english)))
        XCTAssertNil(registry.session(for: key(english, french)))
    }

    /// The note pipeline translates into "en-US" and a preview pane set to
    /// English asks for "en"; the engine does not tell them apart, so neither
    /// does the key.
    func testARegionOnTheTargetIsNotASecondSession() {
        var registry = TranslationSessionRegistry<String>()
        registry.insert("fr-en", for: key(french, NoteTranslation.target))
        XCTAssertEqual(registry.session(for: key(french, english)), "fr-en")
    }

    /// Scripts that mean different languages still do.
    func testScriptIsPartOfTheKey() {
        var registry = TranslationSessionRegistry<String>()
        let simplified = Locale.Language(identifier: "zh-Hans")
        let traditional = Locale.Language(identifier: "zh-Hant")

        registry.insert("zh-Hans-en", for: key(simplified, english))
        XCTAssertNil(registry.session(for: key(traditional, english)))
    }

    /// A session nobody has used for the timeout is let go; one used inside it
    /// is kept.
    func testAnIdleSessionExpiresAndABusyOneDoesNot() {
        var registry = TranslationSessionRegistry<String>(idleTimeout: 60)
        let start = Date(timeIntervalSince1970: 0)
        registry.insert("fr-en", for: key(french, english), now: start)
        registry.insert("de-en", for: key(german, english), now: start)

        registry.touch(key(german, english), now: start.addingTimeInterval(50))
        let dropped = registry.removeExpired(now: start.addingTimeInterval(70))

        XCTAssertEqual(dropped, ["fr-en"])
        XCTAssertEqual(registry.count, 1)
        XCTAssertEqual(registry.session(for: key(german, english), now: start.addingTimeInterval(70)), "de-en")
    }

    /// Finding a session is using it: a clip that joins one restarts its
    /// clock, so a chunk arriving keeps the session alive for the next.
    func testFindingASessionRestartsItsClock() {
        var registry = TranslationSessionRegistry<String>(idleTimeout: 60)
        let start = Date(timeIntervalSince1970: 0)
        registry.insert("fr-en", for: key(french, english), now: start)

        _ = registry.session(for: key(french, english), now: start.addingTimeInterval(59))

        XCTAssertTrue(registry.removeExpired(now: start.addingTimeInterval(100)).isEmpty)
        XCTAssertEqual(registry.removeExpired(now: start.addingTimeInterval(130)), ["fr-en"])
        XCTAssertTrue(registry.isEmpty)
    }

    /// What the failure path does: the session that threw is taken out and
    /// handed back to be cancelled, so nothing else is given a dead one.
    func testRemovingASessionTakesItOut() {
        var registry = TranslationSessionRegistry<String>()
        registry.insert("fr-en", for: key(french, english))

        XCTAssertEqual(registry.remove(key(french, english)), "fr-en")
        XCTAssertNil(registry.remove(key(french, english)))
        XCTAssertTrue(registry.isEmpty)
    }
}

// MARK: - Composition

final class TranslatedNoteCompositionTests: XCTestCase {
    private func draft(
        body: String = arabic,
        translation: String? = "Hello world\nThis is an OCR test\nThe meeting is on Tuesday at three",
        language: String? = "ar"
    ) -> NoteDraft {
        NoteDraft(
            clipUUID: UUID(),
            title: "Tuesday meeting",
            summary: "Notes from the meeting.",
            tags: ["meeting"],
            body: body,
            translation: translation,
            sourceLanguage: language,
            createdAt: Date(timeIntervalSince1970: 1_786_000_000)
        )
    }

    func testMarkdownCarriesBothTheOriginalAndTheTranslation() {
        let markdown = NoteComposer.markdown(for: draft())

        XCTAssertTrue(markdown.contains("lang: \"ar\""), markdown)
        XCTAssertTrue(markdown.contains("## English translation from Arabic"), markdown)
        // The original is the body, above the translation — it is the record
        // of what was on screen.
        let original = try? XCTUnwrap(markdown.range(of: "مرحبا بالعالم"))
        let translated = try? XCTUnwrap(markdown.range(of: "Hello world"))
        XCTAssertNotNil(original)
        XCTAssertNotNil(translated)
        if let original, let translated {
            XCTAssertTrue(original.lowerBound < translated.lowerBound, "The original must come first")
        }
    }

    func testHTMLAndPlainTextCarryTheTranslationToo() {
        let html = NoteComposer.html(for: draft())
        XCTAssertTrue(html.contains("<h2>English translation from Arabic</h2>"), html)
        XCTAssertTrue(html.contains("Hello world"), html)

        let plain = NoteComposer.plainText(for: draft())
        XCTAssertTrue(plain.contains("English translation from Arabic"), plain)
        XCTAssertTrue(plain.contains("مرحبا بالعالم"), plain)
        XCTAssertTrue(plain.contains("Hello world"), plain)
    }

    func testAnEnglishNoteHasNoTranslationSection() {
        let markdown = NoteComposer.markdown(
            for: draft(body: "Meeting on Tuesday at three.", translation: nil, language: nil)
        )
        XCTAssertFalse(markdown.contains("English translation"), markdown)
        XCTAssertFalse(markdown.contains("lang:"), markdown)
    }

    /// A translation identical to the body is a no-op, and printing it twice
    /// under a heading claiming it was translated is a lie.
    func testATranslationEqualToTheBodyIsDropped() {
        let text = "Meeting on Tuesday at three."
        let markdown = NoteComposer.markdown(for: draft(body: text, translation: text, language: "en"))
        XCTAssertFalse(markdown.contains("English translation"), markdown)
    }

    func testHeadingFallsBackWhenTheLanguageIsUnknown() {
        let markdown = NoteComposer.markdown(for: draft(language: nil))
        XCTAssertTrue(markdown.contains("## English translation\n"), markdown)
    }

    /// The heading names the language the translation is actually in.
    func testTheHeadingNamesTheLanguageOfTheTranslation() {
        let french = "La réunion de mardi commence à trois heures et le dossier doit être prêt avant."
        let markdown = NoteComposer.markdown(for: draft(translation: french))
        XCTAssertTrue(markdown.contains("## French translation from Arabic"), markdown)
    }

    /// `Update Note` rewrites a file from what the clip is still carrying, so
    /// a note translated into English before the target was changed keeps an
    /// English heading over its English text. A note that says French over
    /// English would be wrong about the one thing the heading is for.
    func testUpdatingAnOlderNoteKeepsTheHeadingItsTranslationEarned() {
        let key = NoteSettingsKeys.clipTranslationTarget
        let stored = UserDefaults.standard.storedObject(forKey: key)
        defer { UserDefaults.standard.set(stored, forKey: key) }

        UserDefaults.standard.set("fr", forKey: key)
        let markdown = NoteComposer.markdown(for: draft())
        XCTAssertTrue(markdown.contains("## English translation from Arabic"), markdown)
        XCTAssertFalse(markdown.contains("French translation"), markdown)
    }

    /// Neither half nameable: a translation too short to identify still says
    /// which direction it went.
    func testTheHeadingDropsTheTargetItCannotName() {
        let markdown = NoteComposer.markdown(for: draft(translation: "Bio"))
        XCTAssertTrue(markdown.contains("## Translation from Arabic"), markdown)
    }

    /// A clip whose text could not be translated but whose translation is all
    /// there is still counts as having something to write.
    func testDraftWithOnlyATranslationHasContent() {
        let draft = NoteDraft(clipUUID: UUID(), title: "", body: "", translation: "Hello world")
        XCTAssertTrue(draft.hasContent)
    }
}

// MARK: - Pipeline

@MainActor
final class TranslationPipelineTests: XCTestCase {
    private let targetKey = NoteSettingsKeys.clipTranslationTarget
    private var storedTarget: Any?

    override func setUpWithError() throws {
        UserDefaults.standard.set(1000, forKey: SettingsKeys.historyCap)
        UserDefaults.standard.set(0, forKey: SettingsKeys.retentionDays)
        UserDefaults.standard.set(true, forKey: NoteSettingsKeys.refineEnabled)
        UserDefaults.standard.set(true, forKey: NoteSettingsKeys.translateEnabled)
        UserDefaults.standard.set(false, forKey: NoteSettingsKeys.autoNoteEnabled)
        // Pinned rather than inherited: the target is a setting now, and a
        // suite that read whichever language the tester's Mac is set to would
        // pass or fail on the machine running it.
        storedTarget = UserDefaults.standard.storedObject(forKey: targetKey)
        UserDefaults.standard.set("en", forKey: targetKey)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.set(true, forKey: NoteSettingsKeys.translateEnabled)
        UserDefaults.standard.set(storedTarget, forKey: targetKey)
    }

    private func screenshotClip(text: String, in store: ClipStore) throws -> ClipItem {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("TranslationPipelineTests-\(UUID().uuidString).png")
        let image = NSImage(size: NSSize(width: 40, height: 20))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 40, height: 20).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { throw XCTSkip("Could not render a PNG in this environment") }
        try png.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let item = try XCTUnwrap(store.insertScreenshot(at: url))
        store.applyOCR(text, toClipWith: item.uuid, revision: 0)
        return try XCTUnwrap(store.item(withUUID: item.uuid))
    }

    /// The whole point: an Arabic screenshot keeps its Arabic text AND gains
    /// an English reading of it, with the note's English fields written from
    /// the translation rather than from text the model cannot read.
    func testArabicClipIsTranslatedAndLabelledInEnglish() async throws {
        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)

        let coordinator = NoteCoordinator(
            store: store,
            refiner: EnglishOnlyRefiner(),
            translator: StubTranslator { _ in "Hello world\nThe meeting is on Tuesday at three" }
        )
        _ = await coordinator.exportNote(for: item)

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertEqual(refreshed.ocrText, arabic, "The recognised text is the record and must not be overwritten")
        XCTAssertNil(refreshed.refinedText, "A translated clip keeps its own language as the body")
        XCTAssertEqual(refreshed.sourceLanguage, "ar")
        XCTAssertEqual(refreshed.translatedText, "Hello world\nThe meeting is on Tuesday at three")
        // Written from the English, which is the only text the model could read.
        XCTAssertEqual(refreshed.refinedTitle, "Tuesday meeting")
        XCTAssertEqual(refreshed.refinedTags, ["meeting"])

        let draft = try XCTUnwrap(NoteCoordinator.draft(for: refreshed))
        XCTAssertEqual(draft.body, arabic)
        XCTAssertEqual(draft.translation, "Hello world\nThe meeting is on Tuesday at three")
        XCTAssertEqual(draft.sourceLanguage, "ar")
    }

    /// The change this all turns on: the note is rendered into the language
    /// Settings names, not into English regardless.
    func testTheNoteIsTranslatedIntoTheLanguageChosenInSettings() async throws {
        UserDefaults.standard.set("fr", forKey: targetKey)

        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)
        let translator = TargetAwareTranslator(installed: ["fr", "en"])
        let coordinator = NoteCoordinator(store: store, refiner: EnglishOnlyRefiner(), translator: translator)
        _ = await coordinator.exportNote(for: item)

        let asked = await translator.asked.codes
        XCTAssertEqual(asked, ["fr"], "English must not be asked for when the chosen pair is installed")

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertEqual(refreshed.ocrText, arabic, "The recognised text is still the record")
        XCTAssertEqual(refreshed.translatedText, "The meeting is on Tuesday at three, in fr")
        XCTAssertEqual(refreshed.sourceLanguage, "ar")
        // The cost of a target the on-device model does not read: the note is
        // still written, with a heuristic title instead of one the model wrote.
        XCTAssertFalse(try XCTUnwrap(NoteCoordinator.draft(for: refreshed)).title.isEmpty)
    }

    /// A chosen target whose pair is not installed is not a dead end: English
    /// is tried next, because `xx→en` is the pairing macOS ships most widely.
    func testAnUninstalledTargetFallsBackToEnglish() async throws {
        UserDefaults.standard.set("fr", forKey: targetKey)

        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)
        let translator = TargetAwareTranslator(installed: ["en"])
        let coordinator = NoteCoordinator(store: store, refiner: EnglishOnlyRefiner(), translator: translator)
        _ = await coordinator.exportNote(for: item)

        let asked = await translator.asked.codes
        XCTAssertEqual(asked, ["en"], "Only the target that was actually reachable is sent anything")

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertEqual(refreshed.translatedText, "The meeting is on Tuesday at three, in en")
        // The model reads the fallback, so the note keeps its written fields.
        XCTAssertEqual(refreshed.refinedTitle, "Tuesday meeting")
    }

    /// Neither target installed: the note is written in the language it was
    /// captured in, and the source language is left for Settings to offer.
    func testNoInstalledTargetLeavesTheNoteUntranslated() async throws {
        UserDefaults.standard.set("fr", forKey: targetKey)
        let key = NoteSettingsKeys.translationPending
        let original = UserDefaults.standard.stringArray(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }
        NoteTranslation.pendingDownloads = []

        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)
        let translator = TargetAwareTranslator(installed: [])
        let coordinator = NoteCoordinator(store: store, refiner: EnglishOnlyRefiner(), translator: translator)
        _ = await coordinator.exportNote(for: item)

        let asked = await translator.asked.codes
        XCTAssertTrue(asked.isEmpty, "A pair with no assets must not reach the engine")

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertNil(refreshed.translatedText)
        XCTAssertEqual(refreshed.sourceLanguage, "ar")
        XCTAssertEqual(NoteTranslation.pendingDownloads, ["ar"])
    }

    /// A clip already in the chosen language is left alone, the same way an
    /// English clip always was.
    func testAClipAlreadyInTheChosenLanguageIsNotTranslated() async throws {
        UserDefaults.standard.set("ar", forKey: targetKey)

        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)
        let translator = TargetAwareTranslator(installed: ["ar", "en"])
        let coordinator = NoteCoordinator(store: store, refiner: EnglishOnlyRefiner(), translator: translator)
        _ = await coordinator.exportNote(for: item)

        let asked = await translator.asked.codes
        XCTAssertTrue(asked.isEmpty)
        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertNil(refreshed.translatedText)
        XCTAssertNil(refreshed.sourceLanguage, "The body is already in the target, so there is nothing to record")
    }

    func testEnglishClipIsNotTranslated() async throws {
        let store = try ClipStore(inMemory: true)
        let english = "The deploy checklist for Tuesday: tag the release, run the build, publish the notes."
        let item = try screenshotClip(text: english, in: store)

        let coordinator = NoteCoordinator(
            store: store,
            refiner: EnglishOnlyRefiner(),
            translator: StubTranslator { _ in XCTFail("English text must not be translated"); return nil }
        )
        _ = await coordinator.exportNote(for: item)

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertNil(refreshed.translatedText)
        XCTAssertNil(refreshed.sourceLanguage)
        XCTAssertEqual(refreshed.refinedText, english)
    }

    /// Translation off, or no assets for the language: the note is still
    /// written, in the language it was captured in.
    func testUntranslatableClipStillBecomesANote() async throws {
        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)

        let coordinator = NoteCoordinator(
            store: store,
            refiner: EnglishOnlyRefiner(),
            translator: StubTranslator { _ in nil }
        )
        _ = await coordinator.exportNote(for: item)

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertNil(refreshed.translatedText)
        // The language is still recorded: it is true, and it is what tells
        // the user which notes downloading Arabic would have helped.
        XCTAssertEqual(refreshed.sourceLanguage, "ar")
        let draft = try XCTUnwrap(NoteCoordinator.draft(for: refreshed))
        XCTAssertEqual(draft.body, arabic)
        XCTAssertNil(draft.translation)
        XCTAssertFalse(draft.title.isEmpty, "An untranslated clip still gets a title")
    }

    /// The list in Settings picks what gets downloaded, not what is allowed:
    /// a language whose assets are on the Mac is translated whether or not it
    /// was ticked.
    func testAnUnpickedLanguageIsTranslatedWhenItsAssetsAreInstalled() async throws {
        NoteTranslation.enabledLanguages = ["ja-Jpan"]
        defer { NoteTranslation.enabledLanguages = [] }

        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)
        let coordinator = NoteCoordinator(
            store: store,
            refiner: EnglishOnlyRefiner(),
            translator: StubTranslator(readiness: .ready) { _ in "The meeting is on Tuesday at three" }
        )
        _ = await coordinator.exportNote(for: item)

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertEqual(refreshed.sourceLanguage, "ar")
        XCTAssertEqual(refreshed.translatedText, "The meeting is on Tuesday at three")
    }

    /// A language whose assets are absent is left alone AND remembered, which
    /// is what puts it in front of the user in Settings → Translation.
    func testAnUninstalledLanguageIsNotTranslatedAndIsRecorded() async throws {
        let key = NoteSettingsKeys.translationPending
        let original = UserDefaults.standard.stringArray(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }
        NoteTranslation.pendingDownloads = []

        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)
        let coordinator = NoteCoordinator(
            store: store,
            refiner: EnglishOnlyRefiner(),
            translator: StubTranslator(readiness: .needsDownload) { _ in
                XCTFail("A language with no assets must not reach the engine")
                return nil
            }
        )
        _ = await coordinator.exportNote(for: item)

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertNil(refreshed.translatedText)
        XCTAssertEqual(refreshed.sourceLanguage, "ar", "The language is still recorded")
        XCTAssertEqual(NoteTranslation.pendingDownloads, ["ar"])
    }

    /// A pair macOS cannot translate at all is skipped, and is not offered as
    /// a download the user could start.
    func testAnUnsupportedLanguageIsNotTranslated() async throws {
        let key = NoteSettingsKeys.translationPending
        let original = UserDefaults.standard.stringArray(forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }
        NoteTranslation.pendingDownloads = []

        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)
        let coordinator = NoteCoordinator(
            store: store,
            refiner: EnglishOnlyRefiner(),
            translator: StubTranslator(readiness: .unsupported) { _ in
                XCTFail("An unsupported language must not reach the engine")
                return nil
            }
        )
        _ = await coordinator.exportNote(for: item)

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertNil(refreshed.translatedText)
        XCTAssertEqual(refreshed.sourceLanguage, "ar", "The language is still recorded")
        XCTAssertEqual(NoteTranslation.pendingDownloads, [])
    }

    func testTranslationRespectsItsSetting() async throws {
        UserDefaults.standard.set(false, forKey: NoteSettingsKeys.translateEnabled)
        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)

        let coordinator = NoteCoordinator(
            store: store,
            refiner: EnglishOnlyRefiner(),
            translator: StubTranslator { _ in XCTFail("Translation is switched off"); return nil }
        )
        _ = await coordinator.exportNote(for: item)

        XCTAssertNil(try XCTUnwrap(store.item(withUUID: item.uuid)).translatedText)
    }

    /// A card number translated into English is still a card number, so the
    /// sensitive-content guard has to see the translation too.
    func testSensitiveTranslationIsDropped() throws {
        UserDefaults.standard.set(true, forKey: SensitiveFilter.filteringEnabledKey)
        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: "Numéro de carte 4111 1111 1111 1111", in: store)

        store.applyRefinement(
            title: "Card",
            summary: "",
            text: nil,
            tags: ["card"],
            translation: TranslatedText(text: "Card number 4111 1111 1111 1111", sourceLanguage: "fr"),
            toClipWith: item.uuid,
            revision: 0
        )

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertNil(refreshed.translatedText)
        XCTAssertNil(refreshed.sourceLanguage)
        XCTAssertNil(refreshed.refinedTitle)
        XCTAssertTrue(refreshed.refinedTags.isEmpty)
        XCTAssertTrue(refreshed.refineAttempted)
    }

    /// Tags belong to the text they were derived from — and for a translated
    /// clip that is the translation, not the (absent) refined text.
    func testTagsSurviveAClipWithNoRefinedText() throws {
        UserDefaults.standard.set(false, forKey: SensitiveFilter.filteringEnabledKey)
        let store = try ClipStore(inMemory: true)
        let item = try screenshotClip(text: arabic, in: store)

        store.applyRefinement(
            title: "Tuesday meeting",
            summary: "",
            text: nil,
            tags: ["meeting"],
            translation: TranslatedText(text: "The meeting is on Tuesday", sourceLanguage: "ar"),
            toClipWith: item.uuid,
            revision: 0
        )

        let refreshed = try XCTUnwrap(store.item(withUUID: item.uuid))
        XCTAssertEqual(refreshed.refinedTags, ["meeting"])
        XCTAssertEqual(refreshed.translatedText, "The meeting is on Tuesday")
    }
}

// MARK: - The language menu

final class TranslationCatalogTests: XCTestCase {
    /// Shaped like the framework's own list on macOS 26.5: maximal
    /// identifiers, several regions per language, both Chinese scripts.
    private let supported = [
        "en-Latn-US", "en-Latn-GB", "ar-Arab-AE", "zh-Hans-CN", "zh-Hant-TW", "zh-Hant-HK",
        "es-Latn-ES", "es-Latn-MX", "fr-Latn-FR", "fr-Latn-CA", "da-Latn-DK", "th-Thai-TH",
    ].map(Locale.Language.init(identifier:))

    private func menu() -> [TranslationLanguage] {
        TranslationCatalog.menu(from: supported, excluding: Locale.Language(identifier: "en-US"))
    }

    func testTargetLanguageIsNotOffered() {
        XCTAssertFalse(menu().contains { $0.language.languageCode?.identifier == "en" })
    }

    /// Regions collapse — three Spanishes is a choice with no right answer —
    /// but scripts do not: Simplified and Traditional are not the same text.
    func testRegionsCollapseAndScriptsDoNot() {
        let ids = menu().map(\.id)
        XCTAssertEqual(ids.filter { $0.hasPrefix("es") }.count, 1)
        XCTAssertEqual(ids.filter { $0.hasPrefix("fr") }.count, 1)
        XCTAssertTrue(ids.contains("zh-Hans"))
        XCTAssertTrue(ids.contains("zh-Hant"))
    }

    /// The script is spelled out only where a language has more than one, so
    /// the list reads "Danish", not "Danish (Latin)".
    func testNamesCarryTheScriptOnlyWhenItDisambiguates() {
        let names = Dictionary(uniqueKeysWithValues: menu().map { ($0.id, $0.name) })
        XCTAssertEqual(names["da-Latn"], "Danish")
        XCTAssertEqual(names["ar-Arab"], "Arabic")
        XCTAssertEqual(names["th-Thai"], "Thai")
        XCTAssertTrue(names["zh-Hans"]?.contains("Simplified") == true, "\(names["zh-Hans"] ?? "nil")")
        XCTAssertTrue(names["zh-Hant"]?.contains("Traditional") == true, "\(names["zh-Hant"] ?? "nil")")
    }

    func testMenuIsSortedByName() {
        let names = menu().map(\.name)
        XCTAssertEqual(names, names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    /// The language object handed back is the framework's own, never one
    /// rebuilt from the row's id.
    func testRowsCarryTheFrameworksOwnLanguage() throws {
        let arabic = try XCTUnwrap(menu().first { $0.id == "ar-Arab" })
        XCTAssertEqual(arabic.language.maximalIdentifier, "ar-Arab-AE")
    }

    /// The pipeline records what the recognizer saw ("ar"), which is not how
    /// the framework spells it ("ar-Arab-AE") — the menu still has to match.
    func testDetectedIdentifiersMatchTheirRow() {
        XCTAssertEqual(TranslationCatalog.row(matching: "ar", in: menu())?.id, "ar-Arab")
        XCTAssertEqual(TranslationCatalog.row(matching: "zh-Hans", in: menu())?.id, "zh-Hans")
        XCTAssertNil(TranslationCatalog.row(matching: "sw", in: menu()))
    }
}

// MARK: - Which languages the user picked

final class EnabledLanguagesTests: XCTestCase {
    override func setUpWithError() throws {
        NoteTranslation.enabledLanguages = []
    }

    override func tearDownWithError() throws {
        NoteTranslation.enabledLanguages = []
    }

    /// The picked list is what Settings downloads and what detection is
    /// biased toward; it never decides whether a clip may be translated —
    /// `TranslationPipelineTests` holds that gate.
    func testThePickedListRoundTripsThroughDefaults() {
        XCTAssertEqual(NoteTranslation.enabledLanguages, [])
        NoteTranslation.enabledLanguages = ["ar-Arab", "ja-Jpan"]
        XCTAssertEqual(NoteTranslation.enabledLanguages, ["ar-Arab", "ja-Jpan"])
    }

    /// The two sides are spelled by different libraries: the recognizer says
    /// "ar", the framework's menu says "ar-Arab".
    func testPickedAndDetectedIdentifiersNeedNotMatchExactly() {
        XCTAssertTrue(TranslationCatalog.matches(selection: "ar-Arab", detected: "ar"))
        XCTAssertTrue(TranslationCatalog.matches(selection: "zh-Hans", detected: "zh-Hans"))
        // Script is only compared when both sides name one…
        XCTAssertTrue(TranslationCatalog.matches(selection: "zh-Hans", detected: "zh"))
        // …but Simplified and Traditional are not each other.
        XCTAssertFalse(TranslationCatalog.matches(selection: "zh-Hans", detected: "zh-Hant"))
        XCTAssertFalse(TranslationCatalog.matches(selection: "ar-Arab", detected: "fa"))
    }
}
