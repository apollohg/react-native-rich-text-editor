package com.apollohg.editor

import android.text.Layout
import android.text.Spanned
import android.view.accessibility.AccessibilityNodeInfo

internal data class EditorInlineNodeHit(
    val nodeType: String,
    val docPos: Long,
    val attrsJson: String,
    val text: String,
    val start: Int,
    val end: Int
)

private val INLINE_NODE_PRESS_ACTION_IDS = intArrayOf(
    androidx.core.R.id.accessibility_custom_action_0,
    androidx.core.R.id.accessibility_custom_action_1,
    androidx.core.R.id.accessibility_custom_action_2,
    androidx.core.R.id.accessibility_custom_action_3,
    androidx.core.R.id.accessibility_custom_action_4,
    androidx.core.R.id.accessibility_custom_action_5,
    androidx.core.R.id.accessibility_custom_action_6,
    androidx.core.R.id.accessibility_custom_action_7,
    androidx.core.R.id.accessibility_custom_action_8,
    androidx.core.R.id.accessibility_custom_action_9,
    androidx.core.R.id.accessibility_custom_action_10,
    androidx.core.R.id.accessibility_custom_action_11,
    androidx.core.R.id.accessibility_custom_action_12,
    androidx.core.R.id.accessibility_custom_action_13,
    androidx.core.R.id.accessibility_custom_action_14,
    androidx.core.R.id.accessibility_custom_action_15,
    androidx.core.R.id.accessibility_custom_action_16,
    androidx.core.R.id.accessibility_custom_action_17,
    androidx.core.R.id.accessibility_custom_action_18,
    androidx.core.R.id.accessibility_custom_action_19,
    androidx.core.R.id.accessibility_custom_action_20,
    androidx.core.R.id.accessibility_custom_action_21,
    androidx.core.R.id.accessibility_custom_action_22,
    androidx.core.R.id.accessibility_custom_action_23,
    androidx.core.R.id.accessibility_custom_action_24,
    androidx.core.R.id.accessibility_custom_action_25,
    androidx.core.R.id.accessibility_custom_action_26,
    androidx.core.R.id.accessibility_custom_action_27,
    androidx.core.R.id.accessibility_custom_action_28,
    androidx.core.R.id.accessibility_custom_action_29,
    androidx.core.R.id.accessibility_custom_action_30,
    androidx.core.R.id.accessibility_custom_action_31
)

internal class EditorAccessibleText private constructor(
    val text: CharSequence,
    private val hiddenRawOffsets: IntArray
) {
    fun accessibleOffset(rawOffset: Int): Int = hiddenRawOffsets.visibleOffsetOf(rawOffset)

    fun rawOffset(accessibleOffset: Int): Int = hiddenRawOffsets.rawOffsetOf(
        accessibleOffset.coerceIn(0, text.length),
        ImeTextCoordinateMapper.Affinity.BEFORE
    )

    companion object {
        fun of(raw: CharSequence): EditorAccessibleText {
            val nodes = (raw as? Spanned)
                ?.getSpans(0, raw.length, EditorInlineNodeSpan::class.java)
                .orEmpty()
            if (nodes.isEmpty()) return EditorAccessibleText(raw, IntArray(0))
            val content = raw as Spanned
            val hidden = nodes
                .flatMap { node ->
                    val start = content.getSpanStart(node)
                    val end = content.getSpanEnd(node)
                    (start until start + node.startEdgeLength) +
                        (end - node.endEdgeLength until end)
                }
                .distinct()
                .sorted()
                .toIntArray()
            return EditorAccessibleText(ImeVisibleText(content, hidden), hidden)
        }
    }
}

private fun Spanned.inlineNodeStrictlyContaining(boundary: Int): Pair<Int, Int>? =
    getSpans(boundary, boundary, EditorInlineNodeSpan::class.java)
        .map { getSpanStart(it) to getSpanEnd(it) }
        .firstOrNull { (start, end) -> start < boundary && boundary < end }

private fun nearerInlineNodeSide(node: Pair<Int, Int>, boundary: Int): Int =
    if (boundary - node.first < node.second - boundary) node.first else node.second

private fun Spanned.inlineNodeHit(node: EditorInlineNodeSpan): EditorInlineNodeHit? {
    val start = getSpanStart(node)
    val end = getSpanEnd(node)
    if (start < 0 || end <= start) return null
    return EditorInlineNodeHit(
        nodeType = node.nodeType,
        docPos = node.docPos,
        attrsJson = node.attrsJson,
        text = subSequence(start + node.startEdgeLength, end - node.endEdgeLength).toString(),
        start = start,
        end = end
    )
}

