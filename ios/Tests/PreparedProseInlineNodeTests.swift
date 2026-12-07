import CoreText
import UIKit
import XCTest

private final class InlineNodePressRecorder: NSObject, PreparedProseDrawingViewInteractionDelegate {
    struct Press: Equatable {
        let nodeType: String
        let docPos: UInt32
        let text: String
        let attrsJSON: String
    }

    private(set) var presses: [Press] = []

    func preparedProseDrawingView(_ view: PreparedProseDrawingView, didActivateLink href: String, text: String) -> Bool { false }

    func preparedProseDrawingView(_ view: PreparedProseDrawingView, didActivateMention docPos: UInt32, label: String, attrsJSON: String) -> Bool { false }

    func preparedProseDrawingView(
        _ view: PreparedProseDrawingView,
        didActivateInlineNode nodeType: String,
        docPos: UInt32,
        text: String,
        attrsJSON: String
    ) -> Bool {
        presses.append(Press(nodeType: nodeType, docPos: docPos, text: text, attrsJSON: attrsJSON))
        return true
    }
}

enum EdgeAttributeReadCapture {
    private typealias AttributeFunction = @convention(c) (NSAttributedString, Selector, NSString, Int, NSRangePointer?) -> AnyObject?
    private typealias AttributeBlock = @convention(block) (NSAttributedString, NSString, Int, NSRangePointer?) -> AnyObject?
    private typealias LongestAttributeFunction = @convention(c) (NSAttributedString, Selector, NSString, Int, NSRangePointer?, NSRange) -> AnyObject?
    private typealias LongestAttributeBlock = @convention(block) (NSAttributedString, NSString, Int, NSRangePointer?, NSRange) -> AnyObject?
    private static let selector = #selector(NSAttributedString.attribute(_:at:effectiveRange:))
    private static let longestSelector = #selector(NSAttributedString.attribute(_:at:longestEffectiveRange:in:))

    static func count(on textClass: AnyClass, _ body: () throws -> Void) throws -> Int {
        let method = try XCTUnwrap(class_getInstanceMethod(textClass, selector), "\(textClass) answers attribute reads")
        let longestMethod = try XCTUnwrap(class_getInstanceMethod(textClass, longestSelector), "\(textClass) answers longest-range attribute reads")
        let original = method_getImplementation(method)
        let longestOriginal = method_getImplementation(longestMethod)
        let originalFunction = unsafeBitCast(original, to: AttributeFunction.self)
        let longestOriginalFunction = unsafeBitCast(longestOriginal, to: LongestAttributeFunction.self)
        let typeEncoding = method_getTypeEncoding(method)
        let longestTypeEncoding = method_getTypeEncoding(longestMethod)
        var reads = 0
        let recording: AttributeBlock = { text, key, index, range in
            if key as String == editorInlineNodeEdgeAttribute.rawValue { reads += 1 }
            return originalFunction(text, selector, key, index, range)
        }
        let longestRecording: LongestAttributeBlock = { text, key, index, range, limit in
            if key as String == editorInlineNodeEdgeAttribute.rawValue { reads += 1 }
            return longestOriginalFunction(text, longestSelector, key, index, range, limit)
        }
        class_replaceMethod(textClass, selector, imp_implementationWithBlock(recording), typeEncoding)
        class_replaceMethod(textClass, longestSelector, imp_implementationWithBlock(longestRecording), longestTypeEncoding)
        defer {
            class_replaceMethod(textClass, selector, original, typeEncoding)
            class_replaceMethod(textClass, longestSelector, longestOriginal, longestTypeEncoding)
        }
        try body()
        return reads
    }
}

