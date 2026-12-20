package com.apollohg.editor

import android.graphics.Canvas
import android.graphics.Paint
import android.icu.lang.UCharacter
import android.icu.lang.UProperty
import android.icu.text.BreakIterator
import android.text.Layout
import android.text.Spannable
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.TextUtils
import android.text.style.LeadingMarginSpan
import android.text.style.ReplacementSpan
import java.util.Objects
import kotlin.math.ceil

private const val LINE_FEED = '\n'

internal class EditorInlineNodeEdgeSpan(
    val side: Side,
    val leftWidthPx: Int,
    val rightWidthPx: Int
) : ReplacementSpan() {
    enum class Side { START, END }

    fun widthPx(isRightToLeft: Boolean): Int =
        if ((side == Side.START) != isRightToLeft) leftWidthPx else rightWidthPx

    override fun getSize(
        paint: Paint,
        text: CharSequence?,
        start: Int,
        end: Int,
        fm: Paint.FontMetricsInt?
    ): Int = if (leftWidthPx == rightWidthPx || text == null) {
        leftWidthPx
    } else {
        widthPx(text.isRightToLeftParagraphAt(start))
    }

    override fun draw(
        canvas: Canvas,
        text: CharSequence?,
        start: Int,
        end: Int,
        x: Float,
        top: Int,
        y: Int,
        bottom: Int,
        paint: Paint
    ) = Unit

    override fun equals(other: Any?): Boolean =
        other is EditorInlineNodeEdgeSpan && side == other.side &&
            leftWidthPx == other.leftWidthPx && rightWidthPx == other.rightWidthPx

    override fun hashCode(): Int = Objects.hash(side, leftWidthPx, rightWidthPx)
}

internal fun CharSequence.isRightToLeftParagraphAt(offset: Int): Boolean {
    val paragraphStart = TextUtils.lastIndexOf(this, LINE_FEED, offset - 1) + 1
    val paragraphEnd = TextUtils.indexOf(this, LINE_FEED, offset).takeIf { it >= 0 } ?: length
    return TextDirectionHeuristics.FIRSTSTRONG_LTR.isRtl(
        this,
        paragraphStart,
        paragraphEnd - paragraphStart
    )
}

