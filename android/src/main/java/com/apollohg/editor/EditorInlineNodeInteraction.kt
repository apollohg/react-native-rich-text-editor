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
    R.id.inline_node_accessibility_press_0,
    R.id.inline_node_accessibility_press_1,
    R.id.inline_node_accessibility_press_2,
    R.id.inline_node_accessibility_press_3,
    R.id.inline_node_accessibility_press_4,
    R.id.inline_node_accessibility_press_5,
    R.id.inline_node_accessibility_press_6,
    R.id.inline_node_accessibility_press_7,
    R.id.inline_node_accessibility_press_8,
    R.id.inline_node_accessibility_press_9,
    R.id.inline_node_accessibility_press_10,
    R.id.inline_node_accessibility_press_11,
    R.id.inline_node_accessibility_press_12,
    R.id.inline_node_accessibility_press_13,
    R.id.inline_node_accessibility_press_14,
    R.id.inline_node_accessibility_press_15,
    R.id.inline_node_accessibility_press_16,
    R.id.inline_node_accessibility_press_17,
    R.id.inline_node_accessibility_press_18,
    R.id.inline_node_accessibility_press_19,
    R.id.inline_node_accessibility_press_20,
    R.id.inline_node_accessibility_press_21,
    R.id.inline_node_accessibility_press_22,
    R.id.inline_node_accessibility_press_23,
    R.id.inline_node_accessibility_press_24,
    R.id.inline_node_accessibility_press_25,
    R.id.inline_node_accessibility_press_26,
    R.id.inline_node_accessibility_press_27,
    R.id.inline_node_accessibility_press_28,
    R.id.inline_node_accessibility_press_29,
    R.id.inline_node_accessibility_press_30,
    R.id.inline_node_accessibility_press_31
)

internal val INLINE_NODE_PRESS_ACTION_LIMIT = INLINE_NODE_PRESS_ACTION_IDS.size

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
        fun of(raw: CharSequence, holdsInlineNodes: Boolean): EditorAccessibleText {
            val nodes = (raw as? Spanned)
                ?.takeIf { holdsInlineNodes }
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
    if (!holdsInlineNodes) return offset
    val node = text.inlineNodeStrictlyContaining(offset) ?: return offset
    val character = layout.characterAt(offset, x - totalPaddingLeft + scrollX)
    if (character !in node.first until node.second) return nearerInlineNodeSide(node, offset)
    return if (character - node.first < node.second - 1 - character) node.first else node.second
}

internal fun EditorEditText.selectionOutsideInlineNodes(anchor: Int, head: Int): Pair<Int, Int>? {
    if (anchor < 0 || head < 0 || !holdsInlineNodes) return null
    val content = text
    val previous = lastAllowedAtomCaretSelection
    if (anchor == head) {
        val node = content.inlineNodeStrictlyContaining(anchor) ?: return null
        val previousCaret = previous?.takeIf { it.first == it.second }?.first
        val caret = boundaryOutsideInlineNode(node, previousCaret) {
            nearerInlineNodeSide(node, anchor)
        }
        return caret to caret
    }
    val anchorNode = content.inlineNodeStrictlyContaining(anchor)
    val headNode = content.inlineNodeStrictlyContaining(head)
    if (anchorNode == null && headNode == null) return null
    if (anchorNode != null && anchorNode == headNode) {
        return if (anchor < head) anchorNode else anchorNode.second to anchorNode.first
    }
    val outerAnchor = anchorNode?.let { node ->
        boundaryOutsideInlineNode(node, previous?.first) {
            if (anchor < head) node.first else node.second
        }
    } ?: anchor
    val outerHead = headNode?.let { node ->
        boundaryOutsideInlineNode(node, previous?.second) {
            if (anchor < head) node.second else node.first
        }
    } ?: head
    return outerAnchor to outerHead
}

private inline fun boundaryOutsideInlineNode(
    node: Pair<Int, Int>,
    previous: Int?,
    otherwise: () -> Int
): Int = when (previous) {
    node.first -> node.second
    node.second -> node.first
    else -> otherwise()
}

private fun EditorEditText.inlineNodesTouchingSelection(): List<EditorInlineNodeHit> {
    if (!holdsInlineNodes || !inlineNodePressEnabled || onInlineNodePress == null) {
        return emptyList()
    }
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
    inlineNodesTouchingSelection()
        .take(INLINE_NODE_PRESS_ACTION_LIMIT)
        .forEachIndexed { index, hit ->
            info.addAction(
                AccessibilityNodeInfo.AccessibilityAction(
                    INLINE_NODE_PRESS_ACTION_IDS[index],
                    hit.text
                )
            )
        }
}

internal fun EditorEditText.performInlineNodePressAction(action: Int): Boolean {
    val index = INLINE_NODE_PRESS_ACTION_IDS.indexOf(action).takeIf { it >= 0 } ?: return false
    val hit = inlineNodesTouchingSelection().getOrNull(index) ?: return false
    onInlineNodePress?.invoke(hit) ?: return false
    return true
}
