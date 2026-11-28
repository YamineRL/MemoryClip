import XCTest

@testable import MemoryClip

/// The note body made from copied HTML: Markdown in the shape Obsidian writes
/// when the same HTML is pasted into it.
final class HTMLMarkdownTests: XCTestCase {
    private func markdown(_ html: String) -> String? {
        HTMLMarkdown.markdown(fromHTML: Data(html.utf8))
    }

    // MARK: - A real copy

    /// What Chromium puts on the pasteboard for a selection in a chat app's
    /// answer: a charset meta and no `<html>` or `<body>`, utility classes on
    /// every element, the table inside a scrolling div.
    func testChatAnswerConvertsToTheMarkdownObsidianWouldPaste() {
        let html = """
        <meta charset='utf-8'><h2 class="text-xl font-bold">Setting up the cache</h2>
        <p class="whitespace-normal break-words">Call <code class="bg-text-200/5 rounded px-1">configure()</code> \
        before the   first request.</p>
        <div class="overflow-x-auto w-full"><table class="min-w-full">
          <thead><tr><th>Option</th><th>Default</th></tr></thead>
          <tbody>
            <tr><td><code>maxEntries</code></td><td><code>500</code></td></tr>
            <tr><td><code>ttl</code></td><td>One hour</td></tr>
          </tbody>
        </table></div>
        <ol class="list-decimal space-y-2">
          <li class="whitespace-normal">Read the <a href="https://example.com/docs/setup" target="_blank" \
        rel="noreferrer">setup guide</a>.</li>
          <li class="whitespace-normal">Run <code>swift build</code> and check the output.</li>
        </ol>
        """
        XCTAssertEqual(markdown(html), """
        ## Setting up the cache

        Call `configure()` before the first request.

        | Option | Default |
        | --- | --- |
        | `maxEntries` | `500` |
        | `ttl` | One hour |

        1. Read the [setup guide](https://example.com/docs/setup).
        2. Run `swift build` and check the output.
        """)
    }

    func testAFullDocumentRendersOnlyItsBody() {
        let html = """
        <html><head><title>Page</title><style>p { color: red }</style></head>
        <body><!--StartFragment--><p>Only this</p><script>alert(1)</script><!--EndFragment--></body></html>
        """
        XCTAssertEqual(markdown(html), "Only this")
    }

    // MARK: - Blocks

    func testHeadingsBecomeATXLines() {
        XCTAssertEqual(markdown("<h1>One</h1><h3>Three <em>it</em></h3><h6>Six</h6>"), """
        # One

        ### Three *it*

        ###### Six
        """)
    }

    func testParagraphsAreSeparatedByOneBlankLineAndBreaksAreNewlines() {
        XCTAssertEqual(markdown("<p>First<br>line two</p>\n\n<p>Second</p><div>Third</div>"), """
        First
        line two

        Second

        Third
        """)
    }

    func testRepeatedBreaksLeaveAtMostOneBlankLine() {
        XCTAssertEqual(markdown("<p><br>a<br><br><br><br>b<br></p>"), "a\n\nb")
    }

    func testUnclosedParagraphsCloseAtTheNextBlock() {
        XCTAssertEqual(markdown("<p>one<p>two<ul><li>three</ul>"), "one\n\ntwo\n\n- three")
    }

    func testPreservesCodeBlockWhitespaceAndLanguage() {
        let html = """
        <pre><code class="language-swift">let x = 1
            if x &gt; 0 {
                print("&lt;ok&gt;")
            }
        </code></pre>
        """
        XCTAssertEqual(markdown(html), """
        ```swift
        let x = 1
            if x > 0 {
                print("<ok>")
            }
        ```
        """)
    }

    func testCodeBlockFenceOutgrowsTheBackticksInside() {
        XCTAssertEqual(markdown("<pre>a\n```\nb</pre>"), "````\na\n```\nb\n````")
    }

    func testCodeBlockSkipsTheChromeAroundTheCodeElement() {
        // Chat apps put a language label and a copy button inside the <pre>.
        let html = """
        <pre><div><span>python</span><button>Copy code</button></div>\
        <div><code class="lang-python">print(1)
        print(2)</code></div></pre>
        """
        XCTAssertEqual(markdown(html), "```python\nprint(1)\nprint(2)\n```")
    }

    func testBlockquotePrefixesEveryLine() {
        XCTAssertEqual(markdown("<blockquote><p>One</p><p>Two<br>three</p></blockquote>"), """
        > One
        >
        > Two
        > three
        """)
    }

    func testHorizontalRule() {
        XCTAssertEqual(markdown("<p>Above</p><hr><p>Below</p>"), "Above\n\n---\n\nBelow")
    }

