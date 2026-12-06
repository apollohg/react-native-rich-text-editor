import CoreText
import UIKit

/// Validates the physical-width identity before it crosses into an integer key.
enum ProseLayoutMetrics {
    static func widthPixels(widthPoints: CGFloat, scale: CGFloat) -> Int? {
        guard widthPoints.isFinite, widthPoints > 0, scale.isFinite, scale > 0 else {
            return nil
        }
        let physicalWidth = widthPoints * scale
        guard physicalWidth.isFinite, physicalWidth > 0 else { return nil }
        let roundedWidth = physicalWidth.rounded()
        // `CGFloat(Int.max)` rounds up to 2^63 on 64-bit platforms. Its predecessor
        // is the largest floating-point value that remains safe to convert to `Int`.
        guard roundedWidth.isFinite,
              roundedWidth > 0,
              roundedWidth <= CGFloat(Int.max).nextDown
        else {
            return nil
        }
        return Int(roundedWidth)
    }

    static func canonicalWidth(widthPixels: Int, scale: CGFloat) -> CGFloat {
        CGFloat(widthPixels) / scale
    }
}

struct ProseLayoutKey: Hashable {
    let semanticKey: String
    let widthPixels: Int
    let themeDigest: String
    let nativeFontRevision: UInt64
    let fontEnvironmentRevision: UInt64
    let displayScaleBits: UInt64
    let attachmentRevision: UInt64
    let generationIdentity: String
    /// Immutable semantic identity used only by generation-scoped diagnostics.
    /// It intentionally excludes layout, attachment, and font replacements.
    let semanticGenerationIdentity: String

    init(
        semanticKey: String,
        widthPixels: Int,
        themeDigest: String,
        nativeFontRevision: UInt64,
        fontEnvironmentRevision: UInt64,
        displayScale: CGFloat,
        attachmentRevision: UInt64,
        generationIdentity: String,
        semanticGenerationIdentity: String
    ) {
        self.semanticKey = semanticKey
        self.widthPixels = widthPixels
        self.themeDigest = themeDigest
        self.nativeFontRevision = nativeFontRevision
        self.fontEnvironmentRevision = fontEnvironmentRevision
        self.displayScaleBits = Double(displayScale).bitPattern
        self.attachmentRevision = attachmentRevision
        self.generationIdentity = generationIdentity
        self.semanticGenerationIdentity = semanticGenerationIdentity
    }
}

/// Fabric recycles component views, so the handoff owner must identify both
/// the mounted surface and the component instance within it.
struct FabricSurfaceToken: Hashable {
    let surfaceId: Int64
    let componentTag: Int64
}

struct FabricLeaseKey: Hashable {
    let surface: FabricSurfaceToken
    let layout: ProseLayoutKey
    /// Opaque Fabric-state incarnation handle. A recycled surface may later
    /// reuse the same component tag and generation identity; only this exact
    /// handle may consume or retire its Yoga handoff.
    let leaseHandle: UInt64
}

struct FabricGenerationToken: Hashable {
    let surface: FabricSurfaceToken
    let generationIdentity: String
    /// This is carried by custom Fabric state from the shadow-node measurement
    /// to the component view. It is never inferred from registry state.
    let leaseHandle: UInt64

    init(
        surface: FabricSurfaceToken,
        generationIdentity: String,
        leaseHandle: UInt64 = 1
    ) {
        self.surface = surface
        self.generationIdentity = generationIdentity
        self.leaseHandle = leaseHandle
    }
}

/// State-family identity across all semantic, attachment, font, and width
/// revisions. The registry permits at most one committed generation for it.
struct FabricLeaseOwner: Hashable {
    let surface: FabricSurfaceToken
    let leaseHandle: UInt64
}

/// This identity intentionally excludes the surface owner: completed immutable
/// layouts may be shared, while leases remain surface-scoped.
struct ProseMountKey: Hashable {
    let generationIdentity: String
    let widthPixels: Int
    let displayScaleBits: UInt64

    init(generationIdentity: String, widthPixels: Int, displayScale: CGFloat) {
        self.init(
            generationIdentity: generationIdentity,
            widthPixels: widthPixels,
            displayScaleBits: Double(displayScale).bitPattern
        )
    }

    init(generationIdentity: String, widthPixels: Int, displayScaleBits: UInt64) {
        self.generationIdentity = generationIdentity
        self.widthPixels = widthPixels
        self.displayScaleBits = displayScaleBits
    }
}

