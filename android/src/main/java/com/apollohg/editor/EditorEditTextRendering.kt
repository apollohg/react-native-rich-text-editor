package com.apollohg.editor

import android.text.Annotation
import android.text.Spanned

private fun isRenderedContentSpan(span: Any): Boolean =
    span is android.text.style.CharacterStyle || span is android.text.style.ParagraphStyle ||
        span is Annotation || span is CodeBlockMetadataSpan || span is EditorInlineNodeSpan

private fun EditorEditText.replaceRenderedContentSpans(spannable: Spanned) {
    editableText.getSpans(0, editableText.length, Any::class.java).filter {
        editableText.getSpanFlags(it) and Spanned.SPAN_COMPOSING == 0 &&
            isRenderedContentSpan(it)
    }.forEach(editableText::removeSpan)
    spannable.getSpans(0, spannable.length, Any::class.java).forEach {
        editableText.setSpan(
            it,
            spannable.getSpanStart(it),
            spannable.getSpanEnd(it),
            spannable.getSpanFlags(it)
        )
    }
}

internal fun EditorEditText.applyFullRenderPreservingEditorState(
    spannable: CharSequence,
    restoreScrollAfterLayout: Boolean = false
) {
    val previousSelectionStart = selectionStart
    val previousSelectionEnd = selectionEnd
    val previousScrollX = scrollX
    val previousScrollY = scrollY
    applyRenderedSpannable(spannable, usedPatch = false)
    if (previousSelectionStart >= 0 && previousSelectionEnd >= 0) {
        val length = text?.length ?: 0
        setSelection(
            previousSelectionStart.coerceIn(0, length),
            previousSelectionEnd.coerceIn(0, length)
        )
    }
    preserveScrollPosition(previousScrollX, previousScrollY)
    if (restoreScrollAfterLayout) {
        post { preserveScrollPosition(previousScrollX, previousScrollY) }
    }
}

