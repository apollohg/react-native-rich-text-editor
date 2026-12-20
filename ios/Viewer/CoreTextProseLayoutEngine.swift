import CoreText
import UIKit

let preparedAtomAttribute = NSAttributedString.Key("PREPPreparedAtom")
/// Core Text has no strikethrough attribute. This marks a shaped run so its
/// immutable strike rectangle can be prepared from Core Text's own metrics.
let preparedStrikeAttribute = NSAttributedString.Key("PREPPreparedStrike")

final class CoreTextProseLayoutEngine {
    private static let paragraphSeparators: Set<unichar> = [0x000A, 0x000D, 0x2029]
    private static let lineSeparator: unichar = 0x2028
    private static let firstStrongRightToLeft = try? NSRegularExpression(
        pattern: #"^[^\p{bc=L}\p{bc=R}\p{bc=AL}]*[\p{bc=R}\p{bc=AL}]"#
    )
    private static let firstPrintableASCII: UInt8 = 0x20
    private static let lastPrintableASCII: UInt8 = 0x7E
    static let maxTablePreparationWorkers = 4
    var tablePreparationWorkerLimit = maxTablePreparationWorkers
    var allowsTransientCellMeasurement = false
    var accessibilityEndpointReadObserverForTesting: (() -> Void)?
    var plainTextTemplateBuildObserverForTesting: ((NSAttributedString) -> Void)?
    var tableCellLayoutObserverForTesting: ((Int, PreparedProseLayout) -> Void)?
    var tableCellPreparationObserver: ((Int, String) -> Void)?
    var tableCellShapeBuildObserver: ((Int) -> Void)?
    var tableCellBindingObserver: ((Int) -> Void)?
    var incrementalTableSurface: ((String) -> (ViewerTableSurface, IndexSet)?)?
    var tableCellShapeContextProvider: ((Bool) -> PreparedCellShapeBuildContext)?
    var tableIncrementalRelayoutObserver: (() -> Void)?
    var reusableTableCell: ((TableSurfaceCell, Int) -> PreparedViewerTableCell?)?
    var reusableTableCellStore: TableCellLayoutStore?

    private struct TablePreparationPlan {
        var indices = Set<Int>()
        var transientIndices = Set<Int>()
        var contexts: [PreparedCellShapeBuildContext] = []
        var textPreparations: [PlainTextPreparation] = []
        var prepare: [(TableGridCell, CGFloat) -> PreparedTableCellContent] = []
    }

    private func tablePreparationPlan(
        document: ViewerDocument, table: TableSurfaceSource, tableKey: String,
        theme: PreparedProseTheme, cellMode: Bool, context: PreparedCellShapeBuildContext?,
        prepare: @escaping (TableGridCell, CGFloat, CoreTextProseLayoutEngine, PreparedCellShapeBuildContext?, Bool, PlainTextPreparation?) -> PreparedTableCellContent
    ) -> TablePreparationPlan {
        var result = TablePreparationPlan()
        let count = min(
            Self.maxTablePreparationWorkers,
            max(1, tablePreparationWorkerLimit),
            max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
        )
        guard !cellMode, theme.codeHighlighting == nil, reusableTableCell == nil else { return result }
        let frequencies = Dictionary(table.cells.map { ($0.contentKey, 1) }, uniquingKeysWith: +)
        let exceedsResidentCapacity = table.cells.count > TableCellLayoutStore.maximumResidentLayouts
        for source in table.cells {
            let unique = frequencies[source.contentKey] == 1
            guard context == nil || unique,
                  document.cellSupportsBackgroundPreparation(source, in: tableKey) else { continue }
            if exceedsResidentCapacity && unique { result.transientIndices.insert(source.sourceIndex) }
            if count > 1 { result.indices.insert(source.sourceIndex) }
        }
        guard !result.indices.isEmpty else { return result }
        let transientIndices = result.transientIndices
        let observerLock = NSRecursiveLock()
        for _ in 0..<count {
            let worker = CoreTextProseLayoutEngine()
            worker.tablePreparationWorkerLimit = 1
            worker.allowsTransientCellMeasurement = allowsTransientCellMeasurement
            worker.accessibilityEndpointReadObserverForTesting = {
                observerLock.lock(); defer { observerLock.unlock() }
                self.accessibilityEndpointReadObserverForTesting?()
            }
            worker.plainTextTemplateBuildObserverForTesting = { template in
                observerLock.lock(); defer { observerLock.unlock() }
                self.plainTextTemplateBuildObserverForTesting?(template)
            }
            worker.tableCellPreparationObserver = { index, contentKey in
                observerLock.lock(); defer { observerLock.unlock() }
                self.tableCellPreparationObserver?(index, contentKey)
            }
            worker.tableCellShapeBuildObserver = { index in
                observerLock.lock(); defer { observerLock.unlock() }
                self.tableCellShapeBuildObserver?(index)
            }
            worker.tableCellBindingObserver = { index in
                observerLock.lock(); defer { observerLock.unlock() }
                self.tableCellBindingObserver?(index)
            }
            worker.tableCellLayoutObserverForTesting = { index, layout in
                observerLock.lock(); defer { observerLock.unlock() }
                self.tableCellLayoutObserverForTesting?(index, layout)
            }
            let workerContext = context?.fork()
            if let workerContext { result.contexts.append(workerContext) }
            let textPreparation = PlainTextPreparation()
            result.textPreparations.append(textPreparation)
            result.prepare.append { [weak textPreparation] cell, width in
                prepare(cell, width, worker, workerContext, !transientIndices.contains(cell.sourceIndex), textPreparation)
            }
        }
        return result
    }

    final class HighlightingScope {
        let configuration: NativeCodeHighlightConfiguration
        let generation: String
        private var identifiers: [String: Int] = [:]
        private(set) var blocks: [NativeCodeHighlightBlock] = []

        init(configuration: NativeCodeHighlightConfiguration, generation: String) {
            self.configuration = configuration
            self.generation = generation
        }

        func preassign(document: ViewerDocument) {
            document.forEachBlockInSourceOrder(register(document:index:block:))
        }

        func scoped(to document: ViewerDocument) -> HighlightingScope {
            let scoped = HighlightingScope(configuration: configuration, generation: generation)
            document.forEachBlockInSourceOrder { document, index, _ in
                let key = identifier(document: document, index: index)
                scoped.identifiers[key] = identifiers[key]
            }
            return scoped
        }

        func start(document: ViewerDocument, index: Int, block: ViewerBlock) -> Int? {
            guard EditorStyleSheet.element(block.nodeType) == "codeBlock" else { return nil }
            return identifiers[identifier(document: document, index: index)]
        }

        private func register(document: ViewerDocument, index: Int, block: ViewerBlock) {
            guard EditorStyleSheet.element(block.nodeType) == "codeBlock" else { return }
            let identifier = identifier(document: document, index: index)
            guard identifiers[identifier] == nil else { return }
            let text = block.inlines.compactMap { inline -> String? in
                if case let .text(value, _) = inline { return value }
                return nil
            }.joined()
            let start = blocks.count
            identifiers[identifier] = start
            blocks.append(NativeCodeHighlightBlock(start: start, text: text, language: block.language))
        }

        private func identifier(document: ViewerDocument, index: Int) -> String {
            "\(document.semanticKey):\(index)"
        }

        var request: PreparedViewerHighlightingRequest {
            PreparedViewerHighlightingRequest(configuration: configuration, generation: generation, blocks: blocks)
        }
    }
    /// UIFont and CTFont are toll-free bridged. Recreating a system font from
    /// UIFont.fontName is not equivalent on current iOS releases: private
    /// .SFUI names are not valid public Core Text PostScript names.
    static func coreTextFont(from font: UIFont) -> CTFont {
        font as CTFont
    }

    private enum PreparationStep {
        case complete(PreparedProseLayout?)
        case pending((PreparationQueue, @escaping () -> Void) -> Void)
    }

    private typealias Preparation = AnyIterator<PreparationStep>

    private final class PreparationQueue {
        let textPreparation: PlainTextPreparation
        private var pending: [() -> Void] = []

        init(textPreparation: PlainTextPreparation = PlainTextPreparation()) {
            self.textPreparation = textPreparation
        }

        func prepare(_ preparation: Preparation, completion: @escaping (PreparedProseLayout?) -> Void) {
            pending.append {
                guard let step = preparation.next() else { preconditionFailure("Preparation ended without a result") }
                switch step {
                case let .complete(layout): completion(layout)
                case let .pending(work):
                    // Resume through the queue rather than growing the native call stack.
                    work(self) { self.prepare(preparation, completion: completion) }
                }
            }
        }

        func run() {
            while let work = pending.popLast() { work() }
        }
    }

    private struct CellPreparation {
        let prepare: (PreparationQueue, @escaping (PreparedTableCellContent) -> Void) -> Void
        let rebuild: () -> PreparedProseLayout
    }

    private static func completed(_ layout: PreparedProseLayout?) -> Preparation {
        Preparation { .complete(layout) }
    }

    func prepare(
        document: ViewerDocument,
        key: ProseLayoutKey,
        widthPoints: CGFloat,
        displayScale: CGFloat,
        semanticGenerationIdentity: String? = nil,
        cellMode: Bool = false,
        highlightingScope: HighlightingScope? = nil,
        cellShapeContext: PreparedCellShapeBuildContext? = nil
    ) throws -> PreparedProseLayout {
        let queue = PreparationQueue()
        var result: PreparedProseLayout?
        queue.prepare(makePreparation(
            document: document,
            key: key,
            widthPoints: widthPoints,
            displayScale: displayScale,
            semanticGenerationIdentity: semanticGenerationIdentity,
            cellMode: cellMode,
            highlightingScope: highlightingScope,
            cellShapeContext: cellShapeContext,
            textPreparation: queue.textPreparation
        )) {
            result = $0
        }
        queue.run()
        guard let result else { preconditionFailure("Document preparation returned no layout") }
        return result
    }