enum PreparedProseFragmentKind: String, Hashable {
    case text
    case marker
    case background
    case border
    case rule
    case atom
    case strike
    case image
    case inlineNode
}

/// A fully prepared paint operation. Core Text lines, colours, metrics, and
/// rectangles are all frozen before this reaches the drawing view.
final class PreparedProseFragment {
    let styleBox: EditorStyleBox?
    let kind: PreparedProseFragmentKind
    let line: CTLine?
    /// Core Text baseline measured down from the artifact's top edge.
    let origin: CGPoint
    let bounds: CGRect
    let color: CGColor?
    let borderColor: CGColor?
    let cornerRadius: CGFloat
    let strokeWidth: CGFloat
    let padding: UIEdgeInsets
    let label: String?
    let checked: Bool
    let inlineNodePiece: EditorInlineNodeBoxPiece?

    init(
        kind: PreparedProseFragmentKind,
        line: CTLine? = nil,
        origin: CGPoint = .zero,
        bounds: CGRect,
        color: CGColor? = nil,
        borderColor: CGColor? = nil,
        cornerRadius: CGFloat = 0,
        strokeWidth: CGFloat = 0,
        padding: UIEdgeInsets = .zero,
        label: String? = nil,
        checked: Bool = false,
        styleBox: EditorStyleBox? = nil,
        inlineNodePiece: EditorInlineNodeBoxPiece? = nil
    ) {
        self.styleBox = styleBox
        self.inlineNodePiece = inlineNodePiece
        self.kind = kind
        self.line = line
        self.origin = origin
        self.bounds = bounds
        self.color = color
        self.borderColor = borderColor
        self.cornerRadius = cornerRadius
        self.strokeWidth = strokeWidth
        self.padding = padding
        self.label = label
        self.checked = checked
    }

    /// Core Text retains opaque shaping data outside Swift's object graph.
    /// Charge a conservative fixed payload per line/fragment (including every
    /// prepared strike rectangle) plus the visible label so narrow documents
    /// cannot evade the prepared-layout cache.
    var estimatedRetainedBytes: Int {
        let lineBytes = line == nil ? 0 : 768
        let labelBytes = (label?.utf8.count ?? 0).layoutSaturatingMultiply(2)
        return 192 + lineBytes + labelBytes + (kind == .atom ? 192 : 0)
    }
}

/// A vertical-culling unit, sorted by its top edge. It owns every paint
/// operation needed for one semantic block so draw(_:) never shapes text.
struct PreparedProseAtomSlot {
    let nodeType: String
    let docPos: UInt32
    let attrsJSON: String
    let bounds: CGRect

    var estimatedRetainedBytes: Int { 128 + nodeType.utf8.count * 2 + attrsJSON.utf8.count * 2 }
}

final class PreparedProseBlock {
    let atomSlot: PreparedProseAtomSlot?
    let imageAttachment: ViewerImageAttachment?
    let tableBounds: CGRect?
    let fragments: [PreparedProseFragment]
    let bounds: CGRect
    let tableSurface: ViewerTableSurface?

    init(fragments: [PreparedProseFragment], bounds: CGRect, atomSlot: PreparedProseAtomSlot? = nil, imageAttachment: ViewerImageAttachment? = nil, tableSurface: ViewerTableSurface? = nil, tableBounds: CGRect? = nil) {
        self.atomSlot = atomSlot
        self.imageAttachment = imageAttachment
        self.tableBounds = tableBounds
        self.fragments = fragments
        self.bounds = bounds
        self.tableSurface = tableSurface
    }

    var nonTableRetainedBytes: Int {
        160 + fragments.reduce(0) { $0 + $1.estimatedRetainedBytes } + (atomSlot?.estimatedRetainedBytes ?? 0)
    }

    var estimatedRetainedBytes: Int {
        nonTableRetainedBytes + (tableSurface?.retainedBytes ?? 0)
    }

    /// Compatibility initializer retained for test seams.
    convenience init(line: CTLine, origin: CGPoint, range _: NSRange, bounds: CGRect) {
        self.init(fragments: [.init(kind: .text, line: line, origin: origin, bounds: bounds)], bounds: bounds)
    }
}

/// Immutable hit payload. Rectangles are in artifact coordinates, ordered by
/// visual line, and never require Core Text work after publication.
struct PreparedProseInteraction: Hashable {
    enum Kind: Hashable { case link, mention, inlineNode }

    let kind: Kind
    let rects: [CGRect]
    let href: String?
    let visibleText: String
    let docPos: UInt32?
    let label: String
    let attrsJSON: String?
    let nodeType: String?
    /// Local prepared-block index, retained so mounted traversal never infers source order from paint bounds.
    let sourceBlockIndex: Int?

