package com.apollohg.editor

import android.app.Dialog
import android.content.Context
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.FrameLayout
import android.widget.ScrollView
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
internal class NativeEditorExpoViewKeyboardToolbarWindowTest :
    NativeEditorExpoViewControlledUpdateTestFixture() {
    @Test
    fun `dialog keyboard toolbar attaches above modal content and receives its IME insets`() {
        withDialogEditor { activityHost, dialogHost, view, _ ->
            val toolbar = view.keyboardToolbarView
            assertSame(
                "the toolbar must share the editor's dialog window",
                dialogHost,
                toolbar.parent
            )
            assertSame(
                "the toolbar is above modal content",
                toolbar,
                dialogHost.getChildAt(dialogHost.childCount - 1)
            )

            ViewCompat.dispatchApplyWindowInsets(activityHost, imeInsets(ACTIVITY_IME_BOTTOM_PX))
            ViewCompat.dispatchApplyWindowInsets(dialogHost, imeInsets(DIALOG_IME_BOTTOM_PX))

            assertEquals(
                "the toolbar receives the dialog's IME height",
                DIALOG_IME_BOTTOM_PX,
                view.currentImeBottom
            )
            assertEquals(
                "the toolbar is visible above the keyboard",
                View.VISIBLE,
                toolbar.visibility
            )
            assertEquals(
                "the toolbar is placed above the dialog's keyboard",
                DIALOG_IME_BOTTOM_PX,
                (toolbar.layoutParams as FrameLayout.LayoutParams).bottomMargin
            )
            assertTrue(
                "toolbar attachment preserves editor focus",
                view.richTextView.activeTextInput.hasFocus()
            )
        }
    }

    @Test
    fun `dialog toolbar measurement and caret clearance use dialog bounds`() {
        withDialogEditor { activityHost, dialogHost, view, _ ->
            activityHost.layout(0, 0, ACTIVITY_WIDTH_PX, ACTIVITY_HEIGHT_PX)
            dialogHost.layout(0, 0, DIALOG_WIDTH_PX, DIALOG_HEIGHT_PX)
            view.currentImeBottom = DIALOG_IME_BOTTOM_PX
            view.updateEditorViewportInset(forceMeasureToolbar = true)

            assertEquals(
                "toolbar width is measured against the dialog",
                DIALOG_WIDTH_PX,
                view.keyboardToolbarView.measuredWidth
            )
            val hostLocation = IntArray(2).also(dialogHost::getLocationOnScreen)
            val toolbarHeight = view.keyboardToolbarView.measuredHeight
            assertEquals(
                "caret clearance must use the dialog's keyboard edge",
                hostLocation[1] + DIALOG_HEIGHT_PX - DIALOG_IME_BOTTOM_PX - toolbarHeight,
                view.resolveToolbarTopOnScreenPx(toolbarHeight, keyboardOffsetPx = 0)
            )
        }
    }

    @Test
    fun `dismissing dialog removes keyboard toolbar and clears its viewport inset`() {
        withDialogEditor { _, _, view, dialog ->
            ViewCompat.dispatchApplyWindowInsets(
                view.keyboardToolbarView,
                imeInsets(DIALOG_IME_BOTTOM_PX)
            )
            assertTrue(
                "the visible toolbar reserves caret clearance",
                view.richTextView.viewportBottomInsetPxForTesting() > 0
            )

            dialog.dismiss()
            shadowOf(Looper.getMainLooper()).idle()

            assertNull("dialog dismissal removes its toolbar", view.keyboardToolbarView.parent)
            assertEquals("dialog dismissal clears the keyboard height", 0, view.currentImeBottom)
            assertEquals(
                "dialog dismissal clears caret clearance",
                0,
                view.richTextView.viewportBottomInsetPxForTesting()
            )
        }
    }

    @Test
    @Config(qualifiers = "w420dp-h900dp")
    fun `auto grow reserves the remaining toolbar overlap after a modal resizes`() {
        val html = "<p>Long note</p>".repeat(NOTE_LINES)
        withDialogEditor(scrollable = true, initialHtml = html) { _, host, view, _ ->
            val scroll = view.parent as ScrollView
            val editor = view.richTextView.editorEditText
            val toolbar = view.keyboardToolbarView
            val looper = shadowOf(Looper.getMainLooper())
            val resizedHeight = host.height - DIALOG_IME_BOTTOM_PX
            val originalHeight = view.height
            assertTrue("the document must scroll", originalHeight > host.height)
            editor.setSelection(editor.length())
            looper.idleFor(SCROLL_SETTLE_TIME)
            scroll.scrollTo(0, originalHeight)
            ViewCompat.dispatchApplyWindowInsets(toolbar, imeInsets(DIALOG_IME_BOTTOM_PX))
            looper.idle()
            scroll.layoutParams = scroll.layoutParams.apply { height = resizedHeight }
            looper.idleFor(SCROLL_SETTLE_TIME)
            scroll.computeScroll()

            assertTrue("toolbar should be visible", toolbar.isShown && toolbar.height > 0)
            assertEquals("the modal resized above the IME", resizedHeight, scroll.height)
            val overlap = resizedHeight - toolbar.top
            assertTrue("the toolbar still covers the bottom of the scroll view", overlap > 0)
            assertEquals(
                "reserve only the remaining overlap",
                originalHeight + overlap,
                view.height
            )
            assertEquals(
                "publish the same height to React",
                view.height,
                view.lastEmittedContentHeight
            )
            assertLastLineVisible(view, scroll)

            ViewCompat.dispatchApplyWindowInsets(toolbar, imeInsets(ACTIVITY_IME_BOTTOM_PX))
            looper.idleFor(SCROLL_SETTLE_TIME)
            assertEquals("closing the keyboard removes the spacer", originalHeight, view.height)
        }
    }

    @Test
    @Config(qualifiers = "w420dp-h900dp")
    fun `fixed editor keeps typed lines above the keyboard toolbar after a modal resizes`() {
        assertTypingAboveToolbar(autoGrow = false)
    }

    @Test
    @Config(qualifiers = "w420dp-h900dp")
    fun `auto grow keeps typed lines above the keyboard toolbar after a modal resizes`() {
        assertTypingAboveToolbar(autoGrow = true)
    }

    private fun assertTypingAboveToolbar(autoGrow: Boolean) {
        withDialogEditor(scrollable = autoGrow) { _, host, view, _ ->
            val editor = view.richTextView.editorEditText
            val toolbar = view.keyboardToolbarView
            val looper = shadowOf(Looper.getMainLooper())
            val scroll = view.parent as? ModalScrollView
            val viewport = scroll ?: view.richTextView.editorScrollView
            val resized = scroll ?: view
            val resizedHeight = host.height - DIALOG_IME_BOTTOM_PX
            ViewCompat.dispatchApplyWindowInsets(toolbar, imeInsets(DIALOG_IME_BOTTOM_PX))
            looper.idle()
            resized.layoutParams = resized.layoutParams.apply { height = resizedHeight }
            looper.idleFor(SCROLL_SETTLE_TIME)
            assertEquals("modal resized above IME", resizedHeight, resized.height)
            assertTrue("toolbar should be visible", toolbar.isShown && toolbar.height > 0)
            assertEquals(
                "reserve just the toolbar",
                toolbar.height,
                view.richTextView.viewportBottomInsetPxForTesting()
            )

            val input = requireNotNull(editor.onCreateInputConnection(EditorInfo()))
            assertTrue(input.commitText("Line of text\n".repeat(NOTE_LINES), 1))
            looper.idleFor(SCROLL_SETTLE_TIME)
            viewport.computeScroll()
            assertTrue("the document must scroll", editor.height > viewport.height)
            scroll?.freezeContentHeight = true
            assertTrue(input.commitText("Last line\nMore", 1))
            if (scroll != null) {
                looper.idleFor(SCROLL_SETTLE_TIME)
                assertTrue(
                    "React has a pending height",
                    view.lastEmittedContentHeight > view.height
                )
                scroll.freezeContentHeight = false
                scroll.requestLayout()
            }
            looper.idleFor(SCROLL_SETTLE_TIME)
            viewport.computeScroll()
            assertLastLineVisible(view, viewport)
            if (!autoGrow) {
                assertEquals(
                    "the native viewport and overlay layers end above the toolbar",
                    toolbar.top,
                    view.richTextView.editorViewport.bottom
                )
            }
        }
    }

    @Test
    @Config(qualifiers = "w420dp-h900dp")
    fun `fixed viewport recovers when the modal moves it across the toolbar edge`() {
        withDialogEditor { _, host, view, _ ->
            val toolbar = view.keyboardToolbarView
            val looper = shadowOf(Looper.getMainLooper())
            ViewCompat.dispatchApplyWindowInsets(toolbar, imeInsets(DIALOG_IME_BOTTOM_PX))
            looper.idleFor(SCROLL_SETTLE_TIME)
            val viewport = view.richTextView.editorViewport
            val available = toolbar.top
            assertTrue("the toolbar covers part of the modal", available in 1 until host.height)
            assertEquals("the viewport excludes keyboard and toolbar", available, viewport.height)

            val params = view.layoutParams as FrameLayout.LayoutParams
            view.layoutParams = params.apply { height = available }
            looper.idleFor(SCROLL_SETTLE_TIME)
            assertEquals("parent already reserved the toolbar", 0, view.richTextView.paddingBottom)
            assertEquals("the viewport must not shrink twice", available, viewport.height)

            view.layoutParams = params.apply {
                topMargin = available
                height = host.height - available
            }
            looper.idleFor(SCROLL_SETTLE_TIME)
            assertEquals("a fully covered viewport has no visible space", 0, viewport.height)

            view.layoutParams = params.apply {
                topMargin = 0
                height = host.height
            }
            ViewCompat.dispatchApplyWindowInsets(toolbar, imeInsets(ACTIVITY_IME_BOTTOM_PX))
            looper.idleFor(SCROLL_SETTLE_TIME)
            assertEquals("closing the keyboard restores the viewport", host.height, viewport.height)
        }
    }

    @Test
    @Config(qualifiers = "w420dp-h900dp")
    fun `floating table controls avoid the keyboard toolbar in the dialog`() {
        withDialogEditor { _, _, view, _ ->
            val toolbar = view.keyboardToolbarView
            val insets = imeInsets(DIALOG_IME_BOTTOM_PX)
            view.rootWindowInsetsForTesting = insets
            ViewCompat.dispatchApplyWindowInsets(toolbar, insets)
            shadowOf(Looper.getMainLooper()).idleFor(SCROLL_SETTLE_TIME)
            val origin = IntArray(2).also(toolbar::getLocationInWindow)
            val keyboard = requireNotNull(view.tableSelectionObstructions().keyboard)
            assertEquals(
                "floating controls stop at the toolbar",
                origin[1] / view.resources.displayMetrics.density,
                keyboard.top
            )
        }
    }

    private fun assertLastLineVisible(view: NativeEditorExpoView, viewport: ScrollView) {
        val editor = view.richTextView.editorEditText
        val toolbar = view.keyboardToolbarView
        assertEquals("caret stays on the last line", editor.length(), editor.selectionEnd)
        val textOrigin = IntArray(2).also(editor::getLocationOnScreen)
        val toolbarOrigin = IntArray(2).also(toolbar::getLocationOnScreen)
        val viewportOrigin = IntArray(2).also(viewport::getLocationOnScreen)
        val caretLine = editor.layout.getLineForOffset(editor.selectionEnd)
        val textTop = textOrigin[1] + editor.totalPaddingTop
        val lastLineTop = textTop + editor.layout.editorTextLineTop(caretLine)
        val lastLineBottom = textTop + editor.layout.editorTextLineBottom(caretLine)
        assertTrue(
            "last line $lastLineTop..$lastLineBottom must fit between the viewport top " +
                "${viewportOrigin[1]} and toolbar ${toolbarOrigin[1]}, scroll=${viewport.scrollY}",
            lastLineTop >= viewportOrigin[1] && lastLineBottom <= toolbarOrigin[1]
        )
    }

    // React Native applies the published content height in a later layout pass.
    private class ModalScrollView(context: Context) : ScrollView(context) {
        var freezeContentHeight = false

        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            if (!freezeContentHeight) super.onLayout(changed, left, top, right, bottom)
        }
    }

    private fun withDialogEditor(
        scrollable: Boolean = false,
        initialHtml: String? = null,
        block: (FrameLayout, FrameLayout, NativeEditorExpoView, Dialog) -> Unit
    ) {
        withFocusedViewForNativeInput(initialHtml) { activity, view, _, _ ->
            val activityHost = activity.findViewById<FrameLayout>(android.R.id.content)
            val dialog = Dialog(activity)
            val modalContent = FrameLayout(activity)
            val toolbar = view.keyboardToolbarView
            try {
                (view.parent as ViewGroup).removeView(view)
                if (scrollable) {
                    view.setHeightBehavior("autoGrow")
                    val scroll = ModalScrollView(activity)
                    scroll.addView(
                        view,
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    )
                    modalContent.addView(scroll)
                } else {
                    modalContent.addView(view)
                }
                dialog.setContentView(modalContent)
                dialog.show()
                requireNotNull(dialog.window).setLayout(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
                shadowOf(Looper.getMainLooper()).idle()
                assertTrue(
                    "the editor focuses in the dialog",
                    view.richTextView.activeTextInput.requestFocus()
                )
                view.updateKeyboardToolbarVisibility()
                val dialogHost = dialog.findViewById<FrameLayout>(android.R.id.content)
                assertSame(
                    "the editor belongs to the dialog root",
                    dialogHost.rootView,
                    view.rootView
                )
                assertSame(
                    "the Expo context still resolves the activity",
                    activity,
                    view.resolveActivity(view.context)
                )
                block(activityHost, dialogHost, view, dialog)
            } finally {
                dialog.dismiss()
                shadowOf(Looper.getMainLooper()).idle()
                (toolbar.parent as? ViewGroup)?.removeView(toolbar)
            }
        }
    }

    private fun imeInsets(bottom: Int): WindowInsetsCompat = WindowInsetsCompat.Builder()
        .setInsets(WindowInsetsCompat.Type.ime(), Insets.of(0, 0, 0, bottom))
        .build()

    private companion object {
        val SCROLL_SETTLE_TIME: Duration = Duration.ofSeconds(1)
        const val NOTE_LINES = 100
        const val ACTIVITY_WIDTH_PX = 1080
        const val ACTIVITY_HEIGHT_PX = 1800
        const val DIALOG_WIDTH_PX = 320
        const val DIALOG_HEIGHT_PX = 1000
        const val ACTIVITY_IME_BOTTOM_PX = 0
        const val DIALOG_IME_BOTTOM_PX = 300
    }
}