    // MARK: - Lists

    func testUnorderedListNestsByMarkerWidth() {
        let html = "<ul><li>a<ul><li>b<ol><li>c</li></ol></li></ul></li><li>d</li></ul>"
        XCTAssertEqual(markdown(html), "- a\n  - b\n    1. c\n- d")
    }

    func testOrderedListNumbersFromStart() {
        XCTAssertEqual(markdown("<ol start=\"9\"><li>nine</li><li>ten<ul><li>x</li></ul></li></ol>"), """
        9. nine
        10. ten
            - x
        """)
    }

    func testParagraphsInsideAListItemStayInTheItem() {
        let html = "<ul><li><p>First para</p><p>Second para</p></li><li><p>Next</p></li></ul>"
        XCTAssertEqual(markdown(html), "- First para\n  Second para\n- Next")
    }

    func testListNestedDirectlyInAListBelongsToThePreviousItem() {
        XCTAssertEqual(markdown("<ul><li>a</li><ul><li>b</li></ul></ul>"), "- a\n  - b")
    }

    func testUnclosedListItemsCloseAtTheNextItem() {
        XCTAssertEqual(markdown("<ul><li>one<li>two</ul>"), "- one\n- two")
    }

    func testTaskListCheckboxes() {
        let html = "<ul><li><input type=\"checkbox\" checked> done</li><li><input type=\"checkbox\"> todo</li></ul>"
        XCTAssertEqual(markdown(html), "- [x] done\n- [ ] todo")
    }

    func testCodeBlockInsideAListItemIsIndented() {
        XCTAssertEqual(markdown("<ol><li>Run:<pre><code>make\nmake test</code></pre></li></ol>"), """
        1. Run:
           ```
           make
           make test
           ```
        """)
    }

    // MARK: - Tables

    func testTableWithoutTheadUsesTheFirstRowAsHeader() {
        XCTAssertEqual(markdown("<table><tr><td>a</td><td>b</td></tr><tr><td>1</td><td>2</td></tr></table>"), """
        | a | b |
        | --- | --- |
        | 1 | 2 |
        """)
    }

    func testTableCellsEscapePipesAndFlattenLines() {
        let html = "<table><tr><th>k</th><th>v</th></tr><tr><td>a | b</td><td><p>one</p><p>two<br>three</p></td></tr></table>"
        XCTAssertEqual(markdown(html), """
        | k | v |
        | --- | --- |
        | a \\| b | one two three |
        """)
    }

    func testShortRowsArePaddedToTheWidestRow() {
        let html = "<table><tr><th colspan=\"2\">wide</th></tr><tr><td>a</td><td>b</td><td>c</td></tr></table>"
        XCTAssertEqual(markdown(html), """
        | wide |  |  |
        | --- | --- | --- |
        | a | b | c |
        """)
    }

    func testUnclosedTableCellsAndRows() {
        XCTAssertEqual(markdown("<table><tr><td>a<td>b<tr><td>c<td>d</table>"), """
        | a | b |
        | --- | --- |
        | c | d |
        """)
    }

    // MARK: - Inline

    func testEmphasis() {
        XCTAssertEqual(
            markdown("<p><strong>bold</strong> <b>b</b> <em>em</em> <i>i</i> <del>gone</del> <s>s</s></p>"),
            "**bold** **b** *em* *i* ~~gone~~ ~~s~~"
        )
    }

    func testEmphasisMovesSpacesOutsideItsDelimiters() {
        XCTAssertEqual(markdown("<p>a<strong> bold </strong>b</p>"), "a **bold** b")
    }

    func testNestedSameEmphasisIsNotDoubled() {
        XCTAssertEqual(markdown("<p><b>a <strong>b</strong></b></p>"), "**a b**")
    }

    func testEmptyEmphasisLeavesNoDelimiters() {
        XCTAssertEqual(markdown("<p>a<b> </b>b<em></em></p>"), "a b")
    }

    func testGoogleDocsNonBoldWrapperIsNotBold() {
        let html = "<b style=\"font-weight:normal;\" id=\"docs-internal-guid-1\"><span>plain</span></b>"
        XCTAssertEqual(markdown(html), "plain")
    }

    func testAWrapperAroundBlocksIsTransparent() {
        let html = "<b style=\"font-weight:normal;\"><p>one</p><ul><li>two</li></ul></b>"
        XCTAssertEqual(markdown(html), "one\n\n- two")
    }

    func testInlineCode() {
        XCTAssertEqual(markdown("<p>Use <code>git  status</code> now</p>"), "Use `git status` now")
    }