    private func makeCellPreparation(
        source: TableSurfaceCell, tableKey: String, document: ViewerDocument,
        key: ProseLayoutKey, cellWidth: CGFloat, displayScale: CGFloat,
        cellTheme: PreparedProseTheme, warningSemanticGeneration: String,
        scope: HighlightingScope?, context: PreparedCellShapeBuildContext?, retainShape: Bool = true
    ) -> CellPreparation {
        guard let child = try? document.cellDocument(for: source, in: tableKey).withPreparedTheme(cellTheme) else {
            let failure = PreparedProseLayout.error(key: key, width: cellWidth, error: .layout(message: "Invalid table cell."))
            return CellPreparation(prepare: { _, completion in completion(.full(failure)) }, rebuild: { failure })
        }
        guard let widthPixels = ProseLayoutMetrics.widthPixels(widthPoints: cellWidth, scale: displayScale) else {
            let failure = PreparedProseLayout.error(
                key: key,
                width: cellWidth,
                error: .hostContract(message: "A finite positive table cell width is required.")
            )
            return CellPreparation(prepare: { _, completion in completion(.full(failure)) }, rebuild: { failure })
        }
        let childKey = ProseLayoutKey(
            semanticKey: child.semanticKey,
            widthPixels: widthPixels,
            themeDigest: key.themeDigest,
            nativeFontRevision: key.nativeFontRevision,
            fontEnvironmentRevision: key.fontEnvironmentRevision,
            displayScale: displayScale,
            attachmentRevision: key.attachmentRevision,
            generationIdentity: key.generationIdentity,
            semanticGenerationIdentity: key.semanticGenerationIdentity
        )
        let childScope = scope?.scoped(to: child)
        let traits = UITraitCollection.current
        let makeBuild = { [self] (queue: PreparationQueue) in
            tableCellPreparationObserver?(source.sourceIndex, source.contentKey)
            tableCellShapeBuildObserver?(source.sourceIndex)
            return makePreparation(
                document: child,
                key: childKey,
                widthPoints: cellWidth,
                displayScale: displayScale,
                semanticGenerationIdentity: warningSemanticGeneration,
                cellMode: true,
                highlightingScope: childScope,
                cellShapeContext: context,
                textPreparation: queue.textPreparation
            )
        }
        let didBuild: (PreparedProseLayout) -> Void = { [self] prepared in
            tableCellBindingObserver?(source.sourceIndex)
            tableCellLayoutObserverForTesting?(source.sourceIndex, prepared)
        }
        let rebuild: () -> PreparedProseLayout = {
            var result: PreparedProseLayout!
            traits.performAsCurrent {
                let queue = PreparationQueue()
                queue.prepare(makeBuild(queue)) { prepared in
                    guard let prepared else { preconditionFailure("Cell preparation returned no layout") }
                    didBuild(prepared)
                    result = prepared
                }
                queue.run()
            }
            return result
        }
        return CellPreparation(prepare: { [self] queue, completion in
            let finish: (PreparedProseLayout) -> Void = { prepared in
                completion(.full(prepared.withCellShape(prepared.cellShape, preparation: rebuild)))
            }
            let build: (@escaping (PreparedProseLayout) -> Void) -> Void = { built in
                queue.prepare(makeBuild(queue)) { prepared in
                    guard let prepared else { preconditionFailure("Cell preparation returned no layout") }
                    didBuild(prepared)
                    built(prepared)
                }
            }
            let buildOrMeasure = {
                if !retainShape, self.allowsTransientCellMeasurement,
                   let measurement = self.measurePlainCell(
                       document: child,
                       key: childKey,
                       widthPoints: cellWidth,
                       displayScale: displayScale,
                       warningSemanticGeneration: warningSemanticGeneration,
                       textPreparation: queue.textPreparation
                   ) {
                    self.tableCellPreparationObserver?(source.sourceIndex, source.contentKey)
                    self.tableCellShapeBuildObserver?(source.sourceIndex)
                    self.tableCellBindingObserver?(source.sourceIndex)
                    completion(.measured(measurement, rebuild: rebuild))
                } else { build(finish) }
            }
            guard let context, cellTheme.codeHighlighting == nil else { buildOrMeasure(); return }
            let shapeKey = preparedCellShapeKey(
                contentKey: source.contentKey,
                document: child,
                widthPixels: widthPixels,
                theme: cellTheme,
                key: childKey,
                context: context
            )
            let bind: (PreparedCellShape, @escaping (PreparedProseLayout?) -> Void) -> Void = { shape, bound in
                queue.prepare(self.makeBinding(
                    shape,
                    document: child,
                    key: childKey,
                    widthPoints: cellWidth,
                    displayScale: displayScale,
                    theme: cellTheme,
                    warningSemanticGeneration: warningSemanticGeneration,
                    context: context
                )) { prepared in
                    if prepared != nil { self.tableCellBindingObserver?(source.sourceIndex) }
                    bound(prepared)
                }
            }
            switch context.beginResolution(shapeKey) {
            case .uncached: buildOrMeasure()
            case let .cached(shape):
                bind(shape) { prepared in
                    if let prepared { finish(prepared.withCellShape(shape)) } else { build(finish) }
                }
            case .fresh:
                guard retainShape else { buildOrMeasure(); return }
                build { fresh in
                    let (candidate, selected) = context.stage(fresh, for: shapeKey)
                    if selected === candidate { finish(fresh.withCellShape(selected)) } else {
                        bind(selected) { bound in finish((bound ?? fresh).withCellShape(selected)) }
                    }
                }
            }
        }, rebuild: rebuild)
    }

    private func prepareNestedCells(
        inputs: [(TableGridCell, Int)], source: TableSurfaceSource, displayScale: CGFloat,
        store: TableCellLayoutStore, style: TableStyle,
        reuse: ((TableGridCell, CGFloat) -> PreparedViewerTableCell?)?,
        request: @escaping (TableGridCell, CGFloat) -> CellPreparation,
        queue: PreparationQueue,
        completion: @escaping ([Int: PreparedViewerTableCell]) -> Void
    ) {
        let nested = inputs.filter { cell, _ in
            source.cells[cell.sourceIndex].elements.contains { if case .table = $0 { return true }; return false }
        }
        var index = 0
        var cells: [Int: PreparedViewerTableCell] = [:]
        let preparation = Preparation {
            while index < nested.count {
                let (cell, pixels) = nested[index]
                index += 1
                let width = CGFloat(pixels) / displayScale
                if let reused = reuse?(cell, width) { cells[cell.sourceIndex] = reused; continue }
                return .pending { queue, resume in
                    let cellRequest = request(cell, width)
                    cellRequest.prepare(queue) { content in
                        cells[cell.sourceIndex] = ViewerTableSurface.captureCell(
                            cell,
                            content: content,
                            sourceTable: source,
                            style: style,
                            layoutStore: store,
                            prepareContent: cellRequest.rebuild
                        )
                        resume()
                    }
                }
            }
            return .complete(nil)
        }
        queue.prepare(preparation) { _ in completion(cells) }
    }

