package com.apollohg.editor

import org.json.JSONObject

internal fun EditorEditText.prepareForToolbarCommandWithExternalOwner(): Boolean =
    prepareForToolbarCommand(EditorEditText::canDispatchTableCellMutation)

private fun EditorEditText.prepareForToolbarCommand(
    isAuthorized: EditorEditText.() -> Boolean
): Boolean {
    if (!isEditable || isApplyingRustState || !hasLiveEditor()) return false
    if (!isAuthorized()) return false
    if (externalTextComposition == null) return true
    return commitExternalTextCompositionBeforeInteractionIfNeeded() &&
        prepareForExternalEditorUpdate()
}

internal fun EditorEditText.performToolbarToggleMarkImpl(markName: String) {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        driver.toggleMark(markName, selection.first, selection.second)?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarSetTextColorImpl(color: String?) {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        val update = if (color == null) {
            driver.unsetMark(TEXT_STYLE_MARK, selection.first, selection.second)
        } else {
            driver.setMark(
                TEXT_STYLE_MARK,
                JSONObject().put(TEXT_COLOR_ATTRIBUTE, color).toString(),
                selection.first,
                selection.second
            )
        }
        update?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarToggleListImpl(listType: String, isActive: Boolean) {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        val update = if (isActive) {
            driver.unwrapFromList(selection.first, selection.second)
        } else {
            driver.applyListType(listType, selection.first, selection.second)
        }
        update?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarToggleBlockquoteImpl() {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        driver.toggleBlockquote(selection.first, selection.second)?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarTextAlignImpl(align: String?) {
    if (align != null && EditorTextAlignment.fromWireValue(align) == null) return
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        val update = if (align == null) {
            driver.unsetTextAlign(selection.first, selection.second)
        } else {
            driver.setTextAlign(align, selection.first, selection.second)
        }
        update?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarToggleHeadingImpl(level: Int) {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    if (level !in 1..6) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        driver.toggleHeading(level, selection.first, selection.second)?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarSetParagraphImpl() {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        driver.setParagraph(selection.first, selection.second)?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarIndentListItemImpl() {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        driver.indentListItem(selection.first, selection.second)?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarOutdentListItemImpl() {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        driver.outdentListItem(selection.first, selection.second)?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarInsertNodeImpl(nodeType: String) {
    if (!prepareForToolbarCommandWithExternalOwner()) return
    val selection =
        currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) } ?: return
    v2Driver?.let { driver ->
        driver.insertNode(nodeType, selection.first, selection.second)?.let { applyUpdateJSON(it) }
    }
}

internal fun EditorEditText.performToolbarUndoImpl() =
    performToolbarHistoryCommand(EditorV2Driver::undo)

internal fun EditorEditText.performToolbarRedoImpl() =
    performToolbarHistoryCommand(EditorV2Driver::redo)

private fun EditorEditText.performToolbarHistoryCommand(command: EditorV2Driver.() -> String?) {
    if (!prepareForToolbarCommand(EditorEditText::isAuthorizedForHistoryCommand)) return
    val update = v2Driver?.command() ?: return
    applyUpdateJSON(update)
}
