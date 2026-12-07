import UIKit

extension RenderBridge {
    static let inlineNodeStartElementType = "inlineNodeStart"
    static let inlineNodeEndElementType = "inlineNodeEnd"
    static let textRunElementType = "textRun"
    static let voidInlineElementType = "voidInline"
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

    static func removeInlineNode(from attributes: inout [NSAttributedString.Key: Any]) {
        guard attributes.removeValue(forKey: editorInlineNodeBoxAttribute) != nil else { return }
        attributes[editorInlineNodeEdgeAttribute] = nil
        attributes[RenderBridgeAttributes.docPos] = nil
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
            edgeAttributes[editorInlineNodeBoxAttribute] = node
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
    enum Element {
        case nodeStart
        case nodeEnd
        case text
        case hardBreak
        case other

        init(renderElement: [String: Any]) {
            switch renderElement["type"] as? String {
            case RenderBridge.inlineNodeStartElementType?: self = .nodeStart
            case RenderBridge.inlineNodeEndElementType?: self = .nodeEnd
            case RenderBridge.textRunElementType?: self = .text
            case RenderBridge.voidInlineElementType? where EditorNodeTypes.isHardBreak(renderElement["nodeType"] as? String): self = .hardBreak
            default: self = .other
            }
        }

        init(viewerElement: FfiViewerElement) {
            switch viewerElement {
            case .inlineNodeStart: self = .nodeStart
            case .inlineNodeEnd: self = .nodeEnd
            case .textRun: self = .text
            case let .inlineAtom(nodeType, _, _, _) where EditorNodeTypes.isHardBreak(nodeType): self = .hardBreak
            case .inlineAtom, .table, .blockStart, .blockAtom, .blockEnd: self = .other
            }
        }
    }

    private(set) var isOpen = false

    mutating func accepts(_ element: Element) -> Bool {
        switch element {
        case .nodeStart:
            guard !isOpen else { return false }
            isOpen = true
        case .nodeEnd:
            guard isOpen else { return false }
            isOpen = false
        case .text, .hardBreak:
            break
        case .other:
            return !isOpen
        }
        return true
    }
}