    private func makePreparation(
        document: ViewerDocument,
        key: ProseLayoutKey,
        widthPoints: CGFloat,
        displayScale: CGFloat,
        semanticGenerationIdentity: String? = nil,
        cellMode: Bool = false,
        highlightingScope: HighlightingScope? = nil,
        cellShapeContext: PreparedCellShapeBuildContext? = nil,
        textPreparation: PlainTextPreparation
    ) -> Preparation {
        // This context is deliberately passed separately from the layout key's
        // revision-sensitive generation identity. A replacement layout for an
        // attachment/font/width revision must not reopen a missing-font warning.
        let warningSemanticGeneration = semanticGenerationIdentity ?? key.semanticGenerationIdentity
        guard let widthPixels = ProseLayoutMetrics.widthPixels(widthPoints: widthPoints, scale: displayScale) else {
            return Self.completed(.error(key: key, width: 0, error: .hostContract(message: "A finite positive width is required for prose measurement.")))
        }
        let canonicalWidth = ProseLayoutMetrics.canonicalWidth(widthPixels: widthPixels, scale: displayScale)
        if document.isEmpty {
            return Self.completed(PreparedProseLayout(key: key, size: CGSize(width: canonicalWidth, height: 0), blocks: [], retainedBytes: document.retainedBytes))
        }

        let theme = document.preparedTheme ?? PreparedProseTheme.resolve(themeJSON: nil)
        let ownsHighlightingScope = highlightingScope == nil
        let scope = highlightingScope ?? theme.codeHighlighting.map { HighlightingScope(configuration: $0, generation: key.semanticGenerationIdentity) }
        if ownsHighlightingScope {
            scope?.preassign(document: document)
        }
        let highlighting = scope.flatMap { PreparedViewerHighlightingStore.result(for: $0.generation) }
        var preparedTableStore: TableCellLayoutStore? = cellMode ? nil : reusableTableCellStore
        var cursorY = theme.contentInsets.top
        var blocks: [PreparedProseBlock] = []
        var containerBounds: [Int: CGRect] = [:]
        var containerStyles: [Int: (EditorStyleBox, Int)] = [:]
        var interactions: [PreparedProseInteraction] = []
        var accessibilityNodes: [PreparedProseAccessibilityNode] = []
        var imageAttachments: [ViewerImageAttachment] = []
        var retainedBytes = document.retainedBytes
        var tableRetainedBytes = 0
        var listMarkersByIdentity: [Int: PreparedListMarker] = [:]
        for block in document.blocks {
            guard let boundary = block.listItemBoundary,
                  let context = block.listContext,
                  listMarkersByIdentity[boundary.identity] == nil
            else { continue }
            let markerNestingDepth = block.listItemAncestors.firstIndex { ancestor in
                ancestor.identity == boundary.identity
            } ?? 0
            listMarkersByIdentity[boundary.identity] = makeListMarker(
                context,
                nestingDepth: markerNestingDepth,
                paint: theme.paint(for: block),
                theme: theme,
                ancestors: block.markerStyleAncestors
            )
        }
        var nextIndex = 0
        var failure: PreparedProseLayout?
        return Preparation { [self] in
            if let failure { return .complete(failure) }
            while nextIndex < document.blocks.count {
                let index = nextIndex
                nextIndex += 1
                let block = document.blocks[index]
                let listMarker = block.listItemBoundary.flatMap { listMarkersByIdentity[$0.identity] }
                let nextAncestorIdentities = Set(
                    document.blocks.indices.contains(index + 1)
                        ? listItemAncestors(document.blocks[index + 1]).map(\.identity)
                        : []
                )
                let disappearingListItemIdentities = Set(
                    listItemAncestors(block)
                        .filter { !nextAncestorIdentities.contains($0.identity) }
                        .map(\.identity)
                )
                let currentAncestorIdentities = Set(listItemAncestors(block).map(\.identity))
                let entersNestedListItem = nextAncestorIdentities.count > 1
                    && !nextAncestorIdentities.subtracting(currentAncestorIdentities).isEmpty
                let priorIds = Set(index > 0 ? document.blocks[index - 1].styleAncestors.map(\.identity) : [])
                let followingIds = Set(document.blocks.indices.contains(index + 1) ? document.blocks[index + 1].styleAncestors.map(\.identity) : [])
                let opening = block.styleAncestors.filter { !priorIds.contains($0.identity) }
                let closing = block.styleAncestors.filter { !followingIds.contains($0.identity) }
                if let sheet = theme.styleSheet, index > 0 {
                    let previous = document.blocks[index - 1]
                    let shared = zip(previous.styleAncestors, block.styleAncestors).prefix { $0 == $1 }.count
                    let previousSibling = previous.styleAncestors.dropFirst(shared).first?.nodeType ?? previous.nodeType
                    let nextSibling = block.styleAncestors.dropFirst(shared).first?.nodeType ?? block.nodeType
                    let previousMargin = sheet.box(previousSibling, ancestors: previous.styleAncestors.prefix(shared).map(\.nodeType)).margin.bottom
                    let nextMargin = sheet.box(nextSibling, ancestors: block.styleAncestors.prefix(shared).map(\.nodeType)).margin.top
                    cursorY -= previousMargin + nextMargin - EditorStyleSheet.collapsedMargin(previousMargin, nextMargin)
                }
                let omitBottomMargin = block.nodeType == "paragraph"
                    && block.styleAncestors.last.map { $0.nodeType == "blockquote" && closing.contains($0) } == true
                let top = opening.reduce(CGFloat.zero) { $0 + (theme.styleSheet?.box($1.nodeType, ancestors: block.ancestors(before: $1)).outerInsets.top ?? 0) }
                let bottom = closing.reduce(CGFloat.zero) { $0 + (theme.styleSheet?.box($1.nodeType, ancestors: block.ancestors(before: $1)).outerInsets.bottom ?? 0) }
                cursorY += top
                if let table = block.tableSurfaceSource, let tableKey = block.tableKey {
                    let tableLayoutStore = preparedTableStore ?? TableCellLayoutStore()
                    preparedTableStore = tableLayoutStore
                    var cellTheme = theme
                    cellTheme.contentInsets = .zero
                    let tableBox = theme.styleSheet?.box(block.nodeType, ancestors: block.styleAncestors.map(\.nodeType)) ?? EditorStyleBox()
                    let placement = listPlacement(block: block, listMarker: listMarker, theme: theme, sheet: theme.styleSheet, paint: theme.paint(for: block), box: tableBox, omitBottomMargin: omitBottomMargin, disappearingListItemIdentities: disappearingListItemIdentities, entersNestedListItem: entersNestedListItem)
                    let tableAncestors = block.styleAncestors.reduce(UIEdgeInsets.zero) {
                        $0.adding(theme.styleSheet?.box($1.nodeType, ancestors: block.ancestors(before: $1)).outerInsets ?? .zero)
                    }
                    let tableX = theme.contentInsets.left + tableAncestors.left + tableBox.margin.left + placement.listInset + placement.quoteInset + tableBox.inset.left
                    let tableWidth = max(
                        1,
                        canonicalWidth - theme.contentInsets.left - theme.contentInsets.right
                            - tableAncestors.left - tableAncestors.right - tableBox.margin.left - tableBox.margin.right - tableBox.inset.left - tableBox.inset.right - placement.listInset - placement.quoteInset
                    )
                    let surfaceSource = table
                    let incremental: (ViewerTableSurface, IndexSet)? = cellMode ? nil : incrementalTableSurface?(tableKey).flatMap { previous, changed in
                        guard previous.hostViewportWidth == tableWidth, previous.displayScale == displayScale,
                              previous.direction == TableLayoutDirection.resolve(declared: table.direction, host: theme.tableDirection) else { return nil }
                        return (previous, changed)
                    }
                    let tableShapes = (cellMode ? nil : tableCellShapeContextProvider?(incremental != nil)) ?? cellShapeContext
                    func cellRequest(
                        _ cell: TableGridCell,
                        width cellWidth: CGFloat,
                        worker: CoreTextProseLayoutEngine? = nil,
                        workerContext: PreparedCellShapeBuildContext? = nil,
                        retainShape: Bool = true
                    ) -> CellPreparation {
                        let engine = worker ?? self
                        let context = worker == nil ? tableShapes : workerContext
                        guard surfaceSource.cells.indices.contains(cell.sourceIndex) else {
                            let failure = PreparedProseLayout.error(key: key, width: cellWidth, error: .layout(message: "Invalid table cell."))
                            return CellPreparation(prepare: { _, completion in completion(.full(failure)) }, rebuild: { failure })
                        }
                        return engine.makeCellPreparation(
                            source: surfaceSource.cells[cell.sourceIndex],
                            tableKey: tableKey,
                            document: document,
                            key: key,
                            cellWidth: cellWidth,
                            displayScale: displayScale,
                            cellTheme: cellTheme,
                            warningSemanticGeneration: warningSemanticGeneration,
                            scope: scope,
                            context: context,
                            retainShape: retainShape
                        )
                    }
                    weak var batchTextPreparation = textPreparation
                    func prepareCell(
                        _ cell: TableGridCell,
                        width: CGFloat,
                        worker: CoreTextProseLayoutEngine? = nil,
                        workerContext: PreparedCellShapeBuildContext? = nil,
                        retainShape: Bool = true,
                        workerTextPreparation: PlainTextPreparation? = nil
                    ) -> PreparedTableCellContent {
                        let textPreparation = worker == nil ? batchTextPreparation : workerTextPreparation
                        let queue = PreparationQueue(textPreparation: textPreparation ?? PlainTextPreparation())
                        var prepared: PreparedTableCellContent!
                        cellRequest(
                            cell,
                            width: width,
                            worker: worker,
                            workerContext: workerContext,
                            retainShape: retainShape
                        ).prepare(queue) { prepared = $0 }
                        queue.run()
                        return prepared
                    }
                    let reuse: ((TableGridCell, CGFloat) -> PreparedViewerTableCell?)? = cellMode ? nil : reusableTableCell.map { reuse in
                        { cell, width in
                            guard surfaceSource.cells.indices.contains(cell.sourceIndex),
                                  let pixels = ProseLayoutMetrics.widthPixels(widthPoints: width, scale: displayScale) else { return nil }
                            return reuse(surfaceSource.cells[cell.sourceIndex], pixels)
                        }
                    }
                    let record = incremental == nil ? TableGridRecord(table: surfaceSource, documentOwner: document.semanticKey) : nil
                    return .pending { queue, resume in
                        let assemble: ([Int: PreparedViewerTableCell]) -> Void = { nested in
                            let surface: ViewerTableSurface
                            if let (previous, changed) = incremental {
                                var contents: [Int: PreparedProseLayout] = [:]
                                for index in changed {
                                    guard surfaceSource.cells.indices.contains(index),
                                          let old = previous.cell(sourceIndex: index) else { continue }
                                    let cell = TableGridCell(source: surfaceSource.cells[index])
                                    let inner = max(0, previous.frame(ofCell: old).width - 2 * (theme.tableStyle.cellPadding + theme.tableStyle.borderWidth))
                                    contents[index] = prepareCell(cell, width: inner).fullContent
                                }
                                surface = previous.replacingCells(
                                    contents,
                                    contentHeights: contents.mapValues { $0.size.height },
                                    sourceTable: surfaceSource,
                                    sourceAttributes: document.tableAttributes,
                                    prepareCell: { prepareCell($0, width: $1).fullContent }
                                )
                                self.tableIncrementalRelayoutObserver?()
                            } else if let record {
                                let workers = self.tablePreparationPlan(
                                    document: document,
                                    table: surfaceSource,
                                    tableKey: tableKey,
                                    theme: theme,
                                    cellMode: cellMode,
                                    context: tableShapes
                                ) { cell, width, worker, context, retainShape, textPreparation in
                                    prepareCell(
                                        cell,
                                        width: width,
                                        worker: worker,
                                        workerContext: context,
                                        retainShape: retainShape,
                                        workerTextPreparation: textPreparation
                                    )
                                }
                                defer {
                                    workers.contexts.forEach { $0.close() }
                                    withExtendedLifetime(workers.textPreparations) {}
                                }
                                let transientIndices = workers.transientIndices
                                surface = ViewerTableSurface(
                                    identity: tableKey,
                                    scrollIdentity: document.tableSourceIDs[tableKey],
                                    record: record,
                                    viewportWidth: tableWidth,
                                    style: theme.tableStyle,
                                    direction: TableLayoutDirection.resolve(declared: table.direction, host: theme.tableDirection),
                                    displayScale: displayScale,
                                    themeDigest: key.themeDigest,
                                    fontEnvironmentRevision: Int(key.fontEnvironmentRevision),
                                    textScale: theme.fontScale,
                                    sourceTable: surfaceSource,
                                    sourceAttributes: document.tableAttributes,
                                    layoutStore: tableLayoutStore,
                                    reuseCell: { cell, width in nested[cell.sourceIndex] ?? reuse?(cell, width) },
                                    prepareCellContentWorkers: workers.prepare,
                                    parallelCellIndices: workers.indices,
                                    transientCellIndices: workers.transientIndices,
                                    prepareCellContent: { prepareCell(
                                        $0,
                                        width: $1,
                                        retainShape: !transientIndices.contains($0.sourceIndex)
                                    ) }
                                )
                            } else {
                                preconditionFailure("Full table preparation requires a grid record.")
                            }
                            let bounds = CGRect(x: tableX, y: cursorY + tableBox.margin.top, width: surface.bounds.width, height: surface.bounds.height)
                            if let error = surface.preparationError {
                                failure = .error(key: key, width: canonicalWidth, error: error)
                                resume()
                                return
                            }
                            var fragments: [PreparedProseFragment] = []
                            if let marker = placement.marker {
                                let markerHeight = marker.ascent + marker.descent
                                let markerTop = bounds.midY - markerHeight / 2
                                let markerX = tableX - placement.markerGutter
                                fragments.append(.init(kind: .marker, line: marker.line, origin: CGPoint(x: markerX, y: markerTop + marker.ascent), bounds: CGRect(x: markerX, y: markerTop, width: marker.width, height: markerHeight), color: placement.markerColor.cgColor, label: marker.label, checked: marker.checked, styleBox: placement.checkbox))
                            }
                            let blockBounds = fragments.reduce(bounds) { $0.union($1.bounds) }
                            let tableBlock = PreparedProseBlock(fragments: fragments, bounds: blockBounds, tableSurface: surface, tableBounds: bounds)
                            blocks.append(tableBlock)
                            if !cellMode {
                                let childAttachments = surface.parentImageAttachments(offset: imageAttachments.count, tableOrigin: bounds.origin)
                                guard imageAttachments.count + childAttachments.count <= ViewerImageAttachment.maximumAdmittedAttachments else {
                                    failure = .error(key: key, width: canonicalWidth, error: .layout(message: "The table exceeds the maximum admitted image attachment count."))
                                    resume()
                                    return
                                }
                                imageAttachments.append(contentsOf: childAttachments)
                                retainedBytes += childAttachments.count * 128
                            }
                            if let sheet = theme.styleSheet {
                                for (depth, ancestor) in block.styleAncestors.enumerated() {
                                    let ancestorBox = sheet.box(ancestor.nodeType, ancestors: block.ancestors(before: ancestor))
                                    containerBounds[ancestor.identity] = containerBounds[ancestor.identity].map { $0.union(bounds) } ?? bounds
                                    containerStyles[ancestor.identity] = (ancestorBox, depth)
                                }
                            }
                            cursorY = bounds.maxY + bottom + placement.itemSpacing
                            let surfaceRetainedBytes = surface.retainedBytes
                            retainedBytes += tableBlock.nonTableRetainedBytes + surfaceRetainedBytes
                            tableRetainedBytes += surfaceRetainedBytes
                            resume()
                        }
                        if incremental != nil || !surfaceSource.cells.contains(where: { cell in
                            cell.elements.contains { if case .table = $0 { return true }; return false }
                        }) {
                            assemble([:])
                        } else if let record {
                            let inputs = TableGridLayout(displayScale: displayScale).measurementInputs(
                                record: record, viewportWidth: tableWidth, style: theme.tableStyle
                            )
                            self.prepareNestedCells(
                                inputs: inputs,
                                source: surfaceSource,
                                displayScale: displayScale,
                                store: tableLayoutStore,
                                style: theme.tableStyle,
                                reuse: reuse,
                                request: { cellRequest($0, width: $1) },
                                queue: queue,
                                completion: assemble
                            )
                        }
                    }
                }
                guard case let .full(prepared) = prepareBlock(
                    block,
                    highlighting: scope.flatMap { $0.start(document: document, index: index, block: block) }.flatMap { highlighting?.ranges[$0] } ?? [],
                    attachmentOrdinal: imageAttachments.count,
                    listMarker: listMarker,
                    theme: theme,
                    width: canonicalWidth,
                    cursorY: cursorY,
                    omitBottomMargin: omitBottomMargin,
                    disappearingListItemIdentities: disappearingListItemIdentities,
                    entersNestedListItem: entersNestedListItem,
                    displayScale: displayScale,
                    warningSemanticGeneration: warningSemanticGeneration,
                    textPreparation: textPreparation
                ) else { preconditionFailure("Full block preparation returned a measurement") }
                let preparedBlockIndex = blocks.count
                blocks.append(prepared.block)
                let interactionIndexOffset = interactions.count
                accessibilityNodes.append(contentsOf: prepared.accessibilityNodes.map { node in
                    PreparedProseAccessibilityNode(
                        interactionIndex: node.interactionIndex.map { interactionIndexOffset + $0 },
                        role: node.role,
                        label: node.label,
                        rects: node.rects,
                        sourceBlockIndex: preparedBlockIndex,
                        presence: node.presence
                    )
                })
                interactions.append(contentsOf: prepared.interactions.map {
                    PreparedProseInteraction(
                        kind: $0.kind,
                        rects: $0.rects,
                        href: $0.href,
                        visibleText: $0.visibleText,
                        docPos: $0.docPos,
                        label: $0.label,
                        attrsJSON: $0.attrsJSON,
                        nodeType: $0.nodeType,
                        sourceBlockIndex: preparedBlockIndex
                    )
                })
                if let attachment = prepared.attachment { imageAttachments.append(attachment) }
                if let sheet = theme.styleSheet {
                    var outerLeft: CGFloat = 0
                    var outerRight: CGFloat = 0
                    for (depth, ancestor) in block.styleAncestors.enumerated() {
                        let box = sheet.box(ancestor.nodeType, ancestors: block.ancestors(before: ancestor))
                        let remaining = block.styleAncestors.dropFirst(depth + 1)
                        let innerTop = remaining.reduce(CGFloat.zero) { $0 + (opening.contains($1) ? sheet.box($1.nodeType, ancestors: block.ancestors(before: $1)).outerInsets.top : 0) }
                        let innerBottom = remaining.reduce(CGFloat.zero) { $0 + (closing.contains($1) ? sheet.box($1.nodeType, ancestors: block.ancestors(before: $1)).outerInsets.bottom : 0) }
                        let y = cursorY - innerTop - (opening.contains(ancestor) ? box.inset.top : 0)
                        let end = prepared.nextY + innerBottom + (closing.contains(ancestor) ? box.inset.bottom : 0)
                        let rect = CGRect(
                            x: theme.contentInsets.left + outerLeft + box.margin.left,
                            y: y,
                            width: max(1, canonicalWidth - theme.contentInsets.left - theme.contentInsets.right - outerLeft - outerRight - box.margin.left - box.margin.right),
                            height: max(0, end - y)
                        )
                        containerBounds[ancestor.identity] = containerBounds[ancestor.identity].map { $0.union(rect) } ?? rect
                        containerStyles[ancestor.identity] = (box, depth)
                        outerLeft += box.outerInsets.left
                        outerRight += box.outerInsets.right
                    }
                }
                cursorY = prepared.nextY + bottom
                retainedBytes += prepared.retainedBytes
            }
            let renderedBottom = blocks.map(\.bounds.maxY).max() ?? cursorY
            if !cellMode, imageAttachments.count > ViewerImageAttachment.maximumAdmittedAttachments {
                return .complete(.error(key: key, width: canonicalWidth, error: .layout(message: "The document exceeds the maximum admitted image attachment count.")))
            }
            cursorY = (theme.styleSheet == nil ? renderedBottom : max(cursorY, renderedBottom)) + theme.contentInsets.bottom
            var decorations = containerBounds.keys.sorted { (containerStyles[$0]?.1 ?? 0) < (containerStyles[$1]?.1 ?? 0) }.compactMap { identity -> PreparedProseFragment? in
                guard let bounds = containerBounds[identity], let style = containerStyles[identity]?.0 else { return nil }
                return PreparedProseFragment(kind: .background, bounds: bounds, styleBox: style)
            }
            if let sheet = theme.styleSheet, !cellMode {
                decorations.insert(PreparedProseFragment(kind: .background, bounds: CGRect(x: 0, y: 0, width: canonicalWidth, height: cursorY), styleBox: sheet.box("content")), at: 0)
            }
            let highlightingRequest = cellMode ? nil : scope?.request
            retainedBytes += decorations.count * 512 + (highlightingRequest?.retainedBytes ?? 0) + (cellMode ? 0 : highlighting?.retainedBytes ?? 0)
            let pixelHeight = ceil(cursorY * displayScale)
            retainedBytes += interactions.reduce(0) { $0 + $1.estimatedRetainedBytes }
                + accessibilityNodes.reduce(0) { $0 + $1.estimatedRetainedBytes }
            // Mounted image-publication sidecars are runtime surface ownership,
            // not immutable artifact/cache ownership; account them at the host.
            return .complete(PreparedProseLayout(
                key: key,
                size: CGSize(width: canonicalWidth, height: pixelHeight / displayScale),
                blocks: blocks,
                interactions: interactions,
                accessibilityNodes: accessibilityNodes,
                imageAttachments: imageAttachments,
                retainedBytes: retainedBytes,
                decorations: decorations,
                highlightingRequest: highlightingRequest,
                highlightingResolved: highlighting != nil,
                tableRetainedBytesAtPreparation: tableRetainedBytes
            ))
        }
    }

