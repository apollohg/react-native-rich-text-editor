import UIKit
import XCTest

final class EditorInlineNodeInteractionTests: XCTestCase {
    private static let tagNodeType = "tag"
    private static let tagID = 7
    private static let tagAttrsJSON = #"{"id":7}"#
    private static let textBeforeNode = "ab"
    private static let nodeText = "xy"
    private static let textAfterNode = "cd"
    private static let typedText = "z"
    private static let markedText = "q"
    private static let replacementText = "Q"
    private static let wrappedNodeText = String(repeating: "x", count: 80)
    private static let tagDocPos: UInt32 = 3
    private static let positionAfterNode: UInt32 = 7
    private static let firstTextPosition: UInt32 = 1
    private static let paragraphContentEnd: UInt32 = 9
    private static let hostFrame = CGRect(x: 0, y: 0, width: 320, height: 240)
    private static let windowFrame = CGRect(x: 0, y: 0, width: 320, height: 480)
    private static let nodeColor = "#ff0000ff"
    private static let nodeFontSize = 30
    private static let horizontalPadding: CGFloat = 10
    private static let verticalPadding: CGFloat = 6
    private static let outsideDistance: CGFloat = 2
    private static let insideDistance: CGFloat = 2
    private static let config = #"{"initialization":{"type":"localEmpty"},"schema":{"nodes":["#
        + #"{"name":"doc","content":"block+","role":"doc"},"#
        + #"{"name":"paragraph","content":"inline*","group":"block","role":"textBlock","htmlTag":"p"},"#
        + #"{"name":"text","content":"","group":"inline","role":"text"},"#
        + #"{"name":"tag","content":"inline*","group":"inline","role":"inline","attrs":{"id":{"default":null}}}"#
        + #"],"marks":[{"name":"bold"}]}}"#

    private final class PressRecorder {
        var payloads: [[String: Any]] = []
    }

    private struct CaretCase {
        let name: String
        let character: Int
        let caret: Int
        let docPos: UInt32
    }

    private struct CaretMove {
        let name: String
        let from: Int
        let to: Int
        let expected: Int
    }

    private struct WordCase {
        let offset: Int
        let direction: UITextDirection
        let expected: NSRange
    }

    private struct Fixture {
        let host: NativeEditorExpoView
        let adapter: EditorV2Adapter
        let editorId: UInt64
        let presses: PressRecorder

        var textView: EditorTextView { host.richTextView.textView }
    }

    private var startEdgeLength: Int { (InlineNodeEdgeWrapTests.startEdge as NSString).length }
    private var endEdgeLength: Int { (InlineNodeEdgeWrapTests.endEdge as NSString).length }
    private var nodeStart: Int { (Self.textBeforeNode as NSString).length }
    private var nodeTextStart: Int { nodeStart + startEdgeLength }
    private var nodeEnd: Int { nodeTextStart + (Self.nodeText as NSString).length + endEdgeLength }
    private var tagNodeRange: NSRange { NSRange(location: nodeStart, length: nodeEnd - nodeStart) }

    func testTapOnANodeWithPressEnabledFiresTheEventAndLeavesCaretFocusAndKeyboardAlone() throws {
        for focused in [true, false] {
            try withFixture { fixture in
                let textView = fixture.textView
                fixture.host.setInlineNodePressEnabled(true)
                if focused {
                    XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)), "focused \(focused)")
                    flushMainQueue()
                }
                let point = point(overCharacterAt: nodeTextStart, in: textView)
                let selectionBefore = textView.selectedRange
                let engineSelectionBefore = engineSelection(fixture)
                let context = "focused \(focused); \(describe(textView))"

                XCTAssertEqual(textView.isFirstResponder, focused, context)
                XCTAssertFalse(textView.canPlaceCaret(at: point), "a pressable node must not take the caret tap. \(context)")
                XCTAssertTrue(textView.pressInlineNode(at: point), context)
                flushMainQueue()

