import UIKit

let editorInlineNodeBoxAttribute = NSAttributedString.Key("com.apollohg.editor.inlineNodeBox")

final class EditorInlineNodeRenderedBox: NSObject {
    static let backgroundColorKey = "backgroundColor"

    let box: EditorStyleBox
    let nodeType: String
    let attrsJSON: String
    let ordinal: Int

    init(box: EditorStyleBox, nodeType: String, attrsJSON: String, ordinal: Int) {
        self.box = box
        self.nodeType = nodeType
        self.attrsJSON = attrsJSON
        self.ordinal = ordinal
    }

    var typography: [String: Any] {
        box.values.filter { $0.key != Self.backgroundColorKey }
    }

    var hasUnevenEdges: Bool {
        let inset = box.inset
        return inset.left != inset.right
    }

    func edgeWidth(_ side: EditorInlineNodeEdge.Side, isRightToLeft: Bool) -> CGFloat {
        let inset = box.inset
        return (side == .start) != isRightToLeft ? inset.left : inset.right
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(nodeType)
        hasher.combine(attrsJSON)
        hasher.combine(ordinal)
        return hasher.finalize()
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? EditorInlineNodeRenderedBox else { return false }
        return ordinal == other.ordinal
            && nodeType == other.nodeType
            && attrsJSON == other.attrsJSON
            && NSDictionary(dictionary: box.values).isEqual(to: other.box.values)
    }
}

struct EditorInlineNodeBoxPiece: Equatable {
    let rect: CGRect
    let hasStartCap: Bool
    let hasEndCap: Bool
    let isRightToLeft: Bool

    var hasLeftCap: Bool { isRightToLeft ? hasEndCap : hasStartCap }
    var hasRightCap: Bool { isRightToLeft ? hasStartCap : hasEndCap }
}

enum EditorInlineNodeBoxSlicing {
    static func pieces(lineRects: [(rect: CGRect, isRightToLeft: Bool)], box: EditorStyleBox) -> [EditorInlineNodeBoxPiece] {
        let growth = box.inlineNodeLineGrowth
        let verticalGrowth = UIEdgeInsets(top: -growth.above, left: 0, bottom: -growth.below, right: 0)
        return lineRects.enumerated().map { index, line in
            EditorInlineNodeBoxPiece(
                rect: line.rect.inset(by: verticalGrowth),
                hasStartCap: index == 0,
                hasEndCap: index == lineRects.count - 1,
                isRightToLeft: line.isRightToLeft
            )
        }
    }

    static func lineGrowth(in characters: NSRange, of text: NSAttributedString) -> (above: CGFloat, below: CGFloat) {
        var growth: (above: CGFloat, below: CGFloat) = (0, 0)
        text.enumerateAttribute(editorInlineNodeBoxAttribute, in: characters, options: [.longestEffectiveRangeNotRequired]) { value, _, _ in
            guard let node = value as? EditorInlineNodeRenderedBox else { return }
            let nodeGrowth = node.box.inlineNodeLineGrowth
            growth = (max(growth.above, nodeGrowth.above), max(growth.below, nodeGrowth.below))
        }
        return growth
    }

    static func trimmingTrailingWhitespace(of characters: NSRange, in text: NSAttributedString) -> NSRange {
        let string = text.string as NSString
        let whitespace = CharacterSet.whitespacesAndNewlines as NSCharacterSet
        var end = NSMaxRange(characters)
        while end > characters.location + 1, whitespace.characterIsMember(string.character(at: end - 1)) { end -= 1 }
        return NSRange(location: characters.location, length: end - characters.location)
    }

    static func fontExtent(of characters: NSRange, in text: NSAttributedString) -> (ascender: CGFloat, descender: CGFloat) {
        var ascender: CGFloat = 0
        var descender: CGFloat = 0
        text.enumerateAttribute(.font, in: characters, options: [.longestEffectiveRangeNotRequired]) { value, _, _ in
            guard let font = value as? UIFont else { return }
            ascender = max(ascender, font.ascender)
            descender = min(descender, font.descender)
        }
        return (ascender, descender)
    }
}

extension EditorStyleBox {
    private static let leftSideKeys = ["borderTopLeftRadius", "borderBottomLeftRadius", "borderLeftWidth"]
    private static let rightSideKeys = ["borderTopRightRadius", "borderBottomRightRadius", "borderRightWidth"]
    private static let flushSideValue: CGFloat = 0

    var inlineNodeLineGrowth: (above: CGFloat, below: CGFloat) {
        let inset = inset
        return (inset.top, inset.bottom)
    }

    func sliced(for piece: EditorInlineNodeBoxPiece) -> EditorStyleBox {
        var sliced = values
        let flushKeys = (piece.hasLeftCap ? [] : Self.leftSideKeys) + (piece.hasRightCap ? [] : Self.rightSideKeys)
        for key in flushKeys { sliced[key] = Self.flushSideValue }
        return EditorStyleBox(sliced)
    }

    func drawSliced(_ piece: EditorInlineNodeBoxPiece, in context: CGContext) {
        sliced(for: piece).draw(in: piece.rect, context: context)
    }
}

extension EditorTheme {
    private static let defaultInlineNodeBackgroundColor = "#7878801f"
    private static let defaultInlineNodeBorderRadius: CGFloat = 6
    private static let defaultInlineNodePaddingHorizontal: CGFloat = 4
    private static let inlineNodeCornerRadiusKeys = [
        "borderTopLeftRadius", "borderTopRightRadius", "borderBottomRightRadius", "borderBottomLeftRadius"
    ]
    private static let inlineNodeHorizontalPaddingKeys = ["paddingLeft", "paddingRight"]

    static let defaultInlineNodeStyle: [String: Any] = {
        var style: [String: Any] = [EditorInlineNodeRenderedBox.backgroundColorKey: defaultInlineNodeBackgroundColor]
        for key in inlineNodeCornerRadiusKeys { style[key] = defaultInlineNodeBorderRadius }
        for key in inlineNodeHorizontalPaddingKeys { style[key] = defaultInlineNodePaddingHorizontal }
        return style
    }()

    func inlineNodeStyle(for nodeType: String) -> [String: Any] {
        Self.inlineNodeStyle(for: nodeType, in: inlineNodes)
    }

    static func inlineNodeStyle(for nodeType: String, in inlineNodes: [String: [String: Any]]) -> [String: Any] {
        guard let themed = inlineNodes[nodeType] else { return defaultInlineNodeStyle }
        return defaultInlineNodeStyle.merging(themed) { _, themedValue in themedValue }
    }
}
