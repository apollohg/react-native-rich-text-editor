package com.apollohg.editor

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.BitmapDrawable
import androidx.core.graphics.createBitmap
import androidx.core.graphics.drawable.toDrawable
import com.facebook.react.common.assets.ReactFontManager
import org.json.JSONObject

internal data class NativeToolbarIcon(
    val defaultId: ToolbarDefaultIconId? = null,
    val glyphText: String? = null,
    val fallbackText: String? = null,
    val materialIconName: String? = null,
    val imageSource: NativeToolbarImageSource? = null,
    val tintable: Boolean = true
) {
    companion object {
        private val defaultGlyphs = mapOf(
            ToolbarDefaultIconId.ALIGN_LEFT to "≡←",
            ToolbarDefaultIconId.ALIGN_CENTER to "≡",
            ToolbarDefaultIconId.ALIGN_RIGHT to "→≡",
            ToolbarDefaultIconId.ALIGN_JUSTIFY to "☰",
            ToolbarDefaultIconId.ALIGN_RESET to "↺",
            ToolbarDefaultIconId.BOLD to "B",
            ToolbarDefaultIconId.ITALIC to "I",
            ToolbarDefaultIconId.UNDERLINE to "U",
            ToolbarDefaultIconId.STRIKE to "S",
            ToolbarDefaultIconId.LINK to "🔗",
            ToolbarDefaultIconId.IMAGE to "🖼",
            ToolbarDefaultIconId.TEXT_COLOR to "A",
            ToolbarDefaultIconId.H1 to "H1",
            ToolbarDefaultIconId.H2 to "H2",
            ToolbarDefaultIconId.H3 to "H3",
            ToolbarDefaultIconId.H4 to "H4",
            ToolbarDefaultIconId.H5 to "H5",
            ToolbarDefaultIconId.H6 to "H6",
            ToolbarDefaultIconId.PARAGRAPH to "¶",
            ToolbarDefaultIconId.BLOCKQUOTE to "❝",
            ToolbarDefaultIconId.BULLET_LIST to "•≡",
            ToolbarDefaultIconId.ORDERED_LIST to "1.",
            ToolbarDefaultIconId.INDENT_LIST to "→",
            ToolbarDefaultIconId.OUTDENT_LIST to "←",
            ToolbarDefaultIconId.LINE_BREAK to "↵",
            ToolbarDefaultIconId.HORIZONTAL_RULE to "—",
            ToolbarDefaultIconId.UNDO to "↩",
            ToolbarDefaultIconId.REDO to "↪"
        )
        private val defaultMaterialDesignIcons = mapOf(
            ToolbarDefaultIconId.ALIGN_LEFT to "format-align-left",
            ToolbarDefaultIconId.ALIGN_CENTER to "format-align-center",
            ToolbarDefaultIconId.ALIGN_RIGHT to "format-align-right",
            ToolbarDefaultIconId.ALIGN_JUSTIFY to "format-align-justify",
            ToolbarDefaultIconId.ALIGN_RESET to "format-clear",
            ToolbarDefaultIconId.BOLD to "format-bold",
            ToolbarDefaultIconId.ITALIC to "format-italic",
            ToolbarDefaultIconId.UNDERLINE to "format-underline",
            ToolbarDefaultIconId.STRIKE to "format-strikethrough-variant",
            ToolbarDefaultIconId.LINK to "link",
            ToolbarDefaultIconId.IMAGE to "image",
            ToolbarDefaultIconId.TEXT_COLOR to "format-color-text",
            ToolbarDefaultIconId.BLOCKQUOTE to "format-quote-close",
            ToolbarDefaultIconId.BULLET_LIST to "format-list-bulleted",
            ToolbarDefaultIconId.ORDERED_LIST to "format-list-numbered",
            ToolbarDefaultIconId.INDENT_LIST to "format-indent-increase",
            ToolbarDefaultIconId.OUTDENT_LIST to "format-indent-decrease",
            ToolbarDefaultIconId.LINE_BREAK to "keyboard-return",
            ToolbarDefaultIconId.HORIZONTAL_RULE to "minus",
            ToolbarDefaultIconId.H1 to "format-header-1",
            ToolbarDefaultIconId.H2 to "format-header-2",
            ToolbarDefaultIconId.H3 to "format-header-3",
            ToolbarDefaultIconId.H4 to "format-header-4",
            ToolbarDefaultIconId.H5 to "format-header-5",
            ToolbarDefaultIconId.H6 to "format-header-6",
            ToolbarDefaultIconId.PARAGRAPH to "format-pilcrow",
            ToolbarDefaultIconId.UNDO to "undo",
            ToolbarDefaultIconId.REDO to "redo"
        )

        fun fromJson(raw: JSONObject?): NativeToolbarIcon? {
            raw ?: return null
            return when (raw.optString("type")) {
                "default" -> {
                    val id = runCatching {
                        ToolbarDefaultIconId.fromWireValue(raw.getString("id"))
                    }.getOrNull() ?: return null
                    NativeToolbarIcon(defaultId = id)
                }

                "glyph" -> {
                    val text = raw.optString("text")
                    if (text.isBlank()) null else NativeToolbarIcon(glyphText = text)
                }

                "image" -> {
                    val source = raw.optJSONObject("source") ?: return null
                    val uri = source.toolbarNullableString("uri")?.takeIf { it.isNotBlank() }
                        ?: return null
                    NativeToolbarIcon(
                        imageSource = NativeToolbarImageSource(
                            uri,
                            source.toolbarPositiveNumber("width"),
                            source.toolbarPositiveNumber("height"),
                            source.toolbarPositiveNumber("scale")
                        ),
                        tintable = raw.optBoolean("tintable", true),
                        fallbackText = raw.toolbarNullableString("fallbackText")
                    )
                }

                "platform" -> {
                    val materialName = raw.optJSONObject("android")
                        ?.takeIf { it.optString("type") == "material" }
                        ?.toolbarNullableString("name")
                    val fallback = raw.toolbarNullableString("fallbackText")
                    if (materialName.isNullOrBlank() && fallback.isNullOrBlank()) {
                        null
                    } else {
                        NativeToolbarIcon(
                            fallbackText = fallback,
                            materialIconName = materialName
                        )
                    }
                }

                else -> null
            }
        }

        fun defaultMaterialIconName(defaultId: ToolbarDefaultIconId?): String? =
            defaultId?.let { defaultMaterialDesignIcons[it] }
    }

    fun resolvedGlyphText(): String = glyphText?.takeIf { it.isNotBlank() }
        ?: fallbackText?.takeIf { it.isNotBlank() }
        ?: defaultId?.let { defaultGlyphs[it] }
        ?: "?"

    fun resolvedMaterialIconName(): String? = materialIconName?.takeIf { it.isNotBlank() }
        ?: Companion.defaultMaterialIconName(defaultId)
}

