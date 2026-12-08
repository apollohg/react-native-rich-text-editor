package com.apollohg.editor

import android.graphics.Color
import android.text.Layout
import android.text.SpannableString
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.SpannedString
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.text.style.LeadingMarginSpan
import android.view.View
import com.apollohg.editor.viewer.PreparedProseTheme
import com.apollohg.editor.viewer.PreparedTextPaint
import com.apollohg.editor.viewer.StaticLayoutAndroidProseLayoutEngine
import com.apollohg.editor.viewer.selectionRectsForLine
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.robolectric.RuntimeEnvironment

internal const val START_EDGE = "\uFFFC\u2068\u2060"
internal const val END_EDGE = "\u2060\u2069\uFFFC"

private const val FONT_SIZE_DP = 17f
private const val EDGE_WIDTH_DP = 4f
private const val GEOMETRY_TOLERANCE_PX = 0.5f
private const val UNBOUNDED_EXTENT_PX = 10_000
private const val WORD_SEPARATOR = " "
private const val LEADING_TEXT = "aaaa$WORD_SEPARATOR"
private const val TRAILING_TEXT = "${WORD_SEPARATOR}bbbb"
private const val FIRST_NODE_WORD = "xxxx"
private const val LAST_NODE_WORD = "yyyy"
private const val WRAPPING_NODE_TEXT = "$FIRST_NODE_WORD$WORD_SEPARATOR$LAST_NODE_WORD"
private const val UNBREAKABLE_CHARACTER = "x"
private const val UNBREAKABLE_NODE_LENGTH = 60
private const val UNBREAKABLE_CHARACTERS_PER_LINE = 20
private const val START_EDGE_MARKER = "«"
private const val END_EDGE_MARKER = "»"
private const val WIDE_CHARACTER = "W"
private const val OPENING_PARENTHESIS = "("
private const val CLOSING_PARENTHESIS = ")"
private const val EMPTY_TEXT = ""
private const val START_SEPARATION = "start edge separated"
private const val END_SEPARATION = "end edge separated"
private const val EMPTY_NODE_SPLIT = "empty node split"
private const val SWEEP_EDGE_WIDTHS_ABOVE_FULL_WIDTH = 3
private const val CENTRE_TOLERANCE_PX = 1f + GEOMETRY_TOLERANCE_PX
private const val NANOSECONDS_PER_SECOND = 1_000_000_000.0
private const val MDPI_DENSITY = 1f
private const val XXXHDPI_DENSITY = 4f
private const val TEXT_ALIGN_CENTER = "center"
private const val TEXT_ALIGN_RIGHT = "right"
private const val TEXT_ALIGN_JUSTIFY = "justify"
private const val LEADING_MARGIN_DP = 24f

internal object InlineNodeRenderFixture {
    const val TAG_NODE_TYPE = "tag"
    const val TAG_ATTRS_JSON = """{"id":7}"""
    const val TAG_DOC_POS = 3
    const val TEXT_BEFORE_NODE = "ab"
    const val NODE_TEXT = "xy"
    const val TEXT_AFTER_NODE = "cd"
    const val PARAGRAPH = "paragraph"
    const val HARD_BREAK = "hardBreak"
    const val BASE_FONT_SIZE_DP = FONT_SIZE_DP

    fun textRun(text: String, marks: JSONArray = JSONArray()): JSONObject =
        JSONObject().put("type", "textRun").put("text", text).put("marks", marks)

    fun hardBreak(docPos: Int): JSONObject =
        JSONObject().put("type", "voidInline").put("nodeType", HARD_BREAK).put("docPos", docPos)

    fun blockStart(): JSONObject =
        JSONObject().put("type", "blockStart").put("nodeType", PARAGRAPH).put("depth", 0)

    fun blockEnd(): JSONObject = JSONObject().put("type", "blockEnd")

