package com.apollohg.editor

import android.text.Spanned
import com.apollohg.editor.EditorEditText.AuthoritativeInputSnapshot
import org.json.JSONObject

private const val UPDATE_SELECTION_KEY = "selection"

/**
 * Insert text at a scalar position via the Rust editor.
 */
internal fun EditorEditText.insertTextInRust(text: String, atScalarPos: Int) {
    if (!hasLiveEditor()) return
    val globalPos = inputScalar(atScalarPos) ?: return
    onInsertTextInRustForTesting?.let { callback ->
        callback(text, globalPos)
        return
    }
    if (!canDispatchTableCellMutation()) return
    v2Driver?.let { driver ->
        if (isTableCellInput) {
            insertTableCellTextInRust(driver, text, globalPos, atScalarPos)
        } else {
            val update = driver.insertText(text, globalPos)
            if (update != null) {
                applyRustUpdateJSON(update)
            } else {
                discardRejectedVisibleInput()
            }
        }
    }
}

private fun EditorEditText.insertTableCellTextInRust(
    driver: EditorV2Driver,
    insertedText: String,
    globalPosition: Int,
    localPosition: Int
) {
    val stillBound = tableCellBindingCheck(driver) ?: return
    val consumer = tableCellUpdateConsumer ?: return
    val authorizedText = lastAuthorizedText
    val authorizedRenderedText = lastAuthorizedRenderedText ?: authorizedText

    val update = driver.insertText(insertedText, globalPosition)
    if (!stillBound()) return
    if (update != null) {
        applyRustUpdateJSON(update)
        return
    }
    val cursor = PositionBridge.scalarToUtf16(localPosition, authorizedText)
    restoreRejectedTableCellInput(driver, consumer, stillBound, authorizedRenderedText, cursor)
}

private fun EditorEditText.tableCellBindingCheck(driver: EditorV2Driver): (() -> Boolean)? {
    val boundEditor = editorId
    val boundMap = tableCellPositionMap
    val consumer = tableCellUpdateConsumer ?: return null
    val authority = tableCellInputAuthority ?: return null
    val generation = inputConnectionGeneration
    return {
        editorId == boundEditor && v2Driver === driver &&
            tableCellPositionMap === boundMap && tableCellUpdateConsumer === consumer &&
            inputConnectionGeneration == generation && tableCellInputAuthority === authority &&
            isEditable && hasLiveEditor() && authority()
    }
}

private fun EditorEditText.restoreRejectedTableCellInput(
    driver: EditorV2Driver,
    consumer: (String, Boolean, Boolean) -> Boolean,
    stillBound: () -> Boolean,
    authorizedRenderedText: CharSequence,
    cursor: Int
) {
    // A missing response can follow either rejection or a failed render fetch.
    val recovered = driver.refreshFromRustState(null)
    if (!stillBound()) return
    pendingOptimisticRenderText = null
    logicalSelectionSnapshot = null
    if (recovered != null && consumer(recovered, false, false)) return
    if (!stillBound()) return
    restoreAuthoritativeInputForEditorImpl(
        AuthoritativeInputSnapshot(authorizedRenderedText, cursor, cursor)
    )
    retireInputConnectionForEditor()
    tableCellUpdateConsumer = null
}

internal fun EditorEditText.replaceTextRangeInRust(
    scalarFrom: Int,
    scalarTo: Int,
    text: String
): Boolean {
    if (!hasLiveEditor()) return false
    val globalRange = inputScalarRange(scalarFrom, scalarTo) ?: return false
    onReplaceTextInRustForTesting?.let { callback ->
        callback(globalRange.first, globalRange.second, text)
        return true
    }
    if (!canDispatchTableCellMutation()) return false
    val update = v2Driver?.replaceTextRange(globalRange.first, globalRange.second, text)
        ?: return false
    applyRustUpdateJSON(update)
    return true
}

