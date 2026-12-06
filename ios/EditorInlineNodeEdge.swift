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

    static func lineLength(_ suggested: Int, from location: Int, keepingEndEdgesAttachedIn text: NSAttributedString) -> Int {
        guard let separation = endEdgeSeparation(at: location + suggested, in: text),
              separation.lastNodeCharacter.location > location
        else { return suggested }
        return separation.lastNodeCharacter.location - location
    }

    fileprivate static func endEdgeSeparation(
        at index: Int,
        in text: NSAttributedString
    ) -> (edge: EditorInlineNodeEdge, lastNodeCharacter: NSRange)? {
        guard index < text.length,
              let edge = text.attribute(editorInlineNodeEdgeAttribute, at: index, effectiveRange: nil) as? EditorInlineNodeEdge,
              edge.side == .end
        else { return nil }
        var edgeRange = NSRange()
        text.attribute(
            editorInlineNodeEdgeAttribute,
            at: index,
            longestEffectiveRange: &edgeRange,
            in: NSRange(location: 0, length: text.length)
        )
        guard edgeRange.location > 0 else { return nil }
        let source = text.string as NSString
        let lastCharacter = source.rangeOfComposedCharacterSequence(at: edgeRange.location - 1)
        guard text.attribute(editorInlineNodeEdgeAttribute, at: lastCharacter.location, effectiveRange: nil) == nil,
              !(CharacterSet.newlines as NSCharacterSet).characterIsMember(source.character(at: lastCharacter.location))
        else { return nil }
        return (edge, lastCharacter)
    }

    private static func zeroHeightRunDelegate(width: CGFloat) -> CTRunDelegate {
        preparedAtomDelegate(PreparedAtomMetrics(width: width, ascent: 0, descent: 0))
    }

    private static func firstGlyphRange(in text: NSAttributedString, edgeRange: NSRange) -> NSRange {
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
    fileprivate var isReattachingEndEdges = false

    override var isSimpleRectangularTextContainer: Bool { lineWidthLimits.isEmpty }

    fileprivate func limitLineWidth(_ width: CGFloat, forLineStartingAt characterIndex: Int) {
        lineWidthLimits[characterIndex] = width
        separatedLineStarts.insert(characterIndex)
    }

    fileprivate func takeSeparatedLineStarts(in characters: NSRange) -> [Int] {
        let lineStarts = separatedLineStarts.filter { NSLocationInRange($0, characters) }
        separatedLineStarts.subtract(lineStarts)
        return lineStarts.sorted()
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

    func limitLineSeparatedFromEndEdge(_ line: NSRange, fragmentWidth: CGFloat, in container: NSTextContainer) {
        guard let container = container as? EditorInlineNodeEdgeTextContainer,
              let storage = textStorage,
              let separation = EditorInlineNodeEdgeTypesetting.endEdgeSeparation(at: NSMaxRange(line), in: storage),
              separation.lastNodeCharacter.location > line.location
        else { return }
        let limit = fragmentWidth - separation.edge.width - Self.inlineNodeEdgeLineWidthStep
        guard limit > 0 else { return }
        container.limitLineWidth(limit, forLineStartingAt: line.location)
    }

    @discardableResult
    func reattachInlineNodeEndEdges(in characters: @autoclosure () -> NSRange) -> Bool {
        guard let container = inlineNodeEdgeTextContainer,
              !container.separatedLineStarts.isEmpty,
              !container.isReattachingEndEdges,
              let storage = textStorage
        else { return false }
        container.isReattachingEndEdges = true
        defer { container.isReattachingEndEdges = false }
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
                var paragraph = NSRange()
                invalidateLayout(forCharacterRange: NSRange(location: lineStart, length: 1), actualCharacterRange: &paragraph)
                ensureLayout(forCharacterRange: paragraph)
            }
            reattached = true
        }
        return reattached
    }
}
