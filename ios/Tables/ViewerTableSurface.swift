import UIKit

struct TableCellAccessibilitySummary: Equatable {
    let interactionIndex: Int?
    let role: PreparedProseAccessibilityNode.Role
    let label: String
    let rectangleCount: Int
    let sourceBlockIndex: Int?
    let presence: PreparedProseAccessibilityNode.Presence

    init(
        interactionIndex: Int?,
        role: PreparedProseAccessibilityNode.Role,
        label: String,
        rectangleCount: Int,
        sourceBlockIndex: Int?,
        presence: PreparedProseAccessibilityNode.Presence = .always
    ) {
        self.interactionIndex = interactionIndex
        self.role = role
        self.label = label
        self.rectangleCount = rectangleCount
        self.sourceBlockIndex = sourceBlockIndex
        self.presence = presence
    }

    init(_ node: PreparedProseAccessibilityNode) {
        self.init(
            interactionIndex: node.interactionIndex,
            role: node.role,
            label: node.label,
            rectangleCount: node.rects.count,
            sourceBlockIndex: node.sourceBlockIndex,
            presence: node.presence
        )
    }

    var estimatedRetainedBytes: Int {
        PreparedProseAccessibilityNode.estimatedRetainedBytes(
            label: label,
            rectangleCount: rectangleCount,
            sourceBlockIndex: sourceBlockIndex
        )
    }
}

struct PreparedTableCellMetadata {
    let key: ProseLayoutKey
    let size: CGSize
    let accessibilitySummary: [TableCellAccessibilitySummary]
    let hasNestedTables: Bool
    let hasAtoms: Bool
    let hasImages: Bool
    let isPositionFree: Bool
    let error: ProseViewerError?

    init(
        key: ProseLayoutKey,
        size: CGSize,
        accessibilitySummary: [TableCellAccessibilitySummary],
        hasNestedTables: Bool,
        hasAtoms: Bool,
        hasImages: Bool,
        isPositionFree: Bool,
        error: ProseViewerError?
    ) {
        self.key = key
        self.size = size
        self.accessibilitySummary = accessibilitySummary
        self.hasNestedTables = hasNestedTables
        self.hasAtoms = hasAtoms
        self.hasImages = hasImages
        self.isPositionFree = isPositionFree
        self.error = error
    }

    init(_ content: PreparedProseLayout) {
        let nested = content.blocks.contains { $0.tableSurface != nil }
        let atoms = content.blocks.contains { $0.atomSlot != nil || $0.tableSurface?.hasAtoms == true }
        let images = !content.imageAttachments.isEmpty || content.blocks.contains {
            $0.imageAttachment != nil || $0.tableSurface?.cells.contains(where: \.hasImages) == true
        }
        self.init(
            key: content.key,
            size: content.size,
            accessibilitySummary: TableAccessibility.contentSummary(of: content),
            hasNestedTables: nested,
            hasAtoms: atoms,
            hasImages: images,
            isPositionFree: content.error == nil && !nested && !atoms && !images
                && content.interactions.allSatisfy { $0.docPos == nil },
            error: content.error
        )
    }
}

enum PreparedTableCellContent {
    case full(PreparedProseLayout)
    case measured(PreparedTableCellMetadata, rebuild: () -> PreparedProseLayout)

    var fullContent: PreparedProseLayout {
        switch self {
        case let .full(content): return content
        case let .measured(_, rebuild): return rebuild()
        }
    }
}

final class PreparedViewerTableCell {
    let sourceIndex: Int
    let row: Int
    let column: Int
    let rowspan: Int
    let colspan: Int
    let contentOrigin: CGPoint
    let isHeader: Bool
    let attributesKey: String?
    let storeKey: TableCellLayoutStore.Key
    var contentKey: ProseLayoutKey { storeKey.layoutKey }
    let contentSize: CGSize
    let accessibilitySummary: [TableCellAccessibilitySummary]
    let hasNestedTables: Bool
    let hasAtoms: Bool
    let hasImages: Bool
    let isPositionFree: Bool
    let contentError: ProseViewerError?
    let layoutStore: TableCellLayoutStore
    let prepareContent: () -> PreparedProseLayout

    var content: PreparedProseLayout {
        layoutStore.value(for: storeKey) {
            let rebuilt = prepareContent()
            return rebuilt.withCellShape(rebuilt.cellShape, preparation: prepareContent)
        }
    }
    var cachedContent: PreparedProseLayout? { layoutStore.peek(storeKey) }
    let metadataRetainedBytes: Int
    var retainedBytes: Int { metadataRetainedBytes + (cachedContent?.retainedBytes ?? 0) }

    convenience init(
        sourceIndex: Int,
        row: Int,
        column: Int,
        rowspan: Int,
        colspan: Int,
        contentOrigin: CGPoint,
        content: PreparedProseLayout,
        isHeader: Bool,
        attributesKey: String?,
        layoutStore: TableCellLayoutStore = TableCellLayoutStore(),
        retainContent: Bool = true,
        prepareContent: (() -> PreparedProseLayout)? = nil
    ) {
        self.init(
            sourceIndex: sourceIndex,
            row: row,
            column: column,
            rowspan: rowspan,
            colspan: colspan,
            contentOrigin: contentOrigin,
            preparedContent: .full(content),
            isHeader: isHeader,
            attributesKey: attributesKey,
            layoutStore: layoutStore,
            retainContent: retainContent,
            prepareContent: prepareContent
        )
    }

    init(
        sourceIndex: Int,
        row: Int,
        column: Int,
        rowspan: Int,
        colspan: Int,
        contentOrigin: CGPoint,
        preparedContent: PreparedTableCellContent,
        isHeader: Bool,
        attributesKey: String?,
        layoutStore: TableCellLayoutStore,
        retainContent: Bool,
        prepareContent: (() -> PreparedProseLayout)? = nil
    ) {
        let metadata: PreparedTableCellMetadata
        let retainedContent: PreparedProseLayout?
        switch preparedContent {
        case let .full(content):
            metadata = PreparedTableCellMetadata(content)
            self.prepareContent = content.cellPreparation ?? prepareContent ?? { content }
            retainedContent = retainContent || content.cellPreparation == nil ? content : nil
        case let .measured(measurement, rebuild):
            metadata = measurement
            self.prepareContent = rebuild
            retainedContent = nil
        }
        self.sourceIndex = sourceIndex
        self.row = row
        self.column = column
        self.rowspan = rowspan
        self.colspan = colspan
        self.contentOrigin = contentOrigin
        self.isHeader = isHeader
        self.attributesKey = attributesKey
        self.storeKey = .init(metadata.key)
        self.contentSize = metadata.size
        self.contentError = metadata.error
        self.accessibilitySummary = metadata.accessibilitySummary
        self.metadataRetainedBytes = 96 + TableCellLayoutStore.Key.additionalRetainedBytes
            + accessibilitySummary.reduce(0) { $0 + $1.estimatedRetainedBytes }
        self.hasNestedTables = metadata.hasNestedTables
        self.hasAtoms = metadata.hasAtoms
        self.hasImages = metadata.hasImages
        self.isPositionFree = metadata.isPositionFree
        self.layoutStore = layoutStore
        if let retainedContent { layoutStore.insert(retainedContent, for: storeKey) }
    }