final class PreparedProseInlineNodeTests: XCTestCase {
    private static let tagNodeType = "tag"
    private static let tagID = 7
    private static let tagAttrsJSON = #"{"id":7}"#
    private static let tagDocPos: UInt32 = 3
    private static let cellTagDocPos: UInt32 = 6
    private static let textBeforeNode = "ab"
    private static let nodeText = "xy"
    private static let textAfterNode = "cd"
    private static let wrappingCharacter = "x"
    private static let charactersPerLine = 20
    private static let twoLineNodeText = String(repeating: wrappingCharacter, count: 30)
    private static let threeLineNodeText = String(repeating: wrappingCharacter, count: 50)
    private static let arabicTextBeforeNode = "\u{0627}\u{0628}"
    private static let arabicNodeText = "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}"
    private static let arabicWrappedNodeText = String(repeating: "\u{0645}", count: 50)
    private static let arabicTextAfterNode = "\u{062C}\u{062F}"
    private static let wordSeparator = " "
    private static let mixedDirectionTextBeforeNode = textBeforeNode + wordSeparator + arabicTextBeforeNode
    private static let mixedDirectionTextAfterNode = wordSeparator + textAfterNode
    private static let wrapLeadingText = "aaaa "
    private static let wrapNodeText = "xxxx yyyy"
    private static let wrapTrailingText = " bbbb"
    private static let wrapSweepWidths = Array(stride(from: CGFloat(30), through: 60, by: 0.5))
    private static let defaultEdgeWidth: CGFloat = 4
    private static let paddingLeft: CGFloat = 5
    private static let paddingRight: CGFloat = 7
    private static let horizontalPadding: CGFloat = 6
    private static let borderWidth: CGFloat = 2
    private static let verticalPadding: CGFloat = 4
    private static let displayScale: CGFloat = 2
    private static let wideWidth: CGFloat = 320
    private static let facadeHeight: CGFloat = 200
    private static let nonObjectAttrsJSON = "[]"
    private static let viewerErrorDomain = "viewer"
    private static let invalidInlineNodeAttributesCode = "INVALID_INLINE_NODE_ATTRIBUTES"
    private static let geometryTolerance: CGFloat = 0.5
    private static let lineFitSlack: CGFloat = 1
    private static let paddingProbeInset: CGFloat = 3
    private static let opaqueRed = "#ff0000ff"
    private static let redPixel: [UInt8] = [255, 0, 0, 255]
    private static let bytesPerPixel = 4
    private static let surfaceID: Int64 = 18_001
    private static let componentTag: Int64 = 18_002
    private static let leaseHandle: UInt64 = 18_003
    private static let edgeScalars = Set((InlineNodeEdgeWrapTests.startEdge + InlineNodeEdgeWrapTests.endEdge).unicodeScalars)
    private static let verticalPaddingCases = [
        VerticalPadding(top: 0, bottom: 8),
        VerticalPadding(top: 3, bottom: 5),
        VerticalPadding(top: 6, bottom: 6)
    ]
    private static let tableTextNodeSpec = #"{"name":"text","content":"","group":"inline","role":"text"}"#
    private static let tagNodeSpec = #"{"name":"tag","content":"inline*","group":"inline","role":"inline","attrs":{"id":{"default":null}}}"#
    private static let config = TableInputTestSchema.tableConfig.replacingOccurrences(
        of: tableTextNodeSpec,
        with: tableTextNodeSpec + "," + tagNodeSpec
    )

    private struct VerticalPadding: CustomStringConvertible {
        let top: CGFloat
        let bottom: CGFloat

        var description: String { "top \(top) bottom \(bottom)" }
    }

    private struct EdgeWidthCase {
        let name: String
        let paragraph: [String: Any]
        let start: CGFloat
        let end: CGFloat
    }

    private struct NodeLayout {
        let layout: PreparedProseLayout
        let text: NSAttributedString
        let node: PreparedInlineNodeSpec

        var lines: [CTLine] { layout.blocks.flatMap(\.fragments).filter { $0.kind == .text }.compactMap(\.line) }
        var pieces: [EditorInlineNodeBoxPiece] { layout.blocks.flatMap(\.fragments).compactMap(\.inlineNodePiece) }
        var endEdge: NSRange {
            NSRange(location: NSMaxRange(node.range) - (InlineNodeEdgeWrapTests.endEdge as NSString).length, length: (InlineNodeEdgeWrapTests.endEdge as NSString).length)
        }

        var description: String {
            let ranges = lines.map { CTLineGetStringRange($0) }.map { "{\($0.location), \($0.length)}" }
            return "text \(text.string.debugDescription) node \(node.range) lines \(ranges) pieces \(pieces)"
        }
    }

    func testViewerNodeTextEqualsEngineTextWithEdges() throws {
        let document = try compiledDocument(Self.tagParagraph())
        let block = try XCTUnwrap(document.blocks.first)
        let start = InlineNodeEdgeWrapTests.startEdge
        let end = InlineNodeEdgeWrapTests.endEdge

        XCTAssertEqual(block.inlines, [
            .text(text: Self.textBeforeNode, marks: []),
            .inlineNodeStart(nodeType: Self.tagNodeType, docPos: Self.tagDocPos, attrsJSON: Self.tagAttrsJSON, edge: start),
            .text(text: Self.nodeText, marks: []),
            .inlineNodeEnd(edge: end),
            .text(text: Self.textAfterNode, marks: [])
        ], "lowered inlines: \(block.inlines)")
        let laidOut = try nodeLayout(Self.tagParagraph(), width: Self.wideWidth)
        XCTAssertEqual(laidOut.text.string, Self.textBeforeNode + start + Self.nodeText + end + Self.textAfterNode, laidOut.description)
        XCTAssertEqual(laidOut.node.range, NSRange(location: 2, length: 2 + 2 * (start as NSString).length), laidOut.description)
    }

    func testViewerEdgesAdvancePaddingPlusBorder() throws {
        let style: [String: Any] = [
            "paddingLeft": Self.horizontalPadding,
            "paddingRight": Self.horizontalPadding,
            "borderWidth": Self.borderWidth
        ]
        let laidOut = try nodeLayout(Self.tagParagraph(), width: Self.wideWidth, themeJSON: Self.themeJSON(style))
        let expected = Self.horizontalPadding + Self.borderWidth

        XCTAssertEqual(advance(of: laidOut.node.startEdge, in: laidOut.lines), expected, accuracy: Self.geometryTolerance, "start edge. \(laidOut.description)")
        XCTAssertEqual(advance(of: laidOut.endEdge, in: laidOut.lines), expected, accuracy: Self.geometryTolerance, "end edge. \(laidOut.description)")
    }

