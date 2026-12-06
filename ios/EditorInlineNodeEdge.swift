import CoreText
import UIKit

let editorInlineNodeEdgeAttribute = NSAttributedString.Key("com.apollohg.editor.inlineNodeEdge")

final class EditorInlineNodeEdge: NSObject {
    enum Side {
        case start
        case end
    }

    let side: Side
    let width: CGFloat

    init(side: Side, width: CGFloat) {
        self.side = side
        self.width = width
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(side)
        hasher.combine(width)
        return hasher.finalize()
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? EditorInlineNodeEdge else { return false }
        return side == other.side && width == other.width
    }
}

private struct EditorInlineNodeEdgeSeparation {
    let edge: EditorInlineNodeEdge
    let edgeRange: NSRange
    let attachedLineEnd: Int
}

enum EditorInlineNodeEdgeTypesetting {
    static func applyCoreTextAttributes(for edge: EditorInlineNodeEdge, to text: NSMutableAttributedString, in range: NSRange) {
        text.addAttributes([
            editorInlineNodeEdgeAttribute: edge,
            kCTRunDelegateAttributeName as NSAttributedString.Key: zeroHeightRunDelegate(width: 0),
            .foregroundColor: UIColor.clear,
            kCTForegroundColorAttributeName as NSAttributedString.Key: UIColor.clear.cgColor
        ], range: range)
        text.addAttribute(
            kCTRunDelegateAttributeName as NSAttributedString.Key,
            value: zeroHeightRunDelegate(width: edge.width),
            range: firstGlyphRange(in: text, edgeRange: range)
        )
    }

    static func lineLength(_ suggested: Int, from location: Int, keepingEdgesAttachedIn text: NSAttributedString) -> Int {
        guard let separation = edgeSeparation(ofLineFrom: location, to: location + suggested, in: text) else { return suggested }
        return separation.attachedLineEnd - location
    }

    static func containsEdge(_ text: NSAttributedString, in range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        var edgeFreeRange = NSRange()
        let firstValue = text.attribute(editorInlineNodeEdgeAttribute, at: range.location, longestEffectiveRange: &edgeFreeRange, in: range)
        return firstValue != nil || NSMaxRange(edgeFreeRange) < NSMaxRange(range)
    }

