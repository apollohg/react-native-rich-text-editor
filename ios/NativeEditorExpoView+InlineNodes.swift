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
                guard let self, let input,
                      let adapter = EditorV2Registry.adapter(forLegacyId: input.editorId),
                      let documentRevision = Self.inlineNodePressRevision(of: input, adapter: adapter)
                else { return }
                self.dispatchInlineNodePress(
                    nodeType: hit.nodeType,
                    docPos: hit.docPos,
                    attrsJSON: hit.attrsJSON,
                    text: hit.text,
                    documentRevision: documentRevision,
                    originatingEditorId: input.editorId
                )
            }
        }
        richTextView.onTableCellInlineNodePress = { [weak self] interaction in
            guard let self,
                  let nodeType = interaction.nodeType,
                  let docPos = interaction.docPos,
                  let attrsJSON = interaction.attrsJSON,
                  let adapter = EditorV2Registry.adapter(forLegacyId: self.richTextView.textView.editorId)
            else { return }
            self.dispatchInlineNodePress(
                nodeType: nodeType,
                docPos: docPos,
                attrsJSON: attrsJSON,
                text: interaction.label,
                documentRevision: adapter.baseDocumentRevision,
                originatingEditorId: self.richTextView.textView.editorId
            )
        }
    }

    func setInlineNodePressEnabled(_ enabled: Bool) {
        richTextView.inlineNodePressEnabled = enabled
    }

    private func dispatchInlineNodePress(
        nodeType: String,
        docPos: UInt32,
        attrsJSON: String,
        text: String,
        documentRevision: UInt64,
        originatingEditorId: UInt64
    ) {
        guard let event = Self.editorScopedEventPayload(
            [
                InlineNodePressEventField.nodeType: nodeType,
                InlineNodePressEventField.docPos: Int(docPos),
                InlineNodePressEventField.attrsJson: attrsJSON,
                InlineNodePressEventField.text: text,
                InlineNodePressEventField.documentRevision: String(documentRevision)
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

    private static func inlineNodePressRevision(of input: EditorTextView, adapter: EditorV2Adapter) -> UInt64? {
        guard let binding = input.tableCellPositionMap?.binding else { return adapter.baseDocumentRevision }
        guard adapter.baseDocumentRevision == binding.documentRevision,
              adapter.positionEpoch == binding.positionEpoch
        else { return nil }
        return binding.documentRevision
    }
}
