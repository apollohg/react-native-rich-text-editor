package com.apollohg.editor

import android.text.TextPaint
import android.text.style.MetricAffectingSpan
import org.json.JSONObject

internal const val HIGHLIGHT_MARK = "highlight"
internal const val FONT_MARK = "font"
internal const val DEFAULT_HIGHLIGHT_COLOR = 0xFFFFFF00.toInt()
private const val SCRIPT_SCALE = 0.75f
private const val SUPERSCRIPT_BASELINE_SHIFT = -0.35f
private const val SUBSCRIPT_BASELINE_SHIFT = 0.2f
private const val TEXT_COLOR_MARK_ATTRIBUTE = "textColor"
private const val BACKGROUND_COLOR_ATTRIBUTE = "backgroundColor"
private val FOREGROUND_MARKS = setOf("textColor", "color", "foregroundColor")
private val BACKGROUND_MARKS = setOf(HIGHLIGHT_MARK, "backgroundColor")

internal enum class EditorScriptPosition(val markType: String, val baselineShift: Float) {
    SUPERSCRIPT("superscript", SUPERSCRIPT_BASELINE_SHIFT),
    SUBSCRIPT("subscript", SUBSCRIPT_BASELINE_SHIFT)
}

internal class EditorScriptSpan(val position: EditorScriptPosition) : MetricAffectingSpan() {
    override fun updateMeasureState(paint: TextPaint) {
        val size = paint.textSize
        paint.textSize = size * SCRIPT_SCALE
        paint.baselineShift += (size * position.baselineShift).toInt()
    }

    override fun updateDrawState(paint: TextPaint) = updateMeasureState(paint)
}

internal data class EditorMarkAppearance(
    val color: Int? = null,
    val backgroundColor: Int? = null,
    val hasBareHighlight: Boolean = false,
    val script: EditorScriptPosition? = null
) {
    fun background(bareHighlightColor: Int?): Int? =
        backgroundColor ?: bareHighlightColor?.takeIf { hasBareHighlight }

    fun scriptSpan(): EditorScriptSpan? = script?.let(::EditorScriptSpan)

    private fun including(type: String, attrs: JSONObject?): EditorMarkAppearance = when (type) {
        in FOREGROUND_MARKS -> copy(
            color = parseColor(
                attrs?.optNullableString(TEXT_COLOR_ATTRIBUTE)
                    ?: attrs?.optNullableString(TEXT_COLOR_MARK_ATTRIBUTE)
            ) ?: color
        )

        TEXT_STYLE_MARK, FONT_MARK -> copy(
            color = parseColor(attrs?.optNullableString(TEXT_COLOR_ATTRIBUTE)) ?: color
        )

        in BACKGROUND_MARKS -> parseColor(
            attrs?.optNullableString(TEXT_COLOR_ATTRIBUTE)
                ?: attrs?.optNullableString(BACKGROUND_COLOR_ATTRIBUTE)
        )?.let { copy(backgroundColor = it) }
            ?: copy(hasBareHighlight = hasBareHighlight || type == HIGHLIGHT_MARK)

        else -> EditorScriptPosition.entries.firstOrNull { it.markType == type }
            ?.let { copy(script = it) } ?: this
    }

    companion object {
        fun of(marks: List<Pair<String, JSONObject?>>): EditorMarkAppearance =
            marks.fold(EditorMarkAppearance()) { result, (type, attrs) ->
                result.including(type, attrs)
            }
    }
}