    /// Reuses local Core Text geometry while rebuilding source-qualified cell metadata.
    private func makeBinding(
        _ shape: PreparedCellShape,
        document: ViewerDocument,
        key: ProseLayoutKey,
        widthPoints: CGFloat,
        displayScale: CGFloat,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String,
        context: PreparedCellShapeBuildContext
    ) -> Preparation {
        let local = shape.localLayout
        guard local.error == nil, local.blocks.count == document.blocks.count else { return Self.completed(nil) }
        replayInlineFontWarnings(
            in: document,
            theme: theme,
            semanticGeneration: warningSemanticGeneration
        )
        var blocks: [PreparedProseBlock] = []
        var interactions: [PreparedProseInteraction] = []
        var accessibility: [PreparedProseAccessibilityNode] = []
        var interactionIndexes: [Int: Int] = [:]

        var nextIndex = 0
        var failed = false
        return Preparation { [self] in
            if failed { return .complete(nil) }
            while nextIndex < document.blocks.count {
                let index = nextIndex
                nextIndex += 1
                let current = document.blocks[index]
                let localBlock = local.blocks[index]
                var atomSlot = localBlock.atomSlot
                if let slot = localBlock.atomSlot {
                    guard current.isBlockAtom,
                          case let .some(.atom(nodeType, docPos, attrsJSON, _)) = current.inlines.first,
                          nodeType == slot.nodeType
                    else { return .complete(nil) }
                    atomSlot = PreparedProseAtomSlot(nodeType: nodeType, docPos: docPos, attrsJSON: attrsJSON, bounds: slot.bounds)
                } else if current.isBlockAtom,
                          case let .some(.atom(nodeType, _, _, _)) = current.inlines.first,
                          theme.viewerAtoms?.nodeTypes.contains(nodeType) == true {
                    return .complete(nil)
                }

                func appendBlock(tableSurface: ViewerTableSurface?) -> Bool {
                    var imageAttachment: ViewerImageAttachment?
                    if let cachedImage = localBlock.imageAttachment {
                        guard let currentImage = ViewerImageAttachment.sourceAndDeclaredSize(in: current) else { return false }
                        imageAttachment = ViewerImageAttachment(
                            ordinal: cachedImage.ordinal,
                            id: currentImage.id,
                            source: currentImage.source,
                            bounds: cachedImage.bounds,
                            declaredSize: currentImage.declaredSize
                        )
                    } else if current.nodeType == "image" {
                        return false
                    }

                    let currentInteractions = semanticBindings(for: current)
                    let localInteractionIndexes = local.interactions.indices.filter { local.interactions[$0].sourceBlockIndex == index }
                    let localInteractions = localInteractionIndexes.map { local.interactions[$0] }
                    guard currentInteractions.count == localInteractions.count else { return false }
                    for (localIndex, pair) in zip(localInteractionIndexes, zip(localInteractions, currentInteractions)) {
                        let (prepared, currentInteraction) = pair
                        guard prepared.kind == currentInteraction.kind,
                              prepared.href == currentInteraction.href,
                              prepared.visibleText == currentInteraction.visibleText,
                              prepared.nodeType == currentInteraction.nodeType
                        else { return false }
                        interactionIndexes[localIndex] = interactions.count
                        interactions.append(PreparedProseInteraction(
                            kind: prepared.kind,
                            rects: prepared.rects,
                            href: prepared.href,
                            visibleText: prepared.visibleText,
                            docPos: currentInteraction.docPos,
                            label: currentInteraction.label,
                            attrsJSON: currentInteraction.attrsJSON,
                            nodeType: currentInteraction.nodeType,
                            sourceBlockIndex: index
                        ))
                    }
                    for node in local.accessibilityNodes where node.sourceBlockIndex == index {
                        accessibility.append(PreparedProseAccessibilityNode(
                            interactionIndex: node.interactionIndex.flatMap { interactionIndexes[$0] },
                            role: node.role,
                            label: node.label,
                            rects: node.rects,
                            sourceBlockIndex: index,
                            presence: node.presence
                        ))
                    }
                    blocks.append(PreparedProseBlock(
                        fragments: localBlock.fragments,
                        bounds: localBlock.bounds,
                        atomSlot: atomSlot,
                        imageAttachment: imageAttachment,
                        tableSurface: tableSurface,
                        tableBounds: localBlock.tableBounds
                    ))
                    return true
                }
                if let table = current.tableSurfaceSource, let tableKey = current.tableKey {
                    guard let cachedSurface = localBlock.tableSurface, let tableBounds = localBlock.tableBounds else { return .complete(nil) }
                    var childTheme = theme
                    childTheme.contentInsets = .zero
                    let store = TableCellLayoutStore()
                    let record = TableGridRecord(table: table, documentOwner: document.semanticKey)
                    let inputs = TableGridLayout(displayScale: displayScale).measurementInputs(
                        record: record, viewportWidth: cachedSurface.hostViewportWidth, style: cachedSurface.style
                    )
                    return .pending { queue, resume in
                        self.prepareNestedCells(
                            inputs: inputs,
                            source: table,
                            displayScale: displayScale,
                            store: store,
                            style: cachedSurface.style,
                            reuse: nil,
                            request: { cell, width in
                                self.makeCellPreparation(
                                    source: table.cells[cell.sourceIndex],
                                    tableKey: tableKey,
                                    document: document,
                                    key: key,
                                    cellWidth: width,
                                    displayScale: displayScale,
                                    cellTheme: childTheme,
                                    warningSemanticGeneration: warningSemanticGeneration,
                                    scope: nil,
                                    context: context
                                )
                            },
                            queue: queue,
                            completion: { nested in
                            if let bound = self.bindTableSurface(
                                table,
                                tableKey: tableKey,
                                document: document,
                                cachedSurface: cachedSurface,
                                tableBounds: tableBounds,
                                key: key,
                                displayScale: displayScale,
                                theme: theme,
                                warningSemanticGeneration: warningSemanticGeneration,
                                context: context,
                                nested: nested,
                                layoutStore: store
                            ) {
                                failed = !appendBlock(tableSurface: bound)
                            } else { failed = true }
                            resume()
                        })
                    }
                }
                guard localBlock.tableSurface == nil, appendBlock(tableSurface: nil) else { return .complete(nil) }
            }

            guard interactions.count == local.interactions.count else { return .complete(nil) }
            return .complete(PreparedProseLayout(
                key: key,
                size: local.size,
                blocks: blocks,
                interactions: interactions,
                accessibilityNodes: accessibility,
                imageAttachments: blocks.compactMap(\.imageAttachment),
                retainedBytes: local.ownRetainedBytes + blocks.reduce(0) { $0 + ($1.tableSurface?.retainedBytes ?? 0) },
                decorations: local.decorations,
                highlightingRequest: nil,
                highlightingResolved: local.highlightingResolved
            ))
        }
    }

