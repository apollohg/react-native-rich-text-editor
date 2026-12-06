package com.apollohg.editor

import android.graphics.Canvas
import android.graphics.Paint
import android.icu.lang.UCharacter
import android.icu.lang.UProperty
import android.text.Spannable
import android.text.Spanned
import android.text.style.ReplacementSpan
import java.util.Objects

internal class EditorInlineNodeEdgeSpan(val side: Side, val widthPx: Int) : ReplacementSpan() {
    enum class Side { START, END }

    override fun getSize(
        paint: Paint,
        text: CharSequence?,
        start: Int,
        end: Int,
        fm: Paint.FontMetricsInt?
    ): Int = widthPx

    override fun draw(
        canvas: Canvas,
        text: CharSequence?,
        start: Int,
        end: Int,
        x: Float,
        top: Int,
        y: Int,
        bottom: Int,
        paint: Paint
    ) = Unit

    override fun equals(other: Any?): Boolean =
        other is EditorInlineNodeEdgeSpan && side == other.side && widthPx == other.widthPx

    override fun hashCode(): Int = Objects.hash(side, widthPx)
}

internal fun Spannable.applyInlineNodeEdge(edge: EditorInlineNodeEdgeSpan, start: Int, end: Int) {
    var offset = start
    while (offset < end) {
        val codePoint = Character.codePointAt(this, offset)
        val next = offset + Character.charCount(codePoint)
        if (!UCharacter.hasBinaryProperty(codePoint, UProperty.DEFAULT_IGNORABLE_CODE_POINT)) {
            setSpan(edge, offset, next, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            return
        }
        offset = next
    }
}
