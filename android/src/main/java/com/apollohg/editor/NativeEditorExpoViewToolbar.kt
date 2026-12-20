package com.apollohg.editor

import android.view.Gravity
import android.view.View
import android.view.View.MeasureSpec
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ScrollView
import androidx.core.view.ViewCompat
import androidx.core.widget.NestedScrollView
import com.apollohg.editor.NativeEditorExpoView.PendingNativeAction
import com.apollohg.editor.NativeEditorExpoView.PreflightUpdateEvent
import com.apollohg.editor.NativeEditorExpoView.ToolbarPlacement

internal fun NativeEditorExpoView.currentEditorSelectionState(): EditorSelectionState? {
    if (richTextView.editorId == 0L) return null
    if (handleDestroyedCurrentEditorIfNeeded()) return null
    val state = when (val override = onRefreshToolbarStateFromEditorSelectionForTesting) {
        null -> richTextView.editorEditText.v2Driver?.currentSelectionState()
        else -> override()
    } ?: return null
    lastDocumentVersion = state.documentVersion
    return state
}

internal fun NativeEditorExpoView.refreshToolbarStateFromEditorSelection(): String? {
    val state = currentEditorSelectionState() ?: return null
    presentToolbarState(state)
    return state.json()
}

internal fun NativeEditorExpoView.presentToolbarState(selectionState: EditorSelectionState) =
    presentToolbarState(
        NativeToolbarState.fromState(selectionState.activeState, selectionState.historyState)
    )

internal fun NativeEditorExpoView.presentToolbarState(state: NativeToolbarState) {
    toolbarState = state
    if (keyboardToolbarView.parent != null) keyboardToolbarView.applyState(state)
}

private fun NativeEditorExpoView.resolveKeyboardToolbarHost(): ViewGroup? =
    rootView.findViewById(android.R.id.content)

internal fun NativeEditorExpoView.ensureKeyboardToolbarAttached() {
    val host = resolveKeyboardToolbarHost() ?: return
    pendingKeyboardToolbarDetachGeneration += 1
    if (keyboardToolbarView.parent === host) {
        updateKeyboardToolbarLayout()
        return
    }
    (keyboardToolbarView.parent as? ViewGroup)?.removeView(keyboardToolbarView)
    host.addView(
        keyboardToolbarView,
        FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.START
        )
    )
    keyboardToolbarView.applyState(toolbarState)
    updateKeyboardToolbarLayout()
    ViewCompat.requestApplyInsets(keyboardToolbarView)
}

internal fun NativeEditorExpoView.detachKeyboardToolbarIfNeeded() {
    pendingKeyboardToolbarDetachGeneration += 1
    val generation = pendingKeyboardToolbarDetachGeneration
    val parent = keyboardToolbarView.parent as? ViewGroup ?: return
    keyboardToolbarImeAnimationController.cancel()
    keyboardToolbarView.visibility = View.GONE
    parent.post {
        if (generation != pendingKeyboardToolbarDetachGeneration) return@post
        if (keyboardToolbarView.parent === parent) {
            parent.removeView(keyboardToolbarView)
        }
    }
}

internal fun NativeEditorExpoView.updateKeyboardToolbarLayout() {
    val params = keyboardToolbarView.layoutParams as? FrameLayout.LayoutParams ?: return
    val toolbarTheme = richTextView.editorEditText.theme?.toolbar
    val density = resources.displayMetrics.density
    params.gravity = Gravity.BOTTOM or Gravity.START
    val horizontalInsetPx = ((toolbarTheme?.resolvedHorizontalInset() ?: 0f) * density).toInt()
    val keyboardOffsetPx = ((toolbarTheme?.resolvedKeyboardOffset() ?: 0f) * density).toInt()
    params.leftMargin = horizontalInsetPx
    params.rightMargin = horizontalInsetPx
    params.bottomMargin = currentImeBottom + keyboardOffsetPx
    keyboardToolbarView.layoutParams = params
}

internal fun NativeEditorExpoView.updateAttachedKeyboardToolbarForInsets() {
    if (currentImeBottom <= 0) {
        clearPendingNativeActionRetry()
    }
    keyboardToolbarView.visibility = if (currentImeBottom > 0) View.VISIBLE else View.INVISIBLE
    updateEditorViewportInset()
}