    private func bindTableSurface(
        _ table: TableSurfaceSource,
        tableKey: String,
        document: ViewerDocument,
        cachedSurface: ViewerTableSurface,
        tableBounds: CGRect,
        key: ProseLayoutKey,
        displayScale: CGFloat,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String,
        context: PreparedCellShapeBuildContext,
        nested: [Int: PreparedViewerTableCell],
        layoutStore: TableCellLayoutStore
    ) -> ViewerTableSurface? {
        let surfaceSource = table
        let cellsByIndex = Dictionary(uniqueKeysWithValues: surfaceSource.cells.map { ($0.sourceIndex, $0) })
        var childTheme = theme
        childTheme.contentInsets = .zero
        let surface = ViewerTableSurface(
            identity: tableKey,
            scrollIdentity: document.tableSourceIDs[tableKey],
            record: TableGridRecord(table: surfaceSource, documentOwner: document.semanticKey),
            viewportWidth: cachedSurface.hostViewportWidth,
            style: cachedSurface.style,
            direction: cachedSurface.direction,
            displayScale: displayScale,
            themeDigest: key.themeDigest,
            fontEnvironmentRevision: Int(key.fontEnvironmentRevision),
            textScale: theme.fontScale,
            sourceTable: surfaceSource,
            sourceAttributes: document.tableAttributes,
            layoutStore: layoutStore,
            reuseCell: { cell, _ in nested[cell.sourceIndex] },
            prepareCell: { cell, cellWidth in
            guard let source = cellsByIndex[cell.sourceIndex] else {
                return .error(key: key, width: cellWidth, error: .layout(message: "Invalid table cell."))
            }
            let request = self.makeCellPreparation(
                source: source,
                tableKey: tableKey,
                document: document,
                key: key,
                cellWidth: cellWidth,
                displayScale: displayScale,
                cellTheme: childTheme,
                warningSemanticGeneration: warningSemanticGeneration,
                scope: nil,
                context: context
            )
            let queue = PreparationQueue()
            var prepared: PreparedProseLayout!
            request.prepare(queue) { prepared = $0.fullContent }
            queue.run()
            return prepared
        })
        guard abs(surface.bounds.width - tableBounds.width) <= 1,
              abs(surface.bounds.height - tableBounds.height) <= 1,
              surface.preparationError == nil
        else { return nil }
        return surface
    }

    private func semanticBindings(for block: ViewerBlock) -> [PreparedProseInteraction] {
        var result: [PreparedProseInteraction] = []
        var openInlineNode: (index: Int, text: String)?
        for inline in block.inlines {
            switch inline {
            case let .inlineNodeStart(nodeType, docPos, attrsJSON, _):
                openInlineNode = (result.count, "")
                result.append(PreparedProseInteraction(
                    kind: .inlineNode, rects: [], href: nil, visibleText: "", docPos: docPos, label: "", attrsJSON: attrsJSON, nodeType: nodeType
                ))
            case .inlineNodeEnd:
                guard let node = openInlineNode else { continue }
                openInlineNode = nil
                let start = result[node.index]
                result[node.index] = PreparedProseInteraction(
                    kind: .inlineNode,
                    rects: [],
                    href: nil,
                    visibleText: node.text,
                    docPos: start.docPos,
                    label: node.text,
                    attrsJSON: start.attrsJSON,
                    nodeType: start.nodeType
                )
            case let .atom(nodeType, _, _, _) where openInlineNode != nil && EditorNodeTypes.isHardBreak(nodeType):
                openInlineNode?.text.append(Self.hardBreakText)
            case let .text(text, marks):
                openInlineNode?.text.append(text)
                guard let href = href(in: marks), !text.isEmpty else { continue }
                if let previous = result.last, previous.kind == .link, previous.href == href {
                    result[result.count - 1] = PreparedProseInteraction(kind: .link, rects: [], href: href, visibleText: previous.visibleText + text, docPos: nil, label: previous.label + text, attrsJSON: nil)
                } else {
                    result.append(PreparedProseInteraction(kind: .link, rects: [], href: href, visibleText: text, docPos: nil, label: text, attrsJSON: nil))
                }
            case let .atom(nodeType, docPos, attrsJSON, label):
                guard nodeType == "mention" else { continue }
                result.append(PreparedProseInteraction(kind: .mention, rects: [], href: nil, visibleText: label, docPos: docPos, label: label, attrsJSON: attrsJSON))
            }
        }
        return result
    }

    private func replayInlineFontWarnings(
        in document: ViewerDocument,
        theme: PreparedProseTheme,
        semanticGeneration: String
    ) {
        for block in document.blocks {
            let paint = theme.paint(for: block)
            let ancestors = block.styleAncestors.map(\.nodeType) + [block.nodeType]
            for inline in block.inlines {
                guard case let .text(_, marks) = inline else { continue }
                _ = attributes(
                    for: marks,
                    paint: paint,
                    theme: theme,
                    warningSemanticGeneration: semanticGeneration,
                    ancestors: ancestors
                )
            }
        }
    }

    private func listItemAncestors(_ block: ViewerBlock) -> [ViewerListItemAncestor] {
        if !block.listItemAncestors.isEmpty {
            return block.listItemAncestors
        }
        guard let boundary = block.listItemBoundary,
              let context = block.listContext
        else { return [] }
        return [ViewerListItemAncestor(identity: boundary.identity, context: context)]
    }

    private struct BlockMeasurement {
        let bounds: CGRect
        let nextY: CGFloat
        let accessibilitySummary: [TableCellAccessibilitySummary]
    }

    private enum BlockPreparationResult {
        case full(BlockPreparation)
        case measured(BlockMeasurement)
        case unsupportedMeasurement
    }

    func measurePlainCell(
        document: ViewerDocument, key: ProseLayoutKey, widthPoints: CGFloat, displayScale: CGFloat,
        warningSemanticGeneration: String, textPreparation: PlainTextPreparation
    ) -> PreparedTableCellMetadata? {
        guard !document.isEmpty, document.blocks.count == 1,
              let block = document.blocks.first, block.nodeType == "paragraph",
              block.styleAncestors.isEmpty, block.listContext == nil, !block.inBlockquote,
              !block.isBlockAtom, block.tableKey == nil, block.inlines.count == 1,
              case let .text(text, marks) = block.inlines[0], marks.isEmpty,
              text.utf8.allSatisfy({ $0 >= Self.firstPrintableASCII && $0 <= Self.lastPrintableASCII }),
              let widthPixels = ProseLayoutMetrics.widthPixels(widthPoints: widthPoints, scale: displayScale)
        else { return nil }
        let theme = document.preparedTheme ?? PreparedProseTheme.resolve(themeJSON: nil)
        guard theme.styleSheet == nil, theme.codeHighlighting == nil,
              theme.paint(for: block).textValues.isEmpty else { return nil }
        let width = ProseLayoutMetrics.canonicalWidth(widthPixels: widthPixels, scale: displayScale)
        guard case let .measured(measurement) = prepareBlock(
            block,
            highlighting: [],
            attachmentOrdinal: 0,
            listMarker: nil,
            theme: theme,
            width: width,
            cursorY: theme.contentInsets.top,
            omitBottomMargin: false,
            disappearingListItemIdentities: [],
            entersNestedListItem: false,
            displayScale: displayScale,
            warningSemanticGeneration: warningSemanticGeneration,
            textPreparation: textPreparation,
            measureOnly: true
        ) else { return nil }
        let bottom = (theme.styleSheet == nil ? measurement.bounds.maxY
            : max(measurement.nextY, measurement.bounds.maxY)) + theme.contentInsets.bottom
        let size = CGSize(width: width, height: ceil(bottom * displayScale) / displayScale)
        return PreparedTableCellMetadata(
            key: key,
            size: size,
            accessibilitySummary: measurement.accessibilitySummary,
            hasNestedTables: false,
            hasAtoms: false,
            hasImages: false,
            isPositionFree: true,
            error: nil
        )
    }

    private struct BlockPreparation {
        let block: PreparedProseBlock
        let interactions: [PreparedProseInteraction]
        let accessibilityNodes: [PreparedProseAccessibilityNode]
        let attachment: ViewerImageAttachment?
        let nextY: CGFloat
        let retainedBytes: Int
    }

    private struct ListPlacement {
        let marker: PreparedListMarker?
        let markerGutter: CGFloat
        let listInset: CGFloat
        let quoteInset: CGFloat
        let markerColor: UIColor
        let checkbox: EditorStyleBox?
        let itemSpacing: CGFloat
    }