internal fun EditorEditText.applyRenderedSpannable(
    spannable: CharSequence,
    replaceRange: RenderReplaceRange? = null,
    replacedTopLevelStartIndex: Int? = null,
    replacedTopLevelDeleteCount: Int = 0,
    usedPatch: Boolean,
    preserveInputConnectionForExternalUpdate: Boolean = false,
    finalizePositionalMetadata: (() -> Boolean)? = null
): Boolean {
    inputRerendersForTesting += 1
    onBeforeRenderRefresh?.invoke()
    val startedAt = System.nanoTime()
    val previousScrollX = scrollX
    val previousScrollY = scrollY
    val hadCompositionTracking = hasCompositionTrackingForEditor()
    val styleOnly =
        reuseImagesDuringThemeUpdate && replaceRange == null &&
            text?.toString() == spannable.toString()
    var shouldRestartInput = false
    var metadataApplied = true
    val mode = if (replaceRange != null) "replace" else "setText"
    val precedingParagraphSpans = replaceRange
        ?.let { paragraphSpansEndingAt(it.start) }
        .orEmpty()
    val followingParagraphSpans = replaceRange
        ?.let { paragraphSpansStartingAt(it.endExclusive) }
        .orEmpty()
    val replacedImageSpans = (text as? Spanned)?.let { current ->
        if (replaceRange == null) {
            current.getSpans(0, current.length, BlockImageSpan::class.java).toList()
        } else if (replaceRange.start < replaceRange.endExclusive) {
            current.getSpans(
                replaceRange.start,
                replaceRange.endExclusive,
                BlockImageSpan::class.java
            ).filter { span ->
                current.getSpanStart(span) < replaceRange.endExclusive &&
                    current.getSpanEnd(span) > replaceRange.start
            }
        } else {
            emptyList()
        }
    }.orEmpty()
    val retainedImages = (spannable as? Spanned)?.getSpans(
        0,
        spannable.length,
        BlockImageSpan::class.java
    )?.toSet().orEmpty()
    replacedImageSpans.filter { it !in retainedImages }.forEach(BlockImageSpan::close)
    val incomingHoldsInlineNodes = (spannable as? RenderTextBuilder)?.holdsInlineNodes
        ?: (spannable as? Spanned)
            ?.getSpans(0, spannable.length, EditorInlineNodeSpan::class.java)
            ?.isNotEmpty() == true
    if (incomingHoldsInlineNodes) holdsInlineNodes = true
    isApplyingRustState = true
    beginBatchEdit()
    try {
        if (styleOnly && spannable is Spanned) {
            replaceRenderedContentSpans(spannable)
        } else if (replaceRange != null) {
            if (replacedTopLevelStartIndex != null) {
                removeRenderSpansOwnedByTopLevelRange(
                    replacedTopLevelStartIndex,
                    replacedTopLevelDeleteCount,
                    replaceRange
                )
            }
            editableText.getSpans(
                replaceRange.start,
                replaceRange.endExclusive,
                Annotation::class.java
            )
                .filter {
                    it.key == RenderBridge.NATIVE_TOP_LEVEL_CHILD_INDEX_ANNOTATION &&
                        editableText.getSpanStart(it) >= replaceRange.start &&
                        editableText.getSpanEnd(it) <= replaceRange.endExclusive
                }
                .forEach(editableText::removeSpan)
            val matchesVisibleText =
                spannable.length == replaceRange.endExclusive - replaceRange.start &&
                    spannable.indices.all { editableText[replaceRange.start + it] == spannable[it] }
            if (matchesVisibleText && spannable is Spanned) {
                spannable.getSpans(0, spannable.length, Any::class.java).forEach { span ->
                    editableText.setSpan(
                        span,
                        replaceRange.start + spannable.getSpanStart(span),
                        replaceRange.start + spannable.getSpanEnd(span),
                        spannable.getSpanFlags(span)
                    )
                }
            } else {
                val replacement = if (spannable is Spanned) {
                    immutableRenderedText(
                        spannable
                    )
                } else {
                    spannable
                }
                editableText.replace(replaceRange.start, replaceRange.endExclusive, replacement)
            }
            precedingParagraphSpans.forEach { snapshot ->
                editableText.setSpan(
                    snapshot.span,
                    snapshot.start,
                    snapshot.end,
                    snapshot.flags
                )
            }
            val replacementDelta =
                spannable.length - (replaceRange.endExclusive - replaceRange.start)
            followingParagraphSpans.forEach { snapshot ->
                editableText.setSpan(
                    snapshot.span,
                    snapshot.start + replacementDelta,
                    snapshot.end + replacementDelta,
                    snapshot.flags
                )
            }
        } else {
            setText(spannable)
        }
        if (replaceRange == null) holdsInlineNodes = incomingHoldsInlineNodes
        metadataApplied = finalizePositionalMetadata?.invoke() ?: true
        if (styleOnly) {
            // Existing composing spans remain attached to the same Editable.
        } else if (hadCompositionTracking && preserveInputConnectionForExternalUpdate) {
            clearInputStateForExternalReplacementPreservingConnection()
            shouldRestartInput = true
        } else if (hadCompositionTracking) {
            retireInputConnectionForEditor()
            shouldRestartInput = true
        } else {
            clearCompositionTrackingForEditor()
        }
        invalidateImeTextCoordinateMapperForEditor()
        lastAuthorizedText = text?.toString().orEmpty()
        lastAuthorizedRenderedText = text?.let {
            immutableRenderedText(it, excludeNoCopySpans = true)
        }
        lastAuthorizedTextRevision += 1L
        clearNativeTextMutationAdoptionSuppression()
        lastRenderAppliedPatchForTesting = usedPatch
        clearNativeTextMutationAfterBlurWindow()
    } finally {
        endBatchEdit()
        isApplyingRustState = false
    }
    recordImeTraceForTesting("applyRenderedSpannable") {
        "mode=$mode usedPatch=$usedPatch incomingLength=${spannable.length} " +
            "replace=${replaceRange?.start}..${replaceRange?.endExclusive} " +
            "hadComposition=$hadCompositionTracking restartInput=$shouldRestartInput " +
            "applyUs=${nanosToMicros(
                System.nanoTime() - startedAt
            )} scroll=$previousScrollX,$previousScrollY->$scrollX,$scrollY laidOut=$isLaidOut"
    }
    invalidateRenderedContent()
    restartInputAfterCompositionInvalidationIfNeeded(shouldRestartInput)
    refreshCodeHighlighting()
    return metadataApplied
}

