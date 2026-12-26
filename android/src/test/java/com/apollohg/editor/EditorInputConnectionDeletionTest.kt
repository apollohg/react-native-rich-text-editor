package com.apollohg.editor
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.AbsoluteSizeSpan
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.CompletionInfo
import android.view.inputmethod.CorrectionInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
internal class EditorInputConnectionDeletionTest : EditorInputConnectionTestFixture() {
    @Test
    fun `optimistic heading shortcut keeps the suffix and backspace restores the trigger once`() =
        withMarkdownInput("##rest") { harness, input ->
            val editor = harness.editText
            val adapter = harness.adapter
            editor.setSelection("##".length)
            val before = adapter.backendEnvelopeCallCountForTesting
            assertTrue(input.commitText(" ", 1))
            assertEquals("<h2>rest</h2>", adapter.documentHtml())
            assertEquals("rest", editor.text.toString())
            assertEquals(0, editor.selectionStart)
            assertEquals(0, editor.selectionEnd)
            assertEquals(before + 1, adapter.backendEnvelopeCallCountForTesting)

            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals("<p>## rest</p>", adapter.documentHtml())
            assertEquals("## rest", editor.authorizedTextForTesting())
            assertEquals("## ".length, editor.selectionStart)
            assertEquals(before + 2, adapter.backendEnvelopeCallCountForTesting)
            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals("<p>##rest</p>", adapter.documentHtml())
            assertEquals(before + 3, adapter.backendEnvelopeCallCountForTesting)
        }

    @Test
    fun `backspace after a numbered shortcut converts a generated prefix back to literal text`() =
        withMarkdownInput("7.rest") { harness, input ->
            val editor = harness.editText
            editor.setSelection("7.".length)
            assertTrue(input.commitText(" ", 1))
            assertTrue(editor.renderedRangeContainsGeneratedStructure(0, editor.selectionStart))
            assertEquals("rest", input.getTextAfterCursor("rest".length, 0).toString())

            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals("<p>7. rest</p>", harness.adapter.documentHtml())
            assertEquals("7. rest", editor.text.toString())
            assertEquals("7. ".length, editor.selectionStart)
            assertFalse(editor.renderedRangeContainsGeneratedStructure(0, editor.selectionStart))
        }

    @Test
    fun `composed shortcut replaces a selection before the next IME operation`() =
        withMarkdownInput("Hi world today") { harness, input ->
            val editor = harness.editText
            val adapter = harness.adapter
            val expression = "**😀a**"
            editor.setSelection("Hi ".length, "Hi world".length)
            val before = adapter.backendEnvelopeCallCountForTesting
            assertTrue(input.setComposingText(expression, 1))
            assertEquals("<p>Hi world today</p>", adapter.documentHtml())
            assertTrue(input.commitText(expression, 0))
            assertEquals(before + 1, adapter.backendEnvelopeCallCountForTesting)
            assertEquals("<p>Hi <strong>😀a</strong> today</p>", adapter.documentHtml())
            assertEquals("Hi 😀a today", editor.text.toString())
            assertEquals("Hi 😀a".length, editor.selectionStart)
            assertEquals(editor.selectionStart, editor.selectionEnd)
            assertFalse(editor.hasDeferredRustUpdateApplicationForTesting())

            assertTrue(input.deleteSurroundingTextInCodePoints(1, 0))
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("Hi $expression today", editor.text.toString())
            assertEquals("<p>Hi $expression today</p>", adapter.documentHtml())
            assertEquals("Hi $expression".length, editor.selectionStart)
            assertSame(input, editor.activeInputConnection)
        }

