package com.apollohg.editor

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.graphics.RectF
import android.os.Looper
import android.text.Spanned
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import com.apollohg.editor.InlineNodeRenderFixture.NODE_TEXT
import com.apollohg.editor.InlineNodeRenderFixture.TAG_ATTRS_JSON
import com.apollohg.editor.InlineNodeRenderFixture.TAG_NODE_TYPE
import com.apollohg.editor.InlineNodeRenderFixture.TEXT_AFTER_NODE
import com.apollohg.editor.InlineNodeRenderFixture.TEXT_BEFORE_NODE
import com.apollohg.editor.viewer.PreparedProseDrawingView
import com.apollohg.editor.viewer.PreparedProseFragmentKind
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

private const val VIEW_WIDTH_PX = 600
private const val VIEW_HEIGHT_PX = 500
private const val TAG_ID = 7
private const val TAG_DOC_POS = 3.0
private const val FIRST_TEXT_POSITION = 1
private const val NODE_DOC_POS = 3
private const val POSITION_AFTER_NODE = 7
private const val PARAGRAPH_CONTENT_END = 9
private const val CELL_NODE_DOC_POS = 6.0
private const val TYPED_TEXT = "z"
private const val COMPOSING_TEXT = "q"
private const val REPLACEMENT_TEXT = "Q"
private const val WRAPPED_NODE_WORD = "xxxx "
private const val WRAPPED_NODE_WORD_COUNT = 40
private const val NODE_COLOR = "#ff0000ff"
private const val OPAQUE_BOX_COLOR = android.graphics.Color.RED
private const val NODE_FONT_SIZE = 30
private const val HORIZONTAL_PADDING = 10
private const val VERTICAL_PADDING = 6
private const val INSIDE_DISTANCE_PX = 2f
private const val OUTSIDE_DISTANCE_PX = 2f
private const val TAP_DURATION_MS = 10L
private const val DOUBLE_TAP_SECOND_DOWN_MS = 100L
private const val HANDLE_MOVE_MS = 50L
private const val HANDLE_UP_MS = 100L
private const val HANDLE_HOTSPOT_DIVISOR = 4f
private const val HALF = 2f
private const val TEXT_BEFORE_CURSOR_LENGTH = 100
private const val PINNED_PRESS_ACTION_LIMIT = 32
private const val MANY_NODES_LABEL_PREFIX = "n"
private const val DIGIT_INPUT_FILTER = "[0-9]"
private const val ALLOWED_DIGIT = "1"

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
internal class EditorInlineNodeInteractionTest {
    private val nodeStart = TEXT_BEFORE_NODE.length
    private val nodeTextStart = nodeStart + START_EDGE.length
    private val nodeEnd = nodeTextStart + NODE_TEXT.length + END_EDGE.length
    private val edgeCharacters = (START_EDGE + END_EDGE).toSet()

    private class Fixture(
        val view: NativeEditorExpoView,
        val adapter: EditorV2Adapter,
        val presses: MutableList<Map<String, Any>>
    ) {
        val editText: EditorEditText get() = view.richTextView.editorEditText
    }

    @Test
    fun `tap on a pressable node fires the event and leaves caret focus and keyboard alone`() {
        for (focused in listOf(true, false)) {
            withFixture { fixture ->
                val editText = fixture.editText
                fixture.view.setInlineNodePressEnabled(true)
                if (focused) {
                    tap(editText, pointOverCharacter(editText, 0))
                    idle()
                }
                val selectionBefore = editText.selectionStart to editText.selectionEnd
                val engineSelectionBefore = engineSelection(fixture)
                val keyboard = shadowOf(
                    editText.context.getSystemService(InputMethodManager::class.java)
                )
                val keyboardBefore = keyboard.isSoftInputVisible
                val context = "focused=$focused keyboard=$keyboardBefore ${describe(editText)}"
                assertEquals(context, focused, editText.hasFocus())

                tap(editText, pointOverCharacter(editText, nodeTextStart))
                idle()

                assertEquals(context + " presses=${fixture.presses}", 1, fixture.presses.size)
                val payload = fixture.presses.single()
                assertEquals(context, TAG_NODE_TYPE, payload["nodeType"])
                assertEquals(context, TAG_DOC_POS, payload["docPos"])
                assertEquals(context, TAG_ATTRS_JSON, payload["attrsJson"])
                assertEquals(context, NODE_TEXT, payload["text"])
                assertEquals(
                    context,
                    fixture.adapter.baseDocumentRevision.toString(),
                    payload["documentRevision"]
                )
                assertEquals(context, fixture.adapter.editorId, payload["editorId"])
                assertEquals(
                    context,
                    selectionBefore,
                    editText.selectionStart to editText.selectionEnd
                )
                assertEquals(context, focused, editText.hasFocus())
                assertEquals(context, keyboardBefore, keyboard.isSoftInputVisible)
                assertEquals(context, engineSelectionBefore, engineSelection(fixture))
            }
        }
    }

    @Test
    fun `tap on the second line of a wrapped node hits the same node`() {
        val wrappedText = WRAPPED_NODE_WORD.repeat(WRAPPED_NODE_WORD_COUNT).trim()
        withFixture(nodeText = wrappedText) { fixture ->
            val editText = fixture.editText
            val pieces = viewPieces(editText)
            val context = "pieces=$pieces ${describe(editText)}"
            assertTrue(context, pieces.size >= 2)

            val first = editText.inlineNodeAt(pieces[0].centerX(), pieces[0].centerY())
            val second = editText.inlineNodeAt(pieces[1].centerX(), pieces[1].centerY())

            assertNotNull(context, first)
            assertEquals(context, first, second)
            assertEquals(context, nodeStart, second?.start)
            assertEquals(context, NODE_DOC_POS.toLong(), second?.docPos)
            assertEquals(context, wrappedText, second?.text)
        }
    }

    @Test
    fun `tap in the padding of a node hits it`() {
        withFixture(themeJson = paddedThemeJson()) { fixture ->
            val editText = fixture.editText
            val piece = viewPieces(editText).single()
            val insidePadding = listOf(
                "start padding" to (piece.left + INSIDE_DISTANCE_PX to piece.centerY()),
                "end padding" to (piece.right - INSIDE_DISTANCE_PX to piece.centerY()),
                "top padding" to (piece.centerX() to piece.top + INSIDE_DISTANCE_PX),
                "bottom padding" to (piece.centerX() to piece.bottom - INSIDE_DISTANCE_PX)
            )
            for ((name, point) in insidePadding) {
                val hit = editText.inlineNodeAt(point.first, point.second)
                val context = "$name at $point piece=$piece ${describe(editText)}"
                assertEquals(context, nodeStart, hit?.start)
                assertEquals(context, nodeEnd, hit?.end)
                assertEquals(context, NODE_TEXT, hit?.text)
            }
        }
    }

