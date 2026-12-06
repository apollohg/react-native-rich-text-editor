import UIKit
import XCTest

private enum InlineNodeEdgeMeasurement {
    static let benchmarkEnvironmentKey = "PREPARED_PROSE_DEVICE_BENCHMARK"
    static let benchmarkEnabledValue = "1"
    static let skipReason = "Run through NativeEditorPreparedProsePerformance."
    static let logTag = "[NativePerformanceTests]"
    static let font = UIFont.systemFont(ofSize: 17)
    static let edgeWidth: CGFloat = 4
    static let words = ["lorem", "ipsum", "dolor", "sit", "amet", "consectetur", "adipiscing", "elit"]
    static let wordsPerParagraph = 50
    static let paragraphCount = 40
    static let wordSeparator = " "
    static let paragraphSeparator = "\n"
    static let typedText = "lorem ipsum "
    static let insertionCount = 200
    static let rounds = 4
    static let viewportHeight: CGFloat = 844
    static let nodeText = String(repeating: "x", count: 40)
    static let nodeTrailingText = " bbbb"
    static let typingMedianTolerance = 0.10
    static let layoutWarmUpCount = 5
    static let layoutSampleCount = 100
    static let layoutMedianTolerance = 0.05
    static let layoutHeight: CGFloat = 10_000
    static let tailPercentile = 95
    static let percentileScale = 100
    static let millisecondsPerSecond = 1_000.0
    static let nanosecondsPerSecond = 1_000_000_000.0

    struct Summary {
        let median: Double
        let tail: Double
    }

    enum TypingScenario: String, CaseIterable {
        case engineWithoutNodes = "engine typing, no nodes"
        case textStorageWithoutNodes = "text storage typing, no nodes"
        case textStorageWithNodeInWindow = "text storage typing, node in the window"

        var hasNode: Bool { self == .textStorageWithNodeInWindow }
    }

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment[benchmarkEnvironmentKey] == benchmarkEnabledValue
    }

    static var paragraphs: [String] {
        (0..<paragraphCount).map { paragraph in
            (0..<wordsPerParagraph).map { word in
                words[(paragraph + word) % words.count]
            }.joined(separator: wordSeparator)
        }
    }

    static var nodeTextWidth: CGFloat {
        NSAttributedString(string: nodeText, attributes: [.font: font]).size().width
    }

    static func summary(of durations: [Double]) -> Summary {
        let sorted = durations.sorted()
        return Summary(median: sorted[sorted.count / 2], tail: sorted[sorted.count * tailPercentile / percentileScale])
    }

    static func milliseconds(_ seconds: Double) -> String {
        String(format: "%.3f", seconds * millisecondsPerSecond)
    }

    static func stockTextContainer() -> NSTextContainer {
        NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    }
}

extension NativePerformanceTests {
    func testPerformance_inlineNodeEdgeTypingLatencyMatchesStockContainer() throws {
        try XCTSkipUnless(InlineNodeEdgeMeasurement.isEnabled, InlineNodeEdgeMeasurement.skipReason)
        for scenario in InlineNodeEdgeMeasurement.TypingScenario.allCases {
            var stock: [Double] = []
            var edge: [Double] = []
            for round in 0..<InlineNodeEdgeMeasurement.rounds {
                let edgeRunsFirst = !round.isMultiple(of: 2)
                if edgeRunsFirst { edge += try inlineNodeEdgeTypingDurations(scenario, container: nil) }
                stock += try inlineNodeEdgeTypingDurations(scenario, container: InlineNodeEdgeMeasurement.stockTextContainer())
                if !edgeRunsFirst { edge += try inlineNodeEdgeTypingDurations(scenario, container: nil) }
            }
            let stockSummary = InlineNodeEdgeMeasurement.summary(of: stock)
            let edgeSummary = InlineNodeEdgeMeasurement.summary(of: edge)
            print("\(InlineNodeEdgeMeasurement.logTag) inline node edge typing latency, \(scenario.rawValue): stock container median \(InlineNodeEdgeMeasurement.milliseconds(stockSummary.median)) ms p\(InlineNodeEdgeMeasurement.tailPercentile) \(InlineNodeEdgeMeasurement.milliseconds(stockSummary.tail)) ms; edge container median \(InlineNodeEdgeMeasurement.milliseconds(edgeSummary.median)) ms p\(InlineNodeEdgeMeasurement.tailPercentile) \(InlineNodeEdgeMeasurement.milliseconds(edgeSummary.tail)) ms; \(stock.count) insertions each")
            guard scenario == .engineWithoutNodes else { continue }
            XCTAssertLessThanOrEqual(
                edgeSummary.median,
                stockSummary.median * (1 + InlineNodeEdgeMeasurement.typingMedianTolerance),
                "\(scenario.rawValue) regressed: edge container median \(InlineNodeEdgeMeasurement.milliseconds(edgeSummary.median)) ms against stock \(InlineNodeEdgeMeasurement.milliseconds(stockSummary.median)) ms"
            )
        }
    }

