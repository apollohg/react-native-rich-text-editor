import CoreText
import XCTest

extension RenderBridgeTests {

    func testTextStyleColorOverridesLinkAndCodeAndRestoresTheme() throws {
        let explicit = "#12345680"
        let href = "https://example.com"
        let themes: [EditorTheme?] = [nil, EditorTheme(dictionary: [
            "version": 1, "styles": ["link": ["color": "#ff0000ff"], "inlineCode": ["color": "#00ff00ff"]]
        ])]
        for theme in themes {
            let otherMarks: [Any] = [["type": "link", "href": href], "code", "bold", "strike"]
            let baseline = RenderBridge.attributesForMarks(otherMarks, baseFont: baseFont, textColor: textColor, theme: theme)
            for color in [explicit, "#00000000"] {
                let colorMark: [String: Any] = ["type": "textStyle", "color": color]
                for marks in [[colorMark] + otherMarks, otherMarks + [colorMark]] {
                    let attrs = RenderBridge.attributesForMarks(marks, baseFont: baseFont, textColor: textColor, theme: theme)
                    XCTAssertEqual(attrs[.foregroundColor] as? UIColor, EditorTheme.color(from: color))
                    XCTAssertEqual(attrs[RenderBridgeAttributes.linkHref] as? String, href)
                    XCTAssertEqual(attrs[.font] as? UIFont, baseline[.font] as? UIFont)
                    XCTAssertEqual(attrs[.strikethroughStyle] as? Int, baseline[.strikethroughStyle] as? Int)
                }
            }
            let reset = RenderBridge.attributesForMarks(otherMarks + [["type": "textStyle", "color": NSNull()]], baseFont: baseFont, textColor: textColor, theme: theme)
            XCTAssertEqual(reset[.foregroundColor] as? UIColor, baseline[.foregroundColor] as? UIColor)
        }
    }

    func testColorAndHighlightMarksPaintTheirAttributeColors() throws {
        let color = "#12345680"
        let highlight = "#ff00ffff"
        for (name, theme) in markAppearanceThemes {
            for mark: [String: Any] in [["type": "textColor", "color": color], ["type": "color", "textColor": color], ["type": "foregroundColor", "color": color]] {
                let attrs = RenderBridge.attributesForMarks([mark], baseFont: baseFont, textColor: textColor, theme: theme)
                XCTAssertEqual(attrs[.foregroundColor] as? UIColor, EditorTheme.color(from: color), "\(name): \(mark)")
            }
            for mark: [String: Any] in [["type": "highlight", "color": highlight], ["type": "backgroundColor", "backgroundColor": highlight]] {
                let attrs = RenderBridge.attributesForMarks([mark], baseFont: baseFont, textColor: textColor, theme: theme)
                let plain = RenderBridge.attributesForMarks(["bold"], baseFont: baseFont, textColor: textColor, theme: theme)
                XCTAssertEqual(attrs[.backgroundColor] as? UIColor, EditorTheme.color(from: highlight), "\(name): \(mark)")
                XCTAssertEqual(attrs[.foregroundColor] as? UIColor, plain[.foregroundColor] as? UIColor, "\(name): \(mark) leaves the foreground alone")
            }
        }
    }

    func testHighlightWithoutColorPaintsTheDefaultOrStyleSheetHighlight() throws {
        let defaultHighlight = EditorTheme.color(from: "#ffff00ff")
        for (name, theme) in markAppearanceThemes {
            for mark: Any in ["highlight", ["type": "highlight", "color": NSNull()]] {
                let attrs = RenderBridge.attributesForMarks([mark], baseFont: baseFont, textColor: textColor, theme: theme)
                XCTAssertEqual(attrs[.backgroundColor] as? UIColor, defaultHighlight, "\(name): \(mark)")
            }
        }
        let styled = EditorTheme(dictionary: ["version": 1, "styles": ["highlight": ["backgroundColor": "#ff00ffff", "color": "#12345680"]]])
        let bare = RenderBridge.attributesForMarks(["highlight"], baseFont: baseFont, textColor: textColor, theme: styled)
        XCTAssertEqual(bare[.backgroundColor] as? UIColor, EditorTheme.color(from: "#ff00ffff"), "stylesheet highlight background")
        XCTAssertEqual(bare[.foregroundColor] as? UIColor, EditorTheme.color(from: "#12345680"), "stylesheet highlight foreground")
        let explicit = RenderBridge.attributesForMarks([["type": "highlight", "color": "#00ff00ff"]], baseFont: baseFont, textColor: textColor, theme: styled)
        XCTAssertEqual(explicit[.backgroundColor] as? UIColor, EditorTheme.color(from: "#00ff00ff"), "the mark color beats the stylesheet")
    }