    private func listPlacement(
        block: ViewerBlock,
        listMarker: PreparedListMarker?,
        theme: PreparedProseTheme,
        sheet: EditorStyleSheet?,
        paint: PreparedTextPaint,
        box: EditorStyleBox,
        omitBottomMargin: Bool,
        disappearingListItemIdentities: Set<Int>,
        entersNestedListItem: Bool
    ) -> ListPlacement {
        let listDepth = block.listContext == nil ? 0 : (block.listItemBoundary.map { Int($0.nestingDepth) } ?? max(0, Int(block.depth) - 1))
        let fallbackMarkerNestingDepth = max(0, block.listItemAncestors.count - 1)
        let measured = listMarker ?? block.listContext.map { makeListMarker($0, nestingDepth: fallbackMarkerNestingDepth, paint: paint, theme: theme, ancestors: block.markerStyleAncestors) }
        let marker = block.listItemBoundary.map { $0.isFirstRenderableLeaf ? measured : nil } ?? measured
        let listName = block.listContext.map { $0.kind == "task" ? "taskList" : $0.ordered ? "orderedList" : "bulletList" } ?? "bulletList"
        let values = sheet?[listName] ?? [:]
        let indent = EditorTheme.cgFloat(values["indent"]) ?? theme.listIndent
        let multiplier = EditorTheme.cgFloat(values["baseIndentMultiplier"]) ?? theme.listBaseIndentMultiplier
        let base = block.listContext == nil ? 0 : max(0, indent * multiplier)
        let nested = block.listContext == nil ? 0 : max(0, indent * CGFloat(listDepth))
        var contextual: CGFloat = 0
        if let sheet, block.listContext != nil {
            let lists = block.styleAncestors.filter { ["bulletList", "orderedList", "taskList"].contains(EditorStyleSheet.element($0.nodeType)) }
            for (depth, ancestor) in lists.enumerated() {
                let baseValues = sheet[ancestor.nodeType]
                let resolved = sheet.resolvedValues(ancestor.nodeType, ancestors: block.ancestors(before: ancestor))
                let baseIndent = EditorTheme.cgFloat(baseValues["indent"]) ?? theme.listIndent
                let resolvedIndent = EditorTheme.cgFloat(resolved["indent"]) ?? theme.listIndent
                let baseMultiplier = depth == 0 ? EditorTheme.cgFloat(baseValues["baseIndentMultiplier"]) ?? theme.listBaseIndentMultiplier : 1
                let resolvedMultiplier = depth == 0 ? EditorTheme.cgFloat(resolved["baseIndentMultiplier"]) ?? theme.listBaseIndentMultiplier : 1
                contextual += max(0, resolvedIndent * resolvedMultiplier) - max(0, baseIndent * baseMultiplier)
            }
        }
        let markerValues = sheet?.resolvedValues("listMarker", ancestors: block.markerStyleAncestors) ?? [:]
        let color = EditorTheme.color(from: markerValues["color"]) ?? theme.listMarkerColor
        let checkbox = block.listContext.flatMap { $0.kind == "task" ? sheet?.checkbox(checked: $0.checked, ancestors: block.markerStyleAncestors) : nil }
        let gap = checkbox?.number("gap", fallback: 8) ?? EditorTheme.cgFloat(markerValues["gap"]) ?? theme.listMarkerGap
        let gutter = measured.map { max(gap, $0.width + gap) } ?? 0
        var trailingSpacing = paint.paragraphSpacing(inBlockquote: block.inBlockquote, inList: block.listContext != nil)
        switch block.inlines.last {
        case let .atom(nodeType, _, _, _) where EditorNodeTypes.isHardBreak(nodeType):
            trailingSpacing = 0
        case let .text(text, _) where block.nodeType == "codeBlock" && text.hasSuffix("\n"):
            trailingSpacing = 0
        default: break
        }
        let spacing: CGFloat
        if sheet != nil {
            spacing = omitBottomMargin ? 0 : box.margin.bottom
        } else if block.listContext == nil {
            spacing = theme.usesEditorParagraphSpacing ? trailingSpacing : paint.spacingAfter
        } else {
            let closingSpacing = listItemAncestors(block).reduce(Optional<CGFloat>.none) { result, ancestor in
                let override: CGFloat?
                if disappearingListItemIdentities.contains(ancestor.identity) {
                    override = ancestor.context.isLast ? theme.listSpacingAfter : theme.listItemSpacing
                } else if ancestor.identity == block.listItemBoundary?.identity, block.listItemBoundary?.isFinalRenderableLeaf == true {
                    override = theme.listItemSpacing
                } else { override = nil }
                return override.map { (result ?? 0) + $0 } ?? result
            }
            let nestedSpacing = theme.usesEditorParagraphSpacing && entersNestedListItem ? theme.listItemSpacing : nil
            spacing = closingSpacing ?? nestedSpacing ?? trailingSpacing
        }
        return ListPlacement(marker: marker, markerGutter: gutter, listInset: base + nested + contextual + gutter, quoteInset: block.inBlockquote ? theme.quoteBorderWidth + theme.quoteMarkerGap + theme.quoteIndent : 0, markerColor: color, checkbox: checkbox, itemSpacing: spacing)
    }

