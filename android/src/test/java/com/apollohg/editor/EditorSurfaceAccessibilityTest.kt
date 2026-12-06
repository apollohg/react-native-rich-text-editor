package com.apollohg.editor

import android.app.Activity
import android.content.Context
import android.os.Bundle
import android.view.View
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private const val TYPED_TEXT = "z"

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class EditorSurfaceAccessibilityTest {
    private class EventParent(context: Context) : FrameLayout(context) {
        val events = mutableListOf<AccessibilityEvent>()

        override fun onRequestSendAccessibilityEvent(
            child: View,
            event: AccessibilityEvent
        ): Boolean {
            events += AccessibilityEvent(event)
            return super.onRequestSendAccessibilityEvent(child, event)
        }
    }

    @Test
    fun `full production render publishes exact text replacement event`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        shadowOf(activity.getSystemService(AccessibilityManager::class.java)).setEnabled(true)
        val parent = EventParent(activity)
        val editor = EditorEditText(activity)
        parent.addView(editor)
        activity.setContentView(parent)
        editor.applyRenderJSON(render("before"))
        editor.setSelection(0)
        editor.requestFocus()
        val before = editor.text.toString()
        parent.events.clear()

        editor.applyRenderJSON(render("replacement"))

        val events = parent.events.filter {
            it.eventType ==
                AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED
        }
        assertEquals(1, events.size)
        val event = events.single()
        assertEquals(before, event.beforeText.toString())
        assertEquals(0, event.fromIndex)
        assertEquals(before.length, event.removedCount)
        assertEquals(editor.text.length, event.addedCount)
        assertEquals(listOf(editor.text.toString()), event.text.map { it.toString() })
        assertEquals("android.widget.EditText", event.className.toString())
    }

    @Test
    fun `full render with identical characters does not announce a text change`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        shadowOf(activity.getSystemService(AccessibilityManager::class.java)).setEnabled(true)
        val parent = EventParent(activity)
        val editor = EditorEditText(activity)
        parent.addView(editor)
        activity.setContentView(parent)
        editor.applyRenderJSON(render("unchanged"))
        editor.requestFocus()
        parent.events.clear()

        editor.applyRenderJSON(render("unchanged"))

        assertTrue(parent.events.none { it.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED })
    }

    @Test
    fun `inline node render announces text and selection without edge characters`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        shadowOf(activity.getSystemService(AccessibilityManager::class.java)).setEnabled(true)
        val parent = EventParent(activity)
        val editor = EditorEditText(activity)
        parent.addView(editor)
        activity.setContentView(parent)
        editor.applyRenderJSON(render("before"))
        editor.requestFocus()
        parent.events.clear()
        val spoken = InlineNodeRenderFixture.TEXT_BEFORE_NODE + InlineNodeRenderFixture.NODE_TEXT +
            InlineNodeRenderFixture.TEXT_AFTER_NODE
        val nodeEnd = InlineNodeRenderFixture.TEXT_BEFORE_NODE.length + START_EDGE.length +
            InlineNodeRenderFixture.NODE_TEXT.length + END_EDGE.length
        val spokenNodeEnd =
            InlineNodeRenderFixture.TEXT_BEFORE_NODE.length +
                InlineNodeRenderFixture.NODE_TEXT.length

        editor.applyRenderJSON(InlineNodeRenderFixture.tagBlock().toString())
        val render = parent.events.single {
            it.eventType ==
                AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED
        }
        assertEquals(listOf(spoken), render.text.map { it.toString() })
        assertEquals(spoken.length, render.addedCount)

        parent.events.clear()
        editor.setSelection(nodeEnd)
        val selection = parent.events.last {
            it.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED
        }
        assertEquals(spokenNodeEnd, selection.fromIndex)
        assertEquals(spokenNodeEnd, selection.toIndex)
        assertEquals(spoken.length, selection.itemCount)

        parent.events.clear()
        editor.text.insert(nodeEnd, TYPED_TEXT)
        val typed = parent.events.single {
            it.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED
        }
        assertEquals(spoken, typed.beforeText.toString())
        assertEquals(spokenNodeEnd, typed.fromIndex)
        assertEquals(0, typed.removedCount)
        assertEquals(TYPED_TEXT.length, typed.addedCount)
    }

    @Test
    fun `character traversal from a node edge announces the node text`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        shadowOf(activity.getSystemService(AccessibilityManager::class.java)).setEnabled(true)
        val parent = EventParent(activity)
        val editor = EditorEditText(activity)
        parent.addView(editor)
        activity.setContentView(parent)
        editor.applyRenderJSON(InlineNodeRenderFixture.tagBlock().toString())
        editor.requestFocus()
        val nodeStart = InlineNodeRenderFixture.TEXT_BEFORE_NODE.length
        editor.setSelection(nodeStart)
        parent.events.clear()

        assertTrue(
            editor.performAccessibilityAction(
                AccessibilityNodeInfo.ACTION_NEXT_AT_MOVEMENT_GRANULARITY,
                Bundle().apply {
                    putInt(
                        AccessibilityNodeInfo.ACTION_ARGUMENT_MOVEMENT_GRANULARITY_INT,
                        AccessibilityNodeInfo.MOVEMENT_GRANULARITY_CHARACTER
                    )
                }
            )
        )

        val traversed = parent.events.single {
            it.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_TRAVERSED_AT_MOVEMENT_GRANULARITY
        }
        val spoken = traversed.text.single().toString()
        assertEquals(
            "from=${traversed.fromIndex} to=${traversed.toIndex} text=$spoken",
            InlineNodeRenderFixture.NODE_TEXT,
            spoken.substring(traversed.fromIndex, traversed.toIndex)
        )
    }

    private fun render(text: String) = """
        [{"type":"blockStart","nodeType":"paragraph","depth":0},
        {"type":"textRun","text":"$text","marks":[]},
        {"type":"blockEnd"}]
    """.trimIndent()
}