    func testViewerBoxPiecesForOneTwoAndThreeLines() throws {
        let width = try wrappingWidth()
        let cases: [(text: String, flags: [[Bool]])] = [
            (Self.nodeText, [[true, true]]),
            (Self.twoLineNodeText, [[true, false], [false, true]]),
            (Self.threeLineNodeText, [[true, false], [false, false], [false, true]])
        ]
        for testCase in cases {
            let laidOut = try nodeLayout(Self.nodeParagraph(testCase.text), width: width)

            XCTAssertEqual(laidOut.pieces.map { [$0.hasStartCap, $0.hasEndCap] }, testCase.flags, "\(testCase.text.count) characters. \(laidOut.description)")
            XCTAssertEqual(laidOut.lines.count, testCase.flags.count, laidOut.description)
            XCTAssertTrue(laidOut.pieces.allSatisfy { !$0.isRightToLeft }, laidOut.description)
            let firstLine = try XCTUnwrap(laidOut.layout.blocks.first?.fragments.first { $0.kind == .text })
            let startEdgeX = firstLine.origin.x + (try XCTUnwrap(glyphExtent(of: laidOut.node.startEdge, in: firstLine.line))).lowerBound
            XCTAssertEqual(laidOut.pieces.first?.rect.minX ?? -1, startEdgeX, accuracy: Self.geometryTolerance, "the first piece starts at the start edge. \(laidOut.description)")
        }
    }

    func testViewerRightToLeftStartCap() throws {
        let single = try nodeLayout(Self.arabicParagraph(Self.arabicNodeText), width: Self.wideWidth)
        let piece = try XCTUnwrap(single.pieces.first, single.description)
        let line = try XCTUnwrap(single.layout.blocks.first?.fragments.first { $0.kind == .text })
        let startEdge = try XCTUnwrap(glyphExtent(of: single.node.startEdge, in: line.line), single.description)
        let endEdge = try XCTUnwrap(glyphExtent(of: single.endEdge, in: line.line), single.description)

        XCTAssertEqual(single.pieces.count, 1, single.description)
        XCTAssertTrue(piece.isRightToLeft && piece.hasStartCap && piece.hasEndCap, single.description)
        XCTAssertEqual(piece.rect.maxX, line.origin.x + startEdge.upperBound, accuracy: Self.geometryTolerance, "start edge on the right. \(single.description)")
        XCTAssertEqual(piece.rect.minX, line.origin.x + endEdge.lowerBound, accuracy: Self.geometryTolerance, "end edge on the left. \(single.description)")

        let wrapped = try nodeLayout(Self.arabicParagraph(Self.arabicWrappedNodeText), width: try wrappingWidth())
        XCTAssertGreaterThan(wrapped.pieces.count, 1, wrapped.description)
        XCTAssertEqual(wrapped.pieces.first.map { [$0.hasRightCap, $0.hasLeftCap] }, [true, false], "the start cap is on the right. \(wrapped.description)")
        XCTAssertEqual(wrapped.pieces.last.map { [$0.hasRightCap, $0.hasLeftCap] }, [false, true], "the end cap is on the left. \(wrapped.description)")
    }

    func testViewerMixedDirectionNodeBoxCoversOnlyTheNode() throws {
        let laidOut = try nodeLayout(Self.mixedDirectionParagraph(), width: Self.wideWidth)
        let line = try XCTUnwrap(laidOut.layout.blocks.first?.fragments.first { $0.kind == .text }, laidOut.description)
        let arabicBeforeNodeLength = (Self.arabicTextBeforeNode as NSString).length
        let precedingRange = NSRange(location: laidOut.node.range.location - arabicBeforeNodeLength, length: arabicBeforeNodeLength)
        let preceding = try XCTUnwrap(glyphExtent(of: precedingRange, in: line.line), laidOut.description)
        let startGlyph = EditorInlineNodeEdgeTypesetting.firstGlyphRange(in: laidOut.text, edgeRange: laidOut.node.startEdge)
        let start = try XCTUnwrap(glyphExtent(of: startGlyph, in: line.line), laidOut.description)
        let nodeTextRange = NSRange(location: NSMaxRange(laidOut.node.startEdge), length: (Self.arabicNodeText as NSString).length)
        let nodeText = try XCTUnwrap(glyphExtent(of: nodeTextRange, in: line.line), laidOut.description)
        let context = "text before node \(preceding) node text \(nodeText) start edge \(start) line origin \(line.origin.x). \(laidOut.description)"

        XCTAssertEqual(laidOut.pieces.count, 1, context)
        let piece = try XCTUnwrap(laidOut.pieces.first, context)
        XCTAssertFalse(piece.isRightToLeft, context)
        XCTAssertLessThanOrEqual(
            min(piece.rect.maxX, line.origin.x + preceding.upperBound) - max(piece.rect.minX, line.origin.x + preceding.lowerBound),
            Self.geometryTolerance,
            "the box covers none of the text before the node. \(context)"
        )
        XCTAssertEqual(piece.rect.width, advance(of: laidOut.node.range, in: laidOut.lines), accuracy: Self.geometryTolerance, "the box spans only its edges and text. \(context)")
        XCTAssertEqual(piece.rect.minX, line.origin.x + start.lowerBound, accuracy: Self.geometryTolerance, "the start edge is on the start cap side. \(context)")
        XCTAssertEqual(
            piece.rect.maxX - (line.origin.x + nodeText.upperBound),
            Self.defaultEdgeWidth,
            accuracy: Self.geometryTolerance,
            "the end edge pads the end cap side. \(context)"
        )
    }