internal fun NativeEditorExpoView.updateKeyboardToolbarVisibility() {
    val shouldAttach =
        showsToolbar &&
            canFocusCurrentEditor() &&
            toolbarPlacement == ToolbarPlacement.KEYBOARD &&
            richTextView.editorEditText.isEditable &&
            richTextView.activeTextInput.hasFocus()

    if (!shouldAttach) {
        keyboardToolbarView.visibility = View.GONE
        detachKeyboardToolbarIfNeeded()
        updateEditorViewportInset()
        return
    }

    ensureKeyboardToolbarAttached()
    keyboardToolbarView.visibility = if (currentImeBottom > 0) View.VISIBLE else View.INVISIBLE
    updateEditorViewportInset()
}

internal fun NativeEditorExpoView.updateEditorViewportInset(forceMeasureToolbar: Boolean = false) {
    val shouldReserveToolbarSpace =
        showsToolbar &&
            toolbarPlacement == ToolbarPlacement.KEYBOARD &&
            richTextView.editorEditText.isEditable &&
            richTextView.activeTextInput.hasFocus() &&
            currentImeBottom > 0

    if (!shouldReserveToolbarSpace) {
        richTextView.setViewportBottomOcclusionTopOnScreenPx(null)
        richTextView.setViewportBottomInsetPx(0)
        return
    }

    val hostWidth = (resolveKeyboardToolbarHost()?.width ?: width).coerceAtLeast(0)
    val toolbarTheme = richTextView.editorEditText.theme?.toolbar
    val density = resources.displayMetrics.density
    val horizontalInsetPx = ((toolbarTheme?.resolvedHorizontalInset() ?: 0f) * density).toInt()
    if (forceMeasureToolbar || keyboardToolbarView.measuredHeight == 0) {
        val availableWidth = (hostWidth - horizontalInsetPx * 2).coerceAtLeast(0)
        val widthSpec = MeasureSpec.makeMeasureSpec(availableWidth, MeasureSpec.AT_MOST)
        val heightSpec = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        keyboardToolbarView.measure(widthSpec, heightSpec)
    }
    val toolbarHeight = keyboardToolbarView.measuredHeight.coerceAtLeast(keyboardToolbarView.height)
    val keyboardOffsetPx = ((toolbarTheme?.resolvedKeyboardOffset() ?: 0f) * density).toInt()
    val toolbarTopOnScreenPx = resolveToolbarTopOnScreenPx(
        toolbarHeight = toolbarHeight,
        keyboardOffsetPx = keyboardOffsetPx
    )
    richTextView.setViewportBottomOcclusionTopOnScreenPx(toolbarTopOnScreenPx)
    richTextView.setViewportBottomInsetPx(
        resolveToolbarViewportInsetPx(
            toolbarHeight = toolbarHeight,
            keyboardOffsetPx = keyboardOffsetPx,
            toolbarTopOnScreenPx = toolbarTopOnScreenPx
        )
    )
}

internal fun NativeEditorExpoView.resolveToolbarTopOnScreenPx(
    toolbarHeight: Int,
    keyboardOffsetPx: Int
): Int? {
    val host = resolveKeyboardToolbarHost() ?: return null
    if (host.height <= 0) return null
    val hostLocation = IntArray(2)
    host.getLocationOnScreen(hostLocation)
    return hostLocation[1] + host.height - currentImeBottom - keyboardOffsetPx - toolbarHeight
}

internal fun NativeEditorExpoView.resolveToolbarViewportInsetPx(
    toolbarHeight: Int,
    keyboardOffsetPx: Int,
    toolbarTopOnScreenPx: Int?
): Int {
    val fallbackInset = (toolbarHeight + keyboardOffsetPx).coerceAtLeast(0)
    val toolbarTop = toolbarTopOnScreenPx ?: return fallbackInset
    var foundScrollViewport = false
    var viewportInset = 0

    fun includeScrollViewport(view: View) {
        if (view.height <= 0) return
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        foundScrollViewport = true
        viewportInset = maxOf(viewportInset, location[1] + view.height - toolbarTop)
    }

    if (heightBehavior == EditorHeightBehavior.FIXED) {
        // The viewport itself already excludes the previous inset.
        includeScrollViewport(richTextView)
    } else {
        var ancestor = parent
        while (ancestor is View) {
            if (ancestor is ScrollView || ancestor is NestedScrollView) {
                includeScrollViewport(ancestor)
            }
            ancestor = (ancestor as View).parent
        }
    }

    return if (foundScrollViewport) viewportInset.coerceAtLeast(0) else fallbackInset
}