    convenience init(reusing cell: PreparedViewerTableCell, at position: TableGridCell, layoutStore: TableCellLayoutStore) {
        self.init(
            copyingGeometry: cell,
            at: position,
            contentKey: cell.contentKey,
            attributesKey: cell.attributesKey,
            layoutStore: layoutStore,
            prepareContent: cell.prepareContent
        )
        if layoutStore !== cell.layoutStore, let content = cell.cachedContent {
            layoutStore.insert(content, for: storeKey)
        }
    }

    init(
        copyingGeometry cell: PreparedViewerTableCell,
        at position: TableGridCell? = nil,
        contentKey: ProseLayoutKey,
        attributesKey: String?,
        layoutStore: TableCellLayoutStore,
        prepareContent: @escaping () -> PreparedProseLayout
    ) {
        sourceIndex = position?.sourceIndex ?? cell.sourceIndex
        row = position?.row ?? cell.row
        column = position?.column ?? cell.column
        rowspan = position?.rowspan ?? cell.rowspan
        colspan = position?.colspan ?? cell.colspan
        contentOrigin = cell.contentOrigin
        isHeader = cell.isHeader
        self.attributesKey = attributesKey
        self.storeKey = contentKey == cell.contentKey ? cell.storeKey : .init(contentKey)
        contentSize = cell.contentSize
        accessibilitySummary = cell.accessibilitySummary
        hasNestedTables = cell.hasNestedTables
        hasAtoms = cell.hasAtoms
        hasImages = cell.hasImages
        isPositionFree = cell.isPositionFree
        contentError = cell.contentError
        metadataRetainedBytes = cell.metadataRetainedBytes
        self.layoutStore = layoutStore
        self.prepareContent = prepareContent
    }

}

final class ViewerTableSurface {
    let identity: String
    let scrollIdentity: String
    let hostViewportWidth: CGFloat
    let style: TableStyle
    let direction: TableLayoutDirection
    let layout: TableLayoutResult
    let cells: [PreparedViewerTableCell]
    private let cellMetadataRetainedBytes: Int
    private let hasSharedCellStore: Bool
    private let retainedByteSnapshot: TableCellLayoutStore.RetainedByteSnapshot
    let sourceTable: TableSurfaceSource?
    let sourceAttributes: [String: [String: Any]]
    let syntheticRegions: [TableRenderSyntheticRegion]
    let columnEdgeHandleRows: [Int: Int]
    let preparationError: ProseViewerError?
    private let cellIndex: ViewerTableCellIndex
    let displayScale: CGFloat
    let layoutStore: TableCellLayoutStore

    var bounds: CGRect { CGRect(origin: .zero, size: layout.contentSize) }
    var retainedBytes: Int {
        if hasSharedCellStore {
            return metadataRetainedBytes + layoutStore.retainedBytes(for: cells.lazy.map(\.storeKey), snapshot: retainedByteSnapshot)
        }
        var bytes = metadataRetainedBytes + cells.reduce(0) { $0 + ($1.cachedContent?.retainedBytes ?? 0) }
        forEachLayoutStore { bytes += $0.residentKeyRetainedBytes }
        return bytes
    }

    func forEachLayoutStore(_ visit: (TableCellLayoutStore) -> Void) {
        visit(layoutStore)
        guard !hasSharedCellStore else { return }
        var visited: Set<ObjectIdentifier> = [ObjectIdentifier(layoutStore)]
        for cell in cells where visited.insert(ObjectIdentifier(cell.layoutStore)).inserted {
            visit(cell.layoutStore)
        }
    }
    var metadataRetainedBytes: Int {
        256 + cellMetadataRetainedBytes + TableCellLayoutStore.RetainedByteSnapshot.estimatedRetainedBytes
            + (sourceTable?.cells.count ?? 0) * 16 + syntheticRegions.count * 64 + columnEdgeHandleRows.count * 16
            + (layout.columnWidths.count + layout.columnOffsets.count + layout.rowOffsets.count) * 16
            + layout.rectangles.count * 96 + layout.sourceOrder.count * 16
    }

    convenience init(
        identity: String,
        scrollIdentity: String? = nil,
        record: TableGridRecord,
        viewportWidth: CGFloat,
        style: TableStyle,
        direction: TableLayoutDirection,
        displayScale: CGFloat = UIScreen.main.scale,
        themeDigest: String = "",
        fontEnvironmentRevision: Int = 0,
        textScale: CGFloat = 1,
        sourceTable: TableSurfaceSource? = nil,
        sourceAttributes: [String: [String: Any]] = [:],
        layoutStore: TableCellLayoutStore = TableCellLayoutStore(),
        reuseCell: ((TableGridCell, CGFloat) -> PreparedViewerTableCell?)? = nil,
        prepareCellWorkers: [(TableGridCell, CGFloat) -> PreparedProseLayout] = [],
        parallelCellIndices: Set<Int> = [],
        transientCellIndices: Set<Int> = [],
        prepareCell: @escaping (TableGridCell, CGFloat) -> PreparedProseLayout
    ) {
        self.init(
            identity: identity,
            scrollIdentity: scrollIdentity,
            record: record,
            viewportWidth: viewportWidth,
            style: style,
            direction: direction,
            displayScale: displayScale,
            themeDigest: themeDigest,
            fontEnvironmentRevision: fontEnvironmentRevision,
            textScale: textScale,
            sourceTable: sourceTable,
            sourceAttributes: sourceAttributes,
            layoutStore: layoutStore,
            reuseCell: reuseCell,
            prepareCellContentWorkers: prepareCellWorkers.map { prepare in
                { .full(prepare($0, $1)) }
            },
            parallelCellIndices: parallelCellIndices,
            transientCellIndices: transientCellIndices,
            prepareCellContent: { .full(prepareCell($0, $1)) }
        )
    }

