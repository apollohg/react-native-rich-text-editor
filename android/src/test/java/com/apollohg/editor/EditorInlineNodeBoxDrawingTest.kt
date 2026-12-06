package com.apollohg.editor

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.text.Layout
import android.text.Spanned
import com.apollohg.editor.InlineNodeRenderFixture.NODE_TEXT
import com.apollohg.editor.InlineNodeRenderFixture.TEXT_AFTER_NODE
import com.apollohg.editor.InlineNodeRenderFixture.TEXT_BEFORE_NODE
import com.apollohg.editor.InlineNodeRenderFixture.hardBreak
import com.apollohg.editor.InlineNodeRenderFixture.inlineNode
import com.apollohg.editor.InlineNodeRenderFixture.paragraph
import com.apollohg.editor.InlineNodeRenderFixture.render
import com.apollohg.editor.InlineNodeRenderFixture.tagBlock
import com.apollohg.editor.InlineNodeRenderFixture.tagTheme
import com.apollohg.editor.InlineNodeRenderFixture.textRun
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.roundToInt
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
internal class EditorInlineNodeBoxDrawingTest {
    private companion object {
        const val LAYOUT_WIDTH_PX = 1_000
        const val GEOMETRY_TOLERANCE_PX = 1f
        const val EDGE_TOLERANCE_PX = 0.5f
        const val CARET_TOLERANCE_PX = 1f
        const val WORD_SEPARATOR = " "
        const val LEADING_TEXT = "ab "
        const val TRAILING_TEXT = " cd"
        const val LATER_LINE_TEXT = "cd"
        const val FIRST_WORD = "xxxx"
        const val SECOND_WORD = "yyyy"
        const val THIRD_WORD = "zzzz"
        const val WRAP_ALLOWANCE = "yy"
        const val SHORT_WORD = "xx"
        const val SHORT_WORD_COUNT = 4
        const val SHORT_WORDS_ON_FIRST_LINE = 2
        const val SHORT_WORD_ALLOWANCE = "x"
        const val GLYPH_NODE_TEXT = "HH"
        const val GLYPH_FONT_SIZE = 40f
        const val ARABIC_BEFORE = "\u0628\u062A "
        const val ARABIC_NODE_TEXT = "\u0633\u064A\u0646"
        const val ARABIC_AFTER = " \u062F\u0631"
        const val ARABIC_LETTERS_BEFORE = "\u0628\u062A"
        const val MIXED_DIRECTION_BEFORE = "$TEXT_BEFORE_NODE$WORD_SEPARATOR$ARABIC_LETTERS_BEFORE"
        const val MIXED_DIRECTION_AFTER = "$WORD_SEPARATOR$TEXT_AFTER_NODE"
        const val LAYOUT_ORIGIN_X_PX = 0f
        const val ARABIC_WRAPPING_NODE_TEXT =
            "$ARABIC_NODE_TEXT$WORD_SEPARATOR$ARABIC_NODE_TEXT$WORD_SEPARATOR$ARABIC_NODE_TEXT"
        const val SECOND_NODE_DOC_POS = 7
        const val HARD_BREAK_DOC_POS = 18
        const val VERTICAL_PADDING_DP = 6f
        const val BOTTOM_ONLY_PADDING_DP = 8f
        const val UNEVEN_TOP_PADDING_DP = 3f
        const val UNEVEN_BOTTOM_PADDING_DP = 5f
        const val HIGH_DENSITY_QUALIFIER = "xxhdpi"
        const val HARD_BREAK_IN_NODE_DOC_POS = 6
        const val START_PADDING_DP = 5f
        const val END_PADDING_DP = 7f
        const val WIDE_EDGE_PADDING_DP = 8f
        const val BOX_COLOR = "#ff0000ff"
        const val THEMED_BOX_COLOR = "#0000ffff"
        const val BACKGROUND_COLOR = Color.WHITE
        const val TEXT_COLOR = Color.BLACK
        const val SELECTION_ALPHA = 128
        const val SLICE_BITMAP_WIDTH = 100
        const val SLICE_BITMAP_HEIGHT = 40
        const val SLICE_LEFT = 10f
        const val SLICE_TOP = 5f
        const val SLICE_RIGHT = 90f
        const val SLICE_BOTTOM = 35f
        const val SLICE_RADIUS = 12f
        const val SLICE_BORDER = 2f
        const val SLICE_BORDER_COLOR = Color.BLUE
        const val SLICE_FILL_COLOR = Color.RED
        const val RTL_SWEEP_STEP_PX = 1
        val VERTICAL_PADDINGS = listOf(
            VerticalPadding(VERTICAL_PADDING_DP, VERTICAL_PADDING_DP),
            VerticalPadding(0f, BOTTOM_ONLY_PADDING_DP),
            VerticalPadding(UNEVEN_TOP_PADDING_DP, UNEVEN_BOTTOM_PADDING_DP)
        )
        val DOCUMENT_LAYOUT_PATHS =
            listOf(InlineNodeLayoutPath.ROOT_EDITOR, InlineNodeLayoutPath.ACTIVE_TABLE_CELL)
    }

