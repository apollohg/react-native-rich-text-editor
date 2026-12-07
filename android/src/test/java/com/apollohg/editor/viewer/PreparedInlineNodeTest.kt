package com.apollohg.editor.viewer

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Rect
import android.graphics.RectF
import android.text.Layout
import android.text.Spanned
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import com.apollohg.editor.END_EDGE
import com.apollohg.editor.EditorInlineNodeSpan
import com.apollohg.editor.MOUNTED_TABLE_EDITOR_CONFIG
import com.apollohg.editor.ProseViewerConfiguration
import com.apollohg.editor.ProseViewerError
import com.apollohg.editor.ProseViewerErrorCode
import com.apollohg.editor.ProseViewerInlineNode
import com.apollohg.editor.ProseViewerInteractionListenerAdapter
import com.apollohg.editor.ProseViewerSource
import com.apollohg.editor.ProseViewerView
import com.apollohg.editor.START_EDGE
import com.apollohg.editor.assertLeftToRightNodeBoxCoversOnlyItsNode
import com.apollohg.editor.tables.TableSurfaceCell
import com.apollohg.editor.tables.ViewerTablePresentation
import com.apollohg.editor.tables.ViewerTablePresentationOwner
import com.apollohg.editor.tables.ViewerTablePresentationViewport
import com.facebook.react.bridge.BridgeReactContext
import com.facebook.react.bridge.JavaOnlyMap
import com.facebook.react.uimanager.ReactStylesDiffMap
import com.facebook.react.uimanager.ThemedReactContext
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import uniffi.editor_core.FfiViewerElement

private const val TAG_NODE_TYPE = "tag"
private const val TAG_ID = 7
private const val TAG_ATTRS_JSON = """{"id":7}"""
private const val TAG_DOC_POS = 3L
private const val CELL_TAG_DOC_POS = 6L
private const val TEXT_BEFORE_NODE = "ab"
private const val NODE_TEXT = "xy"
private const val TEXT_AFTER_NODE = "cd"
private const val WRAPPING_CHARACTER = "x"
private const val CHARACTERS_PER_LINE = 20
private const val TWO_LINE_NODE_LENGTH = 30
private const val THREE_LINE_NODE_LENGTH = 50
private const val ARABIC_BEFORE = "بت "
private const val ARABIC_NODE_WORD = "سين"
private const val ARABIC_AFTER = " در"
private const val ARABIC_LETTERS_BEFORE = "بت"
private const val ARABIC_WORD_COUNT = 6
private const val WORD_SEPARATOR = " "
private const val MIXED_DIRECTION_BEFORE = "$TEXT_BEFORE_NODE$WORD_SEPARATOR$ARABIC_LETTERS_BEFORE"
private const val MIXED_DIRECTION_AFTER = "$WORD_SEPARATOR$TEXT_AFTER_NODE"
private const val VIEWER_DENSITY = 3f
private const val WIDE_WIDTH_PX = 1_200
private const val DEFAULT_EDGE_WIDTH_DP = 4f
private const val LINE_FIT_SLACK_PX = 1
private const val HORIZONTAL_PADDING_DP = 6f
private const val BORDER_WIDTH_DP = 2f
private const val PADDING_LEFT_DP = 5f
private const val PADDING_RIGHT_DP = 7f
private const val VERTICAL_PADDING_DP = 4f
private const val PADDING_PROBE_INSET_PX = 3f
private const val GEOMETRY_TOLERANCE_PX = 1f
private const val EDGE_TOLERANCE_PX = 0.5f
private const val OPAQUE_RED = "#ff0000ff"
private const val OPAQUE_BLUE = "#0000ffff"
private const val LINK_HREF = "https://node.example"
private const val LINKED_PREFIX = "a"
private const val LINK_MARKS_CONFIG = "\"marks\":[{\"name\":\"link\",\"attrs\":{\"href\":{}}}]"
private const val EMPTY_MARKS_CONFIG = "\"marks\":[]"
private const val SHAPE_GENERATION = "inline-node-shapes"
private const val VIEWER_ERROR_DOMAIN = "viewer"
private const val UNPAIRED_INLINE_NODE_CODE = "UNPAIRED_INLINE_NODE"
private const val INVALID_ATTRS_JSON = "[7]"
private const val INLINE_NODE_INTERACTIONS_PROP = "inlineNodeInteractionsEnabled"
private const val CELL_SOURCE_INDEX = 0
private const val NODE_PARAGRAPHS_IN_SCAN_DOCUMENT = 2
private const val HARD_BREAK_NODE_TYPE = "hardBreak"
private const val MENTION_NODE_TYPE = "mention"
private const val EMPTY_ATTRS_JSON = "{}"
private const val EMPTY_LABEL = ""
private const val TABLE_ID = "table"
private const val CELL_CONTENT_KEY = "content"
private const val CELL_ATTRS_KEY = "attrs"
private const val PARAGRAPH = "paragraph"
private val VERTICAL_PADDINGS = listOf(0f to 8f, 3f to 5f, 6f to 6f)
private val ASCII_PRINTABLE = 0x20..0x7E

private fun String.escaped(): String = map {
    if (it.code in ASCII_PRINTABLE) it.toString() else "\\u%04X".format(it.code)
}.joinToString("")

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
internal class PreparedInlineNodeTest {
    private data class LineBox(val top: Int, val bottom: Int, val baseline: Int) {
        val height: Int get() = bottom - top
        val ascent: Int get() = baseline - top
    }

