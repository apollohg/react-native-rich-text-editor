package com.apollohg.editor

import android.graphics.Color
import android.text.Layout
import android.text.SpannableString
import android.text.Spanned
import android.text.SpannedString
import android.view.View
import com.apollohg.editor.viewer.PreparedProseTheme
import com.apollohg.editor.viewer.StaticLayoutAndroidProseLayoutEngine
import kotlin.math.roundToInt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.robolectric.RuntimeEnvironment

internal const val START_EDGE = "\uFFFC\u2060"
internal const val END_EDGE = "\u2060\uFFFC"

private const val FONT_SIZE_DP = 17f
private const val EDGE_WIDTH_DP = 4f
private const val GEOMETRY_TOLERANCE_PX = 0.5f
private const val UNBOUNDED_EXTENT_PX = 10_000
private const val WORD_SEPARATOR = " "
private const val LEADING_TEXT = "aaaa$WORD_SEPARATOR"
private const val TRAILING_TEXT = "${WORD_SEPARATOR}bbbb"
private const val FIRST_NODE_WORD = "xxxx"
private const val WRAPPING_NODE_TEXT = "$FIRST_NODE_WORD${WORD_SEPARATOR}yyyy"
private const val UNBREAKABLE_CHARACTER = "x"
private const val UNBREAKABLE_NODE_LENGTH = 60
private const val UNBREAKABLE_CHARACTERS_PER_LINE = 20
private const val START_EDGE_MARKER = "«"
private const val END_EDGE_MARKER = "»"

internal enum class InlineNodeLayoutPath {
    ROOT_EDITOR {
        override fun layout(text: Spanned, widthPx: Int): Layout =
            rootEditor().measuredLayout(text, widthPx)
    },
    ACTIVE_TABLE_CELL {
        override fun layout(text: Spanned, widthPx: Int): Layout {
            val root = rootEditor()
            val input = EditorEditText(root.context).apply {
                isTableCellInput = true
                setPadding(0, 0, 0, 0)
                setBaseStyle(root.baseFontSize, root.baseTextColor, Color.TRANSPARENT)
                applyTheme(root.theme)
            }
            return input.measuredLayout(text, widthPx)
        }
    },
    INACTIVE_TABLE_CELL {
        override fun layout(text: Spanned, widthPx: Int): Layout {
            val root = rootEditor()
            val theme = EditorTheme(
                text = EditorTextStyle(
                    fontSize = root.baseFontSize / root.fontDensity,
                    color = root.baseTextColor
                )
            )
            val prepared = PreparedProseTheme.resolve(
                null,
                root.resources.displayMetrics.density,
                fontScale = theme.fontScale,
                editorTheme = theme
            )
            return StaticLayoutAndroidProseLayoutEngine().staticLayout(
                text,
                prepared.paragraph,
                widthPx
            )
        }
    },
    VIEWER_PARAGRAPH {
        override fun layout(text: Spanned, widthPx: Int): Layout {
            val theme = PreparedProseTheme.resolve(
                null,
                testDensity(),
                editorTheme = EditorTheme(text = EditorTextStyle(fontSize = FONT_SIZE_DP))
            )
            return StaticLayoutAndroidProseLayoutEngine().staticLayout(
                text,
                theme.paragraph,
                widthPx
            )
        }
    };

    abstract fun layout(text: Spanned, widthPx: Int): Layout

    fun lines(text: Spanned, widthPx: Int): List<IntRange> = layout(text, widthPx).lineRanges()

    companion object {
        val EDITOR_PATHS = listOf(ROOT_EDITOR, ACTIVE_TABLE_CELL, INACTIVE_TABLE_CELL)
    }
}

private class InlineNodeChip(
    val text: Spanned,
    val startEdge: IntRange,
    val nodeText: IntRange,
    val endEdge: IntRange
)

private fun inlineNodeChip(
    before: String,
    nodeText: String,
    after: String,
    edgeWidthPx: Int
): InlineNodeChip {
    val text = SpannableString(before + START_EDGE + nodeText + END_EDGE + after)
    val startEdge = before.length until before.length + START_EDGE.length
    val nodeTextStart = startEdge.last + 1
    val nodeTextRange = nodeTextStart until nodeTextStart + nodeText.length
    val endEdgeStart = nodeTextStart + nodeText.length
    val endEdge = endEdgeStart until endEdgeStart + END_EDGE.length
    val edges = listOf(
        EditorInlineNodeEdgeSpan.Side.START to startEdge,
        EditorInlineNodeEdgeSpan.Side.END to endEdge
    )
    for ((side, range) in edges) {
        text.applyInlineNodeEdge(
            EditorInlineNodeEdgeSpan(side, edgeWidthPx),
            range.first,
            range.last + 1
        )
    }
    return InlineNodeChip(text, startEdge, nodeTextRange, endEdge)
}