    fun inlineNodeStart(docPos: Int = TAG_DOC_POS, edge: String = START_EDGE): JSONObject =
        JSONObject()
            .put("type", "inlineNodeStart")
            .put("nodeType", TAG_NODE_TYPE)
            .put("docPos", docPos)
            .put("attrs", JSONObject(TAG_ATTRS_JSON))
            .put("text", edge)

    fun inlineNodeEnd(edge: String = END_EDGE): JSONObject =
        JSONObject().put("type", "inlineNodeEnd").put("text", edge)

    fun paragraph(vararg inline: JSONObject): JSONArray = JSONArray().apply {
        put(blockStart())
        inline.forEach { put(it) }
        put(blockEnd())
    }

    fun inlineNode(
        vararg content: JSONObject,
        docPos: Int = TAG_DOC_POS,
        startEdge: String = START_EDGE,
        endEdge: String = END_EDGE
    ): Array<JSONObject> =
        arrayOf(inlineNodeStart(docPos, startEdge), *content, inlineNodeEnd(endEdge))

    fun tagBlock(docPos: Int = TAG_DOC_POS): JSONArray = paragraph(
        textRun(TEXT_BEFORE_NODE),
        *inlineNode(textRun(NODE_TEXT), docPos = docPos),
        textRun(TEXT_AFTER_NODE)
    )

    fun themeJson(inlineNodes: JSONObject?): EditorTheme {
        val root = JSONObject().put("version", 1)
        inlineNodes?.let { root.put("inlineNodes", it) }
        return requireNotNull(EditorTheme.fromJson(root.toString())) { "theme $root" }
    }

    fun tagTheme(style: JSONObject): EditorTheme = themeJson(JSONObject().put(TAG_NODE_TYPE, style))

    fun render(elements: JSONArray, theme: EditorTheme? = null): SpannableStringBuilder =
        RenderBridge.buildSpannableFromArray(
            elements,
            BASE_FONT_SIZE_DP * testDensity(),
            Color.BLACK,
            theme,
            testDensity()
        )
}

internal enum class InlineNodeLayoutPath(val breakStrategy: Int) {
    ROOT_EDITOR(StaticLayoutAndroidProseLayoutEngine.EDITOR_BREAK_STRATEGY) {
        override fun layout(text: Spanned, widthPx: Int, textAlign: String?): Layout =
            rootEditor().measuredLayout(text.withParagraphAlignment(textAlign), widthPx)

        override fun countLayoutBuilds(text: Spanned, widthPx: Int): Int =
            rootEditor().documentLayoutBuilds(text, widthPx)
    },
    ACTIVE_TABLE_CELL(StaticLayoutAndroidProseLayoutEngine.EDITOR_BREAK_STRATEGY) {
        override fun layout(text: Spanned, widthPx: Int, textAlign: String?): Layout =
            activeTableCellInput().measuredLayout(text.withParagraphAlignment(textAlign), widthPx)

        override fun countLayoutBuilds(text: Spanned, widthPx: Int): Int =
            activeTableCellInput().documentLayoutBuilds(text, widthPx)
    },
    INACTIVE_TABLE_CELL(StaticLayoutAndroidProseLayoutEngine.EDITOR_BREAK_STRATEGY) {
        override fun layout(text: Spanned, widthPx: Int, textAlign: String?): Layout =
            viewerStaticLayout(
                text,
                inactiveTableCellParagraphPaint().copy(textAlign = textAlign),
                widthPx,
                StaticLayoutAndroidProseLayoutEngine(breakStrategy)
            )

        override fun countLayoutBuilds(text: Spanned, widthPx: Int): Int = viewerStaticLayoutBuilds(
            text,
            inactiveTableCellParagraphPaint(),
            widthPx,
            breakStrategy
        )
    },
    VIEWER_PARAGRAPH(StaticLayoutAndroidProseLayoutEngine.VIEWER_BREAK_STRATEGY) {
        override fun layout(text: Spanned, widthPx: Int, textAlign: String?): Layout =
            viewerStaticLayout(
                text,
                viewerParagraphPaint().copy(textAlign = textAlign),
                widthPx,
                StaticLayoutAndroidProseLayoutEngine(breakStrategy)
            )

        override fun countLayoutBuilds(text: Spanned, widthPx: Int): Int =
            viewerStaticLayoutBuilds(text, viewerParagraphPaint(), widthPx, breakStrategy)
    };