    init(
        identity: String,
        scrollIdentity: String? = nil,
        record: TableGridRecord,
        viewportWidth: CGFloat,
        style: TableStyle,
        direction: TableLayoutDirection,
        displayScale: CGFloat = UIScreen.main.scale,
        themeDigest: String = "",
        fontEnvironmentRevision: Int = 0,
        textScale: CGFloat = 1,
        sourceTable: TableSurfaceSource? = nil,
        sourceAttributes: [String: [String: Any]] = [:],
        layoutStore: TableCellLayoutStore = TableCellLayoutStore(),
        reuseCell: ((TableGridCell, CGFloat) -> PreparedViewerTableCell?)? = nil,
        prepareCellContentWorkers: [(TableGridCell, CGFloat) -> PreparedTableCellContent] = [],
        parallelCellIndices: Set<Int> = [],
        transientCellIndices: Set<Int> = [],
        prepareCellContent: @escaping (TableGridCell, CGFloat) -> PreparedTableCellContent
    ) {
        self.layoutStore = layoutStore
        retainedByteSnapshot = .init(store: layoutStore)
        self.displayScale = displayScale
        self.identity = identity
        self.scrollIdentity = scrollIdentity ?? identity
        self.hostViewportWidth = viewportWidth
        self.style = style
        self.direction = direction
        self.sourceTable = sourceTable
        self.sourceAttributes = sourceAttributes
        self.syntheticRegions = sourceTable?.syntheticRegions ?? []
        self.columnEdgeHandleRows = Dictionary(
            (sourceTable?.cells ?? []).map { (Int($0.column + $0.colspan) - 1, Int($0.row)) },
            uniquingKeysWith: min
        )
        var prepared: [Int: PreparedViewerTableCell] = [:]
        func capture(_ cell: TableGridCell, width: CGFloat, content: PreparedTableCellContent) -> PreparedViewerTableCell {
            Self.captureCell(
                cell,
                content: content,
                sourceTable: sourceTable,
                style: style,
                layoutStore: layoutStore,
                retainContent: !transientCellIndices.contains(cell.sourceIndex),
                prepareContent: { prepareCellContent(cell, width).fullContent }
            )
        }
        func reused(_ cell: TableGridCell, width: CGFloat) -> PreparedViewerTableCell? {
            guard let previous = reuseCell?(cell, width) else { return nil }
            return PreparedViewerTableCell(reusing: previous, at: cell, layoutStore: layoutStore)
        }
        var firstPreparationError: ProseViewerError?
        let canonicalScale = displayScale.isFinite && displayScale > 0 ? displayScale : 1
        let grid = TableGridLayout(displayScale: canonicalScale)
        let resolvedLayout: TableLayoutResult
        if prepareCellContentWorkers.count > 1, !parallelCellIndices.isEmpty {
            prepared = Self.prepareParallelCells(
                inputs: grid.measurementInputs(record: record, viewportWidth: viewportWidth, style: style),
                scale: canonicalScale, indices: parallelCellIndices, workers: prepareCellContentWorkers,
                prepare: prepareCellContent, reuse: reused, capture: capture
            )
            firstPreparationError = record.cells.sorted { $0.sourceIndex < $1.sourceIndex }
                .compactMap { prepared[$0.sourceIndex]?.contentError }.first
            resolvedLayout = grid.relayout(
                record: record,
                viewportWidth: viewportWidth,
                style: style,
                direction: direction,
                cachedContentHeights: prepared.mapValues { $0.contentSize.height }
            )
        } else {
            let sourceCells = Dictionary(uniqueKeysWithValues: record.cells.map { ($0.sourceIndex, $0) })
            let measurementRecord = TableGridRecord(
                documentOwner: record.documentOwner,
                columns: record.columns,
                rows: record.rows,
                columnWidths: record.columnWidths,
                cells: record.cells.map {
                    TableGridCell(
                        sourceIndex: $0.sourceIndex,
                        row: $0.row,
                        column: $0.column,
                        rowspan: $0.rowspan,
                        colspan: $0.colspan,
                        contentKey: "\($0.contentKey):\($0.sourceIndex)",
                        attachmentRevision: $0.attachmentRevision
                    )
                },
                failure: record.failure,
                compatibilityDiagnostic: record.compatibilityDiagnostic
            )
            resolvedLayout = grid.layout(
                record: measurementRecord,
                viewportWidth: viewportWidth,
                style: style,
                direction: direction,
                themeDigest: themeDigest,
                fontEnvironmentRevision: fontEnvironmentRevision,
                textScale: textScale
            ) { measuredCell, width in
                guard let cell = sourceCells[measuredCell.sourceIndex] else { return nil }
                let content: PreparedViewerTableCell
                if let previous = reused(cell, width: width) { content = previous } else { content = capture(cell, width: width, content: prepareCellContent(cell, width)) }
                prepared[cell.sourceIndex] = content
                if let error = content.contentError, firstPreparationError == nil { firstPreparationError = error }
                return content.contentSize.height
            }
        }
        for cell in record.cells where prepared[cell.sourceIndex] == nil {
            guard let frame = resolvedLayout.rectangles[cell.sourceIndex] else { continue }
            let inner = max(0, frame.width - 2 * (style.cellPadding + style.borderWidth))
            let pixels = (inner * canonicalScale).rounded()
            guard pixels.isFinite, pixels >= 0, let widthPixels = Int(exactly: pixels) else { continue }
            let width = CGFloat(widthPixels) / canonicalScale
            let content: PreparedViewerTableCell
            if let previous = reused(cell, width: width) { content = previous } else { content = capture(cell, width: width, content: prepareCellContent(cell, width)) }
            if let error = content.contentError, firstPreparationError == nil { firstPreparationError = error }
            prepared[cell.sourceIndex] = content
        }
        layout = resolvedLayout
        preparationError = firstPreparationError
        let preparedCells = resolvedLayout.sourceOrder.compactMap { prepared[$0] }
        cells = preparedCells
        hasSharedCellStore = preparedCells.allSatisfy { $0.layoutStore === layoutStore }
        cellMetadataRetainedBytes = preparedCells.reduce(0) { $0 + $1.metadataRetainedBytes }
        cellIndex = ViewerTableCellIndex(cells: preparedCells, direction: direction)
    }

    init(
        identity: String,
        scrollIdentity: String? = nil,
        hostViewportWidth: CGFloat,
        style: TableStyle,
        direction: TableLayoutDirection,
        layout: TableLayoutResult,
        cells: [PreparedViewerTableCell],
        preparationError: ProseViewerError?,
        displayScale: CGFloat = UIScreen.main.scale,
        sourceTable: TableSurfaceSource? = nil,
        sourceAttributes: [String: [String: Any]] = [:]
    ) {
        self.displayScale = displayScale
        self.identity = identity
        self.scrollIdentity = scrollIdentity ?? identity
        self.hostViewportWidth = hostViewportWidth
        self.style = style
        self.direction = direction
        self.layout = layout
        let sharedStore = cells.first?.layoutStore ?? TableCellLayoutStore()
        self.layoutStore = sharedStore
        retainedByteSnapshot = .init(store: sharedStore)
        hasSharedCellStore = cells.allSatisfy { $0.layoutStore === sharedStore }
        self.cells = cells
        self.cellMetadataRetainedBytes = cells.reduce(0) { $0 + $1.metadataRetainedBytes }
        self.cellIndex = ViewerTableCellIndex(cells: cells, direction: direction)
        self.sourceTable = sourceTable
        self.sourceAttributes = sourceAttributes
        self.syntheticRegions = sourceTable?.syntheticRegions ?? []
        self.columnEdgeHandleRows = Dictionary(
            (sourceTable?.cells ?? []).map { (Int($0.column + $0.colspan) - 1, Int($0.row)) },
            uniquingKeysWith: min
        )
        self.preparationError = preparationError
    }

