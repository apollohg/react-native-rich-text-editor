package com.apollohg.editor

import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextPaint
import android.text.style.BackgroundColorSpan
import com.apollohg.editor.InlineNodeRenderFixture.HARD_BREAK
import com.apollohg.editor.InlineNodeRenderFixture.NODE_TEXT
import com.apollohg.editor.InlineNodeRenderFixture.PARAGRAPH
import com.apollohg.editor.InlineNodeRenderFixture.TAG_ATTRS_JSON
import com.apollohg.editor.InlineNodeRenderFixture.TAG_DOC_POS
import com.apollohg.editor.InlineNodeRenderFixture.TAG_NODE_TYPE
import com.apollohg.editor.InlineNodeRenderFixture.TEXT_AFTER_NODE
import com.apollohg.editor.InlineNodeRenderFixture.TEXT_BEFORE_NODE
import com.apollohg.editor.InlineNodeRenderFixture.blockEnd
import com.apollohg.editor.InlineNodeRenderFixture.blockStart
import com.apollohg.editor.InlineNodeRenderFixture.hardBreak
import com.apollohg.editor.InlineNodeRenderFixture.inlineNode
import com.apollohg.editor.InlineNodeRenderFixture.inlineNodeEnd
import com.apollohg.editor.InlineNodeRenderFixture.inlineNodeStart
import com.apollohg.editor.InlineNodeRenderFixture.paragraph
import com.apollohg.editor.InlineNodeRenderFixture.render
import com.apollohg.editor.InlineNodeRenderFixture.tagBlock
import com.apollohg.editor.InlineNodeRenderFixture.tagTheme
import com.apollohg.editor.InlineNodeRenderFixture.textRun
import com.apollohg.editor.InlineNodeRenderFixture.themeJson
import com.apollohg.editor.tables.inputElements
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import uniffi.editor_core.FfiViewerElement

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
internal class RenderBridgeInlineNodeTest {
    private companion object {
        const val OTHER_NODE_TYPE = "badge"
        const val NODE_TEXT_COLOR = "#112233ff"
        const val NODE_BACKGROUND_COLOR = "#dcefffff"
        const val MARK_COLOR = "#00ff00ff"
        const val DEFAULT_NODE_BACKGROUND = 0x1F787880
        const val DEFAULT_NODE_RADIUS = 6f
        const val DEFAULT_NODE_EDGE_WIDTH = 4f
        const val THEMED_RADIUS = 9f
        const val START_PADDING = 5f
        const val END_PADDING = 7f
        const val BORDER_WIDTH = 2f
        const val PADDING_TOP = 3f
        const val PADDING_BOTTOM = 5f
        const val HORIZONTAL_ONLY_PADDING = 2f
        const val BORDER_SIDES = 2
        const val CELL_DOC_START = 10
        const val RETAINED_FIRST_PARAGRAPH = "Alpha"
        const val RETAINED_GROWTH = "!"
        const val RETAINED_NODE_DOC_POS = 10
        const val SECOND_NODE_DOC_POS = 7
        const val HARD_BREAK_DOC_POS = 5
        const val NO_BREAK_SPACE = " "
        const val TYPED_TEXT = "Z"
        const val LAYOUT_WIDTH_PX = 2_000
        const val BOLD_MARK = "bold"
        const val TEXT_STYLE_MARK_TYPE = "textStyle"
        const val CORNER_COUNT = 4
        const val MENTION_NODE_TYPE = "mention"
        const val EMPTY_ATTRS_JSON = "{}"
        const val EMPTY_LABEL = ""
        const val CELL_NODE_END_INDEX = 4
    }

    private val density: Float
        get() = RuntimeEnvironment.getApplication().resources.displayMetrics.density

    private val nodeTextOffset = TEXT_BEFORE_NODE.length + START_EDGE.length
    private val endEdgeOffset = nodeTextOffset + NODE_TEXT.length
    private val nodeLength = START_EDGE.length + NODE_TEXT.length + END_EDGE.length