    abstract fun layout(text: Spanned, widthPx: Int, textAlign: String? = null): Layout

    abstract fun countLayoutBuilds(text: Spanned, widthPx: Int): Int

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
            EditorInlineNodeEdgeSpan(side, edgeWidthPx, edgeWidthPx),
            range.first,
            range.last + 1
        )
    }
    return InlineNodeChip(text, startEdge, nodeTextRange, endEdge)
}

private fun inlineNodeEdgeWidthPx(): Int = (EDGE_WIDTH_DP * testDensity()).roundToInt()

private fun describeInlineNodeLines(
    path: InlineNodeLayoutPath,
    chips: List<InlineNodeChip>,
    widthPx: Int,
    lines: List<IntRange>
): String {
    val text = chips.first().text
    val rendered = lines.joinToString(" | ") { line ->
        val lineText = line.joinToString("") { index ->
            when {
                chips.any { index in it.startEdge } -> START_EDGE_MARKER
                chips.any { index in it.endEdge } -> END_EDGE_MARKER
                else -> text[index].toString()
            }
        }
        "${line.describe()} \"$lineText\""
    }
    val edges = chips.joinToString(" ") {
        "start ${it.startEdge.describe()} end ${it.endEdge.describe()}"
    }
    return "[$path width $widthPx px density ${testDensity()}] $edges lines: $rendered"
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
        val context = describeInlineNodeLines(path, listOf(chip), width, lines)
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
        val context = describeInlineNodeLines(path, listOf(chip), width, lines)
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
        val narrowContext = describeInlineNodeLines(path, listOf(chip), beforeStartWidth, narrow)
        assertTrue(narrowContext, narrow.size > 1)
        assertEquals(narrowContext, chip.startEdge.first, narrow[1].first)

        val afterEndWidth = (
            path.measuredWidth(LEADING_TEXT) + path.measuredWidth(WRAPPING_NODE_TEXT) +
                edgeWidth * 2 + edgeWidth / 2f
            ).toInt()
        val wide = path.lines(chip.text, afterEndWidth)
        val wideContext = describeInlineNodeLines(path, listOf(chip), afterEndWidth, wide)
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
            describeInlineNodeLines(path, listOf(chip), UNBOUNDED_EXTENT_PX, layout.lineRanges())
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
        val context = describeInlineNodeLines(path, listOf(chip), width, lines)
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
                describeInlineNodeLines(
                    path,
                    listOf(chip),
                    UNBOUNDED_EXTENT_PX,
                    layout.lineRanges()
                )
            assertEquals(context, 1, layout.lineCount)
            assertEquals("ascent. $context", plain.getLineAscent(0), layout.getLineAscent(0))
            assertEquals("descent. $context", plain.getLineDescent(0), layout.getLineDescent(0))
        }
    }
}