    private func prepareBlock(
        _ block: ViewerBlock,
        highlighting: [NativeCodeHighlightRange],
        attachmentOrdinal: Int,
        listMarker: PreparedListMarker?,
        theme: PreparedProseTheme,
        width: CGFloat,
        cursorY: CGFloat,
        omitBottomMargin: Bool,
        disappearingListItemIdentities: Set<Int>,
        entersNestedListItem: Bool,
        displayScale: CGFloat,
        warningSemanticGeneration: String,
        textPreparation: PlainTextPreparation,
        measureOnly: Bool = false
    ) -> BlockPreparationResult {
        let sheet = theme.styleSheet
        let box = sheet?.box(block.nodeType, ancestors: block.styleAncestors.map(\.nodeType)) ?? EditorStyleBox()
        let ancestors = block.styleAncestors.reduce(UIEdgeInsets.zero) { $0.adding(sheet?.box($1.nodeType, ancestors: block.ancestors(before: $1)).outerInsets ?? .zero) }
        let cursorY = cursorY + box.margin.top
        let contentX = theme.contentInsets.left + ancestors.left + box.margin.left
        let contentWidth = max(1, width - theme.contentInsets.left - theme.contentInsets.right - ancestors.left - ancestors.right - box.margin.left - box.margin.right)
        let paint = theme.paint(for: block)
        let placement = listPlacement(block: block, listMarker: listMarker, theme: theme, sheet: sheet, paint: paint, box: box, omitBottomMargin: omitBottomMargin, disappearingListItemIdentities: disappearingListItemIdentities, entersNestedListItem: entersNestedListItem)
        let marker = placement.marker
        let markerGutter = placement.markerGutter
        let listInset = placement.listInset
        let quoteInset = placement.quoteInset
        let markerColor = placement.markerColor
        let checkbox = placement.checkbox
        let codeInset = block.nodeType == "codeBlock" ? theme.codePaddingHorizontal : 0
        let textX = contentX + listInset + quoteInset + codeInset + box.inset.left
        let itemSpacing = placement.itemSpacing
        if block.isBlockAtom, let atoms = theme.viewerAtoms,
           atoms.nodeTypes.contains(block.nodeType),
           case let .atom(nodeType, docPos, attrsJSON, _)? = block.inlines.first {
            let slotWidth = max(1, contentWidth - listInset - quoteInset)
            let height = atoms.height(nodeType: nodeType, docPos: docPos, width: slotWidth)
            let bounds = CGRect(x: textX, y: cursorY, width: slotWidth, height: height)
            var fragments: [PreparedProseFragment] = []
            if block.inBlockquote {
                fragments.append(.init(
                    kind: .border,
                    bounds: CGRect(
                        x: contentX,
                        y: cursorY,
                        width: theme.quoteBorderWidth,
                        height: height
                    ),
                    color: theme.quoteBorderColor.cgColor,
                    strokeWidth: theme.quoteBorderWidth
                ))
            }
            if let marker {
                let markerX = textX - markerGutter
                let markerTop = cursorY + max(0, (height - marker.ascent - marker.descent) / 2)
                let markerBounds = CGRect(
                    x: markerX,
                    y: markerTop,
                    width: marker.width,
                    height: marker.ascent + marker.descent
                )
                fragments.append(.init(
                    kind: .marker,
                    line: marker.line,
                    origin: CGPoint(x: markerX, y: markerTop + marker.ascent),
                    bounds: markerBounds,
                    color: markerColor.cgColor,
                    label: marker.label,
                    checked: marker.checked,
                    styleBox: checkbox
                ))
            }
            let blockBounds = fragments.reduce(bounds) { $0.union($1.bounds) }
            let prepared = PreparedProseBlock(
                fragments: fragments,
                bounds: blockBounds,
                atomSlot: PreparedProseAtomSlot(nodeType: nodeType, docPos: docPos, attrsJSON: attrsJSON, bounds: bounds)
            )
            return .full(BlockPreparation(block: prepared, interactions: [], accessibilityNodes: [], attachment: nil, nextY: blockBounds.maxY + itemSpacing, retainedBytes: prepared.estimatedRetainedBytes))
        }
        if block.nodeType == "image", let image = ViewerImageAttachment.sourceAndDeclaredSize(in: block) {
            let availableImageWidth = max(1, contentWidth - listInset - quoteInset - box.inset.left - box.inset.right)
            let imageWidth = sheet == nil ? availableImageWidth : min(availableImageWidth, image.declaredSize?.width ?? availableImageWidth)
            let provisionalHeight = max(44, min(240, imageWidth * 0.56))
            let declared = image.declaredSize
            let resolvedSize = declared ?? ViewerImageIntrinsicStore.shared.size(for: image.id, source: image.source)
            let height = resolvedSize.map { imageWidth * $0.height / max(1, $0.width) } ?? provisionalHeight
            let bounds = CGRect(x: textX - box.inset.left, y: cursorY, width: imageWidth + box.inset.left + box.inset.right, height: height + box.inset.top + box.inset.bottom)
            let attachment = ViewerImageAttachment(ordinal: attachmentOrdinal, id: image.id, source: image.source, bounds: bounds, declaredSize: declared)
            let fragments = [PreparedProseFragment(kind: .image, bounds: bounds, color: UIColor.systemGray5.cgColor, styleBox: sheet == nil ? nil : box)]
            let prepared = PreparedProseBlock(fragments: fragments, bounds: bounds, imageAttachment: attachment)
            let imageLabel = block.inlines.compactMap { inline -> String? in
                guard case let .atom("image", _, attrsJSON, _) = inline else { return nil }
                let alt = jsonDictionary(attrsJSON)["alt"] as? String
                return alt?.trimmingCharacters(in: .whitespacesAndNewlines)
            }.first
            let accessibleImageLabel = imageLabel.flatMap { $0.isEmpty ? nil : $0 } ?? "Image"
            let node = PreparedProseAccessibilityNode(
                interactionIndex: nil,
                role: .image,
                label: accessibleImageLabel,
                bounds: bounds
            )
            return .full(BlockPreparation(block: prepared, interactions: [], accessibilityNodes: [node], attachment: attachment, nextY: bounds.maxY + itemSpacing, retainedBytes: prepared.estimatedRetainedBytes + 192))
        }
        if block.nodeType == "horizontalRule" || block.nodeType == "horizontal_rule" {
            let thickness = sheet == nil ? theme.ruleThickness : box.number("height", fallback: theme.ruleThickness)
            let ruleX = contentX + listInset + quoteInset + box.inset.left
            let ruleWidth = max(1, contentWidth - listInset - quoteInset - box.inset.left - box.inset.right)
            let y = cursorY + theme.ruleMargin + box.inset.top
            let rule = CGRect(x: ruleX, y: y, width: ruleWidth, height: thickness)
            var fragments: [PreparedProseFragment] = [.init(kind: .rule, bounds: rule, color: theme.ruleColor.cgColor, strokeWidth: thickness)]
            let totalEnd = y + thickness + theme.ruleMargin + box.inset.bottom
            if sheet != nil {
                fragments = [.init(kind: .background, bounds: CGRect(x: contentX, y: cursorY, width: contentWidth, height: totalEnd - cursorY), styleBox: box)]
            }
            if block.inBlockquote {
                fragments.append(.init(kind: .border, bounds: CGRect(x: contentX, y: cursorY, width: theme.quoteBorderWidth, height: totalEnd - cursorY), color: theme.quoteBorderColor.cgColor, strokeWidth: theme.quoteBorderWidth))
            }
            if let marker {
                let markerX = textX - markerGutter
                let markerHeight = marker.ascent + marker.descent
                let markerTop = cursorY + (totalEnd - cursorY - markerHeight) / 2
                let markerBaseline = markerTop + marker.ascent
                let markerBounds = CGRect(x: markerX, y: markerTop, width: marker.width, height: markerHeight)
                fragments.append(.init(kind: .marker, line: marker.line, origin: CGPoint(x: markerX, y: markerBaseline), bounds: markerBounds, color: markerColor.cgColor, label: marker.label, checked: marker.checked, styleBox: checkbox))
            }
            let seedBounds = CGRect(x: contentX, y: cursorY, width: contentWidth, height: totalEnd - cursorY)
            let bounds = fragments.reduce(seedBounds) { $0.union($1.bounds) }
            let prepared = PreparedProseBlock(
                fragments: fragments,
                bounds: bounds
            )
            return .full(BlockPreparation(
                block: prepared,
                interactions: [],
                accessibilityNodes: [PreparedProseAccessibilityNode(
                    interactionIndex: nil,
                    role: .separator,
                    label: "Separator",
                    bounds: bounds
                )],
                attachment: nil,
                nextY: totalEnd + itemSpacing,
                retainedBytes: prepared.estimatedRetainedBytes
            ))
        }

        let availableWidth = max(1, contentWidth - listInset - quoteInset - codeInset * 2 - box.inset.left - box.inset.right)
        let attributed = makeAttributedString(
            block.inlines,
            paint: paint,
            theme: theme,
            warningSemanticGeneration: warningSemanticGeneration,
            paragraphSpacing: paint.paragraphSpacing(inBlockquote: block.inBlockquote, inList: block.listContext != nil),
            ancestors: block.styleAncestors.map(\.nodeType) + [block.nodeType],
            textPreparation: textPreparation
        )
        let highlighted: NSAttributedString
        if highlighting.isEmpty {
            highlighted = attributed.string
        } else {
            let mutable = NSMutableAttributedString(attributedString: attributed.string)
            NativeCodeHighlightPresentation.apply(highlighting, to: mutable)
            highlighted = mutable
        }
        let typesetter = CTTypesetterCreateWithAttributedString(highlighted)
        let text = attributed.string.string as NSString
        var location = 0
        var fragments: [PreparedProseFragment] = []
        var interactionRects: [[CGRect]] = Array(repeating: [], count: attributed.semanticRanges.count)
        var accessibilityRects: [[CGRect]] = Array(repeating: [], count: attributed.accessibilityRanges.count)
        let semanticGeometryRanges = attributed.semanticRanges.enumerated().compactMap { index, semantic -> (index: Int, range: NSRange)? in
            if case .inlineNode = semantic { return nil }
            return (index, semantic.range)
        }
        let holdsInlineNodes = !attributed.inlineNodes.isEmpty
        var inlineNodeLines: [[(rect: CGRect, isRightToLeft: Bool)]] = Array(repeating: [], count: attributed.inlineNodes.count)
        var inlineNodeDirections: [Bool] = Array(repeating: false, count: attributed.inlineNodes.count)
        var inlineNodeCursor = 0
        let accessibilityGeometryRanges = attributed.accessibilityRanges.enumerated().compactMap { index, range -> (index: Int, range: NSRange)? in
            guard range.role == .text else { return nil }
            return (index, range.range)
        }
        var semanticGeometryCursor = 0
        var accessibilityGeometryCursor = 0
        var measuredRectangleCount = 0
        let codeTopInset = (block.nodeType == "codeBlock" ? theme.codePaddingVertical : 0) + box.inset.top
        let firstLineHeight = max(paint.font.lineHeight, paint.lineHeight ?? 0)
        let markerTopProtection = marker.map {
            max(0, ($0.ascent + $0.descent - firstLineHeight) / 2 - codeTopInset)
        } ?? 0
        var textTop = cursorY + codeTopInset + (cursorY == theme.contentInsets.top ? markerTopProtection : 0)
        var firstLineBounds: CGRect?
        let alignment = (paint.textValues["textAlign"] as? String).flatMap(EditorTextAlignment.init(rawValue:))
        let isJustified = alignment == .justify
        let leadingSlackShare: CGFloat = switch alignment {
        case .left: 0
        case .center: 0.5
        case .right: 1
        case .justify, nil: Self.startsRightToLeft(attributed.string) ? 1 : 0
        }
        func alignmentOffset(lineWidth: CGFloat) -> CGFloat {
            max(0, availableWidth - lineWidth) * leadingSlackShare
        }
        while location < attributed.string.length {
            let suggested = CTTypesetterSuggestLineBreak(typesetter, location, availableWidth)
            let count = holdsInlineNodes
                ? EditorInlineNodeEdgeTypesetting.lineLength(
                    max(1, suggested),
                    from: location,
                    keepingEdgesAttachedIn: attributed.string
                )
                : max(1, suggested)
            let shapedLine = CTTypesetterCreateLine(typesetter, CFRange(location: location, length: count))
            let shouldJustify = isJustified && location + count < attributed.string.length && (attributed.string.string as NSString).character(at: location + count - 1) != 10
            let line = shouldJustify ? CTLineCreateJustifiedLine(shapedLine, 1, availableWidth) ?? shapedLine : shapedLine
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let naturalHeight = ascent + descent + leading
            var requestedHeight = paint.lineHeight ?? 0
            attributed.string.enumerateAttribute(editorInlineLineHeightAttribute, in: NSRange(location: location, length: count)) { value, _, _ in
                requestedHeight = max(requestedHeight, EditorTheme.cgFloat(value) ?? 0)
            }
            let growth = holdsInlineNodes
                ? EditorInlineNodeBoxSlicing.lineGrowth(in: NSRange(location: location, length: count), of: attributed.string)
                : (above: 0, below: 0)
            let unpaddedLineHeight = max(naturalHeight, requestedHeight)
            let lineHeight = unpaddedLineHeight + growth.above + growth.below
            let baseline = textTop + growth.above + (unpaddedLineHeight - naturalHeight) / 2 + ascent
            let lineTextX = textX + alignmentOffset(lineWidth: lineWidth)
            let lineBounds = CGRect(x: lineTextX, y: textTop, width: min(availableWidth, max(0, lineWidth)), height: lineHeight)
            fragments.append(contentsOf: inlineBackgroundFragments(for: line, bounds: lineBounds))
            let lineRange = NSRange(location: location, length: count)
            fragments.append(.init(kind: .text, line: line, origin: CGPoint(x: lineTextX, y: baseline), bounds: lineBounds))
            fragments.append(contentsOf: strikeFragments(
                for: line,
                lineOrigin: CGPoint(x: lineTextX, y: baseline),
                displayScale: displayScale
            ))
            appendShapedRects(
                ranges: semanticGeometryRanges,
                line: line,
                lineRange: lineRange,
                lineBounds: lineBounds,
                textX: lineTextX,
                displayScale: displayScale,
                rangeCursor: &semanticGeometryCursor,
                to: &interactionRects
            )
            if measureOnly {
                guard attributed.semanticRanges.isEmpty, attributed.atoms.isEmpty,
                      attributed.accessibilityRanges.count <= 1 else { return .unsupportedMeasurement }
                if let range = accessibilityGeometryRanges.first?.range {
                    let glyphRuns = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
                    var intersections = 0
                    for run in glyphRuns {
                        let stringRange = CTRunGetStringRange(run)
                        let overlap = NSIntersectionRange(
                            NSIntersectionRange(range, lineRange),
                            NSRange(location: stringRange.location, length: stringRange.length)
                        )
                        if overlap.length > 0 { intersections += 1 }
                    }
                    guard intersections <= 1 else { return .unsupportedMeasurement }
                    measuredRectangleCount += intersections
                }
            } else {
                appendShapedRects(
                    ranges: accessibilityGeometryRanges,
                    line: line,
                    lineRange: lineRange,
                    lineBounds: lineBounds,
                    textX: lineTextX,
                    displayScale: displayScale,
                    rangeCursor: &accessibilityGeometryCursor,
                    to: &accessibilityRects
                )
            }
            if firstLineBounds == nil { firstLineBounds = lineBounds }
            if holdsInlineNodes {
                appendInlineNodeLineRects(
                    attributed,
                    line: line,
                    lineRange: lineRange,
                    lineOrigin: CGPoint(x: lineTextX, y: baseline),
                    nodeCursor: &inlineNodeCursor,
                    directions: &inlineNodeDirections,
                    to: &inlineNodeLines
                )
            }
            for atom in attributed.atoms where NSIntersectionRange(atom.range, lineRange).length > 0 {
                let offset = CGFloat(CTLineGetOffsetForStringIndex(line, atom.range.location, nil))
                let atomBounds = CGRect(
                    x: lineTextX + offset,
                    y: baseline - atom.metrics.ascent,
                    width: atom.metrics.width,
                    height: atom.metrics.ascent + atom.metrics.descent
                )
                fragments.append(contentsOf: strikeFragments(for: atom.line, lineOrigin: CGPoint(x: atomBounds.minX + atom.appearance.padding.left, y: baseline), displayScale: displayScale))
                fragments.append(
                    .init(
                        kind: .atom,
                        line: atom.line,
                        origin: CGPoint(x: atomBounds.minX + atom.appearance.padding.left, y: baseline),
                        bounds: atomBounds,
                        color: atom.appearance.background.cgColor,
                        borderColor: atom.appearance.borderColor?.cgColor,
                        cornerRadius: atom.appearance.radius,
                        strokeWidth: atom.appearance.borderWidth,
                        padding: atom.appearance.padding,
                        label: atom.label,
                        styleBox: atom.appearance.styleBox
                    )
                )
            }
            location += count
            textTop += lineHeight
            if Self.paragraphSeparators.contains(text.character(at: location - 1)) {
                let style = attributed.string.attribute(.paragraphStyle, at: location - 1, effectiveRange: nil) as? NSParagraphStyle
                textTop += style?.paragraphSpacing ?? 0
            }
        }
        for (index, inlineNode) in attributed.inlineNodes.enumerated() {
            let pieces = EditorInlineNodeBoxSlicing.pieces(lineRects: inlineNodeLines[index], box: inlineNode.node.box)
            fragments.append(contentsOf: pieces.map {
                PreparedProseFragment(kind: .inlineNode, bounds: $0.rect, styleBox: inlineNode.node.box, inlineNodePiece: $0)
            })
            interactionRects[inlineNode.semanticIndex] = pieces.map(\.rect)
        }
        let endsWithLineBreak = text.length > 0 && (Self.paragraphSeparators.contains(text.character(at: text.length - 1))
            || text.character(at: text.length - 1) == Self.lineSeparator)
        if fragments.isEmpty || endsWithLineBreak {
            let fallbackHeight = paint.lineHeight ?? paint.font.lineHeight
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{200B}", attributes: baseAttributes(paint)))
            let lineTextX = textX + alignmentOffset(lineWidth: 0)
            let lineBounds = CGRect(x: lineTextX, y: textTop, width: 0, height: fallbackHeight)
            fragments.append(.init(kind: .text, line: line, origin: CGPoint(x: lineTextX, y: textTop + paint.font.ascender), bounds: lineBounds))
            if firstLineBounds == nil { firstLineBounds = lineBounds }
            textTop += fallbackHeight
        }
        let textEnd = textTop
        let totalEnd = textEnd + (block.nodeType == "codeBlock" ? theme.codePaddingVertical : 0) + box.inset.bottom
        let blockRect = CGRect(x: contentX, y: cursorY, width: contentWidth, height: max(0, totalEnd - cursorY))
        if sheet != nil {
            fragments.insert(.init(kind: .background, bounds: blockRect, styleBox: box), at: 0)
        } else if block.nodeType == "codeBlock" {
            fragments.insert(.init(kind: .background, bounds: blockRect, color: theme.codeBackground.cgColor, cornerRadius: theme.codeRadius), at: 0)
        }
        if block.inBlockquote {
            let border = CGRect(x: contentX, y: cursorY, width: theme.quoteBorderWidth, height: max(0, totalEnd - cursorY))
            fragments.append(.init(kind: .border, bounds: border, color: theme.quoteBorderColor.cgColor, strokeWidth: theme.quoteBorderWidth))
        }
        if let marker, let firstLineBounds {
            let markerX = textX - markerGutter
            let markerHeight = marker.ascent + marker.descent
            let markerTop = firstLineBounds.midY - markerHeight / 2
            let markerBaseline = markerTop + marker.ascent
            let markerBounds = CGRect(
                x: markerX,
                y: markerTop,
                width: marker.width,
                height: markerHeight
            )
            fragments.append(.init(kind: .marker, line: marker.line, origin: CGPoint(x: markerX, y: markerBaseline), bounds: markerBounds, color: markerColor.cgColor, label: marker.label, checked: marker.checked, styleBox: checkbox))
        }
        let seedBounds = CGRect(x: contentX, y: cursorY, width: contentWidth, height: max(0, totalEnd - cursorY))
        let bounds = fragments.reduce(seedBounds) { $0.union($1.bounds) }
        if measureOnly {
            var summary: [TableCellAccessibilitySummary] = []
            if measuredRectangleCount > 0, let range = attributed.accessibilityRanges.first {
                let label = range.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty {
                    let role: PreparedProseAccessibilityNode.Role =
                        block.nodeType == "heading" || theme.headings[block.nodeType] != nil ? .heading : .text
                    summary.append(TableCellAccessibilitySummary(
                        interactionIndex: nil,
                        role: role,
                        label: label,
                        rectangleCount: measuredRectangleCount,
                        sourceBlockIndex: 0
                    ))
                }
            }
            return .measured(BlockMeasurement(
                bounds: bounds,
                nextY: totalEnd + itemSpacing,
                accessibilitySummary: summary
            ))
        }
        let prepared = PreparedProseBlock(fragments: fragments, bounds: bounds)
        var interactions: [PreparedProseInteraction] = []
        var interactionIndexBySemanticIndex: [Int: Int] = [:]
        for (semanticIndex, semantic) in attributed.semanticRanges.enumerated() {
            let rects = interactionRects[semanticIndex]
            guard !rects.isEmpty else { continue }
            let interaction: PreparedProseInteraction
            switch semantic {
            case let .link(_, href, text):
                interaction = PreparedProseInteraction(kind: .link, rects: rects, href: href, visibleText: text, docPos: nil, label: text, attrsJSON: nil)
            case let .mention(_, docPos, label, attrsJSON):
                interaction = PreparedProseInteraction(kind: .mention, rects: rects, href: nil, visibleText: label, docPos: docPos, label: label, attrsJSON: attrsJSON)
            case let .inlineNode(_, nodeType, docPos, text, attrsJSON):
                interaction = PreparedProseInteraction(
                    kind: .inlineNode,
                    rects: rects,
                    href: nil,
                    visibleText: text,
                    docPos: docPos,
                    label: text,
                    attrsJSON: attrsJSON,
                    nodeType: nodeType
                )
            }
            interactionIndexBySemanticIndex[semanticIndex] = interactions.count
            interactions.append(interaction)
        }
        let markerLabel = block.listItemBoundary?.isFirstRenderableLeaf == true
            ? block.listContext.map { context in
                context.kind == "task" ? (context.checked ? "Checked" : "Unchecked") : "Item"
            }
            : nil
        var markerPendingPresences: Set<PreparedProseAccessibilityNode.Presence> = markerLabel == nil ? [] : [.inlineNodesPressable, .inlineNodesPlain]
        let accessibilityNodes = attributed.accessibilityRanges.enumerated().compactMap { index, range -> PreparedProseAccessibilityNode? in
            let label = range.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return nil }
            let consumedPresences: Set<PreparedProseAccessibilityNode.Presence> = range.presence == .always
                ? markerPendingPresences
                : markerPendingPresences.intersection([range.presence])
            markerPendingPresences.subtract(consumedPresences)
            let accessibleLabel: String
            if let markerLabel, !consumedPresences.isEmpty {
                accessibleLabel = "\(markerLabel), \(label)"
            } else {
                accessibleLabel = label
            }
            let interactionIndex: Int?
            let role: PreparedProseAccessibilityNode.Role
            let rects: [CGRect]
            switch range.role {
            case .text:
                interactionIndex = nil
                role = block.nodeType == "heading" || theme.headings[block.nodeType] != nil ? .heading : .text
                rects = accessibilityRects[index]
            case let .link(semanticIndex):
                interactionIndex = interactionIndexBySemanticIndex[semanticIndex]
                role = interactionIndex == nil ? .text : .link
                rects = interactionRects[semanticIndex]
            case let .mention(semanticIndex):
                interactionIndex = interactionIndexBySemanticIndex[semanticIndex]
                role = interactionIndex == nil ? .text : .mention
                rects = interactionRects[semanticIndex]
            case let .inlineNode(semanticIndex):
                interactionIndex = interactionIndexBySemanticIndex[semanticIndex]
                role = interactionIndex == nil ? .text : .inlineNode
                rects = interactionRects[semanticIndex]
            }
            guard !rects.isEmpty else { return nil }
            return PreparedProseAccessibilityNode(
                interactionIndex: interactionIndex,
                role: role,
                label: accessibleLabel,
                rects: rects,
                presence: range.presence
            )
        }
        return .full(BlockPreparation(
            block: prepared,
            interactions: interactions,
            accessibilityNodes: accessibilityNodes,
            attachment: nil,
            nextY: totalEnd + itemSpacing,
            retainedBytes: 256 + attributed.retainedBytes + prepared.estimatedRetainedBytes
        ))
    }

    private func appendInlineNodeLineRects(
        _ attributed: PreparedAttributedBlock,
        line: CTLine,
        lineRange: NSRange,
        lineOrigin: CGPoint,
        nodeCursor: inout Int,
        directions: inout [Bool],
        to lineRects: inout [[(rect: CGRect, isRightToLeft: Bool)]]
    ) {
        let nodes = attributed.inlineNodes
        while nodes.indices.contains(nodeCursor), NSMaxRange(nodes[nodeCursor].range) <= lineRange.location {
            nodeCursor += 1
        }
        for index in nodeCursor..<nodes.count {
            let node = nodes[index]
            guard node.range.location < NSMaxRange(lineRange) else { break }
            let lineCharacters = NSIntersectionRange(node.range, lineRange)
            guard lineCharacters.length > 0 else { continue }
            if lineCharacters.location == node.range.location {
                let startGlyph = EditorInlineNodeEdgeTypesetting.firstGlyphRange(in: attributed.string, edgeRange: node.startEdge)
                directions[index] = EditorInlineNodeEdgeTypesetting.isRightToLeft(characterAt: startGlyph.location, in: line)
            }
            let boxed = NSMaxRange(node.range) <= NSMaxRange(lineRange)
                ? lineCharacters
                : EditorInlineNodeBoxSlicing.trimmingTrailingWhitespace(of: lineCharacters, in: attributed.string)
            guard let horizontal = Self.glyphExtent(of: boxed, in: line) else { continue }
            let vertical = EditorInlineNodeBoxSlicing.fontExtent(of: boxed, in: attributed.string)
            lineRects[index].append((
                CGRect(
                    x: lineOrigin.x + horizontal.lowerBound,
                    y: lineOrigin.y - vertical.ascender,
                    width: horizontal.upperBound - horizontal.lowerBound,
                    height: vertical.ascender - vertical.descender
                ),
                directions[index]
            ))
        }
    }

    private static func startsRightToLeft(_ text: NSAttributedString) -> Bool {
        firstStrongRightToLeft?.firstMatch(in: text.string, range: NSRange(location: 0, length: text.length)) != nil
    }

    private static func glyphExtent(of characters: NSRange, in line: CTLine) -> ClosedRange<CGFloat>? {
        let wholeRun = CFRange(location: 0, length: 0)
        var extent: ClosedRange<CGFloat>?
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let runCharacters = CTRunGetStringRange(run)
            let glyphCount = CTRunGetGlyphCount(run)
            guard glyphCount > 0,
                  NSIntersectionRange(NSRange(location: runCharacters.location, length: runCharacters.length), characters).length > 0
            else { continue }
            var indices = [CFIndex](repeating: 0, count: glyphCount)
            var positions = [CGPoint](repeating: .zero, count: glyphCount)
            var advances = [CGSize](repeating: .zero, count: glyphCount)
            CTRunGetStringIndices(run, wholeRun, &indices)
            CTRunGetPositions(run, wholeRun, &positions)
            CTRunGetAdvances(run, wholeRun, &advances)
            for glyph in 0..<glyphCount where NSLocationInRange(indices[glyph], characters) {
                let lower = positions[glyph].x
                let upper = lower + advances[glyph].width
                extent = extent.map { min($0.lowerBound, lower)...max($0.upperBound, upper) } ?? lower...upper
            }
        }
        return extent
    }

    private func appendShapedRects(
        ranges: [(index: Int, range: NSRange)],
        line: CTLine,
        lineRange: NSRange,
        lineBounds: CGRect,
        textX: CGFloat,
        displayScale: CGFloat,
        rangeCursor: inout Int,
        to rects: inout [[CGRect]]
    ) {
        guard ranges.indices.contains(rangeCursor) else { return }
        while ranges.indices.contains(rangeCursor), ranges[rangeCursor].range.upperBound <= lineRange.location {
            rangeCursor += 1
        }
        guard ranges.indices.contains(rangeCursor) else { return }
        guard ranges[rangeCursor].range.location < lineRange.upperBound else { return }
        let glyphRuns = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        var index = rangeCursor
        while ranges.indices.contains(index), ranges[index].range.location < lineRange.upperBound {
            let geometryRange = ranges[index]
            let range = geometryRange.range
            var visualPieces: [(rect: CGRect, rightToLeft: Bool)] = []
            for run in glyphRuns {
                let stringRange = CTRunGetStringRange(run)
                let runRange = NSRange(location: stringRange.location, length: stringRange.length)
                let overlap = NSIntersectionRange(NSIntersectionRange(range, lineRange), runRange)
                guard overlap.length > 0 else { continue }
                accessibilityEndpointReadObserverForTesting?()
                let start = CGFloat(CTLineGetOffsetForStringIndex(line, overlap.location, nil))
                accessibilityEndpointReadObserverForTesting?()
                let end = CGFloat(CTLineGetOffsetForStringIndex(line, overlap.location + overlap.length, nil))
                visualPieces.append((
                    CGRect(
                        x: textX + min(start, end),
                        y: lineBounds.minY,
                        width: max(1 / displayScale, abs(end - start)),
                        height: lineBounds.height
                    ),
                    CTRunGetStatus(run).contains(.rightToLeft)
                ))
            }
            var priorDirection: Bool?
            for piece in visualPieces.sorted(by: { PreparedProseInteractionGeometry.visualOrder($0.rect, $1.rect) }) {
                PreparedProseInteractionGeometry.appendSameLinePiece(
                    piece.rect,
                    to: &rects[geometryRange.index],
                    mayMergeWithPrior: priorDirection == piece.rightToLeft
                )
                priorDirection = piece.rightToLeft
            }
            index += 1
        }
    }

}