    func testViewerEdgesReserveThePaddingOfTheSideTheyLandOn() throws {
        let themeJSON = Self.themeJSON(["paddingLeft": Self.paddingLeft, "paddingRight": Self.paddingRight])
        let cases = [
            EdgeWidthCase(name: "left-to-right", paragraph: Self.tagParagraph(), start: Self.paddingLeft, end: Self.paddingRight),
            EdgeWidthCase(name: "right-to-left", paragraph: Self.arabicParagraph(Self.arabicNodeText), start: Self.paddingRight, end: Self.paddingLeft)
        ]
        for testCase in cases {
            let laidOut = try nodeLayout(testCase.paragraph, width: Self.wideWidth, themeJSON: themeJSON)
            let context = "\(testCase.name): \(laidOut.description)"

            XCTAssertEqual(advance(of: laidOut.node.startEdge, in: laidOut.lines), testCase.start, accuracy: Self.geometryTolerance, "start edge. \(context)")
            XCTAssertEqual(advance(of: laidOut.endEdge, in: laidOut.lines), testCase.end, accuracy: Self.geometryTolerance, "end edge. \(context)")
            XCTAssertEqual(laidOut.pieces.first?.rect.width ?? 0, lineWidth(of: laidOut.node.range, in: laidOut.lines), accuracy: Self.geometryTolerance, "the box spans both edges. \(context)")
        }
    }

    func testViewerVerticalPaddingGrowsEveryNodeLine() throws {
        let width = try wrappingWidth()
        let paragraphs = [Self.nodeParagraph(Self.threeLineNodeText), Self.textParagraph(Self.textAfterNode)]
        func lines(_ padding: VerticalPadding) throws -> (layout: PreparedProseLayout, lines: [PreparedProseFragment]) {
            let style: [String: Any] = ["paddingTop": padding.top, "paddingBottom": padding.bottom]
            let layout = try prepare(try compiledDocument(paragraphs), width: width, themeJSON: Self.themeJSON(style))
            return (layout, layout.blocks.flatMap(\.fragments).filter { $0.kind == .text })
        }
        let unpadded = try lines(VerticalPadding(top: 0, bottom: 0))
        for padding in Self.verticalPaddingCases {
            let padded = try lines(padding)
            let pieces = padded.layout.blocks.flatMap(\.fragments).compactMap(\.inlineNodePiece)
            let context = "\(padding): unpadded \(unpadded.lines.map(\.bounds)) padded \(padded.lines.map(\.bounds)) pieces \(pieces)"
            let holdsNode = [true, true, true, false]

            XCTAssertEqual(padded.lines.count, holdsNode.count, context)
            XCTAssertEqual(unpadded.lines.count, holdsNode.count, context)
            for (index, pair) in zip(unpadded.lines, padded.lines).enumerated() {
                let growth = holdsNode[index] ? padding.top + padding.bottom : 0
                XCTAssertEqual(pair.1.bounds.height - pair.0.bounds.height, growth, accuracy: Self.geometryTolerance, "line \(index). \(context)")
                let baselineDrop = (pair.1.origin.y - pair.1.bounds.minY) - (pair.0.origin.y - pair.0.bounds.minY)
                XCTAssertEqual(baselineDrop, holdsNode[index] ? padding.top : 0, accuracy: Self.geometryTolerance, "baseline of line \(index). \(context)")
            }
            XCTAssertEqual(pieces.count, 3, context)
            for (piece, line) in zip(pieces, padded.lines) {
                XCTAssertGreaterThanOrEqual(piece.rect.minY, line.bounds.minY - Self.geometryTolerance, "piece top leaves its line \(line.bounds). \(context)")
                XCTAssertLessThanOrEqual(piece.rect.maxY, line.bounds.maxY + Self.geometryTolerance, "piece bottom leaves its line \(line.bounds). \(context)")
            }
        }
    }

    func testViewerDocumentWithoutNodesReadsNoEdgeAttributeOnAnyLine() throws {
        let width = try wrappingWidth()
        let plain = try compiledDocument(Self.textParagraph(Self.threeLineNodeText))
        let withNode = try compiledDocument(Self.nodeParagraph(Self.threeLineNodeText))
        let textClass: AnyClass = type(of: try attributedText(of: plain, themeJSON: nil).string)
        var plainLayout: PreparedProseLayout?

        let plainReads = try EdgeAttributeReadCapture.count(on: textClass) { plainLayout = try prepare(plain, width: width) }
        let nodeReads = try EdgeAttributeReadCapture.count(on: textClass) { _ = try prepare(withNode, width: width) }

        let lineCount = plainLayout?.blocks.flatMap(\.fragments).filter { $0.kind == .text }.count ?? 0
        XCTAssertGreaterThan(lineCount, 1, "the plain paragraph must wrap at width \(width)")
        XCTAssertGreaterThan(nodeReads, 0, "the capture must see edge reads when \(textClass) holds a node")
        XCTAssertEqual(plainReads, 0, "a document without nodes read the edge attribute \(plainReads) times over \(lineCount) lines")
    }

