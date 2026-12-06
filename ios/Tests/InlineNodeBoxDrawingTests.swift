import UIKit
import XCTest

final class InlineNodeBoxDrawingTests: XCTestCase {
    private static let editorHeight: CGFloat = 400
    private static let wideTextWidth: CGFloat = 300
    private static let geometryTolerance: CGFloat = 0.5
    private static let textBeforeNode = "ab"
    private static let nodeText = "xy"
    private static let secondNodeText = "zw"
    private static let textAfterNode = "cd"
    private static let wrappingCharacter = "x"
    private static let charactersPerLine = 20
    private static let twoLineNodeText = String(repeating: wrappingCharacter, count: 30)
    private static let threeLineNodeText = String(repeating: wrappingCharacter, count: 50)
    private static let spacedNodeFirstWord = "xxxx"
    private static let spacedNodeText = spacedNodeFirstWord + " yyyy"
    private static let spacedLineTextWithoutEdges = spacedNodeFirstWord + " yy"
    private static let insertedText = "ab"
    private static let wordSeparator = " "
    private static let introText = "intro"
    private static let fillerText = "filler"
    private static let fillerParagraphCount = 40
    private static let highlightProbeText = "        "
    private static let translucentWhite = "#ffffff80"
    private static let opaqueWhite = "#ffffffff"
    private static let transparentWhite = "#ffffff00"
    private static let channelTolerance = 2
    private static let arabicTextBeforeNode = "\u{0627}\u{0628}"
    private static let arabicNodeText = "\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}"
    private static let arabicTextAfterNode = "\u{062C}\u{062F}"
    private static let mixedDirectionTextBeforeNode = textBeforeNode + wordSeparator + arabicTextBeforeNode
    private static let mixedDirectionTextAfterNode = wordSeparator + textAfterNode
    private static let solidNodeText = "\u{2588}\u{2588}"
    private static let paddingLeft: CGFloat = 5
    private static let paddingRight: CGFloat = 7
    private static let defaultEdgeWidth: CGFloat = 4
    private static let unboundedExtent: CGFloat = 10_000
    private static let verticalPaddingCases = [
        VerticalPadding(top: 0, bottom: 8),
        VerticalPadding(top: 3, bottom: 5),
        VerticalPadding(top: 6, bottom: 6)
    ]
    private static let selectionEdgePadding: CGFloat = 10
    private static let opaqueRed = "#ff0000ff"
    private static let opaqueGreen = "#00ff00ff"
    private static let opaqueBlue = "#0000ffff"
    private static let opaqueBlack = "#000000ff"
    private static let redPixel: [UInt8] = [255, 0, 0, 255]
    private static let greenPixel: [UInt8] = [0, 255, 0, 255]
    private static let bluePixel: [UInt8] = [0, 0, 255, 255]
    private static let blackPixel: [UInt8] = [0, 0, 0, 255]
    private static let clearPixel: [UInt8] = [0, 0, 0, 0]
    private static let bytesPerPixel = 4
    private static let slicedPieceSize = CGSize(width: 40, height: 20)
    private static let slicedBorderWidth: CGFloat = 2
    private static let slicedCornerRadius: CGFloat = 8
    private static let cornerKeys = ["borderTopLeftRadius", "borderTopRightRadius", "borderBottomRightRadius", "borderBottomLeftRadius"]

    private var startEdgeLength: Int { (InlineNodeEdgeWrapTests.startEdge as NSString).length }
    private var endEdgeLength: Int { (InlineNodeEdgeWrapTests.endEdge as NSString).length }

    func testSingleLineNodeHasOnePieceWithBothCaps() throws {
        let textView = try editor(Self.tagDocument(), style: [:], textWidth: Self.wideTextWidth)
        let node = try onlyNodeRange(in: textView)
        let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
        let context = describe(pieces, node: node, in: textView)

        XCTAssertEqual(pieces.count, 1, context)
        let piece = try XCTUnwrap(pieces.first, context)
        XCTAssertTrue(piece.hasStartCap, context)
        XCTAssertTrue(piece.hasEndCap, context)
        XCTAssertFalse(piece.isRightToLeft, context)
        XCTAssertEqual(piece.rect.minX, glyphOrigin(ofCharacterAt: node.location, in: textView).x, accuracy: Self.geometryTolerance, "start edge origin. \(context)")
        XCTAssertEqual(piece.rect.maxX, glyphBounds(of: endEdge(of: node), in: textView).maxX, accuracy: Self.geometryTolerance, "end edge max x. \(context)")
    }