    private class NodeLayout(val layout: PreparedProseLayout, val blockIndex: Int = 0) {
        val block: PreparedProseBlock get() = layout.blocks[blockIndex]
        val text: PreparedProseFragment
            get() = block.fragments.single { it.kind == PreparedProseFragmentKind.TEXT }
        val staticLayout: Layout get() = requireNotNull(text.layout)
        val spanned: Spanned get() = staticLayout.text as Spanned
        val node: EditorInlineNodeSpan
            get() = spanned.getSpans(0, spanned.length, EditorInlineNodeSpan::class.java).single()
        val start: Int get() = spanned.getSpanStart(node)
        val end: Int get() = spanned.getSpanEnd(node)
        val nodeTextStart: Int get() = start + node.startEdgeLength
        val endEdgeStart: Int get() = end - node.endEdgeLength
        val pieceFragments: List<PreparedProseFragment>
            get() = block.fragments.filter { it.kind == PreparedProseFragmentKind.INLINE_NODE }
        val pieces get() = pieceFragments.map { requireNotNull(it.inlineNodePiece) }

        fun x(offset: Int): Float = text.layoutX + staticLayout.getPrimaryHorizontal(offset)

        fun describe(): String {
            val lines = (0 until staticLayout.lineCount).joinToString { line ->
                "[${staticLayout.getLineStart(line)}, ${staticLayout.getLineEnd(line)}) " +
                    "top ${staticLayout.getLineTop(
                        line
                    )} bottom ${staticLayout.getLineBottom(line)}"
            }
            return "text ${spanned.toString().escaped()} node [$start, $end) lines $lines " +
                "pieces ${pieces.map { "${it.bounds} ${it.hasStartCap}/${it.hasEndCap}" }}"
        }
    }

    @Test
    fun `viewer node text equals engine text with edges`() {
        val document = compile(tagParagraph())
        val inlines = document.blocks.single().inlines

        assertEquals(
            "lowered inlines $inlines",
            listOf(
                ViewerInline.Text(TEXT_BEFORE_NODE, emptyList()),
                ViewerInline.InlineNodeStart(
                    TAG_NODE_TYPE,
                    TAG_DOC_POS,
                    TAG_ATTRS_JSON,
                    START_EDGE
                ),
                ViewerInline.Text(NODE_TEXT, emptyList()),
                ViewerInline.InlineNodeEnd(END_EDGE),
                ViewerInline.Text(TEXT_AFTER_NODE, emptyList())
            ),
            inlines
        )
        val laidOut = NodeLayout(prepare(document, WIDE_WIDTH_PX))
        val context = laidOut.describe()
        assertEquals(
            context,
            TEXT_BEFORE_NODE + START_EDGE + NODE_TEXT + END_EDGE + TEXT_AFTER_NODE,
            laidOut.spanned.toString()
        )
        assertEquals(context, TEXT_BEFORE_NODE.length, laidOut.start)
        assertEquals(
            context,
            TEXT_BEFORE_NODE.length + NODE_TEXT.length + 2 * START_EDGE.length,
            laidOut.end
        )
        assertEquals(
            context,
            Spanned.SPAN_EXCLUSIVE_EXCLUSIVE,
            laidOut.spanned.getSpanFlags(laidOut.node)
        )
        assertEquals(context, TAG_NODE_TYPE, laidOut.node.nodeType)
        assertEquals(context, TAG_ATTRS_JSON, laidOut.node.attrsJson)
        assertEquals(context, TAG_DOC_POS, laidOut.node.docPos)
    }

    @Test
    fun `viewer edges advance padding plus border`() {
        val style = JSONObject()
            .put("paddingLeft", HORIZONTAL_PADDING_DP)
            .put("paddingRight", HORIZONTAL_PADDING_DP)
            .put("borderLeftWidth", BORDER_WIDTH_DP)
            .put("borderRightWidth", BORDER_WIDTH_DP)
        val laidOut = NodeLayout(prepare(compile(tagParagraph()), WIDE_WIDTH_PX, themeJson(style)))
        val expected = px(HORIZONTAL_PADDING_DP + BORDER_WIDTH_DP).roundToInt().toFloat()
        val context = laidOut.describe()

        assertEquals(
            "start edge. $context",
            expected,
            laidOut.x(laidOut.nodeTextStart) - laidOut.x(laidOut.start),
            EDGE_TOLERANCE_PX
        )
        assertEquals(
            "end edge. $context",
            expected,
            laidOut.x(laidOut.end) - laidOut.x(laidOut.endEdgeStart),
            EDGE_TOLERANCE_PX
        )
    }

    @Test
    fun `viewer box pieces for one two and three lines`() {
        val width = wrappingWidth()
        val cases = listOf(
            NODE_TEXT to listOf(true to true),
            WRAPPING_CHARACTER.repeat(TWO_LINE_NODE_LENGTH) to listOf(true to false, false to true),
            WRAPPING_CHARACTER.repeat(THREE_LINE_NODE_LENGTH) to
                listOf(true to false, false to false, false to true)
        )
        for ((nodeText, caps) in cases) {
            val laidOut = NodeLayout(prepare(compile(nodeParagraph(nodeText)), width))
            val context = "${nodeText.length} characters at width $width. ${laidOut.describe()}"

            assertEquals(context, caps, laidOut.pieces.map { it.hasStartCap to it.hasEndCap })
            assertEquals(context, caps.size, laidOut.staticLayout.lineCount)
            assertTrue(context, laidOut.pieces.none { it.isRightToLeft })
            assertEquals(
                "the first piece starts at the start edge. $context",
                laidOut.x(laidOut.start),
                laidOut.pieces.first().bounds.left,
                GEOMETRY_TOLERANCE_PX
            )
            assertEquals(
                "pieces are drawn and hit where they are. $context",
                laidOut.pieces.map { Rect().apply(it.bounds::roundOut) },
                laidOut.pieceFragments.map { it.bounds }
            )
        }
    }

    @Test
    fun `viewer right to left start cap`() {
        val single = NodeLayout(prepare(compile(arabicParagraph(ARABIC_NODE_WORD)), WIDE_WIDTH_PX))
        val singleContext = single.describe()
        val piece = single.pieces.single()

        assertEquals(
            singleContext,
            Layout.DIR_RIGHT_TO_LEFT,
            single.staticLayout.getParagraphDirection(0)
        )
        assertTrue(singleContext, piece.isRightToLeft && piece.hasStartCap && piece.hasEndCap)
        assertEquals(
            "the start edge is at the piece's max x. $singleContext",
            single.x(single.start),
            piece.bounds.right,
            GEOMETRY_TOLERANCE_PX
        )
        assertEquals(
            "the end edge is at the piece's min x. $singleContext",
            single.x(single.end),
            piece.bounds.left,
            GEOMETRY_TOLERANCE_PX
        )

        val wrappedText = List(ARABIC_WORD_COUNT) { ARABIC_NODE_WORD }.joinToString(WORD_SEPARATOR)
        val wrapped =
            NodeLayout(prepare(compile(arabicParagraph(wrappedText)), arabicWrappingWidth()))
        val context = wrapped.describe()
        assertTrue(context, wrapped.pieces.size > 1)
        assertTrue(context, wrapped.pieces.all { it.isRightToLeft })
        val first = wrapped.pieces.first()
        val last = wrapped.pieces.last()
        assertEquals(context, true to false, first.hasStartCap to first.hasEndCap)
        assertEquals(context, false to true, last.hasStartCap to last.hasEndCap)
        assertEquals(
            "the start cap is on the right of the first piece. $context",
            wrapped.x(wrapped.start),
            first.bounds.right,
            GEOMETRY_TOLERANCE_PX
        )
    }

    @Test
    fun `viewer mixed direction node box covers only the node`() {
        val laidOut = NodeLayout(prepare(compile(mixedDirectionParagraph()), WIDE_WIDTH_PX))

        assertLeftToRightNodeBoxCoversOnlyItsNode(
            laidOut.staticLayout,
            laidOut.start,
            laidOut.end,
            laidOut.start - ARABIC_LETTERS_BEFORE.length,
            laidOut.pieces,
            laidOut.text.layoutX.toFloat(),
            laidOut.describe()
        )
    }

    @Test
    fun `viewer edges reserve the padding of the side they land on`() {
        val theme = themeJson(
            JSONObject().put("paddingLeft", PADDING_LEFT_DP).put("paddingRight", PADDING_RIGHT_DP)
        )
        val left = px(PADDING_LEFT_DP).roundToInt().toFloat()
        val right = px(PADDING_RIGHT_DP).roundToInt().toFloat()
        val cases = listOf(
            Triple("left to right", tagParagraph(), left to right),
            Triple("right to left", arabicParagraph(ARABIC_NODE_WORD), right to left)
        )
        for ((name, paragraph, expected) in cases) {
            val laidOut = NodeLayout(prepare(compile(paragraph), WIDE_WIDTH_PX, theme))
            val context = "$name. ${laidOut.describe()}"

            assertEquals(
                "start edge. $context",
                expected.first,
                abs(laidOut.x(laidOut.nodeTextStart) - laidOut.x(laidOut.start)),
                EDGE_TOLERANCE_PX
            )
            assertEquals(
                "end edge. $context",
                expected.second,
                abs(laidOut.x(laidOut.end) - laidOut.x(laidOut.endEdgeStart)),
                EDGE_TOLERANCE_PX
            )
            assertEquals(
                "the box spans both edges. $context",
                abs(laidOut.x(laidOut.end) - laidOut.x(laidOut.start)),
                laidOut.pieces.single().bounds.width(),
                GEOMETRY_TOLERANCE_PX
            )
        }
    }

    @Test
    fun `viewer vertical padding grows every node line`() {
        val width = wrappingWidth()
        val document = compile(
            nodeParagraph(WRAPPING_CHARACTER.repeat(THREE_LINE_NODE_LENGTH)),
            textParagraph(TEXT_AFTER_NODE)
        )
        fun lines(top: Float, bottom: Float): List<LineBox> {
            val style = JSONObject().put("paddingTop", top).put("paddingBottom", bottom)
            val layout = prepare(document, width, themeJson(style))
            return layout.blocks.flatMap { block ->
                val text = block.fragments.single { it.kind == PreparedProseFragmentKind.TEXT }
                val staticLayout = requireNotNull(text.layout)
                (0 until staticLayout.lineCount).map { line ->
                    LineBox(
                        text.layoutY + staticLayout.getLineTop(line),
                        text.layoutY + staticLayout.getLineBottom(line),
                        text.layoutY + staticLayout.getLineBaseline(line)
                    )
                }
            }
        }
        val holdsNode = listOf(true, true, true, false)
        val unpadded = lines(0f, 0f)
        for ((top, bottom) in VERTICAL_PADDINGS) {
            val style = JSONObject().put("paddingTop", top).put("paddingBottom", bottom)
            val padded = lines(top, bottom)
            val pieces = NodeLayout(prepare(document, width, themeJson(style))).pieces
            val topPx = px(top).roundToInt()
            val growth = topPx + px(bottom).roundToInt()
            val context = "padding $top/$bottom at density $VIEWER_DENSITY: unpadded $unpadded " +
                "padded $padded pieces ${pieces.map { it.bounds }}"

            assertEquals(context, holdsNode.size, unpadded.size)
            assertEquals(context, holdsNode.size, padded.size)
            for (index in holdsNode.indices) {
                val expectedGrowth = if (holdsNode[index]) growth else 0
                assertEquals(
                    "line $index height. $context",
                    unpadded[index].height + expectedGrowth,
                    padded[index].height
                )
                assertEquals(
                    "line $index baseline. $context",
                    unpadded[index].ascent + if (holdsNode[index]) topPx else 0,
                    padded[index].ascent
                )
            }
            assertEquals(context, 3, pieces.size)
            for ((piece, line) in pieces.zip(padded)) {
                assertTrue(
                    "piece $piece leaves its line $line. $context",
                    piece.bounds.top >= line.top - EDGE_TOLERANCE_PX &&
                        piece.bounds.bottom <= line.bottom + EDGE_TOLERANCE_PX
                )
            }
        }
    }

    @Test
    fun `viewer interaction covers every piece including padding`() {
        val theme = themeJson(
            JSONObject()
                .put("paddingLeft", HORIZONTAL_PADDING_DP)
                .put("paddingRight", HORIZONTAL_PADDING_DP)
                .put("paddingTop", VERTICAL_PADDING_DP)
                .put("paddingBottom", VERTICAL_PADDING_DP)
        )
        val laidOut = NodeLayout(prepare(compile(tagParagraph()), WIDE_WIDTH_PX, theme))
        val context = laidOut.describe()
        val interaction = laidOut.layout.interactions.single()

        assertEquals(context, PreparedProseInteraction.Kind.INLINE_NODE, interaction.kind)
        assertEquals(context, laidOut.pieceFragments.map { it.bounds }, interaction.rects)
        assertEquals(context, TAG_DOC_POS, interaction.docPos)
        assertEquals(context, NODE_TEXT, interaction.label)
        assertEquals(context, NODE_TEXT, interaction.visibleText)
        assertEquals(context, TAG_ATTRS_JSON, interaction.attrsJson)
        assertEquals(context, TAG_NODE_TYPE, interaction.nodeType)

        val drawing = drawingView(laidOut.layout).apply { inlineNodeInteractionsEnabled = true }
        val piece = laidOut.pieces.single().bounds
        for ((x, y) in listOf(
            piece.left + PADDING_PROBE_INSET_PX to piece.centerY(),
            piece.centerX() to piece.top + PADDING_PROBE_INSET_PX,
            piece.right - PADDING_PROBE_INSET_PX to piece.bottom - PADDING_PROBE_INSET_PX
        )) {
            assertEquals(
                "padding point $x, $y. $context",
                PreparedProseInteraction.Kind.INLINE_NODE,
                drawing.interactionAt(x, y)?.kind
            )
        }

        val wrapped = NodeLayout(
            prepare(
                compile(nodeParagraph(WRAPPING_CHARACTER.repeat(TWO_LINE_NODE_LENGTH))),
                wrappingWidth(),
                theme
            )
        )
        val wrappedInteraction = wrapped.layout.interactions.single()
        assertEquals(wrapped.describe(), 2, wrappedInteraction.rects.size)
        assertEquals(
            wrapped.describe(),
            wrapped.pieceFragments.map { it.bounds },
            wrappedInteraction.rects
        )
    }

    @Test
    fun `viewer has no inline node interaction when disabled`() {
        val laidOut = NodeLayout(prepare(compile(tagParagraph()), WIDE_WIDTH_PX))
        val presses = mutableListOf<PreparedProseInteraction>()
        val drawing = drawingView(laidOut.layout).apply {
            onInteractionActivated = {
                presses += it
                true
            }
        }
        val center = laidOut.pieces.single().bounds

        assertFalse(
            "presses are off until a handler is supplied",
            drawing.inlineNodeInteractionsEnabled
        )
        assertNull(laidOut.describe(), drawing.interactionAt(center.centerX(), center.centerY()))
        assertFalse(tap(drawing, center.centerX(), center.centerY()))
        assertTrue(presses.isEmpty())

        drawing.inlineNodeInteractionsEnabled = true
        assertTrue(tap(drawing, center.centerX(), center.centerY()))
        assertEquals(
            laidOut.describe(),
            listOf(PreparedProseInteraction.Kind.INLINE_NODE),
            presses.map { it.kind }
        )
    }

    @Test
    fun `viewer accessibility element is actionable only with a handler`() {
        val laidOut = NodeLayout(prepare(compile(tagParagraph()), WIDE_WIDTH_PX))
        val presses = mutableListOf<PreparedProseInteraction>()
        val drawing = drawingView(laidOut.layout).apply {
            accessibilityVisibilityForTesting = { true }
            onInteractionActivated = {
                presses += it
                true
            }
            inlineNodeInteractionsEnabled = true
        }
        val provider = drawing.accessibilityNodeProvider
        val root = requireNotNull(provider.createAccessibilityNodeInfo(View.NO_ID))
        assertEquals(1, root.childCount)
        val node = requireNotNull(provider.createAccessibilityNodeInfo(1))
        val labels = listOf(node.text.toString(), node.contentDescription.toString())

        assertEquals(labels.toString(), listOf(NODE_TEXT, NODE_TEXT), labels)
        assertEquals(android.widget.Button::class.java.name, node.className)
        assertTrue(provider.performAction(1, AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals(1, presses.size)
        assertEquals(TAG_DOC_POS, presses.single().docPos)
        assertEquals(TAG_NODE_TYPE, presses.single().nodeType)
        assertTrue(
            "an edge character is spoken in $labels",
            labels.none { label -> label.any { it in START_EDGE + END_EDGE } }
        )

        drawing.inlineNodeInteractionsEnabled = false
        assertEquals(
            "without a handler the node has no virtual accessibility node",
            0,
            requireNotNull(provider.createAccessibilityNodeInfo(View.NO_ID)).childCount
        )
        assertFalse(provider.performAction(1, AccessibilityNodeInfo.ACTION_CLICK, null))
        assertEquals(1, presses.size)
    }

    @Test
    fun `prose viewer view reports inline node taps only to its callback`() {
        val laidOut = NodeLayout(prepare(compile(tagParagraph()), WIDE_WIDTH_PX))
        val interaction = laidOut.layout.interactions.single()
        val view = ProseViewerView(RuntimeEnvironment.getApplication())
        val taps = mutableListOf<ProseViewerInlineNode>()
        val errors = mutableListOf<ProseViewerError>()
        view.interactionListener = object : ProseViewerInteractionListenerAdapter() {
            override fun onViewerError(view: ProseViewerView, error: ProseViewerError) {
                errors += error
            }
        }

        assertFalse(
            "no callback, no press",
            view.activatePreparedInteractionForTesting(interaction)
        )
        view.onInlineNodeTap = { taps += it }
        assertTrue(view.activatePreparedInteractionForTesting(interaction))
        assertEquals(
            listOf(
                ProseViewerInlineNode(TAG_NODE_TYPE, TAG_DOC_POS, NODE_TEXT, mapOf("id" to TAG_ID))
            ),
            taps
        )
        assertFalse(
            view.activatePreparedInteractionForTesting(
                interaction.copy(attrsJson = INVALID_ATTRS_JSON)
            )
        )
        assertEquals(1, taps.size)
        assertEquals(
            listOf(ProseViewerErrorCode.INVALID_INLINE_NODE_ATTRIBUTES),
            errors.map { it.code }
        )
    }

    @Test
    fun `manager dispatches topPressInlineNode with the node payload`() {
        val laidOut = NodeLayout(prepare(compile(tagParagraph()), WIDE_WIDTH_PX))
        val context = RuntimeEnvironment.getApplication()
        val manager = PreparedProseViewerManager()
        val view = createView(manager, ThemedReactContext(BridgeReactContext(context), context))
        val events = mutableListOf<ViewerInlineNodePressEvent>()
        manager.inlineNodePressEventSinkForTesting = events::add

        assertTrue(
            requireNotNull(view.onInteractionActivated)(laidOut.layout.interactions.single())
        )
        assertEquals(
            listOf(
                ViewerInlineNodePressEvent(
                    TAG_NODE_TYPE,
                    TAG_DOC_POS.toDouble(),
                    TAG_ATTRS_JSON,
                    NODE_TEXT
                )
            ),
            events
        )
    }

    @Test
    fun `viewer table cell draws and hits inline nodes`() {
        val theme = themeJson(
            JSONObject()
                .put("backgroundColor", OPAQUE_RED)
                .put("paddingLeft", HORIZONTAL_PADDING_DP)
                .put("paddingRight", HORIZONTAL_PADDING_DP)
        )
        val table = tableOf(tableCell(tagParagraph()), tableCell(textParagraph(TEXT_AFTER_NODE)))
        val layout = prepare(compile(table), WIDE_WIDTH_PX, theme)
        val snapshot = ViewerTablePresentation.project(
            layout,
            ViewerTablePresentationOwner(),
            ViewerTablePresentationViewport.Unknown
        )
        val cell = snapshot.cells.single { it.sourceIndex == CELL_SOURCE_INDEX }
        val pieceFragment = cell.content.blocks.flatMap { it.fragments }
            .singleOrNull { it.kind == PreparedProseFragmentKind.INLINE_NODE }
        assertNotNull("the cell lays out a node box: ${cell.content.blocks}", pieceFragment)
        val piece = RectF(requireNotNull(pieceFragment?.inlineNodePiece).bounds).apply {
            offset(cell.contentBounds.left, cell.contentBounds.top)
        }
        val x = piece.left + PADDING_PROBE_INSET_PX
        val y = piece.centerY()
        val context = "cell content ${cell.contentBounds} piece drawn at $piece probe $x, $y"
        val drawing = drawingView(layout).apply { inlineNodeInteractionsEnabled = true }

        val interaction = requireNotNull(drawing.interactionAt(x, y)) { context }
        assertEquals(context, PreparedProseInteraction.Kind.INLINE_NODE, interaction.kind)
        assertEquals("absolute docPos in the cell. $context", CELL_TAG_DOC_POS, interaction.docPos)
        assertEquals(context, NODE_TEXT, interaction.label)
        assertEquals(context, TAG_ATTRS_JSON, interaction.attrsJson)
        assertEquals(
            "the cell is read without edge characters. $context",
            TEXT_BEFORE_NODE + NODE_TEXT + TEXT_AFTER_NODE,
            cell.cell.accessibilityText
        )

        assertEquals("the box paints in the cell. $context", Color.RED, pixel(drawing, x, y))
    }

    @Test
    fun `cell shapes are keyed on inline node styles`() {
        val document = compile(tableOf(tableCell(tagParagraph()), tableCell(tagParagraph())))
        val context = PreparedCellShapeCatalog().newBuildContext()
        try {
            for ((colour, expected) in listOf(OPAQUE_RED to Color.RED, OPAQUE_BLUE to Color.BLUE)) {
                val theme = themeJson(JSONObject().put("backgroundColor", colour))
                val layout = prepare(document, WIDE_WIDTH_PX, theme, context)
                val cell = ViewerTablePresentation.project(
                    layout,
                    ViewerTablePresentationOwner(),
                    ViewerTablePresentationViewport.Unknown
                ).cells.first()
                val piece = cell.content.blocks.flatMap { it.fragments }
                    .single { it.kind == PreparedProseFragmentKind.INLINE_NODE }
                val probe = RectF(requireNotNull(piece.inlineNodePiece).bounds).apply {
                    offset(cell.contentBounds.left, cell.contentBounds.top)
                }
                val message = "theme $theme piece $probe"

                assertEquals(message, expected, piece.box?.backgroundColor)
                assertEquals(
                    "the cell draws its own theme's box. $message",
                    expected,
                    pixel(drawingView(layout), probe.centerX(), probe.centerY())
                )
            }
        } finally {
            context.close()
        }
    }

    @Test
    fun `a cell with a link continuing past a node binds to the shape of an equal cell`() {
        val linkedTag = JSONObject()
            .put("type", TAG_NODE_TYPE)
            .put("attrs", JSONObject().put("id", TAG_ID))
            .put("content", JSONArray().put(linked(NODE_TEXT)))
        val paragraph = paragraph(linked(LINKED_PREFIX), linkedTag, linked(TEXT_AFTER_NODE))
        val document = compile(
            tableOf(tableCell(paragraph), tableCell(paragraph)),
            config = config().replace(EMPTY_MARKS_CONFIG, LINK_MARKS_CONFIG)
        )
        val built = mutableListOf<Int>()
        val engine = StaticLayoutAndroidProseLayoutEngine().apply {
            tableCellPreparationObserver = { index, _ -> built += index }
        }
        val context = PreparedCellShapeCatalog().newBuildContext()
        val layout = try {
            prepare(document, WIDE_WIDTH_PX, null, context, engine)
        } finally {
            context.close()
        }
        val cells = ViewerTablePresentation.project(
            layout,
            ViewerTablePresentationOwner(),
            ViewerTablePresentationViewport.Unknown
        ).cells
        val interactions = cells.map { cell -> cell.content.interactions }
        val message = "built $built interactions " +
            interactions.map { cell -> cell.map { "${it.kind} ${it.label} ${it.docPos}" } }

        assertEquals(message, listOf(0), built)
        assertEquals(message, 2, cells.size)
        for (cell in interactions) {
            assertEquals(
                message,
                listOf(
                    PreparedProseInteraction.Kind.LINK,
                    PreparedProseInteraction.Kind.INLINE_NODE,
                    PreparedProseInteraction.Kind.LINK,
                    PreparedProseInteraction.Kind.LINK
                ),
                cell.map { it.kind }
            )
        }
        val nodes = interactions.map { cell ->
            cell.single { it.kind == PreparedProseInteraction.Kind.INLINE_NODE }
        }
        assertEquals(message, listOf(NODE_TEXT, NODE_TEXT), nodes.map { it.label })
        assertTrue(
            "the bound cell keeps its own node position. $message",
            nodes[0].docPos != nodes[1].docPos
        )
    }

    @Test
    fun `toggling interactions with unchanged content takes effect`() {
        val laidOut = NodeLayout(prepare(compile(tagParagraph()), WIDE_WIDTH_PX))
        val manager = PreparedProseViewerManager()
        val view = drawingView(laidOut.layout)
        val center = laidOut.pieces.single().bounds
        fun hit() = view.interactionAt(center.centerX(), center.centerY())?.kind
        fun toggle(enabled: Boolean) = manager.updateProperties(
            view,
            ReactStylesDiffMap(JavaOnlyMap.of(INLINE_NODE_INTERACTIONS_PROP, enabled))
        )

        assertNull("the default prop is off", hit())
        toggle(true)
        assertEquals("on", PreparedProseInteraction.Kind.INLINE_NODE, hit())
        toggle(false)
        assertNull("off again with the same source", hit())
        toggle(true)
        assertEquals(
            "on again with the same source",
            PreparedProseInteraction.Kind.INLINE_NODE,
            hit()
        )
        assertSame(
            "toggling never replaces the prepared layout",
            laidOut.layout,
            view.preparedLayout
        )
    }

    @Test
    fun `only paragraphs holding nodes are scanned for edge spans`() {
        val withoutNodes = compile(
            textParagraph(TEXT_BEFORE_NODE),
            tableOf(tableCell(textParagraph(TEXT_AFTER_NODE)))
        )
        val withNodes = compile(
            textParagraph(TEXT_BEFORE_NODE),
            tagParagraph(),
            tableOf(tableCell(tagParagraph()), tableCell(textParagraph(TEXT_AFTER_NODE)))
        )
        val engines = mapOf(
            "viewer" to { StaticLayoutAndroidProseLayoutEngine() },
            "inactive table cell" to {
                StaticLayoutAndroidProseLayoutEngine(
                    StaticLayoutAndroidProseLayoutEngine.EDITOR_BREAK_STRATEGY
                ).apply { tableCellMeasurementEnabled = true }
            }
        )
        for ((name, engine) in engines) {
            val plain = engine()
            prepare(withoutNodes, WIDE_WIDTH_PX, engine = plain)
            val noded = engine()
            prepare(withNodes, WIDE_WIDTH_PX, engine = noded)
            val context = "$name: scans without nodes ${plain.inlineNodeEdgeScans} " +
                "(${plain.staticLayoutsBuilt} layouts), with nodes ${noded.inlineNodeEdgeScans} " +
                "(${noded.staticLayoutsBuilt} layouts)"

            assertEquals(context, 0, plain.inlineNodeEdgeScans)
            assertEquals(context, NODE_PARAGRAPHS_IN_SCAN_DOCUMENT, noded.inlineNodeEdgeScans)
        }
    }

    @Test
    fun `unpaired inline node elements are rejected`() {
        val parent = ViewerDocument("parent", emptyList(), false, 0)
        val open = FfiViewerElement.BlockStart(PARAGRAPH, null, 0u, null, null, false)
        val start = FfiViewerElement.InlineNodeStart(
            TAG_NODE_TYPE,
            TAG_DOC_POS.toUInt(),
            TAG_ATTRS_JSON,
            START_EDGE
        )
        val cases = mapOf(
            "end without start" to listOf(open, FfiViewerElement.InlineNodeEnd(END_EDGE)),
            "block end while open" to listOf(open, start, FfiViewerElement.BlockEnd),
            "start while open" to listOf(open, start, start),
            "never closed" to listOf(open, start)
        )
        for ((name, elements) in cases) {
            val cell = TableSurfaceCell(
                CELL_SOURCE_INDEX,
                0,
                0,
                1,
                1,
                false,
                CELL_ATTRS_KEY,
                CELL_CONTENT_KEY,
                elements
            )
            val error = assertThrows(name, ProseViewerError::class.java) {
                parent.cellDocument(cell, TABLE_ID)
            }
            assertEquals(name, VIEWER_ERROR_DOMAIN, error.domain)
            assertEquals(name, UNPAIRED_INLINE_NODE_CODE, error.code.value)
        }
    }

    @Test
    fun `only a hard break among inline atoms may sit inside a node`() {
        val parent = ViewerDocument("parent", emptyList(), false, 0)
        fun cellHolding(nodeType: String): TableSurfaceCell = TableSurfaceCell(
            CELL_SOURCE_INDEX,
            0,
            0,
            1,
            1,
            false,
            CELL_ATTRS_KEY,
            CELL_CONTENT_KEY,
            listOf(
                FfiViewerElement.BlockStart(PARAGRAPH, null, 0u, null, null, false),
                FfiViewerElement.InlineNodeStart(
                    TAG_NODE_TYPE,
                    TAG_DOC_POS.toUInt(),
                    TAG_ATTRS_JSON,
                    START_EDGE
                ),
                FfiViewerElement.InlineAtom(
                    nodeType,
                    (TAG_DOC_POS + 1).toUInt(),
                    EMPTY_ATTRS_JSON,
                    EMPTY_LABEL
                ),
                FfiViewerElement.InlineNodeEnd(END_EDGE),
                FfiViewerElement.BlockEnd
            )
        )

        parent.cellDocument(cellHolding(HARD_BREAK_NODE_TYPE), TABLE_ID)
        val error = assertThrows(ProseViewerError::class.java) {
            parent.cellDocument(cellHolding(MENTION_NODE_TYPE), TABLE_ID)
        }
        assertEquals(VIEWER_ERROR_DOMAIN, error.domain)
        assertEquals(UNPAIRED_INLINE_NODE_CODE, error.code.value)
    }

    private fun px(dp: Float): Float = dp * VIEWER_DENSITY

    private fun config(): String = JSONObject(MOUNTED_TABLE_EDITOR_CONFIG).also { config ->
        config.getJSONObject("schema").getJSONArray("nodes").put(
            JSONObject()
                .put("name", TAG_NODE_TYPE)
                .put("content", "inline*")
                .put("group", "inline")
                .put("role", "inline")
                .put("attrs", JSONObject().put("id", JSONObject().put("default", JSONObject.NULL)))
        )
    }.toString()

    private fun text(value: String): JSONObject =
        JSONObject().put("type", "text").put("text", value)

    private fun tag(value: String): JSONObject = JSONObject()
        .put("type", TAG_NODE_TYPE)
        .put("attrs", JSONObject().put("id", TAG_ID))
        .put("content", if (value.isEmpty()) JSONArray() else JSONArray().put(text(value)))

    private fun paragraph(vararg content: JSONObject): JSONObject = JSONObject()
        .put("type", PARAGRAPH)
        .put("content", JSONArray().apply { content.forEach(::put) })

    private fun tagParagraph(): JSONObject =
        paragraph(text(TEXT_BEFORE_NODE), tag(NODE_TEXT), text(TEXT_AFTER_NODE))

    private fun nodeParagraph(nodeText: String): JSONObject = paragraph(tag(nodeText))

    private fun textParagraph(value: String): JSONObject = paragraph(text(value))

    private fun arabicParagraph(nodeText: String): JSONObject =
        paragraph(text(ARABIC_BEFORE), tag(nodeText), text(ARABIC_AFTER))

    private fun mixedDirectionParagraph(): JSONObject = paragraph(
        text(MIXED_DIRECTION_BEFORE),
        tag(ARABIC_NODE_WORD),
        text(MIXED_DIRECTION_AFTER)
    )

    private fun linked(value: String): JSONObject = text(value).put(
        "marks",
        JSONArray().put(
            JSONObject().put("type", "link").put("attrs", JSONObject().put("href", LINK_HREF))
        )
    )

    private fun tableOf(vararg cells: JSONObject): JSONObject = JSONObject()
        .put("type", "table")
        .put(
            "content",
            JSONArray().put(
                JSONObject()
                    .put("type", "table_row")
                    .put("content", JSONArray().apply { cells.forEach(::put) })
            )
        )

    private fun pixel(view: PreparedProseDrawingView, x: Float, y: Float): Int {
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        return try {
            view.draw(Canvas(bitmap))
            bitmap.getPixel(x.toInt(), y.toInt())
        } finally {
            bitmap.recycle()
        }
    }

    private fun tableCell(content: JSONObject): JSONObject = JSONObject()
        .put("type", "table_cell")
        .put("content", JSONArray().put(content))

    private fun themeJson(style: JSONObject): String = JSONObject()
        .put("version", 1)
        .put("inlineNodes", JSONObject().put(TAG_NODE_TYPE, style))
        .toString()

    private fun compile(vararg blocks: JSONObject, config: String = config()): ViewerDocument =
        compileWithRust(
            ProseViewerRequest(
                ProseViewerSource.Json(
                    JSONObject()
                        .put("type", "doc")
                        .put("content", JSONArray().apply { blocks.forEach(::put) })
                        .toString()
                ),
                ProseViewerConfiguration(configJson = config)
            )
        )

    private fun prepare(
        document: ViewerDocument,
        widthPx: Int,
        themeJson: String? = null,
        context: PreparedCellShapeBuildContext? = null,
        engine: StaticLayoutAndroidProseLayoutEngine = StaticLayoutAndroidProseLayoutEngine()
    ): PreparedProseLayout {
        val key = ProseLayoutKey(
            document.semanticKey,
            widthPx,
            themeJson.orEmpty(),
            0,
            0,
            VIEWER_DENSITY.toRawBits().toLong(),
            0,
            document.semanticKey
        )
        return engine.prepare(
            document,
            key,
            PreparedProseTheme.resolve(themeJson, VIEWER_DENSITY),
            widthPx,
            VIEWER_DENSITY,
            false,
            SHAPE_GENERATION,
            context
        ).also { assertNull("preparation failed: ${it.error}", it.error) }
    }

    private fun wrappingWidth(): Int {
        val paint = PreparedProseTheme.resolve(null, VIEWER_DENSITY).paragraph.newTextPaint()
        return ceil(
            Layout.getDesiredWidth(WRAPPING_CHARACTER.repeat(CHARACTERS_PER_LINE), paint) +
                px(DEFAULT_EDGE_WIDTH_DP)
        ).toInt() + LINE_FIT_SLACK_PX
    }

    private fun arabicWrappingWidth(): Int {
        val paint = PreparedProseTheme.resolve(null, VIEWER_DENSITY).paragraph.newTextPaint()
        return ceil(
            Layout.getDesiredWidth(
                List(2) { ARABIC_NODE_WORD }.joinToString(WORD_SEPARATOR),
                paint
            ) + px(DEFAULT_EDGE_WIDTH_DP)
        ).toInt() + LINE_FIT_SLACK_PX
    }

    private fun drawingView(layout: PreparedProseLayout): PreparedProseDrawingView =
        PreparedProseDrawingView(RuntimeEnvironment.getApplication()).apply {
            install(layout)
            measure(
                View.MeasureSpec.makeMeasureSpec(layout.widthPx, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(layout.heightPx, View.MeasureSpec.EXACTLY)
            )
            layout(0, 0, layout.widthPx, layout.heightPx)
        }

    private fun tap(view: PreparedProseDrawingView, x: Float, y: Float): Boolean {
        val down = MotionEvent.obtain(0, 0, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(0, 1, MotionEvent.ACTION_UP, x, y, 0)
        return try {
            view.onTouchEvent(down) && view.onTouchEvent(up)
        } finally {
            down.recycle()
            up.recycle()
        }
    }

    private fun createView(
        manager: PreparedProseViewerManager,
        context: ThemedReactContext
    ): PreparedProseDrawingView = PreparedProseViewerManager::class.java
        .getDeclaredMethod("createViewInstance", ThemedReactContext::class.java)
        .apply { isAccessible = true }
        .invoke(manager, context) as PreparedProseDrawingView
}