    func testViewerKeepsEdgesWithTheirTextAtEveryWrapWidth() throws {
        let document = try compiledDocument([Self.paragraph([
            Self.text(Self.wrapLeadingText),
            Self.tag(Self.wrapNodeText),
            Self.text(Self.wrapTrailingText)
        ])])
        var wrappedWidths = 0
        for width in Self.wrapSweepWidths {
            let layout = try prepare(document, width: width)
            let lines = layout.blocks.flatMap(\.fragments).filter { $0.kind == .text }.compactMap(\.line).map {
                let range = CTLineGetStringRange($0)
                return NSRange(location: range.location, length: range.length)
            }
            let start = (Self.wrapLeadingText as NSString).length
            let startEdge = NSRange(location: start, length: (InlineNodeEdgeWrapTests.startEdge as NSString).length)
            let nodeText = NSRange(location: NSMaxRange(startEdge), length: (Self.wrapNodeText as NSString).length)
            let endEdge = NSRange(location: NSMaxRange(nodeText), length: (InlineNodeEdgeWrapTests.endEdge as NSString).length)
            let firstTextLine = lines.first { NSLocationInRange(nodeText.location, $0) }
            let lastTextLine = lines.first { NSLocationInRange(NSMaxRange(nodeText) - 1, $0) }
            if firstTextLine != lastTextLine { wrappedWidths += 1 }

            XCTAssertEqual(firstTextLine.map { NSIntersectionRange($0, startEdge) }, startEdge, "width \(width): start edge separated. lines \(lines)")
            XCTAssertEqual(lastTextLine.map { NSIntersectionRange($0, endEdge) }, endEdge, "width \(width): end edge separated. lines \(lines)")
        }
        XCTAssertGreaterThan(wrappedWidths, 0, "the sweep must wrap the node at some widths")
    }

    func testViewerInteractionCoversEveryPieceIncludingPadding() throws {
        let style: [String: Any] = [
            "paddingLeft": Self.horizontalPadding,
            "paddingRight": Self.horizontalPadding,
            "paddingTop": Self.verticalPadding,
            "paddingBottom": Self.verticalPadding
        ]
        let laidOut = try nodeLayout(Self.tagParagraph(), width: Self.wideWidth, themeJSON: Self.themeJSON(style))
        let interaction = try XCTUnwrap(laidOut.layout.interactions.first { $0.kind == .inlineNode }, laidOut.description)

        XCTAssertEqual(laidOut.layout.interactions.count, 1, laidOut.description)
        XCTAssertEqual(interaction.rects, laidOut.pieces.map(\.rect), laidOut.description)
        XCTAssertEqual(interaction.docPos, Self.tagDocPos)
        XCTAssertEqual(interaction.label, Self.nodeText)
        XCTAssertEqual(interaction.visibleText, Self.nodeText)
        XCTAssertEqual(interaction.attrsJSON, Self.tagAttrsJSON)
        XCTAssertEqual(interaction.nodeType, Self.tagNodeType)

        let drawing = PreparedProseDrawingView(frame: CGRect(origin: .zero, size: laidOut.layout.size))
        drawing.install(layout: laidOut.layout)
        drawing.inlineNodeInteractionsEnabled = true
        let piece = try XCTUnwrap(laidOut.pieces.first)
        for point in [
            CGPoint(x: piece.rect.minX + Self.paddingProbeInset, y: piece.rect.midY),
            CGPoint(x: piece.rect.midX, y: piece.rect.minY + Self.paddingProbeInset),
            CGPoint(x: piece.rect.maxX - Self.paddingProbeInset, y: piece.rect.maxY - Self.paddingProbeInset)
        ] {
            XCTAssertEqual(drawing.interaction(at: point)?.kind, .inlineNode, "padding point \(point). \(laidOut.description)")
        }

        let wrapped = try nodeLayout(Self.nodeParagraph(Self.twoLineNodeText), width: try wrappingWidth(), themeJSON: Self.themeJSON(style))
        let wrappedInteraction = try XCTUnwrap(wrapped.layout.interactions.first { $0.kind == .inlineNode }, wrapped.description)
        XCTAssertEqual(wrappedInteraction.rects, wrapped.pieces.map(\.rect), wrapped.description)
        XCTAssertEqual(wrappedInteraction.rects.count, 2, wrapped.description)
    }

    func testViewerHasNoInlineNodeInteractionWhenDisabled() throws {
        let laidOut = try nodeLayout(Self.tagParagraph(), width: Self.wideWidth)
        let drawing = PreparedProseDrawingView(frame: CGRect(origin: .zero, size: laidOut.layout.size))
        let recorder = InlineNodePressRecorder()
        drawing.interactionDelegate = recorder
        drawing.install(layout: laidOut.layout)
        let center = try XCTUnwrap(laidOut.pieces.first).rect.center

        XCTAssertFalse(drawing.inlineNodeInteractionsEnabled, "presses are off until a handler is supplied")
        XCTAssertNil(drawing.interaction(at: center), laidOut.description)
        drawing.inlineNodeInteractionsEnabled = true
        XCTAssertEqual(drawing.interaction(at: center)?.kind, .inlineNode, laidOut.description)
        XCTAssertTrue(recorder.presses.isEmpty)
    }

