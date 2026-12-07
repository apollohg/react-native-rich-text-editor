package com.apollohg.editor

import android.util.JsonReader
import android.util.JsonToken
import com.apollohg.editor.tables.EditorTableIndex
import java.io.IOException
import java.io.StringReader
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.json.JSONTokener

internal fun ulongField(jsonObject: JSONObject, key: String): ULong? =
    canonicalV2U64(jsonObject.opt(key) as? String)?.toULong()

internal fun scalarField(jsonObject: JSONObject, key: String): Int? =
    exactV2ScalarInt(jsonObject.opt(key) as? Number)

internal fun exactBool(value: Any?): Boolean? = value as? Boolean

private fun exactKeys(jsonObject: JSONObject, keys: Set<String>): Boolean {
    val actual = mutableSetOf<String>()
    val iterator = jsonObject.keys()
    while (iterator.hasNext()) actual += iterator.next()
    return actual == keys
}

private fun onlyKeys(jsonObject: JSONObject, keys: Set<String>): Boolean {
    val iterator = jsonObject.keys()
    while (iterator.hasNext()) if (iterator.next() !in keys) return false
    return true
}

private fun validJsonValue(value: Any?): Boolean = when (value) {
    null, JSONObject.NULL, is String, is Boolean -> true

    is Number -> value.toDouble().isFinite()

    is JSONArray -> (0 until value.length()).all { validJsonValue(value.opt(it)) }

    is JSONObject -> {
        val iterator = value.keys()
        var valid = true
        while (iterator.hasNext()) {
            if (!validJsonValue(value.opt(iterator.next()))) valid = false
        }
        valid
    }

    else -> false
}

private fun validRenderMark(value: Any?): Boolean = when (value) {
    is String -> true
    is JSONObject -> value.opt("type") is String && validJsonValue(value)
    else -> false
}

private fun validListContext(value: Any?): Boolean {
    val jsonObject = value as? JSONObject ?: return false
    if (!onlyKeys(
            jsonObject,
            setOf("ordered", "index", "total", "start", "isFirst", "isLast", "kind", "checked")
        )
    ) {
        return false
    }
    if (exactBool(jsonObject.opt("ordered")) == null || scalarField(jsonObject, "index") == null ||
        scalarField(jsonObject, "total") == null || scalarField(jsonObject, "start") == null ||
        exactBool(jsonObject.opt("isFirst")) == null || exactBool(jsonObject.opt("isLast")) == null
    ) {
        return false
    }
    val kind = jsonObject.opt("kind")
    if (kind != null && kind !== JSONObject.NULL && kind !is String) return false
    val checked = jsonObject.opt("checked")
    return checked == null || checked === JSONObject.NULL || exactBool(checked) != null
}

private fun validMentionThemeSection(
    value: Any?,
    stringKeys: Set<String>,
    extraKeys: Set<String>
): Boolean {
    val jsonObject = value as? JSONObject ?: return false
    val numberKeys = setOf("borderWidth", "borderRadius")
    if (!onlyKeys(jsonObject, stringKeys + numberKeys + extraKeys)) return false
    if (stringKeys.any { jsonObject.has(it) && jsonObject.opt(it) !is String }) return false
    if (numberKeys.any {
            jsonObject.has(it) &&
                (
                    jsonObject.opt(it) !is Number ||
                        !(jsonObject.opt(it) as Number).toDouble().isFinite()
                    )
        }
    ) {
        return false
    }
    val weight = jsonObject.opt("fontWeight")
    return weight == null ||
        weight in
        setOf("normal", "bold", "100", "200", "300", "400", "500", "600", "700", "800", "900")
}

private fun validMentionTheme(value: Any?): Boolean {
    val jsonObject = value as? JSONObject ?: return false
    if (!onlyKeys(jsonObject, setOf("node", "suggestions"))) return false

    if (jsonObject.has("node") && !validMentionThemeSection(
            jsonObject.opt("node"),
            setOf("textColor", "backgroundColor", "borderColor"),
            setOf("fontWeight", "style")
        )
    ) {
        return false
    }
    val node = jsonObject.optJSONObject("node")
    if (node?.has("style") == true && !validMentionNodeStyle(node.opt("style"))) return false
    if (!jsonObject.has("suggestions")) return true
    val suggestions = jsonObject.opt("suggestions")
    if (!validMentionThemeSection(
            suggestions,
            setOf("backgroundColor", "borderColor", "shadowColor"),
            setOf("option")
        )
    ) {
        return false
    }
    val option = (suggestions as? JSONObject)?.opt("option") ?: return true
    return validMentionThemeSection(
        option,
        setOf(
            "textColor",
            "secondaryTextColor",
            "backgroundColor",
            "borderColor",
            "highlightedBackgroundColor",
            "highlightedTextColor"
        ),
        setOf("fontWeight")
    )
}

