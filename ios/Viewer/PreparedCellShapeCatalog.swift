import Foundation
import UIKit

/// A source-neutral cell shape is retained only through a live parent layout.
struct PreparedCellShapeKey: Hashable {
    let contentKey: String
    let widthPixels: Int
    let scaleBits: UInt64
    let styleDigest: String
    let atomGeometryDigest: String
    let imageGeometryDigest: String
    let format = 1
}

final class PreparedCellShape {
    let key: PreparedCellShapeKey
    let localLayout: PreparedProseLayout

    init(key: PreparedCellShapeKey, localLayout: PreparedProseLayout) {
        self.key = key
        self.localLayout = localLayout
    }

    var retainedBytes: Int { localLayout.retainedBytes }

    /// The neutral layout owns a second wrapper/table/cell graph. Charging the
    /// full local-layout estimate is intentionally conservative because Core
    /// Text leaves are shared while the wrappers are not.
    var catalogRetainedBytes: Int {
        localLayout.currentRetainedBytes + 256 + key.contentKey.utf8.count
            + key.styleDigest.utf8.count + key.atomGeometryDigest.utf8.count
            + key.imageGeometryDigest.utf8.count
    }
}

private final class PreparedCellShapeReference {
    weak var shape: PreparedCellShape?
    init(_ shape: PreparedCellShape) { self.shape = shape }
}

struct PreparedCellGeometryDigest {
    fileprivate(set) var atoms: [String] = []
    fileprivate(set) var images: [String] = []

    fileprivate mutating func append(_ block: ViewerBlock, theme: PreparedProseTheme) {
        for inline in block.inlines {
            guard case let .atom(nodeType, docPos, attrsJSON, _) = inline else { continue }
            if theme.viewerAtoms?.nodeTypes.contains(nodeType) == true {
                let measurement = theme.viewerAtoms?.measurements[String(docPos)]
                let measuredWidth = measurement?["width"] ?? -1
                let measuredHeight = measurement?["height"] ?? theme.viewerAtoms?.estimatedHeights[nodeType] ?? 0
                atoms.append("\(nodeType):\(measuredWidth.bitPattern):\(measuredHeight.bitPattern)")
            }
            if let image = ViewerImageAttachment.sourceAndDeclaredSize(nodeType: nodeType, docPos: docPos, attrsJSON: attrsJSON) {
                let resolved = image.declaredSize ?? ViewerImageIntrinsicStore.shared.size(for: image.id, source: image.source)
                images.append("\(Double(resolved?.width ?? 0).bitPattern):\(Double(resolved?.height ?? 0).bitPattern)")
            }
        }
    }
}

private struct PreparedCellGeometryDigestKey: Hashable {
    let semanticKey: String
    let atomGeneration: String?
    let atomRevision: String?

    init(_ document: ViewerDocument, theme: PreparedProseTheme) {
        semanticKey = document.semanticKey
        atomGeneration = theme.viewerAtoms?.generation
        atomRevision = theme.viewerAtoms?.revision
    }
}

final class PreparedCellShapeBuildContext {
    private let catalog: PreparedCellShapeCatalog
    private var resolved: [PreparedCellShapeKey: PreparedCellShapeReference] = [:]
    private var pins: [ObjectIdentifier: PreparedCellShapeReference] = [:]
    private var geometryDigests: [PreparedCellGeometryDigestKey: PreparedCellGeometryDigest] = [:]
    private(set) var geometryBlockVisitsForTesting = 0
    private var closed = false

    fileprivate init(
        catalog: PreparedCellShapeCatalog,
        resolved: [PreparedCellShapeKey: PreparedCellShapeReference] = [:],
        pins: [ObjectIdentifier: PreparedCellShapeReference] = [:]
    ) {
        self.catalog = catalog
        self.resolved = resolved
        self.pins = pins
    }

    func fork() -> PreparedCellShapeBuildContext { catalog.newBuildContext() }

    enum Resolution {
        case uncached
        case cached(PreparedCellShape)
        case fresh
    }

    func beginResolution(_ key: PreparedCellShapeKey) -> Resolution {
        if closed { return .uncached }
        if let shape = resolved[key]?.shape { return .cached(shape) }
        if let shape = catalog.acquireForBuild(key) {
            rememberPinned(shape)
            return .cached(shape)
        }
        return .fresh
    }