internal object MaterialIconRegistry {
    private const val FONT_ASSET_PATH = "editor-icons/MaterialDesignIcons.ttf"
    private const val GLYPHMAP_ASSET_PATH = "editor-icons/MaterialDesignIcons.json"

    @Volatile
    private var typeface: Typeface? = null

    @Volatile
    private var glyphMap: Map<String, String>? = null

    @Synchronized
    fun reactIcon(context: Context, name: String): Map<String, String>? {
        if (name.isBlank()) return null
        val glyph = glyphForName(context, name)
        check(!glyphMap.isNullOrEmpty()) {
            "NativeEditor could not load bundled toolbar icon glyph map"
        }
        glyph ?: return null
        val font = typeface(context)
            ?: throw IllegalStateException("NativeEditor could not load bundled toolbar icon font")
        ReactFontManager.getInstance().setTypeface(REACT_FONT_FAMILY, Typeface.NORMAL, font)
        return mapOf("glyph" to glyph, "fontFamily" to REACT_FONT_FAMILY)
    }

    private const val REACT_FONT_FAMILY = "NativeEditorMaterialDesignIcons"

    fun typeface(context: Context): Typeface? {
        val cached = typeface
        if (cached != null) return cached
        return runCatching {
            Typeface.createFromAsset(context.assets, FONT_ASSET_PATH)
        }.getOrNull()?.also { loaded ->
            typeface = loaded
        }
    }

    fun glyphForName(context: Context, name: String?): String? {
        if (name.isNullOrBlank()) return null
        val map = glyphMap ?: loadGlyphMap(context).also { loaded ->
            glyphMap = loaded
        }
        return map[name]
    }

    private fun loadGlyphMap(context: Context): Map<String, String> {
        val assetText = runCatching {
            context.assets.open(GLYPHMAP_ASSET_PATH).bufferedReader().use { it.readText() }
        }.getOrNull() ?: return emptyMap()

        val json = runCatching { JSONObject(assetText) }.getOrNull() ?: return emptyMap()
        val result = linkedMapOf<String, String>()
        val keys = json.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val codePoint = json.optInt(key, -1)
            if (codePoint > 0) {
                result[key] = String(Character.toChars(codePoint))
            }
        }
        return result
    }
}

internal data class NativeToolbarResolvedIcon(val text: String, val typeface: Typeface? = null)

internal fun NativeToolbarIcon.menuDrawable(context: Context, size: Int): BitmapDrawable {
    val glyph = resolveForAndroid(context)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = glyph.typeface ?: Typeface.DEFAULT_BOLD
        textAlign = Paint.Align.CENTER
        textSize = size.toFloat()
        val extent = maxOf(measureText(glyph.text), descent() - ascent())
        if (extent > size) textSize *= size / extent
    }
    val bitmap = createBitmap(size, size)
    val center = size / 2f
    val baseline = center - (paint.ascent() + paint.descent()) / 2f
    Canvas(bitmap).drawText(glyph.text, center, baseline, paint)
    return bitmap.toDrawable(context.resources)
}

internal fun NativeToolbarIcon.resolveForAndroid(context: Context): NativeToolbarResolvedIcon {
    val materialName = resolvedMaterialIconName()
    val materialGlyph = MaterialIconRegistry.glyphForName(context, materialName)
    val materialTypeface = MaterialIconRegistry.typeface(context)
    if (materialGlyph != null && materialTypeface != null) {
        return NativeToolbarResolvedIcon(
            text = materialGlyph,
            typeface = materialTypeface
        )
    }

    return NativeToolbarResolvedIcon(
        text = resolvedGlyphText(),
        typeface = null
    )
}

internal fun JSONObject.toolbarNullableString(key: String): String? {
    if (!has(key) || isNull(key)) return null
    return optString(key).takeUnless { it == "null" }
}

internal data class NativeToolbarImageSource(
    val uri: String,
    val width: Double? = null,
    val height: Double? = null,
    val scale: Double? = null
)

private fun JSONObject.toolbarPositiveNumber(key: String): Double? =
    optDouble(key).takeIf { it.isFinite() && it > 0 }