    private class VerticalPadding(val topDp: Float, val bottomDp: Float) {
        fun style(): JSONObject =
            JSONObject().put("paddingTop", topDp).put("paddingBottom", bottomDp)

        fun growthPx(): Int =
            (topDp * testDensity()).roundToInt() + (bottomDp * testDensity()).roundToInt()

        override fun toString(): String = "padding top $topDp bottom $bottomDp"
    }

    private class NodeLayout(
        val name: String,
        val layout: Layout,
        val text: Spanned,
        val node: EditorInlineNodeSpan
    ) {
        val start = text.getSpanStart(node)
        val end = text.getSpanEnd(node)
        val nodeTextStart = start + START_EDGE.length
        val endEdgeStart = end - END_EDGE.length
        val pieces: List<EditorInlineNodeBoxPiece> =
            EditorInlineNodeBoxDrawing.pieces(layout, start, end, node.style.box, node.density)
        val edgeWidthPx: Float = node.style.box.inset.left * node.density

        fun line(offset: Int): Int = layout.getLineForOffset(offset)

        fun describe(): String {
            val lines = (0 until layout.lineCount).joinToString(" | ") {
                "[${layout.getLineStart(it)}, ${layout.getLineEnd(it)}) " +
                    "top ${layout.getLineTop(it)} bottom ${layout.getLineBottom(it)}"
            }
            return "[$name width ${layout.width}] node [$start, $end) lines $lines pieces $pieces"
        }
    }

    private fun Spanned.nodes(): List<EditorInlineNodeSpan> =
        getSpans(0, length, EditorInlineNodeSpan::class.java).sortedBy { getSpanStart(it) }

    private fun nodeLayout(
        path: InlineNodeLayoutPath,
        text: Spanned,
        widthPx: Int,
        index: Int = 0
    ): NodeLayout = NodeLayout(path.name, path.layout(text, widthPx), text, text.nodes()[index])

    private fun wrapWidth(
        path: InlineNodeLayoutPath,
        text: Spanned,
        wrapAt: Int,
        allowance: String
    ): Int {
        val layout = path.layout(text, LAYOUT_WIDTH_PX)
        return ceil(
            layout.getPrimaryHorizontal(wrapAt) + Layout.getDesiredWidth(allowance, layout.paint)
        ).toInt()
    }

    private fun px(dp: Float): Float = dp * testDensity()

    private fun Int.colorName(): String = "#%08x".format(this)

    private fun boxTheme(extra: JSONObject = JSONObject()): JSONObject = extra
        .put("backgroundColor", BOX_COLOR)
        .put("paddingLeft", WIDE_EDGE_PADDING_DP)
        .put("paddingRight", WIDE_EDGE_PADDING_DP)

    private fun draw(
        layout: EditorDocumentLayout,
        selection: IntRange? = null,
        selectionPaint: Paint? = null
    ): Bitmap = Bitmap.createBitmap(
        layout.width,
        layout.height,
        Bitmap.Config.ARGB_8888
    ).apply {
        eraseColor(BACKGROUND_COLOR)
        layout.drawWithSelection(
            Canvas(this),
            selection?.first ?: 0,
            selection?.let { it.last + 1 } ?: 0,
            selectionPaint
        )
    }

    private fun Bitmap.colorAt(x: Float, y: Float): Int = getPixel(x.toInt(), y.toInt())

