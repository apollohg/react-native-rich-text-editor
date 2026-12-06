import UIKit

extension RenderBridge {
    static let inlineNodeStartElementType = "inlineNodeStart"
    static let inlineNodeEndElementType = "inlineNodeEnd"
    private static let emptyInlineNodeAttrsJSON = "{}"

    static func inlineNodeRenderedBox(for element: [String: Any], ordinal: Int, theme: EditorTheme?) -> EditorInlineNodeRenderedBox {
        let nodeType = element["nodeType"] as? String ?? ""
        return EditorInlineNodeRenderedBox(
            box: EditorStyleBox(theme?.inlineNodeStyle(for: nodeType) ?? EditorTheme.defaultInlineNodeStyle),
            nodeType: nodeType,
            attrsJSON: inlineNodeAttrsJSON(element["attrs"] as? [String: Any] ?? [:]),
            ordinal: ordinal
        )
    }

    static func applyInlineNode(_ node: EditorInlineNodeRenderedBox, to attributes: inout [NSAttributedString.Key: Any]) {
        attributes[editorInlineNodeBoxAttribute] = node
        let verticalInset = node.verticalInset
        guard verticalInset != 0 else { return }
        let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle
        let runLineHeight = max(
            (attributes[.font] as? UIFont)?.lineHeight ?? 0,
            paragraph?.minimumLineHeight ?? 0,
            EditorTheme.cgFloat(attributes[editorInlineLineHeightAttribute]) ?? 0
        )
        attributes[editorInlineLineHeightAttribute] = runLineHeight + verticalInset
    }

    static func removeInlineNode(from attributes: inout [NSAttributedString.Key: Any]) {
        guard let node = attributes.removeValue(forKey: editorInlineNodeBoxAttribute) as? EditorInlineNodeRenderedBox else { return }
        attributes[editorInlineNodeEdgeAttribute] = nil
        attributes[RenderBridgeAttributes.docPos] = nil
        let verticalInset = node.verticalInset
        guard verticalInset != 0, let lineHeight = EditorTheme.cgFloat(attributes[editorInlineLineHeightAttribute]) else { return }
        attributes[editorInlineLineHeightAttribute] = lineHeight - verticalInset
    }

    static func inlineNodeEdge(
        _ side: EditorInlineNodeEdge.Side,
        text: String,
        docPos: UInt32?,
        node: EditorInlineNodeRenderedBox?,
        surroundingAttributes: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        var edgeAttributes = surroundingAttributes
        if let node {
            applyInlineNode(node, to: &edgeAttributes)
            edgeAttributes[editorInlineNodeEdgeAttribute] = EditorInlineNodeEdge(side: side, width: node.edgeWidth(side, isRightToLeft: false))
        }
        if let docPos { edgeAttributes[RenderBridgeAttributes.docPos] = docPos }
        return NSAttributedString(string: text, attributes: edgeAttributes)
    }

    private static func inlineNodeAttrsJSON(_ attrs: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: attrs, options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8)
        else { return emptyInlineNodeAttrsJSON }
        return json
    }
}

struct InlineNodeElementPairing {
    private static let contentElementTypes: Set<String> = ["textRun", "voidInline"]

    private(set) var isOpen = false

    mutating func accepts(_ type: String?) -> Bool {
        switch type {
        case RenderBridge.inlineNodeStartElementType?:
            guard !isOpen else { return false }
            isOpen = true
        case RenderBridge.inlineNodeEndElementType?:
            guard isOpen else { return false }
            isOpen = false
        default:
            return !isOpen || (type.map(Self.contentElementTypes.contains) ?? false)
        }
        return true
    }
}
