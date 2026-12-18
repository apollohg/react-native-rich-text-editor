package com.apollohg.editor

import android.app.Activity
import android.os.Looper
import android.view.inputmethod.EditorInfo
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
internal class EditorInputConnectionFinishSelectionTest : EditorInputConnectionTestFixture() {
    @Test
    fun `finishing an unchanged composing word keeps select all`() {
        withParagraphs { harness, input ->
            val revision = harness.adapter.baseDocumentRevision
            assertTrue(input.setComposingRegion(WORD_START, WORD_END))
            assertTrue(harness.editText.onTextContextMenuItem(android.R.id.selectAll))

            finishComposition(input)

            assertSelection(harness, 0, TEXT.length)
            assertEquals(TEXT, harness.editText.text.toString())
            assertEquals(revision, harness.adapter.baseDocumentRevision)
            assertReplacingTheSelectionLeaves(harness, input, "<p>$REPLACEMENT</p>")
        }
    }

    @Test
    fun `finishing a newly typed word keeps select all`() {
        withParagraphs { harness, input ->
            harness.editText.setSelection(WORD_END)
            assertTrue(input.setComposingText(TYPED, 1))
            assertTrue(harness.editText.onTextContextMenuItem(android.R.id.selectAll))

            finishComposition(input)

            assertEquals(TYPED_HTML, harness.adapter.documentHtml())
            assertSelection(harness, 0, TEXT.length + TYPED.length)
            assertReplacingTheSelectionLeaves(harness, input, "<p>$REPLACEMENT</p>")
        }
    }

    @Test
    fun `finishing an unchanged composing word keeps a caret placed elsewhere`() {
        withParagraphs { harness, input ->
            assertTrue(input.setComposingRegion(WORD_START, WORD_END))
            harness.editText.setSelection(SECOND_PARAGRAPH_START)

            finishComposition(input)

            assertSelection(harness, SECOND_PARAGRAPH_START, SECOND_PARAGRAPH_START)
            assertReplacingTheSelectionLeaves(
                harness,
                input,
                "<p>$FIRST</p><p>$REPLACEMENT$SECOND</p>"
            )
        }
    }

    @Test
    fun `finishing a newly typed word keeps a backward selection after it`() {
        withParagraphs { harness, input ->
            harness.editText.setSelection(WORD_END)
            assertTrue(input.setComposingText(TYPED, 1))
            val anchor = TEXT.length + TYPED.length
            val head = SECOND_PARAGRAPH_START + TYPED.length
            harness.editText.setSelection(anchor, head)

            finishComposition(input)

            assertEquals(TYPED_HTML, harness.adapter.documentHtml())
            assertSelection(harness, anchor, head)
            assertReplacingTheSelectionLeaves(
                harness,
                input,
                "<p>$FIRST$TYPED</p><p>$REPLACEMENT</p>"
            )
        }
    }

    @Test
    fun `finishing a newly typed word keeps the selection toolbar open`() {
        withParagraphs { harness, input ->
            val editText = harness.editText
            editText.setSelection(WORD_END)
            assertTrue(input.setComposingText(TYPED, 1))
            assertTrue(editText.onTextContextMenuItem(android.R.id.selectAll))
            editText.interaction.startSelectionActionMode()
            val toolbar = requireNotNull(editText.selectionActionMode)

            finishComposition(input)

            assertSelection(harness, 0, TEXT.length + TYPED.length)
            assertSame(
                "the toolbar must survive the render; trace=${editText.imeTraceSnapshotForTesting()}",
                toolbar,
                editText.selectionActionMode
            )
        }
    }

    @Test
    fun `preparing a command during composition reports the kept selection`() {
        withParagraphs { harness, input ->
            harness.editText.setSelection(WORD_END)
            assertTrue(input.setComposingText(TYPED, 1))
            assertTrue(harness.editText.onTextContextMenuItem(android.R.id.selectAll))

            val preparation = harness.editText.prepareForExternalEditorCommand()

            assertTrue(preparation.ready)
            val update = requireNotNull(preparation.updateJSON)
            assertEquals(TYPED_HTML, harness.adapter.documentHtml())
            val selection = JSONObject(update).getJSONObject("selection")
            val expectedHead = (TEXT + TYPED).let { it.codePointCount(0, it.length) }
            assertEquals(
                "command update selection $selection",
                0 to expectedHead,
                selection.getInt("anchorScalar") to selection.getInt("headScalar")
            )
            assertTrue(harness.editText.applyUpdateJSON(update))
            assertEquals("$FIRST$TYPED\n$SECOND", harness.editText.text.toString())
            assertSelection(harness, 0, TEXT.length + TYPED.length)
        }
    }