internal fun EditorEditText.insertPlainTextRangeInRust(
    scalarFrom: Int,
    scalarTo: Int,
    text: String,
    requestedScalarSelection: Pair<Int, Int>? = null
) {
    if (!hasLiveEditor()) return
    recordImeTraceForTesting("rustPlainTextRoute") {
        "range=$scalarFrom..$scalarTo textLength=${text.length} requestedSelection=$requestedScalarSelection"
    }
    if (text.isEmpty()) {
        if (scalarFrom != scalarTo) {
            deleteRangeInRust(scalarFrom, scalarTo)
        }
        applyRequestedScalarSelection(requestedScalarSelection)
        return
    }
    if (text.indexOf('\n') >= 0 || text.indexOf('\r') >= 0) {
        val driver = v2Driver
        val adapter = driver as? EditorV2Adapter
        val boundEditor = editorId
        val generation = inputConnectionGeneration
        val boundCellMap = tableCellPositionMap
        val boundIsTableCell = isTableCellInput
        val consumer = tableCellUpdateConsumer
        val authority = tableCellInputAuthority
        val authorizedRevision = lastAuthorizedTextRevision
        val documentRevision = adapter?.baseDocumentRevision
        val stateRevision = adapter?.stateRevision
        val authoritativeSelection = adapter?.cachedAuthoritativeScalarSelection?.copyOf()
        val localSelection = authoritativeSelection?.takeIf {
            adapter?.cachedAtomicRenderDocumentRevision == documentRevision
        }?.let { localScalarSelection(it[0], it[1]) }
        val fallback = localSelection?.let {
            captureAuthoritativeInputSnapshotForEditor().copy(
                selectionStart = PositionBridge.scalarToUtf16(it.first, lastAuthorizedText),
                selectionEnd = PositionBridge.scalarToUtf16(it.second, lastAuthorizedText)
            )
        }
        fun stillBound(): Boolean = editorId == boundEditor && v2Driver === driver &&
            inputConnectionGeneration == generation && isEditable && hasLiveEditor() &&
            tableCellPositionMap === boundCellMap && tableCellUpdateConsumer === consumer &&
            isTableCellInput == boundIsTableCell && tableCellInputAuthority === authority &&
            (!isTableCellInput || authority?.invoke() == true)

        if (!replaceTextRangeInRust(scalarFrom, scalarTo, text)) {
            if (!stillBound()) return
            while (true) {
                val acceptedUpdate = deferredRustUpdateJSON ?: break
                val lineBoundarySource = deferredRustUpdateLineBoundaryRefreshSource
                if (!applyUpdateJSON(acceptedUpdate) || !stillBound()) return
                lineBoundarySource?.let(::scheduleLineBoundaryInputRefreshForEditor)
                if (!stillBound()) return
            }
            val recovered = driver?.refreshFromRustState(null)
            if (!stillBound()) return
            if (recovered != null) {
                currentRenderBlocksNeedFullApply = currentRenderBlocks != null
                if (applyUpdateJSON(recovered, notifyListener = false)) return
            }
            if (stillBound() && fallback != null &&
                documentRevision != null && stateRevision != null &&
                lastAuthorizedTextRevision == authorizedRevision &&
                adapter.baseDocumentRevision == documentRevision &&
                adapter.stateRevision == stateRevision &&
                adapter.cachedAuthoritativeScalarSelection?.contentEquals(authoritativeSelection) ==
                true
            ) {
                val freshState = when (val result = adapter.backend.getState(adapter.editorId)) {
                    is EditorV2CallResult.Err -> {
                        adapter.emit(result.error)
                        return
                    }

                    is EditorV2CallResult.Ok -> try {
                        JSONObject(result.value)
                    } catch (_: org.json.JSONException) {
                        adapter.emit(
                            EditorV2Adapter.contractError("v2 fallback state is malformed")
                        )
                        return
                    }
                }
                if (!stillBound() ||
                    ulongField(freshState, "documentRevision") != documentRevision ||
                    ulongField(freshState, "stateRevision") != stateRevision ||
                    lastAuthorizedTextRevision != authorizedRevision ||
                    adapter.baseDocumentRevision != documentRevision ||
                    adapter.stateRevision != stateRevision ||
                    adapter.cachedAuthoritativeScalarSelection?.contentEquals(
                        authoritativeSelection
                    ) !=
                    true
                ) {
                    return
                }
                restoreAuthoritativeInputForEditor(fallback)
            }
            return
        }
        applyRequestedScalarSelection(requestedScalarSelection)
        return
    }

    if (scalarFrom != scalarTo) {
        if (!replaceTextRangeInRust(scalarFrom, scalarTo, text)) {
            discardRejectedVisibleInput()
            return
        }
    } else {
        insertTextInRust(text, scalarFrom)
    }
    applyRequestedScalarSelection(requestedScalarSelection)
}