    func stage(_ fresh: PreparedProseLayout, for key: PreparedCellShapeKey) -> (PreparedCellShape, PreparedCellShape) {
        let candidate = PreparedCellShape(key: key, localLayout: fresh.sourceNeutralized(semanticKey: UUID().uuidString))
        let shape = catalog.stageForBuild(candidate)
        rememberPinned(shape)
        return (candidate, shape)
    }

    func resolve(
        _ key: PreparedCellShapeKey,
        build: () throws -> PreparedProseLayout,
        bind: (PreparedCellShape) -> PreparedProseLayout?
    ) throws -> PreparedProseLayout {
        switch beginResolution(key) {
        case .uncached: return try build()
        case let .cached(shape):
            if let bound = bind(shape) { return bound.withCellShape(shape) }
            return try build()
        case .fresh:
            let fresh = try build()
            let (candidate, shape) = stage(fresh, for: key)
            if shape !== candidate, let bound = bind(shape) { return bound.withCellShape(shape) }
            return fresh.withCellShape(shape)
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        catalog.releaseBuildPins(pins.values.compactMap(\.shape))
        pins.removeAll()
        resolved.removeAll()
        geometryDigests.removeAll()
    }

    func geometryDigest(of document: ViewerDocument, theme: PreparedProseTheme) -> PreparedCellGeometryDigest {
        if let digest = geometryDigests[PreparedCellGeometryDigestKey(document, theme: theme)] { return digest }
        var collected = PreparedCellGeometryDigest()
        var starts: [String: (atoms: Int, images: Int)] = [:]
        document.forEachBlockInSourceOrder({ current, index, block in
            if index == 0 { starts[current.semanticKey] = (collected.atoms.count, collected.images.count) }
            geometryBlockVisitsForTesting += 1
            collected.append(block, theme: theme)
        }, finishing: { current in
            let start = starts[current.semanticKey] ?? (collected.atoms.count, collected.images.count)
            geometryDigests[PreparedCellGeometryDigestKey(current, theme: theme)] = PreparedCellGeometryDigest(
                atoms: Array(collected.atoms[start.atoms...]),
                images: Array(collected.images[start.images...])
            )
        })
        return collected
    }

    fileprivate func rememberPinned(_ shape: PreparedCellShape) {
        if let previous = resolved.removeValue(forKey: shape.key)?.shape { release(previous) }
        if resolved.count >= TableCellLayoutStore.maximumResidentLayouts {
            for (key, reference) in resolved where reference.shape == nil { resolved.removeValue(forKey: key) }
            if resolved.count >= TableCellLayoutStore.maximumResidentLayouts, let key = resolved.keys.first {
                if let previous = resolved.removeValue(forKey: key)?.shape { release(previous) }
            }
            pins = pins.filter { $0.value.shape != nil }
        }
        let reference = PreparedCellShapeReference(shape)
        resolved[shape.key] = reference
        pins[ObjectIdentifier(shape)] = reference
    }

    private func release(_ shape: PreparedCellShape) {
        if pins.removeValue(forKey: ObjectIdentifier(shape)) != nil { catalog.releaseBuildPins([shape]) }
    }

}

/// Private index owned by `PreparedProseLayoutCache`; it never publishes a layout.
final class PreparedCellShapeCatalog {
    private let lock = NSLock()
    private var entries: [PreparedCellShapeKey: PreparedCellShapeReference] = [:]
    private var buildPins: [ObjectIdentifier: (reference: PreparedCellShapeReference, count: Int)] = [:]
    private var owners: [ObjectIdentifier: Set<PreparedCellShapeKey>] = [:]
    private var ownerCounts: [ObjectIdentifier: Int] = [:]
    private var stagedSincePrune = 0
    private(set) var prunePassesForTesting = 0

    func newBuildContext(reusing layouts: [PreparedProseLayout] = []) -> PreparedCellShapeBuildContext {
        var shapes: [PreparedCellShapeKey: PreparedCellShape] = [:]
        let capacity = TableCellLayoutStore.maximumResidentLayouts
        for layout in layouts {
            guard shapes.count < capacity else { break }
            collectShapes(in: layout, into: &shapes, maximumCount: capacity)
        }
        guard !shapes.isEmpty else { return PreparedCellShapeBuildContext(catalog: self) }
        var resolved: [PreparedCellShapeKey: PreparedCellShapeReference] = [:]
        var pins: [ObjectIdentifier: PreparedCellShapeReference] = [:]
        resolved.reserveCapacity(shapes.count)
        pins.reserveCapacity(shapes.count)
        lock.lock()
        if entries.isEmpty { entries.reserveCapacity(shapes.count) }
        if buildPins.isEmpty { buildPins.reserveCapacity(shapes.count) }
        for shape in shapes.values {
            let (retained, reference) = stageLocked(shape)
            resolved[retained.key] = reference
            pins[ObjectIdentifier(retained)] = reference
        }
        lock.unlock()
        return PreparedCellShapeBuildContext(catalog: self, resolved: resolved, pins: pins)
    }