internal fun EditorEditText.paragraphSpansEndingAt(offset: Int): List<ParagraphSpanSnapshot> =
    editableText
        .getSpans(offset, offset, Any::class.java)
        .filter { span ->
            editableText.getSpanEnd(span) == offset &&
                editableText.getSpanFlags(span) and Spanned.SPAN_PARAGRAPH == Spanned.SPAN_PARAGRAPH
        }
        .map { span ->
            ParagraphSpanSnapshot(
                span = span,
                start = editableText.getSpanStart(span),
                end = editableText.getSpanEnd(span),
                flags = editableText.getSpanFlags(span)
            )
        }

internal fun EditorEditText.paragraphSpansStartingAt(offset: Int): List<ParagraphSpanSnapshot> =
    editableText
        .getSpans(offset, offset, Any::class.java)
        .filter { span ->
            editableText.getSpanStart(span) == offset &&
                (
                    editableText.getSpanFlags(span) and Spanned.SPAN_PARAGRAPH ==
                        Spanned.SPAN_PARAGRAPH ||
                        (
                            span is Annotation &&
                                span.key == RenderBridge.NATIVE_TOP_LEVEL_CHILD_INDEX_ANNOTATION
                            )
                    )
        }
        .map { span ->
            ParagraphSpanSnapshot(
                span = span,
                start = editableText.getSpanStart(span),
                end = editableText.getSpanEnd(span),
                flags = editableText.getSpanFlags(span)
            )
        }

internal fun EditorEditText.removeRenderSpansOwnedByTopLevelRange(
    startIndex: Int,
    deleteCount: Int,
    replaceRange: RenderReplaceRange
) {
    if (deleteCount <= 0) return
    val endIndex = startIndex + deleteCount
    val topLevelAnnotations = editableText
        .getSpans(replaceRange.start, replaceRange.endExclusive, Annotation::class.java)
        .asSequence()
        .filter { it.key == RenderBridge.NATIVE_TOP_LEVEL_CHILD_INDEX_ANNOTATION }
        .mapNotNull { annotation ->
            val index = annotation.value.toIntOrNull() ?: return@mapNotNull null
            Triple(
                editableText.getSpanStart(annotation),
                editableText.getSpanEnd(annotation),
                index
            )
        }
        .sortedBy { it.first }
        .toList()

    editableText
        .getSpans(replaceRange.start, replaceRange.endExclusive, Any::class.java)
        .filter { span ->
            editableText.getSpanFlags(span) and Spanned.SPAN_COMPOSING == 0 &&
                isRenderedContentSpan(span)
        }
        .filter { span ->
            val spanStart = editableText.getSpanStart(span)
            val spanEnd = editableText.getSpanEnd(span)
            if (spanStart >= replaceRange.endExclusive || spanEnd <= replaceRange.start) {
                return@filter false
            }
            if (spanStart >= replaceRange.start && spanEnd <= replaceRange.endExclusive) {
                return@filter true
            }
            val ownerIndex = topLevelAnnotations.firstOrNull { annotation ->
                annotation.first < spanEnd && annotation.second > spanStart
            }?.third
            ownerIndex != null && ownerIndex >= startIndex && ownerIndex < endIndex
        }
        .forEach(editableText::removeSpan)
}

internal fun EditorEditText.invalidateRenderedContent() {
    invalidate()
    postInvalidateOnAnimation()
}