internal fun assertLeftToRightNodeBoxCoversOnlyItsNode(
    layout: Layout,
    nodeStart: Int,
    nodeEnd: Int,
    precedingTextStart: Int,
    pieces: List<EditorInlineNodeBoxPiece>,
    layoutX: Float,
    context: String
) {
    val text = layout.text as Spanned
    val line = layout.getLineForOffset(nodeStart)
    fun rects(start: Int, end: Int) = selectionRectsForLine(layout, start, end, line, layout.width)
    fun edgeRects(side: EditorInlineNodeEdgeSpan.Side) =
        text.getSpans(nodeStart, nodeEnd, EditorInlineNodeEdgeSpan::class.java)
            .single { it.side == side }
            .let { rects(text.getSpanStart(it), text.getSpanEnd(it)) }
    val preceding = rects(precedingTextStart, nodeStart)
    val startEdgeLeft = layoutX + edgeRects(EditorInlineNodeEdgeSpan.Side.START).minOf { it.left }
    val endEdgeRight = layoutX + edgeRects(EditorInlineNodeEdgeSpan.Side.END).maxOf { it.right }
    val nodeAdvance = rects(nodeStart, nodeEnd).sumOf { it.width().toDouble() }.toFloat()
    val precedingLeft = layoutX + preceding.minOf { it.left }
    val precedingRight = layoutX + preceding.maxOf { it.right }
    val detail = "text before node [$precedingLeft, $precedingRight] start edge left " +
        "$startEdgeLeft end edge right $endEdgeRight node advance $nodeAdvance. $context"

    assertEquals(detail, 1, pieces.size)
    val piece = pieces.single()
    assertFalse(detail, piece.isRightToLeft)
    assertTrue(
        "the box covers none of the text before the node. $detail",
        minOf(piece.bounds.right, precedingRight) - maxOf(piece.bounds.left, precedingLeft) <=
            GEOMETRY_TOLERANCE_PX
    )
    assertEquals(
        "the box spans only its edges and text. $detail",
        nodeAdvance,
        piece.bounds.width(),
        GEOMETRY_TOLERANCE_PX
    )
    assertEquals(
        "the start edge is on the start cap side. $detail",
        startEdgeLeft,
        piece.bounds.left,
        GEOMETRY_TOLERANCE_PX
    )
    assertEquals(
        "the end edge is on the end cap side. $detail",
        endEdgeRight,
        piece.bounds.right,
        GEOMETRY_TOLERANCE_PX
    )
}

private class InlineNodeText(val before: String, val node: String, val after: String)

private class InlineNodeFixture(val name: String, val parts: List<InlineNodeText>) {
    constructor(name: String, before: String, node: String, after: String) :
        this(name, listOf(InlineNodeText(before, node, after)))

    fun chips(edgeWidthPx: Int): List<InlineNodeChip> = inlineNodeParagraph(
        parts.map { inlineNodeChip(it.before, it.node, it.after, edgeWidthPx) }
    )

    fun fullWidth(path: InlineNodeLayoutPath, edgeWidthPx: Int): Float = parts.sumOf {
        (
            path.measuredWidth(it.before) + path.measuredWidth(it.node) +
                path.measuredWidth(it.after) + 2 * edgeWidthPx
            ).toDouble()
    }.toFloat()
}

private val WRAPPING_FIXTURE =
    InlineNodeFixture("wrapping", LEADING_TEXT, WRAPPING_NODE_TEXT, TRAILING_TEXT)
private val UNBREAKABLE_FIXTURE = InlineNodeFixture(
    "unbreakable$UNBREAKABLE_NODE_LENGTH",
    LEADING_TEXT,
    UNBREAKABLE_CHARACTER.repeat(UNBREAKABLE_NODE_LENGTH),
    TRAILING_TEXT
)
private val SHORT_NODE_ALONE_FIXTURE =
    InlineNodeFixture("xyAlone", EMPTY_TEXT, InlineNodeRenderFixture.NODE_TEXT, EMPTY_TEXT)
private val SHORT_NODE_IN_TEXT_FIXTURE =
    InlineNodeFixture(
        "abXYcd",
        InlineNodeRenderFixture.TEXT_BEFORE_NODE,
        InlineNodeRenderFixture.NODE_TEXT,
        InlineNodeRenderFixture.TEXT_AFTER_NODE
    )
private val PARENTHESIZED_FIXTURE =
    InlineNodeFixture("parenthesized", OPENING_PARENTHESIS, WIDE_CHARACTER, CLOSING_PARENTHESIS)