    static func captureCell(
        _ cell: TableGridCell, content: PreparedTableCellContent,
        sourceTable: TableSurfaceSource?, style: TableStyle, layoutStore: TableCellLayoutStore,
        retainContent: Bool = true,
        prepareContent: @escaping () -> PreparedProseLayout
    ) -> PreparedViewerTableCell {
        let sourceCell = sourceTable?.cells[cell.sourceIndex]
        let inset = style.cellPadding + style.borderWidth
        return PreparedViewerTableCell(
            sourceIndex: cell.sourceIndex,
            row: cell.row,
            column: cell.column,
            rowspan: cell.rowspan,
            colspan: cell.colspan,
            contentOrigin: CGPoint(x: inset, y: inset),
            preparedContent: content,
            isHeader: sourceCell?.header ?? false,
            attributesKey: sourceCell?.attrsKey,
            layoutStore: layoutStore,
            retainContent: retainContent,
            prepareContent: prepareContent
        )
    }

    private static func prepareParallelCells(
        inputs: [(TableGridCell, Int)], scale: CGFloat, indices: Set<Int>,
        workers: [(TableGridCell, CGFloat) -> PreparedTableCellContent],
        prepare: (TableGridCell, CGFloat) -> PreparedTableCellContent,
        reuse: (TableGridCell, CGFloat) -> PreparedViewerTableCell?,
        capture: (TableGridCell, CGFloat, PreparedTableCellContent) -> PreparedViewerTableCell
    ) -> [Int: PreparedViewerTableCell] {
        let lock = NSLock()
        let traits = UITraitCollection.current
        var prepared: [Int: PreparedViewerTableCell] = [:]
        func measure(_ input: (TableGridCell, Int), using prepare: (TableGridCell, CGFloat) -> PreparedTableCellContent) {
            let (cell, pixels) = input
            let width = CGFloat(pixels) / scale
            var content: PreparedViewerTableCell!
            traits.performAsCurrent {
                content = reuse(cell, width) ?? capture(cell, width, prepare(cell, width))
            }
            lock.lock()
            prepared[cell.sourceIndex] = content
            lock.unlock()
        }
        for input in inputs where !indices.contains(input.0.sourceIndex) { measure(input, using: prepare) }
        DispatchQueue.concurrentPerform(iterations: workers.count) { worker in
            let start = inputs.count * worker / workers.count
            let end = inputs.count * (worker + 1) / workers.count
            for index in start..<end where indices.contains(inputs[index].0.sourceIndex) {
                measure(inputs[index], using: workers[worker])
            }
        }
        return prepared
    }

    private init(
        replacing previous: ViewerTableSurface,
        layout: TableLayoutResult,
        cells: [PreparedViewerTableCell],
        metadataBytes: Int,
        reuseIndex: Bool,
        sourceTable: TableSurfaceSource?,
        sourceAttributes: [String: [String: Any]]
    ) {
        identity = previous.identity
        scrollIdentity = previous.scrollIdentity
        hostViewportWidth = previous.hostViewportWidth
        style = previous.style
        direction = previous.direction
        displayScale = previous.displayScale
        layoutStore = previous.layoutStore
        retainedByteSnapshot = .init(store: previous.layoutStore)
        hasSharedCellStore = previous.hasSharedCellStore || cells.allSatisfy { $0.layoutStore === previous.layoutStore }
        self.layout = layout
        self.cells = cells
        cellMetadataRetainedBytes = metadataBytes
        cellIndex = reuseIndex ? previous.cellIndex : ViewerTableCellIndex(cells: cells, direction: direction)
        self.sourceTable = sourceTable
        self.sourceAttributes = sourceAttributes
        syntheticRegions = sourceTable?.syntheticRegions ?? []
        columnEdgeHandleRows = previous.columnEdgeHandleRows
        preparationError = cells.first(where: { $0.contentError != nil })?.contentError
    }

    func replacingCells(
        _ contents: [Int: PreparedProseLayout],
        contentHeights: [Int: CGFloat],
        sourceTable: TableSurfaceSource? = nil,
        sourceAttributes: [String: [String: Any]]? = nil,
        prepareCell: ((TableGridCell, CGFloat) -> PreparedProseLayout)? = nil
    ) -> ViewerTableSurface {
        let source = sourceTable ?? self.sourceTable
        var updated = cells
        var metadataBytes = cellMetadataRetainedBytes
        var reuseIndex = true
        var heightsUnchanged = contentHeights.allSatisfy { index, height in
            cell(sourceIndex: index)?.contentSize.height == height
        }
        for (sourceIndex, content) in contents {
            guard let index = cellIndex.bySourceIndex[sourceIndex] else { continue }
            let cell = cells[index]
            let replacement = PreparedViewerTableCell(
                sourceIndex: cell.sourceIndex,
                row: cell.row,
                column: cell.column,
                rowspan: cell.rowspan,
                colspan: cell.colspan,
                contentOrigin: cell.contentOrigin,
                content: content,
                isHeader: source?.cells[cell.sourceIndex].header ?? cell.isHeader,
                attributesKey: source?.cells[cell.sourceIndex].attrsKey ?? cell.attributesKey,
                layoutStore: layoutStore,
                prepareContent: prepareCell.map { prepare in
                    let gridCell = TableGridCell(
                        sourceIndex: cell.sourceIndex,
                        row: cell.row,
                        column: cell.column,
                        rowspan: cell.rowspan,
                        colspan: cell.colspan,
                        contentKey: content.key.semanticKey
                    )
                    let width = content.size.width
                    return { prepare(gridCell, width) }
                }
            )
            updated[index] = replacement
            metadataBytes += replacement.metadataRetainedBytes - cell.metadataRetainedBytes
            reuseIndex = reuseIndex && replacement.hasAtoms == cell.hasAtoms && replacement.hasNestedTables == cell.hasNestedTables
            heightsUnchanged = heightsUnchanged && (contentHeights[sourceIndex] ?? content.size.height) == cell.contentSize.height
        }
        let next: TableLayoutResult
        // The caller certifies a content-only delta with unchanged cell positions and spans.
        if heightsUnchanged, layout.failure == nil,
           source?.rows == self.sourceTable?.rows, source?.columns == self.sourceTable?.columns,
           source?.columnWidths == self.sourceTable?.columnWidths, source?.failure == nil {
            next = layout
        } else {
            let record = source.map { TableGridRecord(table: $0, documentOwner: identity) }
                ?? TableGridRecord(
                    documentOwner: identity,
                    columns: layout.columnWidths.count,
                    rows: layout.rowOffsets.count - 1,
                    columnWidths: layout.columnWidths.map { $0 },
                    cells: updated.map { TableGridCell(
                        sourceIndex: $0.sourceIndex,
                        row: $0.row,
                        column: $0.column,
                        rowspan: $0.rowspan,
                        colspan: $0.colspan,
                        contentKey: $0.contentKey.semanticKey
                    ) }
                )
            let heights = Dictionary(uniqueKeysWithValues: updated.map {
                ($0.sourceIndex, contentHeights[$0.sourceIndex] ?? $0.contentSize.height)
            })
            next = TableGridLayout(displayScale: displayScale).relayout(
                record: record, viewportWidth: hostViewportWidth, style: style, direction: direction,
                cachedContentHeights: heights
            )
        }
        return ViewerTableSurface(
            replacing: self,
            layout: next,
            cells: updated,
            metadataBytes: metadataBytes,
            reuseIndex: reuseIndex,
            sourceTable: source,
            sourceAttributes: sourceAttributes ?? self.sourceAttributes
        )
    }