    static func isRightToLeft(characterAt index: Int, in text: NSAttributedString) -> Bool {
        let paragraph = (text.string as NSString).paragraphRange(for: NSRange(location: index, length: 0))
        let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: paragraph))
        let offset = index - paragraph.location
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        return runs.contains { run in
            let range = CTRunGetStringRange(run)
            return offset >= range.location && offset < range.location + range.length
                && CTRunGetStatus(run).contains(.rightToLeft)
        }
    }

    fileprivate static func edgeSeparation(
        ofLineFrom lineStart: Int,
        to lineEnd: Int,
        in text: NSAttributedString
    ) -> EditorInlineNodeEdgeSeparation? {
        guard lineEnd > lineStart, lineEnd < text.length else { return nil }
        func lineEndingBefore(_ startEdge: (edge: EditorInlineNodeEdge, range: NSRange)) -> EditorInlineNodeEdgeSeparation? {
            guard startEdge.range.location > lineStart else { return nil }
            return EditorInlineNodeEdgeSeparation(edge: startEdge.edge, edgeRange: startEdge.range, attachedLineEnd: startEdge.range.location)
        }
        if let startEdge = edge(.start, at: lineEnd - 1, in: text) { return lineEndingBefore(startEdge) }
        guard let endEdge = edge(.end, at: lineEnd, in: text), endEdge.range.location > lineStart else { return nil }
        if let startEdge = edge(.start, at: endEdge.range.location - 1, in: text) { return lineEndingBefore(startEdge) }
        let source = text.string as NSString
        let lastCharacter = source.rangeOfComposedCharacterSequence(at: endEdge.range.location - 1)
        guard text.attribute(editorInlineNodeEdgeAttribute, at: lastCharacter.location, effectiveRange: nil) == nil,
              !(CharacterSet.newlines as NSCharacterSet).characterIsMember(source.character(at: lastCharacter.location))
        else { return nil }
        if lastCharacter.location > 0, let startEdge = edge(.start, at: lastCharacter.location - 1, in: text) {
            return lineEndingBefore(startEdge)
        }
        guard lastCharacter.location > lineStart else { return nil }
        return EditorInlineNodeEdgeSeparation(edge: endEdge.edge, edgeRange: endEdge.range, attachedLineEnd: lastCharacter.location)
    }

    private static func edge(
        _ side: EditorInlineNodeEdge.Side,
        at index: Int,
        in text: NSAttributedString
    ) -> (edge: EditorInlineNodeEdge, range: NSRange)? {
        guard let edge = text.attribute(editorInlineNodeEdgeAttribute, at: index, effectiveRange: nil) as? EditorInlineNodeEdge,
              edge.side == side
        else { return nil }
        var range = NSRange()
        text.attribute(editorInlineNodeEdgeAttribute, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: text.length))
        return (edge, range)
    }

    private static func zeroHeightRunDelegate(width: CGFloat) -> CTRunDelegate {
        preparedAtomDelegate(PreparedAtomMetrics(width: width, ascent: 0, descent: 0))
    }

    fileprivate static func firstGlyphRange(in text: NSAttributedString, edgeRange: NSRange) -> NSRange {
        var location = edgeRange.location
        for scalar in (text.string as NSString).substring(with: edgeRange).unicodeScalars {
            let length = scalar.utf16.count
            if !scalar.properties.isDefaultIgnorableCodePoint {
                return NSRange(location: location, length: length)
            }
            location += length
        }
        return NSRange(location: edgeRange.location, length: 0)
    }
}

final class EditorInlineNodeEdgeTextContainer: NSTextContainer {
    private(set) var lineWidthLimits: [Int: CGFloat] = [:]
    private(set) var separatedLineStarts: Set<Int> = []
    fileprivate var isReattachingEdges = false

    override var isSimpleRectangularTextContainer: Bool { lineWidthLimits.isEmpty }

    fileprivate func markLineSeparated(startingAt characterIndex: Int) {
        separatedLineStarts.insert(characterIndex)
    }

    fileprivate func limitLineWidth(_ width: CGFloat, forLineStartingAt characterIndex: Int) {
        lineWidthLimits[characterIndex] = width
    }

    fileprivate func takeSeparatedLineStarts(in characters: NSRange) -> [Int] {
        let lineStarts = separatedLineStarts.filter { NSLocationInRange($0, characters) }
        separatedLineStarts.subtract(lineStarts)
        return lineStarts.sorted()
    }

    fileprivate func removeLineWidthLimits(in characters: NSRange, where isDormant: (Int) -> Bool) {
        for lineStart in lineWidthLimits.keys where NSLocationInRange(lineStart, characters) && isDormant(lineStart) {
            lineWidthLimits[lineStart] = nil
        }
    }

    func removeLineWidthLimits() {
        lineWidthLimits.removeAll()
        separatedLineStarts.removeAll()
    }

    fileprivate func removeLineWidthLimits(inEditedParagraphs paragraphs: NSRange, changeInLength: Int) {
        let endBeforeEdit = NSMaxRange(paragraphs) - changeInLength
        func lineStartAfterEdit(_ lineStart: Int) -> Int? {
            if lineStart < paragraphs.location { return lineStart }
            return lineStart >= endBeforeEdit ? lineStart + changeInLength : nil
        }
        lineWidthLimits = Dictionary(uniqueKeysWithValues: lineWidthLimits.compactMap { lineStart, limit in
            lineStartAfterEdit(lineStart).map { ($0, limit) }
        })
        separatedLineStarts = Set(separatedLineStarts.compactMap(lineStartAfterEdit))
    }