    func testViewerAccessibilityElementIsActionableOnlyWithAHandler() throws {
        let laidOut = try nodeLayout(Self.tagParagraph(), width: Self.wideWidth)
        let drawing = PreparedProseDrawingView(frame: CGRect(origin: .zero, size: laidOut.layout.size))
        let recorder = InlineNodePressRecorder()
        drawing.interactionDelegate = recorder
        drawing.install(layout: laidOut.layout)
        drawing.inlineNodeInteractionsEnabled = true

        let enabled = try accessibilityElements(of: drawing)
        let context = "enabled labels \(enabled.map { $0.accessibilityLabel ?? "" })"
        let nodeElements = enabled.filter { $0.accessibilityLabel == Self.nodeText }
        XCTAssertEqual(nodeElements.count, 1, context)
        XCTAssertEqual(enabled.map { $0.accessibilityLabel ?? "" }, [Self.textBeforeNode, Self.nodeText, Self.textAfterNode], context)
        let nodeElement = try XCTUnwrap(nodeElements.first)
        XCTAssertTrue(nodeElement.accessibilityTraits.contains(.button), context)
        XCTAssertTrue(nodeElement.accessibilityActivate(), context)
        XCTAssertEqual(recorder.presses, [
            InlineNodePressRecorder.Press(nodeType: Self.tagNodeType, docPos: Self.tagDocPos, text: Self.nodeText, attrsJSON: Self.tagAttrsJSON)
        ])

        drawing.inlineNodeInteractionsEnabled = false
        let disabled = try accessibilityElements(of: drawing)
        let disabledLabels = disabled.map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(disabledLabels, [Self.textBeforeNode + Self.nodeText + Self.textAfterNode], "the node reads as part of the paragraph: \(disabledLabels)")
        XCTAssertTrue(disabled.allSatisfy { $0.accessibilityTraits.contains(.staticText) && !$0.accessibilityTraits.contains(.button) }, "\(disabledLabels)")
        XCTAssertFalse(disabled.contains { $0.accessibilityActivate() }, "\(disabledLabels)")
        for label in enabled.map({ $0.accessibilityLabel ?? "" }) + disabledLabels {
            XCTAssertTrue(label.unicodeScalars.allSatisfy { !Self.edgeScalars.contains($0) }, "an edge scalar is spoken in \(label.debugDescription)")
        }
        XCTAssertEqual(recorder.presses.count, 1)
    }

    func testViewerTableCellDrawsAndHitsInlineNodes() throws {
        let style: [String: Any] = [
            "backgroundColor": Self.opaqueRed,
            "paddingLeft": Self.horizontalPadding,
            "paddingRight": Self.horizontalPadding
        ]
        let cells: [[String: Any]] = [
            ["type": "table_cell", "content": [Self.tagParagraph()]],
            ["type": "table_cell", "content": [Self.textParagraph(Self.textAfterNode)]]
        ]
        let table: [String: Any] = ["type": "table", "content": [["type": "table_row", "content": cells]]]
        let layout = try prepare(try compiledDocument([table]), width: Self.wideWidth, themeJSON: Self.themeJSON(style))
        let drawing = PreparedProseDrawingView(frame: CGRect(origin: .zero, size: layout.size))
        let recorder = InlineNodePressRecorder()
        drawing.interactionDelegate = recorder
        drawing.install(layout: layout)
        drawing.inlineNodeInteractionsEnabled = true
        let surface = try XCTUnwrap(layout.blocks.compactMap(\.tableSurface).first)
        let cell = try XCTUnwrap(drawing.presentedTableCell(tableID: surface.identity, sourceIndex: 0))
        let piece = try XCTUnwrap(cell.content.blocks.flatMap(\.fragments).compactMap(\.inlineNodePiece).first, "the cell lays out a node box")
        let rect = piece.rect.offsetBy(dx: cell.contentBounds.minX, dy: cell.contentBounds.minY)
        let paddingPoint = CGPoint(x: rect.minX + Self.paddingProbeInset, y: rect.midY)
        let context = "cell content \(cell.contentBounds) piece \(piece) drawn at \(rect)"

        let interaction = try XCTUnwrap(drawing.interaction(at: paddingPoint), context)
        XCTAssertEqual(interaction.kind, .inlineNode, context)
        XCTAssertEqual(interaction.docPos, Self.cellTagDocPos, "absolute docPos in the cell. \(context)")
        XCTAssertEqual(interaction.label, Self.nodeText, context)
        XCTAssertEqual(interaction.attrsJSON, Self.tagAttrsJSON, context)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = try XCTUnwrap(UIGraphicsImageRenderer(size: drawing.bounds.size, format: format).image { _ in
            drawing.draw(drawing.bounds)
        }.cgImage)
        XCTAssertEqual(try rgba(image, paddingPoint), Self.redPixel, "the box paints in the cell. \(context)")
    }