private fun Layout.characterAt(offset: Int, x: Float): Int =
    listOf(offset - 1, offset).firstOrNull { character ->
        character in 0 until text.length &&
            getLineForOffset(character) == getLineForOffset(offset) &&
            x in horizontalExtent(character)
    } ?: offset

private fun Layout.horizontalExtent(character: Int): ClosedFloatingPointRange<Float> {
    val from = getPrimaryHorizontal(character)
    val to = getPrimaryHorizontal(character + 1)
    return minOf(from, to)..maxOf(from, to)
}

internal fun EditorEditText.inlineNodeAt(x: Float, y: Float): EditorInlineNodeHit? {
    val documentLayout = layout as? EditorDocumentLayout ?: return null
    val offset = documentLayout.inlineNodeOffsetAt(
        x - totalPaddingLeft + scrollX,
        y - totalPaddingTop + scrollY
    ) ?: return null
    val content = text
    val node = content.getSpans(offset, offset + 1, EditorInlineNodeSpan::class.java)
        .firstOrNull { content.getSpanStart(it) <= offset && offset < content.getSpanEnd(it) }
        ?: return null
    return content.inlineNodeHit(node)
}

internal fun EditorEditText.pressInlineNode(x: Float, y: Float): Boolean {
    if (!inlineNodePressEnabled) return false
    val press = onInlineNodePress ?: return false
    val hit = inlineNodeAt(x, y) ?: return false
    press(hit)
    return true
}

internal fun EditorEditText.selectInlineNode(x: Float, y: Float): Boolean {
    val hit = inlineNodeAt(x, y) ?: return false
    setSelection(hit.start, hit.end)
    return true
}

internal fun EditorEditText.caretOffsetOutsideInlineNode(offset: Int, x: Float, y: Float): Int {
    val node = text.inlineNodeStrictlyContaining(offset) ?: return offset
    val character = layout.characterAt(offset, x - totalPaddingLeft + scrollX)
    if (character !in node.first until node.second) return nearerInlineNodeSide(node, offset)
    return if (character - node.first < node.second - 1 - character) node.first else node.second
}

internal fun EditorEditText.selectionOutsideInlineNodes(start: Int, end: Int): Pair<Int, Int>? {
    if (start < 0 || end < 0) return null
    val content = text
    if (start == end) {
        val node = content.inlineNodeStrictlyContaining(start) ?: return null
        val previousCaret = lastAllowedAtomCaretSelection?.takeIf { it.first == it.second }?.first
        val caret = when (previousCaret) {
            node.first -> node.second
            node.second -> node.first
            else -> nearerInlineNodeSide(node, start)
        }
        return caret to caret
    }
    val from = minOf(start, end)
    val to = maxOf(start, end)
    val snappedFrom = content.inlineNodeStrictlyContaining(from)?.first ?: from
    val snappedTo = content.inlineNodeStrictlyContaining(to)?.second ?: to
    if (snappedFrom == from && snappedTo == to) return null
    return if (start < end) snappedFrom to snappedTo else snappedTo to snappedFrom
}

private fun EditorEditText.inlineNodesTouchingSelection(): List<EditorInlineNodeHit> {
    if (!inlineNodePressEnabled || onInlineNodePress == null) return emptyList()
    val from = minOf(selectionStart, selectionEnd)
    val to = maxOf(selectionStart, selectionEnd)
    if (from < 0) return emptyList()
    val content = text
    return content.getSpans(
        (from - 1).coerceAtLeast(0),
        (to + 1).coerceAtMost(content.length),
        EditorInlineNodeSpan::class.java
    )
        .filter { content.getSpanStart(it) <= to && content.getSpanEnd(it) >= from }
        .sortedBy(content::getSpanStart)
        .mapNotNull { content.inlineNodeHit(it) }
}

internal fun EditorEditText.addInlineNodePressActions(info: AccessibilityNodeInfo) {
    inlineNodesTouchingSelection().zip(INLINE_NODE_PRESS_ACTION_IDS.asIterable()) { hit, id ->
        info.addAction(AccessibilityNodeInfo.AccessibilityAction(id, hit.text))
    }
}

internal fun EditorEditText.performInlineNodePressAction(action: Int): Boolean {
    val index = INLINE_NODE_PRESS_ACTION_IDS.indexOf(action).takeIf { it >= 0 } ?: return false
    val hit = inlineNodesTouchingSelection().getOrNull(index) ?: return false
    onInlineNodePress?.invoke(hit) ?: return false
    return true
}
