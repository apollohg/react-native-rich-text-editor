import os
import UIKit

extension EditorTextView {
    func performToolbarTextAlign(_ alignment: String?) {
        guard prepareForToolbarCommand() else { return }
        if authoritativeCellSelectionActive {
            guard canMutateSelectedTableCells() else { return }
            applyUpdateJSON(EditorV2Shadow.setTextAlign(id: editorId, alignment: alignment))
            return
        }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            applyUpdateJSON(EditorV2Shadow.setTextAlignAtSelectionScalar(id: editorId, scalarAnchor: selection.anchor, scalarHead: selection.head, alignment: alignment))
        }
    }

    func performToolbarToggleMark(_ markName: String) {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            let updateJSON = EditorV2Shadow.toggleMarkAtSelectionScalar(
                id: editorId,
                scalarAnchor: selection.anchor,
                scalarHead: selection.head,
                markName: markName
            )
            applyUpdateJSON(updateJSON)
        }
    }

    func performToolbarSetTextColor(_ color: String?) {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            guard let color else {
                applyUpdateJSON(EditorV2Shadow.unsetMarkAtSelectionScalar(
                    id: editorId,
                    scalarAnchor: selection.anchor,
                    scalarHead: selection.head,
                    markName: EditorStyleSheet.textStyleMark
                ))
                return
            }
            guard let attrsData = try? JSONSerialization.data(withJSONObject: [EditorStyleSheet.textColorAttribute: color]),
                  let attrsJSON = String(data: attrsData, encoding: .utf8)
            else { return }
            applyUpdateJSON(EditorV2Shadow.setMarkAtSelectionScalar(
                id: editorId,
                scalarAnchor: selection.anchor,
                scalarHead: selection.head,
                markName: EditorStyleSheet.textStyleMark,
                attrsJson: attrsJSON
            ))
        }
    }

    func performToolbarToggleList(_ listType: String, isActive: Bool) {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            let updateJSON = isActive
                ? EditorV2Shadow.unwrapFromListAtSelectionScalar(
                    id: editorId,
                    scalarAnchor: selection.anchor,
                    scalarHead: selection.head
                )
                : EditorV2Shadow.applyListTypeAtSelectionScalar(
                    id: editorId,
                    scalarAnchor: selection.anchor,
                    scalarHead: selection.head,
                    listType: listType
                )
            applyUpdateJSON(updateJSON)
        }
    }

    func performToolbarToggleBlockquote() {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            let updateJSON = EditorV2Shadow.toggleBlockquoteAtSelectionScalar(
                id: editorId,
                scalarAnchor: selection.anchor,
                scalarHead: selection.head
            )
            applyUpdateJSON(updateJSON)
        }
    }

    func performToolbarToggleHeading(_ level: Int) {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        guard let level = UInt8(exactly: level), (1...6).contains(level) else { return }
        performInterceptedInput {
            let updateJSON = EditorV2Shadow.toggleHeadingAtSelectionScalar(
                id: editorId,
                scalarAnchor: selection.anchor,
                scalarHead: selection.head,
                level: level
            )
            applyUpdateJSON(updateJSON)
        }
    }

    func performToolbarSetParagraph() {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            let updateJSON = EditorV2Shadow.setParagraphAtSelectionScalar(
                id: editorId,
                scalarAnchor: selection.anchor,
                scalarHead: selection.head
            )
            applyUpdateJSON(updateJSON)
        }
    }

    func performToolbarIndentListItem() {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            let updateJSON = EditorV2Shadow.indentListItemAtSelectionScalar(
                id: editorId,
                scalarAnchor: selection.anchor,
                scalarHead: selection.head
            )
            applyUpdateJSON(updateJSON)
        }
    }

    func performToolbarOutdentListItem() {
        guard prepareForToolbarCommand() else { return }
        guard let selection = currentScalarSelection() else { return }
        performInterceptedInput {
            let updateJSON = EditorV2Shadow.outdentListItemAtSelectionScalar(
                id: editorId,
                scalarAnchor: selection.anchor,
                scalarHead: selection.head
            )
            applyUpdateJSON(updateJSON)
        }
    }

    func performToolbarInsertNode(_ nodeType: String) {
        guard prepareForToolbarCommand() else { return }
        performInterceptedInput {
            insertNodeInRust(nodeType)
        }
    }

    func performToolbarUndo() {
        performToolbarHistoryCommand(EditorV2Shadow.undo)
    }

    func performToolbarRedo() {
        performToolbarHistoryCommand(EditorV2Shadow.redo)
    }

    private func performToolbarHistoryCommand(_ command: (UInt64) -> String) {
        guard isAuthorizedForHistoryCommand(), prepareForToolbarCommand() else { return }
        performAuthorizedInterceptedInput {
            applyUpdateJSON(command(editorId))
        }
    }

    private func prepareForToolbarCommand() -> Bool {
        guard editorId != 0 else { return false }
        guard isEditable else { return false }
        guard finishExternalTextCompositionBeforeInteractionIfNeeded() else { return false }
        return prepareForExternalEditorUpdate()
    }

    /// Insert text at a scalar position via the Rust editor.
    func insertTextInRust(_ text: String, at scalarPos: UInt32) {
        Self.inputLog.debug(
            "[rust.insertTextScalar] text=\(self.preview(text), privacy: .public) scalarPos=\(scalarPos) selection=\(self.selectionSummary(), privacy: .public)"
        )
        let updateJSON = EditorV2Shadow.insertTextScalar(id: editorId, scalarPos: scalarPos, text: text)
        applyUpdateJSON(updateJSON)
    }

    private func replaceTextRangeInRust(from: UInt32, to: UInt32, with text: String) {
        Self.inputLog.debug(
            "[rust.replaceTextScalar] text=\(self.preview(text), privacy: .public) scalar=\(from)-\(to) selection=\(self.selectionSummary(), privacy: .public)"
        )
        let updateJSON = EditorV2Shadow.replaceTextScalar(
            id: editorId,
            scalarFrom: from,
            scalarTo: to,
            text: text
        )
        applyUpdateJSON(updateJSON)
    }

    func insertNodeInRust(_ nodeType: String) {
        guard let selection = currentScalarSelection() else { return }
        Self.inputLog.debug(
            "[rust.insertNode] nodeType=\(nodeType, privacy: .public) selection=\(self.selectionSummary(), privacy: .public)"
        )
        let updateJSON = EditorV2Shadow.insertNodeAtSelectionScalar(
            id: editorId,
            scalarAnchor: selection.anchor,
            scalarHead: selection.head,
            nodeType: nodeType
        )
        applyUpdateJSON(updateJSON)
    }

    /// Delete a scalar range via the Rust editor.
    func deleteScalarRangeInRust(
        from: UInt32,
        to: UInt32,
        originalSelection: (anchor: UInt32, head: UInt32)? = nil
    ) {
        guard from < to else { return }
        Self.inputLog.debug(
            "[rust.deleteScalarRange] scalar=\(from)-\(to) selection=\(self.selectionSummary(), privacy: .public)"
        )
        let updateJSON = EditorV2Shadow.deleteScalarRange(
            id: editorId, scalarFrom: from, scalarTo: to, originalSelection: originalSelection
        )
        applyUpdateJSON(updateJSON)
    }

    func deleteBackwardAtSelectionScalarInRust(anchor: UInt32, head: UInt32) {
        Self.inputLog.debug(
            "[rust.deleteBackwardAtSelectionScalar] scalar=\(anchor)-\(head) selection=\(self.selectionSummary(), privacy: .public)"
        )
        let updateJSON = EditorV2Shadow.deleteBackwardAtSelectionScalar(
            id: editorId,
            scalarAnchor: anchor,
            scalarHead: head
        )
        applyUpdateJSON(updateJSON)
    }

    func toggleTaskItemCheckedAtScalarInRust(_ scalar: UInt32) {
        Self.inputLog.debug(
            "[rust.toggleTaskItemCheckedAtScalar] scalar=\(scalar) selection=\(self.selectionSummary(), privacy: .public)"
        )
        let previousOffset = contentOffset
        let updateJSON = EditorV2Shadow.toggleTaskItemCheckedAtScalar(
            id: editorId,
            scalar: scalar
        )
        applyUpdateJSON(updateJSON)
        if heightBehavior == .fixed {
            layoutManager.ensureLayout(for: textContainer)
            // Publish the final text extent before clamping the scroll offset.
            _ = layoutManager.usedRect(for: textContainer)
            preserveScrollOffset(previousOffset)
        }
    }

    /// Delete a document-position range via the Rust editor.
    private func deleteRangeInRust(from: UInt32, to: UInt32) {
        guard from < to else { return }
        Self.inputLog.debug(
            "[rust.deleteRange] doc=\(from)-\(to) selection=\(self.selectionSummary(), privacy: .public)"
        )
        let updateJSON = EditorV2Shadow.deleteRange(id: editorId, from: from, to: to)
        applyUpdateJSON(updateJSON)
    }

}
