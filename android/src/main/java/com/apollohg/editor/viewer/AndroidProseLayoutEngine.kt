package com.apollohg.editor.viewer

import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.SpannableString
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.LineHeightSpan
import android.text.style.MetricAffectingSpan
import android.text.style.ReplacementSpan
import android.text.style.StrikethroughSpan
import android.text.style.UnderlineSpan
import com.apollohg.editor.DEFAULT_HIGHLIGHT_COLOR
import com.apollohg.editor.EditorBoxStyle
import com.apollohg.editor.EditorEdges
import com.apollohg.editor.EditorInlineNodeBoxDrawing
import com.apollohg.editor.EditorInlineNodeEdgeAttachment
import com.apollohg.editor.EditorInlineNodeEdgeSpan
import com.apollohg.editor.EditorLinkTheme
import com.apollohg.editor.EditorMarkAppearance
import com.apollohg.editor.EditorMentionTheme
import com.apollohg.editor.EditorNodeTypes
import com.apollohg.editor.EditorResolvedTextSpan
import com.apollohg.editor.EditorTextStyle
import com.apollohg.editor.EditorVerticalInset
import com.apollohg.editor.FONT_MARK
import com.apollohg.editor.OpenInlineNode
import com.apollohg.editor.OrderedListMarkerFormatter
import com.apollohg.editor.ProseViewerError
import com.apollohg.editor.TEXT_STYLE_MARK
import com.apollohg.editor.applyInlineNodeEdge
import com.apollohg.editor.applyPhysicalTextAlignment
import com.apollohg.editor.resolvedInlineNodeStyle
import com.apollohg.editor.tables.PreparedTableCellContent
import com.apollohg.editor.tables.TableCellPreparationWorker
import com.apollohg.editor.tables.TableGridRecord
import com.apollohg.editor.tables.TableLayoutDirection
import com.apollohg.editor.tables.TableSurfaceCell
import com.apollohg.editor.tables.ViewerTableSurface
import com.apollohg.editor.tables.physical
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/** Creates immutable StaticLayout fragments without depending on a mounted View. */
internal interface AndroidProseLayoutEngine {
    fun prepare(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean
    ): PreparedProseLayout

    /** Registry callers always provide the immutable semantic warning scope. */
    fun prepare(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean,
        semanticGenerationIdentity: String
    ): PreparedProseLayout = prepare(document, key, theme, widthPx, density, collapsesWhenEmpty)

    fun prepare(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean,
        semanticGenerationIdentity: String,
        cellShapeContext: PreparedCellShapeBuildContext?
    ): PreparedProseLayout = prepare(
        document,
        key,
        theme,
        widthPx,
        density,
        collapsesWhenEmpty,
        semanticGenerationIdentity
    )
}

private data class PreparedAtomAppearance(
    val paint: PreparedTextPaint,
    val background: Int,
    val borderColor: Int?,
    val borderWidth: Float,
    val radius: Float,
    val paddingHorizontal: Int,
    val paddingVertical: Int,
    val box: EditorBoxStyle? = null,
    val inset: EditorEdges? = null
)
private data class PreparedAtomSpec(
    val start: Int,
    val nodeType: String,
    val docPos: Long,
    val attrsJson: String,
    val label: String,
    val appearance: PreparedAtomAppearance,
    val widthPx: Int,
    val heightPx: Int,
    val labelLayout: StaticLayout,
    val labelBaselinePx: Int
)
private data class PreparedMarker(
    val layout: StaticLayout?,
    val label: String,
    val widthPx: Int,
    val heightPx: Int,
    val ascentPx: Int,
    val baselinePx: Int,
    val checked: Boolean,
    val checkbox: com.apollohg.editor.EditorElementStyle? = null,
    val color: Int? = null,
    val gapPx: Int? = null
)

internal const val PREPARED_LIST_MARKER_GAP_DP = 6f

internal sealed interface PreparationStep {
    class Complete(val layout: PreparedProseLayout?) : PreparationStep
    class Pending(val work: (PreparationQueue, () -> Unit) -> Unit) : PreparationStep
}

internal typealias Preparation = Iterator<PreparationStep>

internal class PreparationQueue {
    private val pending = ArrayDeque<() -> Unit>()

    fun prepare(preparation: Preparation, completion: (PreparedProseLayout?) -> Unit) {
        pending.addLast {
            when (val step = preparation.next()) {
                is PreparationStep.Complete -> completion(step.layout)
                is PreparationStep.Pending -> step.work(this) { prepare(preparation, completion) }
            }
        }
    }

    fun run() {
        while (pending.isNotEmpty()) pending.removeLast().invoke()
    }
}

internal fun completedPreparation(layout: PreparedProseLayout?): Preparation =
    listOf<PreparationStep>(PreparationStep.Complete(layout)).iterator()

internal fun Preparation.runToCompletion(): PreparedProseLayout? {
    val queue = PreparationQueue()
    var result: PreparedProseLayout? = null
    queue.prepare(this) { result = it }
    queue.run()
    return result
}

internal suspend fun SequenceScope<PreparationStep>.await(
    preparation: Preparation
): PreparedProseLayout? {
    var result: PreparedProseLayout? = null
    yield(
        PreparationStep.Pending { queue, resume ->
            queue.prepare(preparation) {
                result = it
                resume()
            }
        }
    )
    return result
}

private class NestedCellLayouts {
    private val layouts = mutableMapOf<Int, Pair<Float, PreparedProseLayout>>()

    fun put(
        cell: com.apollohg.editor.tables.TableGridCell,
        width: Float,
        layout: PreparedProseLayout
    ) {
        layouts[cell.sourceIndex] = width to layout
    }

    fun take(cell: com.apollohg.editor.tables.TableGridCell, width: Float): PreparedProseLayout? =
        layouts.remove(cell.sourceIndex)?.takeIf { it.first == width }?.second
}

internal data class PreparedMarkerInk(val ascentPx: Int, val heightPx: Int)

internal fun preparedMarkerInk(
    glyphBounds: Rect,
    layoutAscentPx: Int,
    layoutDescentPx: Int
): PreparedMarkerInk {
    if (glyphBounds.isEmpty) {
        val ascent = max(0, -layoutAscentPx)
        return PreparedMarkerInk(ascent, max(1, ascent + max(0, layoutDescentPx)))
    }
    return PreparedMarkerInk(-glyphBounds.top, max(1, glyphBounds.bottom - glyphBounds.top))
}

private class AtomMetricSpan(
    private val widthPx: Int,
    private val ascentPx: Int,
    private val descentPx: Int
) : ReplacementSpan() {
    override fun getSize(
        paint: Paint,
        text: CharSequence?,
        start: Int,
        end: Int,
        fm: Paint.FontMetricsInt?
    ): Int {
        fm?.let {
            it.ascent = -ascentPx
            it.top = it.ascent
            it.descent = descentPx
            it.bottom = descentPx
        }
        return widthPx
    }
    override fun draw(
        canvas: android.graphics.Canvas,
        text: CharSequence?,
        start: Int,
        end: Int,
        x: Float,
        top: Int,
        y: Int,
        bottom: Int,
        paint: Paint
    ) = Unit
}

/**
 * Viewer-local fixed line metrics, deliberately independent of the legacy
 * editable-render bridge. The metric follows Core Text parity: never shrink
 * the shaped run/atom below its natural height, and split added leading around
 * the baseline with the odd pixel assigned below it.
 */
internal class FixedLineHeightMetricSpan(private val lineHeightPx: Int) : LineHeightSpan {
    override fun chooseHeight(
        text: CharSequence,
        start: Int,
        end: Int,
        spanstartv: Int,
        v: Int,
        fm: Paint.FontMetricsInt
    ) {
        val naturalHeight = fm.descent - fm.ascent
        val targetHeight = max(naturalHeight, lineHeightPx)
        val extraLeading = targetHeight - naturalHeight
        if (naturalHeight <= 0 || extraLeading <= 0) return

        val leadingAboveBaseline = extraLeading / 2
        fm.ascent -= leadingAboveBaseline
        fm.top = fm.ascent
        fm.descent += extraLeading - leadingAboveBaseline
        fm.bottom = fm.descent
    }
}

/** Immutable before StaticLayout construction, including full link typography. */
internal class ResolvedTextStyleSpan(internal val typeface: Typeface, internal val sizePx: Float) :
    MetricAffectingSpan() {
    override fun updateMeasureState(textPaint: TextPaint) {
        textPaint.typeface = typeface
        textPaint.textSize = sizePx
    }

    override fun updateDrawState(textPaint: TextPaint) = updateMeasureState(textPaint)
}

