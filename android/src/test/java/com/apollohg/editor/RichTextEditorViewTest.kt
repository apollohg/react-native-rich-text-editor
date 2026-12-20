package com.apollohg.editor
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Rect
import android.os.Looper
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.CharacterStyle
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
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
internal class RichTextEditorViewTest : RichTextEditorViewTestFixture() {
    @Test
    fun `placeholder shows for rendered empty paragraph`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        editText.placeholderText = "Type here"
        editText.applyRenderJSON(emptyParagraphRenderJson())

        assertTrue(editText.shouldDisplayPlaceholderForTesting())
    }

    @Test
    fun `placeholder hides when the core reports an empty list item as content`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        editText.placeholderText = "Type here"
        editText.applyUpdateJSON(
            JSONObject().apply {
                put("renderBlocks", JSONArray())
                put("documentIsEmpty", false)
            }.toString()
        )

        assertFalse(editText.shouldDisplayPlaceholderForTesting())
    }

    @Test
    fun `placeholder shows when the core reports an empty document`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        editText.placeholderText = "Type here"
        editText.applyUpdateJSON(
            JSONObject().apply {
                put("renderBlocks", JSONArray())
                put("documentIsEmpty", true)
            }.toString()
        )

        assertTrue(editText.shouldDisplayPlaceholderForTesting())
    }

    @Test
    fun `placeholder hides for rendered non-empty paragraph`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        editText.placeholderText = "Type here"
        editText.setText("Hello")

        assertTrue(!editText.shouldDisplayPlaceholderForTesting())
    }

    @Test
    fun `multiline placeholder expands empty editor height`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        editText.setHeightBehavior(EditorHeightBehavior.AUTO_GROW)
        editText.placeholderText =
            "Type a much longer placeholder that should wrap onto multiple lines in the empty editor"
        editText.applyRenderJSON(emptyParagraphRenderJson())

        val widthSpec = View.MeasureSpec.makeMeasureSpec(220, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        editText.measure(widthSpec, heightSpec)
        editText.layout(0, 0, editText.measuredWidth, editText.measuredHeight)

        val availableWidth =
            editText.measuredWidth - editText.compoundPaddingLeft - editText.compoundPaddingRight
        val expectedPlaceholderHeight =
            StaticLayout.Builder
                .obtain(
                    editText.placeholderText,
                    0,
                    editText.placeholderText.length,
                    editText.paint,
                    availableWidth
                )
                .setAlignment(android.text.Layout.Alignment.ALIGN_NORMAL)
                .setIncludePad(editText.includeFontPadding)
                .build()
                .height +
                editText.compoundPaddingTop +
                editText.compoundPaddingBottom

        assertTrue(editText.measuredHeight >= expectedPlaceholderHeight)
        assertTrue(editText.resolveAutoGrowHeight() >= expectedPlaceholderHeight)
    }

    @Test
    fun `placeholder uses paragraph font size from theme`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val editText = EditorEditText(context)
        editText.setBaseStyle(24f * density, Color.BLACK, Color.WHITE)
        editText.setHeightBehavior(EditorHeightBehavior.AUTO_GROW)
        editText.placeholderText = "Placeholder wraps"
        editText.applyTheme(
            EditorTheme.fromJson(
                """
                {
                  "text": { "fontSize": 12 },
                  "paragraph": { "fontSize": 10 }
                }
                """.trimIndent()
            )
        )
        editText.applyRenderJSON(emptyParagraphRenderJson())

        val widthSpec = View.MeasureSpec.makeMeasureSpec(220, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        editText.measure(widthSpec, heightSpec)
        editText.layout(0, 0, editText.measuredWidth, editText.measuredHeight)

        val availableWidth =
            editText.measuredWidth - editText.compoundPaddingLeft - editText.compoundPaddingRight
        val expectedPlaceholderHeight =
            StaticLayout.Builder
                .obtain(
                    editText.placeholderText,
                    0,
                    editText.placeholderText.length,
                    TextPaint(editText.paint).apply {
                        textSize = 10f * density
                    },
                    availableWidth
                )
                .setAlignment(android.text.Layout.Alignment.ALIGN_NORMAL)
                .setIncludePad(editText.includeFontPadding)
                .build()
                .height +
                editText.compoundPaddingTop +
                editText.compoundPaddingBottom

        assertEquals(expectedPlaceholderHeight, editText.resolveAutoGrowHeight())
    }

    @Test
    fun `editor disables clickable links`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())

        assertTrue(!editText.linksClickable)
    }

    @Test
    fun `fixed height editor disallows parent intercept while scrolling`() {
        val context = RuntimeEnvironment.getApplication()
        val parent = InterceptAwareFrameLayout(context)
        val richTextEditorView = RichTextEditorView(context)
        richTextEditorView.layoutParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            200
        )
        richTextEditorView.setHeightBehavior(EditorHeightBehavior.FIXED)
        richTextEditorView.editorEditText.setText((1..40).joinToString("\n") { "Line $it" })
        parent.addView(richTextEditorView)

        val widthSpec = View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(200, View.MeasureSpec.EXACTLY)
        parent.measure(widthSpec, heightSpec)
        parent.layout(0, 0, parent.measuredWidth, parent.measuredHeight)

        assertTrue(
            "Expected fixed editor content to overflow vertically",
            richTextEditorView.editorScrollView.canScrollVertically(1)
        )

        val down = MotionEvent.obtain(0, 0, MotionEvent.ACTION_DOWN, 10f, 10f, 0)
        richTextEditorView.editorScrollView.onTouchEvent(down)
        down.recycle()

        assertTrue(
            "Fixed-height editor should disallow parent intercept while scrolling",
            parent.disallowInterceptRequested
        )

        val up = MotionEvent.obtain(0, 16, MotionEvent.ACTION_UP, 10f, 40f, 0)
        richTextEditorView.editorScrollView.onTouchEvent(up)
        up.recycle()

        assertTrue(
            "Fixed-height editor should release parent intercept after the gesture ends",
            !parent.disallowInterceptRequested
        )
    }

    @Test
    fun `editor theme contentInsets apply padding in density-scaled pixels`() {
        val context = RuntimeEnvironment.getApplication()
        val editText = EditorEditText(context)
        val density = context.resources.displayMetrics.density
        editText.setHeightBehavior(EditorHeightBehavior.AUTO_GROW)
        val theme = EditorTheme.fromJson(
            """
            {
              "contentInsets": { "top": 8, "right": 10, "bottom": 12, "left": 14 }
            }
            """.trimIndent()
        )

        editText.applyTheme(theme)

        assertEquals((14f * density).toInt(), editText.paddingLeft)
        assertEquals((8f * density).toInt(), editText.paddingTop)
        assertEquals((10f * density).toInt(), editText.paddingRight)
        assertEquals((12f * density).toInt(), editText.paddingBottom)
    }

    @Test
    fun `editor theme borderRadius applies to scroll container in density-scaled pixels`() {
        val context = RuntimeEnvironment.getApplication()
        val richTextEditorView = RichTextEditorView(context)
        val density = context.resources.displayMetrics.density
        val theme = EditorTheme.fromJson(
            """
            {
              "backgroundColor": "#d7e4ff",
              "borderRadius": 18
            }
            """.trimIndent()
        )

        richTextEditorView.applyTheme(theme)

        assertEquals(18f * density, richTextEditorView.appliedCornerRadiusPx, 0.1f)
        assertTrue(richTextEditorView.editorViewport.clipToOutline)
    }

    @Test
    fun `editor theme transparent backgroundColor applies transparent viewport background`() {
        val context = RuntimeEnvironment.getApplication()
        val richTextEditorView = RichTextEditorView(context)
        richTextEditorView.configure(
            textSizePx = 16f * context.resources.displayMetrics.density,
            textColor = Color.BLACK,
            backgroundColor = Color.WHITE
        )

        val theme = EditorTheme.fromJson(
            """
            {
              "backgroundColor": "transparent"
            }
            """.trimIndent()
        )

        assertEquals(Color.TRANSPARENT, theme?.backgroundColor)

        richTextEditorView.applyTheme(theme)

        assertEquals(Color.TRANSPARENT, richTextEditorView.appliedBackgroundColorForTesting)
    }

    @Test
    fun `fixed height editor reserves viewport inset in effective bottom padding`() {
        val context = RuntimeEnvironment.getApplication()
        val richTextEditorView = RichTextEditorView(context)
        richTextEditorView.setHeightBehavior(EditorHeightBehavior.FIXED)
        richTextEditorView.applyTheme(
            EditorTheme.fromJson(
                """
                {
                  "contentInsets": { "bottom": 12 }
                }
                """.trimIndent()
            )
        )

        richTextEditorView.setViewportBottomInsetPx(PUBLIC_VIEWPORT_BOTTOM_INSET_PX)

        val density = context.resources.displayMetrics.density
        assertEquals(PUBLIC_VIEWPORT_BOTTOM_INSET_PX, richTextEditorView.paddingBottom)
        assertEquals((12f * density).toInt(), richTextEditorView.editorScrollView.paddingBottom)
        assertEquals(0, richTextEditorView.editorEditText.paddingBottom)
    }

    @Test
    fun `fixed height editor scrolls contentInsets away and preserves viewport inset`() {
        val context = RuntimeEnvironment.getApplication()
        val richTextEditorView = RichTextEditorView(context)
        val density = context.resources.displayMetrics.density
        richTextEditorView.setHeightBehavior(EditorHeightBehavior.FIXED)
        richTextEditorView.applyTheme(
            EditorTheme.fromJson(
                """
                {
                  "contentInsets": { "top": 8, "bottom": 12 }
                }
                """.trimIndent()
            )
        )

        richTextEditorView.setViewportBottomInsetPx(PUBLIC_VIEWPORT_BOTTOM_INSET_PX)

        assertTrue(!richTextEditorView.editorScrollView.clipToPadding)
        assertEquals((8f * density).toInt(), richTextEditorView.editorScrollView.paddingTop)
        assertEquals(PUBLIC_VIEWPORT_BOTTOM_INSET_PX, richTextEditorView.paddingBottom)
        assertEquals((12f * density).toInt(), richTextEditorView.editorScrollView.paddingBottom)
        assertEquals(0, richTextEditorView.editorEditText.paddingTop)
        assertEquals(0, richTextEditorView.editorEditText.paddingBottom)
    }

    @Test
    fun `mounted public theme keeps one content inset across fixed and auto grow`() {
        assertPublicThemeContentInsets()
    }

    @Test
    @Config(qualifiers = "420dpi")
    fun `benchmark projection matches actual public text width at fractional density`() {
        assertPublicThemeContentInsets()
    }

    private fun assertPublicThemeContentInsets() {
        withPublicThemeViewport(SMALL_PUBLIC_FIXTURE) { view, adapter, corpus ->
            val richText = view.richTextView
            val editor = richText.editorEditText
            val density = view.resources.displayMetrics.density
            val expectedTop =
                editorPerformanceContentInsetPx(corpus.getJSONObject("style"), density)
            val expectedWidth = (corpus.getJSONObject("viewport").getDouble("widthDp") * density)
                .roundToInt() - expectedTop * 2
            val originalState = publicThemeState(view, adapter)
            val contentOrigins = mutableListOf<Int>()

            for (behavior in listOf("fixed", "autoGrow", "fixed")) {
                view.setHeightBehavior(behavior)
                measurePublicThemeViewport(view, corpus)
                richText.editorScrollView.scrollTo(0, 0)
                val layout = requireNotNull(editor.layout)
                val baseline = Rect(
                    0,
                    editor.totalPaddingTop + layout.getLineBaseline(0),
                    0,
                    editor.totalPaddingTop + layout.getLineBaseline(0)
                )
                richText.editorViewport.offsetDescendantRectToMyCoords(editor, baseline)
                contentOrigins += baseline.top - layout.getLineBaseline(0)
                assertEquals(
                    "$behavior must retain the common text width",
                    expectedWidth,
                    layout.width
                )
                assertEquals(
                    "$behavior must preserve all rich content and its caret",
                    originalState,
                    publicThemeState(view, adapter)
                )
            }

            assertEquals(
                "public content padding must apply once in fixed, autoGrow, then fixed",
                List(contentOrigins.size) { expectedTop },
                contentOrigins
            )
        }
    }

    @Test
    fun `mounted public theme keeps trailing inset outside reserved keyboard space`() {
        withPublicThemeViewport(MEDIUM_PUBLIC_FIXTURE) { view, adapter, corpus ->
            val richText = view.richTextView
            val editor = richText.editorEditText
            val scroll = richText.editorScrollView
            val density = view.resources.displayMetrics.density
            val top = editorPerformanceContentInsetPx(corpus.getJSONObject("style"), density)
            val bottom = top
            val originalState = publicThemeState(view, adapter)
            val trailingInsets = mutableListOf<Int>()
            val travel = mutableListOf<Int>()
            val expectedTravel = mutableListOf<Int>()

            for (reserved in listOf(PUBLIC_VIEWPORT_BOTTOM_INSET_PX, 0)) {
                richText.setViewportBottomInsetPx(reserved)
                measurePublicThemeViewport(view, corpus)
                val layout = requireNotNull(editor.layout)
                assertTrue(
                    "the medium fixture must require genuine scrolling",
                    editor.height > scroll.height
                )
                val actualRange = (
                    scroll.getChildAt(0).height + scroll.paddingTop + scroll.paddingBottom -
                        scroll.height
                    ).coerceAtLeast(0)
                assertTrue("the fixture must travel beyond the first viewport", actualRange > 0)
                scroll.scrollTo(0, actualRange)
                val textBottom = editor.totalPaddingTop + layout.height
                val lastLine = Rect(0, textBottom, 0, textBottom)
                richText.editorViewport.offsetDescendantRectToMyCoords(editor, lastLine)
                assertEquals(
                    "viewport excludes the keyboard",
                    richText.height - reserved,
                    scroll.height
                )
                trailingInsets += richText.height - lastLine.bottom
                travel += scroll.scrollY
                expectedTravel += layout.height + top + bottom + reserved - richText.height
                assertEquals(
                    "keyboard inset $reserved must preserve rich content and its caret",
                    originalState,
                    publicThemeState(view, adapter)
                )
            }

            assertEquals(
                "one trailing content inset must remain outside the reserved keyboard space",
                listOf(bottom + PUBLIC_VIEWPORT_BOTTOM_INSET_PX, bottom),
                trailingInsets
            )
            assertEquals("scroll travel must include content padding once", expectedTravel, travel)
            assertEquals(
                "removing only keyboard space must remove only its reserved travel",
                PUBLIC_VIEWPORT_BOTTOM_INSET_PX,
                travel.first() - travel.last()
            )
        }
    }

    @Test
    fun `unordered marker scale does not change list item height`() {
        val context = RuntimeEnvironment.getApplication()
        val renderJson = singleBulletListRenderJson()
        val widthSpec = View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)

        fun measureHeight(markerScale: Float): Int {
            val theme = EditorTheme.fromJson(
                """
                {
                  "text": { "fontSize": 17 },
                  "list": { "markerScale": $markerScale }
                }
                """.trimIndent()
            )
            val editText = EditorEditText(context)
            editText.setText(
                RenderBridge.buildSpannable(
                    renderJson,
                    17f,
                    Color.BLACK,
                    theme,
                    1f
                )
            )
            editText.measure(widthSpec, heightSpec)
            editText.layout(0, 0, editText.measuredWidth, editText.measuredHeight)
            return editText.measuredHeight
        }

        val normalHeight = measureHeight(1f)
        val scaledHeight = measureHeight(2f)

        assertEquals(normalHeight, scaledHeight)
    }

    @Test
    fun `unordered marker scale does not change spacer heavy example height`() {
        val context = RuntimeEnvironment.getApplication()
        val renderJson = exampleRenderJson()
        val widthSpec = View.MeasureSpec.makeMeasureSpec(902, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)

        fun measureHeight(markerScale: Float): Int {
            val theme = exampleTheme(markerScale)
            val editText = EditorEditText(context)
            editText.setBaseStyle(
                17f * 2.625f,
                Color.parseColor("#2a2118"),
                Color.parseColor("#f6f1e8")
            )
            editText.applyTheme(theme)
            editText.setText(
                RenderBridge.buildSpannable(
                    renderJson,
                    17f,
                    Color.parseColor("#2a2118"),
                    theme,
                    2.625f
                )
            )
            editText.measure(widthSpec, heightSpec)
            editText.layout(0, 0, editText.measuredWidth, editText.measuredHeight)
            return editText.measuredHeight
        }

        val normalHeight = measureHeight(1f)
        val scaledHeight = measureHeight(2f)

        assertEquals(normalHeight, scaledHeight)
    }

    @Test
    fun `example content layout does not end with multiple blank lines`() {
        val editText = EditorEditText(RuntimeEnvironment.getApplication())
        val theme = exampleTheme()
        editText.setBaseStyle(
            17f * 2.625f,
            Color.parseColor("#2a2118"),
            Color.parseColor("#f6f1e8")
        )
        editText.applyTheme(theme)
        editText.setText(
            RenderBridge.buildSpannable(
                exampleRenderJson(),
                17f,
                Color.parseColor("#2a2118"),
                theme,
                2.625f
            )
        )

        val widthSpec = View.MeasureSpec.makeMeasureSpec(902, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        editText.measure(widthSpec, heightSpec)
        editText.layout(0, 0, editText.measuredWidth, editText.measuredHeight)

        val layout = editText.layout

        val text = editText.text?.toString().orEmpty()
        var trailingBlankLines = 0
        for (line in layout.lineCount - 1 downTo 0) {
            val start = layout.getLineStart(line)
            val end = layout.getLineEnd(line)
            val lineText = text.substring(start, end).replace("\n", "").trim()
            if (lineText.isEmpty()) {
                trailingBlankLines += 1
                continue
            }
            break
        }

        val spacerSpans =
            editText.text?.getSpans(0, text.length, ParagraphSpacerSpan::class.java) ?: emptyArray()
        assertTrue(
            "Trailing blank lines=$trailingBlankLines lineCount=${layout.lineCount} " +
                "text='${text.replace(
                    "\n",
                    "\\n"
                )}' spacerCount=${spacerSpans.size} measuredHeight=${editText.measuredHeight}",
            trailingBlankLines <= 1
        )
    }

    @Test
    fun `short content in a tall box keeps the whole viewport tappable`() {
        val richTextEditorView = RichTextEditorView(RuntimeEnvironment.getApplication())
        richTextEditorView.editorEditText.setText("One line")

        val widthSpec = View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY)
        val tallSpec = View.MeasureSpec.makeMeasureSpec(MIN_HEIGHT_PX, View.MeasureSpec.EXACTLY)
        richTextEditorView.measure(widthSpec, tallSpec)
        richTextEditorView.layout(0, 0, 600, MIN_HEIGHT_PX)

        val editText = richTextEditorView.editorEditText
        val scrollView = richTextEditorView.editorScrollView
        val usableHeight = scrollView.height - scrollView.paddingTop - scrollView.paddingBottom
        assertTrue(
            "the scroll viewport must be taller than one line for this fixture " +
                "(viewport=$usableHeight, field=${editText.height})",
            usableHeight > editText.lineHeight * 2
        )
        assertEquals(
            "a tap below the last line must land on the field, not the scroll container",
            usableHeight,
            editText.height
        )
    }

    @Test
    fun `content taller than the box still scrolls`() {
        val richTextEditorView = RichTextEditorView(RuntimeEnvironment.getApplication())
        richTextEditorView.editorEditText.setText((1..80).joinToString("\n") { "line $it" })

        val widthSpec = View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY)
        val tallSpec = View.MeasureSpec.makeMeasureSpec(MIN_HEIGHT_PX, View.MeasureSpec.EXACTLY)
        richTextEditorView.measure(widthSpec, tallSpec)
        richTextEditorView.layout(0, 0, 600, MIN_HEIGHT_PX)

        val editText = richTextEditorView.editorEditText
        val scrollView = richTextEditorView.editorScrollView
        assertTrue(
            "long content must not be clamped to the viewport " +
                "(viewport=${scrollView.height}, field=${editText.height})",
            editText.height > scrollView.height
        )
    }

    private data class PublicThemeState(
        val text: String,
        val styles: Map<CharacterStyle, Triple<Int, Int, Int>>,
        val caret: Int,
        val html: String,
        val revision: ULong?
    )

    private fun publicThemeState(
        view: NativeEditorExpoView,
        adapter: EditorV2Adapter
    ): PublicThemeState {
        val editor = view.richTextView.editorEditText
        assertEquals(
            "geometry updates must keep the caret collapsed",
            editor.selectionStart,
            editor.selectionEnd
        )
        return PublicThemeState(
            editor.text.toString(),
            editor.text.getSpans(0, editor.text.length, CharacterStyle::class.java).associateWith {
                Triple(
                    editor.text.getSpanStart(it),
                    editor.text.getSpanEnd(it),
                    editor.text.getSpanFlags(it)
                )
            },
            editor.selectionStart,
            requireNotNull(adapter.documentHtml()),
            adapter.baseDocumentRevision
        )
    }

    private fun measurePublicThemeViewport(view: NativeEditorExpoView, corpus: JSONObject) {
        val viewport = corpus.getJSONObject("viewport")
        val density = view.resources.displayMetrics.density
        val width = (viewport.getDouble("widthDp") * density).roundToInt()
        val height = (viewport.getDouble("heightDp") * density).roundToInt()
        view.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY)
        )
        view.layout(0, 0, view.measuredWidth, view.measuredHeight)
    }

    private fun withPublicThemeViewport(
        fixtureId: String,
        block: (NativeEditorExpoView, EditorV2Adapter, JSONObject) -> Unit
    ) {
        val activity = Robolectric.buildActivity(android.app.Activity::class.java).setup().get()
        val corpus = activity.assets.open(EDITOR_PUBLIC_THEME_FIXTURES_ASSET).bufferedReader().use {
            JSONObject(it.readText())
        }
        val fixtures = corpus.getJSONArray("fixtures")
        val fixture = (0 until fixtures.length()).map { fixtures.getJSONObject(it) }
            .single { it.getString("id") == fixtureId }
        val publicThemeJson = corpus.getJSONObject("theme").toString()
        val expo = testExpoContext(activity)
        val view = NativeEditorExpoView(expo.context, expo.appContext)
        val adapter = attachAdapterForViewTest(UniffiEditorV2Backend)
        val token = EditorV2Registry.register(adapter)
        try {
            view.onEditorUpdateForTesting = {}
            view.onAddonEventForTesting = {}
            view.onEditorReadyForTesting = {}
            view.onSelectionChangeForTesting = {}
            view.onFocusChangeForTesting = {}
            view.onContentHeightChangeForTesting = {}
            view.setShowToolbar(false)
            activity.setContentView(view)
            view.setAttachedToNativeWindowForTesting(true)
            view.setThemeJson(publicThemeJson)
            view.setEditorId(token)
            view.richTextView.setContent(fixture.getString("html"))
            shadowOf(Looper.getMainLooper()).idle()
            measurePublicThemeViewport(view, corpus)
            val editor = view.richTextView.editorEditText
            assertNotNull(
                "the public JSON must use the stylesheet renderer",
                editor.theme?.styleSheet
            )
            assertEquals(
                "the mounted fixture must retain its complete common text",
                fixture.getString("visibleText"),
                editor.text.toString()
            )
            val caret = fixture.getJSONObject("caret")
            val paragraphs = fixture.getJSONArray("paragraphs")
            val caretOffset = (0 until caret.getInt("paragraphIndex")).sumOf {
                paragraphs.getJSONObject(it).getString("text").length + 1
            } + caret.getInt("offsetUtf16")
            editor.setSelection(caretOffset)
            block(view, adapter, corpus)
        } finally {
            view.handleDetachedFromWindowForTesting()
            EditorV2Registry.remove(adapter.editorId)
            NativeEditorViewRegistry.unregister(token, view)
            adapter.destroy()
            activity.finish()
        }
    }

    private companion object {
        const val SMALL_PUBLIC_FIXTURE = "small"
        const val MEDIUM_PUBLIC_FIXTURE = "medium"
        const val PUBLIC_VIEWPORT_BOTTOM_INSET_PX = 96
    }
}