    private fun borders(width: Float): JSONObject = JSONObject()
        .put("borderTopWidth", width)
        .put("borderRightWidth", width)
        .put("borderBottomWidth", width)
        .put("borderLeftWidth", width)

    private fun px(dp: Float): Int = (dp * density).roundToInt()

    private inline fun <reified T> Spanned.sortedSpans(): List<T> =
        getSpans(0, length, T::class.java).sortedBy { getSpanStart(it) }

    private fun Spanned.range(span: Any): IntRange = getSpanStart(span) until getSpanEnd(span)

    private inline fun <reified T> Spanned.spansCovering(offset: Int): List<T> =
        getSpans(0, length, T::class.java).filter {
            getSpanStart(it) <= offset && getSpanEnd(it) > offset
        }

    private fun Spanned.describe(): String = buildString {
        append(toString().map { "\\u%04x".format(it.code) }.joinToString(""))
        getSpans(0, length, Any::class.java).sortedBy { getSpanStart(it) }.forEach {
            append("\n  ${it.javaClass.simpleName} [${getSpanStart(it)}, ${getSpanEnd(it)})")
        }
    }

    private fun Spanned.nodeTextStyle(offset: Int): EditorResolvedTextSpan =
        spansCovering<EditorResolvedTextSpan>(offset).singleOrNull()
            ?: throw AssertionError("one resolved text span at $offset in ${describe()}")

    @Test
    fun `inline node inserts exactly the engine text`() {
        val rendered = render(tagBlock())

        assertEquals(
            TEXT_BEFORE_NODE + START_EDGE + NODE_TEXT + END_EDGE + TEXT_AFTER_NODE,
            rendered.toString()
        )
    }

    @Test
    fun `inline node edges carry padding plus border width`() {
        val theme = tagTheme(
            borders(BORDER_WIDTH)
                .put("paddingLeft", START_PADDING)
                .put("paddingRight", END_PADDING)
        )
        val rendered = render(tagBlock(), theme)
        val edges = rendered.sortedSpans<EditorInlineNodeEdgeSpan>()

        assertEquals(rendered.describe(), 2, edges.size)
        assertEquals(EditorInlineNodeEdgeSpan.Side.START, edges[0].side)
        assertEquals(
            "left-to-right start and end edges reserve the left and right insets",
            listOf(px(START_PADDING + BORDER_WIDTH), px(END_PADDING + BORDER_WIDTH)),
            edges.map { it.widthPx(isRightToLeft = false) }
        )
        assertEquals(
            "right-to-left start and end edges reserve the right and left insets",
            listOf(px(END_PADDING + BORDER_WIDTH), px(START_PADDING + BORDER_WIDTH)),
            edges.map { it.widthPx(isRightToLeft = true) }
        )
        assertTrue(
            "start edge span lies in the start edge: ${rendered.describe()}",
            rendered.range(edges[0]).first >= TEXT_BEFORE_NODE.length &&
                rendered.range(edges[0]).last < nodeTextOffset
        )
        assertEquals(EditorInlineNodeEdgeSpan.Side.END, edges[1].side)
        assertTrue(
            "end edge span lies in the end edge: ${rendered.describe()}",
            rendered.range(edges[1]).first >= endEdgeOffset &&
                rendered.range(edges[1]).last < endEdgeOffset + END_EDGE.length
        )
        val node = rendered.sortedSpans<EditorInlineNodeSpan>().single()
        assertEquals(
            TEXT_BEFORE_NODE.length until TEXT_BEFORE_NODE.length + nodeLength,
            rendered.range(node)
        )
        assertEquals(Spanned.SPAN_EXCLUSIVE_EXCLUSIVE, rendered.getSpanFlags(node))
        assertEquals(TAG_NODE_TYPE, node.nodeType)
        assertEquals(TAG_ATTRS_JSON, node.attrsJson)
        assertEquals(0, node.ordinal)
        assertEquals(TAG_DOC_POS.toLong(), node.docPos)
        assertTrue(
            "text outside the node has no node span",
            rendered.spansCovering<EditorInlineNodeSpan>(0).isEmpty() &&
                rendered.spansCovering<EditorInlineNodeSpan>(rendered.length - 1).isEmpty()
        )
    }

