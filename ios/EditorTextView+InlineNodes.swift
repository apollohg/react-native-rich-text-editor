import UIKit

struct EditorInlineNodeHit: Equatable {
    let nodeType: String
    let docPos: UInt32
    let attrsJSON: String
    let text: String
    let characterRange: NSRange
}

extension EditorTextView {
    func inlineNode(at point: CGPoint) -> EditorInlineNodeHit? {
        guard editorLayoutManager.holdsInlineNodeEdges, textStorage.length > 0 else { return nil }
        let containerPoint = textContainerPoint(point)
        let character = layoutManager.characterIndex(for: containerPoint, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        guard let node = PositionBridge.inlineNodeRange(containing: character, in: textStorage),
              editorLayoutManager.inlineNodeBoxPieces(forCharacterRange: node).contains(where: { $0.rect.contains(containerPoint) })
        else { return nil }
        return inlineNodeHit(forCharacterRange: node)
    }

    func inlineNodeHit(forCharacterRange range: NSRange) -> EditorInlineNodeHit? {
        guard range.length > 0, NSMaxRange(range) <= textStorage.length,
              let node = textStorage.attribute(editorInlineNodeBoxAttribute, at: range.location, effectiveRange: nil) as? EditorInlineNodeRenderedBox
        else { return nil }
        let docPosValue = textStorage.attribute(RenderBridgeAttributes.docPos, at: range.location, effectiveRange: nil)
        guard let docPos = v2ExactUInt32(docPosValue as? NSNumber) ?? (docPosValue as? UInt32) else { return nil }
        let string = textStorage.string as NSString
        var text = ""
        textStorage.enumerateAttribute(editorInlineNodeEdgeAttribute, in: range) { edge, run, _ in
            if edge == nil { text += string.substring(with: run) }
        }
        return EditorInlineNodeHit(nodeType: node.nodeType, docPos: docPos, attrsJSON: node.attrsJSON, text: text, characterRange: range)
    }

    func inlineNodeRanges(touching range: NSRange) -> [NSRange] {
        let lower = max(0, range.location - 1)
        let upper = min(textStorage.length, NSMaxRange(range) + 1)
        guard upper > lower else { return [] }
        var nodes: [NSRange] = []
        textStorage.enumerateAttribute(
            editorInlineNodeBoxAttribute,
            in: NSRange(location: lower, length: upper - lower),
            options: [.longestEffectiveRangeNotRequired]
        ) { value, run, _ in
            guard value != nil,
                  let node = PositionBridge.inlineNodeRange(containing: run.location, in: textStorage),
                  node.location <= NSMaxRange(range), NSMaxRange(node) >= range.location,
                  nodes.last != node
            else { return }
            nodes.append(node)
        }
        return nodes
    }

    func hasPressableInlineNode(at point: CGPoint) -> Bool {
        inlineNodePressEnabled && inlineNode(at: point) != nil
    }

    func hasPressableTableCellInlineNode(at point: CGPoint) -> Bool {
        inlineNodePressEnabled && tableCellInlineNodeContains?(point) == true
    }

    @objc
    func handleInlineNodePressTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, inlineNodePressEnabled else { return }
        let point = recognizer.location(in: self)
        if let hit = inlineNode(at: point) {
            onInlineNodePress?(hit)
        } else {
            pressTableCellInlineNode?(point)
        }
    }

    @objc
    func handleInlineNodeSelectionGesture(_ recognizer: UIGestureRecognizer) {
        let recognizedState: UIGestureRecognizer.State = recognizer is UITapGestureRecognizer ? .ended : .began
        guard recognizer.state == recognizedState, let hit = inlineNode(at: recognizer.location(in: self)) else { return }
        selectCharacterRange(hit.characterRange)
    }

    func caretOffsetOutsideInlineNode(_ offset: Int, at point: CGPoint) -> Int {
        guard editorLayoutManager.holdsInlineNodeEdges,
              let node = PositionBridge.inlineNodeRange(strictlyContaining: offset, in: textStorage)
        else { return offset }
        let character = layoutManager.characterIndex(for: textContainerPoint(point), in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        guard NSLocationInRange(character, node) else { return PositionBridge.nearerInlineNodeSide(of: node, to: offset) }
        return character - node.location < NSMaxRange(node) - 1 - character ? node.location : NSMaxRange(node)
    }

    func moveSelectionOutOfInlineNodes() {
        guard editorLayoutManager.holdsInlineNodeEdges, let selection = selectedUtf16Range() else { return }
        let previous = lastAuthorizedSelectedUtf16Range
        let moved = PositionBridge.selectionOutsideInlineNodes(selection, previous: previous, in: textStorage)
        if moved != selection {
            let keepsBackwardAnchor = lastAuthorizedSelectionIsBackward && moved.length > 0
                && NSMaxRange(selection) == previous.map(NSMaxRange)
            selectedRange = moved
            if keepsBackwardAnchor, let scalars = scalarRange(forUtf16Range: moved) {
                logicalSelectionScalarRange = (anchor: scalars.to, head: scalars.from)
                logicalSelectionUtf16Range = moved
            }
        }
        refreshTypingAttributesForSelection()
    }

    private func textContainerPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
    }
}