    func testSuperscriptAndSubscriptShrinkTextAndShiftItsBaseline() throws {
        for (name, theme) in markAppearanceThemes {
            let plain = RenderBridge.attributesForMarks(["bold"], baseFont: baseFont, textColor: textColor, theme: theme)
            let plainSize = try XCTUnwrap(plain[.font] as? UIFont).pointSize
            XCTAssertNil(plain[.baselineOffset], "\(name): plain baseline")
            var offsets: [String: CGFloat] = [:]
            for mark in ["superscript", "subscript"] {
                let attrs = RenderBridge.attributesForMarks([mark], baseFont: baseFont, textColor: textColor, theme: theme)
                let font = try XCTUnwrap(attrs[.font] as? UIFont, "\(name): \(mark) font")
                XCTAssertEqual(font.pointSize, plainSize * 0.75, accuracy: 0.01, "\(name): \(mark) size is three quarters of \(plainSize)")
                offsets[mark] = try XCTUnwrap(attrs[.baselineOffset] as? CGFloat, "\(name): \(mark) baseline offset")
            }
            XCTAssertGreaterThan(offsets["superscript"] ?? 0, 0, "\(name): superscript rises")
            XCTAssertLessThan(offsets["subscript"] ?? 0, 0, "\(name): subscript drops")
        }
    }

    private var markAppearanceThemes: [(String, EditorTheme?)] {
        [("legacy", nil), ("stylesheet", EditorTheme(dictionary: ["version": 1, "styles": ["paragraph": ["color": "#008000ff"]]]))]
    }

