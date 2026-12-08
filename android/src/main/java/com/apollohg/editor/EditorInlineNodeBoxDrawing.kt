package com.apollohg.editor

import android.graphics.Canvas
import android.graphics.RectF
import android.text.Layout
import android.text.Spanned
import android.text.TextPaint
import com.apollohg.editor.viewer.selectionRectsForLine

internal data class EditorInlineNodeBoxPiece(
    val bounds: RectF,
    val hasStartCap: Boolean,
    val hasEndCap: Boolean,
    val isRightToLeft: Boolean
)

internal object EditorInlineNodeBoxDrawing {
    fun pieces(
        layout: Layout,
        start: Int,
        end: Int,
        box: EditorBoxStyle,
        density: Float
    ): List<EditorInlineNodeBoxPiece> {
        val text = layout.text as? Spanned ?: return emptyList()
        if (start >= end) return emptyList()
        val inset = box.inlineNodeVerticalInset(density)
        val paint = TextPaint(layout.paint)
        val lines = (layout.getLineForOffset(start)..layout.getLineForOffset(end - 1))
            .mapNotNull { line ->
                val from = maxOf(start, layout.getLineStart(line))
                val to = minOf(end, layout.getLineVisibleEnd(line))
                if (from >= to) return@mapNotNull null
                val rects = selectionRectsForLine(layout, from, to, line, layout.width)
                if (rects.isEmpty()) return@mapNotNull null
                val extent = text.editorLineExtent(from, to, paint, includeInlineNodeInsets = false)
                val baseline = layout.getLineBaseline(line).toFloat()
                RectF(
                    rects.minOf { it.left },
                    baseline + extent.ascent - inset.topPx,
                    rects.maxOf { it.right },
                    baseline + extent.descent + inset.bottomPx
                ) to (layout.getParagraphDirection(line) == Layout.DIR_RIGHT_TO_LEFT)
            }
        return lines.mapIndexed { index, (bounds, isRightToLeft) ->
            EditorInlineNodeBoxPiece(bounds, index == 0, index == lines.lastIndex, isRightToLeft)
        }
    }

    fun draw(canvas: Canvas, piece: EditorInlineNodeBoxPiece, box: EditorBoxStyle) =
        EditorBoxDrawing.drawSliced(
            canvas,
            piece.bounds,
            box,
            piece.hasStartCap,
            piece.hasEndCap,
            piece.isRightToLeft
        )
}
