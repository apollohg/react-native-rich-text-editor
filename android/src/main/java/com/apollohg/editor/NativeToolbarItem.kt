package com.apollohg.editor

import org.json.JSONObject

internal data class ToolbarActionCondition(
    val mark: String,
    val attribute: String,
    val value: Any
) {
    fun matches(state: NativeToolbarState): Boolean {
        val attrs = state.markAttrs[mark] ?: return false
        val actual = attrs[attribute] ?: return attribute in attrs && value === JSONObject.NULL
        return if (actual is Number && value is Number) {
            actual.toDouble() == value.toDouble()
        } else {
            actual == value
        }
    }

    companion object {
        fun fromJson(raw: JSONObject?): ToolbarActionCondition? {
            raw ?: return null
            val mark = raw.opt("mark") as? String ?: return null
            val attribute = raw.opt("attribute") as? String ?: return null
            val value = raw.opt("value") ?: return null
            if (value !is String && value !is Number && value !is Boolean &&
                value !== JSONObject.NULL
            ) {
                return null
            }
            return ToolbarActionCondition(mark, attribute, value)
        }
    }
}

internal data class NativeToolbarItem(
    val type: ToolbarItemKind,
    val key: String? = null,
    val label: String? = null,
    val icon: NativeToolbarIcon? = null,
    val mark: String? = null,
    val headingLevel: Int? = null,
    val listType: ToolbarListType? = null,
    val command: ToolbarCommand? = null,
    val nodeType: String? = null,
    val isActive: Boolean = false,
    val activeWhen: ToolbarActionCondition? = null,
    val isDisabled: Boolean = false,
    val placement: ToolbarItemPlacement? = null,
    val presentation: ToolbarGroupPresentation? = null,
    val disclosure: ToolbarGroupDisclosure = ToolbarGroupDisclosure.DOWN,
    val iconSource: ToolbarGroupIconSource = ToolbarGroupIconSource.STATIC,
    val items: List<NativeToolbarItem> = emptyList(),
    val buttonStyle: EditorToolbarButtonStyle? = null,
    val parentGroupKey: String? = null,
    val align: String? = null,
    val textColor: String? = null,
    val menuLayout: ToolbarGroupMenuLayout = ToolbarGroupMenuLayout.LIST
) {
    companion object {
        val defaults = listOf(
            NativeToolbarItem(
                ToolbarItemKind.MARK,
                label = "Bold",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.BOLD),
                mark = "bold"
            ),
            NativeToolbarItem(
                ToolbarItemKind.MARK,
                label = "Italic",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.ITALIC),
                mark = "italic"
            ),
            NativeToolbarItem(
                ToolbarItemKind.MARK,
                label = "Underline",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.UNDERLINE),
                mark = "underline"
            ),
            NativeToolbarItem(
                ToolbarItemKind.MARK,
                label = "Strikethrough",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.STRIKE),
                mark = "strike"
            ),
            NativeToolbarItem(
                ToolbarItemKind.TEXT_ALIGN,
                label = "Align left",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.ALIGN_LEFT),
                align = EditorTextAlignment.LEFT.wireValue
            ),
            NativeToolbarItem(
                ToolbarItemKind.TEXT_ALIGN,
                label = "Align centre",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.ALIGN_CENTER),
                align = EditorTextAlignment.CENTER.wireValue
            ),
            NativeToolbarItem(
                ToolbarItemKind.TEXT_ALIGN,
                label = "Align right",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.ALIGN_RIGHT),
                align = EditorTextAlignment.RIGHT.wireValue
            ),
            NativeToolbarItem(
                ToolbarItemKind.TEXT_ALIGN,
                label = "Justify",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.ALIGN_JUSTIFY),
                align = EditorTextAlignment.JUSTIFY.wireValue
            ),
            NativeToolbarItem(
                ToolbarItemKind.BLOCKQUOTE,
                label = "Blockquote",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.BLOCKQUOTE)
            ),
            NativeToolbarItem(ToolbarItemKind.SEPARATOR),
            NativeToolbarItem(
                ToolbarItemKind.LIST,
                label = "Bullet List",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.BULLET_LIST),
                listType = ToolbarListType.BULLET_LIST
            ),
            NativeToolbarItem(
                ToolbarItemKind.LIST,
                label = "Ordered List",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.ORDERED_LIST),
                listType = ToolbarListType.ORDERED_LIST
            ),
            NativeToolbarItem(
                ToolbarItemKind.COMMAND,
                label = "Indent List",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.INDENT_LIST),
                command = ToolbarCommand.INDENT_LIST
            ),
            NativeToolbarItem(
                ToolbarItemKind.COMMAND,
                label = "Outdent List",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.OUTDENT_LIST),
                command = ToolbarCommand.OUTDENT_LIST
            ),
            NativeToolbarItem(
                ToolbarItemKind.NODE,
                label = "Line Break",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.LINE_BREAK),
                nodeType = "hard_break"
            ),
            NativeToolbarItem(
                ToolbarItemKind.NODE,
                label = "Horizontal Rule",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.HORIZONTAL_RULE),
                nodeType = "horizontal_rule"
            ),
            NativeToolbarItem(ToolbarItemKind.SEPARATOR),
            NativeToolbarItem(
                ToolbarItemKind.COMMAND,
                label = "Undo",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.UNDO),
                command = ToolbarCommand.UNDO
            ),
            NativeToolbarItem(
                ToolbarItemKind.COMMAND,
                label = "Redo",
                icon = NativeToolbarIcon(defaultId = ToolbarDefaultIconId.REDO),
                command = ToolbarCommand.REDO
            )
        )

        private fun parseItem(
            rawItem: JSONObject,
            allowGroup: Boolean = true,
            allowSeparator: Boolean = true,
            allowSwatch: Boolean = false
        ): NativeToolbarItem? {
            val type = runCatching {
                ToolbarItemKind.fromWireValue(rawItem.getString("type"))
            }.getOrNull() ?: return null
            val key = rawItem.toolbarNullableString("key")
            val placement = rawItem.toolbarNullableString("placement")?.let {
                runCatching { ToolbarItemPlacement.fromWireValue(it) }.getOrNull()
            }
            val parsed = when (type) {
                ToolbarItemKind.SEPARATOR -> {
                    if (!allowSeparator) {
                        null
                    } else {
                        NativeToolbarItem(type = type, key = key, placement = placement)
                    }
                }

                ToolbarItemKind.TEXT_ALIGN -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    if (!rawItem.has("align")) return null
                    val align = rawItem.toolbarNullableString("align")
                    if (align != null &&
                        EditorTextAlignment.fromWireValue(align) == null
                    ) {
                        return null
                    }
                    if (!rawItem.isNull("align") && rawItem.opt("align") !is String) return null
                    NativeToolbarItem(type, key, label, icon, align = align, placement = placement)
                }

                ToolbarItemKind.MARK -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val mark = rawItem.toolbarNullableString("mark") ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(type, key, label, icon, mark = mark, placement = placement)
                }

                ToolbarItemKind.HEADING -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val level = rawItem.optInt("level", -1)
                    if (level !in 1..6) return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(
                        type,
                        key,
                        label,
                        icon,
                        headingLevel = level,
                        placement = placement
                    )
                }

                ToolbarItemKind.PARAGRAPH,
                ToolbarItemKind.BLOCKQUOTE -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(type, key, label, icon, placement = placement)
                }

                ToolbarItemKind.LIST -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val listType = runCatching {
                        ToolbarListType.fromWireValue(rawItem.getString("listType"))
                    }.getOrNull() ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(
                        type,
                        key,
                        label,
                        icon,
                        listType = listType,
                        placement = placement
                    )
                }

                ToolbarItemKind.COMMAND -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val command = runCatching {
                        ToolbarCommand.fromWireValue(rawItem.getString("command"))
                    }.getOrNull() ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(
                        type,
                        key,
                        label,
                        icon,
                        command = command,
                        placement = placement
                    )
                }

                ToolbarItemKind.NODE -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val nodeType = rawItem.toolbarNullableString("nodeType") ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(
                        type,
                        key,
                        label,
                        icon,
                        nodeType = nodeType,
                        placement = placement
                    )
                }

                ToolbarItemKind.ACTION -> {
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val keyValue = rawItem.toolbarNullableString("key") ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(
                        type = type,
                        key = keyValue,
                        label = label,
                        icon = icon,
                        placement = placement,
                        isActive = rawItem.optBoolean("isActive", false),
                        activeWhen = ToolbarActionCondition.fromJson(
                            rawItem.optJSONObject("activeWhen")
                        ),
                        isDisabled = rawItem.optBoolean("isDisabled", false)
                    )
                }

                ToolbarItemKind.TEXT_COLOR -> {
                    if (!allowSwatch || !rawItem.has(TEXT_COLOR_ATTRIBUTE)) return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    NativeToolbarItem(
                        type = type,
                        key = key,
                        label = label,
                        textColor = rawItem.toolbarNullableString(TEXT_COLOR_ATTRIBUTE)
                    )
                }

                ToolbarItemKind.GROUP -> {
                    if (!allowGroup) return null
                    val keyValue = rawItem.toolbarNullableString("key") ?: return null
                    val icon =
                        NativeToolbarIcon.fromJson(rawItem.optJSONObject("icon")) ?: return null
                    val label = rawItem.toolbarNullableString("label") ?: return null
                    val presentation = rawItem.toolbarNullableString("presentation")?.let {
                        runCatching { ToolbarGroupPresentation.fromWireValue(it) }.getOrNull()
                    } ?: ToolbarGroupPresentation.EXPAND
                    val rawChildren = rawItem.optJSONArray("items") ?: return null
                    val children = mutableListOf<NativeToolbarItem>()
                    for (childIndex in 0 until rawChildren.length()) {
                        val rawChild = rawChildren.optJSONObject(childIndex) ?: continue
                        parseItem(
                            rawChild,
                            allowGroup = false,
                            allowSeparator = false,
                            allowSwatch = true
                        )?.let { children += it }
                    }
                    if (children.isEmpty()) return null
                    NativeToolbarItem(
                        type = type,
                        key = keyValue,
                        label = label,
                        icon = icon,
                        placement = placement,
                        presentation = presentation,
                        disclosure = ToolbarGroupDisclosure.entries.firstOrNull {
                            it.wireValue == rawItem.toolbarNullableString("disclosure")
                        } ?: ToolbarGroupDisclosure.DOWN,
                        iconSource = ToolbarGroupIconSource.entries.firstOrNull {
                            it.wireValue == rawItem.toolbarNullableString("iconSource")
                        } ?: ToolbarGroupIconSource.STATIC,
                        items = children,
                        menuLayout = ToolbarGroupMenuLayout.entries.firstOrNull {
                            it.wireValue == rawItem.toolbarNullableString("menuLayout")
                        } ?: ToolbarGroupMenuLayout.LIST
                    )
                }
            }
            return parsed?.copy(
                buttonStyle = EditorToolbarButtonStyle.fromJson(
                    rawItem.optJSONObject("buttonStyle")
                )
            )
        }

        fun fromJson(json: String?): List<NativeToolbarItem> {
            if (json.isNullOrBlank()) return defaults
            val rawArray = try {
                org.json.JSONArray(json)
            } catch (_: Exception) {
                return defaults
            }
            val parsed = mutableListOf<NativeToolbarItem>()
            for (index in 0 until rawArray.length()) {
                val rawItem = rawArray.optJSONObject(index) ?: continue
                parseItem(rawItem)?.let { parsed += it }
            }
            return parsed.ifEmpty { defaults }
        }
    }
}