private fun EditorEditText.discardRejectedVisibleInput() {
    val driver = v2Driver ?: return
    if (driver.isEngineDestroyed()) return
    if ((text?.toString() ?: "") == lastAuthorizedText) return
    if (isTableCellInput) {
        val stillBound = tableCellBindingCheck(driver) ?: return
        val consumer = tableCellUpdateConsumer ?: return
        val authorizedText = lastAuthorizedText
        restoreRejectedTableCellInput(
            driver,
            consumer,
            stillBound,
            lastAuthorizedRenderedText ?: authorizedText,
            minOf(selectionStart, selectionEnd).coerceIn(0, authorizedText.length)
        )
        return
    }
    pendingOptimisticRenderText = null
    logicalSelectionSnapshot = null
    currentRenderBlocksNeedFullApply = currentRenderBlocks != null
    restoreAuthorizedTextIfNeeded()
}

internal fun EditorEditText.requestedCursorScalar(
    scalarFrom: Int,
    scalarTo: Int,
    currentText: String,
    insertedText: String,
    newCursorPosition: Int
): Int? {
    if (newCursorPosition == 1) return null
    val rawStart = PositionBridge.scalarToUtf16(scalarFrom, currentText)
    val inCodeBlock =
        (text as? Spanned)?.getSpans(rawStart, rawStart, CodeBlockSpan::class.java)?.isNotEmpty() ==
            true
    val effectiveText = if (inCodeBlock) {
        insertedText
    } else {
        insertedText.replace(
            "\r\n",
            "\n"
        ).replace('\r', '\n')
    }
    val insertedScalarLength = effectiveText.codePointCount(0, effectiveText.length)
    val currentScalarLength = currentText.codePointCount(0, currentText.length)
    val nextScalarLength =
        (currentScalarLength - (scalarTo - scalarFrom) + insertedScalarLength).coerceAtLeast(0)
    val requested = if (newCursorPosition > 0) {
        scalarFrom + insertedScalarLength + newCursorPosition - 1
    } else {
        scalarFrom + newCursorPosition
    }
    return requested.coerceIn(0, nextScalarLength)
}

internal fun EditorEditText.applyRequestedScalarSelection(requested: Pair<Int, Int>?) {
    if (requested == null || !hasLiveEditor()) return
    val anchor = requested.first.coerceAtLeast(0)
    val head = requested.second.coerceAtLeast(0)
    val globalSelection = inputScalarSelection(anchor, head) ?: return
    val driver = v2Driver
    if (driver != null) {
        if (!canDispatchTableCellMutation()) return
        syncRequestedSelection(driver, globalSelection)
    } else {
        onSetSelectionScalarInRustForTesting?.invoke(globalSelection.first, globalSelection.second)
    }
    val currentText = text?.toString().orEmpty()
    val scalarLength = currentText.codePointCount(0, currentText.length)
    val anchorUtf16 =
        PositionBridge.scalarToUtf16(anchor.coerceAtMost(scalarLength), currentText)
    val headUtf16 = PositionBridge.scalarToUtf16(head.coerceAtMost(scalarLength), currentText)
    if (selectionStart != anchorUtf16 || selectionEnd != headUtf16) {
        setSelection(anchorUtf16, headUtf16)
    }
}