internal fun NativeEditorExpoView.handleListToggle(listType: String, input: EditorEditText) {
    val isActive = toolbarState.nodes[listType] == true
    input.performToolbarToggleList(listType, isActive)
}

internal fun NativeEditorExpoView.handleToolbarItemPress(
    item: NativeToolbarItem,
    allowPreflightRetry: Boolean = true
) {
    if (handleDestroyedCurrentEditorIfNeeded()) return
    if (!richTextView.editorEditText.isEditable) {
        clearPendingNativeActionRetry()
        return
    }
    var preflightUpdate: PreflightUpdateEvent? = null
    val needsEditorPreflight = when (item.type) {
        ToolbarItemKind.MARK,
        ToolbarItemKind.TEXT_COLOR,
        ToolbarItemKind.HEADING,
        ToolbarItemKind.PARAGRAPH,
        ToolbarItemKind.TEXT_ALIGN,
        ToolbarItemKind.BLOCKQUOTE,
        ToolbarItemKind.LIST,
        ToolbarItemKind.COMMAND,
        ToolbarItemKind.NODE,
        ToolbarItemKind.ACTION -> true

        ToolbarItemKind.GROUP,
        ToolbarItemKind.SEPARATOR -> false
    }
    if (needsEditorPreflight) {
        if (shouldBlockEditorCommandForPendingUpdate()) {
            if (allowPreflightRetry) {
                schedulePendingNativeActionRetry(PendingNativeAction.ToolbarItemPress(item))
            }
            return
        }
        val root = richTextView.editorEditText
        val activeInput = richTextView.activeTextInput
        val activeInputPreparation =
            if (activeInput ===
                root
            ) {
                null
            } else {
                activeInput.prepareForExternalEditorUpdateWithResult()
            }
        val preparation =
            if (activeInputPreparation?.ready !=
                false
            ) {
                root.prepareForExternalEditorCommand()
            } else {
                null
            }
        if (preparation == null || !preparation.ready) {
            if (allowPreflightRetry) {
                schedulePendingNativeActionRetry(PendingNativeAction.ToolbarItemPress(item))
            }
            return
        }
        preflightUpdate = preflightUpdateEventFromJSON(
            preparation.updateJSON ?: activeInputPreparation?.adoptedUpdateJSON
        )
        preflightUpdate?.let { lastDocumentVersion = it.documentRevision }
        clearPendingNativeActionRetry()
    }
    if (handleDestroyedCurrentEditorIfNeeded()) return
    val input = richTextView.activeTextInput
    when (item.type) {
        ToolbarItemKind.MARK -> item.mark?.let { input.performToolbarToggleMark(it) }

        ToolbarItemKind.TEXT_COLOR -> input.performToolbarSetTextColor(item.textColor)

        ToolbarItemKind.HEADING -> item.headingLevel?.let { input.performToolbarToggleHeading(it) }

        ToolbarItemKind.TEXT_ALIGN -> input.performToolbarTextAlignImpl(item.align)

        ToolbarItemKind.PARAGRAPH -> input.performToolbarSetParagraph()

        ToolbarItemKind.BLOCKQUOTE -> input.performToolbarToggleBlockquote()

        ToolbarItemKind.LIST -> item.listType?.wireValue?.let { handleListToggle(it, input) }

        ToolbarItemKind.COMMAND -> when (item.command) {
            ToolbarCommand.INDENT_LIST -> input.performToolbarIndentListItem()
            ToolbarCommand.OUTDENT_LIST -> input.performToolbarOutdentListItem()
            ToolbarCommand.UNDO -> input.performToolbarUndo()
            ToolbarCommand.REDO -> input.performToolbarRedo()
            null -> Unit
        }

        ToolbarItemKind.NODE -> item.nodeType?.let { input.performToolbarInsertNode(it) }

        ToolbarItemKind.ACTION -> item.key?.let {
            if (handleDestroyedCurrentEditorIfNeeded()) return
            val payload = mutableMapOf<String, Any>(
                "key" to it,
                "editorId" to eventEditorId(richTextView.editorId)
            )
            addPreflightUpdateToEvent(payload, preflightUpdate)
            onToolbarActionForTesting?.invoke(payload) ?: onToolbarAction(payload)
        }

        ToolbarItemKind.GROUP -> Unit

        ToolbarItemKind.SEPARATOR -> Unit
    }
}
