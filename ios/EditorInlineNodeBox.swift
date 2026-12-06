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

    var verticalInset: CGFloat {
        let inset = box.inset
        return inset.top + inset.bottom
    }

    func edgeWidth(_ side: EditorInlineNodeEdge.Side) -> CGFloat {
        switch side {
        case .start: return box.inset.left
        case .end: return box.inset.right
        }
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
        guard let themed = inlineNodes[nodeType] else { return Self.defaultInlineNodeStyle }
        return Self.defaultInlineNodeStyle.merging(themed) { _, themedValue in themedValue }
    }
}