    func acquireForBuild(_ key: PreparedCellShapeKey) -> PreparedCellShape? {
        lock.lock()
        defer { lock.unlock() }
        guard let reference = entries[key], let shape = reference.shape else { return nil }
        pinLocked(shape, reference: reference)
        return shape
    }

    func stageForBuild(_ shape: PreparedCellShape) -> PreparedCellShape {
        lock.lock()
        defer { lock.unlock() }
        return stageLocked(shape).0
    }

    private func stageLocked(_ shape: PreparedCellShape) -> (PreparedCellShape, PreparedCellShapeReference) {
        stagedSincePrune += 1
        if stagedSincePrune >= TableCellLayoutStore.maximumResidentLayouts {
            pruneLocked()
            stagedSincePrune = 0
        }
        let retained: PreparedCellShape
        let reference: PreparedCellShapeReference
        if let existing = entries[shape.key], let live = existing.shape {
            retained = live
            reference = existing
        } else {
            retained = shape
            reference = PreparedCellShapeReference(shape)
            entries[shape.key] = reference
        }
        pinLocked(retained, reference: reference)
        return (retained, reference)
    }

    private func pinLocked(_ shape: PreparedCellShape, reference: PreparedCellShapeReference) {
        let identifier = ObjectIdentifier(shape)
        let previous = buildPins[identifier]
        let count = previous?.reference.shape === shape ? (previous?.count ?? 0) : 0
        buildPins[identifier] = (reference, count + 1)
    }

    func releaseBuildPins(_ shapes: [PreparedCellShape]) {
        lock.lock()
        for shape in shapes {
            let identifier = ObjectIdentifier(shape)
            guard let pin = buildPins[identifier], pin.reference.shape === shape else { continue }
            if pin.count == 1 { buildPins.removeValue(forKey: identifier) } else { buildPins[identifier] = (pin.reference, pin.count - 1) }
        }
        pruneLocked()
        lock.unlock()
    }

    func retainParent(_ layout: PreparedProseLayout) {
        lock.lock()
        let identifier = ObjectIdentifier(layout)
        ownerCounts[identifier, default: 0] += 1
        if owners[identifier] == nil {
            var shapes: [PreparedCellShapeKey: PreparedCellShape] = [:]
            collectShapes(in: layout, into: &shapes)
            owners[identifier] = Set(shapes.keys)
            for (key, shape) in shapes where entries[key]?.shape == nil { entries[key] = PreparedCellShapeReference(shape) }
        }
        lock.unlock()
    }

    func releaseParent(_ layout: PreparedProseLayout) {
        lock.lock()
        let identifier = ObjectIdentifier(layout)
        let remaining = max(0, (ownerCounts[identifier] ?? 1) - 1)
        if remaining == 0 {
            ownerCounts.removeValue(forKey: identifier)
            owners.removeValue(forKey: identifier)
        } else {
            ownerCounts[identifier] = remaining
        }
        pruneLocked()
        lock.unlock()
    }

    var countForTesting: Int {
        lock.lock(); defer { lock.unlock() }
        pruneLocked()
        return entries.count
    }

    var retainedBytesForTesting: Int {
        lock.lock(); defer { lock.unlock() }
        pruneLocked()
        return entries.values.reduce(0) { $0 + ($1.shape?.catalogRetainedBytes ?? 0) }
    }

    private func pruneLocked() {
        prunePassesForTesting += 1
        buildPins = buildPins.filter { $0.value.reference.shape != nil }
        let owned = Set(owners.values.flatMap { $0 })
        entries = entries.filter { key, reference in
            guard let shape = reference.shape else { return false }
            return owned.contains(key) || (buildPins[ObjectIdentifier(shape)]?.count ?? 0) > 0
        }
    }

