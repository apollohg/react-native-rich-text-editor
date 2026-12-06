import ExpoModulesCore
import UIKit

private enum InlineNodePressEventField {
    static let nodeType = "nodeType"
    static let docPos = "docPos"
    static let attrsJson = "attrsJson"
    static let text = "text"
    static let documentRevision = "documentRevision"
}

extension NativeEditorExpoView {
    func configureInlineNodePress() {
        for input in richTextView.textInputs {
            input.onInlineNodePress = { [weak self, weak input] hit in
                guard let self, let input else { return }
                self.dispatchInlineNodePress(hit, originatingEditorId: input.editorId)
            }
        }
    }

    func setInlineNodePressEnabled(_ enabled: Bool) {
        richTextView.textInputs.forEach { $0.inlineNodePressEnabled = enabled }
    }

    private func dispatchInlineNodePress(_ hit: EditorInlineNodeHit, originatingEditorId: UInt64) {
        guard let adapter = EditorV2Registry.adapter(forLegacyId: originatingEditorId),
              let event = Self.editorScopedEventPayload(
                  [
                      InlineNodePressEventField.nodeType: hit.nodeType,
                      InlineNodePressEventField.docPos: Int(hit.docPos),
                      InlineNodePressEventField.attrsJson: hit.attrsJSON,
                      InlineNodePressEventField.text: hit.text,
                      InlineNodePressEventField.documentRevision: String(adapter.baseDocumentRevision)
                  ],
                  originatingEditorId: originatingEditorId
              )
        else { return }
        if let onInlineNodePressForTesting {
            onInlineNodePressForTesting(event)
        } else {
            onInlineNodePress(event)
        }
    }
}