    override func lineFragmentRect(
        forProposedRect proposedRect: CGRect,
        at characterIndex: Int,
        writingDirection baseWritingDirection: NSWritingDirection,
        remaining remainingRect: UnsafeMutablePointer<CGRect>?
    ) -> CGRect {
        var rect = super.lineFragmentRect(
            forProposedRect: proposedRect,
            at: characterIndex,
            writingDirection: baseWritingDirection,
            remaining: remainingRect
        )
        guard !lineWidthLimits.isEmpty, let limit = lineWidthLimits[characterIndex], limit < rect.width else { return rect }
        let style = layoutManager?.textStorage?.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle
        switch style?.alignment ?? .natural {
        case .left:
            break
        case .center:
            rect.origin.x += (rect.width - limit) / 2
        case .right:
            rect.origin.x += rect.width - limit
        default:
            if baseWritingDirection == .rightToLeft { rect.origin.x += rect.width - limit }
        }
        rect.size.width = limit
        return rect
    }
}

extension EditorLayoutManager {
    private static let inlineNodeEdgeReattachPassLimit = 8
    private static let inlineNodeEdgeLineWidthStep: CGFloat = 0.5

    private var inlineNodeEdgeTextContainer: EditorInlineNodeEdgeTextContainer? {
        textContainers.first as? EditorInlineNodeEdgeTextContainer
    }

    func inlineNodeEdgeWidth(_ edge: EditorInlineNodeEdge, at charIndex: Int, in storage: NSTextStorage) -> CGFloat {
        guard let node = storage.attribute(editorInlineNodeBoxAttribute, at: charIndex, effectiveRange: nil) as? EditorInlineNodeRenderedBox,
              node.hasUnevenEdges
        else { return edge.width }
        var edgeRange = NSRange()
        storage.attribute(editorInlineNodeEdgeAttribute, at: charIndex, longestEffectiveRange: &edgeRange, in: NSRange(location: 0, length: storage.length))
        let glyphCharacter = EditorInlineNodeEdgeTypesetting.firstGlyphRange(in: storage, edgeRange: edgeRange).location
        return node.edgeWidth(edge.side, isRightToLeft: EditorInlineNodeEdgeTypesetting.isRightToLeft(characterAt: glyphCharacter, in: storage))
    }

    func removeInlineNodeEdgeLineLimits(editedIn storage: NSTextStorage, range: NSRange, changeInLength: Int) {
        guard let container = inlineNodeEdgeTextContainer,
              !container.lineWidthLimits.isEmpty || !container.separatedLineStarts.isEmpty
        else { return }
        let endThroughNextCharacter = min(NSMaxRange(range), storage.length - 1) + 1
        let editedThroughNextCharacter = NSRange(location: range.location, length: endThroughNextCharacter - range.location)
        container.removeLineWidthLimits(
            inEditedParagraphs: (storage.string as NSString).paragraphRange(for: editedThroughNextCharacter),
            changeInLength: changeInLength
        )
    }

    func markLineSeparatedFromInlineNodeEdge(_ line: NSRange, in container: NSTextContainer) {
        guard let container = container as? EditorInlineNodeEdgeTextContainer,
              let storage = textStorage,
              EditorInlineNodeEdgeTypesetting.edgeSeparation(ofLineFrom: line.location, to: NSMaxRange(line), in: storage) != nil
        else { return }
        container.markLineSeparated(startingAt: line.location)
    }

