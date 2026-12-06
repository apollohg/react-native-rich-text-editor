package com.apollohg.editor

private const val DEFAULT_INLINE_NODE_BACKGROUND_COLOR = 0x1F787880
private const val DEFAULT_INLINE_NODE_CORNER_RADIUS = 6f
private const val DEFAULT_INLINE_NODE_HORIZONTAL_PADDING = 4f

private val DEFAULT_INLINE_NODE_BOX = EditorBoxStyle(
    backgroundColor = DEFAULT_INLINE_NODE_BACKGROUND_COLOR,
    padding = EditorEdges(
        right = DEFAULT_INLINE_NODE_HORIZONTAL_PADDING,
        left = DEFAULT_INLINE_NODE_HORIZONTAL_PADDING
    ),
    corners = EditorCorners(
        DEFAULT_INLINE_NODE_CORNER_RADIUS,
        DEFAULT_INLINE_NODE_CORNER_RADIUS,
        DEFAULT_INLINE_NODE_CORNER_RADIUS,
        DEFAULT_INLINE_NODE_CORNER_RADIUS
    )
)

internal fun resolvedInlineNodeStyle(
    base: EditorTextStyle,
    theme: EditorTheme?,
    nodeType: String
): EditorElementStyle = EditorElementStyle(base, DEFAULT_INLINE_NODE_BOX).mergedWith(
    theme?.inlineNodes?.get(nodeType)?.let {
        it.copy(text = it.text.copy(backgroundColor = null))
    }
)

internal data class EditorInlineNodeSpan(
    val style: EditorElementStyle,
    val density: Float,
    val nodeType: String,
    val attrsJson: String,
    val ordinal: Int
) {
    var docPos: Long = 0L
}