private fun validMentionNodeStyle(value: Any?): Boolean {
    val style = value as? JSONObject ?: return false
    val colors =
        setOf("color", "backgroundColor", "textDecorationColor") +
            listOf("Top", "Right", "Bottom", "Left").map { "border${it}Color" }
    val nonnegative =
        listOf("Top", "Right", "Bottom", "Left").map { "border${it}Width" } +
            listOf("Top", "Right", "Bottom", "Left").map { "padding$it" } +
            listOf("TopLeft", "TopRight", "BottomLeft", "BottomRight").map { "border${it}Radius" }
    val enums = mapOf(
        "fontWeight" to
            setOf("normal", "bold", "100", "200", "300", "400", "500", "600", "700", "800", "900"),
        "fontStyle" to setOf("normal", "italic"),
        "borderStyle" to setOf("solid", "dashed", "dotted"),
        "textDecorationLine" to setOf(
            "none",
            "underline",
            "line-through",
            "underline line-through"
        ),
        "textDecorationStyle" to setOf("solid", "double", "dashed", "dotted")
    )
    return style.keys().asSequence().all { key ->
        val field = style.opt(key)
        when {
            key in colors -> field is String && field.matches(Regex("#[0-9a-fA-F]{8}"))

            key in nonnegative -> field is Number && field.toDouble().isFinite() &&
                field.toDouble() >= 0

            key == "fontSize" || key == "lineHeight" ->
                field is Number &&
                    field.toDouble().isFinite() &&
                    field.toDouble() > 0

            key == "letterSpacing" -> field is Number && field.toDouble().isFinite()

            key == "fontFamily" -> field is String && field.isNotBlank()

            key in enums -> field in enums.getValue(key)

            else -> false
        }
    }
}

private fun validRenderElement(jsonObject: JSONObject, type: Any?): Boolean =
    when (type as? String) {
        "textRun" -> exactKeys(jsonObject, setOf("type", "text", "marks")) &&
            jsonObject.opt("text") is String &&
            (jsonObject.opt("marks") as? JSONArray)?.let { marks ->
                (0 until marks.length()).all { validRenderMark(marks.opt(it)) }
            } ==
            true

        "blockStart" -> onlyKeys(
            jsonObject,
            setOf(
                "type",
                "nodeType",
                "depth",
                "listContext",
                "language",
                "textAlign",
                "isContainer"
            )
        ) &&
            jsonObject.opt("nodeType") is String &&
            scalarField(jsonObject, "depth") != null &&
            (!jsonObject.has("listContext") || validListContext(jsonObject.opt("listContext"))) &&
            (!jsonObject.has("isContainer") || jsonObject.opt("isContainer") is Boolean) &&
            (!jsonObject.has("textAlign") || validTextAlignment(jsonObject.opt("textAlign"))) &&
            (
                !jsonObject.has("language") || jsonObject.isNull("language") ||
                    jsonObject.opt("language") is String
                )

        "blockEnd" -> exactKeys(jsonObject, setOf("type"))

        "voidInline" -> onlyKeys(jsonObject, setOf("type", "nodeType", "docPos", "attrs")) &&
            jsonObject.opt("nodeType") is String &&
            scalarField(jsonObject, "docPos") != null &&
            (!jsonObject.has("attrs") || jsonObject.opt("attrs") is JSONObject)

        "voidBlock" -> onlyKeys(
            jsonObject,
            setOf("type", "nodeType", "docPos", "attrs", "atomId")
        ) &&
            jsonObject.opt("nodeType") is String &&
            scalarField(jsonObject, "docPos") != null &&
            (!jsonObject.has("attrs") || jsonObject.opt("attrs") is JSONObject) &&
            (!jsonObject.has("atomId") || jsonObject.opt("atomId") is String)

        "opaqueInlineAtom" -> onlyKeys(
            jsonObject,
            setOf("type", "nodeType", "label", "docPos", "attrs", "mentionTheme")
        ) &&
            jsonObject.opt("nodeType") is String && jsonObject.opt("label") is String &&
            scalarField(jsonObject, "docPos") != null &&
            (!jsonObject.has("attrs") || jsonObject.opt("attrs") is JSONObject) &&
            (!jsonObject.has("mentionTheme") || validMentionTheme(jsonObject.opt("mentionTheme")))

        INLINE_NODE_START_ELEMENT_TYPE -> onlyKeys(
            jsonObject,
            setOf("type", "nodeType", "docPos", "attrs", "text")
        ) &&
            jsonObject.opt("nodeType") is String && jsonObject.opt("text") is String &&
            scalarField(jsonObject, "docPos") != null &&
            (!jsonObject.has("attrs") || jsonObject.opt("attrs") is JSONObject)

        INLINE_NODE_END_ELEMENT_TYPE -> exactKeys(jsonObject, setOf("type", "text")) &&
            jsonObject.opt("text") is String

        "opaqueBlockAtom" -> onlyKeys(
            jsonObject,
            setOf("type", "nodeType", "label", "docPos", "attrs")
        ) &&
            jsonObject.opt("nodeType") is String && jsonObject.opt("label") is String &&
            scalarField(jsonObject, "docPos") != null &&
            (!jsonObject.has("attrs") || jsonObject.opt("attrs") is JSONObject)

        else -> false
    }

