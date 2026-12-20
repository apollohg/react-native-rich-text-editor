package com.apollohg.editor

import android.app.Dialog
import android.os.Looper
import android.view.View
import android.view.ViewGroup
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
        withDialogEditor(scrollable = true) { _, host, view, _ ->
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
            assertEquals("caret stays on the last line", editor.length(), editor.selectionEnd)
            val textOrigin = IntArray(2).also(editor::getLocationOnScreen)
            val toolbarOrigin = IntArray(2).also(toolbar::getLocationOnScreen)
            val viewportOrigin = IntArray(2).also(scroll::getLocationOnScreen)
            val caretLine = editor.layout.getLineForOffset(editor.selectionEnd)
            val textTop = textOrigin[1] + editor.totalPaddingTop
            val lastLineTop = textTop + editor.layout.editorTextLineTop(caretLine)
            val lastLineBottom = textTop + editor.layout.editorTextLineBottom(caretLine)
            assertTrue(
                "last line $lastLineTop..$lastLineBottom must fit between the viewport top " +
                    "${viewportOrigin[1]} and toolbar ${toolbarOrigin[1]}, scroll=${scroll.scrollY}",
                lastLineTop >= viewportOrigin[1] && lastLineBottom <= toolbarOrigin[1]
            )

            ViewCompat.dispatchApplyWindowInsets(toolbar, imeInsets(ACTIVITY_IME_BOTTOM_PX))
            looper.idleFor(SCROLL_SETTLE_TIME)
            assertEquals("closing the keyboard removes the spacer", originalHeight, view.height)
        }
    }

    private fun withDialogEditor(
        scrollable: Boolean = false,
        block: (FrameLayout, FrameLayout, NativeEditorExpoView, Dialog) -> Unit
    ) {
        val html = if (scrollable) "<p>Long note</p>".repeat(NOTE_LINES) else null
        withFocusedViewForNativeInput(html) { activity, view, _, _ ->
            val activityHost = activity.findViewById<FrameLayout>(android.R.id.content)
            val dialog = Dialog(activity)
            val modalContent = FrameLayout(activity)
            val toolbar = view.keyboardToolbarView
            try {
                (view.parent as ViewGroup).removeView(view)
                if (scrollable) {
                    view.setHeightBehavior("autoGrow")
                    val scroll = ScrollView(activity)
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