    @Test
    fun `hardware backspace restores external composition syntax before grapheme deletion`() =
        withMarkdownInput("word") { harness, input ->
            val editor = harness.editText
            val session = "speech-markdown"
            val expression = "**e\u0301**"
            editor.setSelection(0, editor.text.length)
            editor.beginExternalTextComposition(session)
            editor.updateExternalTextComposition(session, expression)
            assertEquals("<p>word</p>", harness.adapter.documentHtml())
            editor.commitExternalTextComposition(session, expression)
            assertEquals("e\u0301", editor.text.toString())

            assertTrue(input.sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL)))
            assertEquals("<p>$expression</p>", harness.adapter.documentHtml())
            assertEquals(expression, editor.text.toString())
            assertEquals(expression.length, editor.selectionStart)
        }

    @Test
    fun `typing after an inline shortcut ends bold and disarms shortcut backspace`() =
        withMarkdownInput("**abc*") { harness, input ->
            val editor = harness.editText
            val adapter = harness.adapter
            editor.setSelection(editor.text.length)
            assertTrue(input.commitText("*", 1))
            assertEquals("abc", editor.text.toString())
            val before = adapter.backendEnvelopeCallCountForTesting
            assertTrue(input.commitText("!", 1))
            assertEquals("<p><strong>abc</strong>!</p>", adapter.documentHtml())
            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals(before + 2, adapter.backendEnvelopeCallCountForTesting)
            assertEquals("<p><strong>abc</strong></p>", adapter.documentHtml())
            assertEquals("abc", editor.text.toString())
        }

    @Test
    fun `moving away from the input rule caret and back leaves a single normal delete`() =
        withMarkdownInput("") { harness, input ->
            val adapter = harness.adapter
            assertTrue(input.commitText("**abc**", 1))
            assertEquals("abc", harness.editText.text.toString())
            assertTrue(input.setSelection(0, 0))
            assertTrue(input.setSelection("abc".length, "abc".length))
            val before = adapter.backendEnvelopeCallCountForTesting

            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals(before + 1, adapter.backendEnvelopeCallCountForTesting)
            assertEquals("<p><strong>ab</strong></p>", adapter.documentHtml())
            assertEquals("ab", harness.editText.text.toString())
        }

    @Test
    fun `IME caret echo keeps a shortcut reversible for one grapheme but not a word`() {
        withMarkdownInput("") { harness, input ->
            val emoji = "😀"
            val expression = "**$emoji**"
            assertTrue(input.commitText(expression, 1))
            assertEquals(emoji, harness.editText.text.toString())
            harness.editText.syncCurrentSelectionToRust()
            assertTrue(input.deleteSurroundingText(emoji.length, 0))
            assertEquals(expression, harness.editText.text.toString())
        }
        withMarkdownInput("") { harness, input ->
            assertTrue(input.commitText("**abc**", 1))
            val before = harness.adapter.backendEnvelopeCallCountForTesting
            assertTrue(input.deleteSurroundingText("bc".length, 0))
            assertEquals(before + 1, harness.adapter.backendEnvelopeCallCountForTesting)
            assertEquals("<p><strong>a</strong></p>", harness.adapter.documentHtml())
        }
    }

    @Test
    fun `stale input rule falls through to deletion at the displayed caret`() =
        withMarkdownInput("") { harness, input ->
            val adapter = harness.adapter
            assertTrue(input.commitText("**abc**", 1))
            assertEquals("abc", harness.editText.text.toString())
            val moved = adapter.callWithEnvelope(adapter.selectionEnvelope(0, 0, "after")) {
                adapter.backend.setSelection(harness.editorId, it)
            }
            assertTrue(moved is EditorV2CallResult.Ok)
            val before = adapter.backendEnvelopeCallCountForTesting
            val rendersBefore = adapter.renderUpdateCallCountForTesting

            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals(before + 2, adapter.backendEnvelopeCallCountForTesting)
            assertEquals(rendersBefore + 1, adapter.renderUpdateCallCountForTesting)
            assertEquals("<p><strong>ab</strong></p>", adapter.documentHtml())
            assertEquals("ab", harness.editText.text.toString())
        }

    @Test
    fun `input rule restoration errors do not fall through to deletion`() {
        val rejected = EditorV2Error("operation", "MUTATION_REJECTED", "rejected")
        val backend = object : EditorV2Backend by UniffiEditorV2Backend {
            override fun applyNativeIntent(
                editorId: String,
                requestJson: String
            ): EditorV2CallResult<String> {
                val intent = JSONObject(requestJson).getJSONObject("intent")
                if (intent.getString("type") == UNDO_INPUT_RULE_INTENT) {
                    return EditorV2CallResult.Err(rejected)
                }
                return UniffiEditorV2Backend.applyNativeIntent(editorId, requestJson)
            }
        }
        withMarkdownInput("", backend) { harness, input ->
            val errors = mutableListOf<EditorV2Error>()
            harness.adapter.onAutonomousError = errors::add
            assertTrue(input.commitText("**abc**", 1))
            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals(listOf(rejected), errors)
            assertEquals("<p><strong>abc</strong></p>", harness.adapter.documentHtml())
            assertEquals("abc", harness.editText.text.toString())
            assertEquals("abc".length, harness.editText.selectionStart)

            assertTrue(input.deleteSurroundingText(1, 0))
            assertEquals(listOf(rejected), errors)
            assertEquals("<p><strong>ab</strong></p>", harness.adapter.documentHtml())
        }
    }

    private fun withMarkdownInput(
        initialText: String,
        backend: EditorV2Backend = UniffiEditorV2Backend,
        block: (RealExternalCompositionHarness, InputConnection) -> Unit
    ) {
        val harness = realExternalCompositionHarness(
            initialText,
            MARKDOWN_CONFIG,
            backend = backend
        )
        try {
            block(harness, requireNotNull(harness.editText.onCreateInputConnection(EditorInfo())))
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `backspace at paragraph boundary stays equal to Rust render`() {
        val harness = structuredDeleteHarness("<p>Alpha</p><p>Beta</p>")
        try {
            harness.editText.setSelection("Alpha\n".length)
            val inputConnection = harness.editText.onCreateInputConnection(EditorInfo())!!

            assertTrue(inputConnection.deleteSurroundingText(1, 0))
            shadowOf(Looper.getMainLooper()).idle()

            assertEquals(harness.expectedText(), harness.editText.text.toString())
            assertEquals("AlphaBeta", harness.editText.text.toString())
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `backspace that empties a paragraph patches only that paragraph`() {
        for (html in listOf(
            "<p>x</p><p>Beta</p>",
            "<p>Alpha</p><p>x</p><p>Beta</p>",
            "<p>Alpha</p><p>x</p>"
        )) {
            val harness = structuredDeleteHarness(html)
            try {
                val editText = harness.editText
                editText.captureApplyUpdateTraceForTesting = true
                editText.setSelection(editText.text.toString().indexOf(EMPTIED_TEXT) + 1)
                val inputConnection = editText.onCreateInputConnection(EditorInfo())!!

                assertTrue(inputConnection.deleteSurroundingText(1, 0))

                assertEquals(html, harness.expectedText(), editText.text.toString())
                assertTrue(
                    "$html: emptying a paragraph must patch it, not rebuild the document",
                    requireNotNull(editText.lastApplyUpdateTrace()).usedPatch
                )
                assertSame(html, inputConnection, editText.activeInputConnection)

                assertTrue(inputConnection.commitText(REFILLED_TEXT, 1))

                assertEquals(html, harness.expectedText(), editText.text.toString())
                assertTrue(
                    "$html: refilled text keeps the rendered paragraph",
                    editText.text.toString().contains(REFILLED_TEXT)
                )
            } finally {
                harness.adapter.destroy()
            }
        }
    }

    @Test
    fun `ordinary backspace applies its accepted render and preserves the input session`() {
        val harness = structuredDeleteHarness("<p>Alpha</p>")
        try {
            val listener = RecordingEditorListener()
            val renderingListener = requireNotNull(harness.editText.editorListener)
            harness.editText.editorListener =
                object : EditorEditText.EditorListener by renderingListener {
                    override fun onEditorUpdate(updateJSON: String) {
                        renderingListener.onEditorUpdate(updateJSON)
                        listener.onEditorUpdate(updateJSON)
                    }
                }
            harness.editText.setSelection(5)
            val inputConnection = harness.editText.onCreateInputConnection(EditorInfo())!!

            assertTrue(inputConnection.deleteSurroundingText(1, 0))

            assertFalse(harness.editText.hasDeferredRustUpdateApplicationForTesting())
            assertEquals("Alph", harness.editText.text.toString())
            assertEquals("Alph", harness.editText.authorizedTextForTesting())
            assertEquals(harness.expectedText(), harness.editText.text.toString())
            assertEquals(1, listener.receivedUpdates.size)
            assertSame(inputConnection, harness.editText.activeInputConnection)

            assertTrue(inputConnection.commitText("a", 1))

            assertEquals("Alpha", harness.editText.text.toString())
            assertEquals("Alpha", harness.editText.authorizedTextForTesting())
            assertEquals(harness.expectedText(), harness.editText.text.toString())
            assertEquals(5, harness.editText.selectionStart)
            assertEquals(5, harness.editText.selectionEnd)
            assertEquals(2, listener.receivedUpdates.size)
            assertSame(inputConnection, harness.editText.activeInputConnection)
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals(2, listener.receivedUpdates.size)
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `plain backspace does not authorize optimistic text before Rust accepts it`() {
        val harness = externalCompositionHarness("Alpha")
        try {
            val listener = RecordingEditorListener()
            harness.editText.editorListener = listener
            harness.editText.setSelection(5)
            harness.backend.nextRenderUpdateResult = EditorV2CallResult.Err(
                EditorV2Error("render", "RENDER_FAILED", "transient")
            )
            var authorizedDuringNativeIntent: String? = null
            harness.backend.onApplyNativeIntent = {
                authorizedDuringNativeIntent = harness.editText.authorizedTextForTesting()
            }
            val inputConnection = harness.editText.onCreateInputConnection(EditorInfo())!!

            assertTrue(inputConnection.deleteSurroundingText(1, 0))

            assertEquals("Alph", harness.editText.text.toString())
            assertEquals("Alpha", authorizedDuringNativeIntent)
            assertEquals("Alph", harness.editText.authorizedTextForTesting())
            shadowOf(Looper.getMainLooper()).idle()
            assertEquals("Alph", harness.editText.text.toString())
            assertEquals("Alph", harness.editText.authorizedTextForTesting())
            assertEquals(4, harness.editText.selectionStart)
            assertEquals(4, harness.editText.selectionEnd)
            assertEquals(1, listener.receivedUpdates.size)
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `plain backspace restores authoritative text when native intent is rejected`() {
        val harness = externalCompositionHarness("Alpha")
        try {
            harness.editText.setSelection(5)
            harness.backend.nextApplyNativeIntentResult = EditorV2CallResult.Err(
                EditorV2Error("operation", "MUTATION_REJECTED", "rejected")
            )
            val inputConnection = harness.editText.onCreateInputConnection(EditorInfo())!!

            assertTrue(inputConnection.deleteSurroundingText(1, 0))

            assertEquals("Alpha", harness.editText.text.toString())
            assertEquals("Alpha", harness.editText.authorizedTextForTesting())
            assertEquals(5, harness.editText.selectionStart)
            assertEquals(5, harness.editText.selectionEnd)
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `plain backspace adopts Rust selection when position epoch is recovered`() {
        val harness = externalCompositionHarness("Alpha")
        try {
            harness.editText.setSelection(5)
            val session = harness.backend.sessions.getValue(harness.editorId)
            session.anchor = 2
            session.head = 2
            session.positionEpochs.clear()
            val inputConnection = harness.editText.onCreateInputConnection(EditorInfo())!!

            assertTrue(inputConnection.deleteSurroundingText(1, 0))

            assertEquals("Alpha", harness.editText.text.toString())
            assertEquals("Alpha", harness.editText.authorizedTextForTesting())
            assertEquals(2, harness.editText.selectionStart)
            assertEquals(2, harness.editText.selectionEnd)
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `ordinary backspace after earlier generated separators stays equal to Rust render`() {
        val harness = structuredDeleteHarness(
            "<p>First</p><p>Second</p><p>Type a native mention here</p>"
        )
        try {
            val target = "native"
            val cursor = harness.editText.text.toString().indexOf(target) + target.length
            harness.editText.setSelection(cursor)
            val inputConnection = harness.editText.onCreateInputConnection(EditorInfo())!!

            assertTrue(inputConnection.deleteSurroundingText(1, 0))
            shadowOf(Looper.getMainLooper()).idle()

            assertEquals(harness.expectedText(), harness.editText.text.toString())
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `generated structural backspaces do not mutate native text optimistically`() {
        val listCases = listOf(
            """
            [
                {"type":"blockStart","nodeType":"listItem","depth":0,"listContext":{"ordered":false,"index":1,"total":1,"start":1,"isFirst":true,"isLast":true}},
                {"type":"blockStart","nodeType":"paragraph","depth":1},
                {"type":"textRun","text":"Item","marks":[]},
                {"type":"blockEnd"},
                {"type":"blockEnd"}
            ]
            """.trimIndent(),
            """
            [
                {"type":"blockStart","nodeType":"listItem","depth":0,"listContext":{"ordered":true,"index":1,"total":1,"start":1,"isFirst":true,"isLast":true}},
                {"type":"blockStart","nodeType":"paragraph","depth":1},
                {"type":"textRun","text":"Item","marks":[]},
                {"type":"blockEnd"},
                {"type":"blockEnd"}
            ]
            """.trimIndent(),
            """
            [
                {"type":"blockStart","nodeType":"taskItem","depth":0,"listContext":{"ordered":false,"index":1,"total":1,"start":1,"isFirst":true,"isLast":true,"kind":"task","checked":false}},
                {"type":"blockStart","nodeType":"paragraph","depth":1},
                {"type":"textRun","text":"Item","marks":[]},
                {"type":"blockEnd"},
                {"type":"blockEnd"}
            ]
            """.trimIndent()
        )
        listCases.forEach { renderJSON ->
            val editText = EditorEditText(RuntimeEnvironment.getApplication())
            editText.applyRenderJSON(renderJSON)
            val bodyStart = editText.text.toString().indexOf("Item")
            assertGeneratedBackspaceDoesNotMutateNative(editText, bodyStart)
        }

        val placeholderEditor = EditorEditText(RuntimeEnvironment.getApplication())
        placeholderEditor.applyRenderJSON(
            """
            [
                {"type":"blockStart","nodeType":"paragraph","depth":0},
                {"type":"textRun","text":"A","marks":[]},
                {"type":"voidInline","nodeType":"hardBreak","docPos":2},
                {"type":"blockEnd"}
            ]
            """.trimIndent()
        )
        assertGeneratedBackspaceDoesNotMutateNative(
            placeholderEditor,
            placeholderEditor.text!!.length
        )
    }

    @Test
    fun `random collapsed backspaces keep native render equal to Rust`() {
        val initialHtml = buildString {
            append("<p><strong>Native Editor</strong> example app.</p>")
            append(
                "<p>Use this screen to test focus, theme updates, lists, line breaks, toolbar behavior, and optional addons.</p>"
            )
            append(
                "<p>Enable mentions above, then type @ after a space, on a blank line, or after punctuation to show native mention suggestions in the toolbar.</p>"
            )
            append(
                "<blockquote><p>Blockquotes can wrap one or more blocks and inherit theme styling.</p></blockquote>"
            )
            append(
                "<ul><li><p>Try typing</p></li><li><p>Try list indenting</p><ul><li>Multiple levels are supported</li></ul></li></ul>"
            )
            append("<p></p>")
        }

        val seed = 0
        val harness = structuredDeleteHarness(initialHtml)
        try {
            val random = kotlin.random.Random(seed)
            repeat(80) { step ->
                val offset = random.nextInt(harness.editText.text!!.length + 1)
                harness.editText.setSelection(offset)
                val inputConnection = harness.editText.onCreateInputConnection(EditorInfo())!!

                assertTrue(inputConnection.deleteSurroundingText(1, 0))
                shadowOf(Looper.getMainLooper()).idle()

                assertEquals(
                    "seed=$seed step=$step offset=$offset\n" +
                        harness.editText.imeTraceSnapshotForTesting().joinToString("\n"),
                    harness.expectedText(),
                    harness.editText.text.toString()
                )
            }
        } finally {
            harness.adapter.destroy()
        }
    }

    @Test
    fun `external composition empty final text deletes the selected range`() {
        val harness = externalCompositionHarness("arrival")
        harness.editText.setSelection(0, 7)

        harness.editText.beginExternalTextComposition("speech-1")
        harness.editText.updateExternalTextComposition("speech-1", "draft")
        val result = JSONObject(
            harness.editText.commitExternalTextComposition("speech-1", "")
        )

        assertEquals("committed", result.getString("outcome"))
        assertEquals("", harness.backend.sessions.getValue(harness.editorId).text.toString())
        assertEquals("", harness.editText.text.toString())
    }

    @Test
    fun `external composition delete and selection commit before interaction`() {
        val deleteHarness = externalCompositionHarness("arrival")
        val deleteListener = RecordingEditorListener()
        deleteHarness.editText.editorListener = deleteListener
        deleteHarness.editText.setSelection(0, 7)
        val deleteConnection = deleteHarness.editText.onCreateInputConnection(EditorInfo())!!
        deleteHarness.editText.beginExternalTextComposition("speech-delete")
        deleteHarness.editText.updateExternalTextComposition("speech-delete", "draft")

        assertTrue(deleteConnection.deleteSurroundingText(1, 0))

        assertEquals("draf", deleteHarness.editText.text.toString())
        assertEquals(
            "interaction",
            JSONObject(deleteListener.externalCompositionEnds.single()).getString("cause")
        )

        val selectionHarness = externalCompositionHarness("arrival")
        val selectionListener = RecordingEditorListener()
        selectionHarness.editText.editorListener = selectionListener
        selectionHarness.editText.setSelection(0, 7)
        val selectionConnection = selectionHarness.editText.onCreateInputConnection(EditorInfo())!!
        selectionHarness.editText.beginExternalTextComposition("speech-selection")
        selectionHarness.editText.updateExternalTextComposition("speech-selection", "draft")

        assertTrue(selectionConnection.setSelection(0, 0))

        assertEquals("draft", selectionHarness.editText.text.toString())
        assertEquals(0, selectionHarness.editText.selectionStart)
        assertEquals(
            "interaction",
            JSONObject(selectionListener.externalCompositionEnds.single()).getString("cause")
        )
    }

    @Test
    fun `composition deletion uses visible coordinates around synthetic placeholders`() {
        listOf(false, true).forEach { deleteInCodePoints ->
            val editText = EditorEditText(RuntimeEnvironment.getApplication())
            editText.applyUpdateJSON(renderUpdateJson("a\u200Bb"), notifyListener = false)
            editText.editorId = 1
            editText.setSelection(2)
            val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))
            assertTrue(inputConnection.setComposingRegion(0, 2))

            val deleted = if (deleteInCodePoints) {
                inputConnection.deleteSurroundingTextInCodePoints(1, 0)
            } else {
                inputConnection.deleteSurroundingText(1, 0)
            }

            assertTrue(deleted)
            assertEquals("\u200Bb", editText.text.toString())
            assertEquals(1, editText.selectionStart)
            assertEquals("b", editText.composingTextForEditor())
        }
    }

    @Test
    fun `surrounding deletion skips invisible placeholders`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        editText.setText("a\u200Bb")
        editText.setSelection(2)
        val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))

        assertTrue(inputConnection.deleteSurroundingText(1, 0))

        assertEquals("\u200Bb", editText.text.toString())
        assertEquals(1, editText.selectionStart)
    }

    @Test
    fun `surrounding deletion preserves invisible placeholders inside the visible range`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        editText.setText("a\u200Bb")
        editText.setSelection(3)
        val inputConnection = requireNotNull(editText.onCreateInputConnection(EditorInfo()))

        assertTrue(inputConnection.deleteSurroundingText(2, 0))

        assertEquals("\u200B", editText.text.toString())
        assertEquals(1, editText.selectionStart)
    }

    private companion object {
        const val MARKDOWN_CONFIG = """{"initialization":{"type":"localEmpty"},"policy":""" +
            """{"inputRules":{"preset":"markdown"}}}"""
        const val EMPTIED_TEXT = "x"
        const val REFILLED_TEXT = "y"
    }
}
