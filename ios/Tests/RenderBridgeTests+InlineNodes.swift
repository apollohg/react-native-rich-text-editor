import XCTest

extension RenderBridgeTests {
    private static let tagNodeType = "tag"
    private static let tagAttrs: [String: Any] = ["id": 7]
    private static let tagAttrsJSON = "{\"id\":7}"
    static let tagDocPos = 3
    private static let textBeforeNode = "ab"
    private static let nodeText = "xy"
    private static let textAfterNode = "cd"
    private static let nodeTextColor = "#112233ff"
    private static let defaultNodeBackground = "#7878801f"
    private static let defaultNodeRadius: CGFloat = 6
    private static let defaultNodeEdgeWidth: CGFloat = 4
    private static let cellDocStart: UInt32 = 10
    private static let retainedFirstParagraph = "Alpha"
    private static let retainedNodeDocPos = 10
    private static let retainedGrowth = 1
    private static let editorFrame = CGRect(x: 0, y: 0, width: 320, height: 240)

    static func paragraph(_ inline: [[String: Any]]) -> [[String: Any]] {
        [["type": "blockStart", "nodeType": "paragraph", "depth": 0]] + inline + [["type": "blockEnd"]]
    }

    static func textRun(_ text: String, marks: [Any] = []) -> [String: Any] {
        ["type": "textRun", "text": text, "marks": marks]
    }

    static func inlineNode(
        _ content: [[String: Any]],
        docPos: Int = tagDocPos,
        startEdge: String = InlineNodeEdgeWrapTests.startEdge,
        endEdge: String = InlineNodeEdgeWrapTests.endEdge
    ) -> [[String: Any]] {
        [["type": "inlineNodeStart", "nodeType": tagNodeType, "docPos": docPos, "attrs": tagAttrs, "text": startEdge]]
            + content
            + [["type": "inlineNodeEnd", "text": endEdge]]
    }

    private static func tagBlock(docPos: Int = tagDocPos) -> [[String: Any]] {
        paragraph([textRun(textBeforeNode)] + inlineNode([textRun(nodeText)], docPos: docPos) + [textRun(textAfterNode)])
    }

    static func tagTheme(_ style: [String: Any]) -> EditorTheme {
        EditorTheme(dictionary: ["version": 1, "inlineNodes": [tagNodeType: style]])
    }

    private func render(_ elements: [[String: Any]], theme: EditorTheme? = nil) -> NSAttributedString {
        RenderBridge.renderElements(fromArray: elements, baseFont: baseFont, textColor: textColor, theme: theme)
    }