internal fun Spannable.applyInlineNodeEdge(edge: EditorInlineNodeEdgeSpan, start: Int, end: Int) {
    var offset = start
    while (offset < end) {
        val codePoint = Character.codePointAt(this, offset)
        val next = offset + Character.charCount(codePoint)
        if (!isDefaultIgnorable(codePoint)) {
            setSpan(edge, offset, next, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            return
        }
        offset = next
    }
}

private fun isDefaultIgnorable(codePoint: Int): Boolean =
    UCharacter.hasBinaryProperty(codePoint, UProperty.DEFAULT_IGNORABLE_CODE_POINT)

internal object EditorInlineNodeEdgeAttachment {
    private const val MAX_BUILD_PASSES = 8
    private const val OVERHANG_PX = 1
    private const val MIN_INDENT_GROWTH_PX = 1
    private const val UNINDENTED_TAIL_LINES = 1
    private const val CENTRED_INDENT_SIDES = 2

    fun edges(text: CharSequence): List<EditorInlineNodeEdgeSpan> = (text as? Spanned)
        ?.getSpans(0, text.length, EditorInlineNodeEdgeSpan::class.java)
        ?.asList()
        .orEmpty()

    fun build(
        text: CharSequence,
        edges: List<EditorInlineNodeEdgeSpan>,
        widthPx: Int,
        paint: TextPaint,
        breakStrategy: Int,
        configure: StaticLayout.Builder.() -> Unit
    ): StaticLayout {
        if (text !is Spanned || edges.isEmpty()) {
            return layout(text, widthPx, paint, breakStrategy, null, null, configure)
        }
        val edgeStarts = edges.mapTo(HashSet()) { text.getSpanStart(it) }
        val indents = sortedMapOf<Int, Int>()
        var layout =
            layout(text, widthPx, paint, Layout.BREAK_STRATEGY_SIMPLE, null, null, configure)
        repeat(MAX_BUILD_PASSES - 1) {
            val (line, requiredIndent) =
                firstSeparation(layout, text, edges, edgeStarts, paint) ?: return layout
            indents.tailMap(line + 1).clear()
            indents[line] = maxOf(requiredIndent, (indents[line] ?: 0) + MIN_INDENT_GROWTH_PX)
            val leftIndents = IntArray(indents.lastKey() + 1 + UNINDENTED_TAIL_LINES)
            val rightIndents = IntArray(leftIndents.size)
            for ((indentedLine, indent) in indents) {
                when (layout.anchor(indentedLine)) {
                    LineAnchor.LEFT -> rightIndents[indentedLine] = indent

                    LineAnchor.RIGHT -> leftIndents[indentedLine] = indent

                    LineAnchor.CENTRE -> {
                        val side = (indent + CENTRED_INDENT_SIDES - 1) / CENTRED_INDENT_SIDES
                        leftIndents[indentedLine] = side
                        rightIndents[indentedLine] = side
                    }
                }
            }
            layout = layout(
                text,
                widthPx,
                paint,
                Layout.BREAK_STRATEGY_SIMPLE,
                leftIndents,
                rightIndents,
                configure
            )
        }
        return layout
    }

    private enum class LineAnchor { LEFT, RIGHT, CENTRE }

    private fun layout(
        text: CharSequence,
        widthPx: Int,
        paint: TextPaint,
        breakStrategy: Int,
        leftIndents: IntArray?,
        rightIndents: IntArray?,
        configure: StaticLayout.Builder.() -> Unit
    ): StaticLayout = StaticLayout.Builder.obtain(text, 0, text.length, paint, widthPx)
        .setBreakStrategy(breakStrategy)
        .setIndents(leftIndents, rightIndents)
        .apply(configure)
        .build()

    private fun Layout.anchor(line: Int): LineAnchor {
        val alignment = getParagraphAlignment(line)
        if (alignment == Layout.Alignment.ALIGN_CENTER) return LineAnchor.CENTRE
        val leftToRight = getParagraphDirection(line) == Layout.DIR_LEFT_TO_RIGHT
        val normal = alignment != Layout.Alignment.ALIGN_OPPOSITE
        return if (leftToRight == normal) LineAnchor.LEFT else LineAnchor.RIGHT
    }

    private fun firstSeparation(
        layout: Layout,
        text: Spanned,
        edges: List<EditorInlineNodeEdgeSpan>,
        edgeStarts: Set<Int>,
        paint: TextPaint
    ): Pair<Int, Int>? = edges.mapNotNull { edge ->
        val edgeStart = text.getSpanStart(edge)
        when (edge.side) {
            EditorInlineNodeEdgeSpan.Side.START ->
                startSeparation(layout, text, edgeStart, edgeStarts, paint)

            EditorInlineNodeEdgeSpan.Side.END ->
                endSeparation(layout, text, edgeStart, edgeStarts, paint)
        }
    }.minByOrNull { it.first }

    private fun startSeparation(
        layout: Layout,
        text: Spanned,
        edgeStart: Int,
        edgeStarts: Set<Int>,
        paint: TextPaint
    ): Pair<Int, Int>? {
        val edgeEnd = edgeStart + Character.charCount(Character.codePointAt(text, edgeStart))
        var nodeTextStart = edgeEnd
        while (nodeTextStart < text.length &&
            isDefaultIgnorable(Character.codePointAt(text, nodeTextStart))
        ) {
            nodeTextStart += Character.charCount(Character.codePointAt(text, nodeTextStart))
        }
        if (nodeTextStart >= text.length || nodeTextStart in edgeStarts) return null
        val line = layout.getLineForOffset(edgeStart)
        if (layout.getLineForOffset(nodeTextStart) == line) return null
        val lineStart = layout.getLineStart(line)
        if (edgeStart == lineStart) return null
        return line to layout.indentExcluding(line, text, lineStart, edgeEnd, paint)
    }

    private fun endSeparation(
        layout: Layout,
        text: Spanned,
        edgeStart: Int,
        edgeStarts: Set<Int>,
        paint: TextPaint
    ): Pair<Int, Int>? {
        var nodeTextEnd = edgeStart
        while (nodeTextEnd > 0 &&
            isDefaultIgnorable(Character.codePointBefore(text, nodeTextEnd))
        ) {
            nodeTextEnd -= Character.charCount(Character.codePointBefore(text, nodeTextEnd))
        }
        if (nodeTextEnd == 0) return null
        val lastCharacter = nodeTextEnd - 1
        if (text[lastCharacter] == LINE_FEED || lastCharacter in edgeStarts) return null
        val line = layout.getLineForOffset(lastCharacter)
        if (layout.getLineForOffset(edgeStart) == line) return null
        val lineStart = layout.getLineStart(line)
        val clusters = BreakIterator.getCharacterInstance()
        clusters.setText(text.subSequence(lineStart, nodeTextEnd).toString())
        if (clusters.preceding(nodeTextEnd - lineStart) == 0) return null
        return line to layout.indentExcluding(line, text, lineStart, nodeTextEnd, paint)
    }

    private fun Layout.indentExcluding(
        line: Int,
        text: Spanned,
        lineStart: Int,
        excludedEnd: Int,
        paint: TextPaint
    ): Int {
        val lineMargin = getParagraphLeft(line) + width - getParagraphRight(line)
        val measuredMargin = text.getSpans(lineStart, excludedEnd, LeadingMarginSpan::class.java)
            .sumOf { it.getLeadingMargin(true) }
        val measuredWidth = ceil(
            Layout.getDesiredWidth(text, lineStart, excludedEnd, paint)
        ).toInt()
        return width - lineMargin - (measuredWidth - measuredMargin) + OVERHANG_PX
    }
}