    @Test
    fun `inline node uses default style without a theme entry`() {
        val themes = listOf(
            "no theme" to null,
            "theme without inlineNodes" to themeJson(null),
            "entry for another node type" to themeJson(
                JSONObject().put(OTHER_NODE_TYPE, JSONObject().put("paddingLeft", THEMED_RADIUS))
            )
        )
        for ((name, theme) in themes) {
            val rendered = render(tagBlock(), theme)
            val node = rendered.sortedSpans<EditorInlineNodeSpan>().single()
            val edges = rendered.sortedSpans<EditorInlineNodeEdgeSpan>()

            assertEquals(name, DEFAULT_NODE_BACKGROUND, node.style.box.backgroundColor)
            assertEquals(
                name,
                EditorCorners(
                    DEFAULT_NODE_RADIUS,
                    DEFAULT_NODE_RADIUS,
                    DEFAULT_NODE_RADIUS,
                    DEFAULT_NODE_RADIUS
                ),
                node.style.box.corners
            )
            assertEquals(
                name,
                List(BORDER_SIDES) {
                    px(DEFAULT_NODE_EDGE_WIDTH)
                },
                edges.map { it.widthPx(isRightToLeft = false) }
            )
            assertEquals(name, 0f, node.style.box.padding.top)
            assertEquals(name, 0f, node.style.box.padding.bottom)
            assertEquals(name, EditorEdges(), node.style.box.border)
            assertTrue(
                "$name: the box background is not a text background: ${rendered.describe()}",
                rendered.spansCovering<BackgroundColorSpan>(nodeTextOffset).isEmpty() &&
                    rendered.spansCovering<EditorResolvedTextSpan>(nodeTextOffset)
                        .all { it.style.backgroundColor == null }
            )
        }
    }

    @Test
    fun `theme entry overrides only the default fields it names`() {
        val theme = tagTheme(
            JSONObject()
                .put("borderTopLeftRadius", THEMED_RADIUS)
                .put("borderTopRightRadius", THEMED_RADIUS)
                .put("borderBottomRightRadius", THEMED_RADIUS)
                .put("borderBottomLeftRadius", THEMED_RADIUS)
        )
        val rendered = render(tagBlock(), theme)
        val node = rendered.sortedSpans<EditorInlineNodeSpan>().single()

        assertEquals(
            EditorCorners(THEMED_RADIUS, THEMED_RADIUS, THEMED_RADIUS, THEMED_RADIUS),
            node.style.box.corners
        )
        assertEquals(DEFAULT_NODE_BACKGROUND, node.style.box.backgroundColor)
        assertEquals(
            List(BORDER_SIDES) { px(DEFAULT_NODE_EDGE_WIDTH) },
            rendered.sortedSpans<EditorInlineNodeEdgeSpan>().map {
                it.widthPx(isRightToLeft = false)
            }
        )
    }