    func testTogglingInteractionsWithUnchangedContentTakesEffect() throws {
        let source = try jsonString(["type": "doc", "content": [Self.tagParagraph()]])
        let harness = PREPPreparedProseViewerFabricEventHarness(
            source: source,
            configJSON: Self.config,
            themeJSON: "",
            surfaceID: Self.surfaceID,
            componentTag: Self.componentTag,
            leaseHandle: Self.leaseHandle,
            width: Self.wideWidth,
            scale: Self.displayScale
        )
        let drawing = try XCTUnwrap(harness.drawingView as? PreparedProseDrawingView)
        let layout = try XCTUnwrap(drawing.layout, "the harness installs the prepared layout")
        let center = try XCTUnwrap(layout.blocks.flatMap(\.fragments).compactMap(\.inlineNodePiece).first).rect.center

        XCTAssertNil(drawing.interaction(at: center), "the default prop is off")
        harness.setInlineNodeInteractionsEnabled(true)
        XCTAssertEqual(drawing.interaction(at: center)?.kind, .inlineNode, "on")
        harness.setInlineNodeInteractionsEnabled(false)
        XCTAssertNil(drawing.interaction(at: center), "off again with the same source")
        harness.setInlineNodeInteractionsEnabled(true)
        XCTAssertEqual(drawing.interaction(at: center)?.kind, .inlineNode, "on again with the same source")
        XCTAssertTrue(drawing.layout === layout, "toggling never replaces the prepared layout")
    }

    func testViewerFacadePressesNodesOnlyWithAHandlerAndRejectsNonObjectAttributes() throws {
        let viewer = ProseViewerView(frame: CGRect(x: 0, y: 0, width: Self.wideWidth, height: Self.facadeHeight))
        let delegate = PreparedProseLayoutTests.FailureRecordingDelegate()
        viewer.interactionDelegate = delegate
        XCTAssertTrue(viewer.apply(
            source: .json(try jsonString(["type": "doc", "content": [Self.tagParagraph()]])),
            configuration: ProseViewerConfiguration(configJSON: Self.config)
        ))
        viewer.layoutIfNeeded()
        let drawing = viewer.drawingViewForTesting
        let layout = try XCTUnwrap(drawing.layout, "the viewer installs a layout. errors \(delegate.errors)")
        let center = try XCTUnwrap(layout.blocks.flatMap(\.fragments).compactMap(\.inlineNodePiece).first).rect.center
        var presses: [ProseViewerInlineNode] = []

        XCTAssertNil(drawing.interaction(at: center), "no handler, no press")
        viewer.onPressInlineNode = { presses.append($0) }
        let interaction = try XCTUnwrap(drawing.interaction(at: center), "the handler turns presses on")
        XCTAssertEqual(interaction.kind, .inlineNode)
        XCTAssertTrue(viewer.activatePreparedInteractionForTesting(interaction))
        let press = try XCTUnwrap(presses.first)
        XCTAssertEqual(presses.count, 1)
        XCTAssertEqual(press.nodeType, Self.tagNodeType)
        XCTAssertEqual(press.docPos, Self.tagDocPos)
        XCTAssertEqual(press.text, Self.nodeText)
        XCTAssertEqual(press.attrs["id"] as? Int, Self.tagID, "\(press.attrs)")

        let invalid = PreparedProseInteraction(
            kind: .inlineNode,
            rects: interaction.rects,
            href: nil,
            visibleText: Self.nodeText,
            docPos: Self.tagDocPos,
            label: Self.nodeText,
            attrsJSON: Self.nonObjectAttrsJSON,
            nodeType: Self.tagNodeType
        )
        XCTAssertFalse(viewer.activatePreparedInteractionForTesting(invalid))
        XCTAssertEqual(presses.count, 1, "a press with non-object attributes is not delivered")
        let error = try XCTUnwrap(delegate.errors.last, "the failure reaches the delegate")
        XCTAssertEqual(error.domain, Self.viewerErrorDomain)
        XCTAssertEqual(error.code, Self.invalidInlineNodeAttributesCode)

        viewer.onPressInlineNode = nil
        XCTAssertNil(drawing.interaction(at: center), "clearing the handler turns presses off")
        XCTAssertFalse(viewer.activatePreparedInteractionForTesting(interaction))
        XCTAssertEqual(presses.count, 1)
    }

    private static func text(_ value: String) -> [String: Any] {
        ["type": "text", "text": value]
    }

    private static func tag(_ value: String) -> [String: Any] {
        ["type": tagNodeType, "attrs": ["id": tagID], "content": value.isEmpty ? [] : [text(value)]]
    }

    private static func paragraph(_ content: [[String: Any]]) -> [String: Any] {
        ["type": "paragraph", "content": content]
    }

    private static func tagParagraph() -> [String: Any] {
        paragraph([text(textBeforeNode), tag(nodeText), text(textAfterNode)])
    }

    private static func nodeParagraph(_ nodeText: String) -> [String: Any] {
        paragraph([tag(nodeText)])
    }

    private static func textParagraph(_ value: String) -> [String: Any] {
        paragraph([text(value)])
    }

    private static func arabicParagraph(_ nodeText: String) -> [String: Any] {
        paragraph([text(arabicTextBeforeNode), tag(nodeText), text(arabicTextAfterNode)])
    }

    private static func mixedDirectionParagraph() -> [String: Any] {
        paragraph([text(mixedDirectionTextBeforeNode), tag(arabicNodeText), text(mixedDirectionTextAfterNode)])
    }