private val STRESS_FIXTURE = InlineNodeFixture(
    "stress",
    listOf(
        InlineNodeText("lorem ipsum ", "consectetur adipiscing", " elit sed "),
        InlineNodeText("do ", "eiusmodtemporincididuntutlabore", " et "),
        InlineNodeText("dolore magna ", "aliqua", " ut enim ad minim veniam")
    )
)
private val SWEEP_FIXTURES = listOf(
    WRAPPING_FIXTURE,
    UNBREAKABLE_FIXTURE,
    SHORT_NODE_ALONE_FIXTURE,
    SHORT_NODE_IN_TEXT_FIXTURE,
    InlineNodeFixture("xAlone", EMPTY_TEXT, UNBREAKABLE_CHARACTER, EMPTY_TEXT),
    InlineNodeFixture("empty", EMPTY_TEXT, EMPTY_TEXT, EMPTY_TEXT),
    PARENTHESIZED_FIXTURE,
    STRESS_FIXTURE
)
private val STRESS_SEPARATION_WIDTHS_PX = mapOf(
    MDPI_DENSITY to listOf(28, 69),
    XXXHDPI_DENSITY to listOf(110, 125, 313)
)

private fun inlineNodeParagraph(chips: List<InlineNodeChip>): List<InlineNodeChip> {
    val text = SpannedString(TextUtils.concat(*chips.map { it.text }.toTypedArray()))
    val offsets = chips.runningFold(0) { offset, chip -> offset + chip.text.length }
    return chips.mapIndexed { index, chip ->
        val offset = offsets[index]
        InlineNodeChip(
            text,
            chip.startEdge.shifted(offset),
            chip.nodeText.shifted(offset),
            chip.endEdge.shifted(offset)
        )
    }
}

private fun sweepLowerBoundPx(path: InlineNodeLayoutPath, edgeWidthPx: Int): Int =
    ceil(2 * edgeWidthPx + path.measuredWidth(WIDE_CHARACTER)).toInt()

private fun separationWindows(
    path: InlineNodeLayoutPath,
    edgeWidthPx: Int
): List<Pair<InlineNodeFixture, List<Int>>> {
    val lowerBound = sweepLowerBoundPx(path, edgeWidthPx)
    fun window(boundSegmentWidth: Float): IntRange =
        maxOf(lowerBound, ceil(boundSegmentWidth).toInt()) until
            ceil(boundSegmentWidth + edgeWidthPx).toInt()
    fun ends(range: IntRange): List<Int> = listOf(range.first, range.last).distinct()
    val shortNodeWindow =
        window(edgeWidthPx + path.measuredWidth(InlineNodeRenderFixture.NODE_TEXT))
    val unbreakableWidth =
        path.measuredWidth(UNBREAKABLE_CHARACTER.repeat(UNBREAKABLE_NODE_LENGTH))
    return listOf(
        WRAPPING_FIXTURE to ends(window(path.measuredWidth(LAST_NODE_WORD))),
        UNBREAKABLE_FIXTURE to ends(window(edgeWidthPx + unbreakableWidth)),
        SHORT_NODE_ALONE_FIXTURE to ends(shortNodeWindow),
        SHORT_NODE_IN_TEXT_FIXTURE to shortNodeWindow.toList(),
        STRESS_FIXTURE to STRESS_SEPARATION_WIDTHS_PX.getValue(testDensity()),
        PARENTHESIZED_FIXTURE to
            (lowerBound until ceil(PARENTHESIZED_FIXTURE.fullWidth(path, edgeWidthPx)).toInt())
                .toList()
    )
}

private fun InlineNodeChip.separations(lines: List<IntRange>): List<String> {
    if (nodeText.isEmpty()) {
        val split = lines.none { it.holds(startEdge) && it.holds(endEdge) }
        return listOfNotNull(EMPTY_NODE_SPLIT.takeIf { split })
    }
    val firstTextLine = lines.firstOrNull { nodeText.first in it }
    val lastTextLine = lines.firstOrNull { nodeText.last in it }
    return listOfNotNull(
        START_SEPARATION.takeIf { firstTextLine?.holds(startEdge) != true },
        END_SEPARATION.takeIf { lastTextLine?.holds(endEdge) != true }
    )
}