private fun EditorEditText.syncRequestedSelection(
    driver: EditorV2Driver,
    selection: Pair<Int, Int>
) {
    val recovered = driver.syncSelectionQuiet(selection.first, selection.second)
    if (recovered != null) {
        applyRustUpdateJSON(recovered)
        return
    }
    val captured = capturedExternalUpdatePreparationJSON
    val pending = captured
        ?: deferredRustUpdateJSON.takeIf { deferredRustUpdateApplicationDepth > 0 }
        ?: return
    val engineSelection = driver.currentSelectionState()?.selection ?: return
    val updated = JSONObject(pending).put(UPDATE_SELECTION_KEY, engineSelection).toString()
    if (captured != null) {
        capturedExternalUpdatePreparationJSON = updated
    } else {
        deferredRustUpdateJSON = updated
    }
}

/**
 * Delete a scalar range via the Rust editor.
 *
 * @param scalarFrom Start scalar offset (inclusive).
 * @param scalarTo End scalar offset (exclusive).
 */
internal fun EditorEditText.deleteRangeInRust(scalarFrom: Int, scalarTo: Int) {
    if (!hasLiveEditor()) return
    if (scalarFrom >= scalarTo) return
    val globalRange = inputScalarRange(scalarFrom, scalarTo) ?: return
    onDeleteRangeInRustForTesting?.let { callback ->
        callback(globalRange.first, globalRange.second)
        return
    }
    if (!canDispatchTableCellMutation()) return
    v2Driver?.let { driver ->
        driver.deleteScalarRange(globalRange.first, globalRange.second)
            ?.let { applyRustUpdateJSON(it) }
    }
}

internal fun EditorEditText.deleteBackwardAtSelectionScalarInRust(
    scalarAnchor: Int,
    scalarHead: Int
) {
    if (!hasLiveEditor()) return
    if (!canDeleteBackwardAtLocalSelection(scalarAnchor, scalarHead)) return
    val globalSelection = inputScalarSelection(scalarAnchor, scalarHead) ?: return
    onDeleteBackwardAtSelectionScalarInRustForTesting?.let { callback ->
        callback(globalSelection.first, globalSelection.second)
        return
    }
    if (!canDispatchTableCellMutation()) return
    v2Driver?.let { driver ->
        if (selectAtomBeforeEmptyTrailingParagraph(driver)) return
        driver.deleteBackwardAtSelection(globalSelection.first, globalSelection.second)
            ?.let { applyRustUpdateJSON(it) }
    }
}

internal fun EditorEditText.toggleTaskItemCheckedAtSelectionScalarInRust(
    scalarAnchor: Int,
    scalarHead: Int
) {
    if (!hasLiveEditor()) return
    val globalSelection = inputScalarSelection(scalarAnchor, scalarHead) ?: return
    onToggleTaskItemCheckedAtSelectionScalarInRustForTesting?.let { callback ->
        callback(globalSelection.first, globalSelection.second)
        return
    }
    if (!canDispatchTableCellMutation()) return
    v2Driver?.let { driver ->
        val selection =
            currentLogicalScalarSelection() ?: rawScalarSelection(text?.toString().orEmpty())
        driver.toggleTaskItemCheckedAtSelection(
            globalSelection.first,
            globalSelection.second
        )?.let { update ->
            applyRustUpdateJSON(update)
            if (selection != null) {
                inputScalarSelection(selection.first, selection.second)?.let { mapped ->
                    driver.syncSelectionQuiet(
                        mapped.first,
                        mapped.second
                    )?.let(::applyRustUpdateJSON)
                }
                val currentText = text?.toString().orEmpty()
                setSelection(
                    PositionBridge.scalarToUtf16(selection.first, currentText),
                    PositionBridge.scalarToUtf16(selection.second, currentText)
                )
            }
        }
    }
}