private fun inlineNodeEdgeWidthPx(): Int = (EDGE_WIDTH_DP * testDensity()).roundToInt()

private fun describeInlineNodeLines(
    path: InlineNodeLayoutPath,
    chip: InlineNodeChip,
    widthPx: Int,
    lines: List<IntRange>
): String {
    val rendered = lines.joinToString(" | ") { line ->
        val text = line.joinToString("") { index ->
            when (index) {
                in chip.startEdge -> START_EDGE_MARKER
                in chip.endEdge -> END_EDGE_MARKER
                else -> chip.text[index].toString()
            }
        }
        "${line.describe()} \"$text\""
    }
    return "[$path width $widthPx px density ${testDensity()}] " +
        "start ${chip.startEdge.describe()} end ${chip.endEdge.describe()} lines: $rendered"
}

internal fun assertStartEdgeStaysWithFirstNodeCharacter(paths: List<InlineNodeLayoutPath>) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    for (path in paths) {
        val width = (
            path.measuredWidth(LEADING_TEXT) + edgeWidth +
                path.measuredWidth(FIRST_NODE_WORD) / 2
            ).toInt()
        val chip = inlineNodeChip(LEADING_TEXT, WRAPPING_NODE_TEXT, "", edgeWidth)
        val lines = path.lines(chip.text, width)
        val context = describeInlineNodeLines(path, chip, width, lines)
        val firstTextLine = lines.firstOrNull { chip.nodeText.first in it }
        assertTrue(context, firstTextLine?.holds(chip.startEdge) == true)
        assertTrue("The width must force a wrap near the start edge. $context", lines.size > 1)
    }
}

internal fun assertEndEdgeStaysWithLastNodeCharacter(paths: List<InlineNodeLayoutPath>) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    for (path in paths) {
        val width = (
            path.measuredWidth(LEADING_TEXT) + edgeWidth +
                path.measuredWidth(WRAPPING_NODE_TEXT) + edgeWidth / 2f
            ).toInt()
        val chip = inlineNodeChip(LEADING_TEXT, WRAPPING_NODE_TEXT, TRAILING_TEXT, edgeWidth)
        val lines = path.lines(chip.text, width)
        val context = describeInlineNodeLines(path, chip, width, lines)
        val lastTextLine = lines.firstOrNull { chip.nodeText.last in it }
        assertTrue(context, lastTextLine?.holds(chip.endEdge) == true)
    }
}

internal fun assertWrapIsAllowedBeforeStartEdgeAndAfterEndEdge(paths: List<InlineNodeLayoutPath>) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    for (path in paths) {
        val chip = inlineNodeChip(LEADING_TEXT, WRAPPING_NODE_TEXT, TRAILING_TEXT, edgeWidth)
        val beforeStartWidth = (path.measuredWidth(LEADING_TEXT) + edgeWidth / 2f).toInt()
        val narrow = path.lines(chip.text, beforeStartWidth)
        val narrowContext = describeInlineNodeLines(path, chip, beforeStartWidth, narrow)
        assertTrue(narrowContext, narrow.size > 1)
        assertEquals(narrowContext, chip.startEdge.first, narrow[1].first)

        val afterEndWidth = (
            path.measuredWidth(LEADING_TEXT) + path.measuredWidth(WRAPPING_NODE_TEXT) +
                edgeWidth * 2 + edgeWidth / 2f
            ).toInt()
        val wide = path.lines(chip.text, afterEndWidth)
        val wideContext = describeInlineNodeLines(path, chip, afterEndWidth, wide)
        val firstTrailingWordCharacter = chip.endEdge.last + 1 + WORD_SEPARATOR.length
        assertTrue(wideContext, wide.size > 1)
        assertEquals(wideContext, firstTrailingWordCharacter, wide[1].first)
    }
}