private fun Layout.visibleExtent(line: Int): ClosedFloatingPointRange<Float>? {
    val start = getLineStart(line)
    if (getLineVisibleEnd(line) <= start) return null
    val left = getPrimaryHorizontal(start)
    return left..left + getLineMax(line) - getParagraphLeft(line)
}

private fun Layout.overflows(widthPx: Int): List<String> = (0 until lineCount).mapNotNull { line ->
    val extent = visibleExtent(line) ?: return@mapNotNull null
    val outside = extent.start < -GEOMETRY_TOLERANCE_PX ||
        extent.endInclusive > widthPx + GEOMETRY_TOLERANCE_PX
    "line $line overflows $extent".takeIf { outside }
}

private fun Layout.misalignments(widthPx: Int, textAlign: String?): List<String> =
    (0 until lineCount).mapNotNull { line ->
        val extent = visibleExtent(line) ?: return@mapNotNull null
        val misaligned = when (textAlign) {
            TEXT_ALIGN_CENTER ->
                abs(extent.start - (widthPx - extent.endInclusive)) > CENTRE_TOLERANCE_PX

            TEXT_ALIGN_RIGHT -> abs(widthPx - extent.endInclusive) > GEOMETRY_TOLERANCE_PX

            else -> false
        }
        "line $line is not $textAlign aligned $extent".takeIf { misaligned }
    }

private fun inlineNodeLayoutFailure(
    path: InlineNodeLayoutPath,
    chips: List<InlineNodeChip>,
    widthPx: Int,
    textAlign: String? = null
): String? {
    val layout = path.layout(chips.first().text, widthPx, textAlign)
    val lines = layout.lineRanges()
    val problems = chips.flatMap { it.separations(lines) }.distinct() +
        layout.overflows(widthPx) + layout.misalignments(widthPx, textAlign)
    if (problems.isEmpty()) return null
    val alignment = textAlign?.let { " align $it" } ?: EMPTY_TEXT
    return "$problems$alignment ${describeInlineNodeLines(path, chips, widthPx, lines)}"
}

internal fun assertEdgesStayAttachedInsideTheSeparationWindows(paths: List<InlineNodeLayoutPath>) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val failures = mutableListOf<String>()
    for (path in paths) {
        for ((fixture, widths) in separationWindows(path, edgeWidth)) {
            assertTrue(
                "${fixture.name} window is empty on $path at density ${testDensity()}",
                widths.isNotEmpty()
            )
            val chips = fixture.chips(edgeWidth)
            failures += widths.mapNotNull { inlineNodeLayoutFailure(path, chips, it) }
        }
    }
    assertTrue(failures.joinToString("\n"), failures.isEmpty())
}

internal fun assertAlignedParagraphsKeepEdgesAttachedWithoutOverflow(
    paths: List<InlineNodeLayoutPath>
) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val chips = WRAPPING_FIXTURE.chips(edgeWidth)
    val failures = mutableListOf<String>()
    for (path in paths) {
        val widths = separationWindows(path, edgeWidth)
            .first { it.first == WRAPPING_FIXTURE }
            .second
        for (textAlign in listOf(TEXT_ALIGN_CENTER, TEXT_ALIGN_RIGHT, TEXT_ALIGN_JUSTIFY)) {
            failures += widths.mapNotNull { inlineNodeLayoutFailure(path, chips, it, textAlign) }
        }
    }
    assertTrue(failures.joinToString("\n"), failures.isEmpty())
}