    init(
        kind: Kind,
        rects: [CGRect],
        href: String?,
        visibleText: String,
        docPos: UInt32?,
        label: String,
        attrsJSON: String?,
        nodeType: String? = nil,
        sourceBlockIndex: Int? = nil
    ) {
        self.kind = kind
        self.rects = rects
        self.href = href
        self.visibleText = visibleText
        self.docPos = docPos
        self.label = label
        self.attrsJSON = attrsJSON
        self.nodeType = nodeType
        self.sourceBlockIndex = sourceBlockIndex
    }

    var estimatedRetainedBytes: Int {
        144 + rects.count * 64 + (href?.utf8.count ?? 0) * 2 + visibleText.utf8.count * 2
            + label.utf8.count * 2 + (attrsJSON?.utf8.count ?? 0) + (nodeType?.utf8.count ?? 0) * 2
            + (sourceBlockIndex == nil ? 0 : 8)
    }
}

/// A lightweight virtual-node descriptor. UIKit elements are deliberately
/// created only when VoiceOver asks the container for an index.
struct PreparedProseAccessibilityNode: Hashable {
    enum Role: Hashable { case text, heading, link, mention, image, separator, inlineNode }

    enum Presence: Hashable {
        case always
        case inlineNodesPressable
        case inlineNodesPlain

        func isPresent(inlineNodesPressable pressable: Bool) -> Bool {
            switch self {
            case .always: true
            case .inlineNodesPressable: pressable
            case .inlineNodesPlain: !pressable
            }
        }
    }

    let interactionIndex: Int?
    let role: Role
    let label: String
    let rects: [CGRect]
    let sourceBlockIndex: Int?
    let presence: Presence

    init(interactionIndex: Int?, role: Role, label: String, bounds: CGRect, sourceBlockIndex: Int? = nil) {
        self.init(interactionIndex: interactionIndex, role: role, label: label, rects: [bounds], sourceBlockIndex: sourceBlockIndex)
    }

    init(
        interactionIndex: Int?,
        role: Role,
        label: String,
        rects: [CGRect],
        sourceBlockIndex: Int? = nil,
        presence: Presence = .always
    ) {
        self.interactionIndex = interactionIndex
        self.role = role
        self.label = label
        self.rects = rects
        self.sourceBlockIndex = sourceBlockIndex
        self.presence = presence
    }

    var bounds: CGRect { rects.reduce(.null) { $0.union($1) } }

    var estimatedRetainedBytes: Int {
        Self.estimatedRetainedBytes(label: label, rectangleCount: rects.count, sourceBlockIndex: sourceBlockIndex)
    }

    static func estimatedRetainedBytes(label: String, rectangleCount: Int, sourceBlockIndex: Int?) -> Int {
        let nodeBytes = 96
        let rectangleBytes = 64
        let labelByteMultiplier = 2
        let sourceIndexBytes = 8
        return nodeBytes + rectangleCount * rectangleBytes + label.utf8.count * labelByteMultiplier
            + (sourceBlockIndex == nil ? 0 : sourceIndexBytes)
    }
}

public final class PreparedProseLayout: NSObject {
    let highlightingRequest: PreparedViewerHighlightingRequest?
    let highlightingResolved: Bool
    let decorations: [PreparedProseFragment]
    let key: ProseLayoutKey
    let size: CGSize
    let blocks: [PreparedProseBlock]
    let hasMonotonicBlockBounds: Bool
    let interactions: [PreparedProseInteraction]
    let accessibilityNodes: [PreparedProseAccessibilityNode]
    let imageAttachments: [ViewerImageAttachment]
    let retainedBytes: Int
    private let tableRetainedBytesAtPreparation: Int
    var ownRetainedBytes: Int { retainedBytes - tableRetainedBytesAtPreparation }
    var currentRetainedBytes: Int {
        var bytes = 0
        forEachRetainedLayout(
            visit: { bytes += $0.ownRetainedBytes },
            storeBytes: { bytes += $0 },
            table: { bytes += $0.metadataRetainedBytes }
        )
        return bytes
    }
    var cellShapeCatalogRetainedBytes: Int {
        var shapes: [ObjectIdentifier: PreparedCellShape] = [:]
        forEachRetainedLayout { layout in
            if let shape = layout.cellShape { shapes[ObjectIdentifier(shape)] = shape }
        }
        return shapes.values.reduce(0) { $0 + $1.catalogRetainedBytes }
    }

