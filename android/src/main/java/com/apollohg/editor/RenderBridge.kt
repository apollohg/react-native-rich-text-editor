package com.apollohg.editor

import android.graphics.Color
import android.text.Layout
import android.text.SpannableStringBuilder
import android.view.View
import org.json.JSONArray
import org.json.JSONObject

object RenderBridge {
    internal const val NATIVE_BLOCKQUOTE_ANNOTATION = "nativeBlockquote"
    internal const val NATIVE_TOP_LEVEL_CHILD_INDEX_ANNOTATION = "nativeTopLevelChildIndex"
    internal const val NATIVE_LINK_HREF_ANNOTATION = "nativeLinkHref"
    internal const val NATIVE_TASK_LIST_MARKER_ANNOTATION = "nativeTaskListMarker"
    internal const val NATIVE_INTER_BLOCK_SEPARATOR_ANNOTATION = "nativeInterBlockSeparator"
    internal const val NATIVE_LIST_MARKER_ANNOTATION = "nativeListMarker"
    internal const val NATIVE_SYNTHETIC_PLACEHOLDER_ANNOTATION = "nativeSyntheticPlaceholder"
    internal const val NATIVE_ROOT_TABLE_MARKER_ANNOTATION = "nativeRootTableMarker"
    internal const val NATIVE_VOID_NODE_TYPE_ANNOTATION = "nativeVoidNodeType"
    internal const val NATIVE_DOC_POS_ANNOTATION = "nativeDocPos"
    internal const val RENDER_BLOCK_START_TYPE = "blockStart"
    internal const val RENDER_BLOCK_END_TYPE = "blockEnd"

    internal data class RenderBuildState(
        var result: RenderTextBuilder = RenderTextBuilder(),
        val blockStack: MutableList<BlockContext> = mutableListOf(),
        val pendingLeadingMargins: MutableMap<Int, PendingLeadingMargin> = linkedMapOf(),
        val pendingCodeBlockSpans: MutableList<PendingCodeBlockSpan> = mutableListOf(),
        val atomOccurrences: MutableMap<String, Int> = mutableMapOf(),
        val reusableImages: MutableList<BlockImageSpan> = mutableListOf(),
        val preparedImageSizes: Iterator<Pair<Int, Int>>? = null,
        val blockRangeObserver: ((Int, Int, Int) -> Unit)? = null,
        val synthesizeEmptyBlocks: Boolean = false,
        val synthesizeTrailingHardBreakPlaceholders: Boolean = true,
        val rootTableIds: Set<String> = emptySet(),
        var isFirstBlock: Boolean = true,
        var nextBlockSpacingBefore: Float? = null,
        var pendingListBoundarySpacing: Float? = null,
        var trailingFragmentInBlockquote: Boolean = false,
        var openInlineNode: OpenInlineNode? = null,
        var inlineNodeOrdinal: Int = 0
    ) {
        fun replaceNextBlockSpacing(spacing: Float?) {
            nextBlockSpacingBefore = spacing
            pendingListBoundarySpacing = null
        }

        fun addListBoundarySpacing(spacing: Float?) {
            if (spacing == null) {
                if (pendingListBoundarySpacing == null) {
                    nextBlockSpacingBefore = null
                }
                return
            }
            pendingListBoundarySpacing = (pendingListBoundarySpacing ?: 0f) + spacing
            nextBlockSpacingBefore = pendingListBoundarySpacing
        }
    }

    fun buildSpannable(
        json: String,
        baseFontSize: Float,
        textColor: Int,
        theme: EditorTheme? = null,
        density: Float = 1f,
        hostView: View? = null,
        atomConfiguration: AtomRenderConfiguration? = null
    ): SpannableStringBuilder {
        val elements = try {
            JSONArray(json)
        } catch (_: Exception) {
            return SpannableStringBuilder()
        }

        return buildSpannableFromArray(
            elements,
            baseFontSize,
            textColor,
            theme,
            density,
            hostView,
            atomConfiguration
        )
    }

