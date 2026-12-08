import UIKit.UIGestureRecognizerSubclass
import XCTest

private final class StubTouch: UITouch {
    private let point: CGPoint
    private let taps: Int

    init(at point: CGPoint, tapCount: Int) {
        self.point = point
        taps = tapCount
        super.init()
    }

    override var tapCount: Int { taps }

    override func location(in view: UIView?) -> CGPoint { point }
}

private final class DependencyRecordingTap: UITapGestureRecognizer {
    private(set) var failureRequirements: [UIGestureRecognizer] = []

    override func require(toFail otherGestureRecognizer: UIGestureRecognizer) {
        failureRequirements.append(otherGestureRecognizer)
        super.require(toFail: otherGestureRecognizer)
    }
}

private enum FailureRequirementCapture {
    static var requirements: [(recognizer: UIGestureRecognizer, requiredToFail: UIGestureRecognizer)] = []

    static func capture<Result>(_ body: () throws -> Result) rethrows -> Result {
        let original = class_getInstanceMethod(UIGestureRecognizer.self, #selector(UIGestureRecognizer.require(toFail:)))
        let recording = class_getInstanceMethod(UIGestureRecognizer.self, #selector(UIGestureRecognizer.recordingRequire(toFail:)))
        guard let original, let recording else { return try body() }
        requirements.removeAll()
        method_exchangeImplementations(original, recording)
        defer {
            method_exchangeImplementations(original, recording)
            requirements.removeAll()
        }
        return try body()
    }
}

private extension UIGestureRecognizer {
    @objc func recordingRequire(toFail otherGestureRecognizer: UIGestureRecognizer) {
        FailureRequirementCapture.requirements.append((self, otherGestureRecognizer))
        recordingRequire(toFail: otherGestureRecognizer)
    }
}

private final class RecognizedTap: UITapGestureRecognizer {
    private let point: CGPoint

    init(at point: CGPoint) {
        self.point = point
        super.init(target: nil, action: nil)
    }

    override var state: UIGestureRecognizer.State {
        get { .ended }
        set { _ = newValue }
    }

    override func location(in view: UIView?) -> CGPoint { point }
}

private final class RecognizedLongPress: UILongPressGestureRecognizer {
    private let point: CGPoint

    init(at point: CGPoint) {
        self.point = point
        super.init(target: nil, action: nil)
    }

    override var state: UIGestureRecognizer.State {
        get { .began }
        set { _ = newValue }
    }

    override func location(in view: UIView?) -> CGPoint { point }
}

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
    private static let cellTagDocPos: UInt32 = 6
    private static let edgeAdvanceTolerance: CGFloat = 0.5
    private static let tableTextNodeSpec = #"{"name":"text","content":"","group":"inline","role":"text"}"#
    private static let tagNodeSpec = #"{"name":"tag","content":"inline*","group":"inline","role":"inline","attrs":{"id":{"default":null}}}"#
    private static let config = #"{"initialization":{"type":"localEmpty"},"schema":{"nodes":["#
        + #"{"name":"doc","content":"block+","role":"doc"},"#
        + #"{"name":"paragraph","content":"inline*","group":"block","role":"textBlock","htmlTag":"p"},"#
        + tableTextNodeSpec + ","
        + tagNodeSpec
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
                tapPressableNode(at: point, in: textView, context)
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

    func testFirstNodeArrivingThroughTheNativeTextReplacementGetsEdgesBoxAndPress() throws {
        struct EditingPass {
            let mask: NSTextStorage.EditActions
            let range: NSRange
            let holdsEdge: Bool
        }
        try withFixture(themeJSON: paddedThemeJSON(), document: try plainDocument()) { fixture in
            let textView = fixture.textView
            fixture.host.setInlineNodePressEnabled(true)
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            flushMainQueue()
            select(NSRange(location: nodeStart, length: 0), in: textView)
            XCTAssertFalse(textView.editorLayoutManager.holdsInlineNodeEdges, "the fixture starts without nodes. \(describe(textView))")

            var passes: [EditingPass] = []
            let observer = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification,
                object: textView.textStorage,
                queue: nil
            ) { notification in
                guard let storage = notification.object as? NSTextStorage else { return }
                passes.append(EditingPass(
                    mask: storage.editedMask,
                    range: storage.editedRange,
                    holdsEdge: EditorInlineNodeEdgeTypesetting.containsEdge(storage, in: storage.editedRange)
                ))
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let caret = PositionBridge.utf16OffsetToScalar(nodeStart, in: textView)
            let fragment = try tagFragment()
            var applied = false
            textView.performInterceptedInput {
                guard let update = fixture.adapter.insertContentJson(fragment, anchor: caret, head: caret) else { return }
                applied = textView.applyUpdateJSON(update)
            }
            flushMainQueue()
            textView.layoutManager.ensureLayout(for: textView.textContainer)

            let context = "passes \(passes.map { "mask \($0.mask.rawValue) range \($0.range) edge \($0.holdsEdge)" }); \(describe(textView))"
            XCTAssertTrue(applied, context)
            XCTAssertTrue(passes.contains { $0.mask.contains(.editedCharacters) && !$0.holdsEdge },
                "the edge characters must arrive through the native replacement without their attribute. \(context)")
            XCTAssertTrue(passes.contains { !$0.mask.contains(.editedCharacters) && $0.holdsEdge },
                "the edge attribute must then be stamped in an attribute-only pass. \(context)")
            XCTAssertEqual(try nodeTexts(fixture), [Self.nodeText], context)
            XCTAssertEqual(try onlyNodeRange(in: textView), tagNodeRange, context)
            XCTAssertTrue(textView.editorLayoutManager.holdsInlineNodeEdges, context)

            let manager = textView.layoutManager
            let startEdge = try XCTUnwrap(textView.textStorage.attribute(editorInlineNodeEdgeAttribute, at: nodeStart, effectiveRange: nil) as? EditorInlineNodeEdge, context)
            let edgeAdvance = manager.location(forGlyphAt: manager.glyphIndexForCharacter(at: nodeTextStart)).x
                - manager.location(forGlyphAt: manager.glyphIndexForCharacter(at: nodeStart)).x
            XCTAssertGreaterThan(startEdge.width, 0, context)
            XCTAssertEqual(edgeAdvance, startEdge.width, accuracy: Self.edgeAdvanceTolerance, "the start edge must reserve its padding. \(context)")
            XCTAssertFalse(try onlyPiece(in: textView).rect.isEmpty, context)

            let nodePoint = point(overCharacterAt: nodeTextStart, in: textView)
            XCTAssertEqual(textView.inlineNode(at: nodePoint)?.characterRange, tagNodeRange, context)
            tapPressableNode(at: nodePoint, in: textView, context)
            flushMainQueue()
            XCTAssertEqual(fixture.presses.payloads.count, 1, "\(fixture.presses.payloads) \(context)")
            XCTAssertEqual(fixture.presses.payloads.first?["nodeType"] as? String, Self.tagNodeType, context)
            XCTAssertEqual(fixture.presses.payloads.first?["text"] as? String, Self.nodeText, context)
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

            tapPressableNode(at: point(overCharacterAt: nodeTextStart + 1, in: textView), in: textView, describe(textView))
            flushMainQueue()

            XCTAssertEqual(fixture.presses.payloads.count, 1, "\(fixture.presses.payloads)")
            XCTAssertEqual(fixture.presses.payloads.first?["text"] as? String, Self.nodeText)
            XCTAssertFalse(textView.isFirstResponder)
        }
    }

    func testDoubleTapAndLongPressSelectTheWholeNode() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            let longPressPoint = point(overCharacterAt: nodeTextStart, in: textView)
            XCTAssertTrue(textView.gestureRecognizer(textView.inlineNodeSelectionPressRecognizer, shouldReceive: StubTouch(at: longPressPoint, tapCount: 1)))
            textView.handleInlineNodeSelectionGesture(RecognizedLongPress(at: longPressPoint))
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

    func testDoubleTapAfterACaretBesideTheNodeSelectsTheWholeNode() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            let insideNode = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: nodeTextStart))
            let word = try XCTUnwrap(textView.tokenizer.rangeEnclosingPosition(insideNode, with: .word, inDirection: .storage(.forward)))
            let wordRange = utf16Range(word, in: textView)
            for caret in [nodeStart, nodeEnd] {
                select(NSRange(location: caret, length: 0), in: textView)
                select(wordRange, in: textView)
                XCTAssertEqual(textView.selectedRange, tagNodeRange, "first tap left the caret at \(caret), double tap word \(wordRange). \(describe(textView))")
                flushMainQueue()
                assertEngineSelection(fixture, anchor: Self.tagDocPos, head: Self.positionAfterNode, "caret at \(caret) then double tap")
            }
        }
    }

    func testEveryOtherTapWaitsForTheExclusiveNodeAndImageTaps() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            let recorder = DependencyRecordingTap()
            textView.addGestureRecognizer(recorder)
            defer { textView.removeGestureRecognizer(recorder) }
            textView.installExclusiveTapDependencies()

            for exclusive in [textView.imageSelectionTapRecognizer, textView.inlineNodePressRecognizer, textView.inlineNodeSelectionTapRecognizer] {
                XCTAssertTrue(
                    recorder.failureRequirements.contains { $0 === exclusive },
                    "\(exclusive) missing from \(recorder.failureRequirements)"
                )
            }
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
            let startEdgeObject = NSRange(location: nodeStart, length: 1)
            let endEdgeObject = NSRange(location: nodeEnd - 1, length: 1)
            let cases = [
                WordCase(offset: nodeStart - 1, direction: .storage(.forward), expected: beforeNode),
                WordCase(offset: nodeStart - 1, direction: .storage(.backward), expected: beforeNode),
                WordCase(offset: nodeEnd, direction: .storage(.forward), expected: afterNode),
                WordCase(offset: nodeEnd + 1, direction: .storage(.backward), expected: afterNode),
                WordCase(offset: nodeEnd, direction: .storage(.backward), expected: endEdgeObject),
                WordCase(offset: nodeStart, direction: .storage(.forward), expected: startEdgeObject)
            ]
            for testCase in cases {
                let position = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: testCase.offset))
                let word = textView.tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: testCase.direction)
                XCTAssertEqual(word.map { utf16Range($0, in: textView) }, testCase.expected,
                    "word at \(testCase.offset) \(testCase.direction.rawValue); \(describe(textView))")
            }

            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            for edgeWord in [startEdgeObject, endEdgeObject] {
                select(NSRange(location: 0, length: 0), in: textView)
                select(edgeWord, in: textView)
                XCTAssertEqual(textView.selectedRange, tagNodeRange, "a word at the node edge \(edgeWord) selects the whole node")
            }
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

    func testReplacementThatCutsANodeInAnActiveTableCellIsRejectedAndRestoresTheCellText() throws {
        try withFixture(config: tableConfig(), document: try tableDocument()) { fixture in
            let view = fixture.host.richTextView
            XCTAssertTrue(view.bindTableCell(tableID: try fixture.adapter.editableTableID(), cellIndex: 0, contentRect: .zero))
            let input = try XCTUnwrap(view.activeTextInput as? TableCellInputTextView, "the cell input is active")
            input.layoutManager.ensureLayout(for: input.textContainer)
            select(NSRange(location: 0, length: 0), in: input)
            flushMainQueue()
            let cellText = input.textStorage.string
            let documentBefore = fixture.adapter.documentJson()
            let revisionBefore = fixture.adapter.baseDocumentRevision
            let cutRange = NSRange(location: 1, length: nodeTextStart)
            XCTAssertEqual(
                cellText,
                Self.textBeforeNode + InlineNodeEdgeWrapTests.startEdge + Self.nodeText + InlineNodeEdgeWrapTests.endEdge + Self.textAfterNode,
                describe(input)
            )

            replaceThroughKeyboard(cutRange, in: input)
            XCTAssertTrue(view.activeTextInput === input, "keyboard replacement keeps the cell active")
            XCTAssertEqual(fixture.adapter.documentJson(), documentBefore, "keyboard replacement. \(describe(input))")
            XCTAssertEqual(input.textStorage.string, cellText, "keyboard replacement. \(describe(input))")
            XCTAssertEqual(try onlyNodeRange(in: input), tagNodeRange, "keyboard replacement")

            replaceInNativeStorage(cutRange, in: input)
            XCTAssertTrue(view.activeTextInput === input, "native storage replacement keeps the cell active")
            XCTAssertEqual(fixture.adapter.documentJson(), documentBefore, "native storage replacement. \(describe(input))")
            XCTAssertEqual(input.textStorage.string, cellText, "native storage replacement. \(describe(input))")
            XCTAssertEqual(input.textStorage.string, input.lastAuthorizedText, "native storage replacement")
            XCTAssertEqual(try onlyNodeRange(in: input), tagNodeRange, "native storage replacement")
            XCTAssertEqual(fixture.adapter.baseDocumentRevision, revisionBefore, "the engine applied neither cut")

            replaceThroughKeyboard(NSRange(location: 1, length: 1), in: input)
            let expectedText = String(Self.textBeforeNode.prefix(1)) + Self.replacementText + InlineNodeEdgeWrapTests.startEdge
                + Self.nodeText + InlineNodeEdgeWrapTests.endEdge + Self.textAfterNode
            XCTAssertEqual(input.textStorage.string, expectedText, "a replacement beside the node applies in the cell. \(describe(input))")
            XCTAssertEqual(input.textStorage.string, input.lastAuthorizedText)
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

    func testDoubleTapOnANodeWithAHandlerPressesOnceThenSelectsTheWholeNode() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            flushMainQueue()
            let nodePoint = point(overCharacterAt: nodeTextStart, in: textView)
            let textPoint = point(overCharacterAt: 0, in: textView)
            let press = textView.inlineNodePressRecognizer
            let selectionTap = textView.inlineNodeSelectionTapRecognizer
            func receives(_ recognizer: UIGestureRecognizer, _ point: CGPoint, tapCount: Int) -> Bool {
                textView.gestureRecognizer(recognizer, shouldReceive: StubTouch(at: point, tapCount: tapCount))
            }

            XCTAssertFalse(receives(press, nodePoint, tapCount: 1), "no press recognizer without a handler")
            XCTAssertFalse(receives(selectionTap, nodePoint, tapCount: 1), "no node double tap without a handler")
            XCTAssertTrue(receives(textView.caretPlacementTapRecognizer, nodePoint, tapCount: 1), "without a handler the tap places the caret")

            fixture.host.setInlineNodePressEnabled(true)
            XCTAssertEqual(selectionTap.numberOfTapsRequired, EditorTextView.inlineNodeSelectionTapCount)
            XCTAssertTrue(receives(press, nodePoint, tapCount: 1), "first tap presses")
            XCTAssertFalse(receives(press, nodePoint, tapCount: 2), "the second tap is not a second press")
            XCTAssertTrue(receives(selectionTap, nodePoint, tapCount: 1), "the node double tap tracks the first tap")
            XCTAssertTrue(receives(selectionTap, nodePoint, tapCount: 2), "the node double tap owns the second tap")
            XCTAssertFalse(receives(textView.caretPlacementTapRecognizer, nodePoint, tapCount: 1), "no caret on the first tap")
            XCTAssertFalse(receives(textView.caretPlacementTapRecognizer, nodePoint, tapCount: 2), "no caret on the second tap")
            XCTAssertTrue(textView.gestureRecognizer(press, shouldRecognizeSimultaneouslyWith: selectionTap), "the press must not cancel the double tap")
            XCTAssertTrue(textView.gestureRecognizer(selectionTap, shouldRecognizeSimultaneouslyWith: press))
            for recognizer in [press, selectionTap, textView.inlineNodeSelectionPressRecognizer] {
                XCTAssertFalse(receives(recognizer, textPoint, tapCount: 1), "\(recognizer) must ignore text outside nodes")
            }

            let textInteractionGestures = textView.interactions.compactMap { $0 as? UITextInteraction }.flatMap(\.gesturesForFailureRequirements)
            XCTAssertFalse(textInteractionGestures.isEmpty, "UIKit text interaction gestures")
            for gesture in textInteractionGestures {
                XCTAssertTrue(textView.gestureRecognizer(textView.inlineNodeSelectionPressRecognizer, shouldBeRequiredToFailBy: gesture), "\(gesture) waits for the node long press")
            }
            XCTAssertFalse(textView.gestureRecognizer(textView.inlineNodeSelectionPressRecognizer, shouldBeRequiredToFailBy: textView.caretPlacementTapRecognizer))

            textView.handleInlineNodePressTap(RecognizedTap(at: nodePoint))
            textView.handleInlineNodeSelectionGesture(RecognizedTap(at: nodePoint))
            flushMainQueue()

            XCTAssertEqual(fixture.presses.payloads.count, 1, "\(fixture.presses.payloads)")
            XCTAssertEqual(textView.selectedRange, tagNodeRange, describe(textView))
            assertEngineSelection(fixture, anchor: Self.tagDocPos, head: Self.positionAfterNode, "double tap with a handler")
        }
    }

    func testShiftArrowShrinksAForwardSelectionBackAcrossANode() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            select(NSRange(location: 0, length: nodeEnd), in: textView)
            select(NSRange(location: 0, length: nodeEnd - 1), in: textView)

            XCTAssertEqual(textView.selectedRange, NSRange(location: 0, length: nodeStart), describe(textView))
            flushMainQueue()
            assertEngineSelection(fixture, anchor: Self.firstTextPosition, head: Self.tagDocPos, "shift left")
        }
    }

    func testShiftArrowShrinksABackwardSelectionAcrossANodeAndKeepsItsDirection() throws {
        try withFixture { fixture in
            let textView = fixture.textView
            XCTAssertTrue(textView.placeCaret(at: point(overCharacterAt: 0, in: textView)))
            let length = textView.textStorage.length
            let sync = EditorV2Shadow.setSelectionScalar(id: fixture.editorId, scalarAnchor: UInt32(length), scalarHead: UInt32(nodeStart))
            XCTAssertTrue(textView.applyUpdateJSON(try XCTUnwrap(sync?.refreshedUpdateJSON ?? EditorV2Shadow.getCurrentState(id: fixture.editorId))))
            XCTAssertEqual(textView.selectedRange, NSRange(location: nodeStart, length: length - nodeStart), describe(textView))
            XCTAssertTrue(textView.lastAuthorizedSelectionIsBackward, "precondition: the selection is backward")

            select(NSRange(location: nodeStart + 1, length: length - nodeStart - 1), in: textView)

            XCTAssertEqual(textView.selectedRange, NSRange(location: nodeEnd, length: length - nodeEnd), describe(textView))
            let logical = textView.currentLogicalScalarSelection()
            XCTAssertEqual(logical?.anchor, UInt32(length), "anchor stays at the end")
            XCTAssertEqual(logical?.head, UInt32(nodeEnd))
            XCTAssertTrue(textView.lastAuthorizedSelectionIsBackward)
            flushMainQueue()
            assertEngineSelection(fixture, anchor: Self.paragraphContentEnd, head: Self.positionAfterNode, "shift right")
        }
    }

    func testPressAndCustomActionInAnActiveTableCellUseTheCellBinding() throws {
        try withFixture(config: tableConfig(), document: try tableDocument()) { fixture in
            XCTAssertTrue(fixture.host.richTextView.bindTableCell(tableID: try fixture.adapter.editableTableID(), cellIndex: 0, contentRect: .zero))
            let input = try XCTUnwrap(fixture.host.richTextView.activeTextInput as? TableCellInputTextView, "the cell input is active")
            input.layoutManager.ensureLayout(for: input.textContainer)
            fixture.host.setInlineNodePressEnabled(true)
            let binding = try XCTUnwrap(input.tableCellPositionMap?.binding)
            let node = try onlyNodeRange(in: input)
            let nodePoint = point(overCharacterAt: node.location + startEdgeLength, in: input)

            tapPressableNode(at: nodePoint, in: input, describe(input))
            flushMainQueue()

            let payload = try XCTUnwrap(fixture.presses.payloads.last, describe(input))
            XCTAssertEqual((payload["docPos"] as? NSNumber)?.uint32Value, Self.cellTagDocPos, "absolute docPos: \(payload)")
            XCTAssertEqual(payload["documentRevision"] as? String, String(binding.documentRevision), "\(payload)")
            XCTAssertEqual(payload["text"] as? String, Self.nodeText)
            XCTAssertEqual(payload["editorId"] as? String, String(fixture.editorId))

            XCTAssertNotNil(input.tableAccessibilityCell, "the active cell exposes its table actions")
            input.selectedRange = NSRange(location: node.location, length: 0)
            let actions = input.accessibilityCustomActions ?? []
            let nodeActions = actions.filter { $0.name == Self.nodeText }
            XCTAssertEqual(nodeActions.count, 1, "actions \(actions.map(\.name))")
            XCTAssertGreaterThan(actions.count, nodeActions.count, "the cell actions are kept: \(actions.map(\.name))")
            let pressesBefore = fixture.presses.payloads.count
            XCTAssertTrue(nodeActions.first.map { $0.actionHandler?($0) ?? false } ?? false)
            flushMainQueue()
            XCTAssertEqual(fixture.presses.payloads.count, pressesBefore + 1)
            XCTAssertEqual((fixture.presses.payloads.last?["docPos"] as? NSNumber)?.uint32Value, Self.cellTagDocPos)

            XCTAssertNotNil(fixture.adapter.setContentJson(try tableDocument(secondCellText: Self.typedText)), "the engine moves on without the cell rebinding")
            XCTAssertNotEqual(fixture.adapter.baseDocumentRevision, binding.documentRevision)
            let pressesBeforeStaleTap = fixture.presses.payloads.count
            tapPressableNode(at: nodePoint, in: input, describe(input))
            flushMainQueue()
            XCTAssertEqual(fixture.presses.payloads.count, pressesBeforeStaleTap, "a press on a stale cell binding is dropped: \(fixture.presses.payloads)")
        }
    }

    func testPressOnANodeInAnInactiveTableCellFiresWithoutActivatingTheCell() throws {
        try FailureRequirementCapture.capture { try withFixture(config: tableConfig(), document: try tableDocument()) { fixture in
            let view = fixture.host.richTextView
            let textView = view.textView
            let cellTapRequirements = FailureRequirementCapture.requirements
                .filter { $0.recognizer === view.tableCellTapRecognizer }
                .map(\.requiredToFail)
            XCTAssertTrue(
                cellTapRequirements.contains { $0 === textView.inlineNodePressRecognizer },
                "the cell tap must wait for the node press to fail; it waits for \(cellTapRequirements)"
            )
            let surface = try XCTUnwrap(view.subviews.compactMap { $0 as? EditorTableSurface }.first)
            let drawing = try XCTUnwrap(surface.subviews.compactMap { $0 as? PreparedProseDrawingView }.first)
            let tableID = try fixture.adapter.editableTableID()
            let cell = try XCTUnwrap(drawing.presentedTableCell(tableID: tableID, sourceIndex: 0), "the first cell is drawn")
            let piece = try XCTUnwrap(cell.content.blocks.flatMap(\.fragments).compactMap(\.inlineNodePiece).first, "the inactive cell draws a node box")
            let drawingPoint = CGPoint(x: cell.contentBounds.minX + piece.rect.midX, y: cell.contentBounds.minY + piece.rect.midY)
            let point = drawing.convert(drawingPoint, to: textView)
            let context = "piece \(piece) in cell \(cell.contentBounds), text view point \(point)"

            XCTAssertFalse(
                textView.gestureRecognizer(textView.inlineNodePressRecognizer, shouldReceive: StubTouch(at: point, tapCount: 1)),
                "without a handler the cell tap is unchanged. \(context)"
            )
            fixture.host.setInlineNodePressEnabled(true)
            let wasFirstResponder = textView.isFirstResponder
            tapPressableNode(at: point, in: textView, context)
            flushMainQueue()

            let payload = try XCTUnwrap(fixture.presses.payloads.last, context)
            XCTAssertEqual(fixture.presses.payloads.count, 1, "\(fixture.presses.payloads)")
            XCTAssertEqual(payload["nodeType"] as? String, Self.tagNodeType, "\(payload)")
            XCTAssertEqual((payload["docPos"] as? NSNumber)?.uint32Value, Self.cellTagDocPos, "absolute docPos: \(payload)")
            XCTAssertEqual(payload["attrsJson"] as? String, Self.tagAttrsJSON, "\(payload)")
            XCTAssertEqual(payload["text"] as? String, Self.nodeText, "\(payload)")
            XCTAssertEqual(payload["documentRevision"] as? String, String(fixture.adapter.baseDocumentRevision), "\(payload)")
            XCTAssertTrue(view.activeTextInput === textView, "the press does not activate the cell. \(context)")
            XCTAssertEqual(textView.isFirstResponder, wasFirstResponder, "the press leaves focus as it was. \(context)")

            XCTAssertNotNil(fixture.adapter.setContentJson(try tableDocument(secondCellText: Self.typedText)), "the engine moves on without a new presentation")
            tapPressableNode(at: point, in: textView, context, expectsReceive: false)
            flushMainQueue()
            XCTAssertEqual(fixture.presses.payloads.count, 1, "a press on a stale presentation is dropped: \(fixture.presses.payloads)")
        } }
    }

    private func tapPressableNode(
        at point: CGPoint,
        in textView: EditorTextView,
        _ context: String,
        expectsReceive: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(
            textView.gestureRecognizer(textView.inlineNodePressRecognizer, shouldReceive: StubTouch(at: point, tapCount: 1)),
            expectsReceive,
            "the press recognizer receive decision. \(context)",
            file: file,
            line: line
        )
        textView.handleInlineNodePressTap(RecognizedTap(at: point))
    }

    private func nodeActions(in textView: EditorTextView) -> [UIAccessibilityCustomAction] {
        (textView.accessibilityCustomActions ?? []).filter { $0.name == Self.nodeText }
    }

    private func withFixture(
        nodeText: String = nodeText,
        themeJSON: String? = nil,
        config: String = config,
        document: String? = nil,
        _ body: (Fixture) throws -> Void
    ) throws {
        let editorId = makeV2Editor(configJson: config)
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
        XCTAssertTrue(host.richTextView.textView.applyUpdateJSON(try XCTUnwrap(adapter.setContentJson(try document ?? tagDocument(nodeText: nodeText)))))
        host.layoutIfNeeded()
        host.richTextView.textView.layoutManager.ensureLayout(for: host.richTextView.textView.textContainer)
        try body(Fixture(host: host, adapter: adapter, editorId: editorId, presses: presses))
    }

    private func tagParagraph(nodeText: String) -> [String: Any] {
        [
            "type": "paragraph",
            "content": [
                ["type": "text", "text": Self.textBeforeNode],
                ["type": Self.tagNodeType, "attrs": ["id": Self.tagID], "content": [["type": "text", "text": nodeText]]],
                ["type": "text", "text": Self.textAfterNode]
            ]
        ]
    }

    private func tagDocument(nodeText: String) throws -> String {
        try jsonString(["type": "doc", "content": [tagParagraph(nodeText: nodeText)]])
    }

    private func plainDocument() throws -> String {
        try jsonString(["type": "doc", "content": [[
            "type": "paragraph",
            "content": [["type": "text", "text": Self.textBeforeNode + Self.textAfterNode]]
        ]]])
    }

    private func tagFragment() throws -> String {
        try jsonString(["type": "doc", "content": [
            ["type": Self.tagNodeType, "attrs": ["id": Self.tagID], "content": [["type": "text", "text": Self.nodeText]]]
        ]])
    }

    private func tableDocument(secondCellText: String = textAfterNode) throws -> String {
        let cells: [[String: Any]] = [
            ["type": "table_cell", "content": [tagParagraph(nodeText: Self.nodeText)]],
            ["type": "table_cell", "content": [["type": "paragraph", "content": [["type": "text", "text": secondCellText]]]]]
        ]
        return try jsonString(["type": "doc", "content": [["type": "table", "content": [["type": "table_row", "content": cells]]]]])
    }

    private func tableConfig() -> String {
        TableInputTestSchema.tableConfig.replacingOccurrences(
            of: Self.tableTextNodeSpec,
            with: Self.tableTextNodeSpec + "," + Self.tagNodeSpec
        )
    }

    private func jsonString(_ object: [String: Any]) throws -> String {
        try XCTUnwrap(String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8))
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