    private fun NodeLayout.edgeProbe(piece: EditorInlineNodeBoxPiece): Pair<Float, Float> =
        piece.bounds.left + edgeWidthPx / 2 to piece.bounds.centerY()

    private fun twoLineNodeText(): Spanned = render(
        paragraph(
            textRun(LEADING_TEXT),
            *inlineNode(textRun(FIRST_WORD + WORD_SEPARATOR + SECOND_WORD)),
            textRun(TRAILING_TEXT)
        )
    )

    private fun threeLineNodeText(theme: EditorTheme? = null): Spanned = render(
        paragraph(
            *inlineNode(
                textRun(
                    listOf(FIRST_WORD, SECOND_WORD, THIRD_WORD).joinToString(WORD_SEPARATOR)
                )
            ),
            hardBreak(HARD_BREAK_DOC_POS),
            textRun(LATER_LINE_TEXT)
        ),
        theme
    )

    private fun threeLineWidth(path: InlineNodeLayoutPath): Int {
        val text = threeLineNodeText()
        val wrapAt = text.nodeTextStart() + FIRST_WORD.length + WORD_SEPARATOR.length
        return wrapWidth(path, text, wrapAt, WRAP_ALLOWANCE)
    }

    private fun Spanned.nodeTextStart(): Int = getSpanStart(nodes().first()) + START_EDGE.length

