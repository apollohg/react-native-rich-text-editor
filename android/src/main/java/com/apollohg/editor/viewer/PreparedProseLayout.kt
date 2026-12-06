package com.apollohg.editor.viewer

import android.graphics.Rect
import android.text.StaticLayout
import com.apollohg.editor.ProseViewerError
import com.apollohg.editor.tables.TableCellLayoutStore
import com.apollohg.editor.tables.TableLayoutDirection
import com.apollohg.editor.tables.ViewerTableSurface
import java.util.Collections
import java.util.IdentityHashMap

internal data class ProseLayoutKey(
    val semanticKey: String,
    val widthPx: Int,
    val themeDigest: String,
    val nativeFontRevision: Long,
    val fontEnvironmentRevision: Long,
    val densityBits: Long,
    val attachmentRevision: Long,
    val generationIdentity: String,
    /** Immutable semantic diagnostic context; excludes replacement revisions. */
    val semanticGenerationIdentity: String = semanticKey,
    val tableDirection: TableLayoutDirection = TableLayoutDirection.LEFT_TO_RIGHT,
    val tableGeometryRevision: Long = 0,
    val tableMeasurementViewportHeightPx: Int = 0
)

internal data class FabricSurfaceToken(val surfaceId: Int, val componentTag: Int)

/**
 * The state-owned Fabric incarnation.  A recycled component may reuse the
 * same surface/tag and even the same semantic generation, so every handoff
 * operation must carry the native lease handle as well.
 */
internal data class FabricGenerationToken(
    val surface: FabricSurfaceToken,
    val generationIdentity: String,
    val leaseHandle: Long
) {
    init {
        require(leaseHandle > 0) { "Fabric lease handles must be signed, non-zero Int64 values." }
    }
}

/** State-lifetime identity shared by all semantic/width revisions of a family. */
internal data class FabricLeaseOwner(val surface: FabricSurfaceToken, val leaseHandle: Long)
internal data class FabricLeaseKey(
    val generation: FabricGenerationToken,
    val layout: ProseLayoutKey
)
internal data class ProseMountKey(
    val generationIdentity: String,
    val widthPx: Int,
    val densityBits: Long
)

/** Paint-only operations which Android spans cannot represent accurately. */
internal enum class PreparedProseFragmentKind {
    TEXT,
    MARKER,
    BACKGROUND,
    BORDER,
    RULE,
    ATOM,
    STRIKE,
    IMAGE,
    INLINE_NODE
}

internal data class PreparedProseFragment(
    val kind: PreparedProseFragmentKind,
    val bounds: Rect,
    val layout: StaticLayout? = null,
    val layoutX: Int = bounds.left,
    val layoutY: Int = bounds.top,
    val labelLayout: StaticLayout? = null,
    val labelX: Int = bounds.left,
    val labelY: Int = bounds.top,
    val color: Int? = null,
    val borderColor: Int? = null,
    val cornerRadius: Float = 0f,
    val strokeWidth: Float = 0f,
    val label: String? = null,
    /** Immutable compiler identity for an inline atom; absent for non-atoms. */
    val atomNodeType: String? = null,
    val atomDocPos: Long? = null,
    val atomAttrsJson: String? = null,
    val checked: Boolean = false,
    val box: com.apollohg.editor.EditorBoxStyle? = null,
    val decorationBounds: Rect? = null,
    val resizeMode: String = "contain",
    val inlineNodePiece: com.apollohg.editor.EditorInlineNodeBoxPiece? = null
) {
    val retainedBytes: Long
        get() = 160L + (layout?.text?.length ?: 0).toLong() * 4 +
            (labelLayout?.text?.length ?: 0).toLong() * 4 +
            (label?.length ?: 0).toLong() * 2 +
            (atomNodeType?.length ?: 0).toLong() * 2 +
            (atomAttrsJson?.length ?: 0).toLong() * 2
}