    private func attributeRuns(_ key: NSAttributedString.Key, in text: NSAttributedString) -> [(range: NSRange, value: Any)] {
        var runs: [(range: NSRange, value: Any)] = []
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let value { runs.append((range, value)) }
        }
        return runs
    }

    private func edge(at offset: Int, in text: NSAttributedString, file: StaticString = #filePath, line: UInt = #line) throws -> EditorInlineNodeEdge {
        try XCTUnwrap(
            text.attribute(editorInlineNodeEdgeAttribute, at: offset, effectiveRange: nil) as? EditorInlineNodeEdge,
            "no edge attribute at \(offset) in \(text.string.debugDescription): \(text.attributes(at: offset, effectiveRange: nil))",
            file: file,
            line: line
        )
    }

    private func nodeBox(at offset: Int, in text: NSAttributedString, file: StaticString = #filePath, line: UInt = #line) throws -> EditorInlineNodeRenderedBox {
        try XCTUnwrap(
            text.attribute(editorInlineNodeBoxAttribute, at: offset, effectiveRange: nil) as? EditorInlineNodeRenderedBox,
            "no box attribute at \(offset) in \(text.string.debugDescription): \(text.attributes(at: offset, effectiveRange: nil))",
            file: file,
            line: line
        )
    }

    private var startEdgeLength: Int { (InlineNodeEdgeWrapTests.startEdge as NSString).length }
    private var endEdgeLength: Int { (InlineNodeEdgeWrapTests.endEdge as NSString).length }
    private var nodeTextOffset: Int { (Self.textBeforeNode as NSString).length + startEdgeLength }
    private var endEdgeOffset: Int { nodeTextOffset + (Self.nodeText as NSString).length }

    func testInlineNodeInsertsExactlyTheEngineText() {
        let rendered = render(Self.tagBlock())

        XCTAssertEqual(
            rendered.string,
            Self.textBeforeNode + InlineNodeEdgeWrapTests.startEdge + Self.nodeText + InlineNodeEdgeWrapTests.endEdge + Self.textAfterNode
        )
    }

    func testInlineNodeEdgesCarryPaddingPlusBorderWidth() throws {
        let theme = Self.tagTheme(["paddingLeft": 5, "paddingRight": 7, "borderWidth": 2])
        let rendered = render(Self.tagBlock(), theme: theme)

        let start = try edge(at: (Self.textBeforeNode as NSString).length, in: rendered)
        let end = try edge(at: endEdgeOffset, in: rendered)
        XCTAssertEqual(start.side, .start)
        XCTAssertEqual(start.width, 7)
        XCTAssertEqual(end.side, .end)
        XCTAssertEqual(end.width, 9)
        XCTAssertEqual(
            (rendered.attribute(RenderBridgeAttributes.docPos, at: (Self.textBeforeNode as NSString).length, effectiveRange: nil) as? NSNumber)?.intValue,
            Self.tagDocPos,
            "the start edge carries the element docPos"
        )
        XCTAssertNil(rendered.attribute(RenderBridgeAttributes.docPos, at: endEdgeOffset, effectiveRange: nil), "the end edge carries no docPos")
        let startBox = try nodeBox(at: (Self.textBeforeNode as NSString).length, in: rendered)
        let textBox = try nodeBox(at: nodeTextOffset, in: rendered)
        let endBox = try nodeBox(at: endEdgeOffset, in: rendered)
        XCTAssertEqual(startBox, textBox)
        XCTAssertEqual(textBox, endBox)
        XCTAssertEqual(textBox.nodeType, Self.tagNodeType)
        XCTAssertEqual(textBox.attrsJSON, Self.tagAttrsJSON)
        XCTAssertEqual(textBox.ordinal, 0)
        XCTAssertNil(rendered.attribute(editorInlineNodeBoxAttribute, at: 0, effectiveRange: nil), "text before the node has no box")
        XCTAssertNil(rendered.attribute(editorInlineNodeBoxAttribute, at: rendered.length - 1, effectiveRange: nil), "text after the node has no box")
    }

    func testInlineNodeUsesDefaultStyleWithoutAThemeEntry() throws {
        let themes: [(name: String, theme: EditorTheme?)] = [
            ("no theme", nil),
            ("theme without inlineNodes", EditorTheme(dictionary: ["version": 1, "styles": [:]])),
            ("entry for another node type", EditorTheme(dictionary: ["version": 1, "inlineNodes": ["badge": ["paddingLeft": 9]]]))
        ]
        for (name, theme) in themes {
            let rendered = render(Self.tagBlock(), theme: theme)
            let box = try nodeBox(at: nodeTextOffset, in: rendered)

            XCTAssertEqual(box.box.color("backgroundColor"), EditorTheme.color(from: Self.defaultNodeBackground), name)
            XCTAssertEqual(box.box.radii, Array(repeating: Self.defaultNodeRadius, count: 4), name)
            XCTAssertEqual(try edge(at: (Self.textBeforeNode as NSString).length, in: rendered).width, Self.defaultNodeEdgeWidth, name)
            XCTAssertEqual(try edge(at: endEdgeOffset, in: rendered).width, Self.defaultNodeEdgeWidth, name)
            XCTAssertEqual(box.box.padding.top, 0, name)
            XCTAssertEqual(box.box.padding.bottom, 0, name)
            XCTAssertEqual(box.box.borders, UIEdgeInsets.zero, name)
            XCTAssertNil(rendered.attribute(.backgroundColor, at: nodeTextOffset, effectiveRange: nil), "\(name): the box background is not a text background")
        }
    }

    func testThemeEntryOverridesOnlyTheDefaultFieldsItNames() throws {
        let themedRadius: CGFloat = 9
        let theme = Self.tagTheme([
            "borderTopLeftRadius": themedRadius,
            "borderTopRightRadius": themedRadius,
            "borderBottomRightRadius": themedRadius,
            "borderBottomLeftRadius": themedRadius
        ])
        let rendered = render(Self.tagBlock(), theme: theme)
        let box = try nodeBox(at: nodeTextOffset, in: rendered)

        XCTAssertEqual(box.box.radii, Array(repeating: themedRadius, count: 4))
        XCTAssertEqual(box.box.color("backgroundColor"), EditorTheme.color(from: Self.defaultNodeBackground))
        XCTAssertEqual(try edge(at: endEdgeOffset, in: rendered).width, Self.defaultNodeEdgeWidth)
    }

    func testInlineNodeTextKeepsMarksOverNodeTypography() throws {
        let theme = Self.tagTheme(["color": Self.nodeTextColor, "backgroundColor": "#dcefffff"])
        let content = [Self.textRun("x"), Self.textRun("y", marks: ["bold"])]
        let rendered = render(Self.paragraph([Self.textRun(Self.textBeforeNode)] + Self.inlineNode(content)), theme: theme)
        let plainOffset = nodeTextOffset
        let boldOffset = nodeTextOffset + 1

        let boldFont = try XCTUnwrap(rendered.attribute(.font, at: boldOffset, effectiveRange: nil) as? UIFont)
        let plainFont = try XCTUnwrap(rendered.attribute(.font, at: plainOffset, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.traitBold), "bold mark inside the node: \(boldFont)")
        XCTAssertFalse(plainFont.fontDescriptor.symbolicTraits.contains(.traitBold), "unmarked node text: \(plainFont)")
        for offset in [plainOffset, boldOffset] {
            XCTAssertEqual(rendered.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? UIColor, EditorTheme.color(from: Self.nodeTextColor), "offset \(offset)")
            XCTAssertNil(rendered.attribute(.backgroundColor, at: offset, effectiveRange: nil), "offset \(offset): the box background is not a text background")
        }
        XCTAssertNotEqual(rendered.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, EditorTheme.color(from: Self.nodeTextColor), "text outside the node keeps its colour")
    }

    func testInlineNodeColourMarkWinsOverNodeColour() throws {
        let markColor = "#00ff00ff"
        let theme = Self.tagTheme(["color": Self.nodeTextColor])
        let content = [Self.textRun(Self.nodeText, marks: [["type": "textStyle", "color": markColor]])]
        let rendered = render(Self.paragraph([Self.textRun(Self.textBeforeNode)] + Self.inlineNode(content)), theme: theme)

        XCTAssertEqual(rendered.attribute(.foregroundColor, at: nodeTextOffset, effectiveRange: nil) as? UIColor, EditorTheme.color(from: markColor))
    }

    func testInlineNodeTextLineHeightGrowsByVerticalPaddingAndBorder() throws {
        let paddingTop: CGFloat = 3
        let paddingBottom: CGFloat = 5
        let borderWidth: CGFloat = 2
        let padded = render(Self.tagBlock(), theme: Self.tagTheme(["paddingTop": paddingTop, "paddingBottom": paddingBottom, "borderWidth": borderWidth]))
        let font = try XCTUnwrap(padded.attribute(.font, at: nodeTextOffset, effectiveRange: nil) as? UIFont)

        XCTAssertEqual(
            try XCTUnwrap(padded.attribute(editorInlineLineHeightAttribute, at: nodeTextOffset, effectiveRange: nil) as? NSNumber).doubleValue,
            Double(font.lineHeight + paddingTop + paddingBottom + 2 * borderWidth),
            accuracy: 0.001
        )
        XCTAssertNil(padded.attribute(editorInlineLineHeightAttribute, at: 0, effectiveRange: nil), "text outside the node keeps its line height")

        let unpadded = render(Self.tagBlock(), theme: Self.tagTheme(["paddingLeft": 2]))
        XCTAssertNil(unpadded.attribute(editorInlineLineHeightAttribute, at: nodeTextOffset, effectiveRange: nil), "no vertical padding or border leaves the line height alone")
    }

    func testInlineNodeEdgesTakeTheSurroundingTypographyAndTheBoxLineHeight() throws {
        let nodeFontSize: CGFloat = 30
        let verticalPadding: CGFloat = 4
        let theme = Self.tagTheme(["color": Self.nodeTextColor, "fontSize": nodeFontSize, "paddingTop": verticalPadding, "paddingBottom": verticalPadding])
        let rendered = render(Self.tagBlock(), theme: theme)
        let blockFont = try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let blockColor = rendered.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        let nodeFont = try XCTUnwrap(rendered.attribute(.font, at: nodeTextOffset, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(nodeFont.pointSize, nodeFontSize, "the node text keeps the node typography")

        for offset in [(Self.textBeforeNode as NSString).length, endEdgeOffset] {
            let attributes = rendered.attributes(at: offset, effectiveRange: nil)
            let context = "edge at \(offset): \(attributes)"
            XCTAssertEqual((attributes[.font] as? UIFont)?.pointSize, blockFont.pointSize, context)
            XCTAssertEqual(attributes[.foregroundColor] as? UIColor, blockColor, context)
            XCTAssertNotNil(attributes[editorInlineNodeEdgeAttribute], context)
            XCTAssertEqual(try nodeBox(at: offset, in: rendered), try nodeBox(at: nodeTextOffset, in: rendered), context)
            XCTAssertEqual(
                try XCTUnwrap(attributes[editorInlineLineHeightAttribute] as? NSNumber, context).doubleValue,
                Double(blockFont.lineHeight + 2 * verticalPadding),
                accuracy: 0.001,
                context
            )
        }
    }

    func testAdjacentInlineNodesHaveDistinctBoxValues() throws {
        let secondDocPos = 7
        let elements = Self.paragraph(
            [Self.textRun(Self.textBeforeNode)]
                + Self.inlineNode([Self.textRun(Self.nodeText)])
                + Self.inlineNode([Self.textRun(Self.nodeText)], docPos: secondDocPos)
                + [Self.textRun(Self.textAfterNode)]
        )
        let rendered = render(elements)
        let runs = attributeRuns(editorInlineNodeBoxAttribute, in: rendered)
        let nodeLength = startEdgeLength + (Self.nodeText as NSString).length + endEdgeLength

        XCTAssertEqual(runs.map(\.range), [
            NSRange(location: (Self.textBeforeNode as NSString).length, length: nodeLength),
            NSRange(location: (Self.textBeforeNode as NSString).length + nodeLength, length: nodeLength)
        ], "box runs: \(runs)")
        XCTAssertEqual(runs.compactMap { ($0.value as? EditorInlineNodeRenderedBox)?.ordinal }, [0, 1])
    }

    func testInlineNodeOrdinalRestartsInEachBlock() throws {
        let rendered = render(Self.tagBlock() + Self.tagBlock())
        let ordinals = attributeRuns(editorInlineNodeBoxAttribute, in: rendered).compactMap { ($0.value as? EditorInlineNodeRenderedBox)?.ordinal }

        XCTAssertEqual(ordinals, [0, 0])
    }

    func testBlockAfterANodeBlockStartsWithNoOpenNode() throws {
        let laterText = Self.textBeforeNode + Self.textAfterNode
        let rendered = render(Self.tagBlock() + Self.paragraph([Self.textRun(laterText)]))
        let laterRange = (rendered.string as NSString).range(of: laterText, options: .backwards)

        XCTAssertNotEqual(laterRange.location, NSNotFound, "rendered: \(rendered.string.debugDescription)")
        for offset in laterRange.location..<NSMaxRange(laterRange) {
            XCTAssertNil(rendered.attribute(editorInlineNodeBoxAttribute, at: offset, effectiveRange: nil), "later block offset \(offset)")
            XCTAssertNil(rendered.attribute(editorInlineNodeEdgeAttribute, at: offset, effectiveRange: nil), "later block offset \(offset)")
        }
    }

    func testUnclosedNodeDoesNotBoxTheNextBlock() throws {
        let laterText = Self.textAfterNode
        let unclosed = Self.paragraph([Self.textRun(Self.textBeforeNode)] + Array(Self.inlineNode([Self.textRun(Self.nodeText)]).dropLast()))
        let rendered = render(unclosed + Self.paragraph([Self.textRun(laterText)]))
        let laterRange = (rendered.string as NSString).range(of: laterText, options: .backwards)

        XCTAssertNotEqual(laterRange.location, NSNotFound, "rendered: \(rendered.string.debugDescription)")
        XCTAssertNil(rendered.attribute(editorInlineNodeBoxAttribute, at: laterRange.location, effectiveRange: nil), "the next block starts with no open node")
    }

    func testNodeTextContainingEdgeCharactersHasNoEdgeAttribute() throws {
        let nodeText = "x" + InlineNodeEdgeWrapTests.startEdge + "y"
        let rendered = render(Self.paragraph([Self.textRun(Self.textBeforeNode)] + Self.inlineNode([Self.textRun(nodeText)]) + [Self.textRun(Self.textAfterNode)]))
        let runs = attributeRuns(editorInlineNodeEdgeAttribute, in: rendered)
        let endOffset = nodeTextOffset + (nodeText as NSString).length

        XCTAssertEqual(runs.map(\.range), [
            NSRange(location: (Self.textBeforeNode as NSString).length, length: startEdgeLength),
            NSRange(location: endOffset, length: endEdgeLength)
        ], "edge runs: \(runs)")
        XCTAssertEqual(runs.compactMap { ($0.value as? EditorInlineNodeEdge)?.side }, [.start, .end])
    }

    func testEdgeTextIsTakenFromTheElement() throws {
        let edgeText = "\u{00A0}"
        let elements = Self.paragraph(
            [Self.textRun(Self.textBeforeNode)]
                + Self.inlineNode([Self.textRun(Self.nodeText)], startEdge: edgeText, endEdge: edgeText)
                + [Self.textRun(Self.textAfterNode)]
        )
        let rendered = render(elements)
        let runs = attributeRuns(editorInlineNodeEdgeAttribute, in: rendered)

        XCTAssertEqual(rendered.string, Self.textBeforeNode + edgeText + Self.nodeText + edgeText + Self.textAfterNode)
        let edgeLength = (edgeText as NSString).length
        let startOffset = (Self.textBeforeNode as NSString).length
        let endOffset = startOffset + edgeLength + (Self.nodeText as NSString).length
        XCTAssertEqual(runs.map(\.range), [
            NSRange(location: startOffset, length: edgeLength),
            NSRange(location: endOffset, length: edgeLength)
        ], "edge runs: \(runs)")
    }

    func testEmptyInlineNodeRendersOnlyItsEdges() throws {
        let rendered = render(Self.paragraph(Self.inlineNode([])))

        XCTAssertEqual(rendered.string, InlineNodeEdgeWrapTests.startEdge + InlineNodeEdgeWrapTests.endEdge)
        XCTAssertEqual(attributeRuns(editorInlineNodeBoxAttribute, in: rendered).map(\.range), [NSRange(location: 0, length: rendered.length)])
    }

    func testHardBreakInsideAnInlineNodeCarriesTheBox() throws {
        let hardBreakDocPos = 5
        let content: [[String: Any]] = [
            Self.textRun("x"),
            ["type": "voidInline", "nodeType": "hardBreak", "docPos": hardBreakDocPos],
            Self.textRun("y")
        ]
        let rendered = render(Self.paragraph([Self.textRun(Self.textBeforeNode)] + Self.inlineNode(content)))
        let breakOffset = nodeTextOffset + 1

        XCTAssertEqual((rendered.string as NSString).substring(with: NSRange(location: breakOffset, length: 1)), "\n")
        XCTAssertEqual(attributeRuns(editorInlineNodeBoxAttribute, in: rendered).count, 1, "the box runs unbroken through the line break")
    }

    func testDocumentWithoutInlineNodesRendersNoInlineNodeAttributes() {
        let rendered = render(Self.paragraph([Self.textRun(Self.textBeforeNode + Self.nodeText + Self.textAfterNode, marks: ["bold"])]))

        XCTAssertTrue(attributeRuns(editorInlineNodeBoxAttribute, in: rendered).isEmpty)
        XCTAssertTrue(attributeRuns(editorInlineNodeEdgeAttribute, in: rendered).isEmpty)
    }

    private func applyRenderBlocks(_ blocks: [[[String: Any]]], to textView: EditorTextView) throws {
        let data = try JSONSerialization.data(withJSONObject: ["renderBlocks": blocks])
        XCTAssertTrue(textView.applyUpdateJSON(try XCTUnwrap(String(data: data, encoding: .utf8)), notifyDelegate: false))
    }

    private func applyRetainedNodeBlocks(to textView: EditorTextView, growth: Int) throws {
        let firstParagraph = Self.retainedFirstParagraph + String(repeating: "!", count: growth)
        try applyRenderBlocks(
            [Self.paragraph([Self.textRun(firstParagraph)]), Self.tagBlock(docPos: Self.retainedNodeDocPos + growth)],
            to: textView
        )
    }

    func testRetainedBlockRestampsInlineNodeDocPos() throws {
        let textView = EditorTextView(frame: Self.editorFrame)
        try applyRetainedNodeBlocks(to: textView, growth: 0)
        try applyRetainedNodeBlocks(to: textView, growth: Self.retainedGrowth)

        XCTAssertTrue(textView.lastRenderAppliedPatch(), "the node block must be retained")
        let startOffset = (textView.textStorage.string as NSString).range(of: InlineNodeEdgeWrapTests.startEdge).location
        XCTAssertNotEqual(startOffset, NSNotFound, "rendered: \(textView.textStorage.string.debugDescription)")
        for storage in [textView.textStorage, textView.lastAuthorizedAttributedTextStorage] {
            var restamped = NSRange()
            let position = storage.attribute(RenderBridgeAttributes.docPos, at: startOffset, effectiveRange: &restamped) as? NSNumber
            XCTAssertEqual(position?.intValue, Self.retainedNodeDocPos + Self.retainedGrowth, "start edge attributes: \(storage.attributes(at: startOffset, effectiveRange: nil))")
            XCTAssertEqual(NSIntersectionRange(restamped, NSRange(location: startOffset, length: startEdgeLength)).length, startEdgeLength, "the whole start edge carries the new docPos")
        }
    }

    func testRetainedBlockWithMissingInlineNodeMetadataRendersFully() throws {
        let textView = EditorTextView(frame: Self.editorFrame)
        try applyRetainedNodeBlocks(to: textView, growth: 0)
        let startOffset = (textView.textStorage.string as NSString).range(of: InlineNodeEdgeWrapTests.startEdge).location
        textView.textStorage.removeAttribute(RenderBridgeAttributes.docPos, range: NSRange(location: startOffset, length: startEdgeLength))
        try applyRetainedNodeBlocks(to: textView, growth: Self.retainedGrowth)

        XCTAssertFalse(textView.lastRenderAppliedPatch(), "a start edge without a docPos cannot be re-stamped in place")
        let renderedStartOffset = (textView.textStorage.string as NSString).range(of: InlineNodeEdgeWrapTests.startEdge).location
        for offset in renderedStartOffset..<(renderedStartOffset + startEdgeLength) {
            XCTAssertEqual(
                (textView.textStorage.attribute(RenderBridgeAttributes.docPos, at: offset, effectiveRange: nil) as? NSNumber)?.intValue,
                Self.retainedNodeDocPos + Self.retainedGrowth,
                "start edge offset \(offset)"
            )
        }
    }

    func testInlineNodeInsideATableCellRendersTheSameAttributes() throws {
        let elements: [FfiViewerElement] = [
            .blockStart(nodeType: "paragraph", language: nil, depth: 0, listContextJson: nil, textAlign: nil, isContainer: false),
            .textRun(text: Self.textBeforeNode, marks: []),
            .inlineNodeStart(nodeType: Self.tagNodeType, docPos: UInt32(Self.tagDocPos), attrsJson: Self.tagAttrsJSON, text: InlineNodeEdgeWrapTests.startEdge),
            .textRun(text: Self.nodeText, marks: []),
            .inlineNodeEnd(text: InlineNodeEdgeWrapTests.endEdge),
            .textRun(text: Self.textAfterNode, marks: []),
            .blockEnd
        ]
        let theme = Self.tagTheme(["paddingLeft": 5, "paddingTop": 2, "color": Self.nodeTextColor])
        let input = try XCTUnwrap(RenderBridge.inputElements(elements, voidElementIndices: [], cellDocStart: Self.cellDocStart))
        let cell = render(input, theme: theme)
        let root = render(Self.tagBlock(docPos: Self.tagDocPos + Int(Self.cellDocStart)), theme: theme)

        let comparedKeys: [NSAttributedString.Key] = [
            editorInlineNodeEdgeAttribute,
            editorInlineNodeBoxAttribute,
            editorInlineLineHeightAttribute,
            RenderBridgeAttributes.docPos,
            .font,
            .foregroundColor
        ]
        func compared(_ text: NSAttributedString, at offset: Int) -> NSDictionary {
            NSDictionary(dictionary: text.attributes(at: offset, effectiveRange: nil).filter { comparedKeys.contains($0.key) })
        }

        XCTAssertEqual(cell.string, root.string)
        let mismatch = (0..<root.length).first { !compared(cell, at: $0).isEqual(compared(root, at: $0)) }
        XCTAssertNil(mismatch.map { offset in
            "offset=\(offset) cell=\(compared(cell, at: offset)) root=\(compared(root, at: offset))"
        })
        XCTAssertEqual(
            (cell.attribute(RenderBridgeAttributes.docPos, at: (Self.textBeforeNode as NSString).length, effectiveRange: nil) as? NSNumber)?.intValue,
            Self.tagDocPos + Int(Self.cellDocStart),
            "the cell-relative docPos becomes a document position"
        )
        XCTAssertEqual(try nodeBox(at: nodeTextOffset, in: cell).attrsJSON, Self.tagAttrsJSON)
    }
}