    func parentImageAttachments(offset: Int, tableOrigin: CGPoint) -> [ViewerImageAttachment] {
        var nextOrdinal = offset
        var attachments: [ViewerImageAttachment] = []
        var pendingSteps: [() -> Void] = []
        func append(_ layout: PreparedProseLayout, at origin: CGPoint) {
            var attachmentsByID: [String: Int] = [:]
            for (index, attachment) in layout.imageAttachments.enumerated() {
                attachmentsByID[attachment.id] = index
            }
            var appended = Set<Int>()
            func appendAttachment(_ index: Int) {
                guard appended.insert(index).inserted else { return }
                let attachment = layout.imageAttachments[index]
                attachments.append(ViewerImageAttachment(
                    ordinal: nextOrdinal,
                    id: attachment.id,
                    source: attachment.source,
                    bounds: attachment.bounds.offsetBy(dx: origin.x, dy: origin.y),
                    declaredSize: attachment.declaredSize
                ))
                nextOrdinal += 1
            }
            func appendBlocks(from firstBlockIndex: Int) {
                for blockIndex in firstBlockIndex..<layout.blocks.count {
                    let block = layout.blocks[blockIndex]
                    if let attachment = block.imageAttachment, let index = attachmentsByID.removeValue(forKey: attachment.id) {
                        appendAttachment(index)
                    }
                    guard let nested = block.tableSurface else { continue }
                    let tableBounds = block.tableBounds ?? block.bounds
                    let nestedOrigin = CGPoint(x: origin.x + tableBounds.minX, y: origin.y + tableBounds.minY)
                    let imageCells = nested.cells.filter(\.hasImages)
                    guard !imageCells.isEmpty else { continue }
                    pendingSteps.append { appendBlocks(from: blockIndex + 1) }
                    appendCells(imageCells, of: nested, at: nestedOrigin)
                    return
                }
                for index in layout.imageAttachments.indices { appendAttachment(index) }
            }
            appendBlocks(from: 0)
        }
        func appendCells(_ imageCells: [PreparedViewerTableCell], of surface: ViewerTableSurface, at origin: CGPoint) {
            for cell in imageCells.reversed() {
                let frame = surface.frame(ofCell: cell)
                pendingSteps.append {
                    append(cell.content, at: CGPoint(
                        x: origin.x + frame.minX + cell.contentOrigin.x,
                        y: origin.y + frame.minY + cell.contentOrigin.y
                    ))
                }
            }
        }
        appendCells(cells.filter(\.hasImages), of: self, at: tableOrigin)
        while let step = pendingSteps.popLast() { step() }
        return attachments
    }

    func visibleCells(in viewport: CGRect, horizontalOffset: CGFloat = 0) -> [PreparedViewerTableCell] {
        cells(intersecting: viewport.offsetBy(dx: horizontalOffset, dy: 0))
    }

    func cells(intersecting rect: CGRect) -> [PreparedViewerTableCell] {
        cellIndex.indexes(intersecting: rect, in: self).map { cells[$0] }
    }

    var hasAtoms: Bool { !cellIndex.atomCells.isEmpty }

    func presentationCells(intersecting window: CGRect) -> [PreparedViewerTableCell] {
        Set(cellIndex.indexes(intersecting: window, in: self)).union(cellIndex.atomCells).sorted().map { cells[$0] }
    }

    var nestedTableCells: [PreparedViewerTableCell] {
        cellIndex.nestedTableCells.map { cells[$0] }
    }

    func cell(sourceIndex: Int) -> PreparedViewerTableCell? {
        cellIndex.bySourceIndex[sourceIndex].map { cells[$0] }
    }

    func frame(ofCell cell: PreparedViewerTableCell) -> CGRect {
        let x = layout.columnOffsets[cell.column]
        let width = layout.columnOffsets[cell.column + cell.colspan] - x
        let y = layout.rowOffsets[cell.row]
        return CGRect(
            x: tablePhysicalX(
                logicalX: x,
                width: width,
                totalWidth: layout.contentSize.width,
                rtl: direction == .rightToLeft
            ),
            y: y,
            width: width,
            height: layout.rowOffsets[cell.row + cell.rowspan] - y
        )
    }

}

private struct ViewerTableCellIndex {
    private struct Band {
        let row: Int
        let cells: [Int]
    }

    private let bands: [Band]
    private let spanning: [Int]
    let nestedTableCells: [Int]
    let atomCells: [Int]
    let bySourceIndex: [Int: Int]

    init(cells: [PreparedViewerTableCell], direction: TableLayoutDirection) {
        spanning = cells.indices.filter { cells[$0].rowspan > 1 || cells[$0].colspan > 1 }
        let slotted = cells.indices.filter { cells[$0].rowspan == 1 && cells[$0].colspan == 1 }
        let rows = Dictionary(grouping: slotted, by: { cells[$0].row })
        bands = rows.keys.sorted().map { row in
            Band(row: row, cells: rows[row, default: []].sorted {
                direction == .rightToLeft ? cells[$0].column > cells[$1].column : cells[$0].column < cells[$1].column
            })
        }
        nestedTableCells = cells.indices.filter { cells[$0].hasNestedTables }
        atomCells = cells.indices.filter { cells[$0].hasAtoms }
        bySourceIndex = Dictionary(cells.indices.map { (cells[$0].sourceIndex, $0) }, uniquingKeysWith: min)
    }