    fun buildSpannableFromArray(
        elements: JSONArray,
        baseFontSize: Float,
        textColor: Int,
        theme: EditorTheme? = null,
        density: Float = 1f,
        hostView: View? = null,
        atomConfiguration: AtomRenderConfiguration? = null,
        blockRangeObserver: ((Int, Int, Int) -> Unit)? = null,
        synthesizeEmptyBlocks: Boolean = false,
        synthesizeTrailingHardBreakPlaceholders: Boolean = true,
        rootTableIds: Set<String> = emptySet(),
        preparedImageSizes: List<Pair<Int, Int>>? = null
    ): SpannableStringBuilder {
        val state = RenderBuildState(
            reusableImages = reusableImages(hostView),
            preparedImageSizes = preparedImageSizes?.iterator(),
            blockRangeObserver = blockRangeObserver,
            synthesizeEmptyBlocks = synthesizeEmptyBlocks,
            synthesizeTrailingHardBreakPlaceholders = synthesizeTrailingHardBreakPlaceholders,
            rootTableIds = rootTableIds
        )
        appendElements(
            state = state,
            elements = elements,
            baseFontSize = baseFontSize,
            textColor = textColor,
            theme = theme,
            density = density,
            hostView = hostView,
            atomConfiguration = atomConfiguration
        )
        state.result.flushTopLevelChild()
        applyPendingLeadingMargins(state.result, state.pendingLeadingMargins)
        applyPendingCodeBlockSpans(state.result, state.pendingCodeBlockSpans, theme, density)
        if (theme?.styleSheet != null) state.result.applyStyleSheetLineMetrics()
        return state.result
    }

    fun buildSpannableFromBlocks(
        blocks: JSONArray,
        startIndex: Int = 0,
        includeTrailingInterBlockSeparator: Boolean = false,
        baseFontSize: Float,
        textColor: Int,
        theme: EditorTheme? = null,
        density: Float = 1f,
        hostView: View? = null,
        atomConfiguration: AtomRenderConfiguration? = null,
        reuseImages: Boolean = true,
        rootTableIds: Set<String> = emptySet(),
        synthesizeTrailingHardBreakPlaceholders: Boolean = true
    ): SpannableStringBuilder {
        val state =
            RenderBuildState(
                reusableImages = if (reuseImages) reusableImages(hostView) else mutableListOf(),
                rootTableIds = rootTableIds,
                synthesizeTrailingHardBreakPlaceholders = synthesizeTrailingHardBreakPlaceholders
            )
        val fragments = if (blocks.length() > 1 && renderBlocksHaveClosedContainers(blocks)) {
            mutableListOf<android.text.Spanned>()
        } else {
            null
        }
        val pendingMargins = linkedMapOf<Int, PendingLeadingMargin>()
        val pendingCode = mutableListOf<PendingCodeBlockSpan>()
        var fragmentOffset = 0
        for (blockOffset in 0 until blocks.length()) {
            val blockElements = blocks.optJSONArray(blockOffset) ?: continue
            appendElements(
                state = state,
                elements = blockElements,
                baseFontSize = baseFontSize,
                textColor = textColor,
                theme = theme,
                density = density,
                hostView = hostView,
                atomConfiguration = atomConfiguration,
                topLevelChildIndex = startIndex + blockOffset
            )
            state.result.flushTopLevelChild()
            if (fragments != null) {
                fragments.add(state.result)
                state.pendingLeadingMargins.forEach { (start, margin) ->
                    pendingMargins[fragmentOffset + start] = margin
                }
                state.pendingCodeBlockSpans.forEach { span ->
                    pendingCode.add(
                        span.copy(
                            start = fragmentOffset + span.start,
                            end =
                                fragmentOffset + span.end
                        )
                    )
                }
                fragmentOffset += state.result.length
                state.trailingFragmentInBlockquote = trailingRenderedContentHasBlockquote(
                    state.result,
                    state.trailingFragmentInBlockquote
                )
                state.result = RenderTextBuilder()
                state.pendingLeadingMargins.clear()
                state.pendingCodeBlockSpans.clear()
            }
        }
        if (includeTrailingInterBlockSeparator && !state.isFirstBlock) {
            val spacingPx = ((state.nextBlockSpacingBefore ?: 0f) * density).toInt()
            appendInterBlockNewline(
                state.result,
                baseFontSize,
                textColor,
                spacingPx,
                topLevelChildIndex = startIndex + blocks.length()
            )
        }
        state.result.flushTopLevelChild()
        val result = if (fragments != null) {
            if (state.result.isNotEmpty()) fragments.add(state.result)
            state.pendingLeadingMargins.putAll(pendingMargins)
            state.pendingCodeBlockSpans.addAll(pendingCode)
            concatenateRenderedText(fragments)
        } else {
            state.result
        }
        applyPendingLeadingMargins(result, state.pendingLeadingMargins)
        applyPendingCodeBlockSpans(result, state.pendingCodeBlockSpans, theme, density)
        if (theme?.styleSheet != null) result.applyStyleSheetLineMetrics()
        return result
    }