internal fun validSemanticRenderElements(
    elements: List<Any?>,
    index: EditorTableIndex? = null
): Boolean {
    val keys = mutableSetOf<String>()
    return elements.all { raw ->
        val element = raw as? JSONObject ?: return@all false
        validSemanticRenderElement(element, element.opt("type"), keys, index)
    }
}

private fun validSemanticRenderElement(
    element: JSONObject,
    type: Any?,
    tableKeys: MutableSet<String>,
    index: EditorTableIndex?
): Boolean = if (type != "table") {
    validRenderElement(element, type)
} else {
    val key = semanticTableId(element)
    key != null && tableKeys.add(key) && (index == null || index.record(key) != null)
}

private fun semanticTableId(element: JSONObject): String? =
    (element.opt("tableId") as? String)?.takeIf {
        it.isNotEmpty() && exactKeys(element, setOf("type", "tableId"))
    }

internal fun semanticBlockTableIds(block: JSONArray): List<String>? {
    var tableIds: MutableList<String>? = null
    for (index in 0 until block.length()) {
        val element = block.opt(index) as? JSONObject ?: continue
        if (element.opt("type") != "table") continue
        val key = semanticTableId(element) ?: return null
        (tableIds ?: mutableListOf<String>().also { tableIds = it }).add(key)
    }
    return tableIds ?: emptyList()
}

private const val TEXT_RUN_ELEMENT_TYPE = "textRun"
private const val VOID_INLINE_ELEMENT_TYPE = "voidInline"
private const val NODE_TYPE_FIELD = "nodeType"

private fun mayAppearInsideInlineNode(element: JSONObject, type: Any?): Boolean = when (type) {
    TEXT_RUN_ELEMENT_TYPE -> true

    VOID_INLINE_ELEMENT_TYPE ->
        inlineNodeMayHoldInlineAtom(element.opt(NODE_TYPE_FIELD) as? String)

    else -> false
}

internal fun inlineNodeOpenAfter(open: Boolean, element: JSONObject, type: Any?): Boolean? =
    when (type) {
        INLINE_NODE_START_ELEMENT_TYPE -> if (open) null else true
        INLINE_NODE_END_ELEMENT_TYPE -> if (open) false else null
        else -> if (open && !mayAppearInsideInlineNode(element, type)) null else open
    }

private fun validRenderBlocks(value: Any?): Boolean {
    val blocks = value as? JSONArray ?: return false
    val tableKeys = mutableSetOf<String>()
    for (blockIndex in 0 until blocks.length()) {
        val block = blocks.optJSONArray(blockIndex) ?: return false
        var inlineNodeOpen = false
        for (index in 0 until block.length()) {
            val element = block.opt(index) as? JSONObject ?: return false
            val type = element.opt("type")
            inlineNodeOpen = inlineNodeOpenAfter(inlineNodeOpen, element, type) ?: return false
            if (!validSemanticRenderElement(element, type, tableKeys, null)) return false
        }
        if (inlineNodeOpen) return false
    }
    return true
}