internal fun assertEdgesStayAttachedAtEveryWidthAcrossTheSweepFixtures(
    paths: List<InlineNodeLayoutPath>
) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val failures = mutableListOf<String>()
    for (path in paths) {
        val started = System.nanoTime()
        val lowerBound = sweepLowerBoundPx(path, edgeWidth)
        var layouts = 0
        var failing = 0
        val summaries = SWEEP_FIXTURES.map { fixture ->
            val chips = fixture.chips(edgeWidth)
            val upperBound = floor(
                fixture.fullWidth(path, edgeWidth) + SWEEP_EDGE_WIDTHS_ABOVE_FULL_WIDTH * edgeWidth
            ).toInt()
            val widths = lowerBound..upperBound
            val fixtureFailures = widths.mapNotNull { inlineNodeLayoutFailure(path, chips, it) }
            fixtureFailures.forEach { println("[InlineNodeEdgeWrap] failing $it") }
            layouts += widths.count()
            failing += fixtureFailures.size
            failures += fixtureFailures
            "${fixture.name} ${widths.count()}/${fixtureFailures.size}"
        }
        val seconds = (System.nanoTime() - started) / NANOSECONDS_PER_SECOND
        println(
            "[InlineNodeEdgeWrap] sweep $path density ${testDensity()}: $layouts layouts, " +
                "$failing failing, ${"%.2f".format(seconds)} s; layouts/failing per fixture " +
                summaries.joinToString(", ")
        )
    }
    assertTrue(failures.joinToString("\n"), failures.isEmpty())
}

internal fun assertParagraphWithoutEdgeSpansIsBuiltOnceWithItsBreakStrategy(
    paths: List<InlineNodeLayoutPath>
) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val plain = SpannedString(
        STRESS_FIXTURE.parts.joinToString(EMPTY_TEXT) { it.before + it.node + it.after }
    )
    val wrappingChips = WRAPPING_FIXTURE.chips(edgeWidth)
    for (path in paths) {
        val paint = path.layout(plain, UNBOUNDED_EXTENT_PX).paint
        fun referenceLines(breakStrategy: Int, widthPx: Int): List<IntRange> =
            StaticLayout.Builder.obtain(plain, 0, plain.length, TextPaint(paint), widthPx)
                .setBreakStrategy(breakStrategy)
                .build()
                .lineRanges()
        val widestLine = ceil(Layout.getDesiredWidth(plain, paint)).toInt()
        val width = (sweepLowerBoundPx(path, edgeWidth)..widestLine).firstOrNull {
            referenceLines(StaticLayoutAndroidProseLayoutEngine.EDITOR_BREAK_STRATEGY, it) !=
                referenceLines(StaticLayoutAndroidProseLayoutEngine.VIEWER_BREAK_STRATEGY, it)
        }
        val context = "[$path density ${testDensity()} width $width px]"
        assertNotNull("The break strategies must differ at some width. $context", width)
        val lines = path.lines(plain, requireNotNull(width))
        assertEquals(
            "lines must follow the path's break strategy. $context",
            referenceLines(path.breakStrategy, width),
            lines
        )
        assertEquals("layout builds. $context", 1, path.countLayoutBuilds(plain, width))
        val windowWidth = separationWindows(path, edgeWidth)
            .first { it.first == WRAPPING_FIXTURE }
            .second
            .first()
        val separatedBuilds = path.countLayoutBuilds(wrappingChips.first().text, windowWidth)
        assertTrue(
            "A separated edge must be rebuilt, so the count must see more than one build. " +
                "$context window width $windowWidth px builds $separatedBuilds",
            separatedBuilds > 1
        )
    }
}