    func testTextStyleColorSurvivesTableCellElementConversion() throws {
        let color = "#12345680"
        let elements: [FfiViewerElement] = [
            .blockStart(nodeType: "paragraph", language: nil, depth: 0, listContextJson: nil, textAlign: nil, isContainer: false),
            .textRun(text: "cell", marks: [FfiViewerMark(markType: "textStyle", attrsJson: "{\"color\":\"\(color)\"}")]),
            .blockEnd
        ]
        let input = try XCTUnwrap(RenderBridge.inputElements(elements, voidElementIndices: [], cellDocStart: 0))
        let rendered = RenderBridge.renderElements(fromArray: input, baseFont: baseFont, textColor: textColor)
        XCTAssertEqual(rendered.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, EditorTheme.color(from: color))
    }
    /// A single paragraph with unstyled text should produce the text with base font.
    func testRender_plainParagraph() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "Hello, world!", "marks": []},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        XCTAssertEqual(
            result.string, "Hello, world!",
            "Plain paragraph should render as the text content"
        )

        // Verify the font is the base font.
        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let font = attrs[.font] as? UIFont
        XCTAssertNotNil(font, "Should have a font attribute")
        XCTAssertEqual(
            font?.pointSize, baseFont.pointSize,
            "Font size should match base font"
        )
    }

    func testRender_leadingTopLevelChildMetadataCoversWholeEmoji() {
        let blocks: [[[String: Any]]] = [[
            ["type": "blockStart", "nodeType": "paragraph", "depth": 0],
            ["type": "textRun", "text": "😀", "marks": []],
            ["type": "blockEnd"]
        ]]

        let result = RenderBridge.renderBlocks(
            fromArray: blocks as [[NSDictionary]],
            baseFont: baseFont,
            textColor: textColor
        )
        let firstComposedRange = (result.string as NSString)
            .rangeOfComposedCharacterSequence(at: 0)
        var effectiveRange = NSRange(location: NSNotFound, length: 0)
        let value = result.attribute(
            RenderBridgeAttributes.topLevelChildIndex,
            at: 0,
            longestEffectiveRange: &effectiveRange,
            in: NSRange(location: 0, length: result.length)
        ) as? NSNumber

        XCTAssertEqual(result.string, "😀")
        XCTAssertGreaterThan(firstComposedRange.length, 1, "test must cover a surrogate-pair emoji")
        XCTAssertEqual(value?.intValue, 0)
        XCTAssertEqual(
            effectiveRange,
            firstComposedRange,
            "top-level metadata must not split a leading emoji surrogate pair into separate attribute runs"
        )
    }

    /// Bold mark should produce a font with the bold trait.
    func testRender_boldText() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "bold text", "marks": ["bold"]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        XCTAssertEqual(result.string, "bold text")

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let font = attrs[.font] as? UIFont
        XCTAssertNotNil(font, "Should have a font attribute")
        XCTAssertTrue(
            font?.fontDescriptor.symbolicTraits.contains(.traitBold) ?? false,
            "Font should have bold trait. Got font: \(String(describing: font))"
        )
    }

    func testRender_italicText() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "italic text", "marks": ["italic"]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        XCTAssertEqual(result.string, "italic text")

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let font = attrs[.font] as? UIFont
        XCTAssertNotNil(font, "Should have a font attribute")
        XCTAssertTrue(
            font?.fontDescriptor.symbolicTraits.contains(.traitItalic) ?? false,
            "Font should have italic trait. Got font: \(String(describing: font))"
        )
    }

    func testRender_boldItalic() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "bold italic", "marks": ["bold", "italic"]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let font = attrs[.font] as? UIFont
        XCTAssertNotNil(font, "Should have a font attribute")

        let traits = font?.fontDescriptor.symbolicTraits ?? []
        XCTAssertTrue(
            traits.contains(.traitBold),
            "Font should have bold trait. Traits: \(traits)"
        )
        XCTAssertTrue(
            traits.contains(.traitItalic),
            "Font should have italic trait. Traits: \(traits)"
        )
    }

    func testRender_underline() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "underlined", "marks": ["underline"]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let underline = attrs[.underlineStyle] as? Int
        XCTAssertNotNil(underline, "Should have underline style attribute")
        XCTAssertEqual(
            underline, NSUnderlineStyle.single.rawValue,
            "Underline should be single. Got: \(String(describing: underline))"
        )
    }

    func testRender_strikethrough() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "struck", "marks": ["strike"]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let strikethrough = attrs[.strikethroughStyle] as? Int
        XCTAssertNotNil(strikethrough, "Should have strikethrough style attribute")
        XCTAssertEqual(
            strikethrough, NSUnderlineStyle.single.rawValue,
            "Strikethrough should be single. Got: \(String(describing: strikethrough))"
        )
    }

    func testRender_linkMarkObjectAppliesVisualLinkStylingWithoutInteractiveAttribute() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "OpenAI", "marks": [{"type": "link", "href": "https://openai.com"}]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(
            attrs[.underlineStyle] as? Int,
            NSUnderlineStyle.single.rawValue
        )
        XCTAssertEqual(attrs[.foregroundColor] as? UIColor, UIColor.systemBlue)
        XCTAssertNil(attrs[.link])
        XCTAssertEqual(
            attrs[RenderBridgeAttributes.linkHref] as? String,
            "https://openai.com"
        )
    }

    func testRender_linkMarkUsesThemeOverrides() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "OpenAI", "marks": [{"type": "link", "href": "https://openai.com"}]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor,
            theme: EditorTheme(dictionary: [
                "links": [
                    "color": "#445566",
                    "backgroundColor": "#eef6ff",
                    "fontSize": 18,
                    "fontWeight": "700",
                    "fontStyle": "italic",
                    "underline": false
                ]
            ])
        )

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let font = attrs[.font] as? UIFont
        XCTAssertEqual(attrs[.foregroundColor] as? UIColor, EditorTheme.color(from: "#445566"))
        XCTAssertEqual(attrs[.backgroundColor] as? UIColor, EditorTheme.color(from: "#eef6ff"))
        XCTAssertNil(attrs[.underlineStyle])
        XCTAssertEqual(font?.pointSize, 18)
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true)
        XCTAssertEqual(
            attrs[RenderBridgeAttributes.linkHref] as? String,
            "https://openai.com"
        )
    }

    func testRenderBlocks_withLeadingSeparatorDoesNotDuplicateTopLevelChildIndexOnContent() {
        let blocks: [[[String: Any]]] = [[
            ["type": "blockStart", "nodeType": "paragraph", "depth": 0],
            ["type": "textRun", "text": "Hello", "marks": []],
            ["type": "blockEnd"]
        ]]

        let result = RenderBridge.renderBlocks(
            fromArray: blocks as [[NSDictionary]],
            startIndex: 3,
            includeLeadingInterBlockSeparator: true,
            baseFont: baseFont,
            textColor: textColor
        )

        XCTAssertEqual(result.string, "\nHello")
        XCTAssertEqual(
            (result.attribute(RenderBridgeAttributes.topLevelChildIndex, at: 0, effectiveRange: nil)
                as? NSNumber)?.intValue,
            3
        )
        XCTAssertNil(
            result.attribute(RenderBridgeAttributes.topLevelChildIndex, at: 1, effectiveRange: nil),
            "Leading content should not duplicate the separator's top-level child index"
        )
    }

    func testRender_codeInline() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
            {"type": "textRun", "text": "code", "marks": ["code"]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: baseFont,
            textColor: textColor
        )

        let attrs = result.attributes(at: 0, effectiveRange: nil)
        let font = attrs[.font] as? UIFont
        XCTAssertNotNil(font, "Should have a font attribute")
        XCTAssertTrue(
            font?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) ?? false,
            "Code mark should produce monospace font. Got font: \(String(describing: font))"
        )
    }

    /// Inline code must retain every requested emphasis trait through the same
    /// monospace resolver used by prepared viewer runs.
    func testRender_inlineCodeMatchesViewerForBoldAndItalicCombinations() {
        struct MarkCase {
            let name: String
            let marks: [Any]
            let traits: UIFontDescriptor.SymbolicTraits
        }
        let cases: [MarkCase] = [
            MarkCase(name: "bold", marks: ["code", "bold"], traits: [.traitBold]),
            MarkCase(name: "italic", marks: ["code", "italic"], traits: [.traitItalic]),
            MarkCase(name: "bold italic", marks: ["code", "bold", "italic"], traits: [.traitBold, .traitItalic])
        ]
        let viewer = ViewerFontEnvironment(notificationCenter: .default)

        for fixture in cases {
            let editor = RenderBridge.attributesForMarks(
                fixture.marks,
                baseFont: baseFont,
                textColor: textColor
            )[.font] as? UIFont
            let preparedViewer = viewer.resolveFont(
                family: "monospace",
                size: baseFont.pointSize,
                fallback: baseFont,
                additionalTraits: fixture.traits,
                semanticGeneration: "inline-code-parity-\(fixture.name)"
            )

            XCTAssertNotNil(editor, "\(fixture.name) inline code should resolve a font")
            XCTAssertTrue(editor!.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
            XCTAssertTrue(
                ViewerFontEnvironment.satisfiesRequestedEmphasis(editor!, requestedTraits: fixture.traits),
                "editor inline code must retain \(fixture.name) emphasis"
            )
            XCTAssertTrue(
                ViewerFontEnvironment.satisfiesRequestedEmphasis(preparedViewer, requestedTraits: fixture.traits),
                "prepared viewer inline code must retain \(fixture.name) emphasis"
            )
            XCTAssertEqual(
                editor!.fontDescriptor.symbolicTraits.intersection([.traitBold, .traitItalic]),
                preparedViewer.fontDescriptor.symbolicTraits.intersection([.traitBold, .traitItalic]),
                "editor and prepared viewer must agree for \(fixture.name) inline code"
            )
        }
    }

    func testRender_inlineCodePreservesTraitsWithThemedCustomLinkFamily() {
        let theme = EditorTheme(dictionary: [
            "links": ["fontFamily": "AppleColorEmoji"]
        ])
        let requested: UIFontDescriptor.SymbolicTraits = [.traitBold, .traitItalic]
        let font = RenderBridge.attributesForMarks(
            ["link", "code", "bold", "italic"],
            baseFont: baseFont,
            textColor: textColor,
            theme: theme
        )[.font] as? UIFont

        XCTAssertNotNil(font)
        XCTAssertTrue(font!.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        XCTAssertTrue(ViewerFontEnvironment.satisfiesRequestedEmphasis(font!, requestedTraits: requested))
        XCTAssertNotEqual(font!.familyName, UIFont(name: "AppleColorEmoji", size: 17)!.familyName)
    }

    /// A code block with no marks and no theme override must still render as
    /// regular-weight monospace (baseline behavior, must not regress).
    func testRender_codeBlock_plainTextIsRegularMonospace() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "codeBlock", "depth": 0},
            {"type": "textRun", "text": "let x", "marks": []},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(fromJSON: json, baseFont: baseFont, textColor: textColor)

        let font = result.attributes(at: 0, effectiveRange: nil)[.font] as? UIFont
        XCTAssertNotNil(font)
        XCTAssertTrue(
            font!.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
                || font!.fontName.lowercased().contains("mono"),
            "Plain code block text should be monospaced. Got font: \(font!.fontName)"
        )
        XCTAssertFalse(
            font!.fontDescriptor.symbolicTraits.contains(.traitBold),
            "Plain code block text must not be bold. Got font: \(font!.fontName)"
        )
    }

    /// Bold marks inside a code block must survive the monospace substitution
    /// (parity with Android, which layers StyleSpan(BOLD) over the monospace
    /// typeface).
    func testRender_codeBlock_preservesBoldTrait() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "codeBlock", "depth": 0},
            {"type": "textRun", "text": "let x", "marks": [{"type": "bold"}]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(fromJSON: json, baseFont: baseFont, textColor: textColor)

        let font = result.attributes(at: 0, effectiveRange: nil)[.font] as? UIFont
        XCTAssertNotNil(font)
        XCTAssertTrue(
            font!.fontDescriptor.symbolicTraits.contains(.traitBold),
            "Bold trait must survive in code blocks; got \(font!.fontName)"
        )
        XCTAssertTrue(
            font!.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
                || font!.fontName.lowercased().contains("mono"),
            "Code block text should still be monospaced"
        )
    }

    /// Combined bold+italic marks inside a code block must not silently lose
    /// BOTH traits when the mono family lacks a bold-italic face. Bold must
    /// always survive; italic survives whenever the resolved face supports
    /// layering it on top of bold. This uses the system-default mono
    /// substitution path (no theme font family override) so both traits are
    /// expected to survive deterministically.
    func testRender_codeBlock_preservesBoldAndItalicTraits() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "codeBlock", "depth": 0},
            {"type": "textRun", "text": "let x", "marks": [{"type": "bold"}, {"type": "italic"}]},
            {"type": "blockEnd"}
        ]
        """
        let result = RenderBridge.renderElements(fromJSON: json, baseFont: baseFont, textColor: textColor)

        let font = result.attributes(at: 0, effectiveRange: nil)[.font] as? UIFont
        XCTAssertNotNil(font)
        XCTAssertTrue(
            font!.fontDescriptor.symbolicTraits.contains(.traitBold),
            "Bold trait must always survive in code blocks, even combined with italic; got \(font!.fontName)"
        )
        XCTAssertTrue(
            font!.fontDescriptor.symbolicTraits.contains(.traitItalic),
            "Italic trait should survive alongside bold on the system-default monospace path; got \(font!.fontName)"
        )
        XCTAssertTrue(
            font!.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
                || font!.fontName.lowercased().contains("mono"),
            "Code block text should still be monospaced"
        )
    }

}