internal fun assertEdgeAdvancesExactlyItsWidthAndAddsNoHeight(paths: List<InlineNodeLayoutPath>) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val plain = SpannedString(LEADING_TEXT + WRAPPING_NODE_TEXT + TRAILING_TEXT)
    for (path in paths) {
        val chip = inlineNodeChip(LEADING_TEXT, WRAPPING_NODE_TEXT, TRAILING_TEXT, edgeWidth)
        val layout = path.layout(chip.text, UNBOUNDED_EXTENT_PX)
        val context =
            describeInlineNodeLines(path, chip, UNBOUNDED_EXTENT_PX, layout.lineRanges())
        assertEquals(context, 1, layout.lineCount)
        val startAdvance = layout.getPrimaryHorizontal(chip.nodeText.first) -
            layout.getPrimaryHorizontal(chip.startEdge.first)
        val endAdvance = layout.getPrimaryHorizontal(chip.endEdge.last + 1) -
            layout.getPrimaryHorizontal(chip.endEdge.first)
        assertEquals(
            "start edge advance. $context",
            edgeWidth.toFloat(),
            startAdvance,
            GEOMETRY_TOLERANCE_PX
        )
        assertEquals(
            "end edge advance. $context",
            edgeWidth.toFloat(),
            endAdvance,
            GEOMETRY_TOLERANCE_PX
        )
        assertEquals(
            "line height. $context",
            path.layout(plain, UNBOUNDED_EXTENT_PX).firstLineHeight(),
            layout.firstLineHeight()
        )
    }
}

internal fun assertUnbreakableNodeTextWiderThanTheLineKeepsEdgesAttached(
    paths: List<InlineNodeLayoutPath>
) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val nodeText = UNBREAKABLE_CHARACTER.repeat(UNBREAKABLE_NODE_LENGTH)
    for (path in paths) {
        val width =
            path.measuredWidth(UNBREAKABLE_CHARACTER.repeat(UNBREAKABLE_CHARACTERS_PER_LINE))
                .toInt()
        val chip = inlineNodeChip(LEADING_TEXT, nodeText, TRAILING_TEXT, edgeWidth)
        val lines = path.lines(chip.text, width)
        val context = describeInlineNodeLines(path, chip, width, lines)
        val firstTextLine = lines.firstOrNull { chip.nodeText.first in it }
        val lastTextLine = lines.firstOrNull { chip.nodeText.last in it }
        assertTrue(context, firstTextLine?.holds(chip.startEdge) == true)
        assertTrue(context, lastTextLine?.holds(chip.endEdge) == true)
        assertNotEquals(
            "The node text must wrap across lines. $context",
            firstTextLine,
            lastTextLine
        )
        assertEquals(context, 0, lines.first().first)
        assertEquals(context, chip.text.length, lines.last().last + 1)
        for ((previous, next) in lines.zipWithNext()) {
            assertEquals(
                "Lines must cover the string without gaps. $context",
                previous.last + 1,
                next.first
            )
        }
    }
}

internal fun assertEdgeSpanLeavesFontMetricsOfItsLineUnchanged(paths: List<InlineNodeLayoutPath>) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val fixtures = listOf(
        inlineNodeChip(LEADING_TEXT, WRAPPING_NODE_TEXT, TRAILING_TEXT, edgeWidth) to
            LEADING_TEXT + WRAPPING_NODE_TEXT + TRAILING_TEXT,
        inlineNodeChip("", "", "", edgeWidth) to ""
    )
    for (path in paths) {
        for ((chip, plainText) in fixtures) {
            val layout = path.layout(chip.text, UNBOUNDED_EXTENT_PX)
            val plain = path.layout(SpannedString(plainText), UNBOUNDED_EXTENT_PX)
            val context =
                describeInlineNodeLines(path, chip, UNBOUNDED_EXTENT_PX, layout.lineRanges())
            assertEquals(context, 1, layout.lineCount)
            assertEquals("ascent. $context", plain.getLineAscent(0), layout.getLineAscent(0))
            assertEquals("descent. $context", plain.getLineDescent(0), layout.getLineDescent(0))
        }
    }
}

private fun testDensity(): Float =
    RuntimeEnvironment.getApplication().resources.displayMetrics.density

private fun rootEditor(): EditorEditText =
    EditorEditText(RuntimeEnvironment.getApplication()).apply {
        setBaseStyle(FONT_SIZE_DP * testDensity(), Color.BLACK, Color.WHITE)
    }

private fun EditorEditText.measuredLayout(text: Spanned, widthPx: Int): Layout {
    applyRenderedSpannable(text, usedPatch = false)
    measure(
        View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY),
        View.MeasureSpec.makeMeasureSpec(UNBOUNDED_EXTENT_PX, View.MeasureSpec.AT_MOST)
    )
    return layout
}

private fun InlineNodeLayoutPath.measuredWidth(string: String): Float =
    Layout.getDesiredWidth(string, layout(SpannedString(string), UNBOUNDED_EXTENT_PX).paint)

private fun Layout.lineRanges(): List<IntRange> =
    (0 until lineCount).map { getLineStart(it) until getLineEnd(it) }

private fun Layout.firstLineHeight(): Int = getLineBottom(0) - getLineTop(0)

private fun IntRange.holds(other: IntRange): Boolean = other.first >= first && other.last <= last

private fun IntRange.describe(): String = "[$first, ${last + 1})"