    private func collectShapes(
        in layout: PreparedProseLayout,
        into destination: inout [PreparedCellShapeKey: PreparedCellShape],
        maximumCount: Int = Int.max
    ) {
        layout.forEachRetainedLayout { retained in
            if destination.count < maximumCount, let shape = retained.cellShape { destination[shape.key] = shape }
        }
    }
}

private extension ProseLayoutKey {
    func sourceNeutralized(semanticKey: String) -> ProseLayoutKey {
        ProseLayoutKey(
            semanticKey: semanticKey,
            widthPixels: widthPixels,
            themeDigest: themeDigest,
            nativeFontRevision: nativeFontRevision,
            fontEnvironmentRevision: fontEnvironmentRevision,
            displayScale: CGFloat(Double(bitPattern: displayScaleBits)),
            attachmentRevision: 0,
            generationIdentity: "cell-shape",
            semanticGenerationIdentity: "cell-shape"
        )
    }
}

private extension PreparedProseLayout {
    func sourceNeutralized(semanticKey: String) -> PreparedProseLayout {
        let neutralBlocks = blocks.map { block -> PreparedProseBlock in
            let neutralTable = block.tableSurface.map { $0.sourceNeutralized() }
            let neutralAtom = block.atomSlot.map {
                PreparedProseAtomSlot(nodeType: $0.nodeType, docPos: 0, attrsJSON: "", bounds: $0.bounds)
            }
            let neutralImage = block.imageAttachment.map {
                ViewerImageAttachment(ordinal: $0.ordinal, id: "", source: "", bounds: $0.bounds, declaredSize: $0.declaredSize)
            }
            return PreparedProseBlock(
                fragments: block.fragments,
                bounds: block.bounds,
                atomSlot: neutralAtom,
                imageAttachment: neutralImage,
                tableSurface: neutralTable,
                tableBounds: block.tableBounds
            )
        }
        return PreparedProseLayout(
            key: key.sourceNeutralized(semanticKey: semanticKey),
            size: size,
            blocks: neutralBlocks,
            interactions: interactions.map {
                PreparedProseInteraction(
                    kind: $0.kind,
                    rects: $0.rects,
                    href: $0.href,
                    visibleText: $0.visibleText,
                    docPos: nil,
                    label: $0.label,
                    attrsJSON: nil,
                    nodeType: $0.nodeType,
                    sourceBlockIndex: $0.sourceBlockIndex
                )
            },
            accessibilityNodes: accessibilityNodes,
            imageAttachments: imageAttachments.map {
                ViewerImageAttachment(ordinal: $0.ordinal, id: "", source: "", bounds: $0.bounds, declaredSize: $0.declaredSize)
            },
            retainedBytes: ownRetainedBytes + neutralBlocks.reduce(0) { $0 + ($1.tableSurface?.retainedBytes ?? 0) },
            decorations: decorations,
            highlightingRequest: nil,
            highlightingResolved: false
        )
    }
}

private extension ViewerTableSurface {
    func sourceNeutralized() -> ViewerTableSurface {
        let store = TableCellLayoutStore()
        return ViewerTableSurface(
            identity: "cell-table",
            hostViewportWidth: hostViewportWidth,
            style: style,
            direction: direction,
            layout: layout,
            cells: cells.map { cell in
                let rebuild = cell.prepareContent
                let semanticKey = "cell-shape:\(cell.sourceIndex)"
                let key = cell.contentKey.sourceNeutralized(semanticKey: semanticKey)
                return PreparedViewerTableCell(
                    copyingGeometry: cell,
                    contentKey: key,
                    attributesKey: nil,
                    layoutStore: store,
                    prepareContent: { rebuild().sourceNeutralized(semanticKey: semanticKey) }
                )
            },
            preparationError: preparationError,
            displayScale: displayScale
        )
    }

}

func preparedCellShapeKey(
    contentKey: String,
    document: ViewerDocument,
    widthPixels: Int,
    theme: PreparedProseTheme,
    key: ProseLayoutKey,
    context: PreparedCellShapeBuildContext
) -> PreparedCellShapeKey {
    let geometry = context.geometryDigest(of: document, theme: theme)
    return PreparedCellShapeKey(
        contentKey: contentKey,
        widthPixels: widthPixels,
        scaleBits: key.displayScaleBits,
        styleDigest: "\(theme.cellShapeStyleDigest):\(key.nativeFontRevision):\(key.fontEnvironmentRevision):\(Double(theme.fontScale).bitPattern):\(theme.tableDirection?.rawValue ?? "")",
        atomGeometryDigest: geometry.atoms.joined(separator: "|"),
        imageGeometryDigest: geometry.images.joined(separator: "|")
    )
}