/** An immutable culling unit in document paint order. */
internal data class PreparedProseBlock(
    val fragments: List<PreparedProseFragment>,
    val bounds: Rect,
    val imageAttachment: ViewerImageAttachment? = null,
    val tableSurface: com.apollohg.editor.tables.ViewerTableSurface? = null,
    /** Immutable content frame before enclosing decorations expand culling bounds. */
    val tableBounds: Rect? = null
) {
    val topPx: Int get() = bounds.top
    val bottomPx: Int get() = bounds.bottom
    fun intersects(clip: Rect): Boolean = bottomPx > clip.top && topPx < clip.bottom
    val nonTableRetainedBytes: Long get() = 192L + fragments.sumOf { it.retainedBytes }
    val retainedBytes: Long get() = nonTableRetainedBytes + (tableSurface?.retainedBytes ?: 0L)
}

internal data class PreparedProseInteraction(
    val kind: Kind,
    val rects: List<Rect>,
    val href: String? = null,
    val visibleText: String,
    /** Kept as Long so the complete unsigned Rust u32 domain is lossless. */
    val docPos: Long? = null,
    val label: String,
    val attrsJson: String? = null,
    /** Local prepared-block index, retained so mounted traversal never infers source order from paint bounds. */
    val sourceBlockIndex: Int? = null,
    val nodeType: String? = null
) {
    enum class Kind(val accessibilityRole: PreparedProseAccessibilityNode.Role) {
        LINK(PreparedProseAccessibilityNode.Role.LINK),
        MENTION(PreparedProseAccessibilityNode.Role.MENTION),
        INLINE_NODE(PreparedProseAccessibilityNode.Role.INLINE_NODE)
    }
    val retainedBytes: Long get() = 144L + rects.size * 32L + (href?.length ?: 0) * 2L +
        visibleText.length * 2L +
        label.length * 2L +
        (attrsJson?.length ?: 0) * 2L +
        (nodeType?.length ?: 0) * 2L +
        if (sourceBlockIndex == null) 0L else 8L

    fun accessibilityNode(index: Int): PreparedProseAccessibilityNode =
        PreparedProseAccessibilityNode(
            index,
            kind.accessibilityRole,
            if (kind == Kind.LINK) visibleText else label,
            rects.fold(Rect()) { bounds, rect ->
                if (bounds.isEmpty) Rect(rect) else Rect(bounds).apply { union(rect) }
            },
            sourceBlockIndex
        )
}

internal data class PreparedProseAccessibilityNode(
    val interactionIndex: Int,
    val role: Role,
    val label: String,
    val bounds: Rect,
    val sourceBlockIndex: Int? = null
) {
    enum class Role(val description: String?) {
        LINK("link"),
        MENTION("mention"),
        INLINE_NODE(null)
    }
    val retainedBytes: Long get() = 96L + label.length * 2L +
        if (sourceBlockIndex == null) 0L else 8L
}

internal fun Collection<PreparedProseLayout>.forEachRetainedLayout(
    visit: (PreparedProseLayout) -> Unit,
    table: (ViewerTableSurface) -> Unit = {}
) {
    val layouts = Collections.newSetFromMap(IdentityHashMap<PreparedProseLayout, Boolean>())
    val stores = Collections.newSetFromMap(IdentityHashMap<TableCellLayoutStore, Boolean>())
    val surfaces = Collections.newSetFromMap(IdentityHashMap<ViewerTableSurface, Boolean>())
    class Cursor(
        val pendingBlocks: Iterator<PreparedProseBlock>,
        var pendingLayouts: Iterator<PreparedProseLayout>
    )
    val stack = ArrayDeque(listOf(Cursor(Collections.emptyIterator(), iterator())))
    while (stack.isNotEmpty()) {
        val cursor = stack.last()
        if (cursor.pendingLayouts.hasNext()) {
            val layout = cursor.pendingLayouts.next()
            if (layouts.add(layout)) {
                visit(layout)
                stack.addLast(Cursor(layout.blocks.iterator(), Collections.emptyIterator()))
            }
            continue
        }
        if (!cursor.pendingBlocks.hasNext()) {
            stack.removeLast()
            continue
        }
        val surface = cursor.pendingBlocks.next().tableSurface ?: continue
        if (surfaces.add(surface)) table(surface)
        if (stores.add(surface.layoutStore)) {
            cursor.pendingLayouts = surface.layoutStore.residentLayouts.iterator()
        }
    }
}

