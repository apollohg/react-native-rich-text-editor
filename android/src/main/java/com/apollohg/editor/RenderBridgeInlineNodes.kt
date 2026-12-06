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

internal class OpenInlineNode(
    val style: EditorElementStyle,
    val density: Float,
    val nodeType: String,
    val attrsJson: String,
    val ordinal: Int,
    val docPos: Long,
    val start: Int,
    val startEdgeLength: Int,
    val endEdge: EditorInlineNodeEdgeSpan,
    val verticalInset: EditorVerticalInset
)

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
    val inset = style.box.inset.scaled(density)
    val leftEdgeWidthPx = inset.left.roundToInt()
    val rightEdgeWidthPx = inset.right.roundToInt()
    val verticalInset = style.box.inlineNodeVerticalInset(density)
    val start = state.result.length
    val startEdge = element.optString(INLINE_NODE_EDGE_TEXT_FIELD)
    appendInlineNodeEdge(
        state,
        startEdge,
        EditorInlineNodeEdgeSpan(
            EditorInlineNodeEdgeSpan.Side.START,
            leftEdgeWidthPx,
            rightEdgeWidthPx
        ),
        verticalInset,
        baseFontSize,
        textColor,
        theme,
        density
    )
    state.openInlineNode = OpenInlineNode(
        style,
        density,
        nodeType,
        element.optJSONObject(INLINE_NODE_ATTRS_FIELD)?.toString() ?: EMPTY_INLINE_NODE_ATTRS_JSON,
        state.inlineNodeOrdinal++,
        docPos,
        start,
        startEdge.length,
        EditorInlineNodeEdgeSpan(
            EditorInlineNodeEdgeSpan.Side.END,
            leftEdgeWidthPx,
            rightEdgeWidthPx
        ),
        verticalInset
    )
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
        state.result.setSpan(
            EditorInlineNodeSpan(
                node.style,
                node.density,
                node.nodeType,
                node.attrsJson,
                node.ordinal,
                node.startEdgeLength,
                endEdge.length
            ).also { it.docPos = node.docPos },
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
