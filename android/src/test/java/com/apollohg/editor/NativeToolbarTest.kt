package com.apollohg.editor

import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Rect
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Looper
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.util.DisplayMetrics
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.GridLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.PopupWindow
import android.widget.ScrollView
import androidx.appcompat.R as AppCompatR
import androidx.appcompat.view.ContextThemeWrapper
import androidx.appcompat.widget.PopupMenu
import androidx.core.graphics.drawable.toBitmap
import androidx.core.view.children
import com.google.android.material.R as MaterialR
import com.google.android.material.color.MaterialColors
import kotlin.math.roundToInt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class NativeToolbarTest {
    @Test
    fun `group icon follows live selection and falls back for ambiguous state`() {
        val toolbar = EditorKeyboardToolbarView(RuntimeEnvironment.getApplication())
        toolbar.setItems(
            NativeToolbarItem.fromJson(
                """
            [{"type":"group","key":"format","label":"Format",
              "icon":{"type":"glyph","text":"F"},"iconSource":"activeChild",
              "items":[
                {"type":"mark","mark":"bold","label":"Bold","icon":{"type":"glyph","text":"B"}},
                {"type":"mark","mark":"italic","label":"Italic","icon":{"type":"glyph","text":"I"}}
              ]}]
        """
            )
        )
        val button = requireNotNull(toolbar.buttonAtForTesting(0))
        for ((marks, expected) in listOf(
            """{"bold":true}""" to "B",
            """{"italic":true}""" to "I",
            """{"bold":true,"italic":true}""" to "F",
            "{}" to "F"
        )) {
            toolbar.applyState(
                NativeToolbarState.fromState(
                    org.json.JSONObject("""{"marks":$marks,"allowedMarks":["bold","italic"]}"""),
                    null
                )
            )
            assertEquals("Group icon for $marks", expected, button.text.toString())
            assertEquals("Format", button.contentDescription)
        }
    }

    @Test
    fun `group disclosure defaults on and hiding it preserves inline actions`() {
        val toolbar = EditorKeyboardToolbarView(RuntimeEnvironment.getApplication())
        val group = NativeToolbarItem.fromJson(
            """
            [{"type":"group","key":"format","label":"Format","icon":{"type":"glyph","text":"F"},
              "items":[{"type":"action","key":"custom","label":"Custom","icon":{"type":"glyph","text":"C"}}]}]
        """
        ).single()
        toolbar.setItems(listOf(group))
        assertEquals(
            ToolbarGroupDisclosure.DOWN,
            (toolbar.buttonAtForTesting(0) as ToolbarImageButton).disclosure
        )
        for (direction in listOf("up", "down")) {
            val decoded = NativeToolbarItem.fromJson(
                """
                [{"type":"group","key":"format","label":"Format","disclosure":"$direction",
                  "icon":{"type":"glyph","text":"F"},"items":[
                    {"type":"action","key":"custom","label":"Custom","icon":{"type":"glyph","text":"C"}}
                  ]}]
            """
            ).single()
            toolbar.setItems(listOf(decoded))
            assertEquals(
                direction,
                (toolbar.buttonAtForTesting(0) as ToolbarImageButton).disclosure.wireValue
            )
        }
        toolbar.setItems(listOf(group.copy(disclosure = ToolbarGroupDisclosure.NONE)))
        assertFalse((toolbar.buttonAtForTesting(0) as ToolbarImageButton).showsDisclosure)
        toolbar.buttonAtForTesting(0)!!.performClick()
        assertEquals(2, toolbar.buttonCountForTesting())
        var action: String? = null
        toolbar.onPressItem = { action = it.key }
        toolbar.buttonAtForTesting(1)!!.performClick()
        assertEquals("custom", action)
        assertEquals(1, toolbar.buttonCountForTesting())
    }

    private fun withMenuToolbar(test: (EditorKeyboardToolbarView) -> Unit) {
        org.robolectric.Robolectric.buildActivity(
            android.app.Activity::class.java
        ).setup().use { controller ->
            controller.get().setTheme(AppCompatR.style.Theme_AppCompat_Light_NoActionBar)
            val toolbar = EditorKeyboardToolbarView(controller.get())
            controller.get().setContentView(toolbar)
            try {
                test(toolbar)
            } finally {
                ReflectionHelpers.getField<PopupMenu?>(toolbar, "groupPopup")?.dismiss()
            }
        }
    }

    private fun openGroupPopup(toolbar: EditorKeyboardToolbarView): PopupMenu {
        requireNotNull(toolbar.buttonAtForTesting(0)).performClick()
        return ReflectionHelpers.getField(toolbar, "groupPopup")
    }

    @Test
    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    fun `each heading level draws distinct artwork on its popup menu row`() {
        withMenuToolbar { toolbar ->
            val levels = 1..6
            val headings = levels.joinToString { level ->
                """{"type":"heading","level":$level,"label":"Heading $level","icon":{"type":"default","id":"h$level"}}"""
            }
            toolbar.setItems(
                NativeToolbarItem.fromJson(
                    """[{"type":"group","key":"headings","label":"Headings","presentation":"menu",
                     "icon":{"type":"glyph","text":"H"},"items":[$headings]}]"""
                )
            )
            toolbar.applyState(
                NativeToolbarState.empty.copy(
                    commands = levels.associate { "toggleHeading$it" to true }
                )
            )
            val menu = openGroupPopup(toolbar).menu
            assertEquals(levels.count(), menu.size())
            val icons = mutableListOf<Bitmap>()
            for (level in levels) {
                val row = menu.getItem(level - levels.first)
                val bitmap = requireNotNull(row.icon) { "Missing icon for ${row.title}" }.toBitmap()
                assertFalse(
                    "${row.title} repeats another heading icon",
                    icons.any {
                        it.sameAs(bitmap)
                    }
                )
                icons.add(bitmap)
            }
        }
    }

    @Test
    fun `custom action and open menu follow selection attributes`() {
        withMenuToolbar { toolbar ->
            toolbar.setItems(
                NativeToolbarItem.fromJson(
                    """[{"type":"group","key":"size","label":"Size","icon":{"type":"glyph","text":"S"},
                    "presentation":"menu","iconSource":"activeChild","items":[
                      {"type":"action","key":"small","label":"Small","icon":{"type":"glyph","text":"1"},
                       "isActive":true,"activeWhen":{"mark":"textStyle","attribute":"size","value":1}},
                      {"type":"action","key":"auto","label":"Auto","icon":{"type":"glyph","text":"A"},
                       "activeWhen":{"mark":"textStyle","attribute":"size","value":true}},
                      {"type":"action","key":"reset","label":"Reset","icon":{"type":"glyph","text":"R"},
                       "activeWhen":{"mark":"textStyle","attribute":"size","value":null}}
                    ]},
                    {"type":"action","key":"large","label":"Large","icon":{"type":"glyph","text":"L"},
                     "activeWhen":{"mark":"textStyle","attribute":"size","value":"large"}}]"""
                )
            )
            val group = requireNotNull(toolbar.buttonAtForTesting(0))
            val large = requireNotNull(toolbar.buttonAtForTesting(1))
            val menu = openGroupPopup(toolbar).menu
            fun checkSelection(
                attrs: String,
                icon: String,
                selected: String?,
                largeActive: Boolean = false
            ) {
                val state = org.json.JSONObject("""{"markAttrs":{"textStyle":$attrs}}""")
                toolbar.applyState(NativeToolbarState.fromState(state, null))
                assertEquals("Group icon for $attrs", icon, group.text.toString())
                assertEquals("Group selection for $attrs", selected != null, group.isSelected)
                assertEquals("Large button for $attrs", largeActive, large.isSelected)
                val labels = listOf("Small", "Auto", "Reset")
                assertEquals(
                    "Visible rows for $attrs",
                    labels.map { if (it == selected) "$it ✓" else it },
                    List(menu.size()) { menu.getItem(it).title.toString() }
                )
            }
            checkSelection("""{"size":1.0}""", "1", "Small")
            checkSelection("""{"size":true}""", "A", "Auto")
            checkSelection("""{"size":null}""", "R", "Reset")
            checkSelection("""{"size":"large"}""", "S", null, largeActive = true)
            checkSelection("{}", "S", null)
        }
    }

    @Test
    fun `menu styles mark active rows without checkboxes and dispatch their original actions`() {
        withMenuToolbar { toolbar ->
            val activeColor = Color.rgb(12, 34, 56)
            val activeRows = setOf(0, 1)
            toolbar.applyTheme(EditorToolbarTheme(buttonActiveColor = activeColor))
            val items = NativeToolbarItem.fromJson(
                """[{"type":"group","key":"styles","label":"Text Style","presentation":"menu","icon":{"type":"glyph","text":"T"},
                    "items":[{"type":"action","key":"normal","label":"Normal","isActive":true,"icon":{"type":"glyph","text":"N"}},
                        {"type":"heading","level":1,"label":"Heading 1","icon":{"type":"default","id":"h1"}},
                        {"type":"heading","level":2,"label":"Heading 2","icon":{"type":"default","id":"h2"}}]}]"""
            )
            toolbar.setItems(items)
            toolbar.applyState(
                NativeToolbarState.fromState(
                    org.json.JSONObject(
                        """{"nodes":{"h1":true},"commands":{"toggleHeading1":true,"toggleHeading2":false}}"""
                    ),
                    null
                )
            )
            val selected = mutableListOf<NativeToolbarItem>()
            toolbar.onPressItem = { selected.add(it) }
            openGroupPopup(toolbar).let { popup ->
                assertEquals(
                    "The group stays a popup, without inline children",
                    1,
                    toolbar.buttonCountForTesting()
                )
                assertEquals(3, popup.menu.size())
                items.single().items.forEachIndexed { index, child ->
                    val row = popup.menu.getItem(index)
                    val title = requireNotNull(row.title)
                    val active = index in activeRows
                    val titleColors = (title as? Spanned)
                        ?.getSpans(0, title.length, ForegroundColorSpan::class.java)
                        ?.map { it.foregroundColor }
                        .orEmpty()
                    assertEquals(
                        "${child.label} active=$active must show its state in the row title",
                        if (active) "${child.label} ✓" else child.label,
                        title.toString()
                    )
                    assertEquals(
                        "${child.label} active=$active title colours",
                        if (active) listOf(activeColor) else emptyList(),
                        titleColors
                    )
                    assertFalse("${child.label} must not display a checkbox", row.isCheckable)
                    assertFalse("${child.label} must not retain checked state", row.isChecked)
                }
                assertTrue(popup.menu.getItem(0).isEnabled)
                assertTrue(popup.menu.getItem(1).isEnabled)
                assertFalse(popup.menu.getItem(2).isEnabled)
                assertTrue(popup.menu.performIdentifierAction(0, 0))
                assertTrue(popup.menu.performIdentifierAction(1, 0))
                assertFalse(popup.menu.performIdentifierAction(2, 0))
                assertEquals(items.single().items.take(2), selected)
            }
        }
    }

    @Test
    fun `alignment buttons reflect explicit mixed inherited and unavailable engine state`() {
        val toolbar = EditorKeyboardToolbarView(RuntimeEnvironment.getApplication())
        val items = NativeToolbarItem.fromJson(
            """[{"type":"textAlign","align":"left","label":"Left","icon":{"type":"default","id":"alignLeft"}},
                {"type":"textAlign","align":"center","label":"Centre","icon":{"type":"default","id":"alignCenter"}},
                {"type":"textAlign","align":"right","label":"Right","icon":{"type":"default","id":"alignRight"}},
                {"type":"textAlign","align":null,"label":"Reset","icon":{"type":"default","id":"alignReset"}}]"""
        )
        assertEquals("All alignment controls must survive native decoding", 4, items.size)
        toolbar.setItems(items)
        for (alignment in listOf("left", "center", "right", "mixed", null)) {
            toolbar.applyState(
                NativeToolbarState.fromState(
                    org.json.JSONObject().put("textAlign", alignment ?: org.json.JSONObject.NULL)
                        .put(
                            "commands",
                            org.json.JSONObject().put("setTextAlign", true)
                                .put("unsetTextAlign", alignment != null)
                        ),
                    null
                )
            )
            listOf("left", "center", "right", null).forEachIndexed { index, value ->
                val button = requireNotNull(toolbar.buttonAtForTesting(index))
                assertEquals(
                    "active control for $alignment at $index",
                    value == alignment,
                    button.isSelected
                )
                assertEquals(
                    "availability for $alignment at $index",
                    index != 3 || alignment != null,
                    button.isEnabled
                )
            }
        }
        toolbar.applyState(NativeToolbarState.empty)
        repeat(items.size) { assertFalse(requireNotNull(toolbar.buttonAtForTesting(it)).isEnabled) }
    }

    @Test
    fun `justify item follows its own availability`() {
        assertEquals(
            listOf("left", "center", "right", "justify"),
            NativeToolbarItem.defaults.mapNotNull { it.align }
        )
        val toolbar = EditorKeyboardToolbarView(RuntimeEnvironment.getApplication())
        val items = NativeToolbarItem.fromJson(
            """[{"type":"textAlign","align":"left","label":"Left","icon":{"type":"default","id":"alignLeft"}},
                {"type":"textAlign","align":"justify","label":"Justify","icon":{"type":"default","id":"alignJustify"}}]"""
        )
        assertEquals(listOf("left", "justify"), items.map { it.align })
        assertEquals("format-align-justify", items.last().icon?.resolvedMaterialIconName())
        toolbar.setItems(items)
        for (accepted in listOf(false, true)) {
            toolbar.applyState(
                NativeToolbarState.fromState(
                    org.json.JSONObject().put("textAlign", if (accepted) "justify" else "left")
                        .put(
                            "commands",
                            org.json.JSONObject().put("setTextAlign", true)
                                .put("unsetTextAlign", true)
                                .put("setTextAlignJustify", accepted)
                        ),
                    null
                )
            )
            val left = requireNotNull(toolbar.buttonAtForTesting(0))
            val justify = requireNotNull(toolbar.buttonAtForTesting(1))
            assertTrue("left enabled when justify accepted=$accepted", left.isEnabled)
            assertEquals("justify enabled", accepted, justify.isEnabled)
            assertEquals("justify active", accepted, justify.isSelected)
        }
    }

    @Test
    fun `text button widths survive theme changes and respect minimum width`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val toolbar = EditorKeyboardToolbarView(context)
        val requestedWidth = 120
        val minimumWidth = 140
        toolbar.setItems(
            NativeToolbarItem.fromJson(
                """
            [
              {"type":"action","key":"normal","label":"Normal",
               "icon":{"type":"glyph","text":"Normal"},"buttonStyle":{"width":120}},
              {"type":"action","key":"heading","label":"Heading 1",
               "icon":{"type":"glyph","text":"Heading 1"},"buttonStyle":{"width":100,"minWidth":140}},
              {"type":"action","key":"minimum","label":"Minimum",
               "icon":{"type":"glyph","text":"Normal"},"buttonStyle":{"minWidth":140}}
            ]
                """.trimIndent()
            )
        )

        for (height in listOf(32f, 60f)) {
            toolbar.applyTheme(EditorToolbarTheme(height = height))
            val normal = requireNotNull(toolbar.buttonAtForTesting(0))
            val heading = requireNotNull(toolbar.buttonAtForTesting(1))
            val minimum = requireNotNull(toolbar.buttonAtForTesting(2))
            assertEquals((requestedWidth * density).toInt(), normal.layoutParams.width)
            assertEquals((minimumWidth * density).toInt(), heading.layoutParams.width)
            assertEquals(LinearLayout.LayoutParams.WRAP_CONTENT, minimum.layoutParams.width)
            assertEquals((minimumWidth * density).toInt(), minimum.minimumWidth)
        }
    }

    @Test
    fun `default toolbar uses ProseMirror node names`() {
        assertEquals(
            listOf("bullet_list", "ordered_list"),
            NativeToolbarItem.defaults.mapNotNull { it.listType?.wireValue }
        )
        assertEquals(
            listOf("hard_break", "horizontal_rule"),
            NativeToolbarItem.defaults.mapNotNull { it.nodeType }
        )

        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        toolbar.applyState(
            NativeToolbarState(
                marks = emptyMap(),
                nodes = mapOf("bullet_list" to true, "list_item" to true),
                commands = mapOf("wrapBulletList" to true, "wrapOrderedList" to true),
                allowedMarks = emptySet(),
                insertableNodes = setOf("hard_break", "horizontal_rule"),
                canUndo = false,
                canRedo = false
            )
        )

        val buttonItems =
            NativeToolbarItem.defaults.filter { it.type != ToolbarItemKind.SEPARATOR }
        fun defaultButton(matches: (NativeToolbarItem) -> Boolean) =
            requireNotNull(toolbar.buttonAtForTesting(buttonItems.indexOfFirst(matches)))
        assertTrue(defaultButton { it.listType?.wireValue == "bullet_list" }.isSelected)
        assertTrue(defaultButton { it.nodeType == "hard_break" }.isEnabled)
        assertTrue(defaultButton { it.nodeType == "horizontal_rule" }.isEnabled)
    }

    @Test
    fun `toolbar list parsing preserves supported wire spellings`() {
        val spellings = listOf("bullet_list", "ordered_list", "bulletList", "orderedList")
        for (spelling in spellings) {
            val items = NativeToolbarItem.fromJson(
                """
                [{
                  "type": "list",
                  "listType": "$spelling",
                  "label": "List",
                  "icon": { "type": "default", "id": "bulletList" }
                }]
                """.trimIndent()
            )
            assertEquals(spelling, items.single().listType?.wireValue)
            assertEquals("•≡", items.single().icon?.resolvedGlyphText())
        }
        assertEquals(
            NativeToolbarItem.defaults,
            NativeToolbarItem.fromJson("""[{"type":"SEPARATOR"}]""")
        )
    }

    @Test
    fun `toolbar items parse platform material icons and action state`() {
        val items = NativeToolbarItem.fromJson(
            """
            [
              {
                "type": "action",
                "key": "mention",
                "label": "Mention",
                "icon": {
                  "type": "platform",
                  "android": { "type": "material", "name": "at" },
                  "fallbackText": "@"
                },
                "isActive": true,
                "isDisabled": false
              }
            ]
            """.trimIndent()
        )

        assertEquals(1, items.size)
        assertEquals(ToolbarItemKind.ACTION, items[0].type)
        assertEquals("at", items[0].icon?.resolvedMaterialIconName())
        assertTrue(items[0].isActive)
        assertFalse(items[0].isDisabled)
    }

    @Test
    fun `toolbar items parse heading buttons`() {
        val items = NativeToolbarItem.fromJson(
            """
            [
              {
                "type": "heading",
                "level": 3,
                "label": "Heading 3",
                "icon": { "type": "default", "id": "h3" }
              }
            ]
            """.trimIndent()
        )

        assertEquals(1, items.size)
        assertEquals(ToolbarItemKind.HEADING, items[0].type)
        assertEquals(3, items[0].headingLevel)
        assertEquals("H3", items[0].icon?.resolvedGlyphText())
    }

    @Test
    fun `toolbar items parse grouped buttons`() {
        val items = NativeToolbarItem.fromJson(
            """
            [
              {
                "type": "group",
                "key": "headings",
                "label": "Headings",
                "icon": { "type": "glyph", "text": "H" },
                "presentation": "menu",
                "placement": "start",
                "items": [
                  {
                    "type": "heading",
                    "level": 1,
                    "label": "Heading 1",
                    "icon": { "type": "default", "id": "h1" }
                  },
                  {
                    "type": "heading",
                    "level": 2,
                    "label": "Heading 2",
                    "icon": { "type": "default", "id": "h2" },
                    "placement": "end"
                  }
                ]
              }
            ]
            """.trimIndent()
        )

        assertEquals(1, items.size)
        assertEquals(ToolbarItemKind.GROUP, items[0].type)
        assertEquals(ToolbarGroupPresentation.MENU, items[0].presentation)
        assertEquals(ToolbarItemPlacement.START, items[0].placement)
        assertEquals(2, items[0].items.size)
        assertEquals(ToolbarItemKind.HEADING, items[0].items[0].type)
        assertEquals(ToolbarItemPlacement.END, items[0].items[1].placement)
    }

    @Test
    fun `material icon registry resolves glyph and typeface`() {
        val context = RuntimeEnvironment.getApplication()
        val glyph = MaterialIconRegistry.glyphForName(context, "at")
        val typeface = MaterialIconRegistry.typeface(context)

        assertNotNull(glyph)
        assertTrue(glyph!!.isNotEmpty())
        assertNotNull(typeface)
    }

    @Test
    fun `toolbar state parses allowed marks insertable nodes and history`() {
        val state = NativeToolbarState.fromUpdateJson(
            """
            {
              "activeState": {
                "marks": { "bold": true },
                "nodes": { "paragraph": true },
                "commands": { "wrapBulletList": true },
                "allowedMarks": ["bold", "italic"],
                "insertableNodes": ["horizontalRule", "hardBreak"]
              },
              "historyState": {
                "canUndo": true,
                "canRedo": false
              }
            }
            """.trimIndent()
        )

        requireNotNull(state)
        assertTrue(state.marks["bold"] == true)
        assertTrue(state.allowedMarks.contains("italic"))
        assertTrue(state.insertableNodes.contains("hardBreak"))
        assertTrue(state.commands["wrapBulletList"] == true)
        assertTrue(state.canUndo)
        assertFalse(state.canRedo)
    }

    @Test
    fun `native toolbar heading button uses command and node state`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        toolbar.setItems(
            listOf(
                NativeToolbarItem(
                    type = ToolbarItemKind.HEADING,
                    label = "Heading 2",
                    icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.H2),
                    headingLevel = 2
                )
            )
        )
        toolbar.applyState(
            NativeToolbarState(
                marks = emptyMap(),
                nodes = mapOf("h2" to true),
                commands = mapOf("toggleHeading2" to true),
                allowedMarks = emptySet(),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        val headingButton = requireNotNull(toolbar.buttonAtForTesting(0))
        assertTrue(headingButton.isEnabled)
        assertNotNull(headingButton.background)
    }

    @Test
    fun `native toolbar paragraph button stays pressable in paragraphs`() {
        val items = NativeToolbarItem.fromJson(
            """
            [
              {
                "type": "paragraph",
                "label": "Normal text",
                "icon": { "type": "default", "id": "paragraph" }
              }
            ]
            """.trimIndent()
        )
        assertEquals(ToolbarItemKind.PARAGRAPH, items.single().type)
        assertEquals("¶", items.single().icon?.resolvedGlyphText())
        assertEquals("format-pilcrow", items.single().icon?.resolvedMaterialIconName())

        val toolbar = EditorKeyboardToolbarView(RuntimeEnvironment.getApplication())
        toolbar.setItems(items)
        data class Case(
            val selection: String,
            val nodes: Map<String, Boolean>,
            val offered: Boolean,
            val enabled: Boolean,
            val selected: Boolean
        )
        listOf(
            Case(
                selection = "heading",
                nodes = mapOf("h2" to true),
                offered = true,
                enabled = true,
                selected = false
            ),
            Case(
                selection = "paragraph",
                nodes = mapOf("paragraph" to true),
                offered = false,
                enabled = true,
                selected = true
            ),
            Case(
                selection = "image",
                nodes = mapOf("image" to true),
                offered = false,
                enabled = false,
                selected = false
            )
        ).forEach { case ->
            toolbar.applyState(
                NativeToolbarState(
                    marks = emptyMap(),
                    nodes = case.nodes,
                    commands = mapOf("setParagraph" to case.offered),
                    allowedMarks = emptySet(),
                    insertableNodes = emptySet(),
                    canUndo = false,
                    canRedo = false
                )
            )
            val button = requireNotNull(toolbar.buttonAtForTesting(0))
            assertEquals("enabled in ${case.selection}", case.enabled, button.isEnabled)
            assertEquals("selected in ${case.selection}", case.selected, button.isSelected)
        }
    }

    @Test
    fun `native toolbar enables list depth commands for task lists`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        toolbar.setItems(
            listOf(
                NativeToolbarItem(
                    type = ToolbarItemKind.COMMAND,
                    label = "Indent",
                    icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.INDENT_LIST),
                    command = ToolbarCommand.INDENT_LIST
                ),
                NativeToolbarItem(
                    type = ToolbarItemKind.COMMAND,
                    label = "Outdent",
                    icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.OUTDENT_LIST),
                    command = ToolbarCommand.OUTDENT_LIST
                )
            )
        )
        toolbar.applyState(
            NativeToolbarState(
                marks = emptyMap(),
                nodes = mapOf("taskList" to true, "taskItem" to true),
                commands = mapOf("indentList" to true, "outdentList" to true),
                allowedMarks = emptySet(),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        assertTrue(requireNotNull(toolbar.buttonAtForTesting(0)).isEnabled)
        assertTrue(requireNotNull(toolbar.buttonAtForTesting(1)).isEnabled)
    }

    @Test
    fun `native toolbar expands grouped buttons inline`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        toolbar.setItems(
            listOf(
                NativeToolbarItem(
                    type = ToolbarItemKind.GROUP,
                    key = "headings",
                    label = "Headings",
                    icon = NativeToolbarIcon(glyphText = "H"),
                    presentation = ToolbarGroupPresentation.EXPAND,
                    items = listOf(
                        NativeToolbarItem(
                            type = ToolbarItemKind.HEADING,
                            label = "Heading 1",
                            icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.H1),
                            headingLevel = 1
                        ),
                        NativeToolbarItem(
                            type = ToolbarItemKind.HEADING,
                            label = "Heading 2",
                            icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.H2),
                            headingLevel = 2
                        )
                    )
                )
            )
        )
        toolbar.applyState(
            NativeToolbarState(
                marks = emptyMap(),
                nodes = emptyMap(),
                commands = mapOf("toggleHeading1" to true, "toggleHeading2" to true),
                allowedMarks = emptySet(),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        assertEquals(1, toolbar.buttonCountForTesting())

        requireNotNull(toolbar.buttonAtForTesting(0)).performClick()

        assertEquals(3, toolbar.buttonCountForTesting())
        assertEquals("Heading 1", toolbar.buttonAtForTesting(1)?.contentDescription)
        assertEquals("Heading 2", toolbar.buttonAtForTesting(2)?.contentDescription)
    }

    @Test
    fun `native toolbar lets grouped children override parent placement`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        toolbar.setItems(
            listOf(
                NativeToolbarItem(
                    type = ToolbarItemKind.GROUP,
                    key = "headings",
                    label = "Headings",
                    icon = NativeToolbarIcon(glyphText = "H"),
                    placement = ToolbarItemPlacement.START,
                    presentation = ToolbarGroupPresentation.EXPAND,
                    items = listOf(
                        NativeToolbarItem(
                            type = ToolbarItemKind.ACTION,
                            key = "inherited",
                            label = "Inherited",
                            icon = NativeToolbarIcon(glyphText = "I")
                        ),
                        NativeToolbarItem(
                            type = ToolbarItemKind.ACTION,
                            key = "pinned",
                            label = "Pinned",
                            icon = NativeToolbarIcon(glyphText = "P"),
                            placement = ToolbarItemPlacement.END
                        )
                    )
                )
            )
        )

        assertEquals(
            listOf("Headings"),
            toolbar.buttonLabelsForPlacementForTesting(ToolbarItemPlacement.START)
        )
        assertEquals(
            emptyList<String>(),
            toolbar.buttonLabelsForPlacementForTesting(ToolbarItemPlacement.END)
        )

        requireNotNull(toolbar.buttonAtForTesting(0)).performClick()

        assertEquals(
            listOf("Headings", "Inherited"),
            toolbar.buttonLabelsForPlacementForTesting(ToolbarItemPlacement.START)
        )
        assertEquals(
            listOf("Pinned"),
            toolbar.buttonLabelsForPlacementForTesting(ToolbarItemPlacement.END)
        )
    }

    @Test
    fun `native toolbar pins end placement inside the viewport when middle content overflows`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        fun actionItem(key: String, placement: ToolbarItemPlacement? = null) = NativeToolbarItem(
            type = ToolbarItemKind.ACTION,
            key = key,
            label = key,
            icon = NativeToolbarIcon(glyphText = key),
            placement = placement
        )
        toolbar.setItems(
            listOf(
                actionItem("one"),
                actionItem("two"),
                actionItem("three"),
                actionItem("four"),
                actionItem("five"),
                actionItem("six"),
                actionItem("end", ToolbarItemPlacement.END)
            )
        )

        val width = 240
        val widthSpec = View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(64, View.MeasureSpec.EXACTLY)
        toolbar.measure(widthSpec, heightSpec)
        toolbar.layout(0, 0, width, 64)

        val endButton = requireNotNull(toolbar.buttonAtForTesting(6))
        val endBounds = Rect(0, 0, endButton.width, endButton.height)
        toolbar.offsetDescendantRectToMyCoords(endButton, endBounds)
        val rootRow = toolbar.getChildAt(0) as LinearLayout
        val centerScrollView = rootRow.getChildAt(1) as HorizontalScrollView
        val endMargin = (endButton.layoutParams as LinearLayout.LayoutParams).marginEnd

        assertTrue(
            "middle content must overflow its viewport for this regression",
            centerScrollView.getChildAt(0).width > centerScrollView.width
        )
        assertTrue(
            "middle content must be clipped before the transparent pinned region",
            centerScrollView.clipChildren
        )
        assertEquals(Color.TRANSPARENT, toolbar.buttonBackgroundColorAtForTesting(6))
        assertEquals(width - rootRow.paddingRight - endMargin, endBounds.right)
    }

    @Test
    fun `native toolbar preserves horizontal scroll offset when expanding grouped buttons`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        fun actionItem(key: String, label: String) = NativeToolbarItem(
            type = ToolbarItemKind.ACTION,
            key = key,
            label = label,
            icon = NativeToolbarIcon(glyphText = label)
        )
        toolbar.setItems(
            listOf(
                actionItem("bold", "B"),
                actionItem("italic", "I"),
                actionItem("underline", "U"),
                NativeToolbarItem(
                    type = ToolbarItemKind.GROUP,
                    key = "headings",
                    label = "Headings",
                    icon = NativeToolbarIcon(glyphText = "H"),
                    presentation = ToolbarGroupPresentation.EXPAND,
                    items = listOf(
                        actionItem("h1", "H1"),
                        actionItem("h2", "H2")
                    )
                ),
                actionItem("redo", "R"),
                actionItem("undo", "U2")
            )
        )

        val widthSpec = View.MeasureSpec.makeMeasureSpec(140, View.MeasureSpec.EXACTLY)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(64, View.MeasureSpec.EXACTLY)
        toolbar.measure(widthSpec, heightSpec)
        toolbar.layout(0, 0, 140, 64)

        val rootRow = toolbar.getChildAt(0) as LinearLayout
        val centerScrollView = rootRow.getChildAt(1) as HorizontalScrollView
        centerScrollView.scrollTo(48, 0)
        assertEquals(48, centerScrollView.scrollX)

        requireNotNull(toolbar.buttonAtForTesting(3)).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        toolbar.measure(widthSpec, heightSpec)
        toolbar.layout(0, 0, 140, 64)

        assertEquals(48, centerScrollView.scrollX)
    }

    @Test
    fun `toolbar theme parses native appearance`() {
        val theme = EditorToolbarTheme.fromJson(
            org.json.JSONObject(
                """
                {
                  "appearance": "native",
                  "height": 44
                }
                """.trimIndent()
            )
        )

        assertEquals(EditorToolbarAppearance.NATIVE, theme?.appearance)
        assertEquals(44f, theme?.height)
        assertEquals(8f, theme?.resolvedKeyboardOffset())
        assertEquals(0f, theme?.resolvedHorizontalInset())
        assertEquals(0f, theme?.resolvedBorderRadius())
    }

    @Test
    fun `native toolbar cascades global and per-button icon and state styles`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val scaledDensity = density * context.resources.configuration.fontScale
        val toolbar = EditorKeyboardToolbarView(context)
        val items = NativeToolbarItem.fromJson(
            """
            [
              {
                "type":"action","key":"global-idle","label":"Global Idle",
                "icon":{"type":"glyph","text":"G"}
              },
              {
                "type":"action","key":"idle","label":"Idle",
                "icon":{"type":"glyph","text":"I"},
                "buttonStyle":{"backgroundColor":"#121212"}
              },
              {
                "type":"action","key":"global-disabled","label":"Global Disabled",
                "icon":{"type":"glyph","text":"E"},"isActive":true,"isDisabled":true
              },
              {
                "type":"action","key":"disabled","label":"Disabled",
                "icon":{"type":"glyph","text":"D"},"isActive":true,"isDisabled":true,
                "buttonStyle":{
                  "disabledColor":"#444444",
                  "disabledBackgroundColor":"#555555"
                }
              },
              {
                "type":"action","key":"global-active","label":"Global Active",
                "icon":{"type":"glyph","text":"T"},"isActive":true
              },
              {
                "type":"action","key":"active","label":"Active",
                "icon":{"type":"glyph","text":"A"},"isActive":true,
                "buttonStyle":{
                  "iconSize":26,
                  "activeColor":"#555555",
                  "activeBackgroundColor":"#666666",
                  "borderRadius":12
                }
              }
            ]
            """.trimIndent()
        )
        val theme = EditorToolbarTheme.fromJson(
            org.json.JSONObject(
                """
                {
                  "appearance":"native",
                  "buttonIconSize":18,
                  "buttonColor":"#111111",
                  "buttonBackgroundColor":"#050505",
                  "buttonActiveColor":"#222222",
                  "buttonDisabledColor":"#333333",
                  "buttonActiveBackgroundColor":"#777777",
                  "buttonDisabledBackgroundColor":"#888888",
                  "buttonBorderRadius":9
                }
                """.trimIndent()
            )
        )

        toolbar.setItems(items)
        toolbar.applyTheme(theme)
        toolbar.applyState(NativeToolbarState.empty)

        val globalIdle = requireNotNull(toolbar.buttonAtForTesting(0))
        val idle = requireNotNull(toolbar.buttonAtForTesting(1))
        val globalDisabled = requireNotNull(toolbar.buttonAtForTesting(2))
        val disabled = requireNotNull(toolbar.buttonAtForTesting(3))
        val globalActive = requireNotNull(toolbar.buttonAtForTesting(4))
        val active = requireNotNull(toolbar.buttonAtForTesting(5))
        assertEquals(Color.parseColor("#111111"), globalIdle.currentTextColor)
        assertEquals(
            Color.parseColor("#050505"),
            toolbar.buttonBackgroundColorAtForTesting(0)
        )
        assertEquals(Color.parseColor("#111111"), idle.currentTextColor)
        assertEquals(18f * scaledDensity, idle.textSize, 0.01f)
        assertEquals(Color.parseColor("#121212"), toolbar.buttonBackgroundColorAtForTesting(1))
        assertEquals(9f * density, toolbar.buttonCornerRadiusAtForTesting(1) ?: -1f, 0.01f)
        assertEquals(Color.parseColor("#333333"), globalDisabled.currentTextColor)
        assertEquals(
            Color.parseColor("#888888"),
            toolbar.buttonBackgroundColorAtForTesting(2)
        )
        assertEquals(Color.parseColor("#444444"), disabled.currentTextColor)
        assertEquals(Color.parseColor("#555555"), toolbar.buttonBackgroundColorAtForTesting(3))
        assertEquals(Color.parseColor("#222222"), globalActive.currentTextColor)
        assertEquals(
            Color.parseColor("#777777"),
            toolbar.buttonBackgroundColorAtForTesting(4)
        )
        assertEquals(Color.parseColor("#555555"), active.currentTextColor)
        assertEquals(26f * scaledDensity, active.textSize, 0.01f)
        assertEquals(Color.parseColor("#666666"), toolbar.buttonBackgroundColorAtForTesting(5))
        assertEquals(12f * density, toolbar.buttonCornerRadiusAtForTesting(5) ?: -1f, 0.01f)
    }

    @Test
    fun `empty mention clears retain buttons while state theme and press callbacks change`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        val boldIndex = 0
        val inactiveColor = Color.BLUE
        val activeColor = Color.GREEN
        toolbar.setItems(
            listOf(
                NativeToolbarItem(
                    type = ToolbarItemKind.MARK,
                    mark = "bold",
                    label = "Bold",
                    icon = NativeToolbarIcon(glyphText = "B")
                )
            )
        )
        toolbar.applyTheme(EditorToolbarTheme(buttonColor = inactiveColor))
        val originalButton = requireNotNull(toolbar.buttonAtForTesting(boldIndex))
        var pressedMark: String? = null
        toolbar.onPressItem = { item -> pressedMark = item.mark }
        assertFalse(toolbar.setMentionSuggestions(emptyList(), trigger = "@"))
        toolbar.applyState(
            NativeToolbarState.empty.copy(
                marks = mapOf("bold" to true),
                allowedMarks = setOf("bold")
            )
        )
        toolbar.applyTheme(EditorToolbarTheme(buttonActiveColor = activeColor))
        assertFalse(toolbar.setMentionSuggestions(emptyList(), trigger = "#"))
        val currentButton = requireNotNull(toolbar.buttonAtForTesting(boldIndex))
        assertTrue("bold remains enabled after the empty clear", currentButton.isEnabled)
        assertTrue("new active state still reaches bold", currentButton.isSelected)
        assertEquals(
            "new active theme still reaches bold",
            activeColor,
            currentButton.currentTextColor
        )
        currentButton.performClick()
        assertEquals("the original command callback remains usable", "bold", pressedMark)
        toolbar.applyState(NativeToolbarState.empty)
        assertFalse("disabled state still reaches retained bold", currentButton.isEnabled)
        assertFalse("inactive state still reaches retained bold", currentButton.isSelected)
        assertSame(
            "repeated empty clears must retain the real button",
            originalButton,
            currentButton
        )
    }

    @Test
    fun `mention replacement updates chips and clearing restores buttons once`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        val suggestionIndex = 0
        val boldIndex = 0
        val activeColor = Color.MAGENTA
        val alice = NativeMentionSuggestion(
            key = "alice",
            title = "Alice",
            subtitle = null,
            label = "alice",
            attrs = org.json.JSONObject().put("id", "user_alice")
        )
        val updatedAlice = alice.copy(title = "Alice Chen", label = "alice-chen")
        var selectedSuggestion: NativeMentionSuggestion? = null
        toolbar.onSelectMentionSuggestion = { selectedSuggestion = it }
        assertTrue(toolbar.setMentionSuggestions(listOf(alice), trigger = "@"))
        val chip = requireNotNull(toolbar.mentionChipAtForTesting(suggestionIndex))
        assertFalse(toolbar.setMentionSuggestions(listOf(updatedAlice), trigger = "#"))
        assertSame(
            "a changed nonempty query retains matching chips",
            chip,
            toolbar.mentionChipAtForTesting(suggestionIndex)
        )
        assertEquals(
            "the new trigger and label are visible",
            "#alice-chen",
            chip.titleTextForTesting()
        )
        toolbar.triggerMentionSuggestionTapForTesting(suggestionIndex)
        assertSame(
            "the callback must receive the replacement suggestion",
            updatedAlice,
            selectedSuggestion
        )
        toolbar.applyState(
            NativeToolbarState.empty.copy(
                marks = mapOf("bold" to true),
                allowedMarks = setOf("bold")
            )
        )
        toolbar.applyTheme(EditorToolbarTheme(buttonActiveColor = activeColor))
        assertTrue(
            "populated suggestions must clear back to buttons",
            toolbar.setMentionSuggestions(emptyList())
        )
        assertFalse(toolbar.isShowingMentionSuggestions)
        val restoredBold = requireNotNull(toolbar.buttonAtForTesting(boldIndex))
        assertTrue("restored buttons use the latest state", restoredBold.isSelected)
        assertEquals(
            "restored buttons use the latest theme",
            activeColor,
            restoredBold.currentTextColor
        )
        assertFalse(
            "already empty clear must report no mode change",
            toolbar.setMentionSuggestions(emptyList())
        )
        assertSame(
            "the second clear must retain the restored button",
            restoredBold,
            toolbar.buttonAtForTesting(boldIndex)
        )
    }

    @Test
    fun `toolbar switches to mention suggestion mode`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyMentionTheme(
            EditorMentionTheme.fromJson(
                org.json.JSONObject(
                    """
                    {
                      "suggestions": {
                        "option": {
                          "backgroundColor": "#d7e4ff",
                          "textColor": "#1a2c48"
                        }
                      }
                    }
                    """.trimIndent()
                )
            )
        )

        val didChange = toolbar.setMentionSuggestions(
            listOf(
                NativeMentionSuggestion(
                    key = "alice",
                    title = "Alice Chen",
                    subtitle = "Design",
                    label = "alice",
                    attrs = org.json.JSONObject().put("id", "user_alice")
                )
            ),
            trigger = "@"
        )

        assertTrue(didChange)
        assertTrue(toolbar.isShowingMentionSuggestions)
        assertEquals("@alice", toolbar.mentionChipAtForTesting(0)?.titleTextForTesting())
    }

    @Test
    fun `toolbar keeps retained mention chips mounted while query narrows`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        val alice = NativeMentionSuggestion(
            key = "alice",
            title = "Alice Chen",
            subtitle = "Design",
            label = "alice",
            attrs = org.json.JSONObject().put("id", "user_alice")
        )
        val ben = NativeMentionSuggestion(
            key = "ben",
            title = "Ben Ortiz",
            subtitle = "Engineering",
            label = "ben",
            attrs = org.json.JSONObject().put("id", "user_ben")
        )

        toolbar.setMentionSuggestions(listOf(alice, ben), trigger = "@")
        val retainedChip = toolbar.mentionChipAtForTesting(0)

        toolbar.setMentionSuggestions(listOf(alice), trigger = "@")

        assertSame(retainedChip, toolbar.mentionChipAtForTesting(0))
    }

    @Test
    fun `toolbar mention suggestion tap invokes callback and clears back to button mode`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        val suggestion = NativeMentionSuggestion(
            key = "alice",
            title = "Alice Chen",
            subtitle = "Design",
            label = "@alice",
            attrs = org.json.JSONObject().put("id", "user_alice")
        )
        var selectedKey: String? = null
        toolbar.onSelectMentionSuggestion = { selected ->
            selectedKey = selected.key
        }
        toolbar.setMentionSuggestions(listOf(suggestion))

        val widthSpec = View.MeasureSpec.makeMeasureSpec(480, View.MeasureSpec.AT_MOST)
        val heightSpec = View.MeasureSpec.makeMeasureSpec(120, View.MeasureSpec.AT_MOST)
        toolbar.measure(widthSpec, heightSpec)
        toolbar.layout(0, 0, toolbar.measuredWidth, toolbar.measuredHeight)
        toolbar.triggerMentionSuggestionTapForTesting(0)

        assertEquals("alice", selectedKey)

        val didChange = toolbar.setMentionSuggestions(emptyList())

        assertTrue(didChange)
        assertFalse(toolbar.isShowingMentionSuggestions)
    }

    @Test
    fun `native toolbar applies native appearance to mention suggestions`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.NATIVE
            )
        )
        toolbar.setMentionSuggestions(
            listOf(
                NativeMentionSuggestion(
                    key = "alice",
                    title = "Alice Chen",
                    subtitle = "Design",
                    label = "@alice",
                    attrs = org.json.JSONObject().put("id", "user_alice")
                )
            )
        )

        assertTrue(toolbar.mentionChipAtForTesting(0)?.usesNativeAppearanceForTesting() == true)
    }

    @Test
    fun `toolbar theme dimensions are applied in density scaled pixels without elevation`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyTheme(
            EditorToolbarTheme(
                borderWidth = 2f,
                borderRadius = 20f,
                buttonBorderRadius = 14f
            )
        )

        assertEquals(0f, toolbar.elevation)
        assertEquals(20f * density, toolbar.appliedChromeCornerRadiusPx)
        assertEquals((2f * density).toInt().coerceAtLeast(1), toolbar.appliedChromeStrokeWidthPx)
        assertEquals(14f * density, toolbar.appliedButtonCornerRadiusPx)
    }

    @Test
    fun `explicit zero toolbar border stays absent while positive hairlines remain visible`() {
        val application = RuntimeEnvironment.getApplication()
        listOf(0.75f, 1f, 2.625f, 4f).forEach { density ->
            val configuration = Configuration(application.resources.configuration).apply {
                densityDpi = (density * DisplayMetrics.DENSITY_DEFAULT).roundToInt()
            }
            val context = application.createConfigurationContext(configuration)
            val toolbar = EditorKeyboardToolbarView(context)

            toolbar.applyTheme(EditorToolbarTheme(borderWidth = 0f))
            assertEquals(0, toolbar.appliedChromeStrokeWidthPx)

            toolbar.applyTheme(EditorToolbarTheme(borderWidth = 0.25f))
            assertEquals(1, toolbar.appliedChromeStrokeWidthPx)
        }
    }

    @Test
    fun `rounded toolbar buttons mask their ripple to the configured border radius`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyTheme(EditorToolbarTheme(buttonBorderRadius = 20f))

        val button = requireNotNull(toolbar.buttonAtForTesting(0))
        assertTrue(button.foreground is RippleDrawable)
        val ripple = button.foreground as RippleDrawable
        val mask = ripple.findDrawableByLayerId(android.R.id.mask)
        assertTrue(mask is GradientDrawable)
        assertEquals(20f * density, (mask as GradientDrawable).cornerRadius, 0.01f)
    }

    @Test
    fun `themed button size caps at the native max even in custom appearance`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.CUSTOM,
                height = 60f
            )
        )

        val button = requireNotNull(toolbar.buttonAtForTesting(0))

        // Sizing contract shared with src/EditorToolbar.tsx (resolvedButtonHeight) and
        // ios/NativeEditorExpoView.swift (resolvedButtonSize):
        // max(1, min(40, 60 - 4)) = 40 — previously capped at 36dp for non-native appearance.
        assertEquals((40f * density).toInt(), button.minimumWidth)
        assertEquals((40f * density).toInt(), button.minimumHeight)
    }

    @Test
    fun `themed button size honors heights below the native default in custom appearance`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.CUSTOM,
                height = 32f
            )
        )

        val button = requireNotNull(toolbar.buttonAtForTesting(0))

        // max(1, min(40, 32 - 4)) = 28 — matches the JS/iOS formula exactly.
        assertEquals((28f * density).toInt(), button.minimumWidth)
        assertEquals((28f * density).toInt(), button.minimumHeight)
    }

    @Test
    fun `native toolbar appearance ignores themed height and integrates with the keyboard`() {
        val context = RuntimeEnvironment.getApplication()
        val density = context.resources.displayMetrics.density
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.NATIVE,
                height = 42f
            )
        )

        assertEquals(EditorToolbarAppearance.NATIVE, toolbar.appliedAppearance)
        assertEquals(0, toolbar.appliedChromeStrokeWidthPx)
        assertEquals(0f, toolbar.appliedChromeCornerRadiusPx)
        assertEquals(20f * density, toolbar.appliedButtonCornerRadiusPx)
        assertEquals(0f, toolbar.appliedChromeElevationPx)
        assertFalse(toolbar.clipToOutline)

        val rootRow = toolbar.getChildAt(0)
        assertEquals((14f * density).toInt(), rootRow.paddingTop)
        assertEquals((14f * density).toInt(), rootRow.paddingBottom)

        toolbar.measure(
            View.MeasureSpec.makeMeasureSpec(320, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        )
        assertEquals((68f * density).toInt(), toolbar.measuredHeight)
    }

    @Test
    @Config(sdk = [30])
    fun `native toolbar uses material 3 colors when dynamic colors are unavailable`() {
        val application = RuntimeEnvironment.getApplication()
        val appCompatContext = ContextThemeWrapper(
            application,
            AppCompatR.style.Theme_AppCompat_Light_NoActionBar
        )
        val material3Context = ContextThemeWrapper(
            application,
            MaterialR.style.Theme_Material3_DayNight
        )
        val expectedSurface = MaterialColors.getColor(
            material3Context,
            MaterialR.attr.colorSurfaceContainer,
            Color.TRANSPARENT
        )
        val toolbar = EditorKeyboardToolbarView(appCompatContext)

        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.NATIVE
            )
        )

        assertNotEquals(Color.TRANSPARENT, expectedSurface)
        assertEquals(expectedSurface, toolbar.appliedChromeColor)
    }

    @Test
    fun `native toolbar separators remain visible`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.NATIVE
            )
        )

        val separator = requireNotNull(toolbar.separatorAtForTesting(0))
        val separatorDrawable = separator.background as? ColorDrawable

        assertEquals(1, separator.layoutParams.width)
        assertNotNull(separatorDrawable)
        assertNotEquals(Color.TRANSPARENT, separatorDrawable?.color)
    }

    @Test
    fun `native toolbar updates button selected and disabled colors from state`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)
        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.NATIVE
            )
        )

        toolbar.applyState(
            NativeToolbarState(
                marks = emptyMap(),
                nodes = emptyMap(),
                commands = emptyMap(),
                allowedMarks = setOf("bold"),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        val boldButton = requireNotNull(toolbar.buttonAtForTesting(0))
        val inactiveColor = boldButton.currentTextColor

        toolbar.applyState(
            NativeToolbarState(
                marks = mapOf("bold" to true),
                nodes = emptyMap(),
                commands = emptyMap(),
                allowedMarks = setOf("bold"),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        assertTrue(boldButton.isSelected)
        assertNotEquals(inactiveColor, boldButton.currentTextColor)
        assertEquals(1f, boldButton.alpha)

        toolbar.applyState(
            NativeToolbarState(
                marks = emptyMap(),
                nodes = emptyMap(),
                commands = emptyMap(),
                allowedMarks = emptySet(),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        assertFalse(boldButton.isEnabled)
        assertEquals(1f, boldButton.alpha)
    }

    @Test
    @Config(sdk = [34], qualifiers = "night")
    fun `native toolbar resolves non-transparent colors in dark mode`() {
        val context = RuntimeEnvironment.getApplication()
        val toolbar = EditorKeyboardToolbarView(context)

        toolbar.applyTheme(
            EditorToolbarTheme(
                appearance = EditorToolbarAppearance.NATIVE
            )
        )
        toolbar.applyState(
            NativeToolbarState(
                marks = emptyMap(),
                nodes = emptyMap(),
                commands = emptyMap(),
                allowedMarks = setOf("bold"),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        val boldButton = requireNotNull(toolbar.buttonAtForTesting(0))
        val inactiveColor = boldButton.currentTextColor
        assertNotEquals(Color.TRANSPARENT, toolbar.appliedChromeColor)
        assertNotEquals(Color.TRANSPARENT, inactiveColor)

        toolbar.applyState(
            NativeToolbarState(
                marks = mapOf("bold" to true),
                nodes = emptyMap(),
                commands = emptyMap(),
                allowedMarks = setOf("bold"),
                insertableNodes = emptySet(),
                canUndo = false,
                canRedo = false
            )
        )

        assertNotEquals(inactiveColor, boldButton.currentTextColor)
        assertNotEquals(Color.TRANSPARENT, toolbar.buttonBackgroundColorAtForTesting(0))
    }

    private fun textColorStateJson(color: String?, allowed: Boolean): String {
        val attrs = color?.let { """{"$TEXT_STYLE_MARK":{"color":"$it"}}""" } ?: "{}"
        val allowedMarks = if (allowed) """["$TEXT_STYLE_MARK"]""" else "[]"
        val commands = """{"setTextColor":$allowed}"""
        return """{"markAttrs":$attrs,"allowedMarks":$allowedMarks,"commands":$commands}"""
    }

    private fun swatchPopup(toolbar: EditorKeyboardToolbarView): EditorToolbarSwatchPopup? =
        ReflectionHelpers.getField(toolbar, "swatchPopup")

    private val EditorToolbarSwatchPopup.scrollView: ScrollView
        get() = ReflectionHelpers.getField<PopupWindow>(this, "window").contentView as ScrollView

    private val EditorToolbarSwatchPopup.swatches: List<View>
        get() = (scrollView.getChildAt(0) as GridLayout).children.toList()

    private fun withTextColorPalette(
        color: String?,
        allowed: Boolean = true,
        palette: NativeToolbarItem = NativeToolbarItem.fromJson(TEXT_COLOR_PALETTE_JSON).single(),
        block: (EditorKeyboardToolbarView, List<NativeToolbarItem>) -> Unit
    ) {
        org.robolectric.Robolectric.buildActivity(
            android.app.Activity::class.java
        ).setup().use { controller ->
            controller.get().setTheme(AppCompatR.style.Theme_AppCompat_Light_NoActionBar)
            val toolbar = EditorKeyboardToolbarView(controller.get())
            toolbar.setItems(listOf(palette))
            toolbar.applyState(
                NativeToolbarState.fromState(
                    org.json.JSONObject(textColorStateJson(color, allowed)),
                    null
                )
            )
            controller.get().setContentView(
                FrameLayout(controller.get()).apply {
                    addView(
                        toolbar,
                        FrameLayout.LayoutParams(
                            FrameLayout.LayoutParams.MATCH_PARENT,
                            FrameLayout.LayoutParams.WRAP_CONTENT,
                            Gravity.BOTTOM
                        )
                    )
                }
            )
            shadowOf(Looper.getMainLooper()).idle()
            val pressed = mutableListOf<NativeToolbarItem>()
            toolbar.onPressItem = { pressed.add(it) }
            try {
                block(toolbar, pressed)
            } finally {
                swatchPopup(toolbar)?.dismiss()
            }
        }
    }

    @Test
    fun `text colour palette parses its swatches`() {
        val group = NativeToolbarItem.fromJson(TEXT_COLOR_PALETTE_JSON).single()

        assertEquals(ToolbarItemKind.GROUP, group.type)
        assertEquals(ToolbarGroupMenuLayout.PALETTE, group.menuLayout)
        assertEquals(ToolbarGroupDisclosure.NONE, group.disclosure)
        assertEquals(
            List(TEXT_COLOR_LABELS.size) { ToolbarItemKind.TEXT_COLOR },
            group.items.map { it.type }
        )
        assertEquals(
            listOf(TEXT_COLOR_RED, TEXT_COLOR_BLUE, null),
            group.items.map { it.textColor }
        )
        assertEquals(TEXT_COLOR_LABELS, group.items.map { it.label })
        assertTrue(
            "a swatch is only valid inside its palette group",
            NativeToolbarItem.fromJson(
                """[{"type":"textColor","color":"$TEXT_COLOR_RED","label":"Red"}]"""
            ).none { it.type == ToolbarItemKind.TEXT_COLOR }
        )
    }

    @Test
    fun `toolbar snapshots compare mark attributes by value and preserve explicit nulls`() {
        val active = org.json.JSONObject(
            """{"markAttrs":{"textStyle":{"color":"$TEXT_COLOR_RED","size":null}}}"""
        )
        val original = NativeToolbarState.fromState(active, null)
        val reordered = org.json.JSONObject(
            """{"markAttrs":{"textStyle":{"size":null,"color":"$TEXT_COLOR_RED"}}}"""
        )
        assertEquals(
            "A fresh parse must preserve toolbar state",
            original,
            NativeToolbarState.fromState(reordered, null)
        )

        val style = active.getJSONObject("markAttrs").getJSONObject(TEXT_STYLE_MARK)
        style.remove("size")
        assertNotEquals(
            "A missing attribute must differ from explicit null",
            original,
            NativeToolbarState.fromState(active, null)
        )
        style.put(TEXT_COLOR_ATTRIBUTE, TEXT_COLOR_BLUE)
        assertEquals(
            "A later update must not mutate an earlier snapshot",
            TEXT_COLOR_RED,
            original.textColor
        )
    }

    @Test
    fun `toolbar state reads the active text colour`() {
        val cases = listOf(
            textColorStateJson(TEXT_COLOR_RED, allowed = true) to TEXT_COLOR_RED,
            """{"markAttrs":{"$TEXT_STYLE_MARK":{"color":null}}}""" to null,
            "{}" to null
        )
        for ((activeState, expected) in cases) {
            assertEquals(
                activeState,
                expected,
                NativeToolbarState.fromState(org.json.JSONObject(activeState), null).textColor
            )
        }
    }

    @Test
    fun `text colour palette opens swatches and marks only the match`() {
        val cases = listOf(
            Triple(TEXT_COLOR_BLUE, listOf(false, true, false), true),
            Triple(TEXT_COLOR_OUTSIDE_PALETTE, listOf(false, false, false), true),
            Triple(null, listOf(false, false, false), false)
        )
        for ((color, selectedSwatches, buttonSelected) in cases) {
            withTextColorPalette(color) { toolbar, _ ->
                val button = requireNotNull(toolbar.buttonAtForTesting(0))
                assertEquals("button selected for colour $color", buttonSelected, button.isSelected)
                assertTrue("button enabled for colour $color", button.isEnabled)

                button.performClick()

                assertEquals(
                    "the palette must not open a list menu for colour $color",
                    null,
                    ReflectionHelpers.getField<PopupMenu?>(toolbar, "groupPopup")
                )
                val popup = requireNotNull(swatchPopup(toolbar)) { "no palette for colour $color" }
                assertTrue(popup.isShowing)
                val swatches = popup.swatches
                assertEquals(TEXT_COLOR_LABELS, swatches.map { it.contentDescription.toString() })
                assertEquals(
                    "selected swatches for colour $color",
                    selectedSwatches,
                    swatches.map { it.isSelected }
                )
                assertTrue(swatches.all { it.isEnabled && it.isClickable })
            }
        }
    }

    @Test
    fun `choosing a swatch dispatches that child and closes the palette`() {
        withTextColorPalette(color = null) { toolbar, pressed ->
            requireNotNull(toolbar.buttonAtForTesting(0)).performClick()
            val popup = requireNotNull(swatchPopup(toolbar))

            popup.swatches.first().performClick()

            assertEquals(listOf(ToolbarItemKind.TEXT_COLOR), pressed.map { it.type })
            assertEquals(listOf<String?>(TEXT_COLOR_RED), pressed.map { it.textColor })
            assertFalse("choosing a colour closes the palette", popup.isShowing)
            assertEquals(null, swatchPopup(toolbar))

            requireNotNull(toolbar.buttonAtForTesting(0)).performClick()
            requireNotNull(swatchPopup(toolbar)).swatches.last().performClick()

            assertEquals(listOf(TEXT_COLOR_RED, null), pressed.map { it.textColor })
        }
    }

    @Test
    fun `palette opens above its button and inside the screen`() {
        withTextColorPalette(color = null) { toolbar, _ ->
            val button = requireNotNull(toolbar.buttonAtForTesting(0))
            button.performClick()
            shadowOf(Looper.getMainLooper()).idle()

            val palette = requireNotNull(swatchPopup(toolbar)).scrollView.rootView
            val position = palette.layoutParams as WindowManager.LayoutParams
            val buttonLocation = IntArray(2).also(button::getLocationInWindow)
            val screenWidth = toolbar.rootView.width
            val placement = "palette x=${position.x} y=${position.y} " +
                "size=${palette.measuredWidth}x${palette.measuredHeight}, " +
                "button top=${buttonLocation[1]}, screen width=$screenWidth"

            assertTrue(
                "the toolbar must sit below the top of the screen: $placement",
                buttonLocation[1] > 0
            )
            assertTrue("the palette must have a size: $placement", palette.measuredHeight > 0)
            assertTrue(
                "the palette must end above its button: $placement",
                position.y + palette.measuredHeight <= buttonLocation[1]
            )
            assertTrue("the palette must start on screen: $placement", position.y >= 0)
            assertTrue(
                "the palette must keep a margin from both screen edges: $placement",
                position.x > 0 && position.x + palette.measuredWidth < screenWidth
            )
        }
    }

    @Test
    @Config(qualifiers = "w240dp-h320dp")
    fun `large palette wraps in a narrow window and scrolls to Default above the keyboard`() {
        val group = NativeToolbarItem.fromJson(TEXT_COLOR_PALETTE_JSON).single()
        val colors = List(LARGE_PALETTE_SIZE) { group.items.first().copy(label = "Red $it") }
        val palette = group.copy(items = colors + group.items.last())
        withTextColorPalette(color = TEXT_COLOR_RED, palette = palette) { toolbar, pressed ->
            val button = requireNotNull(toolbar.buttonAtForTesting(0))
            toolbar.translationY = -toolbar.rootView.height * KEYBOARD_HEIGHT_FRACTION
            val buttonLocation = IntArray(2).also(button::getLocationInWindow)
            button.performClick()
            shadowOf(Looper.getMainLooper()).idle()

            val popup = requireNotNull(swatchPopup(toolbar))
            val scroll = popup.scrollView
            val position = scroll.rootView.layoutParams as WindowManager.LayoutParams
            assertTrue("the palette starts within the window", position.x > 0 && position.y > 0)
            assertTrue("no column is clipped", position.x + scroll.width < toolbar.rootView.width)
            assertTrue("the button stays visible", position.y + scroll.height <= buttonLocation[1])
            val swatches = popup.swatches
            assertEquals(palette.items.size, swatches.size)
            assertTrue(
                "all swatches fit horizontally",
                swatches.all { it.left >= 0 && it.right <= scroll.width }
            )
            val reset = swatches.last()
            assertFalse("Default starts off screen", reset.getLocalVisibleRect(Rect()))
            scroll.scrollTo(0, reset.bottom)
            val visible = Rect()
            assertTrue("Default scrolls into view", reset.getLocalVisibleRect(visible))
            assertEquals("Default is fully visible", reset.height, visible.height())
            reset.performClick()
            assertEquals(listOf(palette.items.last()), pressed)
            assertFalse("choosing Default closes the palette", popup.isShowing)
        }
    }

    private class RenderedPalette(val bitmap: Bitmap, val swatchCenters: List<Pair<Int, Int>>) {
        fun pixel(x: Int, y: Int): String = "#%08x".format(bitmap.getPixel(x, y))
    }

    private fun renderPalette(toolbar: EditorKeyboardToolbarView): RenderedPalette {
        requireNotNull(toolbar.buttonAtForTesting(0)).performClick()
        shadowOf(Looper.getMainLooper()).idle()
        val swatches = requireNotNull(swatchPopup(toolbar)).swatches
        val root = swatches.first().rootView
        val bitmap = Bitmap.createBitmap(root.width, root.height, Bitmap.Config.ARGB_8888)
        root.draw(Canvas(bitmap))
        val origin = IntArray(2).also(root::getLocationOnScreen)
        return RenderedPalette(
            bitmap,
            swatches.map { swatch ->
                val location = IntArray(2).also(swatch::getLocationOnScreen)
                Pair(
                    location[0] - origin[0] + swatch.width / 2,
                    location[1] - origin[1] + swatch.height / 2
                )
            }
        )
    }

    @Test
    @org.robolectric.annotation.GraphicsMode(org.robolectric.annotation.GraphicsMode.Mode.NATIVE)
    fun `selected ring and default swatch show on the palette whatever the toolbar theme`() {
        withTextColorPalette(color = TEXT_COLOR_BLUE) { toolbar, _ ->
            val density = toolbar.resources.displayMetrics.density
            val surfaceX = (PALETTE_SURFACE_SAMPLE_X_DP * density).toInt()
            val ringOffset = (SELECTED_RING_SAMPLE_RADIUS_DP * density).toInt()
            val unthemed = renderPalette(toolbar)
            val surface = unthemed.bitmap.getPixel(surfaceX, unthemed.bitmap.height / 2)
            requireNotNull(swatchPopup(toolbar)).dismiss()

            toolbar.applyTheme(
                EditorToolbarTheme(
                    buttonActiveColor = surface,
                    separatorColor = Color.TRANSPARENT,
                    borderColor = Color.TRANSPARENT
                )
            )
            val palette = renderPalette(toolbar)
            val surfacePixel = palette.pixel(surfaceX, palette.bitmap.height / 2)
            val (selectedX, selectedY) = palette.swatchCenters[1]
            val (unselectedX, unselectedY) = palette.swatchCenters[0]
            val (defaultX, defaultY) = palette.swatchCenters[2]

            assertEquals("#%08x".format(surface), surfacePixel)
            assertNotEquals(
                "the selected swatch must show a ring on the $surfacePixel palette",
                surfacePixel,
                palette.pixel(selectedX + ringOffset, selectedY)
            )
            assertEquals(
                "an unselected swatch must show no ring",
                surfacePixel,
                palette.pixel(unselectedX + ringOffset, unselectedY)
            )
            assertNotEquals(
                "the default swatch must be drawn on the $surfacePixel palette",
                surfacePixel,
                palette.pixel(defaultX, defaultY)
            )
        }
    }

    @Test
    fun `pressing the palette button again closes the palette`() {
        withTextColorPalette(color = null) { toolbar, pressed ->
            val button = requireNotNull(toolbar.buttonAtForTesting(0))

            button.performClick()
            val popup = requireNotNull(swatchPopup(toolbar))
            button.performClick()

            assertFalse("the second press closes the palette", popup.isShowing)
            assertEquals(null, swatchPopup(toolbar))
            assertEquals(emptyList<NativeToolbarItem>(), pressed)
        }
    }

    @Test
    fun `palette closes when the toolbar is hidden with the keyboard`() {
        withTextColorPalette(color = null) { toolbar, _ ->
            requireNotNull(toolbar.buttonAtForTesting(0)).performClick()
            val popup = requireNotNull(swatchPopup(toolbar))
            assertTrue(popup.isShowing)

            toolbar.visibility = View.INVISIBLE

            assertFalse("a hidden toolbar must not leave its palette floating", popup.isShowing)
            assertEquals(null, swatchPopup(toolbar))
        }
    }

    @Test
    fun `swatches are disabled when the mark is not allowed`() {
        withTextColorPalette(color = null, allowed = false) { toolbar, _ ->
            val button = requireNotNull(toolbar.buttonAtForTesting(0))
            assertFalse("the palette button must be disabled", button.isEnabled)

            button.performClick()

            val swatches = requireNotNull(swatchPopup(toolbar)).swatches
            assertEquals(TEXT_COLOR_LABELS.size, swatches.size)
            assertTrue(swatches.none { it.isEnabled })
        }
    }

    private companion object {
        const val TEXT_STYLE_MARK = "textStyle"
        const val TEXT_COLOR_RED = "#e53935ff"
        const val TEXT_COLOR_BLUE = "#1e88e5ff"
        const val TEXT_COLOR_OUTSIDE_PALETTE = "#00ff00ff"
        const val LARGE_PALETTE_SIZE = 64
        const val KEYBOARD_HEIGHT_FRACTION = 1f / 3f
        const val PALETTE_SURFACE_SAMPLE_X_DP = 4
        const val SELECTED_RING_SAMPLE_RADIUS_DP = 15
        val TEXT_COLOR_LABELS = listOf("Red", "Blue", "Default")
        const val TEXT_COLOR_PALETTE_JSON =
            """[{"type":"group","key":"colour","label":"Text colour",""" +
                """"icon":{"type":"default","id":"textColor"},""" +
                """"presentation":"menu","disclosure":"none","menuLayout":"palette","items":[""" +
                """{"type":"textColor","color":"$TEXT_COLOR_RED","label":"Red"},""" +
                """{"type":"textColor","color":"$TEXT_COLOR_BLUE","label":"Blue"},""" +
                """{"type":"textColor","color":null,"label":"Default"}]}]"""
    }
}
