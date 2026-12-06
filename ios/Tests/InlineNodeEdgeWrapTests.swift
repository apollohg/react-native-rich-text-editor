import CoreText
import UIKit
import XCTest

final class InlineNodeEdgeWrapTests: XCTestCase {
    static let startEdge = "\u{FFFC}\u{2060}"
    static let endEdge = "\u{2060}\u{FFFC}"

    private static let edgeWidth: CGFloat = 4
    private static let fontSize: CGFloat = 17
    private static let geometryTolerance: CGFloat = 0.5
    private static let unboundedExtent: CGFloat = 10_000
    private static let wordSeparator = " "
    private static let leadingText = "aaaa" + wordSeparator
    private static let trailingText = wordSeparator + "bbbb"
    private static let firstNodeWord = "xxxx"
    private static let wrappingNodeText = firstNodeWord + wordSeparator + lastNodeWord
    private static let unbreakableCharacter = "x"
    private static let unbreakableNodeLength = 60
    private static let unbreakableNodeText = String(repeating: unbreakableCharacter, count: unbreakableNodeLength)
    private static let unbreakableCharactersPerLine = 20
    private static let startEdgeMarker = "«"
    private static let endEdgeMarker = "»"
    private static let startEdgeName = "start"
    private static let endEdgeName = "end"
    private static let twoCharacterNodeText = "xy"
    private static let embeddingPrefix = "ab"
    private static let embeddingSuffix = "cd"
    private static let hebrewLeadingText = "\u{05D0}\u{05D0}\u{05D0}\u{05D0}" + wordSeparator
    private static let hebrewTrailingText = wordSeparator + "\u{05D1}\u{05D1}\u{05D1}\u{05D1}"
    private static let hebrewLastNodeWord = "\u{05E2}\u{05D5}\u{05DC}\u{05DD}"
    private static let hebrewNodeText = "\u{05E9}\u{05DC}\u{05D5}\u{05DD}" + wordSeparator + hebrewLastNodeWord
    private static let wrappingWindowWidths: [CGFloat] = [36.02, 38.5]
    private static let unbreakableWindowWidths: [CGFloat] = [513.02, 516.77]
    private static let twoCharacterWindowWidths: [CGFloat] = [24.02, 25.27]
    private static let overflowTolerance: CGFloat = 0.01
    private static let sweepStep: CGFloat = 0.25
    private static let sweepWidestCharacter = "W"
    private static let sweepEdgesBeyondFullWidth: CGFloat = 3
    private static let liveEditorHeight: CGFloat = 400
    private static let separationFreeWidth: CGFloat = 60
    private static let paragraphIndent: CGFloat = 12
    private static let wideEdgeWidth: CGFloat = 12
    private static let windowEntryMargin: CGFloat = 0.02
    private static let twoLineNodeText = String(repeating: unbreakableCharacter, count: 2 * unbreakableCharactersPerLine - 1)
    private static let hardBreakOffsetInNodeText = 3
    private static let lastNodeWord = "yyyy"
    private static let paragraphSeparator = "\n"
    private static let documentParagraphCount = 3
    private static let documentLeadingParagraph = embeddingPrefix + paragraphSeparator
    private static let documentTrailingParagraph = embeddingSuffix
    private static let lineAddingTrailingText = wordSeparator + "bbb"
    private static let latencyWords = ["lorem", "ipsum", "dolor", "sit", "amet", "consectetur", "adipiscing", "elit"]
    private static let latencyWordsPerParagraph = 50
    private static let latencyParagraphCount = 40
    private static let latencyInsertionCount = 200
    private static let latencyRounds = 4
    private static let latencyTypedText = "lorem ipsum "
    private static let latencyViewportHeight: CGFloat = 844
    private static let latencyNodeCharacterCount = 40
    private static let latencyMedianTolerance = 0.10
    private static let layoutCostWarmUpCount = 5
    private static let layoutCostSampleCount = 100
    private static let layoutCostMedianTolerance = 0.05
    private static let millisecondsPerSecond = 1_000.0
    private static let nanosecondsPerSecond = 1_000_000_000.0

    private static let wrappingFixture = Fixture(name: "wrapping", before: leadingText, text: wrappingNodeText, after: trailingText)
    private static let unbreakableFixture = Fixture(name: "unbreakable60", before: leadingText, text: unbreakableNodeText, after: trailingText)
    private static let twoCharacterFixture = Fixture(name: "xyAlone", before: "", text: twoCharacterNodeText, after: "")
    private static let embeddedFixture = Fixture(name: "abXYcd", before: embeddingPrefix, text: twoCharacterNodeText, after: embeddingSuffix)
    private static let oneCharacterFixture = Fixture(name: "xAlone", before: "", text: unbreakableCharacter, after: "")
    private static let emptyFixture = Fixture(name: "empty", before: "", text: "", after: "")
    private static let hebrewFixture = Fixture(name: "hebrew", before: hebrewLeadingText, text: hebrewNodeText, after: hebrewTrailingText)
    private static let paragraphStartFixture = Fixture(name: "paragraphStart", before: "", text: lastNodeWord, after: trailingText + paragraphSeparator)
    private static let twoLineFixture = Fixture(name: "twoLine", before: leadingText, text: twoLineNodeText, after: trailingText)
    private static let lineAddingFixture = Fixture(
        name: "lineAdding",
        before: "",
        text: lastNodeWord,
        after: lineAddingTrailingText + paragraphSeparator
    )
    private static let sweepFixtures = [
        wrappingFixture, unbreakableFixture, twoCharacterFixture, embeddedFixture, oneCharacterFixture, emptyFixture
    ]

    private enum Stack: String, CaseIterable {
        case textKit
        case coreText
    }

    private struct Fixture {
        let name: String
        let before: String
        let text: String
        let after: String
    }

    private struct Chip {
        let string: NSAttributedString
        let startEdge: NSRange
        let text: NSRange
        let endEdge: NSRange
    }

    private struct ChipLayout {
        let lines: [NSRange]
        let overflow: CGFloat
    }

    private struct LinePlacement {
        let name: String
        let fixture: Fixture
        let style: NSParagraphStyle
        let width: CGFloat
        let anchor: (CGRect) -> CGFloat
        let expected: CGFloat
    }

    private struct LatencySummary {
        let median: Double
        let p95: Double
    }

    private enum TypingScenario: String, CaseIterable {
        case engineWithoutNodes = "engine typing, no nodes"
        case textStorageWithoutNodes = "text storage typing, no nodes"
        case textStorageWithNodeInWindow = "text storage typing, node in the window"