    @discardableResult
    func reattachInlineNodeEdges(in characters: @autoclosure () -> NSRange) -> Bool {
        guard let container = inlineNodeEdgeTextContainer,
              !container.separatedLineStarts.isEmpty,
              !container.isReattachingEdges,
              let storage = textStorage
        else { return false }
        container.isReattachingEdges = true
        defer { container.isReattachingEdges = false }
        let requested = characters()
        let location = min(requested.location, storage.length)
        let paragraphs = (storage.string as NSString).paragraphRange(
            for: NSRange(location: location, length: min(requested.length, storage.length - location))
        )
        var reattached = false
        for _ in 0..<Self.inlineNodeEdgeReattachPassLimit {
            let lineStarts = container.takeSeparatedLineStarts(in: paragraphs)
            guard !lineStarts.isEmpty else { break }
            for lineStart in lineStarts {
                guard limitSeparatedLine(startingAt: lineStart, in: container, storage: storage) else { continue }
                var paragraph = NSRange()
                invalidateLayout(forCharacterRange: NSRange(location: lineStart, length: 1), actualCharacterRange: &paragraph)
                ensureLayout(forCharacterRange: paragraph)
                reattached = true
            }
        }
        if reattached {
            container.removeLineWidthLimits(in: paragraphs) { laidOutLine(startingAt: $0, in: storage) == nil }
        }
        return reattached
    }

    private func limitSeparatedLine(
        startingAt lineStart: Int,
        in container: EditorInlineNodeEdgeTextContainer,
        storage: NSTextStorage
    ) -> Bool {
        guard let line = laidOutLine(startingAt: lineStart, in: storage),
              let separation = EditorInlineNodeEdgeTypesetting.edgeSeparation(
                  ofLineFrom: lineStart,
                  to: NSMaxRange(line.characters),
                  in: storage
              )
        else { return false }
        let edgeWidth = inlineNodeEdgeWidth(separation.edge, at: separation.edgeRange.location, in: storage)
        let limit: CGFloat
        switch separation.edge.side {
        case .end:
            limit = line.fragmentWidth - edgeWidth - Self.inlineNodeEdgeLineWidthStep
        case .start:
            let textBeforeEdge = NSRange(location: lineStart, length: separation.attachedLineEnd - lineStart)
            let widthHoldingTextBeforeEdge = naturalWidth(of: textBeforeEdge, in: storage)
                + edgeWidth / 2
                + lineFragmentInset(forLineStartingAt: lineStart, in: container, storage: storage)
            let widestStepKeepingTextBeforeEdge = max(
                edgeWidth - Self.inlineNodeEdgeLineWidthStep,
                edgeWidth / 2
            )
            limit = min(widthHoldingTextBeforeEdge, line.fragmentWidth - widestStepKeepingTextBeforeEdge)
        }
        guard limit > 0, limit < line.fragmentWidth else { return false }
        container.limitLineWidth(limit, forLineStartingAt: lineStart)
        return true
    }

    private func laidOutLine(startingAt lineStart: Int, in storage: NSTextStorage) -> (characters: NSRange, fragmentWidth: CGFloat)? {
        guard lineStart < storage.length else { return nil }
        var glyphs = NSRange()
        let fragment = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: lineStart), effectiveRange: &glyphs)
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return characters.location == lineStart ? (characters, fragment.width) : nil
    }

    private func naturalWidth(of characters: NSRange, in storage: NSTextStorage) -> CGFloat {
        let text = NSTextStorage(attributedString: storage.attributedSubstring(from: characters))
        let leftAligned = NSMutableParagraphStyle()
        leftAligned.alignment = .left
        text.addAttribute(.paragraphStyle, value: leftAligned, range: NSRange(location: 0, length: text.length))
        let manager = EditorLayoutManager()
        let container = NSTextContainer(size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        text.addLayoutManager(manager)
        return manager.usedRect(for: container).width
    }

    private func lineFragmentInset(
        forLineStartingAt lineStart: Int,
        in container: NSTextContainer,
        storage: NSTextStorage
    ) -> CGFloat {
        let padding = 2 * container.lineFragmentPadding
        guard let style = storage.attribute(.paragraphStyle, at: lineStart, effectiveRange: nil) as? NSParagraphStyle else { return padding }
        let paragraphStart = (storage.string as NSString).paragraphRange(for: NSRange(location: lineStart, length: 0)).location
        let headIndent = lineStart == paragraphStart ? style.firstLineHeadIndent : style.headIndent
        return padding + headIndent + max(0, -style.tailIndent)
    }
}