    @Test
    fun `tap just outside the box does not`() {
        withFixture(themeJson = paddedThemeJson()) { fixture ->
            val editText = fixture.editText
            val piece = viewPieces(editText).single()
            val outside = listOf(
                "before the box" to (piece.left - OUTSIDE_DISTANCE_PX to piece.centerY()),
                "after the box" to (piece.right + OUTSIDE_DISTANCE_PX to piece.centerY()),
                "above the box" to (piece.centerX() to piece.top - OUTSIDE_DISTANCE_PX),
                "below the box" to (piece.centerX() to piece.bottom + OUTSIDE_DISTANCE_PX)
            )
            for ((name, point) in outside) {
                assertNull(
                    "$name at $point piece=$piece ${describe(editText)}",
                    editText.inlineNodeAt(point.first, point.second)
                )
            }
        }
    }

    @Test
    fun `tap on a node without a handler places the caret on the nearer side`() {
        withFixture { fixture ->
            val editText = fixture.editText
            val cases = listOf(
                Triple("x", nodeTextStart, nodeStart to NODE_DOC_POS),
                Triple("y", nodeTextStart + 1, nodeEnd to POSITION_AFTER_NODE)
            )
            for ((name, character, expected) in cases) {
                val point = pointOverCharacter(editText, character)
                tap(editText, point)
                idle()
                val context = "tap over $name at $point ${describe(editText)}"
                assertEquals(context, expected.first, editText.selectionStart)
                assertEquals(context, expected.first, editText.selectionEnd)
                assertEquals(context, expected.second to expected.second, engineSelection(fixture))
            }
            assertTrue("no press without a handler: ${fixture.presses}", fixture.presses.isEmpty())
        }
    }