/**
 * Split a block at a scalar position via the Rust editor.
 */
internal fun EditorEditText.splitBlockInRust(atScalarPos: Int) {
    if (!hasLiveEditor()) return
    val globalPos = inputScalar(atScalarPos) ?: return
    onSplitBlockInRustForTesting?.let { callback ->
        callback(globalPos)
        return
    }
    if (!canDispatchTableCellMutation()) return
    v2Driver?.let { driver ->
        driver.splitBlockAt(globalPos)?.let { result ->
            applyRustUpdateJSON(
                result.updateJson,
                lineBoundaryRefreshSource = if (result.committed) "splitBlock" else null
            )
        }
    }
}

internal fun EditorEditText.deleteAndSplitInRust(scalarFrom: Int, scalarTo: Int) {
    if (!hasLiveEditor()) return
    val globalRange = inputScalarRange(scalarFrom, scalarTo) ?: return
    onDeleteAndSplitScalarInRustForTesting?.let { callback ->
        callback(globalRange.first, globalRange.second)
        return
    }
    if (!canDispatchTableCellMutation()) return
    v2Driver?.let { driver ->
        driver.deleteAndSplit(globalRange.first, globalRange.second)?.let { result ->
            applyRustUpdateJSON(
                result.updateJson,
                lineBoundaryRefreshSource = if (result.committed) "deleteAndSplit" else null
            )
        }
    }
}

internal fun EditorEditText.isSelectionInsideList(): Boolean {
    if (!hasLiveEditor()) return false
    if (isTableCellInput) return false

    return try {
        val stateJson = v2Driver?.currentStateJson() ?: return false
        val state = org.json.JSONObject(stateJson)
        val nodes = state.optJSONObject("activeState")?.optJSONObject("nodes")
        nodes?.keys()?.asSequence()?.any { nodeType ->
            EditorNodeTypes.isListContainer(nodeType) && nodes.optBoolean(nodeType, false)
        } == true
    } catch (_: Exception) {
        false
    }
}

internal fun EditorEditText.preferredHardBreakNodeType(): String {
    if (isTableCellInput) return "hardBreak"
    return try {
        val stateJson = v2Driver?.currentStateJson() ?: return "hardBreak"
        val insertableNodes = org.json.JSONObject(stateJson)
            .optJSONObject("activeState")
            ?.optJSONArray("insertableNodes")
        val names = buildSet {
            if (insertableNodes != null) {
                for (index in 0 until insertableNodes.length()) {
                    insertableNodes.optString(index, null)?.let(::add)
                }
            }
        }
        EditorNodeTypes.preferredHardBreak(names)
    } catch (_: Exception) {
        "hardBreak"
    }
}

/**
 * Paste HTML content through Rust.
 */
internal fun EditorEditText.pasteHTML(html: String) {
    if (!hasLiveEditor()) return
    syncCurrentSelectionToRust()
    onInsertContentHtmlInRustForTesting?.let { callback ->
        callback(html)
        return
    }
    if (!canDispatchTableCellMutation()) return
    v2Driver?.let { driver ->
        val selection = currentScalarSelection()?.let { inputScalarSelection(it.first, it.second) }
        val update = if (selection != null) {
            driver.insertContentHtmlAtSelection(html, selection.first, selection.second)
        } else {
            null
        }
        update?.let { applyUpdateJSON(it) }
    }
}

/**
 * Paste plain text through Rust.
 */
internal fun EditorEditText.pastePlainText(text: String) {
    val (scalarStart, scalarEnd) = currentScalarSelection() ?: return
    insertPlainTextRangeInRust(scalarStart, scalarEnd, text)
}
