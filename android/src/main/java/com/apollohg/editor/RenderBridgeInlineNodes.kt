package com.apollohg.editor

import android.text.Spanned
import com.apollohg.editor.RenderBridge.RenderBuildState
import kotlin.math.roundToInt
import org.json.JSONObject

internal const val INLINE_NODE_START_ELEMENT_TYPE = "inlineNodeStart"
internal const val INLINE_NODE_END_ELEMENT_TYPE = "inlineNodeEnd"
private const val INLINE_NODE_TYPE_FIELD = "nodeType"
private const val INLINE_NODE_ATTRS_FIELD = "attrs"
private const val INLINE_NODE_EDGE_TEXT_FIELD = "text"
private const val EMPTY_INLINE_NODE_ATTRS_JSON = "{}"

internal fun inlineNodeMayHoldInlineAtom(nodeType: String?): Boolean =
    EditorNodeTypes.isHardBreak(nodeType)

internal class OpenInlineNode(
    val style: EditorElementStyle,
    val density: Float,
    val nodeType: String,
    val attrsJson: String,
    val ordinal: Int,
    val docPos: Long,
    val start: Int,
    val startEdgeLength: Int
) {
    private val horizontalInset = style.box.inset.scaled(density)
    val startEdge = edge(EditorInlineNodeEdgeSpan.Side.START)
    val endEdge = edge(EditorInlineNodeEdgeSpan.Side.END)
    val verticalInset = style.box.inlineNodeVerticalInset(density)

    private fun edge(side: EditorInlineNodeEdgeSpan.Side) = EditorInlineNodeEdgeSpan(
        side,
        horizontalInset.left.roundToInt(),
        horizontalInset.right.roundToInt()
    )

    fun span(endEdgeLength: Int): EditorInlineNodeSpan = EditorInlineNodeSpan(
        style,
        density,
        nodeType,
        attrsJson,
        ordinal,
        startEdgeLength,
        endEdgeLength
    ).also { it.docPos = docPos }
}

internal fun RenderBridge.appendInlineNodeStart(
    state: RenderBuildState,
    element: JSONObject,
    docPos: Long,
    baseFontSize: Float,
    textColor: Int,
    theme: EditorTheme?,
    density: Float
) {
    val nodeType = element.optString(INLINE_NODE_TYPE_FIELD)
    val style = resolvedInlineNodeStyle(
        surroundingInlineTextStyle(state.blockStack, baseFontSize, textColor, theme, density),
        theme,
        nodeType
    )
    val startEdge = element.optString(INLINE_NODE_EDGE_TEXT_FIELD)
    val node = OpenInlineNode(
        style,
        density,
        nodeType,
        element.optJSONObject(INLINE_NODE_ATTRS_FIELD)?.toString() ?: EMPTY_INLINE_NODE_ATTRS_JSON,
        state.inlineNodeOrdinal++,
        docPos,
        state.result.length,
        startEdge.length
    )
    appendInlineNodeEdge(
        state,
        startEdge,
        node.startEdge,
        node.verticalInset,
        baseFontSize,
        textColor,
        theme,
        density
    )
    state.openInlineNode = node
}

internal fun RenderBridge.appendInlineNodeEnd(
    state: RenderBuildState,
    element: JSONObject,
    baseFontSize: Float,
    textColor: Int,
    theme: EditorTheme?,
    density: Float
) {
    val node = state.openInlineNode
    state.openInlineNode = null
    val endEdge = element.optString(INLINE_NODE_EDGE_TEXT_FIELD)
    appendInlineNodeEdge(
        state,
        endEdge,
        node?.endEdge,
        node?.verticalInset ?: EditorVerticalInset.NONE,
        baseFontSize,
        textColor,
        theme,
        density
    )
    if (node != null && state.result.length > node.start) {
        state.result.holdsInlineNodes = true
        state.result.setSpan(
            node.span(endEdge.length),
            node.start,
            state.result.length,
            Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
        )
    }
}

private fun RenderBridge.appendInlineNodeEdge(
    state: RenderBuildState,
    text: String,
    edge: EditorInlineNodeEdgeSpan?,
    verticalInset: EditorVerticalInset,
    baseFontSize: Float,
    textColor: Int,
    theme: EditorTheme?,
    density: Float
) {
    val start = state.result.length
    appendStyledText(
        state.result,
        text,
        emptyList(),
        baseFontSize,
        textColor,
        state.blockStack,
        state.pendingLeadingMargins,
        theme,
        density,
        verticalInset = verticalInset
    )
    edge?.let { state.result.applyInlineNodeEdge(it, start, state.result.length) }
}