    @Test
    fun `caret moved into a node leaves on the side it is moving towards`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            val moves = listOf(
                Triple("right from before the node", nodeStart to nodeStart + 1, nodeEnd),
                Triple("left from after the node", nodeEnd to nodeEnd - 1, nodeStart)
            )
            for ((name, move, expected) in moves) {
                editText.setSelection(move.first)
                editText.setSelection(move.second)
                assertEquals("$name ${describe(editText)}", expected, editText.selectionStart)
                assertEquals("$name ${describe(editText)}", expected, editText.selectionEnd)
            }
        }
    }

    @Test
    fun `press fires when the editor is not editable`() {
        withFixture { fixture ->
            val editText = fixture.editText
            fixture.view.setInlineNodePressEnabled(true)
            fixture.view.setEditable(false)
            assertFalse(editText.isEditable)

            tap(editText, pointOverCharacter(editText, nodeTextStart + 1))
            idle()

            assertEquals("${fixture.presses} ${describe(editText)}", 1, fixture.presses.size)
            assertEquals(NODE_TEXT, fixture.presses.single()["text"])
            assertFalse(editText.hasFocus())
        }
    }

    @Test
    fun `double tap on a pressable node fires the press once and selects the whole node`() {
        withFixture { fixture ->
            val editText = fixture.editText
            fixture.view.setInlineNodePressEnabled(true)

            doubleTap(editText, pointOverCharacter(editText, nodeTextStart))
            idle()

            val context = "presses=${fixture.presses} ${describe(editText)}"
            assertEquals(context, 1, fixture.presses.size)
            assertEquals(
                context,
                nodeStart to nodeEnd,
                editText.selectionStart to editText.selectionEnd
            )
            assertEquals(context, NODE_DOC_POS to POSITION_AFTER_NODE, engineSelection(fixture))
        }
    }

    @Test
    fun `shift arrows extend over a node and shrink back across it`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            val cases = listOf(
                Triple(nodeStart, KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_DPAD_LEFT) to
                    nodeEnd,
                Triple(nodeEnd, KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_RIGHT) to
                    nodeStart
            )
            for ((keys, farSide) in cases) {
                val (caret, extend, shrink) = keys
                editText.setSelection(caret)
                pressShifted(editText, extend)
                val context = "caret=$caret ${describe(editText)}"
                assertEquals(
                    context,
                    caret to farSide,
                    editText.selectionStart to editText.selectionEnd
                )

                pressShifted(editText, shrink)
                assertEquals(
                    context,
                    caret to caret,
                    editText.selectionStart to editText.selectionEnd
                )
            }

            editText.setSelection(nodeStart)
            editText.setSelection(nodeTextStart, nodeTextStart + NODE_TEXT.length)
            assertEquals(
                "a word inside the node after a caret beside it ${describe(editText)}",
                nodeStart to nodeEnd,
                editText.selectionStart to editText.selectionEnd
            )
        }
    }

    @Test
    fun `identical replacement without nodes still applies the engine selection`() {
        withFixture(documentJson = plainDocument()) { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            val replaced = TEXT_BEFORE_NODE.length
            editText.setSelection(0, replaced)
            idle()
            val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))

            assertTrue(inputConnection.replaceText(0, replaced, TEXT_BEFORE_NODE, 1, null))
            idle()

            val context = "${describe(editText)} trace=${editText.imeTraceSnapshotForTesting()}"
            assertEquals(context, TEXT_BEFORE_NODE + TEXT_AFTER_NODE, editText.text.toString())
            assertEquals(
                context,
                replaced to replaced,
                editText.selectionStart to editText.selectionEnd
            )
            assertEquals(
                context,
                FIRST_TEXT_POSITION + replaced to FIRST_TEXT_POSITION + replaced,
                engineSelection(fixture)
            )
        }
    }

    @Test
    fun `double tap and long press select the whole node`() {
        withFixture { fixture ->
            val editText = fixture.editText
            val point = pointOverCharacter(editText, nodeTextStart)

            longPress(editText, point)
            idle()
            assertEquals("long press ${describe(editText)}", nodeStart, editText.selectionStart)
            assertEquals("long press ${describe(editText)}", nodeEnd, editText.selectionEnd)
            assertEquals(
                "long press",
                NODE_DOC_POS to POSITION_AFTER_NODE,
                engineSelection(fixture)
            )

            editText.setSelection(0)
            idle()
            doubleTap(editText, point)
            idle()
            assertEquals("double tap ${describe(editText)}", nodeStart, editText.selectionStart)
            assertEquals("double tap ${describe(editText)}", nodeEnd, editText.selectionEnd)

            editText.setSelection(nodeTextStart, nodeTextStart + NODE_TEXT.length)
            assertEquals(
                "a word selected inside the node grows to the whole node ${describe(editText)}",
                nodeStart to nodeEnd,
                editText.selectionStart to editText.selectionEnd
            )
        }
    }

    @Test
    fun `dragging a selection handle into a node snaps to its far side`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            val length = editText.text.length

            editText.setSelection(0, length)
            dragEndHandle(editText, to = nodeTextStart + 1)
            idle()
            assertEquals(
                "end handle dragged into the node ${describe(editText)}",
                0 to nodeEnd,
                editText.selectionStart to editText.selectionEnd
            )
            assertEquals(
                "end handle",
                FIRST_TEXT_POSITION to POSITION_AFTER_NODE,
                engineSelection(fixture)
            )

            editText.setSelection(nodeTextStart + 1, length)
            idle()
            assertEquals(
                "start handle dragged into the node ${describe(editText)}",
                nodeStart to length,
                editText.selectionStart to editText.selectionEnd
            )
            assertEquals(
                "start handle",
                NODE_DOC_POS to PARAGRAPH_CONTENT_END,
                engineSelection(fixture)
            )
        }
    }

    @Test
    fun `typing beside a node does not inherit box or edge spans`() {
        withFixture(themeJson = styledNodeThemeJson()) { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            editText.setSelection(nodeEnd)
            idle()
            val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))

            assertTrue(inputConnection.commitText(TYPED_TEXT, 1))
            idle()

            val text = editText.text
            val typedOffset = text.toString().indexOf(TYPED_TEXT + TEXT_AFTER_NODE)
            val context = describe(editText)
            assertEquals(context, nodeEnd, typedOffset)
            assertTrue(
                context,
                text.getSpans(typedOffset, typedOffset + 1, EditorInlineNodeSpan::class.java)
                    .none {
                        text.getSpanStart(it) <= typedOffset &&
                            text.getSpanEnd(it) > typedOffset
                    }
            )
            assertTrue(
                context,
                text.getSpans(typedOffset, typedOffset + 1, EditorInlineNodeEdgeSpan::class.java)
                    .none {
                        text.getSpanStart(it) <= typedOffset &&
                            text.getSpanEnd(it) > typedOffset
                    }
            )
            assertEquals(context, listOf(NODE_TEXT), nodeTexts(fixture))
        }
    }

    @Test
    fun `ime text before cursor beside a node excludes node text`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            for (caret in listOf(nodeStart, nodeEnd)) {
                editText.setSelection(caret)
                idle()
                val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))
                val before = inputConnection.getTextBeforeCursor(TEXT_BEFORE_CURSOR_LENGTH, 0)
                    .toString()
                val after = inputConnection.getTextAfterCursor(TEXT_BEFORE_CURSOR_LENGTH, 0)
                    .toString()
                val context = "caret=$caret before=${before.escaped()} after=${after.escaped()}"
                assertFalse(context, (before + after).contains(NODE_TEXT))
                assertTrue(context, (before + after).startsWith(TEXT_BEFORE_NODE))
                assertTrue(context, (before + after).endsWith(TEXT_AFTER_NODE))
            }
        }
    }

    @Test
    fun `composing beside a node never reaches into the node`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            for (caret in listOf(nodeStart, nodeEnd + COMPOSING_TEXT.length)) {
                editText.setSelection(caret)
                idle()
                val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))
                assertTrue(inputConnection.setComposingText(COMPOSING_TEXT, 1))
                val text = editText.text
                val composingStart = android.view.inputmethod.BaseInputConnection
                    .getComposingSpanStart(text)
                val composingEnd = android.view.inputmethod.BaseInputConnection
                    .getComposingSpanEnd(text)
                val node = nodeRange(editText)
                val context = "caret=$caret composing=$composingStart..$composingEnd " +
                    "node=$node ${describe(editText)}"
                assertTrue(context, composingEnd <= node.first || composingStart >= node.last + 1)
                assertTrue(inputConnection.finishComposingText())
                idle()
                assertEquals(context, listOf(NODE_TEXT), nodeTexts(fixture))
                assertEquals(context, editText.authorizedTextForTesting(), editText.text.toString())
            }
            assertEquals(
                describe(editText),
                TEXT_BEFORE_NODE + COMPOSING_TEXT + START_EDGE + NODE_TEXT + END_EDGE +
                    COMPOSING_TEXT + TEXT_AFTER_NODE,
                editText.text.toString()
            )
        }
    }

    @Test
    fun `ime composing region over a node never includes node text`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            editText.setSelection(nodeEnd)
            idle()
            val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))
            val imeNodeEnd = TEXT_BEFORE_NODE.length + 1
            val requests = listOf(
                "ending after the node" to (TEXT_BEFORE_NODE.length - 1 to imeNodeEnd),
                "starting before the node" to (TEXT_BEFORE_NODE.length to imeNodeEnd + 1),
                "around the node" to (TEXT_BEFORE_NODE.length - 1 to imeNodeEnd + 1)
            )
            for ((name, request) in requests) {
                inputConnection.setComposingRegion(request.first, request.second)
                val text = editText.text
                val composingStart = android.view.inputmethod.BaseInputConnection
                    .getComposingSpanStart(text)
                val composingEnd = android.view.inputmethod.BaseInputConnection
                    .getComposingSpanEnd(text)
                val context = "$name request=$request composing=$composingStart..$composingEnd " +
                    describe(editText)
                assertTrue(
                    context,
                    composingStart < 0 || composingEnd <= nodeStart || composingStart >= nodeEnd
                )
                inputConnection.finishComposingText()
                idle()
            }
            assertEquals(listOf(NODE_TEXT), nodeTexts(fixture))
        }
    }

    @Test
    fun `ime delete surrounding text after a node removes the whole node`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            editText.setSelection(nodeEnd)
            idle()
            val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))

            assertTrue(inputConnection.deleteSurroundingText(1, 0))
            idle()

            val context = "${describe(editText)} trace=${editText.imeTraceSnapshotForTesting()}"
            assertEquals(context, TEXT_BEFORE_NODE + TEXT_AFTER_NODE, editText.text.toString())
            assertEquals(context, emptyList<String>(), nodeTexts(fixture))
            assertEquals(context, TEXT_BEFORE_NODE.length, editText.selectionStart)
        }
    }

    @Test
    fun `forward delete before a node removes the whole node`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            editText.setSelection(nodeStart)
            idle()

            editText.handleForwardDelete()
            idle()

            val context = "${describe(editText)} trace=${editText.imeTraceSnapshotForTesting()}"
            assertEquals(context, TEXT_BEFORE_NODE + TEXT_AFTER_NODE, editText.text.toString())
            assertEquals(context, emptyList<String>(), nodeTexts(fixture))
        }
    }

    @Test
    fun `native replacement that cuts a node is rejected and keeps the authoritative text`() {
        withFixture { fixture ->
            val editText = fixture.editText
            tap(editText, pointOverCharacter(editText, 0))
            idle()
            val renderedText = editText.text.toString()
            val documentBefore = fixture.adapter.documentJson()

            editText.text.replace(1, nodeTextStart, REPLACEMENT_TEXT)
            idle()

            val context = "${describe(editText)} document=${fixture.adapter.documentJson()} " +
                "engine=${engineSelection(fixture)} trace=${editText.imeTraceSnapshotForTesting()}"
            assertEquals(context, documentBefore, fixture.adapter.documentJson())
            assertEquals(context, renderedText, editText.text.toString())
            assertEquals(context, editText.authorizedTextForTesting(), editText.text.toString())
            assertEquals(context, nodeStart..nodeEnd - 1, nodeRange(editText))
            assertEquals(context, 0 to 0, editText.selectionStart to editText.selectionEnd)
            assertEquals(
                context,
                FIRST_TEXT_POSITION to FIRST_TEXT_POSITION,
                engineSelection(fixture)
            )
        }
    }

    @Test
    fun `accessibility text omits edge characters`() {
        withFixture { fixture ->
            val editText = fixture.editText
            editText.setSelection(nodeEnd)
            val info = accessibilityNodeInfo(editText)
            val text = info.text.toString()
            val context = "text=${text.escaped()}"

            assertEquals(context, TEXT_BEFORE_NODE + NODE_TEXT + TEXT_AFTER_NODE, text)
            assertTrue(context, text.none { it in edgeCharacters })
            assertEquals(
                context,
                TEXT_BEFORE_NODE.length + NODE_TEXT.length,
                info.textSelectionStart
            )
            assertEquals(context, TEXT_BEFORE_NODE.length + NODE_TEXT.length, info.textSelectionEnd)
        }
    }

    @Test
    fun `custom action named with node text appears when the selection touches the node`() {
        withFixture(windowed = true) { fixture ->
            val editText = fixture.editText
            fixture.view.setInlineNodePressEnabled(true)
            val touching = listOf(
                nodeStart to nodeStart,
                nodeEnd to nodeEnd,
                0 to editText.text.length
            )
            for ((start, end) in touching) {
                editText.setSelection(start, end)
                val actions = nodeActions(editText)
                val context = "selection=$start..$end actions=${actions.map { it.id to it.label }}"
                assertEquals(context, listOf(NODE_TEXT), actions.map { it.label.toString() })
                val pressesBefore = fixture.presses.size

                assertTrue(context, editText.performAccessibilityAction(actions.single().id, null))
                idle()

                assertEquals(context, pressesBefore + 1, fixture.presses.size)
                assertEquals(context, TAG_DOC_POS, fixture.presses.last()["docPos"])
            }

            editText.setSelection(0)
            assertTrue("caret away from the node", nodeActions(editText).isEmpty())

            editText.setSelection(nodeStart)
            fixture.view.setInlineNodePressEnabled(false)
            assertTrue("press disabled", nodeActions(editText).isEmpty())
        }
    }

    @Test
    fun `tap in an active and an inactive table cell node fires the same event`() {
        withFixture(configJson = tableConfig(), documentJson = tableDocument()) { fixture ->
            val root = fixture.editText
            fixture.view.setInlineNodePressEnabled(true)
            val focusBefore = root.isFocused

            assertTrue("the tap is consumed", tapInactiveCellNode(fixture.view))
            idle()

            val inactiveContext = "presses=${fixture.presses} ${describe(root)}"
            assertEquals(inactiveContext, 1, fixture.presses.size)
            assertCellNodePayload(fixture, fixture.presses.single(), inactiveContext)
            assertTrue(
                "the press does not activate the cell. $inactiveContext",
                fixture.view.richTextView.activeTextInput === root
            )
            assertEquals(inactiveContext, focusBefore, root.isFocused)

            tapFirstTableCell(fixture.view)
            idle()
            val input = fixture.view.richTextView.activeTextInput
            assertTrue("the first cell must be active", input !== root)
            val selectionBefore = input.selectionStart to input.selectionEnd

            tap(input, pointOverCharacter(input, nodeTextStart))
            idle()

            val context = "presses=${fixture.presses} ${describe(input)}"
            assertEquals(context, 2, fixture.presses.size)
            assertCellNodePayload(fixture, fixture.presses.last(), context)
            assertEquals(context, fixture.presses.first(), fixture.presses.last())
            assertEquals(context, selectionBefore, input.selectionStart to input.selectionEnd)
        }
    }

    @Test
    fun `node box in the active table cell is drawn once by the cell input`() {
        withFixture(
            themeJson = opaqueBoxThemeJson(),
            configJson = tableConfig(),
            documentJson = tableDocument()
        ) { fixture ->
            layoutWindow(fixture.view)
            val inactiveProbe = canvasCellNodeProbe(fixture.view)
            assertEquals(
                "the canvas draws the inactive cell's box. probe $inactiveProbe",
                OPAQUE_BOX_COLOR,
                pixel(inactiveProbe.first, inactiveProbe.second)
            )

            tapFirstTableCell(fixture.view)
            idle()
            layoutWindow(fixture.view)
            val input = fixture.view.richTextView.activeTextInput
            assertTrue("the first cell must be active", input !== fixture.editText)
            val activeProbe = canvasCellNodeProbe(fixture.view)
            val before = viewPieces(input).single()
            val inputProbe = before.left + INSIDE_DISTANCE_PX to before.centerY()
            val context = "canvas probe $activeProbe input piece $before ${describe(input)}"

            assertNotEquals(
                "the canvas leaves the active cell's box to the input. $context",
                OPAQUE_BOX_COLOR,
                pixel(activeProbe.first, activeProbe.second)
            )
            assertEquals(context, OPAQUE_BOX_COLOR, pixel(input, inputProbe))

            input.setSelection(0)
            val inputConnection = requireNotNull(input.onCreateInputConnection(EditorInfo()))
            assertTrue(inputConnection.commitText(WRAPPED_NODE_WORD, 1))
            idle()
            layoutWindow(fixture.view)
            val active = fixture.view.richTextView.activeTextInput
            val after = viewPieces(active).single()
            val movedContext = "piece $before -> $after ${describe(active)}"

            assertTrue(movedContext, after.left > inputProbe.first)
            assertNotEquals(
                "the old position is clear in the input. $movedContext",
                OPAQUE_BOX_COLOR,
                pixel(active, inputProbe)
            )
            assertNotEquals(
                "the old position is clear on the canvas. $movedContext",
                OPAQUE_BOX_COLOR,
                pixel(activeProbe.first, activeProbe.second)
            )
        }
    }

    @Test
    fun `tap on a node in an inactive table cell without a handler activates the cell`() {
        withFixture(configJson = tableConfig(), documentJson = tableDocument()) { fixture ->
            assertTrue("the tap is consumed", tapInactiveCellNode(fixture.view))
            idle()

            val context = "presses=${fixture.presses} ${describe(fixture.editText)}"
            assertTrue(context, fixture.presses.isEmpty())
            assertTrue(
                "the cell is activated as before. $context",
                fixture.view.richTextView.activeTextInput !== fixture.editText
            )
        }
    }

    @Test
    fun `press in an inactive cell whose presentation is stale is dropped`() {
        withFixture(configJson = tableConfig(), documentJson = tableDocument()) { fixture ->
            fixture.view.setInlineNodePressEnabled(true)
            val revisionBefore = fixture.adapter.baseDocumentRevision
            val documentEnd = requireNotNull(fixture.adapter.cachedScalarLength)

            assertNotNull(fixture.adapter.insertText(TYPED_TEXT, documentEnd))
            val context = "revision $revisionBefore -> ${fixture.adapter.baseDocumentRevision} " +
                describe(fixture.editText)
            assertTrue(context, fixture.adapter.baseDocumentRevision > revisionBefore)

            tapInactiveCellNode(fixture.view)
            idle()

            assertEquals("$context presses=${fixture.presses}", 0, fixture.presses.size)
            assertTrue(
                "a stale press does not activate the cell. $context",
                fixture.view.richTextView.activeTextInput === fixture.editText
            )
        }
    }

    @Test
    fun `press in a cell whose binding is stale is dropped`() {
        withFixture(
            configJson = tableConfig(),
            documentJson = tableDocument(),
            tapFirstCell = true
        ) { fixture ->
            val input = fixture.view.richTextView.activeTextInput
            fixture.view.setInlineNodePressEnabled(true)
            val revisionBefore = fixture.adapter.baseDocumentRevision
            val documentEnd = requireNotNull(fixture.adapter.cachedScalarLength)

            assertNotNull(fixture.adapter.insertText(TYPED_TEXT, documentEnd))
            val context = "revision $revisionBefore -> ${fixture.adapter.baseDocumentRevision} " +
                describe(input)
            assertTrue(context, fixture.adapter.baseDocumentRevision > revisionBefore)

            tap(input, pointOverCharacter(input, nodeTextStart))
            idle()

            assertEquals("$context presses=${fixture.presses}", 0, fixture.presses.size)
        }
    }

    @Test
    fun `cell replacement that cuts a node is rejected and keeps the authoritative text`() {
        withFixture(
            configJson = tableConfig(),
            documentJson = tableDocument(),
            tapFirstCell = true
        ) { fixture ->
            val input = fixture.view.richTextView.activeTextInput
            assertTrue("the first cell must be active", input !== fixture.editText)
            val renderedText = input.text.toString()
            val documentBefore = fixture.adapter.documentJson()

            input.runWithTransientInputMutationGuard {
                input.text.replace(1, nodeTextStart, REPLACEMENT_TEXT)
                true
            }
            input.insertPlainTextRangeInRust(1, nodeTextStart, REPLACEMENT_TEXT)
            assertEquals(
                "restored as the rejection returns ${describe(input)}",
                renderedText,
                input.text.toString()
            )
            idle()

            val active = fixture.view.richTextView.activeTextInput
            val context = "${describe(active)} document=${fixture.adapter.documentJson()} " +
                "trace=${input.imeTraceSnapshotForTesting()}"
            assertEquals(context, documentBefore, fixture.adapter.documentJson())
            assertEquals(context, renderedText, active.text.toString())
            assertEquals(context, nodeStart..nodeEnd - 1, nodeRange(active))
        }
    }

    @Test
    fun `select all over more nodes than the action pool offers the first nodes in order`() {
        val nodeLabels = (0..PINNED_PRESS_ACTION_LIMIT).map { "$MANY_NODES_LABEL_PREFIX$it" }
        withFixture(documentJson = manyNodesDocument(nodeLabels)) { fixture ->
            val editText = fixture.editText
            fixture.view.setInlineNodePressEnabled(true)
            assertEquals(PINNED_PRESS_ACTION_LIMIT, INLINE_NODE_PRESS_ACTION_LIMIT)
            editText.setSelection(0, editText.text.length)

            val actions = accessibilityNodeInfo(editText).actionList
                .filter { it.label?.toString() in nodeLabels }
            val context = "actions=${actions.map { it.id to it.label }} ${describe(editText)}"
            assertEquals(
                context,
                nodeLabels.take(PINNED_PRESS_ACTION_LIMIT),
                actions.map { it.label.toString() }
            )
            assertEquals(context, actions.size, actions.map { it.id }.toSet().size)

            assertTrue(context, editText.performAccessibilityAction(actions.last().id, null))
            idle()

            assertEquals(context, 1, fixture.presses.size)
            assertEquals(
                context,
                nodeLabels[PINNED_PRESS_ACTION_LIMIT - 1],
                fixture.presses.single()["text"]
            )
        }
    }

    @Test
    fun `adapter drops a not applicable replacement but returns a filtered no-op`() {
        withFixture(configJson = filteredTagConfig()) { fixture ->
            val adapter = fixture.adapter
            val documentBefore = adapter.documentJson()

            val filteredNoOp = adapter.replaceTextRange(0, 1, REPLACEMENT_TEXT)
            val noOpContext = "update=$filteredNoOp document=${adapter.documentJson()}"
            assertNotNull(noOpContext, filteredNoOp)
            assertEquals(noOpContext, documentBefore, adapter.documentJson())

            val cutsNode = adapter.replaceTextRange(1, nodeTextStart, ALLOWED_DIGIT)
            val cutContext = "update=$cutsNode document=${adapter.documentJson()}"
            assertNull(cutContext, cutsNode)
            assertEquals(cutContext, documentBefore, adapter.documentJson())
        }
    }

    @Test
    fun `document without inline nodes has no hit and no press action`() {
        withFixture(documentJson = plainDocument()) { fixture ->
            val editText = fixture.editText
            fixture.view.setInlineNodePressEnabled(true)
            val point = pointOverCharacter(editText, 1)

            assertNull(editText.inlineNodeAt(point.first, point.second))
            editText.setSelection(1)
            assertTrue(nodeActions(editText).isEmpty())
            assertEquals(
                TEXT_BEFORE_NODE + TEXT_AFTER_NODE,
                accessibilityNodeInfo(editText).text.toString()
            )
        }
    }

    private fun withFixture(
        nodeText: String = NODE_TEXT,
        themeJson: String? = null,
        configJson: String = tagConfig(),
        documentJson: String = tagDocument(nodeText),
        tapFirstCell: Boolean = false,
        windowed: Boolean = false,
        block: (Fixture) -> Unit
    ) {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        if (windowed) {
            shadowOf(activity.getSystemService(AccessibilityManager::class.java)).setEnabled(true)
        }
        val created = UniffiEditorV2Backend.create(configJson, null) as EditorV2CallResult.Ok
        val adapter = requireNotNull(
            EditorV2Adapter.attach(
                UniffiEditorV2Backend,
                JSONObject(created.value).getString("editorId"),
                false
            )
        )
        val update = requireNotNull(adapter.setContentJson(documentJson)) {
            adapter.debugNotes.toString()
        }
        val token = EditorV2Registry.register(adapter)
        try {
            val expo = testExpoContext(activity)
            val view = NativeEditorExpoView(expo.context, expo.appContext)
            val presses = mutableListOf<Map<String, Any>>()
            view.onInlineNodePressForTesting = { presses += it }
            view.onFocusChangeForTesting = {}
            view.onAddonEventForTesting = {}
            view.onEditorReadyForTesting = {}
            view.onEditorUpdateForTesting = {}
            view.onSelectionChangeForTesting = {}
            view.onContentHeightChangeForTesting = {}
            view.onAtomLayoutForTesting = {}
            view.onTableSelectionGeometryForTesting = {}
            val host = FrameLayout(activity)
            activity.setContentView(host)
            host.addView(view, FrameLayout.LayoutParams(VIEW_WIDTH_PX, VIEW_HEIGHT_PX))
            view.setAttachedToNativeWindowForTesting(true)
            themeJson?.let(view::setThemeJson)
            view.setEditorId(token)
            view.richTextView.editorEditText.applyUpdateJSON(update)
            assertEquals(
                "trace=${view.richTextView.editorEditText.imeTraceSnapshotForTesting()}",
                JSONObject(update).getString("documentVersion"),
                view.richTextView.editorEditText.lastAppliedDocumentVersion
            )
            layoutView(view)
            if (tapFirstCell) {
                tapFirstTableCell(view)
                idle()
            }
            block(Fixture(view, adapter, presses))
        } finally {
            EditorV2Registry.remove(adapter.editorId)
            adapter.destroy()
        }
    }

    private fun layoutView(view: NativeEditorExpoView) {
        for (target in listOf<View>(view, view.richTextView)) {
            target.measure(
                View.MeasureSpec.makeMeasureSpec(VIEW_WIDTH_PX, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(VIEW_HEIGHT_PX, View.MeasureSpec.EXACTLY)
            )
            target.layout(0, 0, VIEW_WIDTH_PX, VIEW_HEIGHT_PX)
        }
    }

    private fun tapFirstTableCell(view: NativeEditorExpoView) {
        object : NativeEditorExpoViewTestSupport() {
            fun tapFirst() = tapCell(view, 0)
        }.tapFirst()
    }

    private fun tapInactiveCellNode(view: NativeEditorExpoView): Boolean {
        val canvas = tableCanvas(view)
        val table = requireNotNull(canvas.preparedLayout?.blocks?.singleOrNull())
        val surface = requireNotNull(table.tableSurface)
        val cell = surface.cells.single { it.sourceIndex == 0 }
        val piece = requireNotNull(
            cell.content.blocks.flatMap { it.fragments }
                .singleOrNull { it.kind == PreparedProseFragmentKind.INLINE_NODE }
                ?.inlineNodePiece
        ) { "the inactive cell draws a node box: ${cell.content.blocks}" }
        val bounds = requireNotNull(table.tableBounds)
        val frame = surface.frameOfCell(cell)
        val origin = Rect(0, 0, 1, 1)
        view.richTextView.offsetDescendantRectToMyCoords(canvas, origin)
        val x = origin.left + bounds.left + frame.left + cell.contentOrigin.first +
            piece.bounds.centerX()
        val y = origin.top + bounds.top + frame.top + cell.contentOrigin.second +
            piece.bounds.centerY()
        val down = MotionEvent.obtain(0L, 0L, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(0L, TAP_DURATION_MS, MotionEvent.ACTION_UP, x, y, 0)
        return try {
            view.richTextView.dispatchTouchEvent(down) && view.richTextView.dispatchTouchEvent(up)
        } finally {
            down.recycle()
            up.recycle()
        }
    }

    private fun tableCanvas(view: NativeEditorExpoView): PreparedProseDrawingView =
        object : NativeEditorExpoViewTestSupport() {
            fun canvas() = laidOutTableCanvas(view)
        }.canvas()

    private fun layoutWindow(view: NativeEditorExpoView) {
        val window = view.rootView
        window.measure(
            View.MeasureSpec.makeMeasureSpec(VIEW_WIDTH_PX, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(VIEW_HEIGHT_PX, View.MeasureSpec.EXACTLY)
        )
        window.layout(0, 0, VIEW_WIDTH_PX, VIEW_HEIGHT_PX)
        layoutView(view)
        tableCanvas(view)
    }

    private fun canvasCellNodeProbe(
        view: NativeEditorExpoView
    ): Pair<PreparedProseDrawingView, Pair<Float, Float>> {
        val canvas = tableCanvas(view)
        val cell = canvas.presentedTableCells().single { it.sourceIndex == 0 }
        val piece = requireNotNull(
            cell.content.blocks.flatMap { it.fragments }
                .singleOrNull { it.kind == PreparedProseFragmentKind.INLINE_NODE }
                ?.inlineNodePiece
        ) { "the cell lays out a node box: ${cell.content.blocks}" }
        return canvas to (
            cell.contentBounds.left + piece.bounds.left + INSIDE_DISTANCE_PX to
                cell.contentBounds.top + piece.bounds.centerY()
            )
    }

    private fun pixel(view: View, point: Pair<Float, Float>): Int {
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        return try {
            view.draw(Canvas(bitmap))
            bitmap.getPixel(point.first.toInt(), point.second.toInt())
        } finally {
            bitmap.recycle()
        }
    }

    private fun assertCellNodePayload(
        fixture: Fixture,
        payload: Map<String, Any>,
        context: String
    ) {
        assertEquals(context, TAG_NODE_TYPE, payload["nodeType"])
        assertEquals(context, CELL_NODE_DOC_POS, payload["docPos"])
        assertEquals(context, TAG_ATTRS_JSON, payload["attrsJson"])
        assertEquals(context, NODE_TEXT, payload["text"])
        assertEquals(context, fixture.adapter.editorId, payload["editorId"])
        assertEquals(
            context,
            fixture.adapter.baseDocumentRevision.toString(),
            payload["documentRevision"]
        )
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    private fun tap(editText: EditorEditText, point: Pair<Float, Float>) {
        dispatch(editText, 0L, MotionEvent.ACTION_DOWN, point)
        dispatch(editText, TAP_DURATION_MS, MotionEvent.ACTION_UP, point)
    }

    private fun doubleTap(editText: EditorEditText, point: Pair<Float, Float>) {
        dispatch(editText, 0L, MotionEvent.ACTION_DOWN, point)
        dispatch(editText, TAP_DURATION_MS, MotionEvent.ACTION_UP, point)
        dispatch(editText, DOUBLE_TAP_SECOND_DOWN_MS, MotionEvent.ACTION_DOWN, point)
        dispatch(
            editText,
            DOUBLE_TAP_SECOND_DOWN_MS + TAP_DURATION_MS,
            MotionEvent.ACTION_UP,
            point
        )
    }

    private fun longPress(editText: EditorEditText, point: Pair<Float, Float>) {
        dispatch(editText, 0L, MotionEvent.ACTION_DOWN, point)
        shadowOf(Looper.getMainLooper()).idleFor(
            java.time.Duration.ofMillis(
                android.view.ViewConfiguration.getLongPressTimeout().toLong() * 2
            )
        )
        dispatch(
            editText,
            android.view.ViewConfiguration.getLongPressTimeout().toLong() * 2,
            MotionEvent.ACTION_UP,
            point
        )
    }

    private fun dragEndHandle(editText: EditorEditText, to: Int) {
        val handle = requireNotNull(EditText(editText.context).textSelectHandleRight)
        val end = editText.selectionEnd
        val layout = editText.layout
        val bottom = CaretGeometry.verticalBounds(layout, end, editText.paint, editText.text).bottom
        val downX = editText.totalPaddingLeft + layout.getPrimaryHorizontal(end) +
            handle.intrinsicWidth / HANDLE_HOTSPOT_DIVISOR - editText.scrollX
        val y = editText.totalPaddingTop + bottom + handle.intrinsicHeight / HALF - editText.scrollY
        val delta = layout.getPrimaryHorizontal(to) - layout.getPrimaryHorizontal(end)
        dispatch(editText, 0L, MotionEvent.ACTION_DOWN, downX to y)
        dispatch(editText, HANDLE_MOVE_MS, MotionEvent.ACTION_MOVE, downX + delta to y)
        dispatch(editText, HANDLE_UP_MS, MotionEvent.ACTION_UP, downX + delta to y)
    }

    private fun pressShifted(editText: EditorEditText, keyCode: Int) {
        val event = KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, keyCode, 0, KeyEvent.META_SHIFT_ON)
        assertTrue("key $keyCode ${describe(editText)}", editText.onKeyDown(keyCode, event))
    }

    private fun dispatch(
        editText: EditorEditText,
        time: Long,
        action: Int,
        point: Pair<Float, Float>
    ) {
        val event = MotionEvent.obtain(0L, time, action, point.first, point.second, 0)
        try {
            editText.onTouchEvent(event)
        } finally {
            event.recycle()
        }
    }

    private fun pointOverCharacter(editText: EditorEditText, index: Int): Pair<Float, Float> {
        val layout = editText.layout
        val line = layout.getLineForOffset(index)
        val x = (layout.getPrimaryHorizontal(index) + layout.getPrimaryHorizontal(index + 1)) / HALF
        val y = (layout.getLineTop(line) + layout.getLineBottom(line)) / HALF
        return editText.totalPaddingLeft + x - editText.scrollX to
            editText.totalPaddingTop + y - editText.scrollY
    }

    private fun viewPieces(editText: EditorEditText): List<RectF> =
        (editText.layout as EditorDocumentLayout).drawnInlineNodePiecesForTesting.map {
            RectF(it.bounds).apply {
                offset(
                    (editText.totalPaddingLeft - editText.scrollX).toFloat(),
                    (editText.totalPaddingTop - editText.scrollY).toFloat()
                )
            }
        }

    private fun nodeRange(editText: EditorEditText): IntRange {
        val text = editText.text
        val spans = text.getSpans(0, text.length, EditorInlineNodeSpan::class.java)
        assertEquals(describe(editText), 1, spans.size)
        return text.getSpanStart(spans.single()) until text.getSpanEnd(spans.single())
    }

    private fun accessibilityNodeInfo(editText: EditorEditText): AccessibilityNodeInfo =
        AccessibilityNodeInfo(editText).also(editText::onInitializeAccessibilityNodeInfo)

    private fun nodeActions(
        editText: EditorEditText
    ): List<AccessibilityNodeInfo.AccessibilityAction> =
        accessibilityNodeInfo(editText).actionList.filter { it.label?.toString() == NODE_TEXT }

    private fun engineSelection(fixture: Fixture): Pair<Int, Int> {
        val render = UniffiEditorV2Backend.renderUpdate(fixture.adapter.editorId, null, null)
            as EditorV2CallResult.Ok
        val selection = JSONObject(render.value).getJSONObject("selection")
        return selection.getInt("anchor") to selection.getInt("head")
    }

    private fun nodeTexts(fixture: Fixture): List<String> {
        val texts = mutableListOf<String>()
        fun walk(node: JSONObject) {
            if (node.optString("type") == TAG_NODE_TYPE) {
                val content = node.optJSONArray("content") ?: JSONArray()
                texts += (0 until content.length()).joinToString("") {
                    content.getJSONObject(it).optString("text")
                }
                assertEquals("node attrs $node", TAG_ID, node.getJSONObject("attrs").getInt("id"))
            }
            val children = node.optJSONArray("content") ?: return
            for (index in 0 until children.length()) walk(children.getJSONObject(index))
        }
        walk(JSONObject(requireNotNull(fixture.adapter.documentJson())))
        return texts
    }

    private fun describe(editText: EditorEditText): String {
        val layout = editText.layout
        val lines = (0 until layout.lineCount).joinToString { line ->
            "${layout.getLineStart(line)}..${layout.getLineEnd(line)}@${layout.getLineTop(line)}"
        }
        return "text=${editText.text.toString().escaped()} selection=" +
            "${editText.selectionStart}..${editText.selectionEnd} focused=${editText.hasFocus()} " +
            "size=${editText.width}x${editText.height} padding=${editText.totalPaddingLeft}," +
            "${editText.totalPaddingTop} scroll=${editText.scrollX},${editText.scrollY} " +
            "layoutWidth=${layout.width} lines=[$lines]"
    }

    private fun String.escaped(): String = map {
        if (it.code in ASCII_PRINTABLE) it.toString() else "\\u%04X".format(it.code)
    }.joinToString("")

    private fun tagConfig(): String = JSONObject()
        .put("initialization", JSONObject().put("type", "localEmpty"))
        .put(
            "schema",
            JSONObject()
                .put(
                    "nodes",
                    JSONArray()
                        .put(node("doc", "block+", "doc"))
                        .put(node("paragraph", "inline*", "textBlock").put("group", "block"))
                        .put(node("text", "", "text").put("group", "inline"))
                        .put(tagNode())
                )
                .put("marks", JSONArray().put(JSONObject().put("name", "bold")))
        )
        .toString()

    private fun filteredTagConfig(): String = JSONObject(tagConfig())
        .put("policy", JSONObject().put("inputFilter", DIGIT_INPUT_FILTER))
        .toString()

    private fun manyNodesDocument(nodeLabels: List<String>): String {
        val content = JSONArray()
        nodeLabels.forEach { label ->
            content.put(textNode(TEXT_BEFORE_NODE)).put(
                JSONObject()
                    .put("type", TAG_NODE_TYPE)
                    .put("attrs", JSONObject().put("id", TAG_ID))
                    .put("content", JSONArray().put(textNode(label)))
            )
        }
        return JSONObject()
            .put("type", "doc")
            .put(
                "content",
                JSONArray().put(JSONObject().put("type", "paragraph").put("content", content))
            )
            .toString()
    }

    private fun tableConfig(): String = JSONObject(MOUNTED_TABLE_EDITOR_CONFIG).also { config ->
        config.getJSONObject("schema").getJSONArray("nodes").put(tagNode())
    }.toString()

    private fun node(name: String, content: String, role: String): JSONObject =
        JSONObject().put("name", name).put("content", content).put("role", role)

    private fun tagNode(): JSONObject = node(TAG_NODE_TYPE, "inline*", "inline")
        .put("group", "inline")
        .put("attrs", JSONObject().put("id", JSONObject().put("default", JSONObject.NULL)))

    private fun tagParagraph(nodeText: String): JSONObject = JSONObject()
        .put("type", "paragraph")
        .put(
            "content",
            JSONArray()
                .put(textNode(TEXT_BEFORE_NODE))
                .put(
                    JSONObject()
                        .put("type", TAG_NODE_TYPE)
                        .put("attrs", JSONObject().put("id", TAG_ID))
                        .put("content", JSONArray().put(textNode(nodeText)))
                )
                .put(textNode(TEXT_AFTER_NODE))
        )

    private fun tagDocument(nodeText: String): String = JSONObject()
        .put("type", "doc")
        .put("content", JSONArray().put(tagParagraph(nodeText)))
        .toString()

    private fun plainDocument(): String = JSONObject()
        .put("type", "doc")
        .put(
            "content",
            JSONArray().put(
                JSONObject()
                    .put("type", "paragraph")
                    .put("content", JSONArray().put(textNode(TEXT_BEFORE_NODE + TEXT_AFTER_NODE)))
            )
        )
        .toString()

    private fun tableDocument(): String = JSONObject()
        .put("type", "doc")
        .put(
            "content",
            JSONArray()
                .put(
                    JSONObject().put("type", "table").put(
                        "content",
                        JSONArray().put(
                            JSONObject().put("type", "table_row").put(
                                "content",
                                JSONArray().put(
                                    JSONObject().put("type", "table_cell")
                                        .put("content", JSONArray().put(tagParagraph(NODE_TEXT)))
                                )
                            )
                        )
                    )
                )
                .put(
                    JSONObject().put("type", "paragraph")
                        .put("content", JSONArray().put(textNode(TEXT_AFTER_NODE)))
                )
        )
        .toString()

    private fun textNode(text: String): JSONObject =
        JSONObject().put("type", "text").put("text", text)

    private fun paddedThemeJson(): String = themeJson(
        JSONObject()
            .put("paddingLeft", HORIZONTAL_PADDING)
            .put("paddingRight", HORIZONTAL_PADDING)
            .put("paddingTop", VERTICAL_PADDING)
            .put("paddingBottom", VERTICAL_PADDING)
    )

    private fun opaqueBoxThemeJson(): String = themeJson(
        JSONObject()
            .put("backgroundColor", NODE_COLOR)
            .put("paddingLeft", HORIZONTAL_PADDING)
            .put("paddingRight", HORIZONTAL_PADDING)
    )

    private fun styledNodeThemeJson(): String =
        themeJson(JSONObject().put("color", NODE_COLOR).put("fontSize", NODE_FONT_SIZE))

    private fun themeJson(style: JSONObject): String = JSONObject()
        .put("version", 1)
        .put("inlineNodes", JSONObject().put(TAG_NODE_TYPE, style))
        .toString()

    private companion object {
        val ASCII_PRINTABLE = 0x20..0x7E
    }
}