internal fun EditorEditText.authorizeVisibleTextForMatchedOptimisticRender(
    spannable: CharSequence
) {
    val startedAt = System.nanoTime()
    if (spannable is Spanned) {
        runWithTransientInputMutationGuard {
            replaceRenderedContentSpans(spannable)
            true
        }
    }
    val visibleText = text?.toString().orEmpty()
    lastAuthorizedText = visibleText
    lastAuthorizedRenderedText = immutableRenderedText(
        text ?: spannable,
        excludeNoCopySpans = true
    )
    lastAuthorizedTextRevision += 1L
    clearNativeTextMutationAdoptionSuppression()
    clearCompositionTrackingForEditor()
    lastRenderAppliedPatchForTesting = false
    clearNativeTextMutationAfterBlurWindow()
    invalidateImeTextCoordinateMapperForEditor()
    invalidateRenderedContent()
    refreshCodeHighlighting()
    recordImeTraceForTesting("reuseOptimisticVisibleTextRender") {
        "textLength=${visibleText.length} " +
            "applyUs=${nanosToMicros(System.nanoTime() - startedAt)}"
    }
}

/**
 * Apply a render JSON string (just render elements, no update wrapper).
 *
 * Used for initial content loading (set_html / set_json return render
 * elements directly, not wrapped in an EditorUpdate).
 *
 * @param renderJSON The JSON array string of render elements.
 */
internal fun EditorEditText.applyRenderJSONImpl(renderJSON: String) {
    if (isTableCellInput || rootTablePositionMap != null || rootTableRenderNeedsRefresh) return
    standaloneRenderJSON = renderJSON
    cancelPendingImageLoads()
    restartImageLoadsOnAttach = false
    val startedAt = System.nanoTime()
    val spannable = RenderBridge.buildSpannable(
        renderJSON,
        baseFontSize,
        baseTextColor,
        theme,
        resources.displayMetrics.density,
        this,
        atomRenderConfiguration
    )

    val previousScrollX = scrollX
    val previousScrollY = scrollY

    explicitSelectedImageRange = null
    invalidateCurrentRenderBlocks()
    pendingOptimisticRenderText = null
    applyRenderedSpannable(spannable, usedPatch = false)
    onContentSizeMayChange?.invoke()
    onSelectionOrContentMayChange?.invoke()
    if (heightBehavior == EditorHeightBehavior.AUTO_GROW) {
        requestLayout()
    } else {
        preserveScrollPosition(previousScrollX, previousScrollY)
    }
    recordImeTraceForTesting("applyRenderJSON") {
        "jsonLength=${renderJSON.length} totalUs=${nanosToMicros(System.nanoTime() - startedAt)}"
    }
}

internal fun renderedTextMatches(left: CharSequence?, right: CharSequence): Boolean {
    if (left?.toString() != right.toString()) return false
    data class SpanValue(
        val type: Class<*>,
        val start: Int,
        val end: Int,
        val flags: Int,
        val value: Any
    )
    fun values(text: CharSequence): List<SpanValue>? {
        val spanned = text as? Spanned ?: return emptyList()
        return spanned.getSpans(
            0,
            spanned.length,
            Any::class.java
        ).filter(::isRenderedContentSpan).map { span ->
            val value: Any = when (span) {
                is android.text.ParcelableSpan -> {
                    val parcel = android.os.Parcel.obtain()
                    try {
                        span.writeToParcel(parcel, 0)
                        parcel.marshall().toList()
                    } finally {
                        parcel.recycle()
                    }
                }

                is EditorResolvedTextSpan -> Triple(span.style, span.density, span.verticalInset)

                is EditorInlineNodeEdgeSpan -> span

                is EditorInlineNodeSpan -> span to span.docPos

                is EditorScriptSpan -> span.position

                else -> return null
            }
            SpanValue(
                span.javaClass,
                spanned.getSpanStart(span),
                spanned.getSpanEnd(span),
                spanned.getSpanFlags(span),
                value
            )
        }
    }
    val leftValues = values(left ?: return false) ?: return false
    val rightValues = values(right) ?: return false
    return leftValues == rightValues
}
