import ExpoModulesCore
import XCTest

extension RichTextEditorViewTests {
    func testRightToLeftTaskMarkerIsTappableOnlyInTheRightGutter() {
        let view = EditorTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 120))
        view.attributedText = RenderBridge.renderElements(
            fromJSON: taskListJSON(items: [(text: "English", checked: false), (text: "12 שלום עולם", checked: false)]),
            baseFont: .systemFont(ofSize: 16), textColor: .label
        )
        view.layoutIfNeeded()
        let left = taskMarkerTightRect(forCharacterIndex: 0, in: view)
        let start = (view.textStorage.string as NSString).range(of: "12").location
        let line = taskListLineFragmentRect(forCharacterIndex: start, in: view)
        let right = CGPoint(x: view.bounds.width - left.midX, y: line.midY)
        let glyph = view.layoutManager.glyphIndexForCharacter(at: start)
        let used = view.layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let style = view.textStorage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
        let text = view.layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer)
        XCTAssertLessThan(text.maxX, right.x)
        let first = view.layoutManager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        XCTAssertEqual(used.maxX, view.textContainer.size.width - first.minX, accuracy: 1,
            "RTL task text should mirror the LTR inset, used=\(used), first=\(first)")
        XCTAssertTrue(view.hasTaskListMarker(at: right),
            "RTL checkbox missing at \(right), used=\(used), glyph=\(text), line=\(line), style=\(String(describing: style))")
        XCTAssertFalse(view.hasTaskListMarker(at: CGPoint(x: left.midX, y: line.midY)))
    }

    func testProjectedTaskMarkerTargetsMappedItem() throws {
        try assertProjectedTaskMarker(stale: false)
    }

    func testProjectedTaskMarkerRejectsStaleMapping() throws {
        try assertProjectedTaskMarker(stale: true)
    }

    private func assertProjectedTaskMarker(stale: Bool) throws {
        let editorId = makeV2Editor(configJson: #"{"schema":{"nodes":[{"name":"doc","content":"block+","role":"doc"},{"name":"paragraph","content":"inline*","group":"block","role":"textBlock"},{"name":"taskList","content":"listItem+","group":"block","role":"list"},{"name":"listItem","content":"paragraph block*","role":"listItem","attrs":{"checked":{"default":false}}},{"name":"text","group":"inline","role":"text"}],"marks":[]},"initialization":{"type":"localEmpty"}}"#)
        defer { destroyV2Editor(id: editorId) }
        let view = EditorTextView(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        view.bindEditor(id: editorId)
        let document = #"{"type":"doc","content":[{"type":"taskList","content":[{"type":"listItem","attrs":{"checked":false},"content":[{"type":"paragraph","content":[{"type":"text","text":"First"}]}]},{"type":"listItem","attrs":{"checked":false},"content":[{"type":"paragraph","content":[{"type":"text","text":"Target"}]}]}]}]}"#
        XCTAssertTrue(view.applyUpdateJSON(EditorV2Shadow.setJson(id: editorId, json: document)))
        let adapter = try XCTUnwrap(EditorV2Registry.adapter(forLegacyId: editorId))
        let projected = RenderBridge.renderElements(
            fromJSON: taskListJSON(items: [(text: "Target", checked: false)]),
            baseFont: view.baseFont,
            textColor: view.baseTextColor
        )
        _ = view.applyAttributedRender(projected, usedPatch: false, positionCacheUpdate: .invalidate)
        let epoch = try XCTUnwrap(adapter.positionEpoch)
        view.tableCellPositionMap = TableCellPositionMap(
            binding: .init(tableKey: "test-table", cellIndex: 11, documentRevision: adapter.baseDocumentRevision, positionEpoch: stale ? epoch + 1 : epoch),
            segments: [.init(localScalarRange: 0..<9, globalScalarStart: 8)]
        )
        view.layoutManager.ensureLayout(for: view.textContainer)
        let marker = taskMarkerTightRect(forCharacterIndex: 0, in: view)
        let point = CGPoint(x: marker.midX, y: marker.midY)
        XCTAssertTrue(view.hasTaskListMarker(at: point))
        XCTAssertEqual(view.toggleTaskListMarker(at: point), !stale)
        let data = try XCTUnwrap(EditorV2Shadow.getJson(id: editorId).data(using: .utf8))
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let items = try XCTUnwrap(content.first?["content"] as? [[String: Any]])
        XCTAssertEqual((items[0]["attrs"] as? [String: Any])?["checked"] as? Bool ?? false, false)
        XCTAssertEqual((items[1]["attrs"] as? [String: Any])?["checked"] as? Bool ?? false, !stale)
    }

    func testTaskMarkerTap_togglesCheckedStateAfterScrolling() throws {
        try assertTaskMarkerToggles(afterScrolling: true)
    }

    func testTaskMarkerTap_togglesCheckedStateWithoutScrolling() throws {
        try assertTaskMarkerToggles(afterScrolling: false)
    }

    func testTaskMarkerTap_preservesExistingFocus() throws {
        try assertTaskMarkerToggles(afterScrolling: false, initiallyFocused: true)
    }

    func testTaskMarkerTap_preservesExistingFocusAfterScrolling() throws {
        try assertTaskMarkerToggles(afterScrolling: true, initiallyFocused: true)
    }

    private func assertTaskMarkerToggles(afterScrolling: Bool, initiallyFocused: Bool = false) throws {
        let editorId = makeV2Editor(configJson: #"{"schema":{"nodes":[{"name":"doc","content":"block+","role":"doc"},{"name":"paragraph","content":"inline*","group":"block","role":"textBlock"},{"name":"taskList","content":"listItem+","group":"block","role":"list"},{"name":"listItem","content":"paragraph block*","role":"listItem","attrs":{"checked":{"default":false}}},{"name":"text","group":"inline","role":"text"}],"marks":[]},"initialization":{"type":"localEmpty"}}"#)
        defer { destroyV2Editor(id: editorId) }
        let paragraphs = Array(repeating: #"{"type":"paragraph","content":[{"type":"text","text":"Before"}]}"#, count: afterScrolling ? 12 : 0)
        let task = #"{"type":"taskList","content":[{"type":"listItem","attrs":{"checked":false},"content":[{"type":"paragraph","content":[{"type":"text","text":"Buy milk"}]}]}]}"#
        let update = EditorV2Shadow.setJson(id: editorId, json: "{\"type\":\"doc\",\"content\":[" + (paragraphs + [task]).joined(separator: ",") + "]}")
        let view = RichTextEditorView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        view.bindEditor(id: editorId, initialUpdateJSON: update)
        let window = hostEditorView(view)
        defer { window.isHidden = true }
        let textView = view.textView
        if initiallyFocused {
            XCTAssertTrue(textView.becomeFirstResponder())
        }
        XCTAssertEqual(textView.isFirstResponder, initiallyFocused)
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let start = (textView.textStorage.string as NSString).range(of: "Buy milk").location
        XCTAssertNotEqual(start, NSNotFound)
        guard start != NSNotFound else { return }
        flushMainQueue()
        textView.layoutIfNeeded()
        if afterScrolling {
            let contentLaidOut = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                textView.contentSize.height >= textView.layoutManager.usedRect(for: textView.textContainer).maxY
                    + textView.textContainerInset.top
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [contentLaidOut], timeout: 2), .completed,
                "UIKit must publish the laid-out content extent before scrolling")
            let marker = taskMarkerTightRect(forCharacterIndex: start, in: textView)
            let maximumOffset = textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom
            let targetOffset = marker.midY + textView.contentOffset.y - textView.bounds.height / 2
            textView.setContentOffset(CGPoint(x: 0, y: min(targetOffset, maximumOffset)), animated: false)
            XCTAssertGreaterThan(textView.contentOffset.y, 0)
        }
        for checked in [true, false] {
            let marker = taskMarkerTightRect(forCharacterIndex: start, in: textView)
            let point = textView.convert(
                CGPoint(
                    x: marker.midX + textView.contentOffset.x,
                    y: marker.midY + textView.contentOffset.y
                ),
                to: view
            )
            XCTAssertTrue(view.bounds.contains(point),
                "checked=\(checked) point=\(point) marker=\(marker) bounds=\(view.bounds) offset=\(textView.contentOffset) inset=\(textView.adjustedContentInset)")
            XCTAssertFalse(textView.canPlaceCaret(at: view.convert(point, to: textView)))
            XCTAssertTrue(view.taskListMarkerTapOverlayInterceptsPointForTesting(point))
            let previousOffset = textView.contentOffset
            XCTAssertTrue(view.tapTaskListMarkerOverlayForTesting(at: point))
            if afterScrolling {
                XCTAssertEqual(textView.contentOffset, previousOffset,
                    "Toggling checked=\(checked) must preserve the scrolled viewport")
            }
            XCTAssertEqual(textView.isFirstResponder, initiallyFocused)
            let data = try XCTUnwrap(EditorV2Shadow.getJson(id: editorId).data(using: .utf8))
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let content = try XCTUnwrap(document["content"] as? [[String: Any]])
            let taskList = try XCTUnwrap(content.first(where: { $0["type"] as? String == "taskList" }))
            let items = try XCTUnwrap(taskList["content"] as? [[String: Any]])
            let item = try XCTUnwrap(items.first)
            let attrs = item["attrs"] as? [String: Any]
            XCTAssertEqual(attrs?["checked"] as? Bool ?? false, checked)
            flushMainQueue()
            if afterScrolling {
                XCTAssertEqual(textView.contentOffset, previousOffset,
                    "Deferred layout after toggling checked=\(checked) must preserve the scrolled viewport")
            }
            XCTAssertEqual(textView.isFirstResponder, initiallyFocused)
        }
    }

    func testTaskMarkerHitTest_hitsCheckboxCenterOfSingleTaskItem() {
        let attributed = RenderBridge.renderElements(
            fromJSON: taskListJSON(items: [(text: "Buy milk", checked: false)]),
            baseFont: .systemFont(ofSize: 16),
            textColor: .label
        )
        let textView = EditorTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        textView.attributedText = attributed
        textView.layoutIfNeeded()

        let markerRect = taskMarkerTightRect(forCharacterIndex: 0, in: textView)
        let point = CGPoint(x: markerRect.midX, y: markerRect.midY)

        XCTAssertTrue(
            textView.hasTaskListMarker(at: point),
            "tapping the checkbox center of the only task item must register a hit. markerRect=\(markerRect)"
        )
    }

    func testTaskMarkerHitTest_missesTapFarFromAnyMarker() {
        let attributed = RenderBridge.renderElements(
            fromJSON: taskListJSON(items: [(text: "Buy milk", checked: false)]),
            baseFont: .systemFont(ofSize: 16),
            textColor: .label
        )
        let textView = EditorTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        textView.attributedText = attributed
        textView.layoutIfNeeded()

        let farPoint = CGPoint(x: 220, y: 300)

        XCTAssertFalse(
            textView.hasTaskListMarker(at: farPoint),
            "tapping far outside every marker's tap-slop rect must not register a hit"
        )
    }

    func testTaskMarkerHitTest_hitsRealItemStartButMissesHardBreakContinuationLine() {
        let json = """
        [
            {"type": "blockStart", "nodeType": "listItem", "depth": 1,
            "listContext": {"ordered": false, "index": 1, "total": 1, "start": 1, "isFirst": true, "isLast": true, "kind": "task", "checked": false}},
            {"type": "blockStart", "nodeType": "paragraph", "depth": 2},
            {"type": "textRun", "text": "Line one", "marks": []},
            {"type": "voidInline", "nodeType": "hardBreak", "docPos": 8},
            {"type": "textRun", "text": "Line two", "marks": []},
            {"type": "blockEnd"},
            {"type": "blockEnd"}
        ]
        """
        let attributed = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: .systemFont(ofSize: 16),
            textColor: .label
        )
        let textView = EditorTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        textView.attributedText = attributed
        textView.layoutIfNeeded()

        let nsString = attributed.string as NSString
        XCTAssertEqual(nsString as String, "Line one\nLine two")

        let realStart = 0
        let hardBreakContinuationStart = nsString.range(of: "Line two").location
        XCTAssertGreaterThan(hardBreakContinuationStart, realStart)

        let realStartMarkerRect = taskMarkerTightRect(forCharacterIndex: realStart, in: textView)
        XCTAssertTrue(
            textView.hasTaskListMarker(at: CGPoint(x: realStartMarkerRect.midX, y: realStartMarkerRect.midY)),
            "the true task-item paragraph start must still register a hit. markerRect=\(realStartMarkerRect)"
        )

        // The checkbox's tap-slop (dy: -8) is intentionally taller than one
        // line's pitch (that generosity is what the straddle tests below
        // cover), so a point near the hard-break continuation line
        // legitimately still resolves to the REAL item's marker via slop.
        // A bare hasTaskListMarker(_:) Bool can't distinguish "correctly
        // matched the real marker via slop" from "incorrectly manufactured
        // a phantom marker for the hard-break line" — assert on the
        // resolved paragraph identity instead.
        let continuationLineRect = taskListLineFragmentRect(forCharacterIndex: hardBreakContinuationStart, in: textView)
        let continuationProbe = CGPoint(x: realStartMarkerRect.midX, y: continuationLineRect.midY)
        XCTAssertEqual(
            textView.taskListMarkerParagraphStartForTesting(at: continuationProbe),
            realStart,
            """
            a paragraph start created by a hard break must never be resolved \
            as its own distinct task-item start (paragraphStart=\(hardBreakContinuationStart)) \
            — any match at this position must be attributed to the real \
            item start (paragraphStart=\(realStart)). \
            continuationLineRect=\(continuationLineRect) probe=\(continuationProbe)
            """
        )
    }

    /// Behavior-pinning test: with the OLD whole-document scan this already
    /// passes. It exists to guard the point-first rewrite, which must keep
    /// resolving the touched line ONLY — never falling back to matching
    /// some other task item's marker rect elsewhere in the document.
    func testTaskMarkerHitTest_missOnPlainLineAmongManyTaskItems() {
        let taskItems = (0..<200).map { (text: "Task \($0)", checked: false) }
        var json = taskListJSON(items: taskItems)
        json.removeLast() // drop the closing "]"
        json += """
        ,
        {"type": "blockStart", "nodeType": "paragraph", "depth": 0},
        {"type": "textRun", "text": "Just a plain paragraph", "marks": []},
        {"type": "blockEnd"}
        ]
        """

        let attributed = RenderBridge.renderElements(
            fromJSON: json,
            baseFont: .systemFont(ofSize: 16),
            textColor: .label
        )
        let textView = EditorTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 6000))
        textView.attributedText = attributed
        textView.layoutIfNeeded()

        let nsString = attributed.string as NSString
        let plainParagraphStart = nsString.range(of: "Just a plain paragraph").location
        XCTAssertGreaterThan(plainParagraphStart, 0)

        let plainLineRect = taskListLineFragmentRect(forCharacterIndex: plainParagraphStart, in: textView)
        // Tap over the plain paragraph's leading edge, exactly where a task
        // marker WOULD be drawn if this line were a task item.
        let probe = CGPoint(x: plainLineRect.minX - 20, y: plainLineRect.midY)

        XCTAssertFalse(
            textView.hasTaskListMarker(at: probe),
            """
            the tapped line is a plain paragraph, not a task item — it must \
            miss even though 200 other lines in the document ARE task \
            items. probe=\(probe) plainLineRect=\(plainLineRect)
            """
        )
    }

    /// Caveat coverage: the tap-slop inset (`insetBy(dx: -10, dy: -8)`) can
    /// be taller than the line pitch, so a point still inside a marker's
    /// slop zone can glyph-resolve, via point-first lookup, to the
    /// PREVIOUS task item's line. The implementation must probe
    /// point.y - 8 (in addition to the primary lookup) to still find that
    /// marker instead of missing outright.
    func testTaskMarkerHitTest_tapSlopAboveMarkerStillHitsWhenGlyphLookupLandsOnPreviousLine() {
        let attributed = RenderBridge.renderElements(
            fromJSON: taskListJSON(items: [
                (text: "Alpha", checked: false),
                (text: "Bravo", checked: false),
                (text: "Charlie", checked: false)
            ]),
            // A small font keeps line pitch well under the ~24pt checkbox
            // height, guaranteeing the slop zone bleeds into neighboring
            // lines.
            baseFont: .systemFont(ofSize: 8),
            textColor: .label
        )
        let textView = EditorTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 200))
        textView.attributedText = attributed
        textView.layoutIfNeeded()

        let nsString = attributed.string as NSString
        let bravoStart = nsString.range(of: "Bravo").location
        XCTAssertGreaterThan(bravoStart, 0)

        let bravoMarkerRect = taskMarkerTightRect(forCharacterIndex: bravoStart, in: textView)
        let slopRect = bravoMarkerRect.insetBy(dx: -10, dy: -8)
        let probe = CGPoint(x: slopRect.midX, y: slopRect.minY + 1)

        let resolvedParagraphStart = taskListParagraphStart(forGlyphResolving: probe, in: textView)
        XCTAssertNotEqual(
            resolvedParagraphStart,
            bravoStart,
            """
            test setup invalid: probe must glyph-resolve to a DIFFERENT \
            line than Bravo's to exercise the straddling-inset caveat. \
            resolvedParagraphStart=\(resolvedParagraphStart) bravoStart=\(bravoStart) \
            slopRect=\(slopRect) probe=\(probe)
            """
        )

        XCTAssertTrue(
            textView.hasTaskListMarker(at: probe),
            """
            probe is inside Bravo's tap-slop rect \(slopRect) even though it \
            glyph-resolves to a different line \
            (resolvedParagraphStart=\(resolvedParagraphStart)) — the \
            point-first hit test must still find Bravo's marker by probing \
            point.y +/- 8. probe=\(probe)
            """
        )
    }

    /// Symmetric to the above: a point inside a marker's slop zone that
    /// glyph-resolves to the NEXT task item's line must still hit, via a
    /// point.y + 8 probe.
    func testTaskMarkerHitTest_tapSlopBelowMarkerStillHitsWhenGlyphLookupLandsOnNextLine() {
        let attributed = RenderBridge.renderElements(
            fromJSON: taskListJSON(items: [
                (text: "Alpha", checked: false),
                (text: "Bravo", checked: false),
                (text: "Charlie", checked: false)
            ]),
            baseFont: .systemFont(ofSize: 8),
            textColor: .label
        )
        let textView = EditorTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 200))
        textView.attributedText = attributed
        textView.layoutIfNeeded()

        let nsString = attributed.string as NSString
        let bravoStart = nsString.range(of: "Bravo").location
        XCTAssertGreaterThan(bravoStart, 0)

        let bravoMarkerRect = taskMarkerTightRect(forCharacterIndex: bravoStart, in: textView)
        let slopRect = bravoMarkerRect.insetBy(dx: -10, dy: -8)
        let probe = CGPoint(x: slopRect.midX, y: slopRect.maxY - 1)

        let resolvedParagraphStart = taskListParagraphStart(forGlyphResolving: probe, in: textView)
        XCTAssertNotEqual(
            resolvedParagraphStart,
            bravoStart,
            """
            test setup invalid: probe must glyph-resolve to a DIFFERENT \
            line than Bravo's to exercise the straddling-inset caveat. \
            resolvedParagraphStart=\(resolvedParagraphStart) bravoStart=\(bravoStart) \
            slopRect=\(slopRect) probe=\(probe)
            """
        )

        XCTAssertTrue(
            textView.hasTaskListMarker(at: probe),
            """
            probe is inside Bravo's tap-slop rect \(slopRect) even though it \
            glyph-resolves to a different line \
            (resolvedParagraphStart=\(resolvedParagraphStart)) — the \
            point-first hit test must still find Bravo's marker by probing \
            point.y +/- 8. probe=\(probe)
            """
        )
    }

}