internal fun assertParagraphWithLeadingMarginBreaksLikeOneWithTheSameTextWidths(
    paths: List<InlineNodeLayoutPath>
) {
    val edgeWidth = inlineNodeEdgeWidthPx()
    val margin = (LEADING_MARGIN_DP * testDensity()).roundToInt()
    val chips = WRAPPING_FIXTURE.chips(edgeWidth)
    fun withLeadingMargin(first: Int, rest: Int): Spanned =
        SpannableString(chips.first().text).apply {
            setSpan(
                LeadingMarginSpan.Standard(first, rest),
                0,
                length,
                Spanned.SPAN_INCLUSIVE_INCLUSIVE
            )
        }
    val indented = withLeadingMargin(2 * margin, margin)
    val reference = withLeadingMargin(margin, 0)
    val failures = mutableListOf<String>()
    for (path in paths) {
        val widths = separationWindows(path, edgeWidth)
            .first { it.first == WRAPPING_FIXTURE }
            .second
        for (width in widths) {
            val expected = path.lines(reference, width)
            val actual = path.lines(indented, width + margin)
            val linesDiffer = "lines differ from the text with the same widths"
            val problems = chips.flatMap { it.separations(actual) } +
                listOfNotNull(linesDiffer.takeIf { actual != expected })
            if (problems.isNotEmpty()) {
                failures += "$problems rest margin $margin px: " +
                    describeInlineNodeLines(path, chips, width + margin, actual) +
                    " expected " + describeInlineNodeLines(path, chips, width, expected)
            }
        }
    }
    assertTrue(failures.joinToString("\n"), failures.isEmpty())
}

internal fun testDensity(): Float =
    RuntimeEnvironment.getApplication().resources.displayMetrics.density

internal fun rootEditor(): EditorEditText =
    EditorEditText(RuntimeEnvironment.getApplication()).apply {
        setBaseStyle(FONT_SIZE_DP * testDensity(), Color.BLACK, Color.WHITE)
    }

internal fun activeTableCellInput(): EditorEditText {
    val root = rootEditor()
    return EditorEditText(root.context).apply {
        isTableCellInput = true
        setPadding(0, 0, 0, 0)
        setBaseStyle(root.baseFontSize, root.baseTextColor, Color.TRANSPARENT)
        applyTheme(root.theme)
    }
}

private fun inactiveTableCellParagraphPaint(): PreparedTextPaint {
    val root = rootEditor()
    val theme = EditorTheme(
        text = EditorTextStyle(
            fontSize = root.baseFontSize / root.fontDensity,
            color = root.baseTextColor
        )
    )
    return PreparedProseTheme.resolve(
        null,
        root.resources.displayMetrics.density,
        fontScale = theme.fontScale,
        editorTheme = theme
    ).paragraph
}

private fun viewerParagraphPaint(): PreparedTextPaint = PreparedProseTheme.resolve(
    null,
    testDensity(),
    editorTheme = EditorTheme(text = EditorTextStyle(fontSize = FONT_SIZE_DP))
).paragraph

private fun EditorEditText.documentLayoutBuilds(text: Spanned, widthPx: Int): Int {
    val measured = measuredLayout(text, widthPx)
    return EditorDocumentLayout(
        measured.text,
        paint,
        measured.width,
        includeFontPadding,
        lineSpacingMultiplier,
        lineSpacingExtra
    ).fragmentLayoutBuildCount
}

private fun viewerStaticLayout(
    text: Spanned,
    paint: PreparedTextPaint,
    widthPx: Int,
    engine: StaticLayoutAndroidProseLayoutEngine
): Layout = engine.staticLayout(
    text,
    paint,
    widthPx,
    holdsInlineNodes = EditorInlineNodeEdgeAttachment.edges(text).isNotEmpty()
)

private fun viewerStaticLayoutBuilds(
    text: Spanned,
    paint: PreparedTextPaint,
    widthPx: Int,
    breakStrategy: Int
): Int {
    val engine = StaticLayoutAndroidProseLayoutEngine(breakStrategy)
    viewerStaticLayout(text, paint, widthPx, engine)
    return engine.staticLayoutsBuilt
}

private fun Spanned.withParagraphAlignment(textAlign: String?): Spanned = if (textAlign == null) {
    this
} else {
    SpannableString(this).apply { applyPhysicalTextAlignment(textAlign) }
}

internal fun EditorEditText.measuredLayout(text: Spanned, widthPx: Int): Layout {
    applyRenderedSpannable(text, usedPatch = false)
    return measuredLayout(widthPx)
}

internal fun EditorEditText.measuredLayout(widthPx: Int): Layout {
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

private fun IntRange.shifted(offset: Int): IntRange = first + offset..last + offset