    @Test
    fun `finishing a newly typed word beside a table keeps the selection`() = withMountedEditorView(
        MOUNTED_TABLE_DOCUMENT,
        MOUNTED_TABLE_EDITOR_CONFIG,
        windowed = true
    ) { view, adapter, _ ->
        val editText = view.editorEditText
        assertTrue(editText.requestFocus())
        val input = requireNotNull(editText.onCreateInputConnection(EditorInfo()))
        val start = editText.text.indexOf(AFTER_TABLE)
        val end = start + AFTER_TABLE.length
        editText.setSelection(end)
        assertTrue(input.setComposingText(TYPED, 1))
        editText.setSelection(start, end)

        assertTrue(input.finishComposingText())
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(AFTER_TABLE + TYPED, editText.text.substring(start))
        assertEquals(
            "visible selection; trace=${editText.imeTraceSnapshotForTesting()}",
            start to end,
            editText.selectionStart to editText.selectionEnd
        )
        assertTrue(input.commitText(REPLACEMENT, 1))
        shadowOf(Looper.getMainLooper()).idle()
        val paragraph = JSONObject(requireNotNull(adapter.documentJson()))
            .getJSONArray("content").getJSONObject(1)
        assertEquals(
            REPLACEMENT + TYPED,
            paragraph.getJSONArray("content").getJSONObject(0).getString("text")
        )
    }

    private fun withParagraphs(
        block: (RealExternalCompositionHarness, EditorInputConnection) -> Unit
    ) {
        val harness = realExternalCompositionHarness(FIRST)
        val activity = Robolectric.buildActivity(Activity::class.java).setup()
        activity.get().setContentView(harness.editText)
        assertTrue(harness.editText.requestFocus())
        try {
            val update = requireNotNull(
                harness.adapter.setContentHtml("<p>$FIRST</p><p>$SECOND</p>")
            )
            assertTrue(harness.editText.applyUpdateJSON(update, notifyListener = false))
            assertEquals(TEXT, harness.editText.text.toString())
            harness.editText.setSelection(WORD_END)
            val input = requireNotNull(harness.editText.onCreateInputConnection(EditorInfo()))
                as EditorInputConnection
            shadowOf(Looper.getMainLooper()).idle()
            harness.editText.clearImeTraceForTesting()
            block(harness, input)
        } finally {
            harness.editText.cancelDeferredRustUpdateApplication()
            harness.adapter.destroy()
            activity.pause().stop().destroy()
        }
    }

    private fun finishComposition(input: EditorInputConnection) {
        assertTrue(input.finishComposingText())
        shadowOf(Looper.getMainLooper()).idle()
    }

    private fun assertSelection(harness: RealExternalCompositionHarness, anchor: Int, head: Int) {
        val text = harness.editText.text.toString()
        val trace = harness.editText.imeTraceSnapshotForTesting()
        assertEquals(
            "visible selection; trace=$trace",
            anchor to head,
            harness.editText.selectionStart to harness.editText.selectionEnd
        )
        val render = UniffiEditorV2Backend.renderUpdate(harness.editorId, null, null)
            as EditorV2CallResult.Ok
        val selection = JSONObject(render.value).getJSONObject("selection")
        assertEquals(
            "engine selection $selection; trace=$trace",
            text.codePointCount(0, anchor) to text.codePointCount(0, head),
            selection.getInt("anchorScalar") to selection.getInt("headScalar")
        )
    }

    private fun assertReplacingTheSelectionLeaves(
        harness: RealExternalCompositionHarness,
        input: EditorInputConnection,
        expectedHtml: String
    ) {
        assertTrue(input.commitText(REPLACEMENT, 1))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(expectedHtml, harness.adapter.documentHtml())
    }

    private companion object {
        const val AFTER_TABLE = "after"
        const val FIRST = "L😀 word"
        const val SECOND = "second"
        const val TEXT = "$FIRST\n$SECOND"
        const val TYPED = "ing"
        const val TYPED_HTML = "<p>$FIRST$TYPED</p><p>$SECOND</p>"
        const val REPLACEMENT = "X"
        const val WORD_END = FIRST.length
        const val WORD_START = WORD_END - 4
        const val SECOND_PARAGRAPH_START = FIRST.length + 1
    }
}