    func testPerformance_inlineNodeEdgeLayoutWithoutNodesMatchesStockContainer() throws {
        try XCTSkipUnless(InlineNodeEdgeMeasurement.isEnabled, InlineNodeEdgeMeasurement.skipReason)
        let text = NSAttributedString(
            string: InlineNodeEdgeMeasurement.paragraphs.joined(separator: InlineNodeEdgeMeasurement.paragraphSeparator),
            attributes: [.font: InlineNodeEdgeMeasurement.font]
        )
        func layOutWholeDocument(in container: NSTextContainer) -> (seconds: Double, lineCount: Int) {
            let storage = NSTextStorage(attributedString: text)
            let manager = EditorLayoutManager()
            manager.addTextContainer(container)
            let started = CACurrentMediaTime()
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            let seconds = CACurrentMediaTime() - started
            var lineCount = 0
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, _, _ in
                lineCount += 1
            }
            return withExtendedLifetime(storage) { (seconds, lineCount) }
        }
        let size = CGSize(width: InlineNodeEdgeMeasurement.nodeTextWidth, height: InlineNodeEdgeMeasurement.layoutHeight)
        var stock: [Double] = []
        var edge: [Double] = []
        var lineCount = 0
        for sample in 0..<(InlineNodeEdgeMeasurement.layoutWarmUpCount + InlineNodeEdgeMeasurement.layoutSampleCount) {
            let stockLayout = layOutWholeDocument(in: NSTextContainer(size: size))
            let edgeLayout = layOutWholeDocument(in: EditorInlineNodeEdgeTextContainer(size: size))
            XCTAssertEqual(edgeLayout.lineCount, stockLayout.lineCount, "Text without nodes must break the same in both containers.")
            guard sample >= InlineNodeEdgeMeasurement.layoutWarmUpCount else { continue }
            stock.append(stockLayout.seconds)
            edge.append(edgeLayout.seconds)
            lineCount = edgeLayout.lineCount
        }
        let stockMedian = InlineNodeEdgeMeasurement.summary(of: stock).median
        let edgeMedian = InlineNodeEdgeMeasurement.summary(of: edge).median
        let nanosecondsPerLine = (edgeMedian - stockMedian) / Double(lineCount) * InlineNodeEdgeMeasurement.nanosecondsPerSecond
        print("\(InlineNodeEdgeMeasurement.logTag) inline node edge full layout without nodes, \(lineCount) lines: stock container median \(InlineNodeEdgeMeasurement.milliseconds(stockMedian)) ms; edge container median \(InlineNodeEdgeMeasurement.milliseconds(edgeMedian)) ms; difference \(String(format: "%.0f", nanosecondsPerLine)) ns per line")
        XCTAssertLessThanOrEqual(
            edgeMedian,
            stockMedian * (1 + InlineNodeEdgeMeasurement.layoutMedianTolerance),
            "Laying out text without nodes regressed: edge container median \(InlineNodeEdgeMeasurement.milliseconds(edgeMedian)) ms against stock \(InlineNodeEdgeMeasurement.milliseconds(stockMedian)) ms"
        )
    }

    private func inlineNodeEdgeTypingDurations(
        _ scenario: InlineNodeEdgeMeasurement.TypingScenario,
        container: NSTextContainer?
    ) throws -> [Double] {
        let font = InlineNodeEdgeMeasurement.font
        let textView = EditorTextView(frame: .zero, textContainer: container)
        InlineNodeEdgeWrapTests.setTextWidth(
            InlineNodeEdgeMeasurement.edgeWidth + InlineNodeEdgeMeasurement.nodeTextWidth + InlineNodeEdgeMeasurement.edgeWidth / 2,
            of: textView,
            height: InlineNodeEdgeMeasurement.viewportHeight
        )
        let window = makeTestWindow(frame: textView.frame)
        window.addSubview(textView)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let paragraphs = InlineNodeEdgeMeasurement.paragraphs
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
                let node = InlineNodeEdgeWrapTests.chip(
                    before: "",
                    text: InlineNodeEdgeMeasurement.nodeText,
                    after: InlineNodeEdgeMeasurement.nodeTrailingText,
                    edgeWidth: InlineNodeEdgeMeasurement.edgeWidth,
                    stack: .textKit,
                    font: font
                )
                text.setAttributedString(node.string)
                insertionOffset = text.length
            }
            for paragraph in paragraphs.dropFirst() {
                text.append(NSAttributedString(string: InlineNodeEdgeMeasurement.paragraphSeparator + paragraph, attributes: [.font: font]))
            }
            textView.attributedText = text
        }
        setSelection(in: textView, utf16Range: NSRange(location: insertionOffset, length: 0))
        textView.layoutIfNeeded()
        CATransaction.flush()

        let lengthBeforeTyping = textView.textStorage.length
        let typed = Array(InlineNodeEdgeMeasurement.typedText)
        var durations: [Double] = []
        for index in 0..<InlineNodeEdgeMeasurement.insertionCount {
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
            lengthBeforeTyping + InlineNodeEdgeMeasurement.insertionCount,
            "Every insertion must reach the text storage. \(scenario.rawValue)"
        )
        if scenario.hasNode, container == nil {
            XCTAssertFalse(
                InlineNodeEdgeWrapTests.narrowedLineStarts(in: textView.layoutManager).isEmpty,
                "The node must stay inside its separation window while typing."
            )
        }
        return durations
    }
}