    func forEachRetainedLayout(
        visit: (PreparedProseLayout) -> Void,
        storeBytes: (Int) -> Void = { _ in },
        table: (ViewerTableSurface) -> Void = { _ in }
    ) {
        enum RetainedStep {
            case layout(PreparedProseLayout)
            case surface(ViewerTableSurface)
            case store(TableCellLayoutStore)
        }
        var layouts = Set<ObjectIdentifier>()
        var stores = Set<ObjectIdentifier>()
        var surfaces = Set<ObjectIdentifier>()
        var pending: [RetainedStep] = [.layout(self)]
        while let step = pending.popLast() {
            switch step {
            case let .layout(layout):
                guard layouts.insert(ObjectIdentifier(layout)).inserted else { continue }
                visit(layout)
                pending.append(contentsOf: layout.blocks.compactMap(\.tableSurface).reversed().map(RetainedStep.surface))
            case let .surface(surface):
                if surfaces.insert(ObjectIdentifier(surface)).inserted { table(surface) }
                var surfaceStores: [RetainedStep] = []
                surface.forEachLayoutStore { surfaceStores.append(.store($0)) }
                pending.append(contentsOf: surfaceStores.reversed())
            case let .store(store):
                guard stores.insert(ObjectIdentifier(store)).inserted else { continue }
                let snapshot = store.residentSnapshot
                storeBytes(snapshot.keyBytes)
                pending.append(contentsOf: snapshot.layouts.reversed().map(RetainedStep.layout))
            }
        }
    }
    let error: ProseViewerError?
    let cellShape: PreparedCellShape?
    let cellPreparation: (() -> PreparedProseLayout)?

    init(
        key: ProseLayoutKey,
        size: CGSize,
        blocks: [PreparedProseBlock],
        interactions: [PreparedProseInteraction] = [],
        accessibilityNodes: [PreparedProseAccessibilityNode] = [],
        imageAttachments: [ViewerImageAttachment] = [],
        retainedBytes: Int,
        error: ProseViewerError? = nil,
        decorations: [PreparedProseFragment] = [],
        highlightingRequest: PreparedViewerHighlightingRequest? = nil,
        highlightingResolved: Bool = false,
        cellShape: PreparedCellShape? = nil,
        cellPreparation: (() -> PreparedProseLayout)? = nil,
        tableRetainedBytesAtPreparation: Int? = nil
    ) {
        self.highlightingRequest = highlightingRequest
        self.highlightingResolved = highlightingResolved
        self.decorations = decorations
        self.key = key
        self.size = size
        self.blocks = blocks
        self.hasMonotonicBlockBounds = zip(blocks, blocks.dropFirst()).allSatisfy {
            $0.bounds.minY <= $1.bounds.minY && $0.bounds.maxY <= $1.bounds.maxY
        }
        self.interactions = interactions
        self.accessibilityNodes = accessibilityNodes
        self.imageAttachments = imageAttachments
        self.retainedBytes = retainedBytes
        self.tableRetainedBytesAtPreparation = tableRetainedBytesAtPreparation ?? blocks.reduce(0) { $0 + ($1.tableSurface?.retainedBytes ?? 0) }
        self.error = error
        self.cellShape = cellShape
        self.cellPreparation = cellPreparation
        super.init()
    }

    func withCellShape(_ shape: PreparedCellShape?, preparation: (() -> PreparedProseLayout)? = nil) -> PreparedProseLayout {
        PreparedProseLayout(
            key: key,
            size: size,
            blocks: blocks,
            interactions: interactions,
            accessibilityNodes: accessibilityNodes,
            imageAttachments: imageAttachments,
            retainedBytes: retainedBytes,
            error: error,
            decorations: decorations,
            highlightingRequest: highlightingRequest,
            highlightingResolved: highlightingResolved,
            cellShape: shape,
            cellPreparation: preparation ?? cellPreparation,
            tableRetainedBytesAtPreparation: tableRetainedBytesAtPreparation
        )
    }

    static func error(key: ProseLayoutKey, width: CGFloat, error: ProseViewerError) -> PreparedProseLayout {
        PreparedProseLayout(key: key, size: CGSize(width: width, height: 0), blocks: [], retainedBytes: 0, error: error)
    }

}

private extension Int {
    func layoutSaturatingMultiply(_ other: Int) -> Int {
        let result = multipliedReportingOverflow(by: other)
        return result.overflow ? Int.max : result.partialValue
    }
}