    func testInlineCodeWithBackticksUsesALongerFence() {
        XCTAssertEqual(markdown("<p><code>a`b</code> <code>`x`</code></p>"), "``a`b`` `` `x` ``")
    }

    func testLinks() {
        XCTAssertEqual(
            markdown("<p><a href=\"https://a.example/x?y=1&amp;z=2\">the <b>docs</b></a></p>"),
            "[the **docs**](https://a.example/x?y=1&z=2)"
        )
    }

    func testLinkWhoseTextIsItsURLBecomesAnAutolink() {
        XCTAssertEqual(
            markdown("<p>See <a href=\"https://example.com\">https://example.com</a>.</p>"),
            "See <https://example.com>."
        )
        XCTAssertEqual(
            markdown("<p><a href=\"mailto:me@example.com\">me@example.com</a></p>"),
            "<mailto:me@example.com>"
        )
    }

    func testLinkWithoutHrefIsItsText() {
        XCTAssertEqual(markdown("<p><a name=\"x\">anchor</a> <a href=\"javascript:void(0)\">js</a></p>"), "anchor js")
    }

    func testLinkDestinationsAreKeptParseable() {
        XCTAssertEqual(
            markdown("<p><a href=\"https://e.example/a b(c\">x</a> <a href=\"https://e.example/F_(g)\">y</a></p>"),
            "[x](https://e.example/a%20b%28c) [y](https://e.example/F_(g))"
        )
    }

    func testImages() {
        XCTAssertEqual(
            markdown("<p><img src=\"https://e.example/cat.png\" alt=\"A cat\"> <img alt=\"no source\"></p>"),
            "![A cat](https://e.example/cat.png)"
        )
    }

    // MARK: - Text

    func testWhitespaceCollapsesOutsidePre() {
        XCTAssertEqual(markdown("<p>\n  lots   of\t\tspace\n  </p>"), "lots of space")
    }

    func testEntitiesAndNonBreakingSpacesAreDecoded() {
        XCTAssertEqual(
            markdown("<p>caf&eacute; &mdash; &#x1F600; &#169; &quot;q&quot; a&nbsp;b &unknown; AT&T</p>"),
            "café \u{2014} 😀 © \"q\" a b &unknown; AT&T"
        )
    }

    func testUTF8WithoutACharsetDeclaration() {
        XCTAssertEqual(markdown("<p>naïve 日本語 \u{2014} ok</p>"), "naïve 日本語 \u{2014} ok")
    }

    func testByteOrderMarkIsIgnored() {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("<p>bom</p>".utf8)
        XCTAssertEqual(HTMLMarkdown.markdown(fromHTML: data), "bom")
    }

    func testUnknownTagsRenderTheirChildren() {
        XCTAssertEqual(markdown("<custom-card><x-title>Hi</x-title> <span>there</span></custom-card>"), "Hi there")
    }

    func testTextWithoutTagsIsKept() {
        XCTAssertEqual(markdown("just text"), "just text")
    }

    func testLiteralAngleBracketsAreText() {
        XCTAssertEqual(markdown("<p>1 < 2 and 3 <> 4</p>"), "1 < 2 and 3 <> 4")
    }

    func testAttributesWithAngleBracketsInQuotes() {
        XCTAssertEqual(markdown("<p title=\"a > b\">kept</p>"), "kept")
    }

    func testDeepNestingAndLargeInputStayCheap() {
        let deep = String(repeating: "<div><span>", count: 20000) + "bottom"
        XCTAssertEqual(markdown(deep), "bottom")

        let row = "<p>Some <b>bold</b> text with <a href=\"https://e.example\">a link</a> and <code>code</code>.</p>\n"
        let large = String(repeating: row, count: 1_000_000 / row.utf8.count)
        let started = Date()
        let result = markdown(large)
        XCTAssertEqual(result?.hasPrefix("Some **bold** text with [a link](https://e.example) and `code`."), true)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "a pasteboard-sized payload")
    }

    // MARK: - Nothing to render

    func testEmptyOrMalformedInputIsNil() {
        XCTAssertNil(HTMLMarkdown.markdown(fromHTML: Data()))
        XCTAssertNil(HTMLMarkdown.markdown(fromHTML: Data([0xFF, 0xC3, 0x28])), "not UTF-8")
        XCTAssertNil(markdown("   \n\t "))
        XCTAssertNil(markdown("<div><span></span><p> </p></div>"))
        XCTAssertNil(markdown("<script>document.write('x')</script><style>p{}</style>"))
        XCTAssertNil(markdown("<!-- only a comment -->"))
        XCTAssertNil(markdown("<div class=\"unterminated"))
        XCTAssertNil(markdown("<meta charset='utf-8'><br><br>"))
    }
}