                XCTAssertEqual(fixture.presses.payloads.count, 1, "\(fixture.presses.payloads) \(context)")
                let payload = try XCTUnwrap(fixture.presses.payloads.first, context)
                XCTAssertEqual(payload["nodeType"] as? String, Self.tagNodeType, context)
                XCTAssertEqual((payload["docPos"] as? NSNumber)?.uint32Value, Self.tagDocPos, context)
                XCTAssertEqual(payload["attrsJson"] as? String, Self.tagAttrsJSON, context)
                XCTAssertEqual(payload["text"] as? String, Self.nodeText, context)
                XCTAssertEqual(payload["documentRevision"] as? String, String(fixture.adapter.baseDocumentRevision), context)
                XCTAssertEqual(payload["editorId"] as? String, String(fixture.editorId), context)
                XCTAssertEqual(textView.selectedRange, selectionBefore, context)
                XCTAssertEqual(textView.isFirstResponder, focused, context)
                XCTAssertEqual(NSDictionary(dictionary: engineSelection(fixture)), NSDictionary(dictionary: engineSelectionBefore), context)
            }
        }
    }

    func testTapOnTheSecondLineOfAWrappedNodeHitsTheSameNode() throws {
        try withFixture(nodeText: Self.wrappedNodeText) { fixture in
            let textView = fixture.textView
            let node = try onlyNodeRange(in: textView)
            let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node)
            let context = "pieces \(pieces.map(\.rect)); \(describe(textView))"
            XCTAssertGreaterThanOrEqual(pieces.count, 2, context)
            guard pieces.count >= 2 else { return }

            let first = textView.inlineNode(at: viewPoint(CGPoint(x: pieces[0].rect.midX, y: pieces[0].rect.midY), in: textView))
            let second = textView.inlineNode(at: viewPoint(CGPoint(x: pieces[1].rect.midX, y: pieces[1].rect.midY), in: textView))

            XCTAssertNotNil(first, context)
            XCTAssertEqual(second, first, context)
            XCTAssertEqual(second?.characterRange, node, context)
            XCTAssertEqual(second?.docPos, Self.tagDocPos, context)
            XCTAssertEqual(second?.text, Self.wrappedNodeText, context)
        }
    }

    func testTapInThePaddingOfANodeHitsIt() throws {
        try withFixture(themeJSON: paddedThemeJSON()) { fixture in
            let textView = fixture.textView
            let piece = try onlyPiece(in: textView)
            let insidePadding = [
                ("start padding", CGPoint(x: piece.rect.minX + Self.insideDistance, y: piece.rect.midY)),
                ("end padding", CGPoint(x: piece.rect.maxX - Self.insideDistance, y: piece.rect.midY)),
                ("top padding", CGPoint(x: piece.rect.midX, y: piece.rect.minY + Self.insideDistance)),
                ("bottom padding", CGPoint(x: piece.rect.midX, y: piece.rect.maxY - Self.insideDistance))
            ]
            for (name, point) in insidePadding {
                let hit = textView.inlineNode(at: viewPoint(point, in: textView))
                XCTAssertEqual(hit?.characterRange, tagNodeRange, "\(name) at \(point), piece \(piece.rect); \(describe(textView))")
                XCTAssertEqual(hit?.text, Self.nodeText, name)
            }
        }
    }

    func testTapJustOutsideTheBoxDoesNot() throws {
        try withFixture(themeJSON: paddedThemeJSON()) { fixture in
            let textView = fixture.textView
            let piece = try onlyPiece(in: textView)
            let outside = [
                ("before the box", CGPoint(x: piece.rect.minX - Self.outsideDistance, y: piece.rect.midY)),
                ("after the box", CGPoint(x: piece.rect.maxX + Self.outsideDistance, y: piece.rect.midY)),
                ("above the box", CGPoint(x: piece.rect.midX, y: piece.rect.minY - Self.outsideDistance)),
                ("below the box", CGPoint(x: piece.rect.midX, y: piece.rect.maxY + Self.outsideDistance))
            ]
            for (name, point) in outside {
                XCTAssertNil(textView.inlineNode(at: viewPoint(point, in: textView)), "\(name) at \(point), piece \(piece.rect); \(describe(textView))")
            }
        }
    }

    func testTapOnANodeWithoutAHandlerPlacesTheCaretOnTheNearerSide() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            let cases = [
                CaretCase(name: "x", character: nodeTextStart, caret: nodeStart, docPos: Self.tagDocPos),
                CaretCase(name: "y", character: nodeTextStart + 1, caret: nodeEnd, docPos: Self.positionAfterNode)
            ]
            for testCase in cases {
                let point = point(overCharacterAt: testCase.character, in: textView)
                let context = "tap over \(testCase.name) at \(point); \(describe(textView))"
                XCTAssertTrue(textView.canPlaceCaret(at: point), context)
                XCTAssertTrue(textView.placeCaret(at: point), context)
                XCTAssertEqual(textView.selectedRange, NSRange(location: testCase.caret, length: 0), context)
                flushMainQueue()
                assertEngineSelection(fixture, anchor: testCase.docPos, head: testCase.docPos, context)
            }
            XCTAssertTrue(fixture.presses.payloads.isEmpty, "no press without a handler: \(fixture.presses.payloads)")
        }
    }

    func testCaretMovedIntoANodeLeavesOnTheSideItIsMovingTowards() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            let moves = [
                CaretMove(name: "right from before the node", from: nodeStart, to: nodeStart + 1, expected: nodeEnd),
                CaretMove(name: "left from after the node", from: nodeEnd, to: nodeEnd - 1, expected: nodeStart)
            ]
            for move in moves {
                select(NSRange(location: move.from, length: 0), in: textView)
                select(NSRange(location: move.to, length: 0), in: textView)
                XCTAssertEqual(textView.selectedRange, NSRange(location: move.expected, length: 0), "\(move.name); \(describe(textView))")
            }
        }
    }

    func testPressFiresWhenTheEditorIsNotEditable() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            fixture.host.setInlineNodePressEnabled(true)
            fixture.host.setEditable(false)
            XCTAssertFalse(textView.isEditable)

            XCTAssertTrue(textView.pressInlineNode(at: point(overCharacterAt: nodeTextStart + 1, in: textView)), describe(textView))
            flushMainQueue()

            XCTAssertEqual(fixture.presses.payloads.count, 1, "\(fixture.presses.payloads)")
            XCTAssertEqual(fixture.presses.payloads.first?["text"] as? String, Self.nodeText)
            XCTAssertFalse(textView.isFirstResponder)
        }
    }

    func testDoubleTapAndLongPressSelectTheWholeNode() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.selectInlineNode(at: point(overCharacterAt: nodeTextStart, in: textView)), describe(textView))
            XCTAssertEqual(textView.selectedRange, tagNodeRange, "long press. \(describe(textView))")
            flushMainQueue()
            assertEngineSelection(fixture, anchor: Self.tagDocPos, head: Self.positionAfterNode, "long press")

            select(NSRange(location: 0, length: 0), in: textView)
            let insideNode = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: nodeTextStart))
            let word = try XCTUnwrap(textView.tokenizer.rangeEnclosingPosition(insideNode, with: .word, inDirection: .storage(.forward)))
            let wordRange = utf16Range(word, in: textView)
            XCTAssertEqual(NSIntersectionRange(wordRange, tagNodeRange), wordRange, "UIKit's double tap word lies inside the node. \(describe(textView))")
            textView.selectedTextRange = word
            textView.textViewDidChangeSelection(textView)
            XCTAssertEqual(textView.selectedRange, tagNodeRange, "double tap on word \(wordRange). \(describe(textView))")
            flushMainQueue()
            assertEngineSelection(fixture, anchor: Self.tagDocPos, head: Self.positionAfterNode, "double tap")
        }
    }

    func testDraggingASelectionHandleIntoANodeSnapsToItsFarSide() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            let textLength = textView.textStorage.length

            select(NSRange(location: 0, length: nodeTextStart + 1), in: textView)
            XCTAssertEqual(textView.selectedRange, NSRange(location: 0, length: nodeEnd), "end handle dragged into the node. \(describe(textView))")
            flushMainQueue()
            assertEngineSelection(fixture, anchor: Self.firstTextPosition, head: Self.positionAfterNode, "end handle")

            select(NSRange(location: nodeTextStart + 1, length: textLength - nodeTextStart - 1), in: textView)
            XCTAssertEqual(textView.selectedRange, NSRange(location: nodeStart, length: textLength - nodeStart), "start handle dragged into the node. \(describe(textView))")
            flushMainQueue()
            assertEngineSelection(fixture, anchor: Self.tagDocPos, head: Self.paragraphContentEnd, "start handle")
        }
    }

    func testTypingBesideANodeDoesNotInheritBoxOrEdgeAttributes() throws {
        try withFixture(themeJSON: styledNodeThemeJSON()) { fixture in
            let textView = fixture.textView
            let blockFont = try XCTUnwrap(textView.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let blockColor = try XCTUnwrap(textView.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            let nodeFont = try XCTUnwrap(textView.textStorage.attribute(.font, at: nodeTextStart, effectiveRange: nil) as? UIFont)
            XCTAssertNotEqual(nodeFont.pointSize, blockFont.pointSize, "the fixture node must have its own font")
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))

            for caret in [nodeStart, nodeEnd] {
                select(NSRange(location: caret, length: 0), in: textView)
                let typing = textView.typingAttributes
                let context = "caret \(caret): \(typing)"
                XCTAssertNil(typing[editorInlineNodeBoxAttribute], context)
                XCTAssertNil(typing[editorInlineNodeEdgeAttribute], context)
                XCTAssertEqual((typing[.font] as? UIFont)?.pointSize, blockFont.pointSize, context)
                XCTAssertEqual((typing[.font] as? UIFont)?.fontName, blockFont.fontName, context)
                XCTAssertEqual(typing[.foregroundColor] as? UIColor, blockColor, context)
            }

            select(NSRange(location: nodeEnd, length: 0), in: textView)
            textView.insertText(Self.typedText)
            flushMainQueue()

            let typedOffset = (textView.textStorage.string as NSString).range(of: Self.typedText + Self.textAfterNode).location
            let context = describe(textView)
            XCTAssertEqual(typedOffset, nodeEnd, context)
            XCTAssertNil(textView.textStorage.attribute(editorInlineNodeBoxAttribute, at: typedOffset, effectiveRange: nil), context)
            XCTAssertNil(textView.textStorage.attribute(editorInlineNodeEdgeAttribute, at: typedOffset, effectiveRange: nil), context)
            XCTAssertEqual((textView.textStorage.attribute(.font, at: typedOffset, effectiveRange: nil) as? UIFont)?.pointSize, blockFont.pointSize, context)
            XCTAssertEqual(try nodeTexts(fixture), [Self.nodeText], context)
        }
    }

    func testWordGranularityBesideANodeStopsAtTheNodeEdge() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            let beforeNode = NSRange(location: 0, length: nodeStart)
            let afterNode = NSRange(location: nodeEnd, length: (Self.textAfterNode as NSString).length)
            let cases = [
                WordCase(offset: nodeStart - 1, direction: .storage(.forward), expected: beforeNode),
                WordCase(offset: nodeStart - 1, direction: .storage(.backward), expected: beforeNode),
                WordCase(offset: nodeEnd, direction: .storage(.forward), expected: afterNode),
                WordCase(offset: nodeEnd + 1, direction: .storage(.backward), expected: afterNode)
            ]
            for testCase in cases {
                let position = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: testCase.offset))
                let word = textView.tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: testCase.direction)
                XCTAssertEqual(word.map { utf16Range($0, in: textView) }, testCase.expected,
                    "word at \(testCase.offset) \(testCase.direction.rawValue); \(describe(textView))")
            }

            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            for caret in [nodeStart, nodeEnd] {
                select(NSRange(location: caret, length: 0), in: textView)
                textView.setMarkedText(Self.markedText, selectedRange: NSRange(location: (Self.markedText as NSString).length, length: 0))
                let marked = try XCTUnwrap(textView.markedTextRange.map { utf16Range($0, in: textView) }, "caret \(caret)")
                let node = try onlyNodeRange(in: textView)
                XCTAssertEqual(NSIntersectionRange(marked, node).length, 0, "caret \(caret): marked \(marked) node \(node); \(describe(textView))")
                textView.unmarkText()
                flushMainQueue()
                XCTAssertEqual(try nodeTexts(fixture), [Self.nodeText], "caret \(caret); \(describe(textView))")
                XCTAssertEqual(textView.textStorage.string, textView.lastAuthorizedText, "caret \(caret)")
            }
            XCTAssertEqual(
                textView.textStorage.string,
                Self.textBeforeNode + Self.markedText + InlineNodeEdgeWrapTests.startEdge + Self.nodeText
                    + InlineNodeEdgeWrapTests.endEdge + Self.markedText + Self.textAfterNode,
                describe(textView)
            )
        }
    }

    func testReplacementThatCutsANodeIsRejectedAndKeepsTheAuthoritativeText() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            flushMainQueue()
            let renderedText = textView.textStorage.string
            let documentBefore = fixture.adapter.documentJson()
            let revisionBefore = fixture.adapter.baseDocumentRevision
            let cutRange = NSRange(location: 1, length: nodeTextStart)
            let replacementLength = (Self.replacementText as NSString).length

            replaceThroughKeyboard(cutRange, in: textView)
            XCTAssertEqual(fixture.adapter.documentJson(), documentBefore, "keyboard replacement. \(describe(textView))")
            XCTAssertEqual(textView.textStorage.string, renderedText, "keyboard replacement. \(describe(textView))")
            XCTAssertEqual(try onlyNodeRange(in: textView), tagNodeRange, "keyboard replacement")

            replaceInNativeStorage(cutRange, in: textView)
            XCTAssertEqual(fixture.adapter.documentJson(), documentBefore, "native storage replacement. \(describe(textView))")
            XCTAssertEqual(textView.textStorage.string, renderedText, "native storage replacement. \(describe(textView))")
            XCTAssertEqual(textView.textStorage.string, textView.lastAuthorizedText, "native storage replacement")
            XCTAssertEqual(try onlyNodeRange(in: textView), tagNodeRange, "native storage replacement")
            XCTAssertEqual(fixture.adapter.baseDocumentRevision, revisionBefore, "the engine applied neither cut")

            replaceThroughKeyboard(NSRange(location: 1, length: 1), in: textView)
            replaceInNativeStorage(NSRange(location: 0, length: 1), in: textView)
            let expectedText = Self.replacementText + Self.replacementText + InlineNodeEdgeWrapTests.startEdge + Self.nodeText
                + InlineNodeEdgeWrapTests.endEdge + Self.textAfterNode
            XCTAssertEqual(textView.textStorage.string, expectedText, "replacements beside the node apply. \(describe(textView))")
            XCTAssertEqual(textView.textStorage.string, textView.lastAuthorizedText)
            XCTAssertEqual(try onlyNodeRange(in: textView), NSRange(location: 2 * replacementLength, length: tagNodeRange.length))
            XCTAssertEqual(try nodeTexts(fixture), [Self.nodeText])
        }
    }

    private func replaceThroughKeyboard(_ range: NSRange, in textView: EditorTextView) {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end)
        else { return XCTFail("no text range for \(range); \(describe(textView))") }
        textView.replace(textRange, withText: Self.replacementText)
        flushMainQueue()
    }

    private func replaceInNativeStorage(_ range: NSRange, in textView: EditorTextView) {
        textView.textStorage.replaceCharacters(in: range, with: Self.replacementText)
        select(NSRange(location: range.location + (Self.replacementText as NSString).length, length: 0), in: textView)
        flushMainQueue()
    }

    func testAccessibilityValueOmitsEdgeCharacters() throws {
        try withFixture { fixture in
            let value = try XCTUnwrap(fixture.textView.accessibilityValue)
            let edgeScalars = Set((InlineNodeEdgeWrapTests.startEdge + InlineNodeEdgeWrapTests.endEdge).unicodeScalars)

            XCTAssertTrue(value.contains(Self.textBeforeNode + Self.nodeText + Self.textAfterNode), value.debugDescription)
            XCTAssertFalse(value.unicodeScalars.contains { edgeScalars.contains($0) }, value.debugDescription)
        }
    }

    func testCustomActionNamedWithNodeTextAppearsWhenTheSelectionTouchesTheNode() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            fixture.host.setInlineNodePressEnabled(true)
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            let touching = [
                NSRange(location: nodeStart, length: 0),
                NSRange(location: nodeEnd, length: 0),
                NSRange(location: 0, length: textView.textStorage.length)
            ]
            for selection in touching {
                select(selection, in: textView)
                let actions = nodeActions(in: textView)
                XCTAssertEqual(actions.map(\.name), [Self.nodeText], "selection \(textView.selectedRange)")
                let pressesBefore = fixture.presses.payloads.count
                let performed = actions.first.map { $0.actionHandler?($0) ?? false } ?? false
                flushMainQueue()
                XCTAssertTrue(performed, "selection \(textView.selectedRange)")
                XCTAssertEqual(fixture.presses.payloads.count, pressesBefore + 1, "selection \(textView.selectedRange)")
                XCTAssertEqual(fixture.presses.payloads.last?["docPos"] as? NSNumber, NSNumber(value: Self.tagDocPos))
            }

            select(NSRange(location: 0, length: 0), in: textView)
            XCTAssertTrue(nodeActions(in: textView).isEmpty, "caret away from the node")

            select(NSRange(location: nodeStart, length: 0), in: textView)
            fixture.host.setInlineNodePressEnabled(false)
            XCTAssertTrue(nodeActions(in: textView).isEmpty, "press disabled")
        }
    }

    private func nodeActions(in textView: EditorTextView) -> [UIAccessibilityCustomAction] {
        (textView.accessibilityCustomActions ?? []).filter { $0.name == Self.nodeText }
    }

    private func withFixture(
        nodeText: String = nodeText,
        themeJSON: String? = nil,
        _ body: (Fixture) throws -> Void
    ) throws {
        let editorId = makeV2Editor(configJson: Self.config)
        defer { destroyV2Editor(id: editorId) }
        let adapter = try XCTUnwrap(EditorV2Registry.adapter(forLegacyId: editorId))
        let window = makeTestWindow(frame: Self.windowFrame)
        let host = NativeEditorExpoView()
        host.frame = Self.hostFrame
        window.addSubview(host)
        window.makeKeyAndVisible()
        defer {
            _ = host.richTextView.textView.resignFirstResponder()
            host.setEditorId(0)
            window.isHidden = true
        }
        let presses = PressRecorder()
        host.onInlineNodePressForTesting = { presses.payloads.append($0) }
        if let themeJSON { host.setThemeJson(themeJSON) }
        host.setEditorId(editorId)
        XCTAssertTrue(host.richTextView.textView.applyUpdateJSON(try XCTUnwrap(adapter.setContentJson(try tagDocument(nodeText: nodeText)))))
        host.layoutIfNeeded()
        host.richTextView.textView.layoutManager.ensureLayout(for: host.richTextView.textView.textContainer)
        try body(Fixture(host: host, adapter: adapter, editorId: editorId, presses: presses))
    }

    private func tagDocument(nodeText: String) throws -> String {
        let document: [String: Any] = [
            "type": "doc",
            "content": [[
                "type": "paragraph",
                "content": [
                    ["type": "text", "text": Self.textBeforeNode],
                    ["type": Self.tagNodeType, "attrs": ["id": Self.tagID], "content": [["type": "text", "text": nodeText]]],
                    ["type": "text", "text": Self.textAfterNode]
                ]
            ]]
        ]
        return try XCTUnwrap(String(data: try JSONSerialization.data(withJSONObject: document), encoding: .utf8))
    }

    private func paddedThemeJSON() -> String {
        themeJSON([
            "paddingLeft": Self.horizontalPadding,
            "paddingRight": Self.horizontalPadding,
            "paddingTop": Self.verticalPadding,
            "paddingBottom": Self.verticalPadding
        ])
    }

    private func styledNodeThemeJSON() -> String {
        themeJSON(["color": Self.nodeColor, "fontSize": Self.nodeFontSize])
    }

    private func themeJSON(_ style: [String: Any]) -> String {
        let theme: [String: Any] = ["version": 1, "inlineNodes": [Self.tagNodeType: style]]
        let data = (try? JSONSerialization.data(withJSONObject: theme)) ?? Data()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func nodeTexts(_ fixture: Fixture) throws -> [String] {
        let json = try XCTUnwrap(fixture.adapter.documentJson())
        let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        var texts: [String] = []
        func walk(_ node: [String: Any]) {
            if node["type"] as? String == Self.tagNodeType {
                texts.append(((node["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined())
                XCTAssertEqual((node["attrs"] as? [String: Any])?["id"] as? NSNumber, NSNumber(value: Self.tagID), "node attrs \(node)")
            }
            ((node["content"] as? [[String: Any]]) ?? []).forEach(walk)
        }
        walk(document)
        return texts
    }

    private func engineSelection(_ fixture: Fixture) -> [String: Any] {
        let json = EditorV2Shadow.getSelection(id: fixture.editorId)
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
    }

    private func assertEngineSelection(
        _ fixture: Fixture,
        anchor: UInt32,
        head: UInt32,
        _ context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let selection = engineSelection(fixture)
        XCTAssertEqual((selection["anchor"] as? NSNumber)?.uint32Value, anchor, "\(context): \(selection)", file: file, line: line)
        XCTAssertEqual((selection["head"] as? NSNumber)?.uint32Value, head, "\(context): \(selection)", file: file, line: line)
    }

    private func select(_ range: NSRange, in textView: EditorTextView) {
        textView.selectedRange = range
        textView.textViewDidChangeSelection(textView)
    }

    private func utf16Range(_ range: UITextRange, in textView: EditorTextView) -> NSRange {
        let start = textView.offset(from: textView.beginningOfDocument, to: range.start)
        return NSRange(location: start, length: textView.offset(from: range.start, to: range.end))
    }

    private func onlyNodeRange(in textView: EditorTextView, file: StaticString = #filePath, line: UInt = #line) throws -> NSRange {
        let storage = textView.textStorage
        var ranges: [NSRange] = []
        storage.enumerateAttribute(editorInlineNodeBoxAttribute, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { ranges.append(range) }
        }
        XCTAssertEqual(ranges.count, 1, describe(textView), file: file, line: line)
        return try XCTUnwrap(ranges.first, file: file, line: line)
    }

    private func onlyPiece(in textView: EditorTextView, file: StaticString = #filePath, line: UInt = #line) throws -> EditorInlineNodeBoxPiece {
        let pieces = textView.editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: try onlyNodeRange(in: textView, file: file, line: line))
        XCTAssertEqual(pieces.count, 1, "\(pieces); \(describe(textView))", file: file, line: line)
        return try XCTUnwrap(pieces.first, file: file, line: line)
    }

    private func point(overCharacterAt index: Int, in textView: EditorTextView) -> CGPoint {
        let manager = textView.layoutManager
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: textView.textContainer)
        return viewPoint(CGPoint(x: rect.midX, y: rect.midY), in: textView)
    }

    private func viewPoint(_ containerPoint: CGPoint, in textView: EditorTextView) -> CGPoint {
        CGPoint(x: containerPoint.x + textView.textContainerInset.left, y: containerPoint.y + textView.textContainerInset.top)
    }

    private func describe(_ textView: EditorTextView) -> String {
        "text \(textView.textStorage.string.debugDescription) selection \(textView.selectedRange) first responder \(textView.isFirstResponder)"
    }
}