    private static func themeJSON(_ style: [String: Any]) -> String {
        let theme: [String: Any] = ["version": 1, "inlineNodes": [tagNodeType: style]]
        let data = (try? JSONSerialization.data(withJSONObject: theme, options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func jsonString(_ object: [String: Any]) throws -> String {
        try XCTUnwrap(String(data: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8))
    }

    private func compiledDocument(_ paragraph: [String: Any]) throws -> ViewerDocument {
        try compiledDocument([paragraph])
    }

    private func compiledDocument(_ blocks: [[String: Any]]) throws -> ViewerDocument {
        var result = viewerCompile(request: FfiViewerCompileRequest(
            sourceKind: .json,
            source: try jsonString(["type": "doc", "content": blocks]),
            configJson: Self.config,
            imagesEnabled: true,
            mentionPrefix: nil
        ))
        if let error = result.error {
            throw ProseViewerError.compiler(domain: error.domain, code: error.code, message: error.message)
        }
        let compiled = try XCTUnwrap(result.value)
        result.value = nil
        return try ViewerDocument(compiled: compiled)
    }

    private func prepare(_ document: ViewerDocument, width: CGFloat, themeJSON: String? = nil) throws -> PreparedProseLayout {
        let key = ProseLayoutKey(
            semanticKey: document.semanticKey,
            widthPixels: Int((width * Self.displayScale).rounded()),
            themeDigest: themeJSON ?? "",
            nativeFontRevision: 0,
            fontEnvironmentRevision: 0,
            displayScale: Self.displayScale,
            attachmentRevision: 0,
            generationIdentity: "inline-node-fixture",
            semanticGenerationIdentity: "inline-node-fixture"
        )
        let layout = try CoreTextProseLayoutEngine().prepare(
            document: document.withPreparedTheme(PreparedProseTheme.resolve(themeJSON: themeJSON)),
            key: key,
            widthPoints: width,
            displayScale: Self.displayScale
        )
        XCTAssertNil(layout.error, "preparation failed: \(String(describing: layout.error))")
        return layout
    }

    private func nodeLayout(_ paragraph: [String: Any], width: CGFloat, themeJSON: String? = nil) throws -> NodeLayout {
        let document = try compiledDocument(paragraph)
        let attributed = try attributedText(of: document, themeJSON: themeJSON)
        let node = try XCTUnwrap(attributed.inlineNodes.first, "the block holds a node: \(document.blocks)")
        return NodeLayout(layout: try prepare(document, width: width, themeJSON: themeJSON), text: attributed.string, node: node)
    }

    private func attributedText(of document: ViewerDocument, themeJSON: String?) throws -> PreparedAttributedBlock {
        let theme = PreparedProseTheme.resolve(themeJSON: themeJSON)
        let block = try XCTUnwrap(document.blocks.first)
        return CoreTextProseLayoutEngine().makeAttributedString(
            block.inlines,
            paint: theme.paint(for: block),
            theme: theme,
            warningSemanticGeneration: "inline-node-fixture",
            paragraphSpacing: 0,
            ancestors: [block.nodeType]
        )
    }

    private func wrappingWidth() throws -> CGFloat {
        let theme = PreparedProseTheme.resolve(themeJSON: nil)
        let font = theme.paint(for: try XCTUnwrap(try compiledDocument(Self.tagParagraph()).blocks.first)).font
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: String(repeating: Self.wrappingCharacter, count: Self.charactersPerLine),
            attributes: [.font: font]
        ))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + Self.defaultEdgeWidth + Self.lineFitSlack
    }

    private func glyphs(of characters: NSRange, in line: CTLine) -> [(x: CGFloat, advance: CGFloat)] {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).flatMap { run -> [(x: CGFloat, advance: CGFloat)] in
            let count = CTRunGetGlyphCount(run)
            var indices = [CFIndex](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
            return (0..<count).filter { NSLocationInRange(indices[$0], characters) }.map { (positions[$0].x, advances[$0].width) }
        }
    }

    private func glyphExtent(of characters: NSRange, in line: CTLine?) -> ClosedRange<CGFloat>? {
        guard let line else { return nil }
        let matched = glyphs(of: characters, in: line)
        guard let lower = matched.map(\.x).min(), let upper = matched.map({ $0.x + $0.advance }).max() else { return nil }
        return lower...upper
    }

    private func advance(of characters: NSRange, in lines: [CTLine]) -> CGFloat {
        lines.flatMap { glyphs(of: characters, in: $0) }.reduce(0) { $0 + $1.advance }
    }

    private func lineWidth(of characters: NSRange, in lines: [CTLine]) -> CGFloat {
        lines.compactMap { glyphExtent(of: characters, in: $0) }.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    }

    private func accessibilityElements(of drawing: PreparedProseDrawingView) throws -> [UIAccessibilityElement] {
        try (0..<drawing.accessibilityElementCount()).map { index in
            try XCTUnwrap(drawing.accessibilityElement(at: index) as? UIAccessibilityElement, "element \(index)")
        }
    }

    private func rgba(_ image: CGImage, _ point: CGPoint) throws -> [UInt8] {
        let bytesPerRow = image.width * Self.bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * image.height)
        let context = try XCTUnwrap(CGContext(
            data: &pixels,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let offset = Int(point.y) * bytesPerRow + Int(point.x) * Self.bytesPerPixel
        return Array(pixels[offset..<(offset + Self.bytesPerPixel)])
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