private fun validRenderPatch(value: Any?): Boolean {
    if (value === JSONObject.NULL) return true
    val patch = value as? JSONObject ?: return false
    return exactKeys(
        patch,
        setOf("baseDocumentVersion", "startIndex", "deleteCount", "renderBlocks")
    ) &&
        canonicalV2U64(patch.opt("baseDocumentVersion") as? String) != null &&
        scalarField(patch, "startIndex") != null && scalarField(patch, "deleteCount") != null &&
        validRenderBlocks(patch.opt("renderBlocks"))
}

private fun validBooleanRecord(value: Any?): Boolean {
    val jsonObject = value as? JSONObject ?: return false
    val iterator = jsonObject.keys()
    while (iterator.hasNext()) if (exactBool(jsonObject.opt(iterator.next())) == null) return false
    return true
}

private fun validStringArray(value: Any?): Boolean {
    val array = value as? JSONArray ?: return false
    return (0 until array.length()).all { array.opt(it) is String }
}

private fun validTextAlignment(value: Any?, allowMixed: Boolean = false): Boolean =
    value === JSONObject.NULL || (
        value is String &&
            (EditorTextAlignment.fromWireValue(value) != null || (allowMixed && value == "mixed"))
        )

private fun validActiveState(value: Any?): Boolean {
    val jsonObject = value as? JSONObject ?: return false
    if (!exactKeys(
            jsonObject,
            setOf("marks", "markAttrs", "nodes", "commands", "allowedMarks", "insertableNodes") +
                if (jsonObject.has("textAlign")) setOf("textAlign") else emptySet()
        )
    ) {
        return false
    }
    val attrs = jsonObject.opt("markAttrs") as? JSONObject ?: return false
    val attrsIterator = attrs.keys()
    while (attrsIterator.hasNext()) if (attrs.opt(attrsIterator.next()) !is JSONObject) return false
    return (
        !jsonObject.has("textAlign") ||
            validTextAlignment(jsonObject.opt("textAlign"), allowMixed = true)
        ) &&
        validBooleanRecord(jsonObject.opt("marks")) &&
        validBooleanRecord(jsonObject.opt("nodes")) &&
        validBooleanRecord(
            jsonObject.opt("commands")
        ) && validStringArray(jsonObject.opt("allowedMarks")) &&
        validStringArray(jsonObject.opt("insertableNodes"))
}

internal fun nodeSelectionEndScalar(selection: JSONObject, start: Int): Int? =
    if (selection.has("endScalar")) {
        scalarField(selection, "endScalar")?.takeIf { it >= start }
    } else {
        if (start < Int.MAX_VALUE) start + 1 else null
    }

internal fun scalarSelection(value: Any?): IntArray? {
    val selection = value as? JSONObject ?: return null
    if (selection.opt("type") != "text" ||
        !exactKeys(selection, setOf("type", "anchor", "head", "anchorScalar", "headScalar"))
    ) {
        return null
    }
    if (scalarField(selection, "anchor") == null ||
        scalarField(selection, "head") == null
    ) {
        return null
    }
    return intArrayOf(
        scalarField(selection, "anchorScalar") ?: return null,
        scalarField(selection, "headScalar") ?: return null
    )
}

private fun validSelection(value: Any?): Boolean {
    val selection = value as? JSONObject ?: return false
    return when (selection.opt("type") as? String) {
        "text" -> scalarSelection(selection) != null

        "node" -> exactKeys(
            selection,
            setOf("type", "pos", "posScalar") +
                if (selection.has("endScalar")) setOf("endScalar") else emptySet()
        ) &&
            scalarField(selection, "pos") != null &&
            scalarField(selection, "posScalar")?.let { start ->
                nodeSelectionEndScalar(selection, start) != null
            } == true

        "all" -> exactKeys(selection, setOf("type"))

        "cell" -> exactKeys(selection, setOf("type", "anchorCell", "headCell")) &&
            exactV2U32(selection.opt("anchorCell") as? Number) != null &&
            exactV2U32(selection.opt("headCell") as? Number) != null

        else -> false
    }
}

internal val RENDER_STATE_KEYS =
    setOf(
        "selection",
        "activeState",
        "historyState",
        "documentVersion",
        "stateRevision",
        "scalarLength",
        "documentIsEmpty"
    )

internal val ATOMIC_RENDER_SNAPSHOT_KEYS = setOf("renderBlocks", "renderPatch") + RENDER_STATE_KEYS

