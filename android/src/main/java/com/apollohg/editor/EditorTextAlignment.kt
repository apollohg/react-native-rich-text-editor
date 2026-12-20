package com.apollohg.editor

internal enum class EditorTextAlignment(val wireValue: String) {
    LEFT("left"),
    CENTER("center"),
    RIGHT("right"),
    JUSTIFY("justify");

    companion object {
        const val SET_COMMAND = "setTextAlign"
        private const val SET_JUSTIFY_COMMAND = "setTextAlignJustify"
        private const val UNSET_COMMAND = "unsetTextAlign"

        fun availabilityCommand(align: String?): String = when (align) {
            null -> UNSET_COMMAND
            JUSTIFY.wireValue -> SET_JUSTIFY_COMMAND
            else -> SET_COMMAND
        }

        fun fromWireValue(value: String): EditorTextAlignment? =
            entries.firstOrNull { it.wireValue == value }
    }
}