    func testTwoLineNodeHasStartCapThenEndCap() throws {
        let textView = try editor(Self.wrappedNodeDocument(Self.twoLineNodeText), style: [:], textWidth: lineWidth(in: EditorTextView()))
        let node = try onlyNodeRange(in: textView)
        let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
        let context = describe(pieces, node: node, in: textView)

        XCTAssertEqual(pieces.map { [$0.hasStartCap, $0.hasEndCap] }, [[true, false], [false, true]], context)
        guard pieces.count == 2 else { return }
        let manager = textView.layoutManager
        var firstLine = NSRange()
        manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: node.location), effectiveRange: &firstLine)
        let nodeGlyphs = manager.glyphRange(forCharacterRange: node, actualCharacterRange: nil)
        let lastNodeGlyphOnFirstLine = min(NSMaxRange(firstLine), NSMaxRange(nodeGlyphs)) - 1
        let lastNodeGlyphBounds = glyphBounds(ofGlyphs: NSRange(location: lastNodeGlyphOnFirstLine, length: 1), in: textView)
        XCTAssertEqual(pieces[0].rect.maxX, lastNodeGlyphBounds.maxX, accuracy: Self.geometryTolerance, "first piece ends at the last node glyph of line 1. \(context)")
        let secondLineStart = manager.characterIndexForGlyph(at: NSMaxRange(firstLine))
        XCTAssertEqual(pieces[1].rect.minX, glyphOrigin(ofCharacterAt: secondLineStart, in: textView).x, accuracy: Self.geometryTolerance, "second piece starts at the line's first glyph. \(context)")
    }

    func testThreeLineNodeMiddlePieceHasNoCaps() throws {
        let textView = try editor(Self.wrappedNodeDocument(Self.threeLineNodeText), style: [:], textWidth: lineWidth(in: EditorTextView()))
        let node = try onlyNodeRange(in: textView)
        let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)

        XCTAssertEqual(
            pieces.map { [$0.hasStartCap, $0.hasEndCap] },
            [[true, false], [false, false], [false, true]],
            describe(pieces, node: node, in: textView)
        )
    }

    func testWrapAtASpaceInsideTheNodeEndsThePieceAtTheWordBeforeIt() throws {
        let measuring = EditorTextView()
        let width = Self.defaultEdgeWidth + measuredWidth(Self.spacedLineTextWithoutEdges, in: measuring)
        let textView = try editor(Self.wrappedNodeDocument(Self.spacedNodeText), style: [:], textWidth: width)
        let node = try onlyNodeRange(in: textView)
        let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
        let context = describe(pieces, node: node, in: textView)

        XCTAssertEqual(pieces.count, 2, context)
        let firstWord = NSRange(location: NSMaxRange(startEdge(of: node)), length: (Self.spacedNodeFirstWord as NSString).length)
        XCTAssertEqual(pieces.first?.rect.maxX ?? 0, glyphBounds(of: firstWord, in: textView).maxX, accuracy: Self.geometryTolerance, "the wrapped space is not boxed. \(context)")
    }

    func testRightToLeftNodePutsTheStartCapOnTheRight() throws {
        let textView = try editor(Self.arabicDocument(), style: [:], textWidth: Self.wideTextWidth)
        let node = try onlyNodeRange(in: textView)
        let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
        let context = describe(pieces, node: node, in: textView)

        let piece = try XCTUnwrap(pieces.first, context)
        XCTAssertEqual(pieces.count, 1, context)
        XCTAssertTrue(piece.isRightToLeft, context)
        XCTAssertTrue(piece.hasStartCap && piece.hasEndCap, context)
        XCTAssertEqual(piece.rect.maxX, glyphBounds(of: startEdge(of: node), in: textView).maxX, accuracy: Self.geometryTolerance, "start edge on the right. \(context)")
        XCTAssertEqual(piece.rect.minX, glyphBounds(of: endEdge(of: node), in: textView).minX, accuracy: Self.geometryTolerance, "end edge on the left. \(context)")
    }

    func testMixedDirectionNodeBoxCoversOnlyTheNode() throws {
        let textView = try editor(Self.mixedDirectionDocument(), style: [:], textWidth: Self.wideTextWidth)
        let node = try onlyNodeRange(in: textView)
        let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
        let arabicBeforeNodeLength = (Self.arabicTextBeforeNode as NSString).length
        let preceding = glyphBounds(of: NSRange(location: node.location - arabicBeforeNodeLength, length: arabicBeforeNodeLength), in: textView)
        let nodeText = glyphBounds(of: NSRange(location: NSMaxRange(startEdge(of: node)), length: (Self.arabicNodeText as NSString).length), in: textView)
        let startGlyph = EditorInlineNodeEdgeTypesetting.firstGlyphRange(in: textView.textStorage, edgeRange: startEdge(of: node))
        let start = glyphBounds(of: startGlyph, in: textView)
        let context = "text before node \(preceding) node text \(nodeText) start edge \(start). \(describe(pieces, node: node, in: textView))"

        XCTAssertEqual(pieces.count, 1, context)
        let piece = try XCTUnwrap(pieces.first, context)
        XCTAssertFalse(piece.isRightToLeft, context)
        XCTAssertLessThanOrEqual(
            min(piece.rect.maxX, preceding.maxX) - max(piece.rect.minX, preceding.minX),
            Self.geometryTolerance,
            "the box covers none of the text before the node. \(context)"
        )
        XCTAssertEqual(piece.rect.width, nodeText.width + 2 * Self.defaultEdgeWidth, accuracy: Self.geometryTolerance, "the box spans only its edges and text. \(context)")
        XCTAssertEqual(piece.rect.minX, start.minX, accuracy: Self.geometryTolerance, "the start edge is on the start cap side. \(context)")
        XCTAssertEqual(piece.rect.maxX - nodeText.maxX, Self.defaultEdgeWidth, accuracy: Self.geometryTolerance, "the end edge pads the end cap side. \(context)")
    }

    func testEdgesReserveThePaddingOfTheSideTheyLandOn() throws {
        let style: [String: Any] = ["paddingLeft": Self.paddingLeft, "paddingRight": Self.paddingRight]
        let cases = [
            EdgeWidthCase(name: "left-to-right", elements: Self.tagDocument(), start: Self.paddingLeft, end: Self.paddingRight),
            EdgeWidthCase(name: "right-to-left", elements: Self.arabicDocument(), start: Self.paddingRight, end: Self.paddingLeft)
        ]
        for testCase in cases {
            let textView = try editor(testCase.elements, style: style, textWidth: Self.wideTextWidth)
            let node = try onlyNodeRange(in: textView)
            let context = "\(testCase.name): \(describe(textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node), node: node, in: textView))"

            XCTAssertEqual(glyphBounds(of: startEdge(of: node), in: textView).width, testCase.start, accuracy: Self.geometryTolerance, "start edge. \(context)")
            XCTAssertEqual(glyphBounds(of: endEdge(of: node), in: textView).width, testCase.end, accuracy: Self.geometryTolerance, "end edge. \(context)")
        }
    }

    func testVerticalPaddingGrowsEveryLineTheNodeOccupies() throws {
        let elements = Self.wrappedNodeDocument(Self.threeLineNodeText) + RenderBridgeTests.paragraph([RenderBridgeTests.textRun(Self.textAfterNode)])
        let width = lineWidth(in: EditorTextView())
        func layout(_ padding: VerticalPadding) throws -> PaddedLayout {
            let textView = try editor(elements, style: padding.style, textWidth: width)
            let node = try onlyNodeRange(in: textView)
            let manager = textView.layoutManager
            var lines: [(rect: CGRect, holdsNode: Bool)] = []
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, _, _, glyphs, _ in
                let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                lines.append((rect, NSIntersectionRange(characters, node).length > 0))
            }
            let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
            return PaddedLayout(lines: lines, pieces: pieces, context: describe(pieces, node: node, in: textView))
        }
        let unpadded = try layout(VerticalPadding(top: 0, bottom: 0))
        for padding in Self.verticalPaddingCases {
            let padded = try layout(padding)
            let context = "\(padding): unpadded \(unpadded.lines.map(\.rect)) padded \(padded.lines.map(\.rect)) \(padded.context)"

            XCTAssertEqual(padded.lines.map(\.holdsNode), [true, true, true, false], context)
            XCTAssertEqual(unpadded.lines.map(\.holdsNode), padded.lines.map(\.holdsNode), context)
            for (index, line) in zip(unpadded.lines, padded.lines).enumerated() {
                let growth = line.1.holdsNode ? padding.top + padding.bottom : 0
                XCTAssertEqual(line.1.rect.height - line.0.rect.height, growth, accuracy: Self.geometryTolerance, "line \(index). \(context)")
            }
            let nodeLines = padded.lines.filter(\.holdsNode).map(\.rect)
            XCTAssertEqual(padded.pieces.count, nodeLines.count, context)
            for (piece, line) in zip(padded.pieces, nodeLines) {
                XCTAssertTrue(
                    line.insetBy(dx: -Self.unboundedExtent, dy: -Self.geometryTolerance).contains(piece.rect),
                    "piece \(piece.rect) leaves its line \(line). \(context)"
                )
            }
        }
    }

    func testBackToBackNodesDrawTwoBoxes() throws {
        let elements = RenderBridgeTests.paragraph(
            [RenderBridgeTests.textRun(Self.textBeforeNode)]
                + RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(Self.nodeText)])
                + RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(Self.secondNodeText)])
                + [RenderBridgeTests.textRun(Self.textAfterNode)]
        )
        let textView = try editor(elements, style: [:], textWidth: Self.wideTextWidth)
        let nodes = nodeRanges(in: textView)
        XCTAssertEqual(nodes.count, 2, "\(textView.textStorage)")
        guard nodes.count == 2 else { return }
        let first = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: nodes[0])
        let second = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: nodes[1])
        let context = "first \(describe(first, node: nodes[0], in: textView)) second \(describe(second, node: nodes[1], in: textView))"

        XCTAssertEqual(first.count, 1, context)
        XCTAssertEqual(second.count, 1, context)
        guard let firstRect = first.first?.rect, let secondRect = second.first?.rect else { return }
        XCTAssertFalse(firstRect.intersects(secondRect), context)
        XCTAssertEqual(firstRect.maxX, secondRect.minX, accuracy: Self.geometryTolerance, context)
    }

    func testSelectionTintShowsOverTheBoxAndUnderTheText() throws {
        let style: [String: Any] = [
            "backgroundColor": Self.opaqueRed,
            "color": Self.opaqueBlue,
            "paddingLeft": Self.selectionEdgePadding,
            "paddingRight": Self.selectionEdgePadding
        ]
        let elements = RenderBridgeTests.paragraph(
            [RenderBridgeTests.textRun(Self.textBeforeNode)]
                + RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(Self.solidNodeText)])
                + [RenderBridgeTests.textRun(Self.textAfterNode)]
        )
        try withHostedEditor(elements, style: style) { textView, probe in
            XCTAssertTrue(textView.becomeFirstResponder())
            textView.selectedRange = NSRange(location: 0, length: 0)
            _ = displayedGlyphRanges(of: textView, probe: probe)
            let node = try onlyNodeRange(in: textView)
            let piece = try XCTUnwrap(textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node).first)
            let boxPoint = CGPoint(x: glyphBounds(of: startEdge(of: node), in: textView).midX, y: piece.rect.midY)
            let nodeTextRange = NSRange(location: NSMaxRange(startEdge(of: node)), length: (Self.solidNodeText as NSString).length)
            let unselected = try paint(textView, probe: probe)
            let textPoint = try XCTUnwrap(
                firstPoint(of: Self.bluePixel, in: unselected, within: glyphBounds(of: nodeTextRange, in: textView)),
                "no solid text pixel inside \(glyphBounds(of: nodeTextRange, in: textView))"
            )
            XCTAssertEqual(unselected.pixel(at: boxPoint), Self.redPixel, "unselected box at \(boxPoint)")

            textView.selectedRange = node
            let redrawn = displayedGlyphRanges(of: textView, probe: probe)
            let nodeGlyphs = textView.layoutManager.glyphRange(forCharacterRange: node, actualCharacterRange: nil)
            XCTAssertTrue(
                redrawn.contains { NSIntersectionRange($0, nodeGlyphs) == nodeGlyphs },
                "selecting the node must redraw it; redrawn glyph ranges \(redrawn), node glyphs \(nodeGlyphs)"
            )
            let selected = try paint(textView, probe: probe)
            let tinted = selected.pixel(at: boxPoint)
            XCTAssertNotEqual(tinted, Self.redPixel, "the selection tint must show over the box at \(boxPoint)")
            XCTAssertNotEqual(tinted, Self.clearPixel, "the box must still paint under the tint at \(boxPoint)")
            XCTAssertEqual(selected.pixel(at: textPoint), Self.bluePixel, "the text must draw over the tint at \(textPoint)")
        }
    }

    func testBoxRedrawsWhenOnlyTheThemeChanges() throws {
        let elements = Self.tagDocument()
        try withHostedEditor(elements, style: ["backgroundColor": Self.opaqueRed]) { textView, probe in
            let textBefore = textView.textStorage.string
            let node = try onlyNodeRange(in: textView)
            let boxPoint = CGPoint(x: glyphBounds(of: startEdge(of: node), in: textView).midX, y: try XCTUnwrap(
                textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node).first
            ).rect.midY)
            XCTAssertEqual(try paint(textView, probe: probe).pixel(at: boxPoint), Self.redPixel)

            textView.theme = RenderBridgeTests.tagTheme(["backgroundColor": Self.opaqueGreen])
            textView.applyRenderJSON(try renderJSON(elements))
            textView.layoutIfNeeded()
            let redrawn = displayedGlyphRanges(of: textView, probe: probe)

            XCTAssertEqual(textView.textStorage.string, textBefore)
            let nodeGlyphs = textView.layoutManager.glyphRange(forCharacterRange: node, actualCharacterRange: nil)
            XCTAssertTrue(redrawn.contains { NSIntersectionRange($0, nodeGlyphs) == nodeGlyphs }, "redrawn \(redrawn), node glyphs \(nodeGlyphs)")
            XCTAssertEqual(try paint(textView, probe: probe).pixel(at: boxPoint), Self.greenPixel)
        }
    }

    func testEditingBeforeAWrappedNodeRedrawsEveryPiece() throws {
        try assertEditRedrawsEveryPiece(insertingAfterTheNode: false)
    }

    func testEditingAfterAWrappedNodeRedrawsItsEarlierPieces() throws {
        try assertEditRedrawsEveryPiece(insertingAfterTheNode: true)
    }

    func testSelectionTintInsideABoxMatchesTheHighlightOutsideIt() throws {
        let elements = RenderBridgeTests.paragraph(
            [RenderBridgeTests.textRun(Self.highlightProbeText)]
                + RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(Self.solidNodeText)])
                + [RenderBridgeTests.textRun(Self.highlightProbeText)]
        )
        for background in [Self.translucentWhite, Self.opaqueWhite, Self.transparentWhite] {
            let style: [String: Any] = [
                "backgroundColor": background,
                "paddingLeft": Self.selectionEdgePadding,
                "paddingRight": Self.selectionEdgePadding
            ]
            try withHostedEditor(elements, style: style) { textView, _ in
                XCTAssertTrue(textView.becomeFirstResponder())
                textView.selectedRange = NSRange(location: 0, length: textView.textStorage.length)
                let node = try onlyNodeRange(in: textView)
                let piece = try XCTUnwrap(textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node).first)
                let inside = CGPoint(x: glyphBounds(of: startEdge(of: node), in: textView).midX, y: piece.rect.midY)
                let outside = CGPoint(x: glyphBounds(of: NSRange(location: node.location / 2, length: 1), in: textView).midX, y: piece.rect.midY)
                let tint = textView.tintColor ?? .systemBlue
                let highlight = tint.withAlphaComponent(tint.cgColor.alpha * EditorLayoutManager.inlineNodeSelectionTintAlpha)
                let manager = textView.layoutManager
                let size = CGSize(width: textView.textContainer.size.width, height: manager.usedRect(for: textView.textContainer).maxY)
                let bitmap = try paintedBitmap(size: size) { context in
                    context.setFillColor(UIColor.white.cgColor)
                    context.fill(CGRect(origin: .zero, size: size))
                    context.setFillColor(highlight.cgColor)
                    context.fill(CGRect(origin: .zero, size: size))
                    UIGraphicsPushContext(context)
                    manager.drawGlyphs(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs), at: .zero)
                    UIGraphicsPopContext()
                }
                let insidePixel = bitmap.pixel(at: inside)
                let outsidePixel = bitmap.pixel(at: outside)
                let context = "box \(background): inside \(inside) \(insidePixel), outside \(outside) \(outsidePixel)"
                XCTAssertEqual(insidePixel.count, outsidePixel.count, context)
                for (insideChannel, outsideChannel) in zip(insidePixel, outsidePixel) {
                    XCTAssertLessThanOrEqual(abs(Int(insideChannel) - Int(outsideChannel)), Self.channelTolerance, context)
                }
            }
        }
    }

    func testEdgeWidthsFollowAnEditThatChangesTheParagraphDirection() throws {
        let style: [String: Any] = ["paddingLeft": Self.paddingLeft, "paddingRight": Self.paddingRight]
        let textView = try editor(Self.tagDocument(), style: style, textWidth: Self.wideTextWidth)
        let node = try onlyNodeRange(in: textView)
        XCTAssertEqual(glyphBounds(of: startEdge(of: node), in: textView).width, Self.paddingLeft, accuracy: Self.geometryTolerance)

        let nodeText = NSRange(location: NSMaxRange(startEdge(of: node)), length: (Self.nodeText as NSString).length)
        let replacements = [
            (NSRange(location: NSMaxRange(node), length: (Self.textAfterNode as NSString).length), Self.arabicTextAfterNode),
            (nodeText, Self.arabicTextBeforeNode),
            (NSRange(location: 0, length: (Self.textBeforeNode as NSString).length), Self.arabicTextBeforeNode)
        ]
        for (range, text) in replacements {
            textView.textStorage.replaceCharacters(in: range, with: text)
        }
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let context = describe(textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node), node: node, in: textView)

        XCTAssertEqual(try onlyNodeRange(in: textView), node, context)
        XCTAssertEqual(glyphBounds(of: startEdge(of: node), in: textView).width, Self.paddingRight, accuracy: Self.geometryTolerance, "start edge. \(context)")
        XCTAssertEqual(glyphBounds(of: endEdge(of: node), in: textView).width, Self.paddingLeft, accuracy: Self.geometryTolerance, "end edge. \(context)")
    }

    func testCaretBesideAPaddedNodeKeepsFontHeight() throws {
        let plainText = Self.textBeforeNode + Self.nodeText + Self.textAfterNode
        let plain = try editor(RenderBridgeTests.paragraph([RenderBridgeTests.textRun(plainText)]), style: [:], textWidth: Self.wideTextWidth)
        let afterPlainNodeText = ((Self.textBeforeNode + Self.nodeText) as NSString).length
        let plainCaret = try caretRect(at: afterPlainNodeText, in: plain)
        let plainLine = plain.layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        for padding in Self.verticalPaddingCases {
            let padded = try editor(Self.tagDocument(), style: padding.style, textWidth: Self.wideTextWidth)
            let node = try onlyNodeRange(in: padded)
            let paddedCaret = try caretRect(at: NSMaxRange(node), in: padded)
            let paddedLine = padded.layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let context = "\(padding): padded caret \(paddedCaret) line \(paddedLine); plain caret \(plainCaret) line \(plainLine)"

            XCTAssertEqual(paddedLine.height - plainLine.height, padding.top + padding.bottom, accuracy: Self.geometryTolerance, context)
            XCTAssertEqual(paddedCaret.height, plainCaret.height, accuracy: Self.geometryTolerance, context)
            XCTAssertTrue(paddedLine.insetBy(dx: 0, dy: -Self.geometryTolerance).contains(paddedCaret.offsetBy(dx: -padded.textContainerInset.left, dy: -padded.textContainerInset.top)), context)
        }
    }

    func testSlicedPieceStrokesAndRoundsOnlyItsCappedSides() throws {
        var values: [String: Any] = [
            "backgroundColor": Self.opaqueRed,
            "borderWidth": Self.slicedBorderWidth,
            "borderColor": Self.opaqueBlack
        ]
        for key in Self.cornerKeys { values[key] = Self.slicedCornerRadius }
        let box = EditorStyleBox(values)
        let rect = CGRect(origin: .zero, size: Self.slicedPieceSize)
        let left = CGPoint(x: 0, y: rect.midY)
        let right = CGPoint(x: rect.maxX - 1, y: rect.midY)
        let topLeft = CGPoint.zero
        let topRight = CGPoint(x: rect.maxX - 1, y: 0)
        let cases = [
            SlicedPieceCase(name: "left-to-right start", piece: EditorInlineNodeBoxPiece(rect: rect, hasStartCap: true, hasEndCap: false, isRightToLeft: false),
                expected: [(left, Self.blackPixel), (right, Self.redPixel), (topLeft, Self.clearPixel), (topRight, Self.blackPixel)]),
            SlicedPieceCase(name: "left-to-right end", piece: EditorInlineNodeBoxPiece(rect: rect, hasStartCap: false, hasEndCap: true, isRightToLeft: false),
                expected: [(left, Self.redPixel), (right, Self.blackPixel), (topLeft, Self.blackPixel), (topRight, Self.clearPixel)]),
            SlicedPieceCase(name: "right-to-left start", piece: EditorInlineNodeBoxPiece(rect: rect, hasStartCap: true, hasEndCap: false, isRightToLeft: true),
                expected: [(left, Self.redPixel), (right, Self.blackPixel), (topLeft, Self.blackPixel), (topRight, Self.clearPixel)]),
            SlicedPieceCase(name: "middle", piece: EditorInlineNodeBoxPiece(rect: rect, hasStartCap: false, hasEndCap: false, isRightToLeft: false),
                expected: [(left, Self.redPixel), (right, Self.redPixel), (topLeft, Self.blackPixel), (topRight, Self.blackPixel)]),
            SlicedPieceCase(name: "both caps", piece: EditorInlineNodeBoxPiece(rect: rect, hasStartCap: true, hasEndCap: true, isRightToLeft: false),
                expected: [(left, Self.blackPixel), (right, Self.blackPixel), (topLeft, Self.clearPixel), (topRight, Self.clearPixel)])
        ]
        for testCase in cases {
            let bitmap = try paintedBitmap(size: Self.slicedPieceSize) { box.drawSliced(testCase.piece, in: $0) }
            for (point, pixel) in testCase.expected {
                XCTAssertEqual(bitmap.pixel(at: point), pixel, "\(testCase.name) at \(point)")
            }
        }
    }

    private struct PaddedLayout {
        let lines: [(rect: CGRect, holdsNode: Bool)]
        let pieces: [EditorInlineNodeBoxPiece]
        let context: String
    }

    private struct VerticalPadding: CustomStringConvertible {
        let top: CGFloat
        let bottom: CGFloat

        var style: [String: Any] { ["paddingTop": top, "paddingBottom": bottom] }
        var description: String { "padding top \(top) bottom \(bottom)" }
    }

    private struct EdgeWidthCase {
        let name: String
        let elements: [[String: Any]]
        let start: CGFloat
        let end: CGFloat
    }

    private struct SlicedPieceCase {
        let name: String
        let piece: EditorInlineNodeBoxPiece
        let expected: [(CGPoint, [UInt8])]
    }

    private struct Bitmap {
        let data: Data
        let width: Int

        func pixel(at point: CGPoint) -> [UInt8] {
            let offset = (Int(point.y) * width + Int(point.x)) * InlineNodeBoxDrawingTests.bytesPerPixel
            guard offset >= 0, offset + InlineNodeBoxDrawingTests.bytesPerPixel <= data.count else { return [] }
            return Array(data[offset..<(offset + InlineNodeBoxDrawingTests.bytesPerPixel)])
        }
    }

    private static func tagDocument() -> [[String: Any]] {
        RenderBridgeTests.paragraph(
            [RenderBridgeTests.textRun(textBeforeNode)]
                + RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(nodeText)])
                + [RenderBridgeTests.textRun(textAfterNode)]
        )
    }

    private static func arabicDocument() -> [[String: Any]] {
        RenderBridgeTests.paragraph(
            [RenderBridgeTests.textRun(arabicTextBeforeNode)]
                + RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(arabicNodeText)])
                + [RenderBridgeTests.textRun(arabicTextAfterNode)]
        )
    }

    private static func mixedDirectionDocument() -> [[String: Any]] {
        RenderBridgeTests.paragraph(
            [RenderBridgeTests.textRun(mixedDirectionTextBeforeNode)]
                + RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(arabicNodeText)])
                + [RenderBridgeTests.textRun(mixedDirectionTextAfterNode)]
        )
    }

    private static func wrappedNodeDocument(_ text: String) -> [[String: Any]] {
        RenderBridgeTests.paragraph(RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(text)]))
    }

    private static func tallWrappedNodeDocument() -> [[String: Any]] {
        RenderBridgeTests.paragraph([RenderBridgeTests.textRun(introText)])
            + RenderBridgeTests.paragraph(
                RenderBridgeTests.inlineNode([RenderBridgeTests.textRun(twoLineNodeText)])
                    + [RenderBridgeTests.textRun(wordSeparator + textAfterNode)]
            )
            + (0..<fillerParagraphCount).flatMap { _ in RenderBridgeTests.paragraph([RenderBridgeTests.textRun(fillerText)]) }
    }

    private func assertEditRedrawsEveryPiece(
        insertingAfterTheNode: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        try withHostedEditor(Self.tallWrappedNodeDocument(), style: [:], textWidth: lineWidth(in: EditorTextView())) { textView, probe in
            let nodeBefore = try onlyNodeRange(in: textView)
            let insertion = insertingAfterTheNode ? NSMaxRange(nodeBefore) + (Self.wordSeparator as NSString).length : nodeBefore.location
            let piecesBefore = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: nodeBefore)
            XCTAssertEqual(piecesBefore.count, 2, describe(piecesBefore, node: nodeBefore, in: textView), file: file, line: line)

            var invalidated: [NSRange] = []
            probe.onInvalidateDisplay = { invalidated.append($0) }
            let inserted = NSAttributedString(string: Self.insertedText, attributes: [.font: textView.baseFont])
            textView.textStorage.replaceCharacters(in: NSRange(location: insertion, length: 0), with: inserted)
            probe.onInvalidateDisplay = nil
            textView.layoutManager.ensureLayout(for: textView.textContainer)

            let node = try onlyNodeRange(in: textView)
            let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
            let invalidatedRect = lineFragmentUnion(of: invalidated, in: textView)
            let context = "insert at \(insertion); before \(piecesBefore) after \(describe(pieces, node: node, in: textView)); invalidated \(invalidated) \(invalidatedRect)"
            XCTAssertEqual(pieces.first?.hasStartCap, true, context, file: file, line: line)
            XCTAssertEqual(pieces.last?.hasEndCap, true, context, file: file, line: line)
            if insertingAfterTheNode {
                let text = textView.textStorage.string as NSString
                let lastParagraph = text.paragraphRange(for: NSRange(location: text.length - 1, length: 0))
                XCTAssertFalse(
                    invalidated.contains { NSIntersectionRange($0, lastParagraph).length > 0 },
                    "the invalidation must stay inside the edited paragraph, not the whole container. \(context)",
                    file: file,
                    line: line
                )
            } else {
                XCTAssertNotEqual(pieces, piecesBefore, "the wrap point must move. \(context)", file: file, line: line)
            }
            XCTAssertTrue(invalidated.contains { NSIntersectionRange($0, node) == node }, "the node's range must be invalidated. \(context)", file: file, line: line)
            for piece in piecesBefore + pieces {
                XCTAssertTrue(
                    invalidatedRect.insetBy(dx: -Self.geometryTolerance, dy: -Self.geometryTolerance).contains(piece.rect),
                    "piece \(piece.rect) outside the invalidated lines. \(context)",
                    file: file,
                    line: line
                )
            }
        }
    }

    private func lineFragmentUnion(of characterRanges: [NSRange], in textView: EditorTextView) -> CGRect {
        let manager = textView.layoutManager
        let length = textView.textStorage.length
        return characterRanges.reduce(CGRect.null) { union, characters in
            let clamped = NSIntersectionRange(characters, NSRange(location: 0, length: length))
            var rect = union
            manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)) { fragment, _, _, _, _ in
                rect = rect.union(fragment)
            }
            return rect
        }
    }

    private func renderJSON(_ elements: [[String: Any]]) throws -> String {
        try XCTUnwrap(String(data: try JSONSerialization.data(withJSONObject: elements), encoding: .utf8))
    }

    private func editor(_ elements: [[String: Any]], style: [String: Any], textWidth: CGFloat) throws -> EditorTextView {
        let textView = EditorTextView(frame: .zero, textContainer: nil)
        try show(elements, style: style, textWidth: textWidth, in: textView)
        return textView
    }

    private func show(_ elements: [[String: Any]], style: [String: Any], textWidth: CGFloat, in textView: EditorTextView) throws {
        textView.theme = RenderBridgeTests.tagTheme(style)
        InlineNodeEdgeWrapTests.setTextWidth(textWidth, of: textView, height: Self.editorHeight)
        textView.applyRenderJSON(try renderJSON(elements))
        textView.layoutIfNeeded()
        textView.layoutManager.ensureLayout(for: textView.textContainer)
    }

    private func withHostedEditor(
        _ elements: [[String: Any]],
        style: [String: Any],
        textWidth: CGFloat = wideTextWidth,
        _ body: (EditorTextView, PREPEditorPaintProbe) throws -> Void
    ) throws {
        let window = makeTestWindow(frame: CGRect(x: 0, y: 0, width: Self.wideTextWidth * 2, height: Self.editorHeight))
        let textView = EditorTextView(frame: .zero, textContainer: nil)
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer {
            _ = textView.resignFirstResponder()
            window.isHidden = true
        }
        try show(elements, style: style, textWidth: textWidth, in: textView)
        let probe = PREPEditorPaintProbe(layoutManager: textView.layoutManager)
        defer { probe.close() }
        _ = displayedGlyphRanges(of: textView, probe: probe)
        try body(textView, probe)
    }

    private func displayedGlyphRanges(of textView: EditorTextView, probe: PREPEditorPaintProbe) -> [NSRange] {
        var ranges: [NSRange] = []
        probe.onDraw = { range, _ in ranges.append(range) }
        defer { probe.onDraw = nil }
        func display(_ layer: CALayer) {
            layer.displayIfNeeded()
            layer.sublayers?.forEach(display)
        }
        display(textView.layer)
        return ranges
    }

    private func paint(_ textView: EditorTextView, probe: PREPEditorPaintProbe) throws -> Bitmap {
        var draws = 0
        probe.onDraw = { _, _ in draws += 1 }
        defer { probe.onDraw = nil }
        let manager = textView.layoutManager
        let size = CGSize(width: textView.textContainer.size.width, height: manager.usedRect(for: textView.textContainer).maxY)
        let data = try renderGlyphBitmap(manager, glyphRange: NSRange(location: 0, length: manager.numberOfGlyphs), origin: .zero, size: size)
        XCTAssertEqual(draws, 1, "the paint probe must observe the glyph draw")
        return Bitmap(data: data, width: Int(size.width))
    }

    private func paintedBitmap(size: CGSize, _ draw: (CGContext) -> Void) throws -> Bitmap {
        let width = Int(size.width)
        let bytesPerRow = width * Self.bytesPerPixel
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        draw(context)
        return Bitmap(data: Data(bytes: try XCTUnwrap(context.data), count: bytesPerRow * Int(size.height)), width: width)
    }

    private func firstPoint(of pixel: [UInt8], in bitmap: Bitmap, within rect: CGRect) -> CGPoint? {
        for y in Int(rect.minY.rounded(.up))..<Int(rect.maxY) {
            for x in Int(rect.minX.rounded(.up))..<Int(rect.maxX) {
                let point = CGPoint(x: x, y: y)
                if bitmap.pixel(at: point) == pixel { return point }
            }
        }
        return nil
    }

    private func nodeRanges(in textView: EditorTextView) -> [NSRange] {
        let storage = textView.textStorage
        var ranges: [NSRange] = []
        storage.enumerateAttribute(editorInlineNodeBoxAttribute, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { ranges.append(range) }
        }
        return ranges
    }

    private func onlyNodeRange(in textView: EditorTextView, file: StaticString = #filePath, line: UInt = #line) throws -> NSRange {
        let ranges = nodeRanges(in: textView)
        XCTAssertEqual(ranges.count, 1, "node ranges in \(textView.textStorage.string.debugDescription)", file: file, line: line)
        return try XCTUnwrap(ranges.first, file: file, line: line)
    }

    private func startEdge(of node: NSRange) -> NSRange {
        NSRange(location: node.location, length: startEdgeLength)
    }

    private func endEdge(of node: NSRange) -> NSRange {
        NSRange(location: NSMaxRange(node) - endEdgeLength, length: endEdgeLength)
    }

    private func glyphBounds(of characters: NSRange, in textView: EditorTextView) -> CGRect {
        glyphBounds(ofGlyphs: textView.layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil), in: textView)
    }

    private func glyphBounds(ofGlyphs glyphs: NSRange, in textView: EditorTextView) -> CGRect {
        var bounds = CGRect.null
        textView.layoutManager.enumerateEnclosingRects(
            forGlyphRange: glyphs,
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
            in: textView.textContainer
        ) { rect, _ in bounds = bounds.union(rect) }
        return bounds
    }

    private func glyphOrigin(ofCharacterAt index: Int, in textView: EditorTextView) -> CGPoint {
        let manager = textView.layoutManager
        let glyph = manager.glyphIndexForCharacter(at: index)
        let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let location = manager.location(forGlyphAt: glyph)
        return CGPoint(x: fragment.minX + location.x, y: fragment.minY + location.y)
    }

    private func measuredWidth(_ text: String, in textView: EditorTextView) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: textView.baseFont]).size().width
    }

    private func lineWidth(in textView: EditorTextView) -> CGFloat {
        measuredWidth(String(repeating: Self.wrappingCharacter, count: Self.charactersPerLine), in: textView)
    }

    private func caretRect(at offset: Int, in textView: EditorTextView) throws -> CGRect {
        let position = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: offset))
        return textView.caretRect(for: position)
    }

    private func describe(_ pieces: [EditorInlineNodeBoxPiece], node: NSRange, in textView: EditorTextView) -> String {
        let manager = textView.layoutManager
        var lines: [String] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, used, _, glyphs, _ in
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            lines.append("\(characters) rect \(rect) used \(used)")
        }
        let piecesDescription = pieces.map { "\($0.rect) start \($0.hasStartCap) end \($0.hasEndCap) rtl \($0.isRightToLeft)" }
        return "node \(node) in \(textView.textStorage.string.debugDescription); pieces \(piecesDescription); lines \(lines)"
    }
}