internal class StaticLayoutAndroidProseLayoutEngine(
    private val breakStrategy: Int = VIEWER_BREAK_STRATEGY
) : AndroidProseLayoutEngine {
    companion object {
        const val VIEWER_BREAK_STRATEGY = Layout.BREAK_STRATEGY_HIGH_QUALITY
        const val EDITOR_BREAK_STRATEGY = Layout.BREAK_STRATEGY_SIMPLE
        const val MAX_TABLE_PREPARATION_WORKERS = 2
        private const val PHYSICAL_PIXEL_LAYOUT_SCALE = 1f
        private const val MINIMUM_CELL_CONTENT_WIDTH_PX = 1
        private const val BOUND_TABLE_GEOMETRY_TOLERANCE_PX = 1f
        private const val LINE_FEED = '\n'
    }
    internal var tablePreparationWorkerLimit = MAX_TABLE_PREPARATION_WORKERS
    internal var tableCellMeasurementEnabled = false
    internal var tableMeasurementViewportHeightPx = 0
    internal var tableCellLayoutObserverForTesting: ((Int, PreparedProseLayout) -> Unit)? = null

    private data class TablePreparationPlan(
        val indices: Set<Int> = emptySet(),
        val transientIndices: Set<Int> = emptySet(),
        val engines: List<StaticLayoutAndroidProseLayoutEngine> = emptyList(),
        val contexts: List<PreparedCellShapeBuildContext> = emptyList(),
        val prepare: List<TableCellPreparationWorker> = emptyList()
    )

    private fun tablePreparationPlan(
        document: ViewerDocument,
        table: com.apollohg.editor.tables.TableSurfaceSource,
        tableKey: String,
        theme: PreparedProseTheme,
        cellMode: Boolean,
        context: PreparedCellShapeBuildContext?,
        prepare: (
            List<Pair<com.apollohg.editor.tables.TableGridCell, Float>>,
            StaticLayoutAndroidProseLayoutEngine,
            PreparedCellShapeBuildContext?,
            Set<Int>,
            (com.apollohg.editor.tables.TableGridCell, Float, PreparedTableCellContent) -> Unit
        ) -> Unit
    ): TablePreparationPlan {
        val count =
            minOf(
                MAX_TABLE_PREPARATION_WORKERS,
                tablePreparationWorkerLimit.coerceAtLeast(1),
                (Runtime.getRuntime().availableProcessors() - 1).coerceAtLeast(1)
            )
        if (cellMode || theme.codeHighlighting != null ||
            reusableTableCell != null
        ) {
            return TablePreparationPlan()
        }
        val frequencies = table.cells.groupingBy { it.contentKey }.eachCount()
        val eligible = table.cells.filter { source ->
            (context == null || frequencies[source.contentKey] == 1) &&
                document.cellSupportsBackgroundPreparation(source, tableKey)
        }
        val transientIndices = if (table.cells.size >
            com.apollohg.editor.tables.TableCellLayoutStore.MAXIMUM_RESIDENT_LAYOUTS
        ) {
            eligible.filter {
                frequencies[it.contentKey] == 1
            }.mapTo(mutableSetOf()) { it.sourceIndex }
        } else {
            emptySet()
        }
        val indices = eligible.mapTo(mutableSetOf()) { it.sourceIndex }
        if (indices.isEmpty()) return TablePreparationPlan(transientIndices = transientIndices)
        val observerLock = Any()
        val engines = List(count) {
            StaticLayoutAndroidProseLayoutEngine(breakStrategy).also { worker ->
                worker.tablePreparationWorkerLimit = 1
                worker.tableCellPreparationObserver =
                    { index, contentKey ->
                        synchronized(observerLock) {
                            tableCellPreparationObserver?.invoke(index, contentKey)
                            Unit
                        }
                    }
                worker.tableCellLayoutObserverForTesting = { index, layout ->
                    synchronized(observerLock) {
                        tableCellLayoutObserverForTesting?.invoke(index, layout)
                        Unit
                    }
                }
            }
        }
        val contexts = List(count) { context?.fork() }
        return TablePreparationPlan(
            indices,
            transientIndices,
            engines,
            contexts.filterNotNull(),
            engines.mapIndexed {
                    index,
                    worker
                ->
                { cells, capture ->
                    prepare(cells, worker, contexts[index], transientIndices, capture)
                }
            }
        )
    }

    /** Test seam: drawing must never increment this prepared-layout counter. */
    private val staticLayoutCount = java.util.concurrent.atomic.AtomicInteger()
    internal val staticLayoutsBuilt: Int get() = staticLayoutCount.get()
    private val inlineNodeEdgeScanCount = java.util.concurrent.atomic.AtomicInteger()
    internal val inlineNodeEdgeScans: Int get() = inlineNodeEdgeScanCount.get()
    internal var tableCellPreparationObserver: ((Int, String) -> Unit)? = null
    internal var incrementalTableSurface: ((String) -> Pair<ViewerTableSurface, Set<Int>>?)? = null
    internal var tableIncrementalRelayoutObserver: (() -> Unit)? = null
    internal var tableGridConversionObserverForTesting: (() -> Unit)? = null
    internal var reusableTableCell: (
        (TableSurfaceCell, Int) -> com.apollohg.editor.tables.PreparedViewerTableCell?
    )? = null
    internal var reusableTableCellStore: com.apollohg.editor.tables.TableCellLayoutStore? = null

    override fun prepare(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean
    ): PreparedProseLayout = prepare(
        document,
        key,
        theme,
        widthPx,
        density,
        collapsesWhenEmpty,
        key.semanticGenerationIdentity
    )

    override fun prepare(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean,
        semanticGenerationIdentity: String
    ): PreparedProseLayout = prepare(
        document,
        key,
        theme,
        widthPx,
        density,
        collapsesWhenEmpty,
        semanticGenerationIdentity,
        null
    )

    override fun prepare(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean,
        semanticGenerationIdentity: String,
        cellShapeContext: PreparedCellShapeBuildContext?
    ): PreparedProseLayout = requireNotNull(
        preparation(
            document,
            key,
            theme,
            widthPx,
            density,
            collapsesWhenEmpty,
            semanticGenerationIdentity,
            false,
            cellShapeContext
        ).runToCompletion()
    )

    private fun preparation(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean,
        semanticGenerationIdentity: String,
        cellMode: Boolean,
        cellShapeContext: PreparedCellShapeBuildContext?
    ): Preparation = iterator {
        yield(
            PreparationStep.Complete(
                prepareLayout(
                    document,
                    key,
                    theme,
                    widthPx,
                    density,
                    collapsesWhenEmpty,
                    semanticGenerationIdentity,
                    cellMode,
                    cellShapeContext
                )
            )
        )
    }

    private suspend fun SequenceScope<PreparationStep>.prepareNestedCells(
        source: com.apollohg.editor.tables.TableSurfaceSource,
        record: () -> TableGridRecord,
        viewportWidth: Float,
        style: com.apollohg.editor.tables.TableStyle,
        excluded: Set<Int>,
        request: (com.apollohg.editor.tables.TableGridCell, Float) -> Preparation
    ): NestedCellLayouts {
        val nested = NestedCellLayouts()
        if (source.cells.none { cell ->
                cell.elements.any { it is uniffi.editor_core.FfiViewerElement.Table }
            }
        ) {
            return nested
        }
        com.apollohg.editor.tables.TableGridLayout(PHYSICAL_PIXEL_LAYOUT_SCALE)
            .measurementInputs(record(), viewportWidth, style)
            .forEach { (cell, pixels) ->
                if (cell.sourceIndex in excluded) return@forEach
                val width = pixels / PHYSICAL_PIXEL_LAYOUT_SCALE
                nested.put(cell, width, requireNotNull(await(request(cell, width))))
            }
        return nested
    }

    private suspend fun SequenceScope<PreparationStep>.prepareLayout(
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        collapsesWhenEmpty: Boolean,
        semanticGenerationIdentity: String,
        cellMode: Boolean,
        cellShapeContext: PreparedCellShapeBuildContext?
    ): PreparedProseLayout {
        val tableViewportHeight =
            key.tableMeasurementViewportHeightPx.takeIf { it > 0 }
                ?: tableMeasurementViewportHeightPx
        val reusableStore = if (cellMode) null else reusableTableCellStore
        val tableLayoutStore by lazy {
            reusableStore
                ?: com.apollohg.editor.tables.TableCellLayoutStore()
        }
        val warningSemanticGeneration = semanticGenerationIdentity
        if (widthPx <= 0 || !density.isFinite() ||
            density <= 0f
        ) {
            return PreparedProseLayout.error(key, 0, ProseViewerError.invalidWidth())
        }
        val visibleBlocks = if (collapsesWhenEmpty) {
            document.blocks.dropLast(
                document.trailingEmptyTextBlockCount.coerceAtMost(document.blocks.size)
            )
        } else {
            document.blocks
        }
        if (visibleBlocks.isEmpty() &&
            collapsesWhenEmpty
        ) {
            return PreparedProseLayout(
                key,
                widthPx,
                0,
                emptyList(),
                retainedBytes = document.retainedBytes
            )
        }
        val contentWidth = max(1, widthPx - theme.insetLeftPx - theme.insetRightPx)
        var cursorY = theme.insetTopPx
        var retained = document.retainedBytes + theme.retainedBytes
        var tableRetainedBytes = 0L
        val interactions = mutableListOf<PreparedProseInteraction>()
        val imageAttachments = mutableListOf<ViewerImageAttachment>()
        val viewerAtoms = mutableListOf<PreparedViewerAtom>()
        val highlightedCodeKeys = mutableSetOf<String>()
        val markers = mutableMapOf<Int, PreparedMarker>()
        visibleBlocks.forEach { block ->
            listItemAncestors(block).forEachIndexed { nestingDepth, ancestor ->
                if (markers[ancestor.identity] == null) {
                    markers[ancestor.identity] = markerFor(
                        ancestor.context,
                        nestingDepth,
                        theme.paintFor(block),
                        theme,
                        markerAncestors(block, nestingDepth)
                    )
                }
            }
        }
        val containerBounds = mutableMapOf<Int, Rect>()
        val sheet = theme.sourceTheme?.styleSheet
        val leafBoxes = visibleBlocks.mapIndexed { index, block ->
            val box =
                sheet?.box(block.nodeType, block.containers.map { it.nodeType })?.scaled(density)
                    ?: EditorBoxStyle()
            val parent = block.containers.lastOrNull()
            if (block.nodeType == "paragraph" && parent?.nodeType == "blockquote" &&
                parent.lastLeaf == index
            ) {
                box.copy(margin = box.margin.copy(bottom = 0f))
            } else {
                box
            }
        }
        var blocks = visibleBlocks.mapIndexed { index, block ->
            val nextAncestorIdentities = visibleBlocks.getOrNull(index + 1)
                ?.let(::listItemAncestors)
                ?.mapTo(mutableSetOf()) { it.identity }
                .orEmpty()
            val disappearingListItemIdentities = listItemAncestors(block)
                .filter { it.identity !in nextAncestorIdentities }
                .mapTo(mutableSetOf()) { it.identity }
            val containers = if (sheet == null) emptyList() else block.containers
            if (sheet != null && index > 0) {
                val previous = visibleBlocks[index - 1].containers
                var common = 0
                while (common < previous.size && common < containers.size &&
                    previous[common].identity == containers[common].identity
                ) {
                    common++
                }
                val bottom = (
                    previous.getOrNull(common)?.let {
                        sheet.box(
                            it.nodeType,
                            previous.take(common).map {
                                it.nodeType
                            }
                        ).scaled(density).margin.bottom
                    }
                        ?: leafBoxes[index - 1].margin.bottom
                    ).toInt()
                val top = (
                    containers.getOrNull(common)?.let {
                        sheet.box(
                            it.nodeType,
                            containers.take(common).map {
                                it.nodeType
                            }
                        ).scaled(density).margin.top
                    }
                        ?: leafBoxes[index].margin.top
                    ).toInt()
                cursorY += maxOf(0, bottom, top) + minOf(0, bottom, top) - bottom - top
            }
            var containerInset = EditorEdges()
            containers.forEach { ancestor ->
                val box = sheet!!.box(
                    ancestor.nodeType,
                    containers.takeWhile {
                        it.identity !=
                            ancestor.identity
                    }.map { it.nodeType }
                ).scaled(density)
                if (ancestor.firstLeaf == index) {
                    cursorY += box.margin.top.toInt()
                    containerBounds[ancestor.identity] =
                        Rect(
                            theme.insetLeftPx + containerInset.left.toInt() +
                                box.margin.left.toInt(),
                            cursorY,
                            widthPx - theme.insetRightPx - containerInset.right.toInt() -
                                box.margin.right.toInt(),
                            cursorY
                        )
                    cursorY += box.inset.top.toInt()
                }
                containerInset += box.outerInset.copy(top = 0f, bottom = 0f)
            }
            val box = leafBoxes[index]
            val outer = box.outerInset
            val leafTop = cursorY
            val leftInset = (containerInset.left + outer.left).toInt()
            val rightInset = (containerInset.right + outer.right).toInt()
            val blockTheme = if (sheet == null) {
                theme
            } else {
                theme.copy(
                    insetLeftPx = theme.insetLeftPx + leftInset,
                    listItemSpacingPx = 0,
                    listSpacingAfterPx = 0
                )
            }
            val blockContentWidth = max(1, contentWidth - leftInset - rightInset)
            val blockCursorY = cursorY + outer.top.toInt()
            if (block.tableKey != null) {
                val tableKey = requireNotNull(block.tableKey)
                val incremental = incrementalTableSurface?.invoke(
                    tableKey
                )?.takeIf { (surface, changed) ->
                    surface.identity == document.tablePresentationIdentity(tableKey) &&
                        (
                            block.frameRecord == null ||
                                (
                                    surface.sourceTable?.cells?.size ==
                                        block.frameRecord.cells.size &&
                                        changed.all { it in block.frameRecord.cells.indices }
                                    )
                            )
                }
                val frameRecord = block.frameRecord
                val previousSource = incremental?.first?.sourceTable
                val surfaceSource = if (frameRecord != null && previousSource != null) {
                    com.apollohg.editor.tables.TableSurfaceSource.from(
                        frameRecord,
                        previousSource,
                        incremental.second
                    )
                } else {
                    requireNotNull(block.tableSource())
                }
                val placement = listPlacement(
                    block,
                    markers,
                    blockTheme,
                    blockContentWidth,
                    disappearingListItemIdentities
                )
                val tableX = placement.textX
                val tableWidth = placement.availableWidth
                val childTheme = theme.copy(
                    insetTopPx = 0,
                    insetRightPx = 0,
                    insetBottomPx = 0,
                    insetLeftPx = 0
                )
                val shapeStyleDigest by lazy {
                    cellShapeStyleDigest(
                        childTheme,
                        key.nativeFontRevision,
                        key.fontEnvironmentRevision
                    )
                }
                fun cellBuild(
                    cell: com.apollohg.editor.tables.TableGridCell,
                    child: () -> ViewerDocument,
                    childKey: ProseLayoutKey,
                    engine: StaticLayoutAndroidProseLayoutEngine,
                    context: PreparedCellShapeBuildContext?
                ): Preparation = iterator {
                    engine.tableCellPreparationObserver?.invoke(cell.sourceIndex, cell.contentKey)
                    val prepared = await(
                        engine.preparation(
                            child(), childKey, childTheme, childKey.widthPx, density, false,
                            warningSemanticGeneration, true, context
                        )
                    )
                    engine.tableCellLayoutObserverForTesting?.invoke(
                        cell.sourceIndex,
                        requireNotNull(prepared)
                    )
                    yield(PreparationStep.Complete(prepared))
                }
                fun cellBuilder(
                    cell: com.apollohg.editor.tables.TableGridCell,
                    child: () -> ViewerDocument,
                    childKey: ProseLayoutKey,
                    engine: StaticLayoutAndroidProseLayoutEngine,
                    context: PreparedCellShapeBuildContext?
                ): () -> PreparedProseLayout = {
                    requireNotNull(
                        cellBuild(cell, child, childKey, engine, context).runToCompletion()
                    )
                }
                fun cellPreparation(
                    cell: com.apollohg.editor.tables.TableGridCell,
                    cellWidth: Float,
                    worker: StaticLayoutAndroidProseLayoutEngine? = null,
                    workerContext: PreparedCellShapeBuildContext? = null,
                    retainShape: Boolean = true
                ): Preparation = iterator {
                    val engine = worker ?: this@StaticLayoutAndroidProseLayoutEngine
                    val context = if (worker == null) cellShapeContext else workerContext
                    val source = surfaceSource.cells.getOrNull(cell.sourceIndex)
                    val childWidth = cellWidth.toInt().coerceAtLeast(MINIMUM_CELL_CONTENT_WIDTH_PX)
                    val child = source?.let { document.cellDocument(it, tableKey) }
                    if (child == null) {
                        yield(
                            PreparationStep.Complete(
                                PreparedProseLayout.error(
                                    key,
                                    cellWidth.toInt(),
                                    ProseViewerError.layout("Invalid table cell.")
                                )
                            )
                        )
                        return@iterator
                    }
                    val childKey = key.copy(semanticKey = child.semanticKey, widthPx = childWidth)
                    val build = { cellBuild(cell, { child }, childKey, engine, context) }
                    val prepared = if (context == null || theme.codeHighlighting != null) {
                        await(build())
                    } else {
                        val shapeKey =
                            cellShapeKey(
                                cell.contentKey,
                                child,
                                childWidth,
                                childTheme,
                                density,
                                shapeStyleDigest,
                                context
                            )
                        await(
                            context.resolution(shapeKey, build, retainShape) { shape ->
                                engine.cellShapeBinding(
                                    shape,
                                    child,
                                    childKey,
                                    childTheme,
                                    childWidth,
                                    density,
                                    warningSemanticGeneration,
                                    context
                                )
                            }
                        )
                    }
                    yield(
                        PreparationStep.Complete(
                            requireNotNull(prepared).copy(
                                cellPreparation = cellBuilder(cell, {
                                    child
                                }, childKey, this@StaticLayoutAndroidProseLayoutEngine, null)
                            )
                        )
                    )
                }
                fun prepareCell(
                    cell: com.apollohg.editor.tables.TableGridCell,
                    cellWidth: Float,
                    worker: StaticLayoutAndroidProseLayoutEngine? = null,
                    workerContext: PreparedCellShapeBuildContext? = null,
                    retainShape: Boolean = true
                ): PreparedProseLayout = requireNotNull(
                    cellPreparation(cell, cellWidth, worker, workerContext, retainShape)
                        .runToCompletion()
                )
                val record by lazy {
                    tableGridConversionObserverForTesting?.invoke()
                    TableGridRecord.from(surfaceSource, document.semanticKey).physical(density)
                }
                val tableStyle = theme.tableStyle.physical(density)
                val rtl = TableLayoutDirection.isRightToLeft(
                    surfaceSource.direction,
                    theme.tableDirection
                )
                val retainedSurface = incremental?.takeIf { (surface, _) ->
                    surface.hostViewportWidth == tableWidth.toFloat() &&
                        surface.style == tableStyle &&
                        surface.isRightToLeft == rtl
                }
                val preparedSurface = if (retainedSurface != null) {
                    val (previous, changed) = retainedSurface
                    val contents = changed.associateWith { index ->
                        val cell = com.apollohg.editor.tables.TableGridCell.from(
                            surfaceSource.cells[index]
                        )
                        val frame = requireNotNull(previous.frameOfCell(index))
                        prepareCell(
                            cell,
                            maxOf(
                                0f,
                                frame.width - 2f * (tableStyle.cellPadding + tableStyle.borderWidth)
                            )
                        )
                    }
                    tableIncrementalRelayoutObserver?.invoke()
                    previous.replacingCells(
                        contents,
                        { record },
                        surfaceSource,
                        document.tableAttributes,
                        reusePreparedGeometry = previous.displayScale == PHYSICAL_PIXEL_LAYOUT_SCALE
                    ) {
                            cell,
                            width
                        ->
                        prepareCell(cell, width)
                    }
                } else {
                    val measurePlain = deferredPlainCellMeasurer(childTheme.paragraph)
                    val workers =
                        tablePreparationPlan(
                            document,
                            surfaceSource,
                            tableKey,
                            theme,
                            cellMode,
                            cellShapeContext
                        ) {
                                inputs,
                                worker,
                                context,
                                transient,
                                capture
                            ->
                            inputs.chunked(
                                PlainTableCellMeasurer.MAXIMUM_BATCH_CELLS
                            ).forEach { batch ->
                                val pending = mutableListOf<Pair<Int, PlainTableCellMeasurement>>()
                                batch.forEachIndexed { index, (cell, width) ->
                                    if (tableCellMeasurementEnabled &&
                                        cell.sourceIndex in transient &&
                                        !cellMode && tableViewportHeight > 0 &&
                                        childTheme.supportsPlainCellMeasurement
                                    ) {
                                        val detached = surfaceSource.cells.getOrNull(
                                            cell.sourceIndex
                                        )?.let {
                                            PlainTableCellDocument.capture(document, it, tableKey)
                                        }
                                        val text = detached?.takeIf { it.textAlign == null }
                                            ?.text?.plainCellMeasurementText()
                                        if (text != null) {
                                            val childKey = key.copy(
                                                semanticKey = detached.semanticKey,
                                                widthPx = width.toInt().coerceAtLeast(
                                                    MINIMUM_CELL_CONTENT_WIDTH_PX
                                                )
                                            )
                                            val build =
                                                cellBuilder(
                                                    cell,
                                                    detached::materialize,
                                                    childKey,
                                                    this@StaticLayoutAndroidProseLayoutEngine,
                                                    null
                                                )
                                            capture(
                                                cell,
                                                width,
                                                PreparedTableCellContent.EstimatedPlain(
                                                    PendingPlainTableCellMeasurement(
                                                        PlainTableCellMeasurement(
                                                            childKey,
                                                            text,
                                                            build
                                                        ),
                                                        measurePlain
                                                    )
                                                )
                                            )
                                            return@forEachIndexed
                                        }
                                    }
                                    val child = if (tableCellMeasurementEnabled &&
                                        cell.sourceIndex in transient
                                    ) {
                                        surfaceSource.cells.getOrNull(cell.sourceIndex)?.let {
                                            document.cellDocument(it, tableKey)
                                        }
                                    } else {
                                        null
                                    }
                                    val text = child?.plainCellMeasurementText(childTheme)
                                    if (text == null) {
                                        capture(
                                            cell,
                                            width,
                                            PreparedTableCellContent.Full(
                                                prepareCell(
                                                    cell,
                                                    width,
                                                    worker,
                                                    context,
                                                    cell.sourceIndex !in transient
                                                )
                                            )
                                        )
                                    } else {
                                        val childWidth = width.toInt().coerceAtLeast(
                                            MINIMUM_CELL_CONTENT_WIDTH_PX
                                        )
                                        val childKey = key.copy(
                                            semanticKey = child.semanticKey,
                                            widthPx = childWidth
                                        )
                                        val build =
                                            cellBuilder(
                                                cell,
                                                { child },
                                                childKey,
                                                this@StaticLayoutAndroidProseLayoutEngine,
                                                null
                                            )
                                        if (!cellMode && tableViewportHeight > 0) {
                                            capture(
                                                cell,
                                                width,
                                                PreparedTableCellContent.EstimatedPlain(
                                                    PendingPlainTableCellMeasurement(
                                                        PlainTableCellMeasurement(
                                                            childKey,
                                                            text,
                                                            build
                                                        ),
                                                        measurePlain
                                                    )
                                                )
                                            )
                                        } else {
                                            val cached = context?.resolveCached(
                                                cellShapeKey(
                                                    cell.contentKey,
                                                    child,
                                                    childWidth,
                                                    childTheme,
                                                    density,
                                                    shapeStyleDigest,
                                                    context
                                                )
                                            ) { shape ->
                                                worker.cellShapeBinding(
                                                    shape,
                                                    child,
                                                    childKey,
                                                    childTheme,
                                                    childWidth,
                                                    density,
                                                    warningSemanticGeneration,
                                                    context
                                                ).runToCompletion()
                                            }
                                            if (cached !=
                                                null
                                            ) {
                                                capture(
                                                    cell,
                                                    width,
                                                    PreparedTableCellContent.Full(
                                                        cached.copy(cellPreparation = build)
                                                    )
                                                )
                                            } else {
                                                pending +=
                                                    index to
                                                    PlainTableCellMeasurement(childKey, text, build)
                                            }
                                        }
                                    }
                                }
                                val measured = PlainTableCellMeasurer.measure(
                                    pending.map {
                                        it.second
                                    }
                                ) { text, width ->
                                    worker.staticLayout(
                                        text,
                                        childTheme.paragraph,
                                        width,
                                        usePlainText = true
                                    )
                                }
                                pending.zip(measured).forEach { (pendingCell, content) ->
                                    val (cell, width) = batch[pendingCell.first]
                                    capture(cell, width, content)
                                }
                            }
                        }
                    val reuseCell: (
                        (
                            com.apollohg.editor.tables.TableGridCell,
                            Float
                        ) -> com.apollohg.editor.tables.PreparedViewerTableCell?
                    )? = if (cellMode) {
                        null
                    } else {
                        reusableTableCell?.let { reuse ->
                            { cell, width ->
                                surfaceSource.cells.getOrNull(cell.sourceIndex)?.let {
                                    reuse(
                                        it,
                                        width.toInt().coerceAtLeast(MINIMUM_CELL_CONTENT_WIDTH_PX)
                                    )
                                }
                            }
                        }
                    }
                    val nestedCells = if (reuseCell == null) {
                        prepareNestedCells(
                            surfaceSource,
                            { record },
                            tableWidth.toFloat(),
                            tableStyle,
                            workers.indices
                        ) { cell, width ->
                            cellPreparation(
                                cell,
                                width,
                                retainShape = cell.sourceIndex !in workers.transientIndices
                            )
                        }
                    } else {
                        NestedCellLayouts()
                    }
                    try {
                        ViewerTableSurface(
                            document.tablePresentationIdentity(
                                tableKey
                            ),
                            record, tableWidth.toFloat(),
                            tableStyle,
                            rtl,
                            displayScale =
                            PHYSICAL_PIXEL_LAYOUT_SCALE,
                            sourceTable =
                            surfaceSource,

                            editorTableId = tableKey, sourceAttributes = document.tableAttributes,
                            layoutStore = tableLayoutStore,
                            reuseCell = reuseCell,
                            prepareCellWorkers = workers.prepare,
                            parallelCellIndices = workers.indices,
                            transientCellIndices = workers.transientIndices
                        ) { cell, width ->
                            nestedCells.take(cell, width) ?: prepareCell(
                                cell,
                                width,
                                retainShape =
                                    cell.sourceIndex !in workers.transientIndices
                            )
                        }
                    } finally {
                        workers.contexts.forEach { it.close() }
                        staticLayoutCount.addAndGet(workers.engines.sumOf { it.staticLayoutsBuilt })
                        inlineNodeEdgeScanCount.addAndGet(
                            workers.engines.sumOf { it.inlineNodeEdgeScans }
                        )
                    }
                }
                val surface = if (!cellMode && tableViewportHeight > 0) {
                    preparedSurface.measuringViewport(
                        -blockCursorY.toFloat(),
                        (
                            tableViewportHeight -
                                blockCursorY
                            ).toFloat()
                    )
                } else {
                    preparedSurface
                }
                if (surface.preparationError !=
                    null
                ) {
                    return PreparedProseLayout.error(key, widthPx, surface.preparationError!!)
                }
                val tableBounds = Rect(
                    tableX,
                    blockCursorY,
                    tableX + surface.layout.contentWidth.toInt(),
                    blockCursorY + surface.layout.contentHeight.toInt()
                )
                val fragments = placement.firstMarkers.map { (ancestor, marker) ->
                    markerFragment(
                        marker,
                        placement.markerAnchors.getValue(ancestor.identity),
                        tableBounds.top,
                        tableBounds.bottom,
                        placement.ancestorGutters.getValue(ancestor.identity),
                        blockTheme.listMarkerColor
                    )
                }
                val tableBlockBounds = fragments.fold(Rect(tableBounds)) { bounds, fragment ->
                    bounds.apply { union(fragment.bounds) }
                }
                cursorY = tableBounds.bottom + placement.itemSpacing + outer.bottom.toInt()
                containers.asReversed().forEach { ancestor ->
                    if (ancestor.lastLeaf == index) {
                        val ancestorBox = sheet!!.box(
                            ancestor.nodeType,
                            containers.takeWhile {
                                it.identity != ancestor.identity
                            }.map { it.nodeType }
                        ).scaled(density)
                        cursorY += ancestorBox.inset.bottom.toInt()
                        containerBounds[ancestor.identity]?.bottom = cursorY
                        cursorY += ancestorBox.margin.bottom.toInt()
                    }
                }
                val tableBlock = PreparedProseBlock(
                    fragments,
                    tableBlockBounds,
                    tableSurface = surface,
                    tableBounds = Rect(tableBounds)
                )
                val surfaceRetainedBytes = surface.retainedBytes
                retained += tableBlock.nonTableRetainedBytes + surfaceRetainedBytes
                tableRetainedBytes += surfaceRetainedBytes
                return@mapIndexed tableBlock
            }
            var prepared = prepareBlock(
                block,
                imageAttachments.size,
                markers,
                blockTheme,
                blockContentWidth,
                blockCursorY,
                disappearingListItemIdentities,
                warningSemanticGeneration
            )
            if (sheet != null) {
                val end = prepared.nextY + outer.bottom.toInt()
                val bounds = Rect(
                    theme.insetLeftPx + containerInset.left.toInt() + box.margin.left.toInt(),
                    leafTop + box.margin.top.toInt(),
                    widthPx - theme.insetRightPx - containerInset.right.toInt() -
                        box.margin.right.toInt(),
                    end - box.margin.bottom.toInt()
                )
                prepared.attachment?.let { attachment ->
                    bounds.left = attachment.bounds.left - box.inset.left.toInt()
                    bounds.right = attachment.bounds.right + box.inset.right.toInt()
                }
                val decoration =
                    PreparedProseFragment(PreparedProseFragmentKind.BACKGROUND, bounds, box = box)
                val seed = Rect(
                    theme.insetLeftPx,
                    leafTop,
                    widthPx - theme.insetRightPx,
                    end
                ).apply {
                    union(bounds)
                    prepared.block.fragments.forEach { union(it.bounds) }
                }
                prepared =
                    prepared.copy(
                        block = PreparedProseBlock(
                            listOf(decoration) + prepared.block.fragments,
                            seed,
                            imageAttachment = prepared.block.imageAttachment,
                            tableSurface = prepared.block.tableSurface,
                            tableBounds = prepared.block.tableBounds
                        ),
                        nextY = end
                    )
            }
            cursorY = prepared.nextY
            containers.asReversed().forEach { ancestor ->
                if (ancestor.lastLeaf == index) {
                    val box = sheet!!.box(
                        ancestor.nodeType,
                        containers.takeWhile {
                            it.identity !=
                                ancestor.identity
                        }.map { it.nodeType }
                    ).scaled(density)
                    cursorY += box.inset.bottom.toInt()
                    containerBounds[ancestor.identity]?.bottom = cursorY
                    cursorY += box.margin.bottom.toInt()
                }
            }
            retained += prepared.block.retainedBytes + prepared.extraBytes
            interactions += prepared.interactions.map { it.copy(sourceBlockIndex = index) }
            prepared.highlightedCodeKey?.let(highlightedCodeKeys::add)
            prepared.attachment?.let(imageAttachments::add)
            prepared.viewerAtom?.let {
                viewerAtoms += it
                retained += it.retainedBytes
            }
            prepared.block
        }
        if (sheet != null) {
            blocks = blocks.mapIndexed { index, prepared ->
                val decorations = visibleBlocks[index].containers.mapNotNull { ancestor ->
                    val bounds = containerBounds[ancestor.identity] ?: return@mapNotNull null
                    val clip = Rect(
                        bounds.left,
                        if (ancestor.firstLeaf ==
                            index
                        ) {
                            bounds.top
                        } else {
                            prepared.bounds.top
                        },
                        bounds.right,
                        if (ancestor.lastLeaf ==
                            index
                        ) {
                            bounds.bottom
                        } else {
                            prepared.bounds.bottom
                        }
                    )
                    PreparedProseFragment(
                        PreparedProseFragmentKind.BACKGROUND,
                        clip,
                        box = sheet.box(
                            ancestor.nodeType,
                            visibleBlocks[index].containers.takeWhile {
                                it.identity !=
                                    ancestor.identity
                            }.map { it.nodeType }
                        ).scaled(density),
                        decorationBounds = bounds
                    )
                }
                prepared.copy(
                    fragments = decorations + prepared.fragments,
                    bounds = Rect(prepared.bounds).apply {
                        decorations.forEach { union(it.bounds) }
                    }
                )
            }
        }
        val height = max(
            0,
            (
                if (sheet !=
                    null
                ) {
                    max(cursorY, blocks.maxOfOrNull { it.bounds.bottom } ?: 0)
                } else {
                    blocks.maxOfOrNull { it.bounds.bottom }
                        ?: cursorY
                }
                ) +
                theme.insetBottomPx
        )
        interactions.sortWith(
            compareBy<PreparedProseInteraction> {
                it.rects.firstOrNull()?.top
                    ?: Int.MAX_VALUE
            }.thenBy { it.rects.firstOrNull()?.left ?: Int.MAX_VALUE }
        )
        val nodes = interactions.mapIndexed { index, interaction ->
            interaction.accessibilityNode(index)
        }
        retained += interactions.sumOf { it.retainedBytes } + nodes.sumOf { it.retainedBytes }
        val highlightBlocks = if (theme.codeHighlighting ==
            null
        ) {
            emptyList()
        } else {
            visibleBlocks.mapIndexedNotNull { index, block ->
                if (block.nodeType !=
                    "codeBlock"
                ) {
                    null
                } else {
                    com.apollohg.editor.CodeHighlightBlock(index, codeText(block), block.language)
                }
            }
        }
        val rootHighlightBlocks = if (cellMode || theme.codeHighlighting == null) {
            highlightBlocks
        } else {
            promotedCodeHighlightBlocks(blocks, highlightBlocks)
        }
        val rootHighlightedCodeKeys = if (cellMode) {
            highlightedCodeKeys.toSet()
        } else {
            buildSet {
                addAll(highlightedCodeKeys)
                blocks.forEach { block ->
                    block.tableSurface?.takeIf { it.mayHaveHighlightedCodeKeys }?.cells?.forEach {
                        if (it.highlightedCodeKeys.isNotEmpty()) addAll(it.highlightedCodeKeys)
                    }
                }
            }
        }
        retained += rootHighlightBlocks.sumOf { 64L + it.text.length * 2L }
        val rootAttachments = if (cellMode) {
            imageAttachments
        } else {
            val direct = imageAttachments.associateBy { it.id }
            val flattened = mutableListOf<ViewerImageAttachment>()
            val emitted = mutableSetOf<String>()
            blocks.forEach { block ->
                block.imageAttachment?.let { direct[it.id] }?.let { attachment ->
                    if (emitted.add(attachment.id)) flattened += attachment
                }
                block.tableSurface?.let { surface ->
                    surface.parentImageAttachments(
                        flattened.size,
                        block.tableBounds ?: block.bounds
                    ).forEach { attachment ->
                        if (emitted.add(attachment.id)) flattened += attachment
                    }
                }
            }
            imageAttachments.forEach { attachment ->
                if (emitted.add(attachment.id)) {
                    flattened +=
                        attachment
                }
            }
            if (flattened.size > ViewerImageAttachment.MAXIMUM_ADMITTED_ATTACHMENTS) {
                return PreparedProseLayout.error(
                    key,
                    widthPx,
                    ProseViewerError.layout(
                        "The document exceeds the maximum admitted image attachment count."
                    )
                )
            }
            flattened.mapIndexed { index, attachment -> attachment.copy(ordinal = index) }
        }
        retained += if (cellMode) 0 else rootAttachments.size * 96L
        // Mounted image-publication sidecars are runtime surface ownership,
        // not immutable artifact/cache ownership; account them at the host.
        return PreparedProseLayout(
            key,
            widthPx,
            height,
            blocks,
            interactions,
            nodes,
            rootAttachments,
            retained,
            viewerAtoms = viewerAtoms,
            contentBox = if (cellMode) {
                null
            } else {
                sheet?.box(
                    "content"
                )?.scaled(
                    density
                )
            },
            codeHighlighting = theme.codeHighlighting,
            codeHighlightBlocks = rootHighlightBlocks,
            highlightedCodeKeys = rootHighlightedCodeKeys,
            tableRetainedBytesAtPreparation = tableRetainedBytes
        )
    }

    private fun cellShapeBinding(
        shape: PreparedCellShape,
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        warningSemanticGeneration: String,
        context: PreparedCellShapeBuildContext
    ): Preparation = iterator {
        yield(
            PreparationStep.Complete(
                bindCellShape(
                    shape,
                    document,
                    key,
                    theme,
                    widthPx,
                    density,
                    warningSemanticGeneration,
                    context
                )
            )
        )
    }

    /** Rebinds only source-qualified metadata; all local StaticLayouts stay in the shape. */
    private suspend fun SequenceScope<PreparationStep>.bindCellShape(
        shape: PreparedCellShape,
        document: ViewerDocument,
        key: ProseLayoutKey,
        theme: PreparedProseTheme,
        widthPx: Int,
        density: Float,
        warningSemanticGeneration: String,
        context: PreparedCellShapeBuildContext
    ): PreparedProseLayout? {
        val local = shape.localLayout
        if (local.blocks.size != document.blocks.size || local.error != null) return null
        val boundBlocks = mutableListOf<PreparedProseBlock>()
        val boundInteractions = mutableListOf<PreparedProseInteraction>()
        val boundAtoms = mutableListOf<PreparedViewerAtom>()
        document.blocks.forEachIndexed { index, current ->
            replayInlineFontDiagnostics(current, theme, warningSemanticGeneration)
            val localBlock = local.blocks[index]
            val sourceAtoms = if (current.isBlockAtom) {
                emptyList()
            } else {
                current.inlines.filterIsInstance<ViewerInline.Atom>().filterNot {
                    it.nodeType == "hardBreak" || it.nodeType == "hard_break"
                }
            }
            var atomIndex = 0
            val fragments = localBlock.fragments.map { fragment ->
                if (fragment.kind != PreparedProseFragmentKind.ATOM) return@map fragment
                val atom = sourceAtoms.getOrNull(atomIndex++) ?: return null
                if (atom.nodeType != fragment.atomNodeType) return null
                fragment.copy(
                    atomDocPos = atom.docPos,
                    atomAttrsJson = atom.attrsJson,
                    label = atom.label.ifEmpty { " " }
                )
            }
            if (atomIndex != sourceAtoms.size) return null
            val tableSurface = current.tableKey?.let { tableKey ->
                val tableBounds = localBlock.tableBounds ?: return null
                val surfaceSource = requireNotNull(current.tableSource())
                val childTheme = theme.copy(
                    insetTopPx = 0,
                    insetRightPx = 0,
                    insetBottomPx = 0,
                    insetLeftPx = 0
                )
                val shapeStyleDigest by lazy {
                    cellShapeStyleDigest(
                        childTheme,
                        key.nativeFontRevision,
                        key.fontEnvironmentRevision
                    )
                }
                fun boundCell(
                    cell: com.apollohg.editor.tables.TableGridCell,
                    cellWidth: Float
                ): Preparation = iterator {
                    val source = surfaceSource.cells.getOrNull(cell.sourceIndex)
                    if (source == null) {
                        yield(
                            PreparationStep.Complete(
                                PreparedProseLayout.error(
                                    key,
                                    cellWidth.toInt(),
                                    ProseViewerError.layout("Invalid table cell.")
                                )
                            )
                        )
                        return@iterator
                    }
                    val child = document.cellDocument(source, tableKey)
                    val childWidth = cellWidth.toInt().coerceAtLeast(MINIMUM_CELL_CONTENT_WIDTH_PX)
                    val childKey = key.copy(semanticKey = child.semanticKey, widthPx = childWidth)
                    val childShapeKey =
                        cellShapeKey(
                            cell.contentKey,
                            child,
                            childWidth,
                            childTheme,
                            density,
                            shapeStyleDigest,
                            context
                        )
                    val build = {
                        iterator {
                            tableCellPreparationObserver?.invoke(cell.sourceIndex, cell.contentKey)
                            val prepared = await(
                                preparation(
                                    child, childKey, childTheme, childWidth, density, false,
                                    warningSemanticGeneration, true, context
                                )
                            )
                            yield(PreparationStep.Complete(prepared))
                        }
                    }
                    val prepared = await(
                        context.resolution(childShapeKey, build) { nestedShape ->
                            cellShapeBinding(
                                nestedShape,
                                child,
                                childKey,
                                childTheme,
                                childWidth,
                                density,
                                warningSemanticGeneration,
                                context
                            )
                        }
                    )
                    yield(PreparationStep.Complete(prepared))
                }
                val record = TableGridRecord.from(surfaceSource, document.semanticKey)
                    .physical(density)
                val tableStyle = theme.tableStyle.physical(density)
                val nestedCells = prepareNestedCells(
                    surfaceSource,
                    { record },
                    tableBounds.width().toFloat(),
                    tableStyle,
                    emptySet(),
                    ::boundCell
                )
                val surface = ViewerTableSurface(
                    document.tablePresentationIdentity(tableKey),
                    record,
                    tableBounds.width().toFloat(),
                    tableStyle,
                    TableLayoutDirection.isRightToLeft(
                        surfaceSource.direction,
                        theme.tableDirection
                    ),
                    displayScale = PHYSICAL_PIXEL_LAYOUT_SCALE,
                    sourceTable = surfaceSource,
                    editorTableId = tableKey,
                    sourceAttributes = document.tableAttributes
                ) { cell, cellWidth ->
                    nestedCells.take(cell, cellWidth)
                        ?: requireNotNull(boundCell(cell, cellWidth).runToCompletion())
                }
                if (kotlin.math.abs(surface.layout.contentWidth - tableBounds.width()) >
                    BOUND_TABLE_GEOMETRY_TOLERANCE_PX ||
                    kotlin.math.abs(surface.layout.contentHeight - tableBounds.height()) >
                    BOUND_TABLE_GEOMETRY_TOLERANCE_PX
                ) {
                    return null
                }
                surface
            }
            if ((current.tableKey == null) != (localBlock.tableBounds == null)) return null
            val attachment = ViewerImageAttachment.sourceAndDeclaredSize(
                current
            )?.let { (id, source, declared) ->
                localBlock.imageAttachment?.copy(id = id, source = source, declaredSize = declared)
                    ?: return null
            }
            if ((attachment == null) != (localBlock.imageAttachment == null)) return null
            boundBlocks += localBlock.copy(
                fragments = fragments,
                imageAttachment = attachment,
                tableSurface = tableSurface
            )
            val currentInteractions = currentSemanticBindings(current)
            val localInteractions = local.interactions.filter { it.sourceBlockIndex == index }
            if (localInteractions.size != currentInteractions.size) return null
            localInteractions.zip(currentInteractions).forEach { (prepared, currentInteraction) ->
                if (prepared.kind != currentInteraction.kind ||
                    prepared.href != currentInteraction.href ||
                    prepared.visibleText != currentInteraction.visibleText ||
                    prepared.nodeType != currentInteraction.nodeType
                ) {
                    return null
                }
                boundInteractions += prepared.copy(
                    docPos = currentInteraction.docPos,
                    label = currentInteraction.label,
                    attrsJson = currentInteraction.attrsJson,
                    sourceBlockIndex = index
                )
            }
            val custom = (current.inlines.singleOrNull() as? ViewerInline.Atom)?.takeIf {
                current.isBlockAtom && theme.viewerAtoms?.nodeTypes?.contains(it.nodeType) == true
            }
            if (custom != null) {
                val localAtom = local.viewerAtoms.getOrNull(boundAtoms.size) ?: return null
                if (localAtom.nodeType != custom.nodeType) return null
                boundAtoms += localAtom.copy(docPos = custom.docPos, attrsJson = custom.attrsJson)
            }
        }
        if (boundAtoms.size != local.viewerAtoms.size) return null
        boundInteractions.sortWith(
            compareBy<PreparedProseInteraction> {
                it.rects.firstOrNull()?.top ?: Int.MAX_VALUE
            }.thenBy { it.rects.firstOrNull()?.left ?: Int.MAX_VALUE }
        )
        val attachments = boundBlocks.mapNotNull {
            it.imageAttachment
        }.mapIndexed { ordinal, attachment ->
            attachment.copy(ordinal = ordinal)
        }
        val nodes = boundInteractions.mapIndexed { index, interaction ->
            interaction.accessibilityNode(index)
        }
        val boundTableBytes = boundBlocks.sumOf { it.tableSurface?.retainedBytes ?: 0L }
        return local.copy(
            key = key,
            widthPx = widthPx,
            blocks = boundBlocks,
            interactions = boundInteractions,
            accessibilityNodes = nodes,
            imageAttachments = attachments,
            viewerAtoms = boundAtoms,
            retainedBytes = local.ownRetainedBytes + boundTableBytes,
            cellShape = null,
            tableRetainedBytesAtPreparation = boundTableBytes
        )
    }

    private fun currentSemanticBindings(block: ViewerBlock): List<PreparedProseInteraction> {
        val result = mutableListOf<PreparedProseInteraction>()
        var openInlineNodeIndex: Int? = null
        val inlineNodeText = StringBuilder()
        var inlineNodeEdgePassed = false
        block.inlines.forEach { inline ->
            when (inline) {
                is ViewerInline.InlineNodeStart -> {
                    inlineNodeEdgePassed = true
                    openInlineNodeIndex = result.size
                    inlineNodeText.clear()
                    result += PreparedProseInteraction(
                        PreparedProseInteraction.Kind.INLINE_NODE,
                        emptyList(),
                        null,
                        "",
                        inline.docPos,
                        "",
                        inline.attrsJson,
                        nodeType = inline.nodeType
                    )
                }

                is ViewerInline.InlineNodeEnd -> {
                    inlineNodeEdgePassed = true
                    openInlineNodeIndex?.let { index ->
                        val text = inlineNodeText.toString()
                        result[index] = result[index].copy(visibleText = text, label = text)
                    }
                    openInlineNodeIndex = null
                }

                is ViewerInline.Text -> {
                    if (openInlineNodeIndex != null) inlineNodeText.append(inline.text)
                    val continuesLink = !inlineNodeEdgePassed
                    inlineNodeEdgePassed = false
                    href(inline.marks)?.let { href ->
                        val previous = result.lastOrNull()
                        if (continuesLink &&
                            previous?.kind == PreparedProseInteraction.Kind.LINK &&
                            previous.href == href
                        ) {
                            result[result.lastIndex] =
                                previous.copy(
                                    visibleText = previous.visibleText + inline.text,
                                    label =
                                        previous.label + inline.text
                                )
                        } else {
                            result += PreparedProseInteraction(
                                PreparedProseInteraction.Kind.LINK,
                                emptyList(),
                                href,
                                inline.text,
                                null,
                                inline.text,
                                null
                            )
                        }
                    }
                }

                is ViewerInline.Atom -> {
                    if (openInlineNodeIndex != null &&
                        EditorNodeTypes.isHardBreak(inline.nodeType)
                    ) {
                        inlineNodeText.append(LINE_FEED)
                    }
                    if (inline.nodeType == "mention") {
                        result += PreparedProseInteraction(
                            PreparedProseInteraction.Kind.MENTION,
                            emptyList(),
                            null,
                            inline.label,
                            inline.docPos,
                            inline.label,
                            inline.attrsJson
                        )
                    }
                }
            }
        }
        return result
    }

    private fun replayInlineFontDiagnostics(
        block: ViewerBlock,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String
    ) {
        val base = theme.paintFor(block)
        val ancestors = block.containers.map { it.nodeType } + block.nodeType
        block.inlines.filterIsInstance<ViewerInline.Text>().forEach { inline ->
            markSpans(inline.marks, base, theme, warningSemanticGeneration, ancestors)
        }
    }

    private data class BlockResult(
        val block: PreparedProseBlock,
        val interactions: List<PreparedProseInteraction>,
        val attachment: ViewerImageAttachment? = null,
        val nextY: Int,
        val extraBytes: Long,
        val viewerAtom: PreparedViewerAtom? = null,
        val highlightedCodeKey: String? = null
    )

    private data class ListPlacement(
        val textX: Int,
        val availableWidth: Int,
        val listInset: Int,
        val quoteInset: Int,
        val codeInset: Int,
        val itemSpacing: Int,
        val firstMarkers: List<Pair<ViewerListItemAncestor, PreparedMarker>>,
        val ancestorGutters: Map<Int, Int>,
        val markerAnchors: Map<Int, Int>
    )

    private fun prepareBlock(
        block: ViewerBlock,
        attachmentOrdinal: Int,
        measuredMarkers: Map<Int, PreparedMarker>,
        theme: PreparedProseTheme,
        contentWidth: Int,
        cursorY: Int,
        disappearingListItemIdentities: Set<Int>,
        warningSemanticGeneration: String
    ): BlockResult {
        val paint = theme.paintFor(block)
        val placement = listPlacement(
            block,
            measuredMarkers,
            theme,
            contentWidth,
            disappearingListItemIdentities
        )
        val firstMarkers = placement.firstMarkers
        val ancestorGutters = placement.ancestorGutters
        val listInset = placement.listInset
        val quoteInset = placement.quoteInset
        val codeInset = placement.codeInset
        val textX = placement.textX
        val itemSpacing = placement.itemSpacing
        val customAtom = (block.inlines.singleOrNull() as? ViewerInline.Atom)?.takeIf {
            block.isBlockAtom && theme.viewerAtoms?.nodeTypes?.contains(it.nodeType) == true
        }
        if (customAtom != null) {
            val atomWidth = max(1, contentWidth - listInset - quoteInset - codeInset * 2)
            val atomHeight = requireNotNull(
                theme.viewerAtoms
            ).heightPx(customAtom, atomWidth, theme.density)
            val bounds = Rect(textX, cursorY, textX + atomWidth, cursorY + atomHeight)
            val fragments = mutableListOf<PreparedProseFragment>()
            if (block.inBlockquote &&
                theme.sourceTheme?.styleSheet == null
            ) {
                fragments +=
                    PreparedProseFragment(
                        PreparedProseFragmentKind.BORDER,
                        Rect(
                            theme.insetLeftPx,
                            cursorY,
                            theme.insetLeftPx + theme.quoteBorderWidthPx,
                            bounds.bottom
                        ),
                        color = theme.quoteBorderColor
                    )
            }
            firstMarkers.forEach { (ancestor, marker) ->
                fragments +=
                    markerFragment(
                        marker,
                        placement.markerAnchors.getValue(ancestor.identity),
                        cursorY,
                        bounds.bottom,
                        ancestorGutters.getValue(ancestor.identity),
                        theme.listMarkerColor
                    )
            }
            return finishBlock(
                fragments,
                emptyList(),
                Rect(
                    theme.insetLeftPx,
                    cursorY,
                    theme.insetLeftPx + contentWidth,
                    bounds.bottom
                ),
                bounds.bottom,
                itemSpacing
            ).copy(
                viewerAtom = PreparedViewerAtom(
                    customAtom.nodeType,
                    customAtom.docPos,
                    customAtom.attrsJson,
                    bounds
                )
            )
        }
        if (block.nodeType == "image") {
            val source = ViewerImageAttachment.sourceAndDeclaredSize(block)
            if (source != null) {
                val availableImageWidth = max(1, contentWidth - listInset - quoteInset)
                val imageWidth = if (theme.sourceTheme?.styleSheet != null &&
                    source.third != null
                ) {
                    minOf(
                        availableImageWidth,
                        (
                            source.third!!.first *
                                theme.density
                            ).toInt().coerceAtLeast(1)
                    )
                } else {
                    availableImageWidth
                }
                val resolved = source.third ?: ViewerImageIntrinsicStore.shared.size(source.first)
                val imageHeight =
                    resolved?.let { imageWidth * it.second / max(1, it.first) }
                        ?: max(44, minOf(240, (imageWidth * .56f).toInt()))
                val bounds = Rect(textX, cursorY, textX + imageWidth, cursorY + imageHeight)
                val attachment =
                    ViewerImageAttachment(
                        source.first,
                        source.second,
                        bounds,
                        source.third,
                        attachmentOrdinal
                    )
                return BlockResult(
                    PreparedProseBlock(
                        listOf(
                            PreparedProseFragment(
                                PreparedProseFragmentKind.IMAGE,
                                bounds,
                                color =
                                    theme.sourceTheme?.styleSheet?.box(
                                        "image",
                                        block.containers.map {
                                            it.nodeType
                                        }
                                    )?.backgroundColor
                                        ?: 0xFFF2F2F7.toInt(),
                                box = theme.sourceTheme?.styleSheet?.box(
                                    "image",
                                    block.containers.map { it.nodeType }
                                )?.scaled(theme.density)?.let {
                                    it.copy(
                                        border = EditorEdges(),
                                        padding = EditorEdges(),
                                        corners = com.apollohg.editor.EditorBoxDrawing.innerCorners(
                                            it
                                        )
                                    )
                                },
                                resizeMode =
                                    theme.sourceTheme?.styleSheet?.resolveElement(
                                        "image",
                                        block.containers.map {
                                            it.nodeType
                                        }
                                    )?.resizeMode
                                        ?: "contain"
                            )
                        ),
                        bounds,
                        imageAttachment = attachment
                    ),
                    emptyList(),
                    attachment,
                    bounds.bottom + itemSpacing,
                    192
                )
            }
        }
        if (block.nodeType == "horizontalRule" || block.nodeType == "horizontal_rule") {
            val sheet = theme.sourceTheme?.styleSheet
            val ancestors = block.containers.map { it.nodeType }
            val ruleStyle = sheet?.resolveElement("horizontalRule", ancestors)
            val thickness = if (
                sheet?.hasMatchingRuleProperty("horizontalRule", ancestors, "height") == true
            ) {
                ruleStyle?.height?.times(theme.density)?.toInt() ?: theme.ruleThicknessPx
            } else {
                theme.ruleThicknessPx
            }
            val ruleTop = cursorY + theme.ruleMarginPx
            val ruleLeft = theme.insetLeftPx + listInset + quoteInset
            val ruleRight = max(
                ruleLeft + 1,
                theme.insetLeftPx + contentWidth - listInset - quoteInset
            )
            val rule = Rect(ruleLeft, ruleTop, ruleRight, ruleTop + thickness)
            val fragments =
                mutableListOf(
                    PreparedProseFragment(
                        PreparedProseFragmentKind.RULE,
                        rule,
                        color =
                            ruleStyle?.box?.backgroundColor ?: ruleStyle?.text?.color
                                ?: theme.ruleColor,
                        strokeWidth = thickness.toFloat()
                    )
                )
            val end = rule.bottom + theme.ruleMarginPx
            if (block.inBlockquote &&
                theme.sourceTheme?.styleSheet == null
            ) {
                fragments +=
                    PreparedProseFragment(
                        PreparedProseFragmentKind.BORDER,
                        Rect(
                            theme.insetLeftPx,
                            cursorY,
                            theme.insetLeftPx + theme.quoteBorderWidthPx,
                            end
                        ),
                        color = theme.quoteBorderColor
                    )
            }
            firstMarkers.forEach { (ancestor, marker) ->
                fragments +=
                    markerFragment(
                        marker,
                        placement.markerAnchors.getValue(ancestor.identity),
                        cursorY,
                        end,
                        ancestorGutters.getValue(ancestor.identity),
                        theme.listMarkerColor
                    )
            }
            return finishBlock(
                fragments,
                emptyList(),
                Rect(
                    theme.insetLeftPx,
                    cursorY,
                    theme.insetLeftPx + contentWidth,
                    end
                ),
                end,
                itemSpacing
            )
        }

        val availableWidth = placement.availableWidth
        val plainTextLayout = block.nodeType == "paragraph" &&
            theme.sourceTheme?.styleSheet == null && paint.canUsePlainTextLayout
        val attributed = attributed(
            block.inlines,
            paint,
            theme,
            warningSemanticGeneration,
            block.containers.map { it.nodeType } + block.nodeType,
            omitUnmarkedSpans = plainTextLayout
        )
        var highlightedCodeKey: String? = null
        if (block.nodeType == "codeBlock") {
            theme.codeHighlighting?.let { config ->
                val code = com.apollohg.editor.CodeHighlightBlock(
                    0,
                    codeText(block),
                    block.language
                )
                ViewerCodeHighlightCache.get(config, code)?.let { ranges ->
                    highlightedCodeKey = ViewerCodeHighlightCache.key(config, code)
                    ranges.forEach { range ->
                        if (range.start >= 0 &&
                            range.start + range.length <= attributed.text.length
                        ) {
                            attributed.text.setSpan(
                                com.apollohg.editor.EditorCodeHighlightSpan(range),
                                range.start,
                                range.start + range.length,
                                Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                            )
                        }
                    }
                }
            }
        }
        val layout = staticLayout(
            attributed.text,
            paint,
            availableWidth,
            usePlainText = plainTextLayout,
            holdsInlineNodes = attributed.holdsInlineNodes
        )
        val codeTopInset = if (block.nodeType == "codeBlock") theme.codePaddingVerticalPx else 0
        val firstLineHeight = layout.getLineBottom(0) - layout.getLineTop(0)
        val markerTopProtection = firstMarkers.maxOfOrNull { (_, marker) ->
            max(0, ceil((marker.heightPx - firstLineHeight) / 2f).toInt() - codeTopInset)
        } ?: 0
        val textTop =
            cursorY + codeTopInset + if (cursorY == theme.insetTopPx) markerTopProtection else 0
        val textHeight = max(1, layout.height)
        val totalEnd =
            textTop + textHeight +
                if (block.nodeType == "codeBlock") theme.codePaddingVerticalPx else 0
        val fragments = mutableListOf<PreparedProseFragment>()
        val interactionRects = MutableList(attributed.semanticRanges.size) { mutableListOf<Rect>() }
        if (block.nodeType == "codeBlock" &&
            theme.sourceTheme?.styleSheet == null
        ) {
            fragments +=
                PreparedProseFragment(
                    PreparedProseFragmentKind.BACKGROUND,
                    Rect(
                        theme.insetLeftPx + listInset + quoteInset,
                        cursorY,
                        theme.insetLeftPx + contentWidth - listInset - quoteInset,
                        totalEnd
                    ),
                    color = theme.codeBackground,
                    cornerRadius = theme.codeRadiusPx
                )
        }
        fragments +=
            PreparedProseFragment(
                PreparedProseFragmentKind.TEXT,
                Rect(
                    textX,
                    textTop,
                    textX + availableWidth,
                    textTop + textHeight
                ),
                layout,
                textX,
                textTop
            )
        attributed.semanticRanges.forEachIndexed { index, semantic ->
            if (semantic is PreparedSemanticRange.InlineNode) {
                val box = semantic.node.style.box.scaled(semantic.node.density)
                EditorInlineNodeBoxDrawing.pieces(
                    layout,
                    semantic.start,
                    semantic.end,
                    semantic.node.style.box,
                    semantic.node.density
                ).forEach { piece ->
                    val bounds = RectF(piece.bounds).apply {
                        offset(textX.toFloat(), textTop.toFloat())
                    }
                    val rect = Rect().apply(bounds::roundOut)
                    interactionRects[index] += rect
                    fragments += PreparedProseFragment(
                        PreparedProseFragmentKind.INLINE_NODE,
                        rect,
                        box = box,
                        inlineNodePiece = piece.copy(bounds = bounds)
                    )
                }
                return@forEachIndexed
            }
            val firstLine = layout.getLineForOffset(semantic.start)
            val lastLine = layout.getLineForOffset((semantic.end - 1).coerceAtLeast(semantic.start))
            for (line in firstLine..lastLine) {
                val lineStart = layout.getLineStart(line)
                val lineEnd = layout.getLineEnd(line)
                val start = maxOf(semantic.start, lineStart)
                val end = minOf(semantic.end, lineEnd)
                if (start >= end) continue
                // StaticLayout's selection path follows its shaped visual runs.
                // Clipping it to this line preserves discontiguous bidi pieces
                // rather than collapsing a logical range to endpoint geometry.
                mergeAdjacentSameLineSelectionFragments(
                    selectionRectsForLine(layout, start, end, line, availableWidth).map {
                        Rect().apply(it::roundOut)
                    }
                ).forEach { rect ->
                    rect.offset(textX, textTop)
                    // This semantic target's touching contours share one visual
                    // run. Gapped bidi contours remain separate hit regions.
                    interactionRects[index] += rect
                }
            }
        }
        attributed.atoms.forEach { atom ->
            val line = layout.getLineForOffset(atom.start)
            // Replacement spans consume a visual slot that can run right-to-left.
            // The two endpoints, rather than a logical-start-plus-width guess,
            // are the only hit/draw geometry published for the atom.
            val visualStart = layout.getPrimaryHorizontal(atom.start)
            val visualEnd = layout.getPrimaryHorizontal(atom.start + 1)
            val atomLeft = textX + min(visualStart, visualEnd).toInt()
            val atomRight = textX + max(visualStart, visualEnd).toInt()
            val baseline = textTop + layout.getLineBaseline(line)
            val atomTop =
                baseline -
                    (atom.appearance.inset?.top?.toInt() ?: atom.appearance.paddingVertical) -
                    atom.labelBaselinePx
            val bounds = Rect(
                atomLeft,
                atomTop,
                max(atomLeft + 1, atomRight),
                atomTop + atom.heightPx
            )
            fragments += PreparedProseFragment(
                kind = PreparedProseFragmentKind.ATOM,
                bounds = bounds,
                labelLayout = atom.labelLayout,
                labelX =
                    bounds.left +
                        (atom.appearance.inset?.left?.toInt() ?: atom.appearance.paddingHorizontal),
                labelY =
                    bounds.top +
                        (atom.appearance.inset?.top?.toInt() ?: atom.appearance.paddingVertical),
                color = atom.appearance.background,
                borderColor = atom.appearance.borderColor,
                cornerRadius = atom.appearance.radius,
                strokeWidth = atom.appearance.borderWidth,
                label = atom.label,
                atomNodeType = atom.nodeType,
                atomDocPos = atom.docPos,
                atomAttrsJson = atom.attrsJson,
                box = atom.appearance.box
            )
        }
        if (block.inBlockquote &&
            theme.sourceTheme?.styleSheet == null
        ) {
            fragments +=
                PreparedProseFragment(
                    PreparedProseFragmentKind.BORDER,
                    Rect(
                        theme.insetLeftPx,
                        cursorY,
                        theme.insetLeftPx + theme.quoteBorderWidthPx,
                        totalEnd
                    ),
                    color = theme.quoteBorderColor
                )
        }
        val firstLineTop = textTop + layout.getLineTop(0)
        val firstLineBottom = textTop + layout.getLineBottom(0)
        firstMarkers.forEach { (ancestor, marker) ->
            fragments +=
                markerFragment(
                    marker,
                    placement.markerAnchors.getValue(ancestor.identity),
                    firstLineTop,
                    firstLineBottom,
                    ancestorGutters.getValue(ancestor.identity),
                    theme.listMarkerColor
                )
        }
        val interactions = attributed.semanticRanges.zip(
            interactionRects
        ).mapNotNull { (semantic, rects) ->
            if (rects.isEmpty()) {
                null
            } else {
                when (semantic) {
                    is PreparedSemanticRange.Link -> PreparedProseInteraction(
                        PreparedProseInteraction.Kind.LINK,
                        rects,
                        semantic.href,
                        semantic.text,
                        null,
                        semantic.text,
                        null
                    )

                    is PreparedSemanticRange.Mention -> PreparedProseInteraction(
                        PreparedProseInteraction.Kind.MENTION,
                        rects,
                        null,
                        semantic.label,
                        semantic.docPos,
                        semantic.label,
                        semantic.attrsJson
                    )

                    is PreparedSemanticRange.InlineNode -> PreparedProseInteraction(
                        PreparedProseInteraction.Kind.INLINE_NODE,
                        rects,
                        null,
                        semantic.text,
                        semantic.node.docPos,
                        semantic.text,
                        semantic.node.attrsJson,
                        nodeType = semantic.node.nodeType
                    )
                }
            }
        }
        return finishBlock(
            fragments,
            interactions,
            Rect(
                theme.insetLeftPx,
                cursorY,
                theme.insetLeftPx + contentWidth,
                totalEnd
            ),
            totalEnd,
            itemSpacing,
            attributed.retainedBytes
        ).copy(highlightedCodeKey = highlightedCodeKey)
    }

    private fun codeText(block: ViewerBlock): String = block.inlines.joinToString("") {
        when (it) {
            is ViewerInline.Text -> it.text

            is ViewerInline.InlineNodeStart -> it.edge

            is ViewerInline.InlineNodeEnd -> it.edge

            is ViewerInline.Atom -> if (it.nodeType ==
                "hardBreak" ||
                it.nodeType == "hard_break"
            ) {
                "\n"
            } else {
                "\uFFFC"
            }
        }
    }

    private fun listItemAncestors(block: ViewerBlock): List<ViewerListItemAncestor> =
        block.listItemAncestors.ifEmpty {
            val boundary = block.listItemBoundary
            val context = block.listContext
            if (boundary == null || context == null) {
                emptyList()
            } else {
                listOf(
                    ViewerListItemAncestor(
                        boundary.identity,
                        context,
                        boundary.nestingDepth,
                        boundary.isFirstRenderableLeaf,
                        boundary.isFinalRenderableLeaf
                    )
                )
            }
        }

    private fun listPlacement(
        block: ViewerBlock,
        measuredMarkers: Map<Int, PreparedMarker>,
        theme: PreparedProseTheme,
        contentWidth: Int,
        disappearingListItemIdentities: Set<Int>
    ): ListPlacement {
        val paint = theme.paintFor(block)
        val ancestors = listItemAncestors(block)
        val ancestorMarkers = ancestors.mapNotNull { ancestor ->
            measuredMarkers[ancestor.identity]?.let { ancestor to it }
        }
        fun listStyle(ancestor: ViewerListItemAncestor) =
            theme.sourceTheme?.styleSheet?.resolveElement(
                when {
                    ancestor.context.kind == "task" -> "taskList"
                    ancestor.context.ordered -> "orderedList"
                    else -> "bulletList"
                },
                markerAncestors(block, ancestors.indexOf(ancestor)).dropLast(2)
            )
        fun listIndent(ancestor: ViewerListItemAncestor) =
            listStyle(ancestor)?.indent?.times(theme.density)?.toInt() ?: theme.listIndentPx
        val baseListInset = if (ancestors.isEmpty()) {
            0
        } else {
            max(
                0,
                (
                    listIndent(ancestors.first()) *
                        (
                            listStyle(ancestors.first())?.baseIndentMultiplier
                                ?: theme.listBaseIndentMultiplier
                            )
                    ).toInt()
            )
        }
        val ancestorGutters = ancestorMarkers.associate { (ancestor, marker) ->
            ancestor.identity to (
                marker.widthPx +
                    (
                        marker.checkbox?.gap?.times(theme.density)?.toInt()
                            ?: marker.gapPx ?: theme.listMarkerGapPx
                        )
                )
        }
        val listInset =
            baseListInset +
                ancestorMarkers.sumOf { (ancestor, _) ->
                    listIndent(ancestor) + (ancestorGutters[ancestor.identity] ?: 0)
                }
        val quoteInset = if (block.inBlockquote && theme.sourceTheme?.styleSheet == null) {
            theme.quoteBorderWidthPx + theme.quoteMarkerGapPx + theme.quoteIndentPx
        } else {
            0
        }
        val codeInset = if (block.nodeType == "codeBlock") theme.codePaddingHorizontalPx else 0
        val textX = theme.insetLeftPx + listInset + quoteInset + codeInset
        val itemSpacing = if (ancestors.isEmpty()) {
            paint.spacingAfterPx
        } else {
            ancestors.sumOf { ancestor ->
                when {
                    ancestor.identity in disappearingListItemIdentities &&
                        ancestor.context.isLast ->
                        theme.listSpacingAfterPx

                    ancestor.identity in disappearingListItemIdentities -> theme.listItemSpacingPx

                    ancestor.isFinalRenderableLeaf -> theme.listItemSpacingPx

                    else -> 0
                }
            }
        }
        var inset = baseListInset
        val markerAnchors = mutableMapOf<Int, Int>()
        ancestorMarkers.forEach { (ancestor, _) ->
            inset += listIndent(ancestor) + (ancestorGutters[ancestor.identity] ?: 0)
            markerAnchors[ancestor.identity] = theme.insetLeftPx + quoteInset + inset
        }
        return ListPlacement(
            textX,
            max(1, contentWidth - listInset - quoteInset - codeInset * 2),
            listInset,
            quoteInset,
            codeInset,
            itemSpacing,
            ancestorMarkers.filter { (ancestor, _) -> ancestor.isFirstRenderableLeaf },
            ancestorGutters,
            markerAnchors
        )
    }

    private fun finishBlock(
        fragments: List<PreparedProseFragment>,
        interactions: List<PreparedProseInteraction>,
        seed: Rect,
        end: Int,
        spacing: Int,
        extraBytes: Long = 0
    ): BlockResult {
        val bounds = fragments.fold(seed) { acc, fragment ->
            Rect(acc).apply { union(fragment.bounds) }
        }
        return BlockResult(
            PreparedProseBlock(fragments.toList(), bounds),
            interactions,
            null,
            end + spacing,
            extraBytes
        )
    }

    private data class AttributedBlock(
        val text: SpannableString,
        val atoms: List<PreparedAtomSpec>,
        val semanticRanges: List<PreparedSemanticRange>,
        val retainedBytes: Long,
        val holdsInlineNodes: Boolean
    )
    private sealed interface PreparedSemanticRange {
        val start: Int
        val end: Int
        data class Link(
            override val start: Int,
            override val end: Int,
            val href: String,
            val text: String
        ) : PreparedSemanticRange
        data class Mention(
            override val start: Int,
            override val end: Int,
            val docPos: Long,
            val label: String,
            val attrsJson: String
        ) : PreparedSemanticRange
        data class InlineNode(
            override val start: Int,
            override val end: Int,
            val node: OpenInlineNode,
            val text: String
        ) : PreparedSemanticRange
    }

    private fun attributed(
        inlines: List<ViewerInline>,
        base: PreparedTextPaint,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String,
        ancestors: List<String>,
        omitUnmarkedSpans: Boolean
    ): AttributedBlock {
        val source = StringBuilder()
        val spans = mutableListOf<(SpannableString) -> Unit>()
        val atoms = mutableListOf<PreparedAtomSpec>()
        val semanticRanges = mutableListOf<PreparedSemanticRange>()
        var openInlineNode: OpenInlineNode? = null
        var inlineNodeOrdinal = 0
        fun appendRun(text: String, runSpans: List<Any>): Int {
            val start = source.length
            source.append(text)
            val end = source.length
            spans +=
                { value ->
                    runSpans.forEach {
                        value.setSpan(
                            it,
                            start,
                            end,
                            android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                        )
                    }
                }
            return start
        }
        fun appendInlineNodeEdge(
            edge: String,
            edgeSpan: EditorInlineNodeEdgeSpan?,
            verticalInset: EditorVerticalInset
        ) {
            val start = appendRun(
                edge,
                markSpans(
                    emptyList(),
                    base,
                    theme,
                    warningSemanticGeneration,
                    ancestors,
                    verticalInset = verticalInset
                )
            )
            val end = source.length
            edgeSpan?.let { span -> spans += { it.applyInlineNodeEdge(span, start, end) } }
        }
        inlines.forEach { inline ->
            when (inline) {
                is ViewerInline.Text -> {
                    val start = appendRun(
                        inline.text,
                        if (omitUnmarkedSpans && inlines.size == 1 &&
                            inline.marks.isEmpty()
                        ) {
                            emptyList()
                        } else {
                            markSpans(
                                inline.marks,
                                base,
                                theme,
                                warningSemanticGeneration,
                                ancestors,
                                openInlineNode?.style?.text,
                                openInlineNode?.verticalInset ?: EditorVerticalInset.NONE
                            )
                        }
                    )
                    val end = source.length
                    href(inline.marks)?.let { href ->
                        val previous = semanticRanges.lastOrNull() as? PreparedSemanticRange.Link
                        if (previous != null && previous.href == href && previous.end == start) {
                            semanticRanges[semanticRanges.lastIndex] =
                                previous.copy(end = end, text = previous.text + inline.text)
                        } else {
                            semanticRanges +=
                                PreparedSemanticRange.Link(start, end, href, inline.text)
                        }
                    }
                }

                is ViewerInline.InlineNodeStart -> {
                    val node = OpenInlineNode(
                        resolvedInlineNodeStyle(
                            base.resolvedStyle ?: EditorTextStyle(),
                            theme.sourceTheme,
                            inline.nodeType
                        ),
                        theme.density,
                        inline.nodeType,
                        inline.attrsJson,
                        inlineNodeOrdinal++,
                        inline.docPos,
                        source.length,
                        inline.edge.length
                    )
                    appendInlineNodeEdge(inline.edge, node.startEdge, node.verticalInset)
                    openInlineNode = node
                    semanticRanges +=
                        PreparedSemanticRange.InlineNode(node.start, node.start, node, "")
                }

                is ViewerInline.InlineNodeEnd -> {
                    val node = openInlineNode
                    openInlineNode = null
                    appendInlineNodeEdge(
                        inline.edge,
                        node?.endEdge,
                        node?.verticalInset ?: EditorVerticalInset.NONE
                    )
                    if (node != null) {
                        val end = source.length
                        val span = node.span(inline.edge.length)
                        spans += {
                            it.setSpan(span, node.start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                        }
                        val index = semanticRanges.indexOfLast {
                            it is PreparedSemanticRange.InlineNode
                        }
                        semanticRanges[index] = PreparedSemanticRange.InlineNode(
                            node.start,
                            end,
                            node,
                            source.substring(
                                node.start + node.startEdgeLength,
                                end - inline.edge.length
                            )
                        )
                    }
                }

                is ViewerInline.Atom -> {
                    if (inline.nodeType == "hardBreak" ||
                        inline.nodeType == "hard_break"
                    ) {
                        source.append('\n')
                    } else {
                        val appearance =
                            atomAppearance(
                                inline.nodeType,
                                inline.attrsJson,
                                base,
                                theme,
                                ancestors
                            )
                        val label = inline.label.ifEmpty { " " }
                        val labelPaint = appearance.paint.newTextPaint()
                        val atomInset =
                            appearance.inset
                                ?: EditorEdges(
                                    appearance.paddingVertical.toFloat(),
                                    appearance.paddingHorizontal.toFloat(),
                                    appearance.paddingVertical.toFloat(),
                                    appearance.paddingHorizontal.toFloat()
                                )
                        val width =
                            max(
                                if (inline.nodeType == "mention") 0 else base.sizePx.toInt(),
                                ceil(
                                    labelPaint.measureText(label) + atomInset.left + atomInset.right
                                ).toInt()
                            )
                        val labelText = SpannableString(label).apply {
                            if (theme.sourceTheme?.styleSheet !=
                                null
                            ) {
                                appearance.paint.resolvedStyle?.let {
                                    setSpan(
                                        EditorResolvedTextSpan(
                                            it.copy(backgroundColor = null),
                                            theme.fontDensity
                                        ),
                                        0,
                                        length,
                                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                                    )
                                }
                            }
                        }
                        val labelLayout = staticLayout(
                            labelText,
                            appearance.paint,
                            max(
                                1,
                                width - (atomInset.left + atomInset.right).toInt()
                            )
                        )
                        val labelMetrics = labelPaint.fontMetricsInt
                        val labelAscent = max(0, -labelMetrics.ascent)
                        val labelDescent = max(0, labelMetrics.descent)
                        val ascent = labelAscent + atomInset.top.toInt()
                        // Keep the label's descenders and any resolved line-height
                        // expansion in the outer replacement metrics.
                        val descent = labelDescent + atomInset.bottom.toInt()
                        val metricDescent =
                            descent +
                                max(
                                    0,
                                    labelLayout.height +
                                        (atomInset.top + atomInset.bottom).toInt() -
                                        ascent -
                                        descent
                                )
                        val height = ascent + metricDescent
                        val start = source.length
                        source.append('\uFFFC')
                        atoms += PreparedAtomSpec(
                            start = start,
                            nodeType = inline.nodeType,
                            docPos = inline.docPos,
                            attrsJson = inline.attrsJson,
                            label = label,
                            appearance = appearance,
                            widthPx = width,
                            heightPx = height,
                            labelLayout = labelLayout,
                            labelBaselinePx = labelLayout.getLineBaseline(0)
                        )
                        spans +=
                            { value ->
                                value.setSpan(
                                    AtomMetricSpan(width, ascent, metricDescent),
                                    start,
                                    start + 1,
                                    android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                                )
                            }
                        if (inline.nodeType ==
                            "mention"
                        ) {
                            semanticRanges +=
                                PreparedSemanticRange.Mention(
                                    start,
                                    start + 1,
                                    inline.docPos,
                                    label,
                                    inline.attrsJson
                                )
                        }
                    }
                }
            }
        }
        val text =
            SpannableString(
                if (source.isEmpty()) PlainTableCellMeasurer.EMPTY_TEXT else source.toString()
            )
        spans.forEach { it(text) }
        return AttributedBlock(
            text,
            atoms,
            semanticRanges,
            256L + text.length * 52L + atoms.sumOf { 256L + it.label.length * 2L },
            inlineNodeOrdinal > 0
        )
    }

    private fun href(marks: List<uniffi.editor_core.FfiViewerMark>): String? = marks.firstOrNull {
        it.markType ==
            "link"
    }
        ?.let {
            runCatching {
                org.json.JSONObject(it.attrsJson).optString("href")
            }.getOrNull()?.takeIf(String::isNotEmpty)
        }

    private fun markSpans(
        marks: List<uniffi.editor_core.FfiViewerMark>,
        base: PreparedTextPaint,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String,
        ancestors: List<String>,
        inlineNodeText: EditorTextStyle? = null,
        verticalInset: EditorVerticalInset = EditorVerticalInset.NONE
    ): List<Any> {
        theme.sourceTheme?.styleSheet?.let { sheet ->
            var resolved = (base.resolvedStyle ?: EditorTextStyle()).mergedWith(inlineNodeText)
            val active = marks.map { com.apollohg.editor.canonicalMark(it.markType) }.toSet()
            com.apollohg.editor.STYLED_INLINE_MARKS.filter {
                it in
                    active
            }.forEach {
                resolved =
                    resolved.mergedWith(
                        com.apollohg.editor.semanticText(it)
                    ).mergedWith(sheet.resolveElement(it, ancestors)?.text)
            }
            marks.filter { it.markType == TEXT_STYLE_MARK || it.markType == FONT_MARK }.forEach {
                val attrs = runCatching { org.json.JSONObject(it.attrsJson) }.getOrNull()
                resolved = resolved.mergedWith(
                    EditorTextStyle(
                        fontFamily = attrs?.optionalString("fontFamily"),
                        fontSize = attrs?.optDouble("fontSize", Double.NaN)?.takeIf {
                            it.isFinite() &&
                                it > 0
                        }?.toFloat()
                    )
                )
            }
            val appearance = viewerMarkAppearance(marks)
            resolved = resolved.mergedWith(
                EditorTextStyle(
                    color = appearance.color,
                    backgroundColor = appearance.background(null)
                )
            )
            return listOfNotNull(
                EditorResolvedTextSpan(resolved, theme.fontDensity, verticalInset),
                appearance.scriptSpan()
            )
        }
        val appearance = viewerMarkAppearance(marks)
        var linkBackground: Int? = null
        var underline = false
        var bold = false
        var italic = false
        var monospace = false
        var strike = false
        var size: Float? = null
        var family: String? = null
        var hasLink = false
        var link: EditorLinkTheme? = null
        marks.forEach { mark ->
            val attrs = runCatching { org.json.JSONObject(mark.attrsJson) }.getOrNull()
            when (mark.markType) {
                "bold", "strong" -> bold = true

                "italic", "em" -> italic = true

                "underline" -> underline = true

                "strike", "strikethrough" -> strike = true

                "code" -> monospace = true

                "link" -> {
                    hasLink = true
                    link = theme.link
                    underline = underline || (theme.link?.underline ?: true)
                    linkBackground = theme.link?.backgroundColor ?: linkBackground
                }

                TEXT_STYLE_MARK, FONT_MARK -> {
                    family = attrs?.optionalString("fontFamily") ?: family
                    size =
                        attrs?.optDouble("fontSize", Double.NaN)?.takeIf {
                            it.isFinite() && it > 0
                        }?.toFloat()
                            ?: size
                }
            }
        }
        // Resolve link family/size/weight/style first, then combine explicit
        // mark traits into one immutable metric span before StaticLayout sees it.
        var resolved =
            link?.let {
                base.withStyle(it.asTextStyle(), theme.fontDensity, warningSemanticGeneration)
            }
                ?: base
        if (family != null || size != null) {
            resolved =
                resolved.withStyle(
                    EditorTextStyle(fontFamily = family, fontSize = size),
                    theme.fontDensity,
                    warningSemanticGeneration
                )
        }
        if (monospace) {
            resolved =
                resolved.withStyle(
                    EditorTextStyle(fontFamily = "monospace"),
                    theme.fontDensity,
                    warningSemanticGeneration
                )
        }
        if (bold || italic) {
            resolved = resolved.withStyle(
                EditorTextStyle(
                    fontWeight = if (bold) "bold" else null,
                    fontStyle = if (italic) "italic" else null
                ),
                theme.fontDensity,
                warningSemanticGeneration
            )
        }
        val result = mutableListOf<Any>(ResolvedTextStyleSpan(resolved.typeface, resolved.sizePx))
        result +=
            ForegroundColorSpan(
                appearance.color ?: if (hasLink) link?.color ?: 0xFF007AFF.toInt() else base.color
            )
        (appearance.background(DEFAULT_HIGHLIGHT_COLOR) ?: linkBackground)?.let {
            result += BackgroundColorSpan(it)
        }
        if (underline) result += UnderlineSpan()
        // Android shapes this with the run's resolved foreground and visual bidi
        // order, unlike manually derived logical-horizontal strike rectangles.
        if (strike) result += StrikethroughSpan()
        appearance.scriptSpan()?.let { result += it }
        return result
    }

    private fun viewerMarkAppearance(
        marks: List<uniffi.editor_core.FfiViewerMark>
    ): EditorMarkAppearance = EditorMarkAppearance.of(
        marks.map {
            it.markType to runCatching { org.json.JSONObject(it.attrsJson) }.getOrNull()
        }
    )

    private fun ViewerDocument.plainCellMeasurementText(theme: PreparedProseTheme): String? {
        if (!theme.supportsPlainCellMeasurement) return null
        val block = blocks.singleOrNull() ?: return null
        if (block.nodeType != "paragraph" || block.inBlockquote || block.listContext != null ||
            block.listItemBoundary != null || block.listItemAncestors.isNotEmpty() ||
            block.containers.isNotEmpty() ||
            block.isBlockAtom || block.tableKey != null || block.textAlign != null
        ) {
            return null
        }
        val text = if (block.inlines.isEmpty()) {
            ""
        } else {
            val inline = block.inlines.singleOrNull() as? ViewerInline.Text ?: return null
            if (inline.marks.isNotEmpty()) return null
            inline.text
        }
        return text.plainCellMeasurementText()
    }

    private val PreparedProseTheme.supportsPlainCellMeasurement: Boolean
        get() = sourceTheme?.styleSheet == null && paragraph.canUsePlainTextLayout

    private fun String.plainCellMeasurementText(): String? =
        ifEmpty { PlainTableCellMeasurer.EMPTY_TEXT }.takeIf(PlainTableCellMeasurer::supports)

    private fun deferredPlainCellMeasurer(
        paint: PreparedTextPaint
    ): (List<PlainTableCellMeasurement>) -> List<PreparedTableCellContent.MeasuredPlain> {
        val plainPaint = paint.copy(resolvedStyle = null)
        val count = staticLayoutCount
        return { cells ->
            val engine = StaticLayoutAndroidProseLayoutEngine(breakStrategy)
            PlainTableCellMeasurer.measure(cells) { text, width ->
                engine.staticLayout(text, plainPaint, width, usePlainText = true)
            }.also { count.addAndGet(engine.staticLayoutsBuilt) }
        }
    }

    // Android's span and plain-text caret paths differ with letter spacing.
    private val PreparedTextPaint.canUsePlainTextLayout: Boolean
        get() = letterSpacing == 0f && lineHeightPx == null && textAlign == null

    internal fun staticLayout(
        text: CharSequence,
        paint: PreparedTextPaint,
        width: Int,
        usePlainText: Boolean = false,
        holdsInlineNodes: Boolean = false
    ): StaticLayout {
        val resolved = paint.newTextPaint()
        val preparedText = if (usePlainText &&
            (text !is Spanned || text.getSpans(0, text.length, Any::class.java).isEmpty())
        ) {
            text.toString()
        } else {
            SpannableString(text).apply {
                // The full prepared range includes a single line and the final line
                // after a hard break; builder line spacing does not provide that
                // guarantee and would double-compensate these metrics.
                if (getSpans(0, length, EditorResolvedTextSpan::class.java).isNotEmpty()) {
                    setSpan(
                        com.apollohg.editor.EditorStyledLineMetricsSpan(),
                        0,
                        length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    )
                } else {
                    paint.lineHeightPx?.let {
                        setSpan(
                            FixedLineHeightMetricSpan(it),
                            0,
                            length,
                            Spanned.SPAN_INCLUSIVE_INCLUSIVE
                        )
                    }
                }
                paint.textAlign?.let { applyPhysicalTextAlignment(it) }
            }
        }
        val alignment = com.apollohg.editor.physicalTextAlignment(
            paint.textAlign,
            android.text.TextDirectionHeuristics.FIRSTSTRONG_LTR.isRtl(
                preparedText,
                0,
                preparedText.length
            )
        )
        return EditorInlineNodeEdgeAttachment.build(
            preparedText,
            if (holdsInlineNodes) {
                inlineNodeEdgeScanCount.incrementAndGet()
                EditorInlineNodeEdgeAttachment.edges(preparedText)
            } else {
                emptyList()
            },
            width,
            resolved,
            breakStrategy
        ) {
            staticLayoutCount.incrementAndGet()
            setAlignment(alignment)
            if (android.os.Build.VERSION.SDK_INT >=
                26
            ) {
                setJustificationMode(
                    if (paint.textAlign ==
                        "justify"
                    ) {
                        Layout.JUSTIFICATION_MODE_INTER_WORD
                    } else {
                        Layout.JUSTIFICATION_MODE_NONE
                    }
                )
            }
            setIncludePad(false)
        }
    }

    private fun markerAncestors(block: ViewerBlock, nestingDepth: Int): List<String> {
        val chain = block.containers.map { it.nodeType }
        val item = chain.indices.filter {
            com.apollohg.editor.canonicalElement(chain[it]) in
                listOf("listItem", "taskItem")
        }.getOrNull(nestingDepth)
        return item?.let { chain.take(it + 1) } ?: chain
    }

    private fun markerFor(
        context: ViewerListContext,
        nestingDepth: Int,
        textPaint: PreparedTextPaint,
        theme: PreparedProseTheme,
        ancestors: List<String>
    ): PreparedMarker {
        val style = theme.sourceTheme?.styleSheet?.resolveElement("listMarker", ancestors)
        val theme = theme.copy(
            listMarkerColor = style?.text?.color ?: theme.listMarkerColor,
            listMarkerScale = style?.scale ?: theme.listMarkerScale,
            orderedListMarker = style?.ordered ?: theme.orderedListMarker
        )
        val gap = style?.gap?.times(theme.density)?.toInt()
        if (context.kind == "task" && theme.sourceTheme?.styleSheet != null) {
            val checkbox = com.apollohg.editor.resolvedCheckboxStyle(
                theme.sourceTheme.styleSheet,
                context.checked,
                ancestors
            )
            val side = ((checkbox.size ?: 18f) * theme.density).toInt()
            return PreparedMarker(
                null,
                "",
                side,
                side,
                side / 2,
                0,
                context.checked,
                checkbox.copy(box = checkbox.box.scaled(theme.density)),
                theme.listMarkerColor,
                gap
            )
        }
        val label = when {
            context.kind == "task" -> ""

            context.ordered -> OrderedListMarkerFormatter.label(
                context.index,
                nestingDepth,
                theme.orderedListMarker
            )

            else -> "•"
        }
        val markerScale = if (!context.ordered &&
            context.kind != "task"
        ) {
            max(0.01f, theme.listMarkerScale)
        } else {
            1f
        }
        val markerPaint = textPaint.copy(
            sizePx = max(1f, textPaint.sizePx * markerScale),
            color = theme.listMarkerColor
        )
        if (label.isEmpty()) {
            val side = max(
                markerPaint.sizePx.toInt(),
                markerPaint.newTextPaint().fontMetricsInt.descent -
                    markerPaint.newTextPaint().fontMetricsInt.ascent
            )
            return PreparedMarker(
                null, label, side, side, side / 2, 0, context.checked,
                color = theme.listMarkerColor,
                gapPx = gap
            )
        }
        val text = markerPaint.newTextPaint()
        val layout =
            staticLayout(
                SpannableString(label),
                markerPaint,
                max(1, ceil(text.measureText(label)).toInt())
            )
        val glyphBounds = Rect()
        text.getTextBounds(label, 0, label.length, glyphBounds)
        val ink = preparedMarkerInk(glyphBounds, layout.getLineAscent(0), layout.getLineDescent(0))
        return PreparedMarker(
            layout,
            label,
            layout.width,
            ink.heightPx,
            ink.ascentPx,
            layout.getLineBaseline(0),
            context.checked,
            color = theme.listMarkerColor,
            gapPx = gap
        )
    }

    private fun markerFragment(
        marker: PreparedMarker,
        textX: Int,
        verticalTop: Int,
        verticalBottom: Int,
        gutter: Int,
        color: Int
    ): PreparedProseFragment {
        val x = textX - gutter
        val markerTop = verticalTop + (verticalBottom - verticalTop - marker.heightPx) / 2
        val layoutY = markerTop + marker.ascentPx - marker.baselinePx
        return PreparedProseFragment(
            PreparedProseFragmentKind.MARKER,
            Rect(
                x,
                markerTop,
                x + marker.widthPx,
                markerTop + marker.heightPx
            ),
            marker.layout,
            x,
            layoutY,
            color = marker.color ?: color,
            label = marker.label,
            checked = marker.checked,
            box = marker.checkbox?.box,
            borderColor = marker.checkbox?.checkColor
        )
    }

    private fun atomAppearance(
        nodeType: String,
        attrsJson: String,
        base: PreparedTextPaint,
        theme: PreparedProseTheme,
        ancestors: List<String>
    ): PreparedAtomAppearance {
        if (nodeType == "mention") {
            val values = runCatching { org.json.JSONObject(attrsJson) }.getOrNull()
            val local = EditorMentionTheme.fromJson(values?.optJSONObject("mentionTheme"))
            if (theme.sourceTheme?.styleSheet != null) {
                val element = com.apollohg.editor.resolvedMentionStyle(
                    base.resolvedStyle ?: EditorTextStyle(),
                    theme.sourceTheme,
                    local,
                    ancestors
                )
                val box = element.box.scaled(theme.density)
                return PreparedAtomAppearance(
                    base.withStyle(element.text, theme.fontDensity, "mention"),
                    box.backgroundColor ?: 0, null, 0f, 0f, 0, 0, box, box.inset
                )
            }
            val mention = (theme.mention?.mergedWith(local) ?: local)?.node
            val weighted =
                mention?.fontWeight?.let { EditorTextStyle(fontWeight = it).typefaceStyle() }
                    ?: base.typeface.style
            return PreparedAtomAppearance(
                base.copy(
                    typeface = Typeface.create(base.typeface, weighted),
                    color =
                        mention?.textColor ?: base.color
                ),
                mention?.backgroundColor ?: 0x1F007AFF,
                mention?.borderColor,
                max(0f, (mention?.borderWidth ?: 0f) * theme.density),
                max(0f, (mention?.borderRadius ?: 6f) * theme.density),
                theme.atomPaddingHorizontalPx,
                theme.atomPaddingVerticalPx
            )
        }
        return PreparedAtomAppearance(
            base,
            0xFFF2F2F7.toInt(),
            null,
            0f,
            5f * theme.density,
            theme.atomPaddingHorizontalPx,
            theme.atomPaddingVerticalPx
        )
    }
}

internal fun Typeface.familyName(): String? = when (this) {
    Typeface.MONOSPACE -> "monospace"
    Typeface.SERIF -> "serif"
    Typeface.SANS_SERIF -> "sans"
    else -> null
}