    @Test
    fun `single line node has one piece with both caps`() {
        val text = render(tagBlock())
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val node = nodeLayout(path, text, LAYOUT_WIDTH_PX)
            val context = node.describe()
            val piece = node.pieces.singleOrNull()

            assertNotNull(context, piece)
            requireNotNull(piece)
            assertTrue(context, piece.hasStartCap && piece.hasEndCap)
            assertFalse(context, piece.isRightToLeft)
            assertEquals(
                "piece starts at the start edge origin. $context",
                node.layout.getPrimaryHorizontal(node.start),
                piece.bounds.left,
                GEOMETRY_TOLERANCE_PX
            )
            assertEquals(
                "piece ends at the end edge's max x. $context",
                node.layout.getPrimaryHorizontal(node.end),
                piece.bounds.right,
                GEOMETRY_TOLERANCE_PX
            )
        }
    }

    @Test
    fun `two line node has a start cap then an end cap`() {
        val text = twoLineNodeText()
        val lastFirstLineGlyphEnd = text.nodeTextStart() + FIRST_WORD.length
        val wrapAt = lastFirstLineGlyphEnd + WORD_SEPARATOR.length
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val node = nodeLayout(path, text, wrapWidth(path, text, wrapAt, WRAP_ALLOWANCE))
            val context = node.describe()

            assertEquals(
                "the node wraps after its first word. $context",
                wrapAt,
                node.layout.getLineStart(1)
            )
            assertEquals(
                context,
                listOf(true to false, false to true),
                node.pieces.map { it.hasStartCap to it.hasEndCap }
            )
            assertEquals(
                "the first piece ends at the last node glyph on line 1. $context",
                node.layout.getPrimaryHorizontal(lastFirstLineGlyphEnd),
                node.pieces[0].bounds.right,
                GEOMETRY_TOLERANCE_PX
            )
            assertEquals(
                "the second piece starts at the line's first glyph. $context",
                node.layout.getPrimaryHorizontal(node.layout.getLineStart(1)),
                node.pieces[1].bounds.left,
                GEOMETRY_TOLERANCE_PX
            )
        }
    }

    @Test
    fun `three line node middle piece has no caps`() {
        val text = threeLineNodeText()
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val node = nodeLayout(path, text, threeLineWidth(path))
            val context = node.describe()

            assertEquals(
                "the node occupies three lines. $context",
                2,
                node.line(node.end - 1) - node.line(node.start)
            )
            assertEquals(
                context,
                listOf(true to false, false to false, false to true),
                node.pieces.map { it.hasStartCap to it.hasEndCap }
            )
        }
    }

    @Test
    fun `right to left node puts the start cap on the right`() {
        val text = render(
            paragraph(
                textRun(ARABIC_BEFORE),
                *inlineNode(textRun(ARABIC_NODE_TEXT)),
                textRun(ARABIC_AFTER)
            )
        )
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val node = nodeLayout(path, text, LAYOUT_WIDTH_PX)
            val context = node.describe()
            val piece = node.pieces.single()

            assertEquals(context, Layout.DIR_RIGHT_TO_LEFT, node.layout.getParagraphDirection(0))
            assertTrue(context, piece.isRightToLeft)
            assertTrue(context, piece.hasStartCap && piece.hasEndCap)
            assertEquals(
                "the start edge is at the piece's max x. $context",
                node.layout.getPrimaryHorizontal(node.start),
                piece.bounds.right,
                GEOMETRY_TOLERANCE_PX
            )
            assertEquals(
                "the end edge is at the piece's min x. $context",
                node.layout.getPrimaryHorizontal(node.end),
                piece.bounds.left,
                GEOMETRY_TOLERANCE_PX
            )
        }
    }

    @Test
    fun `mixed direction node box covers only the node`() {
        val text = render(
            paragraph(
                textRun(MIXED_DIRECTION_BEFORE),
                *inlineNode(textRun(ARABIC_NODE_TEXT)),
                textRun(MIXED_DIRECTION_AFTER)
            )
        )
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val node = nodeLayout(path, text, LAYOUT_WIDTH_PX)

            assertLeftToRightNodeBoxCoversOnlyItsNode(
                node.layout,
                node.start,
                node.end,
                node.start - ARABIC_LETTERS_BEFORE.length,
                node.pieces,
                LAYOUT_ORIGIN_X_PX,
                node.describe()
            )
        }
    }

    @Test
    fun `start and end edges reserve the inset on their side of the text direction`() {
        val theme = tagTheme(
            JSONObject().put("paddingLeft", START_PADDING_DP).put("paddingRight", END_PADDING_DP)
        )
        val leftInset = px(START_PADDING_DP).roundToInt().toFloat()
        val rightInset = px(END_PADDING_DP).roundToInt().toFloat()
        val cases = listOf(
            Triple("left to right", render(tagBlock(), theme), leftInset to rightInset),
            Triple(
                "right to left",
                render(
                    paragraph(
                        textRun(ARABIC_BEFORE),
                        *inlineNode(textRun(ARABIC_NODE_TEXT)),
                        textRun(ARABIC_AFTER)
                    ),
                    theme
                ),
                rightInset to leftInset
            )
        )
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            for ((name, text, expected) in cases) {
                val node = nodeLayout(path, text, LAYOUT_WIDTH_PX)
                val context = "$name ${node.describe()}"
                val startAdvance = abs(
                    node.layout.getPrimaryHorizontal(node.nodeTextStart) -
                        node.layout.getPrimaryHorizontal(node.start)
                )
                val endAdvance = abs(
                    node.layout.getPrimaryHorizontal(node.end) -
                        node.layout.getPrimaryHorizontal(node.endEdgeStart)
                )

                assertEquals(
                    "start edge advance. $context",
                    expected.first,
                    startAdvance,
                    EDGE_TOLERANCE_PX
                )
                assertEquals(
                    "end edge advance. $context",
                    expected.second,
                    endAdvance,
                    EDGE_TOLERANCE_PX
                )
                assertEquals(
                    "the piece spans both edges and the node text. $context",
                    abs(
                        node.layout.getPrimaryHorizontal(node.end) -
                            node.layout.getPrimaryHorizontal(node.start)
                    ),
                    node.pieces.single().bounds.width(),
                    GEOMETRY_TOLERANCE_PX
                )
            }
        }
    }

    @Test
    fun `right to left edges with uneven insets stay attached at every wrap width`() {
        val theme = tagTheme(
            JSONObject().put("paddingLeft", START_PADDING_DP).put("paddingRight", END_PADDING_DP)
        )
        val text = render(
            paragraph(
                textRun(ARABIC_BEFORE),
                *inlineNode(textRun(ARABIC_WRAPPING_NODE_TEXT)),
                textRun(ARABIC_AFTER)
            ),
            theme
        )
        val failures = mutableListOf<String>()
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val full = nodeLayout(path, text, LAYOUT_WIDTH_PX)
            val fullWidth = ceil(full.layout.getLineWidth(0)).toInt()
            val narrowest = ceil(
                Layout.getDesiredWidth(ARABIC_NODE_TEXT, full.layout.paint) + px(END_PADDING_DP)
            ).toInt()
            for (width in narrowest..fullWidth step RTL_SWEEP_STEP_PX) {
                val node = nodeLayout(path, text, width)
                val startAttached = node.line(node.start) == node.line(node.nodeTextStart)
                val endAttached = node.line(node.endEdgeStart - 1) == node.line(node.end - 1)
                if (!startAttached || !endAttached) {
                    failures +=
                        "width $width start $startAttached end $endAttached ${node.describe()}"
                }
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    @Config(qualifiers = HIGH_DENSITY_QUALIFIER)
    fun `vertical padding grows every line the node occupies and keeps the box inside it`() {
        for (padding in VERTICAL_PADDINGS) {
            for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
                val width = threeLineWidth(path)
                val padded = nodeLayout(path, threeLineNodeText(tagTheme(padding.style())), width)
                val plain = nodeLayout(path, threeLineNodeText(), width)
                val context = "$padding padded ${padded.describe()} plain ${plain.describe()}"
                val nodeLines = padded.line(padded.start)..padded.line(padded.end - 1)

                assertEquals(context, plain.layout.lineCount, padded.layout.lineCount)
                assertEquals("the node occupies three lines. $context", 3, nodeLines.count())
                assertEquals(context, 3, padded.pieces.size)
                nodeLines.zip(padded.pieces).forEach { (line, piece) ->
                    assertEquals(
                        "line $line grows by the vertical padding. $context",
                        plain.layout.lineHeight(line) + padding.growthPx(),
                        padded.layout.lineHeight(line)
                    )
                    assertTrue(
                        "line $line holds its piece $piece. $context",
                        piece.bounds.top >= padded.layout.getLineTop(line) &&
                            piece.bounds.bottom <= padded.layout.getLineBottom(line)
                    )
                }
                val laterLine = padded.layout.lineCount - 1
                assertTrue(context, laterLine > nodeLines.last)
                assertEquals(
                    "a later line without the node is unchanged. $context",
                    plain.layout.lineHeight(laterLine),
                    padded.layout.lineHeight(laterLine)
                )
                padded.pieces.zip(plain.pieces).forEachIndexed { index, (grown, unpadded) ->
                    assertEquals(
                        "piece $index grows by the vertical padding. $context",
                        unpadded.bounds.height() + padding.growthPx(),
                        grown.bounds.height(),
                        GEOMETRY_TOLERANCE_PX
                    )
                }
            }
        }
    }

    private fun Layout.lineHeight(line: Int): Int = getLineBottom(line) - getLineTop(line)

    @Test
    fun `back to back nodes draw two boxes`() {
        val text = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(textRun(NODE_TEXT)),
                *inlineNode(
                    textRun(NODE_TEXT),
                    docPos = SECOND_NODE_DOC_POS
                ),
                textRun(TEXT_AFTER_NODE)
            )
        )
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val first = nodeLayout(path, text, LAYOUT_WIDTH_PX, index = 0)
            val second = nodeLayout(path, text, LAYOUT_WIDTH_PX, index = 1)
            val context = "${first.describe()} second ${second.pieces}"
            val left = first.pieces.single().bounds
            val right = second.pieces.single().bounds

            assertFalse(context, RectF.intersects(left, right))
            assertEquals(
                "the boxes meet where the nodes meet. $context",
                left.right,
                right.left,
                GEOMETRY_TOLERANCE_PX
            )
        }
    }

    @Test
    fun `selection tint shows over the box and under the text`() {
        val theme = tagTheme(boxTheme(JSONObject().put("fontSize", GLYPH_FONT_SIZE)))
        val text = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(textRun(GLYPH_NODE_TEXT)),
                textRun(TEXT_AFTER_NODE)
            ),
            theme
        )
        val selectionPaint = Paint().apply { color = Color.argb(SELECTION_ALPHA, 0, 0, 255) }
        for (path in DOCUMENT_LAYOUT_PATHS) {
            val node = nodeLayout(path, text, LAYOUT_WIDTH_PX)
            val layout = node.layout as EditorDocumentLayout
            val context = node.describe()
            val piece = node.pieces.single()
            val unselected = draw(layout)
            val selected = draw(layout, node.start until node.end, selectionPaint)
            val (boxX, boxY) = node.edgeProbe(piece)

            assertEquals(
                "the box paints its colour. $context",
                Color.RED.colorName(),
                unselected.colorAt(boxX, boxY).colorName()
            )
            val tinted = selected.colorAt(boxX, boxY)
            assertNotEquals("the tint covers the box. $context", Color.RED, tinted)
            assertNotEquals("the box stays under the tint. $context", BACKGROUND_COLOR, tinted)
            val glyphLeft = layout.getPrimaryHorizontal(node.nodeTextStart).toInt()
            val glyphRight = layout.getPrimaryHorizontal(node.endEdgeStart).toInt()
            val glyph = (piece.bounds.top.toInt() until piece.bounds.bottom.toInt()).asSequence()
                .flatMap { y -> (glyphLeft until glyphRight).asSequence().map { x -> x to y } }
                .firstOrNull { (x, y) -> unselected.getPixel(x, y) == TEXT_COLOR }

            assertNotNull("a solid glyph pixel exists in the node text. $context", glyph)
            requireNotNull(glyph)
            assertEquals(
                "glyph pixel ${glyph.first},${glyph.second} keeps the text colour. $context",
                TEXT_COLOR.colorName(),
                selected.getPixel(glyph.first, glyph.second).colorName()
            )
        }
    }

    private class ThemeChange(
        val name: String,
        val editor: EditorEditText,
        val retheme: () -> Layout
    )

    @Test
    fun `box redraws when only the theme changes`() {
        val red = tagTheme(boxTheme())
        val blue = tagTheme(boxTheme().put("backgroundColor", THEMED_BOX_COLOR))
        val root = rootEditor().apply {
            applyTheme(red)
            applyRenderJSON(tagBlock().toString())
        }
        val cell = activeTableCellInput().apply {
            applyRenderedSpannable(render(tagBlock(), red), usedPatch = false)
        }
        val changes = listOf(
            ThemeChange("root editor", root) {
                root.applyTheme(blue)
                root.measuredLayout(LAYOUT_WIDTH_PX)
            },
            ThemeChange("active table cell", cell) {
                cell.applyTheme(blue)
                cell.measuredLayout(render(tagBlock(), blue), LAYOUT_WIDTH_PX)
            }
        )
        for (change in changes) {
            val before = change.editor.measuredLayout(LAYOUT_WIDTH_PX) as EditorDocumentLayout
            val textBefore = change.editor.text.toString()
            val node =
                NodeLayout(
                    change.name,
                    before,
                    before.text as Spanned,
                    (before.text as Spanned).nodes().single()
                )
            val (x, y) = node.edgeProbe(node.pieces.single())
            assertEquals(
                "draws the first theme. ${node.describe()}",
                Color.RED.colorName(),
                draw(before).colorAt(x, y).colorName()
            )

            val after = change.retheme() as EditorDocumentLayout

            assertEquals(
                "${change.name} text is unchanged",
                textBefore,
                change.editor.text.toString()
            )
            assertEquals(
                "${change.name} draws the new theme colour",
                Color.BLUE.colorName(),
                draw(after).colorAt(x, y).colorName()
            )
        }
    }

    @Test
    fun `editing before a wrapped node redraws every piece`() {
        val theme = tagTheme(JSONObject().put("backgroundColor", BOX_COLOR))
        fun nodeText(prefix: String): Spanned = render(
            paragraph(
                textRun(prefix + LEADING_TEXT),
                *inlineNode(
                    textRun(
                        List(SHORT_WORD_COUNT) {
                            SHORT_WORD
                        }.joinToString(WORD_SEPARATOR)
                    )
                )
            ),
            theme
        )
        val original = nodeText("")
        val edited = nodeText(SHORT_WORD + WORD_SEPARATOR)
        val originalWrap = original.nodeTextStart() +
            SHORT_WORDS_ON_FIRST_LINE * (SHORT_WORD.length + WORD_SEPARATOR.length)
        val editedWrap = edited.nodeTextStart() +
            (SHORT_WORDS_ON_FIRST_LINE - 1) * (SHORT_WORD.length + WORD_SEPARATOR.length)
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val width = wrapWidth(path, original, originalWrap, SHORT_WORD_ALLOWANCE)
            val editor = when (path) {
                InlineNodeLayoutPath.ROOT_EDITOR -> rootEditor()
                InlineNodeLayoutPath.ACTIVE_TABLE_CELL -> activeTableCellInput()
                else -> null
            }
            fun laidOut(text: Spanned): NodeLayout = editor?.let {
                NodeLayout(path.name, it.measuredLayout(text, width), text, text.nodes().single())
            } ?: nodeLayout(path, text, width)
            val before = laidOut(original)
            editor?.let { shadowOf(it).clearWasInvalidated() }
            val after = laidOut(edited)
            val fresh = nodeLayout(path, edited, width)
            val context = "before ${before.describe()} after ${after.describe()}"

            assertEquals(
                "the original wraps after two words. $context",
                originalWrap,
                before.layout.getLineStart(1)
            )
            assertEquals(
                "the edit moves the wrap point. $context",
                editedWrap,
                after.layout.getLineStart(1)
            )
            assertEquals(context, 2, before.pieces.size)
            assertEquals(
                "pieces are recomputed from the node's full range. $context",
                fresh.pieces,
                after.pieces
            )
            assertNotEquals(context, before.pieces, after.pieces)
            val layout = after.layout as? EditorDocumentLayout ?: continue
            assertTrue(
                "the edit invalidates the view. $context",
                shadowOf(requireNotNull(editor)).wasInvalidated()
            )
            val bitmap = draw(layout)
            for (piece in after.pieces) {
                assertEquals(
                    "piece $piece is drawn. $context",
                    Color.RED.colorName(),
                    bitmap.colorAt(
                        piece.bounds.centerX(),
                        piece.bounds.top + GEOMETRY_TOLERANCE_PX
                    ).colorName()
                )
            }
            val stale = before.pieces.first().bounds.let {
                it.left + GEOMETRY_TOLERANCE_PX to it.top + GEOMETRY_TOLERANCE_PX
            }
            assertTrue(
                "the stale probe lies outside the new pieces. $context",
                after.pieces.none { it.bounds.contains(stale.first, stale.second) }
            )
            assertEquals(
                "the stale first piece is not drawn. $context",
                BACKGROUND_COLOR.colorName(),
                bitmap.colorAt(stale.first, stale.second).colorName()
            )
        }
    }

    @Test
    @Config(qualifiers = HIGH_DENSITY_QUALIFIER)
    fun `caret beside a padded node keeps font height`() {
        for (padding in VERTICAL_PADDINGS) {
            assertCaretKeepsFontHeight(padding)
        }
    }

    private fun assertCaretKeepsFontHeight(padding: VerticalPadding) {
        val theme = tagTheme(padding.style())
        val withNode = render(tagBlock(), theme)
        val withoutNode = render(
            paragraph(textRun(TEXT_BEFORE_NODE + TEXT_AFTER_NODE)),
            theme
        )
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val node = nodeLayout(path, withNode, LAYOUT_WIDTH_PX)
            val plain = path.layout(withoutNode, LAYOUT_WIDTH_PX)
            val caret = CaretGeometry.verticalBounds(node.layout, node.end, node.layout.paint)
            val plainCaret =
                CaretGeometry.verticalBounds(plain, TEXT_BEFORE_NODE.length, plain.paint)
            val context = "$padding caret $caret plain $plainCaret ${node.describe()}"

            assertTrue(
                "the padded node grows its line. $context",
                node.layout.lineHeight(0) > plain.lineHeight(0)
            )
            assertEquals(
                context,
                plainCaret.bottom - plainCaret.top,
                caret.bottom - caret.top,
                CARET_TOLERANCE_PX
            )
            assertEquals(
                "the caret stays on the baseline. $context",
                plainCaret.bottom - plain.getLineBaseline(0),
                caret.bottom - node.layout.getLineBaseline(0),
                CARET_TOLERANCE_PX
            )
        }
    }

    @Test
    fun `pieces drawn per paragraph match the pieces of the node's full range`() {
        val hardBreakInNode = render(
            paragraph(
                textRun(LEADING_TEXT),
                *inlineNode(
                    textRun(FIRST_WORD),
                    hardBreak(HARD_BREAK_IN_NODE_DOC_POS),
                    textRun(SECOND_WORD)
                ),
                textRun(TRAILING_TEXT)
            ),
            tagTheme(VERTICAL_PADDINGS.last().style())
        )
        for (path in DOCUMENT_LAYOUT_PATHS) {
            val cases = listOf(
                nodeLayout(path, hardBreakInNode, LAYOUT_WIDTH_PX),
                nodeLayout(path, threeLineNodeText(), threeLineWidth(path)),
                twoLineNodeText().let { text ->
                    val wrapAt = text.nodeTextStart() + FIRST_WORD.length + WORD_SEPARATOR.length
                    nodeLayout(path, text, wrapWidth(path, text, wrapAt, WRAP_ALLOWANCE))
                }
            )
            for (node in cases) {
                val drawn = (node.layout as EditorDocumentLayout).drawnInlineNodePiecesForTesting
                val context = "drawn $drawn ${node.describe()}"

                assertEquals(
                    context,
                    node.pieces.map { Triple(it.hasStartCap, it.hasEndCap, it.isRightToLeft) },
                    drawn.map { Triple(it.hasStartCap, it.hasEndCap, it.isRightToLeft) }
                )
                node.pieces.zip(drawn).forEach { (expected, actual) ->
                    listOf(
                        expected.bounds.left to actual.bounds.left,
                        expected.bounds.top to actual.bounds.top,
                        expected.bounds.right to actual.bounds.right,
                        expected.bounds.bottom to actual.bounds.bottom
                    ).forEach { (want, got) ->
                        assertEquals(context, want, got, GEOMETRY_TOLERANCE_PX)
                    }
                }
            }
            assertEquals(
                "the hard break splits the node into a start piece and an end piece",
                listOf(true to false, false to true),
                cases.first().pieces.map { it.hasStartCap to it.hasEndCap }
            )
        }
    }

    @Test
    fun `sliced box rounds and borders only its capped sides`() {
        val box = EditorBoxStyle(
            backgroundColor = SLICE_FILL_COLOR,
            border = EditorEdges(SLICE_BORDER, SLICE_BORDER, SLICE_BORDER, SLICE_BORDER),
            borderColors = List(4) { SLICE_BORDER_COLOR },
            corners = EditorCorners(SLICE_RADIUS, SLICE_RADIUS, SLICE_RADIUS, SLICE_RADIUS)
        )
        val bounds = RectF(SLICE_LEFT, SLICE_TOP, SLICE_RIGHT, SLICE_BOTTOM)
        val left = SLICE_LEFT
        val right = SLICE_RIGHT - 1
        val middle = (SLICE_TOP + SLICE_BOTTOM) / 2
        data class Case(
            val name: String,
            val startCap: Boolean,
            val endCap: Boolean,
            val rtl: Boolean,
            val capOnLeft: Boolean
        )
        val cases = listOf(
            Case(
                "left-to-right start",
                startCap = true,
                endCap = false,
                rtl = false,
                capOnLeft = true
            ),
            Case(
                "left-to-right end",
                startCap = false,
                endCap = true,
                rtl = false,
                capOnLeft = false
            ),
            Case(
                "right-to-left start",
                startCap = true,
                endCap = false,
                rtl = true,
                capOnLeft = false
            ),
            Case("right-to-left end", startCap = false, endCap = true, rtl = true, capOnLeft = true)
        )
        for (case in cases) {
            val bitmap = Bitmap.createBitmap(
                SLICE_BITMAP_WIDTH,
                SLICE_BITMAP_HEIGHT,
                Bitmap.Config.ARGB_8888
            )
            bitmap.eraseColor(BACKGROUND_COLOR)
            EditorBoxDrawing.drawSliced(
                Canvas(bitmap),
                bounds,
                box,
                case.startCap,
                case.endCap,
                case.rtl
            )
            val capX = if (case.capOnLeft) left else right
            val flushX = if (case.capOnLeft) right else left
            val expected = listOf(
                "capped corner is rounded" to BACKGROUND_COLOR,
                "flush corner is square" to SLICE_BORDER_COLOR,
                "capped side has a border" to SLICE_BORDER_COLOR,
                "flush side has no border" to SLICE_FILL_COLOR
            )
            val actual = listOf(
                bitmap.colorAt(capX, SLICE_TOP),
                bitmap.colorAt(flushX, SLICE_TOP),
                bitmap.colorAt(capX, middle),
                bitmap.colorAt(flushX, middle)
            )
            expected.zip(actual).forEach { (want, got) ->
                assertEquals(
                    "${case.name}: ${want.first}",
                    want.second.colorName(),
                    got.colorName()
                )
            }
        }
    }
}
