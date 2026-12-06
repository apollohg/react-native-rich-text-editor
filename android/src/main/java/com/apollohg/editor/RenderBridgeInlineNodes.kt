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
    val span: EditorInlineNodeSpan,
    val start: Int,
    val endEdge: EditorInlineNodeEdgeSpan,
    val verticalInsetPx: Int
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
    val node = OpenInlineNode(
        EditorInlineNodeSpan(
            style,
            density,
            nodeType,
            element.optJSONObject(INLINE_NODE_ATTRS_FIELD)?.toString()
                ?: EMPTY_INLINE_NODE_ATTRS_JSON,
            state.inlineNodeOrdinal++
        ).also { it.docPos = docPos },
        state.result.length,
        EditorInlineNodeEdgeSpan(
            EditorInlineNodeEdgeSpan.Side.END,
            leftEdgeWidthPx,
            rightEdgeWidthPx
        ),
        (inset.top + inset.bottom).roundToInt()
    )
    state.openInlineNode = node
    appendInlineNodeEdge(
        state,
        element.optString(INLINE_NODE_EDGE_TEXT_FIELD),
        EditorInlineNodeEdgeSpan(
            EditorInlineNodeEdgeSpan.Side.START,
            leftEdgeWidthPx,
            rightEdgeWidthPx
        ),
        node.verticalInsetPx,
        baseFontSize,
        textColor,
        theme,
        density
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
    appendInlineNodeEdge(
        state,
        element.optString(INLINE_NODE_EDGE_TEXT_FIELD),
        node?.endEdge,
        node?.verticalInsetPx ?: 0,
        baseFontSize,
        textColor,
        theme,
        density
    )
    if (node != null && state.result.length > node.start) {
        state.result.setSpan(
            node.span,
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
    verticalInsetPx: Int,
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
        verticalInsetPx = verticalInsetPx
    )
    edge?.let { state.result.applyInlineNodeEdge(it, start, state.result.length) }
}
