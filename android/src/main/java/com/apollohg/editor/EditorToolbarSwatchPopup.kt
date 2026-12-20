package com.apollohg.editor

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.GridLayout
import android.widget.PopupWindow
import android.widget.ScrollView
import androidx.appcompat.content.res.AppCompatResources
import androidx.core.graphics.ColorUtils
import kotlin.math.sqrt

internal class EditorToolbarSwatchPopup(
    private val context: Context,
    private val backgroundColor: Int,
    private val foregroundColor: Int
) {
    data class Swatch(
        val color: Int?,
        val label: String,
        val selected: Boolean,
        val enabled: Boolean
    )

    private companion object {
        private const val MAX_COLUMNS = 6
        private const val SWATCH_TOUCH_SIZE_DP = 48f
        private const val SWATCH_DIAMETER_DP = 32f
        private const val SWATCH_RING_WIDTH_DP = 2f
        private const val SWATCH_RING_GAP_DP = 2f
        private const val SWATCH_OUTLINE_WIDTH_DP = 1f
        private const val SWATCH_OUTLINE_ALPHA = 0x29
        private const val SWATCH_DEFAULT_STROKE_WIDTH_DP = 1.5f
        private const val SWATCH_DISABLED_ALPHA = 0.38f
        private const val PALETTE_PADDING_DP = 8f
        private const val PALETTE_CORNER_RADIUS_DP = 16f
        private const val PALETTE_ELEVATION_DP = 8f
        private const val PALETTE_ANCHOR_GAP_DP = 8f
        private const val PALETTE_SCREEN_MARGIN_DP = 8f
        private val DIAGONAL_UNIT_OFFSET = sqrt(0.5f)
    }

    private val density = context.resources.displayMetrics.density
    private var anchor: View? = null
    private val window = PopupWindow(context).apply {
        isFocusable = false
        isOutsideTouchable = true
        inputMethodMode = PopupWindow.INPUT_METHOD_NOT_NEEDED
        elevation = PALETTE_ELEVATION_DP * density
        setBackgroundDrawable(
            GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = PALETTE_CORNER_RADIUS_DP * density
                setColor(backgroundColor)
            }
        )
        setTouchInterceptor { _, event -> isOutsideTouchOnAnchor(event) }
    }

    val isShowing: Boolean
        get() = window.isShowing

    fun isShowingFor(anchor: View): Boolean = isShowing && this.anchor === anchor

    fun setOnDismissListener(listener: () -> Unit) {
        window.setOnDismissListener {
            anchor = null
            listener()
        }
    }

    fun show(anchor: View, swatches: List<Swatch>, onSelect: (Int) -> Unit) {
        val anchorLocation = IntArray(2).also(anchor::getLocationInWindow)
        val bounds = visibleBounds(anchor, anchorLocation)
        val touchSize = minOf((SWATCH_TOUCH_SIZE_DP * density).toInt(), bounds.width())
        val padding =
            minOf((PALETTE_PADDING_DP * density).toInt(), (bounds.width() - touchSize) / 2)
        val availableWidth = bounds.width() - padding * 2
        val grid = GridLayout(context).apply {
            columnCount = minOf(swatches.size, MAX_COLUMNS, availableWidth / touchSize)
            setPadding(padding, padding, padding, padding)
        }
        swatches.forEachIndexed { index, swatch ->
            val view = SwatchView(context, swatch, foregroundColor, density).apply {
                contentDescription = swatch.label
                isSelected = swatch.selected
                isEnabled = swatch.enabled
                background = borderlessRipple()
                setOnClickListener { onSelect(index) }
            }
            grid.addView(view, ViewGroup.LayoutParams(touchSize, touchSize))
        }
        val unspecified = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        grid.measure(unspecified, unspecified)
        val anchorGap = (PALETTE_ANCHOR_GAP_DP * density).toInt()
        val bottom = (anchorLocation[1] - anchorGap)
            .coerceIn(minOf(bounds.top + touchSize, bounds.bottom), bounds.bottom)
        window.width = grid.measuredWidth
        window.height = minOf(grid.measuredHeight, bottom - bounds.top)
        val x = (anchorLocation[0] + (anchor.width - window.width) / 2)
            .coerceIn(bounds.left, bounds.right - window.width)
        this.anchor = anchor
        window.contentView = ScrollView(context).apply { addView(grid) }
        window.showAtLocation(anchor, Gravity.NO_GRAVITY, x, bottom - window.height)
    }

    private fun visibleBounds(anchor: View, anchorLocation: IntArray): Rect {
        val screenLocation = IntArray(2).also(anchor::getLocationOnScreen)
        val visible = Rect().also(anchor::getWindowVisibleDisplayFrame)
        visible.offset(anchorLocation[0] - screenLocation[0], anchorLocation[1] - screenLocation[1])
        val root = anchor.rootView
        val bounds = Rect(0, 0, root.width.coerceAtLeast(1), root.height.coerceAtLeast(1))
        bounds.intersect(visible)
        val margin = (PALETTE_SCREEN_MARGIN_DP * density).toInt()
        if (minOf(bounds.width(), bounds.height()) > margin * 2) bounds.inset(margin, margin)
        return bounds
    }

    fun dismiss() {
        window.dismiss()
    }

    private fun isOutsideTouchOnAnchor(event: MotionEvent): Boolean {
        if (event.actionMasked != MotionEvent.ACTION_OUTSIDE) return false
        val anchor = anchor ?: return false
        val location = IntArray(2)
        anchor.getLocationOnScreen(location)
        return Rect(
            location[0],
            location[1],
            location[0] + anchor.width,
            location[1] + anchor.height
        ).contains(event.rawX.toInt(), event.rawY.toInt())
    }

    private fun borderlessRipple() = TypedValue().let { value ->
        context.theme.resolveAttribute(
            android.R.attr.selectableItemBackgroundBorderless,
            value,
            true
        )
        value.resourceId.takeIf { it != 0 }?.let { AppCompatResources.getDrawable(context, it) }
    }

    private class SwatchView(
        context: Context,
        private val swatch: Swatch,
        private val foregroundColor: Int,
        private val density: Float
    ) : View(context) {
        private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
        private val outlinePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
        }
        private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = SWATCH_RING_WIDTH_DP * density
            color = foregroundColor
        }

        init {
            isClickable = true
        }

        override fun setEnabled(enabled: Boolean) {
            super.setEnabled(enabled)
            alpha = if (enabled) 1f else SWATCH_DISABLED_ALPHA
        }

        override fun getAccessibilityClassName(): CharSequence = Button::class.java.name

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val centerX = width / 2f
            val centerY = height / 2f
            val radius = SWATCH_DIAMETER_DP * density / 2f
            if (isSelected) {
                canvas.drawCircle(centerX, centerY, radius - ringPaint.strokeWidth / 2f, ringPaint)
            }
            val fillRadius = radius - (SWATCH_RING_WIDTH_DP + SWATCH_RING_GAP_DP) * density
            val color = swatch.color
            if (color == null) {
                outlinePaint.color = foregroundColor
                outlinePaint.strokeWidth = SWATCH_DEFAULT_STROKE_WIDTH_DP * density
                canvas.drawCircle(centerX, centerY, fillRadius, outlinePaint)
                val offset = fillRadius * DIAGONAL_UNIT_OFFSET
                canvas.drawLine(
                    centerX - offset,
                    centerY + offset,
                    centerX + offset,
                    centerY - offset,
                    outlinePaint
                )
                return
            }
            fillPaint.color = color
            canvas.drawCircle(centerX, centerY, fillRadius, fillPaint)
            outlinePaint.color = ColorUtils.setAlphaComponent(foregroundColor, SWATCH_OUTLINE_ALPHA)
            outlinePaint.strokeWidth = SWATCH_OUTLINE_WIDTH_DP * density
            canvas.drawCircle(centerX, centerY, fillRadius, outlinePaint)
        }
    }
}