        var hasNode: Bool { self == .textStorageWithNodeInWindow }
    }

    private struct TextKitLayout {
        let storage: NSTextStorage
        let manager: EditorLayoutManager
    }

    func testStartEdgeStaysWithFirstNodeCharacter() {
        let width = measuredWidth(Self.leadingText) + Self.edgeWidth + measuredWidth(Self.firstNodeWord) / 2
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: "", edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: width, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: width)
            let firstTextLine = lines.first { NSLocationInRange(chip.text.location, $0) }
            XCTAssertNotNil(firstTextLine, context)
            XCTAssertEqual(firstTextLine.map { NSIntersectionRange($0, chip.startEdge) }, chip.startEdge, context)
            XCTAssertGreaterThan(lines.count, 1, "The width must force a wrap near the start edge. \(context)")
        }
    }

    func testEndEdgeStaysWithLastNodeCharacter() {
        let width = measuredWidth(Self.leadingText) + Self.edgeWidth + measuredWidth(Self.wrappingNodeText) + Self.edgeWidth / 2
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: width, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: width)
            let lastTextLine = lines.first { NSLocationInRange(NSMaxRange(chip.text) - 1, $0) }
            XCTAssertNotNil(lastTextLine, context)
            XCTAssertEqual(lastTextLine.map { NSIntersectionRange($0, chip.endEdge) }, chip.endEdge, context)
        }
    }

    func testWrapIsAllowedBeforeStartEdgeAndAfterEndEdge() {
        let beforeStartWidth = measuredWidth(Self.leadingText) + Self.edgeWidth / 2
        let afterEndWidth = measuredWidth(Self.leadingText) + measuredWidth(Self.wrappingNodeText) + Self.edgeWidth * 2 + Self.edgeWidth / 2
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let narrow = lines(chip, width: beforeStartWidth, stack: stack)
            let narrowContext = describe(narrow, in: chip, stack: stack, width: beforeStartWidth)
            XCTAssertGreaterThan(narrow.count, 1, narrowContext)
            XCTAssertEqual(narrow.dropFirst().first?.location, chip.startEdge.location, narrowContext)

            let wide = lines(chip, width: afterEndWidth, stack: stack)
            let wideContext = describe(wide, in: chip, stack: stack, width: afterEndWidth)
            let firstTrailingWordCharacter = NSMaxRange(chip.endEdge) + (Self.wordSeparator as NSString).length
            XCTAssertGreaterThan(wide.count, 1, wideContext)
            XCTAssertEqual(wide.dropFirst().first?.location, firstTrailingWordCharacter, wideContext)
        }
    }

    func testEdgeAdvancesExactlyItsWidthAndAddsNoHeight() {
        let plain = Self.leadingText + Self.wrappingNodeText + Self.trailingText
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: Self.unboundedExtent, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: Self.unboundedExtent)
            XCTAssertEqual(lines.count, 1, context)
            let startAdvance = horizontalOffset(at: chip.text.location, in: chip.string, stack: stack)
                - horizontalOffset(at: chip.startEdge.location, in: chip.string, stack: stack)
            let endAdvance = horizontalOffset(at: NSMaxRange(chip.endEdge), in: chip.string, stack: stack)
                - horizontalOffset(at: chip.endEdge.location, in: chip.string, stack: stack)
            XCTAssertEqual(startAdvance, Self.edgeWidth, accuracy: Self.geometryTolerance, "start edge advance. \(context)")
            XCTAssertEqual(endAdvance, Self.edgeWidth, accuracy: Self.geometryTolerance, "end edge advance. \(context)")
            let plainHeight = lineHeight(of: NSAttributedString(string: plain, attributes: [.font: font]), stack: stack)
            XCTAssertEqual(lineHeight(of: chip.string, stack: stack), plainHeight, accuracy: Self.geometryTolerance, "line height. \(context)")
        }
    }

    func testUnbreakableNodeTextWiderThanTheLineKeepsEdgesAttached() {
        let width = measuredWidth(String(repeating: Self.unbreakableCharacter, count: Self.unbreakableCharactersPerLine))
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.unbreakableNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: width, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: width)
            let firstTextLine = lines.first { NSLocationInRange(chip.text.location, $0) }
            let lastTextLine = lines.first { NSLocationInRange(NSMaxRange(chip.text) - 1, $0) }
            XCTAssertEqual(firstTextLine.map { NSIntersectionRange($0, chip.startEdge) }, chip.startEdge, context)
            XCTAssertEqual(lastTextLine.map { NSIntersectionRange($0, chip.endEdge) }, chip.endEdge, context)
            XCTAssertNotEqual(firstTextLine, lastTextLine, "The node text must wrap across lines. \(context)")
            XCTAssertEqual(lines.first?.location, 0, context)
            XCTAssertEqual(lines.last.map(NSMaxRange), chip.string.length, context)
            for (previous, next) in zip(lines, lines.dropFirst()) {
                XCTAssertEqual(NSMaxRange(previous), next.location, "Lines must cover the string without gaps. \(context)")
            }
        }
    }

    func testEndEdgeStaysAttachedInsideEverySeparationWindow() {
        let windows: [(fixture: Fixture, widths: [CGFloat])] = [
            (Self.wrappingFixture, Self.wrappingWindowWidths),
            (Self.unbreakableFixture, Self.unbreakableWindowWidths),
            (Self.twoCharacterFixture, Self.twoCharacterWindowWidths)
        ]
        for stack in Stack.allCases {
            for window in windows {
                let chip = self.chip(window.fixture, stack: stack)
                for width in window.widths {
                    assertEdgesAttachedWithoutOverflow(chip, width: width, stack: stack)
                }
            }
        }
    }

    func testWideEndEdgeStaysAttachedAtBothEndsOfItsWindow() {
        let widths = [
            measuredWidth(Self.lastNodeWord) + Self.windowEntryMargin,
            measuredWidth(Self.lastNodeWord) + Self.wideEdgeWidth - Self.sweepStep
        ]
        for stack in Stack.allCases {
            let chip = self.chip(
                before: Self.leadingText,
                text: Self.wrappingNodeText,
                after: Self.trailingText,
                edgeWidth: Self.wideEdgeWidth,
                stack: stack
            )
            for width in widths {
                assertEdgesAttachedWithoutOverflow(chip, width: width, stack: stack)
            }
        }
    }

    func testEndEdgeStaysAttachedInRightToLeftParagraph() {
        let rightToLeft = NSMutableParagraphStyle()
        rightToLeft.baseWritingDirection = .rightToLeft
        let width = measuredWidth(Self.hebrewLastNodeWord) + Self.edgeWidth / 2
        for stack in Stack.allCases {
            let chip = self.chip(Self.hebrewFixture, stack: stack, paragraphStyle: rightToLeft)
            assertEdgesAttachedWithoutOverflow(chip, width: width, stack: stack)
        }
    }

    func testAlignedParagraphsKeepEdgesAttachedWithoutOverflow() {
        for alignment in [NSTextAlignment.center, .right, .justified] {
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            for stack in Stack.allCases {
                let chip = self.chip(Self.wrappingFixture, stack: stack, paragraphStyle: style)
                for width in Self.wrappingWindowWidths {
                    assertEdgesAttachedWithoutOverflow(chip, width: width, stack: stack)
                }
            }
        }
    }

    func testNarrowedLineKeepsItsParagraphAlignment() throws {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let rightAligned = NSMutableParagraphStyle()
        rightAligned.alignment = .right
        let rightToLeft = NSMutableParagraphStyle()
        rightToLeft.baseWritingDirection = .rightToLeft
        let latinWidth = Self.wrappingWindowWidths[0]
        let hebrewWidth = measuredWidth(Self.hebrewLastNodeWord) + Self.edgeWidth / 2
        let placements = [
            LinePlacement(name: "centred", fixture: Self.wrappingFixture, style: centred, width: latinWidth, anchor: { $0.midX }, expected: latinWidth / 2),
            LinePlacement(name: "right aligned", fixture: Self.wrappingFixture, style: rightAligned, width: latinWidth, anchor: { $0.maxX }, expected: latinWidth),
            LinePlacement(name: "right to left", fixture: Self.hebrewFixture, style: rightToLeft, width: hebrewWidth, anchor: { $0.maxX }, expected: hebrewWidth)
        ]
        for placement in placements {
            let chip = self.chip(placement.fixture, stack: .textKit, paragraphStyle: placement.style)
            let layout = textKitLayout(chip.string, width: placement.width)
            let narrowed = try withExtendedLifetime(layout.storage) { () throws -> CGRect in
                let container = try XCTUnwrap(layout.manager.textContainers.first as? EditorInlineNodeEdgeTextContainer)
                let lineStart = try XCTUnwrap(container.lineWidthLimits.keys.first, "\(placement.name): the window width must narrow one line.")
                return layout.manager.lineFragmentUsedRect(
                    forGlyphAt: layout.manager.glyphIndexForCharacter(at: lineStart),
                    effectiveRange: nil
                )
            }
            XCTAssertEqual(
                placement.anchor(narrowed),
                placement.expected,
                accuracy: Self.geometryTolerance,
                "\(placement.name): the narrowed line used \(narrowed) in a container \(placement.width) wide"
            )
        }
    }

    func testIndentedParagraphBreaksLikeAnUnindentedOneWithTheSameTextWidth() {
        let indented = NSMutableParagraphStyle()
        indented.firstLineHeadIndent = Self.paragraphIndent
        indented.headIndent = Self.paragraphIndent
        let plainChip = chip(Self.wrappingFixture, stack: .textKit)
        let indentedChip = chip(Self.wrappingFixture, stack: .textKit, paragraphStyle: indented)
        for width in Self.wrappingWindowWidths {
            let indentedWidth = width + Self.paragraphIndent
            assertEdgesAttachedWithoutOverflow(indentedChip, width: indentedWidth, stack: .textKit)
            let indentedLines = textKitLines(indentedChip.string, width: indentedWidth)
            XCTAssertEqual(
                indentedLines,
                textKitLines(plainChip.string, width: width),
                "The indent must not change where the lines break. \(describe(indentedLines, in: indentedChip, stack: .textKit, width: indentedWidth))"
            )
        }
    }

    func testEdgesStayAttachedAtEveryWidthAcrossTheSweepFixtures() {
        for stack in Stack.allCases {
            let started = CACurrentMediaTime()
            var layouts = 0
            var failures: [String] = []
            for fixture in Self.sweepFixtures {
                let chip = self.chip(fixture, stack: stack)
                let fullWidth = measuredWidth(fixture.before) + measuredWidth(fixture.text) + measuredWidth(fixture.after) + 2 * Self.edgeWidth
                let narrowest = 2 * Self.edgeWidth + measuredWidth(Self.sweepWidestCharacter)
                let widest = fullWidth + Self.sweepEdgesBeyondFullWidth * Self.edgeWidth
                for width in stride(from: narrowest, through: widest, by: Self.sweepStep) {
                    layouts += 1
                    let layout = self.layout(chip, width: width, stack: stack)
                    let separated = separatedEdges(of: chip, in: layout.lines)
                    guard !separated.isEmpty || layout.overflow > Self.overflowTolerance else { continue }
                    failures.append("\(fixture.name) separated \(separated) overflow \(layout.overflow) \(describe(layout.lines, in: chip, stack: stack, width: width))")
                }
            }
            let seconds = CACurrentMediaTime() - started
            print("[InlineNodeEdgeWrapTests] sweep \(stack.rawValue): \(layouts) layouts, \(failures.count) failing, \(String(format: "%.2f", seconds)) s")
            failures.forEach { print("[InlineNodeEdgeWrapTests] sweep \(stack.rawValue) failing layout: \($0)") }
            XCTAssertEqual(failures.count, 0, "\(failures.count) of \(layouts) \(stack.rawValue) layouts separate an edge or overflow; every failing layout is printed above")
        }
    }

    func testLiveEditorAndTableCellInputKeepEndEdgeAttachedAtWindowWidth() {
        let chip = self.chip(Self.wrappingFixture, stack: .textKit)
        let lastWordStart = NSMaxRange(chip.text) - (Self.lastNodeWord as NSString).length
        for width in Self.wrappingWindowWidths {
            let inputs: [(name: String, view: EditorTextView)] = [
                ("editor", EditorTextView(frame: .zero, textContainer: nil)),
                ("table cell input", EditorTableInputCoordinator().cellInput)
            ]
            for input in inputs {
                show(chip.string, textWidth: width, in: input.view)
                assertLiveEdgesAttachedWithoutOverflow(chip, in: input.view)
                XCTAssertEqual(
                    narrowedLineStarts(in: input.view.layoutManager),
                    [lastWordStart],
                    "\(input.name) at text width \(width) must narrow the line that separated"
                )
            }
        }
    }

    func testLiveEditorDropsLimitsAnEditMadeStale() throws {
        let chip = self.chip(Self.wrappingFixture, stack: .textKit)
        let textView = liveEditor(showing: chip.string, textWidth: Self.wrappingWindowWidths[0])
        let container = try XCTUnwrap(textView.textContainer as? EditorInlineNodeEdgeTextContainer)
        let lastWordStart = NSMaxRange(chip.text) - (Self.lastNodeWord as NSString).length
        XCTAssertEqual(narrowedLineStarts(in: textView.layoutManager), [lastWordStart], "before the edit")
        XCTAssertEqual(container.lineWidthLimits.keys.sorted(), [lastWordStart], "before the edit")

        textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: Self.unbreakableCharacter)
        layOut(textView)
        let shifted = self.chip(
            before: Self.unbreakableCharacter + Self.leadingText,
            text: Self.wrappingNodeText,
            after: Self.trailingText,
            edgeWidth: Self.edgeWidth,
            stack: .textKit
        )
        XCTAssertEqual(textView.textStorage.string, shifted.string.string)
        assertLiveEdgesAttachedWithoutOverflow(shifted, in: textView)
        let shiftedLineStart = lastWordStart + (Self.unbreakableCharacter as NSString).length
        XCTAssertEqual(narrowedLineStarts(in: textView.layoutManager), [shiftedLineStart], "after moving the wrap point")
        XCTAssertEqual(container.lineWidthLimits.keys.sorted(), [shiftedLineStart], "after moving the wrap point")

        textView.textStorage.replaceCharacters(in: NSRange(location: NSMaxRange(shifted.text) - 1, length: 1), with: "")
        layOut(textView)
        let shortened = self.chip(
            before: Self.unbreakableCharacter + Self.leadingText,
            text: String(Self.wrappingNodeText.dropLast()),
            after: Self.trailingText,
            edgeWidth: Self.edgeWidth,
            stack: .textKit
        )
        XCTAssertEqual(textView.textStorage.string, shortened.string.string)
        assertLiveEdgesAttachedWithoutOverflow(shortened, in: textView)
        XCTAssertEqual(narrowedLineStarts(in: textView.layoutManager), [], "after the end edge fits again")
        XCTAssertTrue(container.lineWidthLimits.isEmpty, "after the end edge fits again: \(container.lineWidthLimits)")
        XCTAssertTrue(container.isSimpleRectangularTextContainer)
    }

    func testLiveEditorDropsLimitsOfBothHalvesWhenAParagraphIsSplit() throws {
        let chip = self.chip(Self.twoLineFixture, stack: .textKit)
        let fullLine = String(repeating: Self.unbreakableCharacter, count: Self.unbreakableCharactersPerLine)
        let width = measuredWidth(fullLine) + Self.edgeWidth / 2
        let textView = liveEditor(showing: chip.string, textWidth: width)
        let container = try XCTUnwrap(textView.textContainer as? EditorInlineNodeEdgeTextContainer)
        let lastLineStart = NSMaxRange(chip.text) - Self.unbreakableCharactersPerLine
        XCTAssertEqual(narrowedLineStarts(in: textView.layoutManager), [lastLineStart], "before the split")
        XCTAssertEqual(container.lineWidthLimits.keys.sorted(), [lastLineStart], "before the split")

        let breakLocation = chip.text.location + Self.hardBreakOffsetInNodeText
        textView.textStorage.replaceCharacters(in: NSRange(location: breakLocation, length: 0), with: Self.paragraphSeparator)
        layOut(textView)
        let nodeText = Self.twoLineNodeText
        let split = self.chip(
            before: Self.leadingText,
            text: String(nodeText.prefix(Self.hardBreakOffsetInNodeText)) + Self.paragraphSeparator
                + String(nodeText.dropFirst(Self.hardBreakOffsetInNodeText)),
            after: Self.trailingText,
            edgeWidth: Self.edgeWidth,
            stack: .textKit
        )
        XCTAssertEqual(textView.textStorage.string, split.string.string)
        let lines = lineRanges(in: textView.layoutManager)
        let context = describe(lines, in: split, stack: .textKit, width: width)
        let movedLineStart = lastLineStart + (Self.paragraphSeparator as NSString).length
        XCTAssertFalse(
            lines.contains { $0.location == movedLineStart },
            "The split must move the line that was narrowed, or this test proves nothing. \(context)"
        )
        assertLiveEdgesAttachedWithoutOverflow(split, in: textView)
        XCTAssertEqual(narrowedLineStarts(in: textView.layoutManager), [], context)
        XCTAssertTrue(container.lineWidthLimits.isEmpty, "A limit outlived the line it narrowed: \(container.lineWidthLimits). \(context)")
        XCTAssertTrue(container.isSimpleRectangularTextContainer, context)
    }

    func testLiveEditorRecomputesLimitsWhenItsWidthChanges() throws {
        let chip = self.chip(Self.wrappingFixture, stack: .textKit)
        let textView = liveEditor(showing: chip.string, textWidth: Self.wrappingWindowWidths[0])
        let container = try XCTUnwrap(textView.textContainer as? EditorInlineNodeEdgeTextContainer)
        let lastWordStart = NSMaxRange(chip.text) - (Self.lastNodeWord as NSString).length
        let steps: [(width: CGFloat, narrowed: [Int])] = [
            (Self.wrappingWindowWidths[0], [lastWordStart]),
            (Self.separationFreeWidth, []),
            (Self.wrappingWindowWidths[1], [lastWordStart])
        ]
        for step in steps {
            setTextWidth(step.width, of: textView)
            layOut(textView)
            let context = "text width \(step.width)"
            XCTAssertEqual(
                lineRanges(in: textView.layoutManager),
                textKitLines(chip.string, width: step.width),
                "The resized editor must break lines like a fresh layout. \(context)"
            )
            assertLiveEdgesAttachedWithoutOverflow(chip, in: textView)
            XCTAssertEqual(narrowedLineStarts(in: textView.layoutManager), step.narrowed, context)
            XCTAssertEqual(container.lineWidthLimits.keys.sorted(), step.narrowed, context)
            XCTAssertEqual(container.isSimpleRectangularTextContainer, step.narrowed.isEmpty, context)
        }
    }

    func testLiveEditorWithoutEdgesKeepsASimpleContainerWithNoLimit() throws {
        let paragraph = Self.leadingText + Self.wrappingNodeText + Self.trailingText + Self.paragraphSeparator
        let text = NSAttributedString(string: paragraph + paragraph + paragraph, attributes: [.font: font])
        let textView = liveEditor(showing: text, textWidth: Self.wrappingWindowWidths[0])
        let container = try XCTUnwrap(textView.textContainer as? EditorInlineNodeEdgeTextContainer)
        func assertNeverLimited(_ context: String) {
            layOut(textView)
            XCTAssertTrue(container.lineWidthLimits.isEmpty, context)
            XCTAssertTrue(container.separatedLineStarts.isEmpty, context)
            XCTAssertTrue(container.isSimpleRectangularTextContainer, context)
            XCTAssertEqual(narrowedLineStarts(in: textView.layoutManager), [], context)
        }
        assertNeverLimited("after the first layout")
        textView.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: Self.unbreakableCharacter)
        assertNeverLimited("after an edit")
        setTextWidth(Self.wrappingWindowWidths[1], of: textView)
        assertNeverLimited("after a width change")
    }

    func testDrawingReattachesLinesLaidOutOnDemand() {
        let chip = self.chip(Self.wrappingFixture, stack: .textKit)
        let width = Self.wrappingWindowWidths[0]
        let layout = textKitLayout(chip.string, width: width, ensuringLayout: false)
        withExtendedLifetime(layout.storage) {
            let onDemand = lineRanges(in: layout.manager)
            XCTAssertEqual(
                separatedEdges(of: chip, in: onDemand),
                [Self.endEdgeName],
                "A line laid out by a geometry query must still separate, or this test proves nothing. \(describe(onDemand, in: chip, stack: .textKit, width: width))"
            )
            let glyphs = NSRange(location: 0, length: layout.manager.numberOfGlyphs)
            _ = UIGraphicsImageRenderer(size: CGSize(width: width, height: Self.liveEditorHeight)).image { _ in
                layout.manager.drawBackground(forGlyphRange: glyphs, at: .zero)
                layout.manager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
            }
            let drawn = lineRanges(in: layout.manager)
            XCTAssertEqual(separatedEdges(of: chip, in: drawn), [], describe(drawn, in: chip, stack: .textKit, width: width))
        }
    }

    func testLinesAwaitingReattachmentSurviveLayoutAndEditsElsewhere() throws {
        let paragraphs = document(of: Self.paragraphStartFixture)
        let text = try XCTUnwrap(paragraphs.first).string
        let layout = textKitLayout(text, width: paragraphStartWindowWidth, ensuringLayout: false)
        try withExtendedLifetime(layout.storage) {
            let container = try XCTUnwrap(layout.manager.textContainers.first as? EditorInlineNodeEdgeTextContainer)
            func separatedParagraphs(_ chips: [Chip]) -> [Int] {
                let lines = lineRanges(in: layout.manager)
                return chips.indices.filter { !separatedEdges(of: chips[$0], in: lines).isEmpty }
            }
            XCTAssertEqual(
                separatedParagraphs(paragraphs),
                Array(paragraphs.indices),
                "Every paragraph laid out by a geometry query must still separate, or this test proves nothing."
            )

            let requestedParagraph = 1
            let otherParagraphs = paragraphs.indices.filter { $0 != requestedParagraph }
            layout.manager.ensureLayout(forCharacterRange: paragraphRange(of: paragraphs[requestedParagraph]))
            XCTAssertEqual(separatedParagraphs(paragraphs), otherParagraphs, "Only the requested paragraph is laid out again.")

            layout.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: Self.unbreakableCharacter)
            let edited = NSAttributedString(attributedString: layout.storage)
            let shifted = paragraphs.map { chip($0, movedBy: (Self.unbreakableCharacter as NSString).length, in: edited) }
            XCTAssertEqual(separatedParagraphs(shifted), otherParagraphs, "The edit changed another paragraph.")
            XCTAssertEqual(
                container.separatedLineStarts,
                Set(otherParagraphs.map { shifted[$0].startEdge.location }),
                "The lines awaiting reattachment must follow the text."
            )

            layout.manager.ensureLayout(for: container)
            XCTAssertEqual(separatedParagraphs(shifted), [])
            XCTAssertTrue(container.separatedLineStarts.isEmpty)
            XCTAssertEqual(container.lineWidthLimits.keys.sorted(), shifted.map(\.startEdge.location))
            XCTAssertEqual(narrowedLineStarts(in: layout.manager), shifted.map(\.startEdge.location))
        }
    }

    func testEnsuringLayoutLaysOutTheWholeRequestAfterReattaching() throws {
        let requests: [(name: String, ensure: (NSLayoutManager, NSTextContainer, NSRange) -> Void)] = [
            ("container", { manager, container, _ in manager.ensureLayout(for: container) }),
            ("character range", { manager, _, characters in manager.ensureLayout(forCharacterRange: characters) }),
            ("bounding rect", { manager, container, _ in
                manager.ensureLayout(forBoundingRect: CGRect(origin: .zero, size: container.size), in: container)
            })
        ]
        for request in requests {
            let paragraphs = document(of: Self.lineAddingFixture)
            let text = try XCTUnwrap(paragraphs.first).string
            let layout = textKitLayout(text, width: paragraphStartWindowWidth, ensuringLayout: false)
            try withExtendedLifetime(layout.storage) {
                let container = try XCTUnwrap(layout.manager.textContainers.first)
                let separatedLineCount = lineRanges(in: layout.manager).count
                for laterParagraph in paragraphs.dropFirst() {
                    layout.manager.ensureLayout(forCharacterRange: paragraphRange(of: laterParagraph))
                }

                request.ensure(layout.manager, container, NSRange(location: 0, length: text.length))
                let measuredBottom = layout.manager.usedRect(for: container).maxY
                let firstUnlaidCharacter = layout.manager.firstUnlaidCharacterIndex()

                var lineBottoms: [CGFloat] = []
                layout.manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.manager.numberOfGlyphs)) { rect, _, _, _, _ in
                    lineBottoms.append(rect.maxY)
                }
                XCTAssertEqual(
                    lineBottoms.count,
                    separatedLineCount + paragraphs.count,
                    "\(request.name): reattaching must add a line to every node paragraph, or this test proves nothing."
                )
                XCTAssertEqual(firstUnlaidCharacter, text.length, "\(request.name): the request left text for a later layout.")
                XCTAssertEqual(
                    measuredBottom,
                    try XCTUnwrap(lineBottoms.last),
                    accuracy: Self.overflowTolerance,
                    "\(request.name): the measured height must include every line. line bottoms: \(lineBottoms)"
                )
            }
        }
    }

    func testTypingLatencyWithoutNodesMatchesTheStockContainer() throws {
        for scenario in TypingScenario.allCases {
            var stock: [Double] = []
            var edge: [Double] = []
            for round in 0..<Self.latencyRounds {
                let edgeRunsFirst = !round.isMultiple(of: 2)
                if edgeRunsFirst { edge += try typingDurations(scenario, container: nil) }
                stock += try typingDurations(scenario, container: stockTextContainer())
                if !edgeRunsFirst { edge += try typingDurations(scenario, container: nil) }
            }
            let stockSummary = summary(of: stock)
            let edgeSummary = summary(of: edge)
            print("[InlineNodeEdgeWrapTests] typing latency, \(scenario.rawValue): stock container median \(Self.milliseconds(stockSummary.median)) ms p95 \(Self.milliseconds(stockSummary.p95)) ms; edge container median \(Self.milliseconds(edgeSummary.median)) ms p95 \(Self.milliseconds(edgeSummary.p95)) ms; \(stock.count) insertions each")
            guard scenario == .engineWithoutNodes else { continue }
            XCTAssertLessThanOrEqual(
                edgeSummary.median,
                stockSummary.median * (1 + Self.latencyMedianTolerance),
                "\(scenario.rawValue) regressed: edge container median \(Self.milliseconds(edgeSummary.median)) ms against stock \(Self.milliseconds(stockSummary.median)) ms"
            )
        }
    }

    func testLayoutWithoutNodesCostsWhatTheStockContainerCosts() {
        let text = NSAttributedString(
            string: latencyDocumentParagraphs().joined(separator: Self.paragraphSeparator),
            attributes: [.font: font]
        )
        let width = measuredWidth(String(repeating: Self.unbreakableCharacter, count: Self.latencyNodeCharacterCount))
        func layOutWholeDocument(in container: NSTextContainer) -> (seconds: Double, lineCount: Int) {
            let storage = NSTextStorage(attributedString: text)
            let manager = EditorLayoutManager()
            manager.addTextContainer(container)
            let started = CACurrentMediaTime()
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            let seconds = CACurrentMediaTime() - started
            return withExtendedLifetime(storage) { (seconds, lineRanges(in: manager).count) }
        }
        let size = CGSize(width: width, height: Self.unboundedExtent)
        var stock: [Double] = []
        var edge: [Double] = []
        var lineCount = 0
        for sample in 0..<(Self.layoutCostWarmUpCount + Self.layoutCostSampleCount) {
            let stockLayout = layOutWholeDocument(in: NSTextContainer(size: size))
            let edgeLayout = layOutWholeDocument(in: EditorInlineNodeEdgeTextContainer(size: size))
            XCTAssertEqual(edgeLayout.lineCount, stockLayout.lineCount, "Text without nodes must break the same in both containers.")
            guard sample >= Self.layoutCostWarmUpCount else { continue }
            stock.append(stockLayout.seconds)
            edge.append(edgeLayout.seconds)
            lineCount = edgeLayout.lineCount
        }
        let stockMedian = summary(of: stock).median
        let edgeMedian = summary(of: edge).median
        let nanosecondsPerLine = (edgeMedian - stockMedian) / Double(lineCount) * Self.nanosecondsPerSecond
        print("[InlineNodeEdgeWrapTests] full layout without nodes, \(lineCount) lines: stock container median \(Self.milliseconds(stockMedian)) ms; edge container median \(Self.milliseconds(edgeMedian)) ms; difference \(String(format: "%.0f", nanosecondsPerLine)) ns per line")
        XCTAssertLessThanOrEqual(
            edgeMedian,
            stockMedian * (1 + Self.layoutCostMedianTolerance),
            "Laying out text without nodes regressed: edge container median \(Self.milliseconds(edgeMedian)) ms against stock \(Self.milliseconds(stockMedian)) ms"
        )
    }

    private var font: UIFont {
        UIFont.systemFont(ofSize: Self.fontSize)
    }

    private func measuredWidth(_ string: String) -> CGFloat {
        NSAttributedString(string: string, attributes: [.font: font]).size().width
    }

    private func chip(_ fixture: Fixture, stack: Stack, paragraphStyle: NSParagraphStyle? = nil) -> Chip {
        chip(before: fixture.before, text: fixture.text, after: fixture.after, edgeWidth: Self.edgeWidth, stack: stack, paragraphStyle: paragraphStyle)
    }

    private func chip(
        before: String,
        text: String,
        after: String,
        edgeWidth: CGFloat,
        stack: Stack,
        paragraphStyle: NSParagraphStyle? = nil
    ) -> Chip {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        attributes[.paragraphStyle] = paragraphStyle
        let string = NSMutableAttributedString(
            string: before + Self.startEdge + text + Self.endEdge + after,
            attributes: attributes
        )
        let startEdge = NSRange(location: (before as NSString).length, length: (Self.startEdge as NSString).length)
        let textRange = NSRange(location: NSMaxRange(startEdge), length: (text as NSString).length)
        let endEdge = NSRange(location: NSMaxRange(textRange), length: (Self.endEdge as NSString).length)
        let edges: [(EditorInlineNodeEdge.Side, NSRange)] = [(.start, startEdge), (.end, endEdge)]
        for (side, range) in edges {
            let edge = EditorInlineNodeEdge(side: side, width: edgeWidth)
            switch stack {
            case .textKit:
                string.addAttribute(editorInlineNodeEdgeAttribute, value: edge, range: range)
            case .coreText:
                EditorInlineNodeEdgeTypesetting.applyCoreTextAttributes(for: edge, to: string, in: range)
            }
        }
        return Chip(string: string, startEdge: startEdge, text: textRange, endEdge: endEdge)
    }

    private func lines(_ chip: Chip, width: CGFloat, stack: Stack) -> [NSRange] {
        switch stack {
        case .textKit: return textKitLines(chip.string, width: width)
        case .coreText: return coreTextLines(chip.string, width: width)
        }
    }

    private func layout(_ chip: Chip, width: CGFloat, stack: Stack) -> ChipLayout {
        switch stack {
        case .textKit:
            let layout = textKitLayout(chip.string, width: width)
            return withExtendedLifetime(layout.storage) {
                ChipLayout(lines: lineRanges(in: layout.manager), overflow: textKitOverflow(of: chip, in: layout.manager))
            }
        case .coreText:
            let lines = coreTextLines(chip.string, width: width)
            return ChipLayout(lines: lines, overflow: coreTextOverflow(of: chip.string, lines: lines, width: width))
        }
    }

    private func separatedEdges(of chip: Chip, in lines: [NSRange]) -> [String] {
        let firstTextLine = lines.first { NSLocationInRange(chip.text.location, $0) }
        let lastTextLine = lines.first { NSLocationInRange(NSMaxRange(chip.text) - 1, $0) }
        var separated: [String] = []
        if firstTextLine.map({ NSIntersectionRange($0, chip.startEdge) }) != chip.startEdge { separated.append(Self.startEdgeName) }
        if lastTextLine.map({ NSIntersectionRange($0, chip.endEdge) }) != chip.endEdge { separated.append(Self.endEdgeName) }
        return separated
    }

    private func assertEdgesAttachedWithoutOverflow(
        _ chip: Chip,
        width: CGFloat,
        stack: Stack,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let layout = self.layout(chip, width: width, stack: stack)
        let context = describe(layout.lines, in: chip, stack: stack, width: width)
        XCTAssertEqual(separatedEdges(of: chip, in: layout.lines), [], "An edge separated from the node text. \(context)", file: file, line: line)
        XCTAssertLessThanOrEqual(layout.overflow, Self.overflowTolerance, "A line is wider than the container. \(context)", file: file, line: line)
    }

    private func liveEditor(showing text: NSAttributedString, textWidth: CGFloat) -> EditorTextView {
        let textView = EditorTextView(frame: .zero, textContainer: nil)
        show(text, textWidth: textWidth, in: textView)
        return textView
    }

    private func show(_ text: NSAttributedString, textWidth: CGFloat, in textView: EditorTextView) {
        setTextWidth(textWidth, of: textView)
        textView.attributedText = text
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.layoutIfNeeded()
    }

    private func setTextWidth(_ width: CGFloat, of textView: EditorTextView) {
        let horizontalInset = textView.textContainerInset.left + textView.textContainerInset.right
            + 2 * textView.textContainer.lineFragmentPadding
        textView.frame = CGRect(x: 0, y: 0, width: width + horizontalInset, height: Self.liveEditorHeight)
        textView.layoutIfNeeded()
    }

    private func layOut(_ textView: EditorTextView) {
        textView.layoutIfNeeded()
        textView.layoutManager.ensureLayout(for: textView.textContainer)
    }

    private func narrowedLineStarts(in manager: NSLayoutManager) -> [Int] {
        guard let fullWidth = manager.textContainers.first?.size.width else { return [] }
        var lineStarts: [Int] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, _, _, glyphRange, _ in
            guard rect.width < fullWidth - Self.overflowTolerance else { return }
            lineStarts.append(manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil).location)
        }
        return lineStarts
    }

    private var paragraphStartWindowWidth: CGFloat {
        Self.edgeWidth + measuredWidth(Self.lastNodeWord) + Self.edgeWidth / 2
    }

    private func document(of fixture: Fixture) -> [Chip] {
        let paragraph = chip(fixture, stack: .textKit)
        let text = NSMutableAttributedString(string: Self.documentLeadingParagraph, attributes: [.font: font])
        let offsets = (0..<Self.documentParagraphCount).map { index in
            text.length + index * paragraph.string.length
        }
        offsets.forEach { _ in text.append(paragraph.string) }
        text.append(NSAttributedString(string: Self.documentTrailingParagraph, attributes: [.font: font]))
        return offsets.map { chip(paragraph, movedBy: $0, in: text) }
    }

    private func chip(_ chip: Chip, movedBy offset: Int, in string: NSAttributedString) -> Chip {
        Chip(
            string: string,
            startEdge: NSRange(location: chip.startEdge.location + offset, length: chip.startEdge.length),
            text: NSRange(location: chip.text.location + offset, length: chip.text.length),
            endEdge: NSRange(location: chip.endEdge.location + offset, length: chip.endEdge.length)
        )
    }

    private func paragraphRange(of chip: Chip) -> NSRange {
        (chip.string.string as NSString).paragraphRange(for: NSUnionRange(chip.startEdge, chip.endEdge))
    }

    private static func milliseconds(_ seconds: Double) -> String {
        String(format: "%.3f", seconds * millisecondsPerSecond)
    }

    private func latencyDocumentParagraphs() -> [String] {
        (0..<Self.latencyParagraphCount).map { paragraph in
            (0..<Self.latencyWordsPerParagraph).map { word in
                Self.latencyWords[(paragraph + word) % Self.latencyWords.count]
            }.joined(separator: Self.wordSeparator)
        }
    }

    private func stockTextContainer() -> NSTextContainer {
        NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    }

    private func summary(of durations: [Double]) -> LatencySummary {
        let sorted = durations.sorted()
        return LatencySummary(median: sorted[sorted.count / 2], p95: sorted[sorted.count * 95 / 100])
    }

    private func typingDurations(_ scenario: TypingScenario, container: NSTextContainer?) throws -> [Double] {
        let textView = EditorTextView(frame: .zero, textContainer: container)
        let nodeText = String(repeating: Self.unbreakableCharacter, count: Self.latencyNodeCharacterCount)
        setTextWidth(Self.edgeWidth + measuredWidth(nodeText) + Self.edgeWidth / 2, of: textView)
        textView.frame.size.height = Self.latencyViewportHeight
        let window = makeTestWindow(frame: textView.frame)
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let paragraphs = latencyDocumentParagraphs()
        var editorId: UInt64 = 0
        defer { if editorId != 0 { destroyV2Editor(id: editorId) } }
        var insertionOffset = (paragraphs[0] as NSString).length
        switch scenario {
        case .engineWithoutNodes:
            let document: [String: Any] = [
                "type": "doc",
                "content": paragraphs.map { ["type": "paragraph", "content": [NativePerformanceFixtureFactory.textNode($0)]] }
            ]
            let json = try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: document), encoding: .utf8))
            editorId = makeV2Editor()
            _ = EditorV2Shadow.setJson(id: editorId, json: json)
            textView.bindEditor(id: editorId)
        case .textStorageWithoutNodes, .textStorageWithNodeInWindow:
            let text = NSMutableAttributedString(string: paragraphs[0], attributes: [.font: font])
            if scenario.hasNode {
                text.setAttributedString(
                    chip(before: "", text: nodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: .textKit).string
                )
                insertionOffset = text.length
            }
            for paragraph in paragraphs.dropFirst() {
                text.append(NSAttributedString(string: Self.paragraphSeparator + paragraph, attributes: [.font: font]))
            }
            textView.attributedText = text
        }
        setSelection(in: textView, utf16Range: NSRange(location: insertionOffset, length: 0))
        textView.layoutIfNeeded()
        CATransaction.flush()

        let lengthBeforeTyping = textView.textStorage.length
        let typed = Array(Self.latencyTypedText)
        var durations: [Double] = []
        for index in 0..<Self.latencyInsertionCount {
            let character = String(typed[index % typed.count])
            let started = CACurrentMediaTime()
            if scenario == .engineWithoutNodes {
                textView.insertText(character)
            } else {
                textView.textStorage.replaceCharacters(in: NSRange(location: insertionOffset, length: 0), with: character)
                insertionOffset += (character as NSString).length
            }
            textView.layoutIfNeeded()
            CATransaction.flush()
            durations.append(CACurrentMediaTime() - started)
        }
        XCTAssertEqual(
            textView.textStorage.length,
            lengthBeforeTyping + Self.latencyInsertionCount,
            "Every insertion must reach the text storage. \(scenario.rawValue)"
        )
        if scenario.hasNode, container == nil {
            XCTAssertFalse(narrowedLineStarts(in: textView.layoutManager).isEmpty, "The node must stay inside its separation window while typing.")
        }
        return durations
    }

    private func assertLiveEdgesAttachedWithoutOverflow(
        _ chip: Chip,
        in textView: EditorTextView,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let lines = lineRanges(in: textView.layoutManager)
        let width = textView.textContainer.size.width
        let context = describe(lines, in: chip, stack: .textKit, width: width)
        XCTAssertEqual(separatedEdges(of: chip, in: lines), [], "An edge separated from the node text. \(context)", file: file, line: line)
        XCTAssertLessThanOrEqual(
            textKitOverflow(of: chip, in: textView.layoutManager),
            Self.overflowTolerance,
            "A line is wider than the container. \(context)",
            file: file,
            line: line
        )
    }

    private func textKitLayout(_ text: NSAttributedString, width: CGFloat, ensuringLayout: Bool = true) -> TextKitLayout {
        let storage = NSTextStorage(attributedString: text)
        let manager = EditorLayoutManager()
        let container = EditorInlineNodeEdgeTextContainer(size: CGSize(width: width, height: Self.unboundedExtent))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        if ensuringLayout { manager.ensureLayout(for: container) }
        return TextKitLayout(storage: storage, manager: manager)
    }

    private func textKitLines(_ text: NSAttributedString, width: CGFloat) -> [NSRange] {
        let layout = textKitLayout(text, width: width)
        return withExtendedLifetime(layout.storage) { lineRanges(in: layout.manager) }
    }

    private func lineRanges(in manager: NSLayoutManager) -> [NSRange] {
        var lines: [NSRange] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, glyphRange, _ in
            lines.append(manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil))
        }
        return lines
    }

    private func textKitOverflow(of chip: Chip, in manager: NSLayoutManager) -> CGFloat {
        guard let container = manager.textContainers.first else { return .infinity }
        let leading = container.lineFragmentPadding
        let trailing = container.size.width - container.lineFragmentPadding
        var overflow: CGFloat = 0
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, usedRect, _, _, _ in
            overflow = max(overflow, usedRect.maxX - container.size.width, -usedRect.minX)
        }
        for edge in [chip.startEdge, chip.endEdge] {
            let glyph = manager.glyphIndexForCharacter(at: edge.location)
            let origin = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + manager.location(forGlyphAt: glyph).x
            let edgeWidth = (chip.string.attribute(editorInlineNodeEdgeAttribute, at: edge.location, effectiveRange: nil) as? EditorInlineNodeEdge)?.width ?? 0
            overflow = max(overflow, origin + edgeWidth - trailing, leading - origin)
        }
        return overflow
    }

    private func coreTextOverflow(of text: NSAttributedString, lines: [NSRange], width: CGFloat) -> CGFloat {
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        return lines.reduce(0) { overflow, range in
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
            let inkWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            return max(overflow, inkWidth - width)
        }
    }

    private func coreTextLines(_ text: NSAttributedString, width: CGFloat) -> [NSRange] {
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var lines: [NSRange] = []
        var location = 0
        while location < text.length {
            let count = EditorInlineNodeEdgeTypesetting.lineLength(
                max(1, CTTypesetterSuggestLineBreak(typesetter, location, Double(width))),
                from: location,
                keepingEndEdgesAttachedIn: text
            )
            lines.append(NSRange(location: location, length: count))
            location += count
        }
        return lines
    }

    private func horizontalOffset(at characterIndex: Int, in text: NSAttributedString, stack: Stack) -> CGFloat {
        switch stack {
        case .textKit:
            let layout = textKitLayout(text, width: Self.unboundedExtent)
            return layout.manager.location(forGlyphAt: layout.manager.glyphIndexForCharacter(at: characterIndex)).x
        case .coreText:
            return CTLineGetOffsetForStringIndex(CTLineCreateWithAttributedString(text), characterIndex, nil)
        }
    }

    private func lineHeight(of text: NSAttributedString, stack: Stack) -> CGFloat {
        switch stack {
        case .textKit:
            let layout = textKitLayout(text, width: Self.unboundedExtent)
            return layout.manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height
        case .coreText:
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), &ascent, &descent, &leading)
            return ascent + descent + leading
        }
    }

    private func describe(_ lines: [NSRange], in chip: Chip, stack: Stack, width: CGFloat) -> String {
        let source = chip.string.string as NSString
        let rendered = lines.map { line -> String in
            let text = (line.location..<NSMaxRange(line)).map { index -> String in
                if NSLocationInRange(index, chip.startEdge) { return Self.startEdgeMarker }
                if NSLocationInRange(index, chip.endEdge) { return Self.endEdgeMarker }
                return source.substring(with: NSRange(location: index, length: 1))
            }.joined()
            return "\(NSStringFromRange(line)) \"\(text)\""
        }
        return "[\(stack.rawValue) width \(width)] start \(NSStringFromRange(chip.startEdge)) end \(NSStringFromRange(chip.endEdge)) lines: \(rendered.joined(separator: " | "))"
    }
}
