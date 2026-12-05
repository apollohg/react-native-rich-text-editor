package com.apollohg.editor

import android.graphics.Color
import android.graphics.Typeface
import android.text.Spanned
import android.text.TextPaint
import android.text.style.CharacterStyle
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
internal class RenderBridgeMarkAppearanceTest {
    @Test
    fun `text color marks paint their color attribute`() {
        themes.forEach { (name, theme) ->
            val text = render(
                theme,
                """{"type":"textColor","color":"$CSS_TEXT_COLOR"}""",
                """{"type":"color","textColor":"$CSS_TEXT_COLOR"}""",
                """{"type":"foregroundColor","color":"$CSS_TEXT_COLOR"}"""
            )
            (0 until RUN_COUNT_THREE).forEach { run ->
                assertEquals(
                    "$name: run $run foreground",
                    TEXT_COLOR,
                    paint(text, run).color
                )
            }
        }
    }

    @Test
    fun `highlight marks paint their color attribute behind the text`() {
        themes.forEach { (name, theme) ->
            val text = render(
                theme,
                """{"type":"highlight","color":"$CSS_HIGHLIGHT_COLOR"}""",
                """{"type":"backgroundColor","backgroundColor":"$CSS_HIGHLIGHT_COLOR"}"""
            )
            assertEquals("$name: highlight background", HIGHLIGHT_COLOR, paint(text, 0).bgColor)
            assertEquals(
                "$name: backgroundColor background",
                HIGHLIGHT_COLOR,
                paint(text, 1).bgColor
            )
            assertEquals(
                "$name: the highlight leaves the foreground alone",
                paint(render(theme, "\"bold\""), 0).color,
                paint(text, 0).color
            )
        }
    }

    @Test
    fun `highlight without a color paints the default or the stylesheet highlight`() {
        themes.forEach { (name, theme) ->
            val text = render(theme, "\"highlight\"", """{"type":"highlight","color":null}""")
            assertEquals("$name: bare highlight", DEFAULT_HIGHLIGHT, paint(text, 0).bgColor)
            assertEquals("$name: null color highlight", DEFAULT_HIGHLIGHT, paint(text, 1).bgColor)
        }
        val styled = EditorTheme.fromJson(
            """{"version":1,"styles":{"highlight":{"backgroundColor":"$CSS_HIGHLIGHT_COLOR","color":"$CSS_TEXT_COLOR"}}}"""
        )
        val text = render(styled, "\"highlight\"", """{"type":"highlight","color":"#00ff00ff"}""")
        assertEquals("stylesheet highlight background", HIGHLIGHT_COLOR, paint(text, 0).bgColor)
        assertEquals("stylesheet highlight foreground", TEXT_COLOR, paint(text, 0).color)
        assertEquals("the mark color beats the stylesheet", Color.GREEN, paint(text, 1).bgColor)
    }

    @Test
    fun `superscript and subscript shrink the text and shift its baseline`() {
        themes.forEach { (name, theme) ->
            val text = render(theme, "\"bold\"", "\"superscript\"", "\"subscript\"")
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
                "$name: superscript rises, shift=${superscript.baselineShift}",
                superscript.baselineShift < 0
            )
            assertTrue(
                "$name: subscript drops, shift=${subscript.baselineShift}",
                subscript.baselineShift > 0
            )
        }
    }

    private fun render(theme: EditorTheme?, vararg runMarks: String): Spanned =
        RenderBridge.buildSpannable(
            runMarks.joinToString(
                prefix = """[{"type":"blockStart","nodeType":"paragraph","depth":0},""",
                postfix = """,{"type":"blockEnd"}]"""
            ) { """{"type":"textRun","text":"$RUN_TEXT","marks":[$it]}""" },
            FONT_SIZE,
            Color.BLACK,
            theme
        )

    private fun paint(text: Spanned, run: Int): TextPaint = TextPaint().apply {
        typeface = Typeface.DEFAULT
        textSize = FONT_SIZE
        text.getSpans(run, run + 1, CharacterStyle::class.java).forEach { it.updateDrawState(this) }
    }

    private val themes = listOf(
        "legacy" to EditorTheme.fromJson("""{"links":{"color":"#0000ffff"}}"""),
        "stylesheet" to EditorTheme.fromJson(
            """{"version":1,"styles":{"paragraph":{"color":"#008000ff"}}}"""
        )
    )

    private companion object {
        const val RUN_TEXT = "x"
        const val RUN_COUNT_THREE = 3
        const val CSS_TEXT_COLOR = "#12345680"
        const val TEXT_COLOR = 0x80123456.toInt()
        const val CSS_HIGHLIGHT_COLOR = "#ff00ffff"
        const val HIGHLIGHT_COLOR = 0xFFFF00FF.toInt()
        const val DEFAULT_HIGHLIGHT = 0xFFFFFF00.toInt()
        const val SCRIPT_SCALE = 0.75f
        const val FONT_SIZE = 16f
        const val SIZE_TOLERANCE = 0.01f
    }
}