    func indexes(intersecting rect: CGRect, in surface: ViewerTableSurface) -> [Int] {
        guard !rect.isNull, !rect.isEmpty else { return [] }
        func frame(_ index: Int) -> CGRect { surface.frame(ofCell: surface.cells[index]) }
        var result = spanning.filter { frame($0).intersects(rect) }
        let firstBand = Self.partition(bands.count) { surface.layout.rowOffsets[bands[$0].row + 1] > rect.minY }
        for band in bands[firstBand...] {
            guard surface.layout.rowOffsets[band.row] < rect.maxY else { break }
            let firstCell = Self.partition(band.cells.count) { frame(band.cells[$0]).maxX > rect.minX }
            for index in band.cells[firstCell...] {
                let cellFrame = frame(index)
                guard cellFrame.minX < rect.maxX else { break }
                if cellFrame.intersects(rect) { result.append(index) }
            }
        }
        return result.sorted()
    }

    private static func partition(_ count: Int, isAfter: (Int) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if isAfter(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

final class ViewerTablePresentationOwner {
    private static let mapRetainedBytes = 48
    private static let entryRetainedBytes = 80 + MemoryLayout<CGFloat>.stride
    private struct Position {
        let column: Int
        let withinColumn: CGFloat
        var physicalOverscroll: CGFloat = 0
    }
    private var positions: [String: Position] = [:]
    private var pinnedStores: [ObjectIdentifier: (store: TableCellLayoutStore, keys: Set<ProseLayoutKey>)] = [:]

    deinit {
        for entry in pinnedStores.values { entry.keys.forEach(entry.store.unpin) }
    }

    func retainCells(_ cells: [ViewerTablePresentedCell]) {
        var next: [ObjectIdentifier: (store: TableCellLayoutStore, keys: Set<ProseLayoutKey>)] = [:]
        for cell in cells {
            let store = cell.cell.layoutStore
            let identifier = ObjectIdentifier(store)
            if next[identifier] == nil { next[identifier] = (store, []) }
            next[identifier]?.keys.insert(cell.cell.contentKey)
        }
        for (identifier, entry) in pinnedStores {
            for key in entry.keys.subtracting(next[identifier]?.keys ?? []) { entry.store.unpin(key) }
        }
        for (identifier, entry) in next {
            for key in entry.keys.subtracting(pinnedStores[identifier]?.keys ?? []) { entry.store.pin(key) }
        }
        for cell in cells where cell.cell.cachedContent == nil { cell.cell.layoutStore.insert(cell.content, for: cell.cell.contentKey) }
        pinnedStores = next
    }

    var retainedBytes: Int {
        guard !positions.isEmpty else { return 0 }
        return positions.reduce(Self.mapRetainedBytes) { total, entry in
            let keyBytes = entry.key.utf16.count.multipliedReportingOverflow(by: 2)
            let entryBytes = keyBytes.overflow ? Int.max : Self.saturatingAdd(keyBytes.partialValue, Self.entryRetainedBytes)
            return Self.saturatingAdd(total, entryBytes)
        }
    }

    func logicalOffset(for surface: ViewerTableSurface) -> CGFloat {
        guard let position = positions[surface.scrollIdentity] else { return 0 }
        let leading = surface.layout.columnWidths.prefix(position.column).reduce(CGFloat.zero, +)
        return clamp(leading + position.withinColumn, for: surface)
    }

    func setLogicalOffset(_ offset: CGFloat, for surface: ViewerTableSurface) {
        var remaining = clamp(offset, for: surface)
        for (column, width) in surface.layout.columnWidths.enumerated() {
            if remaining < width || column == surface.layout.columnWidths.count - 1 {
                positions[surface.scrollIdentity] = Position(column: column, withinColumn: remaining)
                return
            }
            remaining -= width
        }
    }

    func setPhysicalOverscroll(_ offset: CGFloat, for surface: ViewerTableSurface) {
        guard offset.isFinite else { return }
        var position = positions[surface.scrollIdentity] ?? Position(column: 0, withinColumn: 0)
        position.physicalOverscroll = offset
        positions[surface.scrollIdentity] = position
    }

    func retain(surfaces: [ViewerTableSurface]) {
        let live = Set(surfaces.map(\.scrollIdentity))
        positions = positions.filter { live.contains($0.key) }
        for surface in surfaces where positions[surface.scrollIdentity] != nil {
            setLogicalOffset(logicalOffset(for: surface), for: surface)
        }
    }

    func physicalOffset(for surface: ViewerTableSurface) -> CGFloat {
        let logical = logicalOffset(for: surface)
        let maximum = maximumOffset(for: surface)
        let clamped = surface.direction == .rightToLeft ? maximum - logical : logical
        return clamped + (positions[surface.scrollIdentity]?.physicalOverscroll ?? 0)
    }

    private func clamp(_ offset: CGFloat, for surface: ViewerTableSurface) -> CGFloat {
        guard offset.isFinite else { return 0 }
        return min(max(0, offset), maximumOffset(for: surface))
    }

    private func maximumOffset(for surface: ViewerTableSurface) -> CGFloat {
        let value = surface.bounds.width - surface.hostViewportWidth
        return value.isFinite ? max(0, value) : 0
    }

    private static func saturatingAdd(_ left: Int, _ right: Int) -> Int {
        guard left <= Int.max - right else { return Int.max }
        return left + right
    }
}

enum ViewerTablePresentationViewport {
    case unknown
    case known(CGRect)

    var window: CGRect? {
        guard case let .known(rect) = self, rect.width > 0, rect.height > 0,
              rect.width.isFinite, rect.height.isFinite
        else { return nil }
        return rect.insetBy(dx: -rect.width, dy: -rect.height)
    }
}

struct ViewerTablePresentedBlock {
    let layout: PreparedProseLayout
    let block: PreparedProseBlock
    let origin: CGPoint
    let clip: CGRect
}

struct ViewerTablePresentedLayout {
    let layout: PreparedProseLayout
    let origin: CGPoint
    let clip: CGRect
}

struct ViewerTableCellGeometry {
    let surface: ViewerTableSurface
    let bounds: CGRect
    let contentBounds: CGRect
    let clip: CGRect
}

struct ViewerTablePresentedCell {
    let surface: ViewerTableSurface
    let cell: PreparedViewerTableCell
    let sourceIndex: Int
    let content: PreparedProseLayout
    let bounds: CGRect
    let contentBounds: CGRect
    let clip: CGRect
}

struct ViewerTablePresentedTable {
    let surface: ViewerTableSurface
    let bounds: CGRect
    let clip: CGRect
    let parentScrollIdentity: String?
}

struct ViewerTablePresentedImage {
    let attachment: ViewerImageAttachment
    let sourceIdentity: String
    let bounds: CGRect
    let clip: CGRect
    let layout: PreparedProseLayout
    let block: PreparedProseBlock?
}

struct ViewerTablePresentedAtom {
    let atom: PreparedProseAtomSlot
    let sourceIdentity: String
    let bounds: CGRect
    let clip: CGRect
    let layout: PreparedProseLayout
    let block: PreparedProseBlock
}

struct ViewerTablePresentedInteraction {
    let interaction: PreparedProseInteraction
    let sourceIdentity: String
    let rects: [CGRect]
    let clip: CGRect
    let layout: PreparedProseLayout
}

struct ViewerTablePresentedAccessibilityNode {
    let node: PreparedProseAccessibilityNode
    let sourceIdentity: String
    let interactionSourceIdentity: String?
    let rects: [CGRect]
    let clip: CGRect
    let layout: PreparedProseLayout
}

struct ViewerTablePresentationSnapshot {
    let layouts: [ViewerTablePresentedLayout]
    let blocks: [ViewerTablePresentedBlock]
    let tables: [ViewerTablePresentedTable]
    let cells: [ViewerTablePresentedCell]
    let mountedCells: [ViewerTablePresentedCell]
    let images: [ViewerTablePresentedImage]
    let atoms: [ViewerTablePresentedAtom]
    let interactions: [ViewerTablePresentedInteraction]
    let accessibilityNodes: [ViewerTablePresentedAccessibilityNode]
}

enum ViewerTablePresentation {
    static func geometry(
        _ cell: PreparedViewerTableCell,
        in table: ViewerTablePresentedTable,
        owner: ViewerTablePresentationOwner
    ) -> ViewerTableCellGeometry {
        let contentOrigin = CGPoint(x: table.bounds.minX - owner.physicalOffset(for: table.surface), y: table.bounds.minY)
        return geometry(cell, of: table.surface, contentOrigin: contentOrigin, clip: table.clip)
    }

    private static func geometry(
        _ cell: PreparedViewerTableCell,
        of surface: ViewerTableSurface,
        contentOrigin: CGPoint,
        clip: CGRect
    ) -> ViewerTableCellGeometry {
        let cellBounds = surface.frame(ofCell: cell).offsetBy(dx: contentOrigin.x, dy: contentOrigin.y)
        let childOrigin = CGPoint(x: cellBounds.minX + cell.contentOrigin.x, y: cellBounds.minY + cell.contentOrigin.y)
        return ViewerTableCellGeometry(
            surface: surface,
            bounds: cellBounds,
            contentBounds: CGRect(origin: childOrigin, size: cell.contentSize),
            clip: clip
        )
    }

    static func present(
        _ cell: PreparedViewerTableCell,
        in table: ViewerTablePresentedTable,
        owner: ViewerTablePresentationOwner
    ) -> ViewerTablePresentedCell {
        present(cell, geometry: geometry(cell, in: table, owner: owner))
    }

    private static func present(
        _ cell: PreparedViewerTableCell,
        of surface: ViewerTableSurface,
        contentOrigin: CGPoint,
        clip: CGRect
    ) -> ViewerTablePresentedCell {
        present(cell, geometry: geometry(cell, of: surface, contentOrigin: contentOrigin, clip: clip))
    }

    private static func present(
        _ cell: PreparedViewerTableCell,
        geometry: ViewerTableCellGeometry
    ) -> ViewerTablePresentedCell {
        ViewerTablePresentedCell(
            surface: geometry.surface,
            cell: cell,
            sourceIndex: cell.sourceIndex,
            content: cell.content,
            bounds: geometry.bounds,
            contentBounds: geometry.contentBounds,
            clip: geometry.clip
        )
    }

    static func surfaces(in root: PreparedProseLayout) -> [ViewerTableSurface] {
        var surfaces: [ViewerTableSurface] = []
        var pending = Array(root.blocks.compactMap(\.tableSurface).reversed())
        while let surface = pending.popLast() {
            surfaces.append(surface)
            pending.append(contentsOf: surface.nestedTableCells.flatMap { $0.content.blocks.compactMap(\.tableSurface) }.reversed())
        }
        return surfaces
    }

    private static func presentTable(
        _ surface: ViewerTableSurface,
        tableBounds: CGRect,
        origin: CGPoint,
        clip: CGRect,
        parentScrollIdentity: String?
    ) -> ViewerTablePresentedTable {
        let hostOrigin = CGPoint(x: origin.x + tableBounds.minX, y: origin.y + tableBounds.minY)
        let hostWidth = min(surface.hostViewportWidth, surface.bounds.width)
        let hostBounds = CGRect(origin: hostOrigin, size: CGSize(width: hostWidth, height: surface.bounds.height))
        return ViewerTablePresentedTable(
            surface: surface,
            bounds: hostBounds,
            clip: clip.intersection(hostBounds),
            parentScrollIdentity: parentScrollIdentity
        )
    }

    static func rootTables(in root: PreparedProseLayout) -> [ViewerTablePresentedTable] {
        root.blocks.compactMap { block in
            guard let surface = block.tableSurface, let tableBounds = block.tableBounds else { return nil }
            return presentTable(
                surface,
                tableBounds: tableBounds,
                origin: .zero,
                clip: .infinite,
                parentScrollIdentity: nil
            )
        }
    }

    static func contentAccessibilityNodes(
        of cell: ViewerTablePresentedCell,
        owner: ViewerTablePresentationOwner
    ) -> [ViewerTablePresentedAccessibilityNode] {
        project(
            layout: cell.content,
            owner: owner,
            window: nil,
            origin: cell.contentBounds.origin,
            clip: cell.clip.intersection(cell.contentBounds),
            parentScrollIdentity: cell.surface.scrollIdentity
        ).accessibilityNodes
    }

    static func project(
        layout root: PreparedProseLayout,
        owner: ViewerTablePresentationOwner,
        viewport: ViewerTablePresentationViewport
    ) -> ViewerTablePresentationSnapshot {
        let window: CGRect?
        switch viewport {
        case .unknown: window = nil
        case .known: window = viewport.window ?? .null
        }
        let snapshot = project(
            layout: root,
            owner: owner,
            window: window,
            origin: .zero,
            clip: .infinite,
            parentScrollIdentity: nil
        )
        owner.retainCells(snapshot.cells)
        return snapshot
    }

    private static func project(
        layout root: PreparedProseLayout,
        owner: ViewerTablePresentationOwner,
        window: CGRect?,
        origin rootOrigin: CGPoint,
        clip rootClip: CGRect,
        parentScrollIdentity rootParent: String?
    ) -> ViewerTablePresentationSnapshot {
        var layouts: [ViewerTablePresentedLayout] = []
        var blocks: [ViewerTablePresentedBlock] = []
        var tables: [ViewerTablePresentedTable] = []
        var cells: [ViewerTablePresentedCell] = []
        var images: [ViewerTablePresentedImage] = []
        var atoms: [ViewerTablePresentedAtom] = []
        var interactions: [ViewerTablePresentedInteraction] = []
        var accessibilityNodes: [ViewerTablePresentedAccessibilityNode] = []
        let canonicalAttachments = Dictionary(uniqueKeysWithValues: root.imageAttachments.map { ($0.id, $0) })
        var emittedImages = Set<String>()
        var pendingSteps: [() -> Void] = []

        func transformed(_ rect: CGRect, by origin: CGPoint) -> CGRect {
            rect.offsetBy(dx: origin.x, dy: origin.y)
        }
        func appendLayout(
            _ layout: PreparedProseLayout,
            origin: CGPoint,
            clip: CGRect,
            parentScrollIdentity: String?
        ) {
            layouts.append(ViewerTablePresentedLayout(layout: layout, origin: origin, clip: clip))
            var emittedInteractions = Set<Int>()
            var emittedAccessibility = Set<Int>()
            let interactionsByBlock = Dictionary(grouping: layout.interactions.indices.compactMap { index in
                layout.interactions[index].sourceBlockIndex.map { ($0, index) }
            }, by: { $0.0 })
            let accessibilityByBlock = Dictionary(grouping: layout.accessibilityNodes.indices.compactMap { index in
                layout.accessibilityNodes[index].sourceBlockIndex.map { ($0, index) }
            }, by: { $0.0 })

            func appendInteraction(_ index: Int) {
                guard layout.interactions.indices.contains(index), emittedInteractions.insert(index).inserted else { return }
                let interaction = layout.interactions[index]
                interactions.append(ViewerTablePresentedInteraction(
                    interaction: interaction,
                    sourceIdentity: "\(layout.key.semanticKey):interaction:\(index)",
                    rects: interaction.rects.map { transformed($0, by: origin) },
                    clip: clip,
                    layout: layout
                ))
            }

            func appendAccessibility(_ index: Int) {
                guard layout.accessibilityNodes.indices.contains(index), emittedAccessibility.insert(index).inserted else { return }
                let node = layout.accessibilityNodes[index]
                let interactionIdentity = node.interactionIndex.map { "\(layout.key.semanticKey):interaction:\($0)" }
                accessibilityNodes.append(ViewerTablePresentedAccessibilityNode(
                    node: node,
                    sourceIdentity: "\(layout.key.semanticKey):accessibility:\(index)",
                    interactionSourceIdentity: interactionIdentity,
                    rects: node.rects.map { transformed($0, by: origin) },
                    clip: clip,
                    layout: layout
                ))
            }

            func appendBlocks(from firstBlockIndex: Int) {
                for blockIndex in firstBlockIndex..<layout.blocks.count {
                    let block = layout.blocks[blockIndex]
                    blocks.append(ViewerTablePresentedBlock(layout: layout, block: block, origin: origin, clip: clip))
                    if let attachment = block.imageAttachment, emittedImages.insert(attachment.id).inserted {
                        images.append(ViewerTablePresentedImage(
                            attachment: canonicalAttachments[attachment.id] ?? attachment,
                            sourceIdentity: "\(layout.key.semanticKey):image:\(attachment.id)",
                            bounds: transformed(attachment.bounds, by: origin),
                            clip: clip,
                            layout: layout,
                            block: block
                        ))
                    }
                    if let atom = block.atomSlot {
                        atoms.append(ViewerTablePresentedAtom(
                            atom: atom,
                            sourceIdentity: "\(layout.key.semanticKey):atom:\(atom.nodeType):\(atom.docPos)",
                            bounds: transformed(atom.bounds, by: origin),
                            clip: clip,
                            layout: layout,
                            block: block
                        ))
                    }
                    for (_, index) in interactionsByBlock[blockIndex] ?? [] { appendInteraction(index) }
                    for (_, index) in accessibilityByBlock[blockIndex] ?? [] { appendAccessibility(index) }
                    guard let surface = block.tableSurface, let tableBounds = block.tableBounds else { continue }
                    let table = presentTable(
                        surface,
                        tableBounds: tableBounds,
                        origin: origin,
                        clip: clip,
                        parentScrollIdentity: parentScrollIdentity
                    )
                    tables.append(table)
                    let hostClip = table.clip
                    let contentOrigin = CGPoint(x: table.bounds.minX - owner.physicalOffset(for: surface), y: table.bounds.minY)
                    let windowCells = window.map {
                        surface.presentationCells(intersecting: $0.offsetBy(dx: -contentOrigin.x, dy: -contentOrigin.y))
                    } ?? surface.cells
                    guard !windowCells.isEmpty else { continue }
                    pendingSteps.append { appendBlocks(from: blockIndex + 1) }
                    for cell in windowCells.reversed() {
                        pendingSteps.append {
                            let presented = present(cell, of: surface, contentOrigin: contentOrigin, clip: hostClip)
                            cells.append(presented)
                            appendLayout(
                                presented.content,
                                origin: presented.contentBounds.origin,
                                clip: hostClip.intersection(presented.contentBounds),
                                parentScrollIdentity: surface.scrollIdentity
                            )
                        }
                    }
                    return
                }
                for attachment in layout.imageAttachments where emittedImages.insert(attachment.id).inserted {
                    images.append(ViewerTablePresentedImage(
                        attachment: canonicalAttachments[attachment.id] ?? attachment,
                        sourceIdentity: "\(layout.key.semanticKey):image:\(attachment.id)",
                        bounds: transformed(attachment.bounds, by: origin),
                        clip: clip,
                        layout: layout,
                        block: nil
                    ))
                }
                for index in layout.interactions.indices { appendInteraction(index) }
                for index in layout.accessibilityNodes.indices { appendAccessibility(index) }
            }
            appendBlocks(from: 0)
        }

        appendLayout(root, origin: rootOrigin, clip: rootClip, parentScrollIdentity: rootParent)
        while let step = pendingSteps.popLast() { step() }
        let mountedCells = window.map { window in cells.filter { $0.bounds.intersects(window) } } ?? cells
        return ViewerTablePresentationSnapshot(
            layouts: layouts,
            blocks: blocks,
            tables: tables,
            cells: cells,
            mountedCells: mountedCells,
            images: images,
            atoms: atoms,
            interactions: interactions,
            accessibilityNodes: accessibilityNodes
        )
    }
}