    private fun renderBlocksHaveClosedContainers(blocks: JSONArray): Boolean {
        for (blockIndex in 0 until blocks.length()) {
            val block = blocks.optJSONArray(blockIndex) ?: continue
            var open = 0
            for (elementIndex in 0 until block.length()) {
                when (block.optJSONObject(elementIndex)?.optString("type")) {
                    RENDER_BLOCK_START_TYPE -> open++

                    RENDER_BLOCK_END_TYPE -> {
                        if (open == 0) return false
                        open--
                    }
                }
            }
            if (open != 0) return false
        }
        return true
    }

    private fun reusableImages(host: View?): MutableList<BlockImageSpan> =
        if (host is EditorEditText) {
            host.text.getSpans(0, host.length(), BlockImageSpan::class.java).filter {
                it.canReuseFor(host)
            }.toMutableList()
        } else {
            mutableListOf()
        }

    fun measureHeight(json: String, themeJson: String?, width: Float, density: Float): Float {
        if (width <= 0) return 0f

        val theme = EditorTheme.fromJson(themeJson)
        val baseFontSize = theme?.text?.fontSize
            ?: theme?.paragraph?.fontSize
            ?: 16f

        val spannable = buildSpannable(
            json = json,
            baseFontSize = baseFontSize,
            textColor = android.graphics.Color.BLACK,
            theme = theme,
            density = density,
            hostView = null
        )

        if (spannable.isEmpty() &&
            spannable.getSpans(0, 0, EditorBlockBoxSpan::class.java).isEmpty()
        ) {
            return 0f
        }

        val contentInsets = theme?.contentInsets
        val topInset = ((contentInsets?.top ?: 0f) * density).toInt()
        val bottomInset = ((contentInsets?.bottom ?: 0f) * density).toInt()
        val leftInset = ((contentInsets?.left ?: 0f) * density).toInt()
        val rightInset = ((contentInsets?.right ?: 0f) * density).toInt()

        val paint = android.text.TextPaint().apply {
            textSize = baseFontSize * density
            isAntiAlias = true
        }

        val availableWidth = (width - leftInset - rightInset).coerceAtLeast(0f).toInt()

        val staticLayout =
            EditorDocumentLayout(spannable, paint, availableWidth, includeFontPadding = true)

        val height = staticLayout.height + topInset + bottomInset
        return height.toFloat()
    }

    fun listMarkerString(listContext: JSONObject): String {
        if (listContext.optString("kind", "") == "task") {
            return if (listContext.optBoolean("checked", false)) {
                LayoutConstants.TASK_LIST_MARKER_CHECKED
            } else {
                LayoutConstants.TASK_LIST_MARKER_UNCHECKED
            }
        }
        val ordered = listContext.optBoolean("ordered", false)
        return if (ordered) {
            val index = if (!listContext.has("index")) {
                1L
            } else {
                exactV2U32(listContext.opt("index") as? Number)?.toLong() ?: return ""
            }
            "$index. "
        } else {
            LayoutConstants.UNORDERED_LIST_BULLET
        }
    }
}

internal fun JSONObject.optPositiveFiniteFloat(key: String): Float? {
    if (!has(key) || isNull(key)) return null
    val value = optDouble(key, Double.NaN)
    if (!value.isFinite() || value <= 0.0 || value > Int.MAX_VALUE.toDouble()) return null
    return value.toFloat().takeIf { it.isFinite() && it > 0f }
}