internal data class AtomicRenderSnapshot(
    val renderObject: JSONObject,
    val viewUpdateJson: String,
    val documentRevision: ULong,
    val stateRevision: ULong,
    val scalarLength: Int,
    val scalarSelection: IntArray?,
    val activeState: JSONObject,
    val historyState: JSONObject
)

internal data class TableScalarExtent(val scalarStart: Int, val scalarEnd: Int)

internal fun topLevelStringField(json: String, key: String): String? = try {
    JsonReader(StringReader(json)).use { reader ->
        reader.isLenient = true
        var value: String? = null
        reader.beginObject()
        while (reader.hasNext()) {
            if (reader.nextName() != key) {
                reader.skipValue()
            } else if (reader.peek() == JsonToken.STRING) {
                value = reader.nextString()
            } else {
                value = null
                reader.skipValue()
            }
        }
        reader.endObject()
        value
    }
} catch (_: IOException) {
    null
} catch (_: IllegalStateException) {
    null
}

internal fun parseSharedStringJsonObject(json: String): JSONObject {
    val strings = HashMap<String, String>()
    return JSONObject(object : JSONTokener(json) {
        override fun nextString(quote: Char): String =
            super.nextString(quote).let { strings.getOrPut(it) { it } }
    })
}

internal fun parseAtomicRenderSnapshot(json: String): AtomicRenderSnapshot? = try {
    atomicRenderSnapshot(parseSharedStringJsonObject(json))
} catch (_: JSONException) {
    null
}

internal class SelectionStateRenderFrame(
    val atomicRenderJson: String,
    val snapshot: AtomicRenderSnapshot
)

internal fun selectionStateRenderFrame(
    selectionState: JSONObject,
    documentRevision: ULong,
    retainedBlockCount: Int
): SelectionStateRenderFrame? {
    if (!exactKeys(selectionState, RENDER_STATE_KEYS)) return null
    val renderObject = JSONObject()
        .put("renderBlocks", JSONObject.NULL)
        .put(
            "renderPatch",
            JSONObject()
                .put("baseDocumentVersion", documentRevision.toString())
                .put("startIndex", retainedBlockCount)
                .put("deleteCount", 0)
                .put("renderBlocks", JSONArray())
        )
    for (key in RENDER_STATE_KEYS) renderObject.put(key, selectionState.opt(key))
    val atomicRenderJson = renderObject.toString()
    val snapshot = atomicRenderSnapshot(renderObject) ?: return null
    return SelectionStateRenderFrame(atomicRenderJson, snapshot)
}

private fun atomicRenderSnapshot(jsonObject: JSONObject): AtomicRenderSnapshot? {
    return try {
        val renderBlocks = jsonObject.opt("renderBlocks")
        val renderPatch = jsonObject.opt("renderPatch")
        val validRenderPayload =
            (validRenderBlocks(renderBlocks) && renderPatch === JSONObject.NULL) ||
                (
                    renderBlocks === JSONObject.NULL && renderPatch is JSONObject &&
                        validRenderPatch(renderPatch)
                    )
        if (!exactKeys(jsonObject, ATOMIC_RENDER_SNAPSHOT_KEYS) ||
            !validRenderPayload ||
            !validSelection(jsonObject.opt("selection")) ||
            !validActiveState(jsonObject.opt("activeState")) ||
            exactBool(jsonObject.opt("documentIsEmpty")) == null
        ) {
            return null
        }
        val history = jsonObject.opt("historyState") as? JSONObject ?: return null
        if (!exactKeys(history, setOf("canUndo", "canRedo")) ||
            exactBool(history.opt("canUndo")) == null ||
            exactBool(history.opt("canRedo")) == null
        ) {
            return null
        }
        val revision = ulongField(jsonObject, "documentVersion") ?: return null
        val state = ulongField(jsonObject, "stateRevision") ?: return null
        val scalarLength = scalarField(jsonObject, "scalarLength") ?: return null
        val scalarSelection = scalarSelection(jsonObject.opt("selection"))
        jsonObject.remove("scalarLength")
        AtomicRenderSnapshot(
            jsonObject,
            jsonObject.toString(),
            revision,
            state,
            scalarLength,
            scalarSelection,
            jsonObject.getJSONObject("activeState"),
            history
        )
    } catch (_: Exception) {
        null
    }
}