/** A fully prepared artifact. StaticLayout construction is complete before publication. */
internal data class PreparedProseLayout(
    val key: ProseLayoutKey,
    val widthPx: Int,
    val heightPx: Int,
    val blocks: List<PreparedProseBlock>,
    val interactions: List<PreparedProseInteraction> = emptyList(),
    val accessibilityNodes: List<PreparedProseAccessibilityNode> = emptyList(),
    val imageAttachments: List<ViewerImageAttachment> = emptyList(),
    val retainedBytes: Long,
    val error: ProseViewerError? = null,
    val viewerAtoms: List<PreparedViewerAtom> = emptyList(),
    val contentBox: com.apollohg.editor.EditorBoxStyle? = null,
    val codeHighlighting: com.apollohg.editor.NativeCodeHighlightingConfig? = null,
    val codeHighlightBlocks: List<com.apollohg.editor.CodeHighlightBlock> = emptyList(),
    val highlightedCodeKeys: Set<String> = emptySet(),
    /** Present only on a bound table cell; parent cache ownership reaches it recursively. */
    internal val cellShape: PreparedCellShape? = null,
    internal val cellPreparation: (() -> PreparedProseLayout)? = null,
    private val tableRetainedBytesAtPreparation: Long = blocks.sumOf {
        it.tableSurface?.retainedBytes
            ?: 0L
    }
) {
    internal val hasTableSurfaces: Boolean = blocks.any { it.tableSurface != null }
    internal val ownRetainedBytes: Long get() = retainedBytes - tableRetainedBytesAtPreparation

    internal val currentRetainedBytes: Long
        get() {
            if (!hasTableSurfaces) return ownRetainedBytes
            var bytes = 0L
            forEachRetainedLayout(
                {
                    bytes += it.ownRetainedBytes
                },
                { bytes += it.metadataRetainedBytes }
            )
            return bytes
        }

    internal fun forEachRetainedLayout(
        visit: (PreparedProseLayout) -> Unit,
        table: (ViewerTableSurface) -> Unit = {}
    ) {
        listOf(this).forEachRetainedLayout(visit, table)
    }

    internal fun replacingTableSurfaces(
        surfaces: Map<String, ViewerTableSurface>
    ): PreparedProseLayout = reflowTableSurfaces(this, surfaces)

    val hasMonotonicBlockBounds = (1 until blocks.size).all {
        blocks[it - 1].topPx <= blocks[it].topPx && blocks[it - 1].bottomPx <= blocks[it].bottomPx
    }
    val fragmentKinds: Set<PreparedProseFragmentKind> get() = blocks.flatMapTo(
        linkedSetOf()
    ) { block ->
        block.fragments.map { it.kind }
    }

    inline fun forEachBlockIntersecting(clip: Rect, action: (PreparedProseBlock) -> Unit) {
        if (!hasMonotonicBlockBounds) {
            for (block in blocks) if (block.intersects(clip)) action(block)
            return
        }
        var lower = 0
        var upper = blocks.size
        while (lower < upper) {
            val middle = (lower + upper) ushr 1
            if (blocks[middle].bottomPx > clip.top) upper = middle else lower = middle + 1
        }
        while (lower < blocks.size) {
            val block = blocks[lower]
            if (block.topPx >= clip.bottom) return
            action(block)
            lower += 1
        }
    }

    inline fun forEachFragmentIntersecting(clip: Rect, action: (PreparedProseFragment) -> Unit) =
        forEachBlockIntersecting(clip) { block ->
            block.fragments.filterTo(mutableListOf()) {
                Rect.intersects(it.bounds, clip)
            }.forEach(action)
        }

    companion object {
        fun error(key: ProseLayoutKey, widthPx: Int, error: ProseViewerError) =
            PreparedProseLayout(key, widthPx, 0, emptyList(), retainedBytes = 0, error = error)
    }
}

internal fun promotedCodeHighlightBlocks(
    blocks: List<PreparedProseBlock>,
    descriptors: List<com.apollohg.editor.CodeHighlightBlock>
): List<com.apollohg.editor.CodeHighlightBlock> = buildList {
    val byStart = descriptors.associateBy { it.start }
    blocks.forEachIndexed { index, block ->
        byStart[index]?.let { add(it.copy(start = size)) }
        block.tableSurface?.cells?.forEach { cell ->
            cell.codeHighlightBlocks.forEach { add(it.copy(start = size)) }
        }
    }
    descriptors.filter { it.start !in blocks.indices }.forEach { add(it.copy(start = size)) }
}