    @Test
    fun `inline node text keeps marks over node typography`() {
        val theme = tagTheme(
            JSONObject().put("color", NODE_TEXT_COLOR).put("backgroundColor", NODE_BACKGROUND_COLOR)
        )
        val rendered = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(textRun("x"), textRun("y", JSONArray().put(BOLD_MARK)))
            ),
            theme
        )
        val plain = rendered.nodeTextStyle(nodeTextOffset)
        val bold = rendered.nodeTextStyle(nodeTextOffset + 1)
        val nodeColor = parseColor(NODE_TEXT_COLOR)

        assertEquals(
            "bold mark inside the node: ${bold.style}",
            android.graphics.Typeface.BOLD,
            bold.style.typefaceStyle()
        )
        assertEquals(
            "unmarked node text: ${plain.style}",
            android.graphics.Typeface.NORMAL,
            plain.style.typefaceStyle()
        )
        for (span in listOf(plain, bold)) {
            assertEquals("node colour: ${span.style}", nodeColor, span.style.color)
            assertNull(
                "the box background is not a text background: ${span.style}",
                span.style.backgroundColor
            )
        }
        assertNotEquals(
            "text outside the node keeps its colour",
            nodeColor,
            rendered.nodeTextStyle(0).style.color
        )
    }

    @Test
    fun `inline node colour mark wins over node colour`() {
        val theme = tagTheme(JSONObject().put("color", NODE_TEXT_COLOR))
        val colourMark = JSONObject().put("type", TEXT_STYLE_MARK_TYPE).put("color", MARK_COLOR)
        val rendered = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(textRun(NODE_TEXT, JSONArray().put(colourMark)))
            ),
            theme
        )

        assertEquals(parseColor(MARK_COLOR), rendered.nodeTextStyle(nodeTextOffset).style.color)
    }

    @Test
    fun `inline node text line height grows by vertical padding and border`() {
        val padded = render(
            tagBlock(),
            tagTheme(
                borders(BORDER_WIDTH)
                    .put("paddingTop", PADDING_TOP)
                    .put("paddingBottom", PADDING_BOTTOM)
            )
        )
        val unpadded =
            render(tagBlock(), tagTheme(JSONObject().put("paddingLeft", HORIZONTAL_ONLY_PADDING)))
        val insetPx = px(PADDING_TOP + PADDING_BOTTOM + BORDER_SIDES * BORDER_WIDTH)
        val nodeText = padded.nodeTextStyle(nodeTextOffset)
        val metrics = TextPaint().also(nodeText::updateMeasureState).fontMetricsInt

        assertEquals(
            "top and bottom insets are carried separately",
            EditorVerticalInset(px(PADDING_TOP + BORDER_WIDTH), px(PADDING_BOTTOM + BORDER_WIDTH)),
            nodeText.verticalInset
        )
        assertEquals(metrics.descent - metrics.ascent + insetPx, nodeText.lineHeightPx)
        assertEquals(
            "text outside the node keeps its line height",
            0,
            padded.nodeTextStyle(0).verticalInset.totalPx
        )
        assertNull(
            "text outside the node keeps its line height",
            padded.nodeTextStyle(0).lineHeightPx
        )
        assertEquals(
            "no vertical padding or border leaves the line height alone",
            0,
            unpadded.nodeTextStyle(nodeTextOffset).verticalInset.totalPx
        )
        assertNull(unpadded.nodeTextStyle(nodeTextOffset).lineHeightPx)
        for (path in InlineNodeLayoutPath.EDITOR_PATHS) {
            val paddedLayout = path.layout(padded, LAYOUT_WIDTH_PX)
            val paddedHeight = paddedLayout.getLineBottom(0) - paddedLayout.getLineTop(0)
            val unpaddedLayout = path.layout(unpadded, LAYOUT_WIDTH_PX)
            val unpaddedHeight = unpaddedLayout.getLineBottom(0) - unpaddedLayout.getLineTop(0)
            assertEquals(
                "$path line grows by the vertical inset: padded $paddedHeight unpadded $unpaddedHeight",
                unpaddedHeight + insetPx,
                paddedHeight
            )
        }
    }

    @Test
    fun `adjacent inline nodes have distinct span values`() {
        val rendered = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(textRun(NODE_TEXT)),
                *inlineNode(textRun(NODE_TEXT), docPos = SECOND_NODE_DOC_POS),
                textRun(TEXT_AFTER_NODE)
            )
        )
        val nodes = rendered.sortedSpans<EditorInlineNodeSpan>()

        assertEquals(
            rendered.describe(),
            listOf(
                TEXT_BEFORE_NODE.length until TEXT_BEFORE_NODE.length + nodeLength,
                TEXT_BEFORE_NODE.length + nodeLength until TEXT_BEFORE_NODE.length + 2 * nodeLength
            ),
            nodes.map { rendered.range(it) }
        )
        assertEquals(listOf(0, 1), nodes.map { it.ordinal })
        assertNotEquals(nodes[0], nodes[1])
        assertEquals(
            listOf(TAG_DOC_POS.toLong(), SECOND_NODE_DOC_POS.toLong()),
            nodes.map {
                it.docPos
            }
        )
    }

    @Test
    fun `inline node ordinal restarts in each block`() {
        val blocks = JSONArray()
        tagBlock().let { block -> (0 until block.length()).forEach { blocks.put(block.get(it)) } }
        tagBlock().let { block -> (0 until block.length()).forEach { blocks.put(block.get(it)) } }
        val rendered = render(blocks)

        assertEquals(listOf(0, 0), rendered.sortedSpans<EditorInlineNodeSpan>().map { it.ordinal })
    }

    @Test
    fun `inline node equality ignores docPos`() {
        val first = render(tagBlock()).sortedSpans<EditorInlineNodeSpan>().single()
        val moved = render(
            tagBlock(docPos = SECOND_NODE_DOC_POS)
        ).sortedSpans<EditorInlineNodeSpan>().single()

        assertEquals(first, moved)
        assertEquals(first.hashCode(), moved.hashCode())
    }

    @Test
    fun `node text containing edge characters has no edge span`() {
        val nodeText = "x${START_EDGE}y"
        val rendered = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(textRun(nodeText)),
                textRun(TEXT_AFTER_NODE)
            )
        )
        val edges = rendered.sortedSpans<EditorInlineNodeEdgeSpan>()
        val endOffset = nodeTextOffset + nodeText.length

        assertEquals(rendered.describe(), 2, edges.size)
        assertEquals(
            listOf(EditorInlineNodeEdgeSpan.Side.START, EditorInlineNodeEdgeSpan.Side.END),
            edges.map { it.side }
        )
        assertTrue(rendered.describe(), rendered.range(edges[0]).last < nodeTextOffset)
        assertTrue(rendered.describe(), rendered.range(edges[1]).first >= endOffset)
    }

    @Test
    fun `edge text is taken from the element`() {
        val rendered = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(
                    textRun(NODE_TEXT),
                    startEdge = NO_BREAK_SPACE,
                    endEdge = NO_BREAK_SPACE
                ),
                textRun(TEXT_AFTER_NODE)
            )
        )
        val startOffset = TEXT_BEFORE_NODE.length
        val endOffset = startOffset + NO_BREAK_SPACE.length + NODE_TEXT.length

        assertEquals(
            TEXT_BEFORE_NODE + NO_BREAK_SPACE + NODE_TEXT + NO_BREAK_SPACE + TEXT_AFTER_NODE,
            rendered.toString()
        )
        assertEquals(
            rendered.describe(),
            listOf(startOffset until startOffset + 1, endOffset until endOffset + 1),
            rendered.sortedSpans<EditorInlineNodeEdgeSpan>().map { rendered.range(it) }
        )
    }

    @Test
    fun `empty inline node renders only its edges`() {
        val rendered = render(paragraph(*inlineNode()))

        assertEquals(START_EDGE + END_EDGE, rendered.toString())
        assertEquals(
            listOf(0 until rendered.length),
            rendered.sortedSpans<EditorInlineNodeSpan>().map { rendered.range(it) }
        )
    }

    @Test
    fun `hard break inside an inline node stays inside the node span`() {
        val rendered = render(
            paragraph(
                textRun(TEXT_BEFORE_NODE),
                *inlineNode(
                    textRun("x"),
                    hardBreak(HARD_BREAK_DOC_POS),
                    textRun("y")
                )
            )
        )
        val breakOffset = nodeTextOffset + 1
        val node = rendered.sortedSpans<EditorInlineNodeSpan>().single()

        assertEquals('\n', rendered[breakOffset])
        assertTrue(rendered.describe(), breakOffset in rendered.range(node))
        assertEquals(rendered.length, rendered.getSpanEnd(node))
    }

    @Test
    fun `block start closes an inline node left open`() {
        val elements = JSONArray()
            .put(blockStart())
            .put(textRun(TEXT_BEFORE_NODE))
            .put(inlineNodeStart())
            .put(textRun(NODE_TEXT))
            .put(blockEnd())
        paragraph(textRun(TEXT_AFTER_NODE), inlineNodeEnd()).let { block ->
            (0 until block.length()).forEach { elements.put(block.get(it)) }
        }
        val rendered = render(elements)

        assertTrue(
            "neither the unclosed start nor the unopened end makes a node: ${rendered.describe()}",
            rendered.sortedSpans<EditorInlineNodeSpan>().isEmpty()
        )
        assertTrue(
            "the next block's end edge carries no edge span: ${rendered.describe()}",
            rendered.sortedSpans<EditorInlineNodeEdgeSpan>().map { it.side } ==
                listOf(EditorInlineNodeEdgeSpan.Side.START)
        )
        assertTrue(
            "every engine character is inserted",
            rendered.toString().endsWith(TEXT_AFTER_NODE + END_EDGE)
        )
    }

    @Test
    fun `document without inline nodes renders no inline node spans`() {
        val theme = tagTheme(JSONObject().put("paddingTop", PADDING_TOP))
        val rendered =
            render(
                paragraph(
                    textRun(
                        TEXT_BEFORE_NODE + NODE_TEXT + TEXT_AFTER_NODE,
                        JSONArray().put(BOLD_MARK)
                    )
                ),
                theme
            )

        assertTrue(rendered.sortedSpans<EditorInlineNodeSpan>().isEmpty())
        assertTrue(rendered.sortedSpans<EditorInlineNodeEdgeSpan>().isEmpty())
        assertTrue(
            rendered.sortedSpans<EditorResolvedTextSpan>().all {
                it.verticalInset.totalPx ==
                    0
            }
        )
    }

    @Test
    fun `inline node spans are exclusive so typed text beside the node carries none of them`() {
        val theme = tagTheme(
            JSONObject().put("color", NODE_TEXT_COLOR).put("paddingTop", PADDING_TOP)
        )
        val nodeStart = TEXT_BEFORE_NODE.length
        val nodeEnd = nodeStart + nodeLength
        for ((name, offset) in listOf(
            "before the node" to nodeStart,
            "after the node" to nodeEnd
        )) {
            val typed = SpannableStringBuilder(render(tagBlock(), theme))
            typed.insert(offset, TYPED_TEXT)

            assertTrue(
                "$name: ${typed.describe()}",
                typed.spansCovering<EditorInlineNodeSpan>(offset).isEmpty() &&
                    typed.spansCovering<EditorInlineNodeEdgeSpan>(offset).isEmpty()
            )
            assertTrue(
                "$name: typed text carries no node typography or line growth: ${typed.describe()}",
                typed.spansCovering<EditorResolvedTextSpan>(offset).none {
                    it.verticalInset.totalPx != 0 || it.style.color == parseColor(NODE_TEXT_COLOR)
                }
            )
            val node = typed.sortedSpans<EditorInlineNodeSpan>().single()
            assertEquals(
                "$name: the node keeps exactly its own range",
                if (offset ==
                    nodeStart
                ) {
                    nodeStart + 1 until nodeEnd + 1
                } else {
                    nodeStart until nodeEnd
                },
                typed.range(node)
            )
        }
    }

    @Test
    fun `retained block restamps inline node docPos`() {
        val editor = EditorEditText(RuntimeEnvironment.getApplication())
        val initial = retainedBlocks(growth = "")
        editor.applyUpdateJSON(
            JSONObject().put("renderBlocks", initial).toString(),
            notifyListener = false
        )
        val retained = (editor.text as Spanned).sortedSpans<EditorInlineNodeSpan>().single()
        applyRetainedPatch(editor, initial.length())

        assertTrue("the node block must be retained", editor.lastRenderAppliedPatch())
        val after = editor.text as Spanned
        assertSame(retained, after.sortedSpans<EditorInlineNodeSpan>().single())
        assertEquals(
            (RETAINED_NODE_DOC_POS + RETAINED_GROWTH.length).toLong(),
            retained.docPos
        )
        val authorized = editor.lastAuthorizedRenderedText as Spanned
        assertEquals(
            (RETAINED_NODE_DOC_POS + RETAINED_GROWTH.length).toLong(),
            authorized.sortedSpans<EditorInlineNodeSpan>().single().docPos
        )
    }

    @Test
    fun `retained block without its inline node span renders fully`() {
        val editor = EditorEditText(RuntimeEnvironment.getApplication())
        val initial = retainedBlocks(growth = "")
        editor.applyUpdateJSON(
            JSONObject().put("renderBlocks", initial).toString(),
            notifyListener = false
        )
        val removed = editor.text!!.sortedSpans<EditorInlineNodeSpan>().single()
        editor.text!!.removeSpan(removed)
        applyRetainedPatch(editor, initial.length())

        assertFalse(
            "a retained node without its span cannot be re-stamped in place",
            editor.lastRenderAppliedPatch()
        )
        assertEquals(
            (RETAINED_NODE_DOC_POS + RETAINED_GROWTH.length).toLong(),
            (editor.text as Spanned).sortedSpans<EditorInlineNodeSpan>().single().docPos
        )
    }

    @Test
    fun `editor knows whether its text holds inline nodes after full renders and patches`() {
        val editor = EditorEditText(RuntimeEnvironment.getApplication())
        fun state(step: String): String = "$step: holdsInlineNodes=${editor.holdsInlineNodes} " +
            "nodeSpans=${(editor.text as Spanned).sortedSpans<EditorInlineNodeSpan>().size} " +
            "usedPatch=${editor.lastRenderAppliedPatch()} text=${(editor.text as Spanned).describe()}"
        val withoutNodes = JSONArray()
            .put(paragraph(textRun(RETAINED_FIRST_PARAGRAPH)))
            .put(paragraph(textRun(TEXT_AFTER_NODE)))

        editor.applyUpdateJSON(
            JSONObject().put("renderBlocks", withoutNodes).toString(),
            notifyListener = false
        )
        assertFalse(state("full render without nodes"), editor.holdsInlineNodes)

        editor.applyUpdateJSON(
            JSONObject().put(
                "renderPatch",
                JSONObject()
                    .put("startIndex", 1)
                    .put("deleteCount", 1)
                    .put("renderBlocks", JSONArray().put(tagBlock()))
            ).toString(),
            notifyListener = false
        )
        assertTrue(state("patch inserting a node"), editor.lastRenderAppliedPatch())
        assertTrue(state("patch inserting a node"), editor.holdsInlineNodes)

        editor.applyUpdateJSON(
            JSONObject().put("renderBlocks", withoutNodes).toString(),
            notifyListener = false
        )
        assertFalse(state("full render clearing the node"), editor.holdsInlineNodes)

        editor.applyUpdateJSON(
            JSONObject().put("renderBlocks", retainedBlocks(growth = "")).toString(),
            notifyListener = false
        )
        assertEquals(
            state("multi-block full render with a node"),
            1,
            (editor.text as Spanned).sortedSpans<EditorInlineNodeSpan>().size
        )
        assertTrue(state("multi-block full render with a node"), editor.holdsInlineNodes)
    }

    private fun retainedBlocks(growth: String): JSONArray = JSONArray()
        .put(paragraph(textRun(RETAINED_FIRST_PARAGRAPH + growth)))
        .put(tagBlock(docPos = RETAINED_NODE_DOC_POS + growth.length))

    private fun applyRetainedPatch(editor: EditorEditText, deleteCount: Int) {
        editor.applyUpdateJSON(
            JSONObject().put(
                "renderPatch",
                JSONObject()
                    .put("startIndex", 0)
                    .put("deleteCount", deleteCount)
                    .put("renderBlocks", retainedBlocks(growth = RETAINED_GROWTH))
            ).toString(),
            notifyListener = false
        )
    }

    private fun cellElements(): List<FfiViewerElement> = listOf(
        FfiViewerElement.BlockStart(PARAGRAPH, null, 0u, null, null, false),
        FfiViewerElement.TextRun(TEXT_BEFORE_NODE, emptyList()),
        FfiViewerElement.InlineNodeStart(
            TAG_NODE_TYPE,
            TAG_DOC_POS.toUInt(),
            TAG_ATTRS_JSON,
            START_EDGE
        ),
        FfiViewerElement.TextRun(NODE_TEXT, emptyList()),
        FfiViewerElement.InlineNodeEnd(END_EDGE),
        FfiViewerElement.TextRun(TEXT_AFTER_NODE, emptyList()),
        FfiViewerElement.BlockEnd
    )

    private fun cellInput(elements: List<FfiViewerElement>): JSONArray? =
        inputElements(elements, emptyList()) { it + CELL_DOC_START.toUInt() }

    @Test
    fun `inline node inside a table cell renders the same spans`() {
        val theme = tagTheme(
            JSONObject()
                .put("paddingLeft", START_PADDING)
                .put("paddingTop", PADDING_TOP)
                .put("color", NODE_TEXT_COLOR)
        )
        val cell = render(requireNotNull(cellInput(cellElements())), theme)
        val root = render(tagBlock(docPos = TAG_DOC_POS + CELL_DOC_START), theme)
        fun compared(text: Spanned, offset: Int): List<Any> =
            text.spansCovering<EditorInlineNodeEdgeSpan>(offset) +
                text.spansCovering<EditorInlineNodeSpan>(offset).map { it to it.docPos } +
                text.spansCovering<EditorResolvedTextSpan>(offset).map {
                    Triple(it.style, it.density, it.verticalInset)
                }

        assertEquals(root.toString(), cell.toString())
        val mismatch = (0 until root.length).firstOrNull {
            compared(cell, it) != compared(root, it)
        }
        assertNull(
            mismatch?.let { "offset=$it cell=${compared(cell, it)} root=${compared(root, it)}" },
            mismatch
        )
        val node = cell.sortedSpans<EditorInlineNodeSpan>().single()
        assertEquals(
            "the cell-relative docPos becomes a document position",
            (TAG_DOC_POS + CELL_DOC_START).toLong(),
            node.docPos
        )
        assertEquals(TAG_ATTRS_JSON, node.attrsJson)
    }

    @Test
    fun `table cell elements reject inline nodes that do not pair`() {
        val elements = cellElements()
        val start = elements[2]
        val cases = listOf(
            "end with no open node" to elements.filterIndexed { index, _ -> index != 2 },
            "start while one is open" to elements.toMutableList().apply { add(3, start) },
            "block start while one is open" to
                elements.toMutableList().apply { add(3, elements.first()) },
            "block end while one is open" to
                elements.toMutableList().apply { add(3, FfiViewerElement.BlockEnd) },
            "start never closed" to listOf(
                elements[0],
                elements[1],
                FfiViewerElement.BlockEnd,
                start,
                elements[3]
            )
        )
        assertNotNull("the paired cell is accepted", cellInput(elements))
        for ((name, sequence) in cases) {
            assertNull(name, cellInput(sequence))
        }
    }

    @Test
    fun `table cell elements accept only a hard break among void inlines inside a node`() {
        fun holding(nodeType: String): JSONArray? {
            val atom = FfiViewerElement.InlineAtom(
                nodeType,
                (TAG_DOC_POS + 1).toUInt(),
                EMPTY_ATTRS_JSON,
                EMPTY_LABEL
            )
            val elements = cellElements().toMutableList().apply { add(CELL_NODE_END_INDEX, atom) }
            return inputElements(
                elements,
                listOf(CELL_NODE_END_INDEX.toUInt())
            ) { it + CELL_DOC_START.toUInt() }
        }

        assertNotNull("a hard break inside the node is accepted", holding(HARD_BREAK))
        assertNull("a mention inside the node is rejected", holding(MENTION_NODE_TYPE))
    }
}
