package com.apollohg.editor.viewer

import android.text.Layout
import android.text.Spanned
import android.text.TextPaint
import android.text.style.CharacterStyle
import com.apollohg.editor.ProseViewerConfiguration
import com.apollohg.editor.ProseViewerSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PreparedMarkAppearanceTest {
    @Test
    fun `highlight without a color paints the default or the stylesheet highlight`() {
        themes.forEach { (name, themeJson) ->
            val text = layoutText(themeJson, """{"type":"highlight"}""")
            assertEquals("$name: bare highlight", DEFAULT_HIGHLIGHT, paint(text, 0).bgColor)
        }
        val text = layoutText(
            """{"version":1,"styles":{"highlight":{"backgroundColor":"$CSS_HIGHLIGHT_COLOR"}}}""",
            """{"type":"highlight"}""",
            """{"type":"highlight","attrs":{"color":"#00ff00ff"}}"""
        )
        assertEquals("stylesheet highlight background", HIGHLIGHT_COLOR, paint(text, 0).bgColor)
        assertEquals("the mark color beats the stylesheet", GREEN, paint(text, 1).bgColor)
    }

    @Test
    fun `superscript and subscript shrink the text and shift its baseline`() {
        themes.forEach { (name, themeJson) ->
            val text = layoutText(
                themeJson,
                """{"type":"bold"}""",
                """{"type":"superscript"}""",
                """{"type":"subscript"}"""
            )
            val plain = paint(text, 0)
            val superscript = paint(text, 1)
            val subscript = paint(text, 2)
            assertEquals("$name: plain baseline", 0, plain.baselineShift)
            listOf("superscript" to superscript, "subscript" to subscript).forEach { (mark, it) ->
                assertEquals(
                    "$name: $mark size is three quarters of ${plain.textSize}",
                    plain.textSize * SCRIPT_SCALE,
                    it.textSize,
                    SIZE_TOLERANCE
                )
            }
            assertTrue(
                "$name: superscript rises, shift=${superscript.baselineShift} " +
                    "size=${superscript.textSize} plain=${plain.textSize} " +
                    "spans=${spanNames(text, 1)}",
                superscript.baselineShift < 0
            )
            assertTrue(
                "$name: subscript drops, shift=${subscript.baselineShift}",
                subscript.baselineShift > 0
            )
        }
    }

    private fun layoutText(themeJson: String?, vararg runMarks: String): Layout {
        val source = runMarks.joinToString(
            prefix = """{"type":"doc","content":[{"type":"paragraph","content":[""",
            postfix = "]}]}"
        ) { """{"type":"text","text":"$RUN_TEXT","marks":[$it]}""" }
        val document = compileWithRust(
            ProseViewerRequest(
                ProseViewerSource.Json(source),
                ProseViewerConfiguration(configJson = CONFIG, themeJson = themeJson)
            )
        )
        val layout = StaticLayoutAndroidProseLayoutEngine().prepare(
            document,
            ProseLayoutKey("marks", WIDTH_PX, "marks", 0, 0, 0, 0, "marks"),
            PreparedProseTheme.resolve(themeJson, 1f),
            WIDTH_PX,
            1f,
            false
        )
        val fragment = layout.blocks.single().fragments.single {
            it.kind == PreparedProseFragmentKind.TEXT
        }
        return requireNotNull(fragment.layout)
    }

    private fun spanNames(layout: Layout, run: Int): List<String> =
        (layout.text as Spanned).getSpans(run, run + 1, CharacterStyle::class.java)
            .map { it.javaClass.simpleName }

    private fun paint(layout: Layout, run: Int): TextPaint = TextPaint(layout.paint).apply {
        (layout.text as Spanned).getSpans(run, run + 1, CharacterStyle::class.java)
            .forEach { it.updateDrawState(this) }
    }

    private val themes = listOf(
        "legacy" to null,
        "stylesheet" to """{"version":1,"styles":{"paragraph":{"color":"#008000ff"}}}"""
    )

    private companion object {
        const val RUN_TEXT = "x"
        const val WIDTH_PX = 640
        const val CSS_HIGHLIGHT_COLOR = "#ff00ffff"
        const val HIGHLIGHT_COLOR = 0xFFFF00FF.toInt()
        const val GREEN = 0xFF00FF00.toInt()
        const val DEFAULT_HIGHLIGHT = 0xFFFFFF00.toInt()
        const val SCRIPT_SCALE = 0.75f
        const val SIZE_TOLERANCE = 0.01f
        const val CONFIG =
            """{"schema":{"nodes":[{"name":"doc","content":"block+","role":"doc"},""" +
                """{"name":"paragraph","content":"inline*","group":"block","role":"textBlock"},""" +
                """{"name":"text","group":"inline","role":"text"}],""" +
                """"marks":[{"name":"bold"},""" +
                """{"name":"highlight","attrs":{"color":{"default":null}}},""" +
                """{"name":"subscript"},{"name":"superscript"}]},""" +
                """"initialization":{"type":"localEmpty"}}"""
    }
}
