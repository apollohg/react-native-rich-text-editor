import CryptoKit
import Foundation
import UIKit

/// The source accepted by both the UIKit and Fabric viewer surfaces.
public enum ProseViewerSource: Hashable {
    case json(String)
    case html(String)

    var kind: FfiViewerSourceKind {
        switch self {
        case .json: .json
        case .html: .html
        }
    }

    var value: String {
        switch self {
        case let .json(value), let .html(value): value
        }
    }
}

/// Immutable configuration for one viewer generation.
public struct ProseViewerConfiguration: Hashable {
    public var configJSON: String
    public var themeJSON: String?
    public var imagePolicyJSON: String?
    public var imagesEnabled: Bool
    public var collapsesWhenEmpty: Bool

    public init(
        configJSON: String = "{}",
        themeJSON: String? = nil,
        imagePolicyJSON: String? = nil,
        imagesEnabled: Bool = true,
        collapsesWhenEmpty: Bool = true
    ) {
        self.configJSON = configJSON
        self.themeJSON = themeJSON
        self.imagePolicyJSON = imagePolicyJSON
        self.imagesEnabled = imagesEnabled
        self.collapsesWhenEmpty = collapsesWhenEmpty
    }
}

struct ProseViewerRequest: Hashable {
    let source: ProseViewerSource
    let configuration: ProseViewerConfiguration
    let nativeFontRevision: UInt64
    /// Captured by Fabric with its native-font revision. UIKit obtains the
    /// same value from `ViewerFontEnvironment` when it creates a request.
    let nativeFontScale: CGFloat
    let fontEnvironmentRevision: UInt64
    let attachmentRevision: UInt64
    let appearance: ProseViewerAppearance
    let compiledCacheKey: String
    let themeDigest: String
    let semanticGenerationIdentity: String
    let generationIdentity: String
    let mentionPrefix: String?

    init(
        source: ProseViewerSource,
        configuration: ProseViewerConfiguration,
        nativeFontRevision: UInt64 = 0,
        nativeFontScale: CGFloat = 1,
        fontEnvironmentRevision: UInt64 = 0,
        attachmentRevision: UInt64 = 0,
        appearance: ProseViewerAppearance = .current
    ) {
        self.source = source
        self.configuration = configuration
        self.nativeFontRevision = nativeFontRevision
        self.nativeFontScale = nativeFontScale.isFinite && nativeFontScale > 0 ? nativeFontScale : 1
        self.fontEnvironmentRevision = fontEnvironmentRevision
        self.attachmentRevision = attachmentRevision
        self.appearance = appearance
        let mentionPrefix = Self.mentionPrefix(in: configuration.configJSON)
        self.mentionPrefix = mentionPrefix
        let input = [
            source.value,
            configuration.configJSON,
            configuration.imagePolicyJSON ?? "",
            configuration.imagesEnabled ? "1" : "0",
            mentionPrefix ?? "",
            source.kind == .json ? "json" : "html"
        ].joined(separator: "\u{1F}")
        self.compiledCacheKey = SHA256Digest.hex(input)
        self.themeDigest = SHA256Digest.hex(configuration.themeJSON ?? "")
        // Semantic identity excludes revisions that only replace layout.
        let semanticGenerationIdentity = SHA256Digest.hex([
            source.kind == .json ? "json" : "html",
            source.value,
            configuration.configJSON,
            configuration.themeJSON ?? "",
            configuration.imagePolicyJSON ?? "",
            configuration.imagesEnabled ? "1" : "0",
            configuration.collapsesWhenEmpty ? "1" : "0",
            mentionPrefix ?? ""
        ].joined(separator: "\u{1F}"))
        self.semanticGenerationIdentity = semanticGenerationIdentity
        self.generationIdentity = SHA256Digest.hex([
            semanticGenerationIdentity,
            String(attachmentRevision),
            String(nativeFontRevision),
            String(Double(self.nativeFontScale).bitPattern),
            String(fontEnvironmentRevision),
            appearance.identity
        ].joined(separator: "\u{1F}"))
    }

    private static func mentionPrefix(in json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return ((root["mentions"] as? [String: Any])?["prefix"] as? String)
            ?? (root["mentionPrefix"] as? String)
    }
}

struct ProseViewerAppearance: Hashable {
    let userInterfaceStyle: UIUserInterfaceStyle
    let accessibilityContrast: UIAccessibilityContrast

    static var current: ProseViewerAppearance {
        ProseViewerAppearance(traits: .current)
    }

    init(
        userInterfaceStyle: UIUserInterfaceStyle,
        accessibilityContrast: UIAccessibilityContrast = .normal
    ) {
        self.userInterfaceStyle = userInterfaceStyle == .dark ? .dark : .light
        self.accessibilityContrast = accessibilityContrast == .high ? .high : .normal
    }

    init(traits: UITraitCollection) {
        self.init(
            userInterfaceStyle: traits.userInterfaceStyle,
            accessibilityContrast: traits.accessibilityContrast
        )
    }

    init(rawUserInterfaceStyle: Int, rawAccessibilityContrast: Int = 0) {
        let contrast = UIAccessibilityContrast(rawValue: rawAccessibilityContrast) ?? .normal
        if rawUserInterfaceStyle == UIUserInterfaceStyle.light.rawValue
            || rawUserInterfaceStyle == UIUserInterfaceStyle.dark.rawValue,
            let style = UIUserInterfaceStyle(rawValue: rawUserInterfaceStyle) {
            self.init(userInterfaceStyle: style, accessibilityContrast: contrast)
        } else {
            self = .current
        }
    }

    var identity: String {
        "\(userInterfaceStyle.rawValue):\(accessibilityContrast.rawValue)"
    }

    var traits: UITraitCollection {
        UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: userInterfaceStyle),
            UITraitCollection(accessibilityContrast: accessibilityContrast)
        ])
    }
}

public enum ProseViewerError: Error, Equatable {
    case compiler(domain: String, code: String, message: String)
    case hostContract(message: String)
    case layout(message: String)
    case resource

    var domain: String {
        switch self {
        case let .compiler(domain, _, _): domain
        case .hostContract: "viewer.host"
        case .layout: "viewer.layout"
        case .resource: "viewer.resource"
        }
    }

    var code: String {
        switch self {
        case let .compiler(_, code, _): code
        case .hostContract: "INVALID_WIDTH"
        case .layout: "LAYOUT_FAILED"
        case .resource: "RESOURCE_LOAD_FAILED"
        }
    }

    var message: String {
        switch self {
        case let .compiler(_, _, message), let .hostContract(message), let .layout(message): message
        case .resource: "An image resource could not be loaded."
        }
    }
}

struct ViewerParagraph: Hashable {
    let text: String
}

/// A declarative list marker inherited by a text block from its list-item.
struct ViewerListContext: Hashable {
    let ordered: Bool
    let index: Int
    let kind: String?
    let checked: Bool
    let isLast: Bool
}

/// Identifies the nearest list item that owns a renderable leaf. The identity
/// is assigned while consuming the deterministic compiler sequence, so leaves
/// from one item share geometry even when their paint differs.
struct ViewerListItemBoundary: Hashable {
    let identity: Int
    let nestingDepth: UInt16
    let isFirstRenderableLeaf: Bool
    let isFinalRenderableLeaf: Bool
}

struct ViewerListItemAncestor: Hashable {
    let identity: Int
    let context: ViewerListContext
}

enum ViewerInline: Hashable {
    case text(text: String, marks: [FfiViewerMark])
    case atom(nodeType: String, docPos: UInt32, attrsJSON: String, label: String)
    case inlineNodeStart(nodeType: String, docPos: UInt32, attrsJSON: String, edge: String)
    case inlineNodeEnd(edge: String)
}

/// A renderable leaf block. Container nodes are represented by the inherited
/// context instead of being re-laid out as synthetic paragraphs.
struct ViewerStyleAncestor: Hashable {
    let identity: Int
    let nodeType: String
}

struct ViewerBlock: Hashable {
    let table: FfiViewerTable?
    let frameTable: FfiTableRecord?
    var tableKey: String? { frameTable?.tableKey ?? table.map { "t\($0.tablePos)" } }
    var tableSurfaceSource: TableSurfaceSource? {
        if let frameTable { return TableSurfaceSource(frameRecord: frameTable) }
        return table.map(TableSurfaceSource.init(viewerTable:))
    }
    let styleAncestors: [ViewerStyleAncestor]
    let language: String?
    let textAlign: String?
    let isBlockAtom: Bool
    let nodeType: String
    let depth: UInt16
    let inBlockquote: Bool
    let listContext: ViewerListContext?
    let listItemBoundary: ViewerListItemBoundary?
    let listItemAncestors: [ViewerListItemAncestor]
    let outermostListItemIdentity: Int?
    let outermostListItemIsLast: Bool
    let inlines: [ViewerInline]

    init(
        nodeType: String,
        depth: UInt16,
        inBlockquote: Bool,
        listContext: ViewerListContext?,
        listItemBoundary: ViewerListItemBoundary?,
        listItemAncestors: [ViewerListItemAncestor] = [],
        outermostListItemIdentity: Int? = nil,
        outermostListItemIsLast: Bool = false,
        inlines: [ViewerInline],
        isBlockAtom: Bool = false,
        styleAncestors: [ViewerStyleAncestor] = [],
        language: String? = nil,
        textAlign: String? = nil,
        table: FfiViewerTable? = nil,
        frameTable: FfiTableRecord? = nil
    ) {
        self.frameTable = frameTable
        self.table = table
        self.language = language
        self.textAlign = textAlign
        self.styleAncestors = styleAncestors
        self.isBlockAtom = isBlockAtom
        self.nodeType = nodeType
        self.depth = depth
        self.inBlockquote = inBlockquote
        self.listContext = listContext
        self.listItemBoundary = listItemBoundary
        self.listItemAncestors = listItemAncestors
        self.outermostListItemIdentity = outermostListItemIdentity
        self.outermostListItemIsLast = outermostListItemIsLast
        self.inlines = inlines
    }

    func withListItemBoundary(_ boundary: ViewerListItemBoundary) -> ViewerBlock {
        ViewerBlock(
            nodeType: nodeType,
            depth: depth,
            inBlockquote: inBlockquote,
            listContext: listContext,
            listItemBoundary: boundary,
            listItemAncestors: listItemAncestors,
            outermostListItemIdentity: outermostListItemIdentity,
            outermostListItemIsLast: outermostListItemIsLast,
            inlines: inlines,
            isBlockAtom: isBlockAtom,
            styleAncestors: styleAncestors,
            language: language,
            textAlign: textAlign,
            table: table,
            frameTable: frameTable
        )
    }
}

/// Width-independent native projection of the Rust compiled document. The
/// prepared theme is attached only to the measurement copy; cached compiler
/// output remains semantic/theme independent.
struct ViewerDocument {
    let tableAttributes: [String: [String: Any]]
    let tableRecords: [String: FfiViewerTable]
    let frameIndex: EditorTableIndex?
    let tableSourceIDs: [String: String]
    let semanticKey: String
    let blocks: [ViewerBlock]
    let isEmpty: Bool
    let retainedBytes: Int
    let trailingEmptyTextBlockCount: Int
    let preparedTheme: PreparedProseTheme?
    let preferredTextBlockName: String
    let textBlockNames: Set<String>

    var paragraphs: [ViewerParagraph] {
        blocks.compactMap { block in
            let text = block.inlines.reduce(into: "") { partial, inline in
                switch inline {
                case let .text(text: value, marks: _): partial.append(value)
                case let .atom(nodeType: _, docPos: _, attrsJSON: _, label: label): partial.append(label)
                case let .inlineNodeStart(nodeType: _, docPos: _, attrsJSON: _, edge: edge), let .inlineNodeEnd(edge: edge):
                    partial.append(edge)
                }
            }
            return ViewerParagraph(text: text)
        }
    }

    init(semanticKey: String, paragraphs: [ViewerParagraph], isEmpty: Bool, retainedBytes: Int) {
        tableAttributes = [:]
        tableRecords = [:]
        frameIndex = nil
        tableSourceIDs = [:]
        self.semanticKey = semanticKey
        blocks = paragraphs.map {
            ViewerBlock(
                nodeType: "paragraph",
                depth: 0,
                inBlockquote: false,
                listContext: nil,
                listItemBoundary: nil,
                inlines: [.text(text: $0.text, marks: [])]
            )
        }
        self.isEmpty = isEmpty
        self.retainedBytes = retainedBytes
        trailingEmptyTextBlockCount = 0
        preparedTheme = nil
        preferredTextBlockName = "paragraph"
        textBlockNames = ["paragraph"]
    }

    init(
        semanticKey: String,
        blocks: [ViewerBlock],
        isEmpty: Bool,
        retainedBytes: Int,
        trailingEmptyTextBlockCount: Int = 0,
        preparedTheme: PreparedProseTheme? = nil,
        tableAttributes: [String: [String: Any]] = [:],
        tableRecords: [String: FfiViewerTable] = [:],
        frameIndex: EditorTableIndex? = nil,
        tableSourceIDs: [String: String] = [:],
        preferredTextBlockName: String = "paragraph",
        textBlockNames: Set<String>? = nil
    ) {
        self.frameIndex = frameIndex
        self.tableAttributes = tableAttributes
        self.tableRecords = tableRecords
        self.tableSourceIDs = tableSourceIDs
        self.semanticKey = semanticKey
        self.blocks = blocks
        self.isEmpty = isEmpty
        self.retainedBytes = retainedBytes
        self.trailingEmptyTextBlockCount = trailingEmptyTextBlockCount
        self.preparedTheme = preparedTheme
        self.preferredTextBlockName = preferredTextBlockName
        self.textBlockNames = textBlockNames ?? EditorNodeTypes.headingTypes.union([preferredTextBlockName, "codeBlock"])
    }

    init(compiled: ViewerCompiledDocument) throws {
        frameIndex = nil
        let elements = compiled.elements()
        var tableRecords: [String: FfiViewerTable] = [:]
        for record in compiled.tableRecords() {
            let id = "t\(record.tablePos)"
            guard tableRecords[id] == nil else {
                throw ProseViewerError.hostContract(message: "The compiler returned duplicate semantic table records.")
            }
            tableRecords[id] = record
        }
        guard let pool = EditorV2Adapter.parseTableAttributes(compiled.tableAttributes()),
              Self.validTables(elements, records: tableRecords, pool: pool) else {
            throw ProseViewerError.hostContract(message: "The compiler returned invalid semantic table references.")
        }
        try Self.validateAdmittedAttachments(elements: elements, tableRecords: tableRecords)
        tableAttributes = pool
        self.tableRecords = tableRecords
        tableSourceIDs = [:]
        semanticKey = compiled.semanticKey()
        isEmpty = compiled.isEmpty()
        trailingEmptyTextBlockCount = Int(compiled.trailingEmptyTextBlockCount())
        preparedTheme = nil
        preferredTextBlockName = compiled.preferredTextBlockName()
        textBlockNames = Set(compiled.textBlockNames())
        let nativeTextBlockRetainedBytes = MemoryLayout<Set<String>>.stride
            + textBlockNames.capacity * MemoryLayout<String>.stride
            + textBlockNames.reduce(0) { $0 + $1.utf8.count }
        retainedBytes = (Int(compiled.retainedBytesDecimal()) ?? 0) + nativeTextBlockRetainedBytes
        blocks = try Self.lowerElements(
            elements,
            textBlockNames: textBlockNames,
            tableRecords: tableRecords,
            isEmpty: isEmpty
        )
    }

    private static func lowerElements(
        _ elements: [FfiViewerElement],
        textBlockNames: Set<String>,
        tableRecords: [String: FfiViewerTable],
        frameIndex: EditorTableIndex? = nil,
        atomDocOffset: UInt32 = 0,
        isEmpty: Bool
    ) throws -> [ViewerBlock] {
        func atomPosition(_ relative: UInt32) throws -> UInt32 {
            guard let position = UInt32(exactly: UInt64(atomDocOffset) + UInt64(relative)) else {
                throw ProseViewerError.hostContract(message: "The table atom position exceeds the document coordinate range.")
            }
            return position
        }
        struct Builder {
            let language: String?
            let textAlign: String?
            let styleIdentity: Int
            let listStyleIdentity: Int?
            let listParentIdentity: Int
            let nodeType: String
            let depth: UInt16
            let listContext: ViewerListContext?
            let listItemIdentity: Int?
            var inlines: [ViewerInline]
        }

        var stack: [Builder] = []
        var nextStyleIdentity = 0
        var listStyleGroups: [Int: Int] = [:]
        var rendered: [ViewerBlock] = []
        var renderableLeavesByListItem: [Int: [Int]] = [:]
        var listItemDepthByIdentity: [Int: UInt16] = [:]
        var nextListItemIdentity = 0
        func appendRenderableLeaf(
            nodeType: String,
            inlines: [ViewerInline],
            isBlockAtom: Bool,
            table: FfiViewerTable? = nil,
            frameTable: FfiTableRecord? = nil
        ) {
            let listContext = stack.reversed().compactMap(\.listContext).first
            let listItemIdentity = stack.reversed().compactMap(\.listItemIdentity).first
            let listItemAncestors = stack.compactMap { builder -> ViewerListItemAncestor? in
                guard let identity = builder.listItemIdentity, let context = builder.listContext else { return nil }
                return ViewerListItemAncestor(identity: identity, context: context)
            }
            let outermostListItem = stack.first { $0.listItemIdentity != nil }
            rendered.append(ViewerBlock(
                nodeType: nodeType,
                depth: stack.last?.depth ?? 0,
                inBlockquote: stack.contains { $0.nodeType == "blockquote" },
                listContext: listContext,
                listItemBoundary: nil,
                listItemAncestors: listItemAncestors,
                outermostListItemIdentity: outermostListItem?.listItemIdentity,
                outermostListItemIsLast: outermostListItem?.listContext?.isLast ?? false,
                inlines: inlines,
                isBlockAtom: isBlockAtom,
                styleAncestors: stack.flatMap { builder -> [ViewerStyleAncestor] in
                    var values: [ViewerStyleAncestor] = []
                    if let identity = builder.listStyleIdentity, let context = builder.listContext {
                        values.append(ViewerStyleAncestor(identity: identity, nodeType: context.kind == "task" ? "taskList" : context.ordered ? "orderedList" : "bulletList"))
                    }
                    values.append(ViewerStyleAncestor(identity: builder.styleIdentity, nodeType: builder.nodeType))
                    return values
                },
                table: table,
                frameTable: frameTable
            ))
            if let listItemIdentity {
                renderableLeavesByListItem[listItemIdentity, default: []].append(rendered.count - 1)
            }
        }
        var inlineNodeIsOpen = false
        for element in elements {
            guard !inlineNodeIsOpen || element.mayAppearInsideInlineNode else { throw Self.unpairedInlineNodeError }
            switch element {
            case let .table(tableId):
                let table = tableRecords[tableId]
                let frameTable = frameIndex?.record(tableKey: tableId)
                guard table != nil || frameTable != nil else {
                    throw ProseViewerError.hostContract(message: "The compiler returned a dangling semantic table reference.")
                }
                appendRenderableLeaf(nodeType: "table", inlines: [], isBlockAtom: true, table: table, frameTable: frameTable)
            case let .blockStart(nodeType: nodeType, language: language, depth: depth, listContextJson: listContextJSON, textAlign: textAlign, isContainer: _):
                let listContext = Self.listContext(from: listContextJSON)
                let parentIdentity = stack.last?.styleIdentity ?? -1
                if listContext != nil, listStyleGroups[parentIdentity] == nil {
                    listStyleGroups[parentIdentity] = nextStyleIdentity
                    nextStyleIdentity += 1
                }
                let listItemIdentity: Int?
                if listContext != nil {
                    listItemIdentity = nextListItemIdentity
                    listItemDepthByIdentity[nextListItemIdentity] = depth
                    nextListItemIdentity += 1
                } else {
                    listItemIdentity = nil
                }
                stack.append(
                    Builder(
                        language: language,
                        textAlign: textAlign,
                        styleIdentity: nextStyleIdentity,
                        listStyleIdentity: listContext == nil ? nil : listStyleGroups[parentIdentity],
                        listParentIdentity: parentIdentity,
                        nodeType: nodeType,
                        depth: depth,
                        listContext: listContext,
                        listItemIdentity: listItemIdentity,
                        inlines: []
                    )
                )
                nextStyleIdentity += 1
            case let .textRun(text: text, marks: marks):
                guard !stack.isEmpty else { continue }
                stack[stack.count - 1].inlines.append(.text(text: text, marks: marks))
            case let .inlineNodeStart(nodeType: nodeType, docPos: docPos, attrsJson: attrsJson, text: edge):
                guard !stack.isEmpty else { continue }
                inlineNodeIsOpen = true
                stack[stack.count - 1].inlines.append(
                    .inlineNodeStart(nodeType: nodeType, docPos: try atomPosition(docPos), attrsJSON: attrsJson, edge: edge)
                )
            case let .inlineNodeEnd(text: edge):
                guard !stack.isEmpty else { continue }
                guard inlineNodeIsOpen else { throw Self.unpairedInlineNodeError }
                inlineNodeIsOpen = false
                stack[stack.count - 1].inlines.append(.inlineNodeEnd(edge: edge))
            case let .inlineAtom(nodeType: nodeType, docPos: docPos, attrsJson: attrsJson, label: label):
                guard !stack.isEmpty else { continue }
                stack[stack.count - 1].inlines.append(
                    .atom(nodeType: nodeType, docPos: try atomPosition(docPos), attrsJSON: attrsJson, label: label)
                )
            case let .blockAtom(nodeType: nodeType, docPos: docPos, attrsJson: attrsJson, label: label):
                appendRenderableLeaf(
                    nodeType: nodeType,
                    inlines: [.atom(nodeType: nodeType, docPos: try atomPosition(docPos), attrsJSON: attrsJson, label: label)],
                    isBlockAtom: true
                )
            case .blockEnd:
                guard let builder = stack.popLast() else { continue }
                if builder.listContext?.isLast == true { listStyleGroups.removeValue(forKey: builder.listParentIdentity) }
                guard !builder.inlines.isEmpty ||
                    textBlockNames.contains(builder.nodeType)
                else { continue }
                let ancestors = stack + [builder]
                let listContext = ancestors.reversed().compactMap(\.listContext).first
                let listItemIdentity = ancestors.reversed().compactMap(\.listItemIdentity).first
                let listItemAncestors = ancestors.compactMap { ancestor -> ViewerListItemAncestor? in
                    guard let identity = ancestor.listItemIdentity,
                          let context = ancestor.listContext
                    else { return nil }
                    return ViewerListItemAncestor(identity: identity, context: context)
                }
                let outermostListItem = ancestors.first { $0.listItemIdentity != nil }
                let inBlockquote = ancestors.contains { $0.nodeType == "blockquote" }
                rendered.append(
                    ViewerBlock(
                        nodeType: builder.nodeType,
                        depth: builder.depth,
                        inBlockquote: inBlockquote,
                        listContext: listContext,
                        listItemBoundary: nil,
                        listItemAncestors: listItemAncestors,
                        outermostListItemIdentity: outermostListItem?.listItemIdentity,
                        outermostListItemIsLast: outermostListItem?.listContext?.isLast ?? false,
                        inlines: builder.inlines,
                        styleAncestors: stack.flatMap { builder -> [ViewerStyleAncestor] in
                            var values: [ViewerStyleAncestor] = []
                            if let identity = builder.listStyleIdentity, let context = builder.listContext {
                                values.append(ViewerStyleAncestor(identity: identity, nodeType: context.kind == "task" ? "taskList" : context.ordered ? "orderedList" : "bulletList"))
                            }
                            values.append(ViewerStyleAncestor(identity: builder.styleIdentity, nodeType: builder.nodeType))
                            return values
                        } + {
                            guard let identity = builder.listStyleIdentity, let context = builder.listContext else { return [] }
                            return [ViewerStyleAncestor(identity: identity, nodeType: context.kind == "task" ? "taskList" : context.ordered ? "orderedList" : "bulletList")]
                        }(),
                        language: builder.language,
                        textAlign: builder.textAlign
                    )
                )
                if let listItemIdentity {
                    renderableLeavesByListItem[listItemIdentity, default: []].append(rendered.count - 1)
                }
            }
        }
        guard !inlineNodeIsOpen else { throw Self.unpairedInlineNodeError }
        for (identity, leaves) in renderableLeavesByListItem {
            guard let first = leaves.first, let final = leaves.last else { continue }
            for leaf in leaves {
                rendered[leaf] = rendered[leaf].withListItemBoundary(
                    ViewerListItemBoundary(
                        identity: identity,
                        nestingDepth: listItemDepthByIdentity[identity] ?? 0,
                        isFirstRenderableLeaf: leaf == first,
                        isFinalRenderableLeaf: leaf == final
                    )
                )
            }
        }
        let admittedAttachmentCount = rendered.reduce(into: 0) { count, block in
            if block.nodeType == "image", ViewerImageAttachment.sourceAndDeclaredSize(in: block) != nil {
                count += 1
            }
        }
        guard admittedAttachmentCount <= ViewerImageAttachment.maximumAdmittedAttachments else {
            throw ProseViewerError.compiler(
                domain: "viewer",
                code: "ATTACHMENT_LIMIT_EXCEEDED",
                message: "The document exceeds the maximum admitted image attachment count."
            )
        }
        return rendered.isEmpty && !isEmpty
            ? [ViewerBlock(nodeType: "paragraph", depth: 0, inBlockquote: false, listContext: nil, listItemBoundary: nil, inlines: [.text(text: "", marks: [])])]
            : rendered
    }

    private static let unpairedInlineNodeError = ProseViewerError.hostContract(
        message: "The compiler returned unpaired inline content node elements."
    )

    private static func validateAdmittedAttachments(
        elements: [FfiViewerElement],
        tableRecords: [String: FfiViewerTable]
    ) throws {
        var count = 0
        func countAttachments(in elements: [FfiViewerElement]) throws {
            for element in elements {
                guard case let .blockAtom(nodeType, docPos, attrsJSON, _) = element,
                      ViewerImageAttachment.sourceAndDeclaredSize(
                        nodeType: nodeType,
                        docPos: docPos,
                        attrsJSON: attrsJSON
                      ) != nil
                else { continue }
                count += 1
                guard count <= ViewerImageAttachment.maximumAdmittedAttachments else {
                    throw ProseViewerError.compiler(
                        domain: "viewer",
                        code: "ATTACHMENT_LIMIT_EXCEEDED",
                        message: "The document exceeds the maximum admitted image attachment count."
                    )
                }
            }
        }

        try countAttachments(in: elements)
        for table in tableRecords.values {
            for cell in table.cells {
                try countAttachments(in: cell.elements)
            }
        }
    }

    func cellSupportsBackgroundPreparation(_ cell: TableSurfaceCell, in tableID: String) -> Bool {
        if let frameIndex, frameIndex.docStart(tableKey: tableID, cellIndex: cell.sourceIndex) == nil {
            return false
        }
        var depth = 0
        var plain = true
        for element in cell.elements {
            switch element {
            case let .blockStart(nodeType, _, _, _, _, _):
                if nodeType == "image" { plain = false }
                depth += 1
            case .blockEnd:
                if depth == 0 { plain = false } else { depth -= 1 }
            case .textRun, .inlineNodeStart, .inlineNodeEnd:
                if depth == 0 { plain = false }
            case .inlineAtom, .blockAtom, .table:
                plain = false
            }
            if !plain { break }
        }
        if plain, depth == 0 { return true }
        guard let child = try? cellDocument(for: cell, in: tableID) else { return false }
        return child.blocks.allSatisfy { block in
            !block.isBlockAtom && block.nodeType != "image" && block.tableKey == nil
                && block.inlines.allSatisfy { if case .atom = $0 { return false }; return true }
        }
    }

    func cellDocument(for cell: TableSurfaceCell, in tableID: String) throws -> ViewerDocument {
        let atomDocOffset: UInt32 = try frameIndex.map { index in
            guard let position = index.docStart(tableKey: tableID, cellIndex: cell.sourceIndex) else {
                throw ProseViewerError.hostContract(message: "The table cell is missing from the installed frame.")
            }
            return position
        } ?? 0
        let nestedKeys = Set(cell.elements.compactMap { element -> String? in
            if case let .table(key) = element { return key }
            return nil
        })
        let nestedIndex = nestedKeys.isEmpty ? nil : frameIndex?.subtree(tableKeys: nestedKeys)
        var records: [String: FfiViewerTable] = [:]
        var pending = Array(nestedKeys)
        while let key = pending.popLast() {
            guard records[key] == nil, let record = tableRecords[key] else { continue }
            records[key] = record
            for child in record.cells {
                for element in child.elements {
                    if case let .table(key) = element { pending.append(key) }
                }
            }
        }
        var attributes = Set(nestedIndex?.attributeObjects.keys.map { $0 } ?? [])
        for record in records.values {
            attributes.insert(record.attrsKey)
            attributes.formUnion(record.sourceRows.map(\.attrsKey))
            attributes.formUnion(record.cells.map(\.attrsKey))
        }
        let identities = Set(records.keys).union(nestedIndex?.tableKeys ?? [])
        return ViewerDocument(
            semanticKey: "\(semanticKey):\(tableID):\(cell.sourceIndex):\(cell.contentKey)",
            blocks: try Self.lowerElements(
                cell.elements,
                textBlockNames: textBlockNames,
                tableRecords: tableRecords,
                frameIndex: frameIndex,
                atomDocOffset: atomDocOffset,
                isEmpty: cell.elements.isEmpty
            ),
            isEmpty: cell.elements.isEmpty,
            retainedBytes: 0,
            tableAttributes: Dictionary(uniqueKeysWithValues: attributes.compactMap { key in
                tableAttributes[key].map { (key, $0) }
            }),
            tableRecords: records,
            frameIndex: nestedIndex,
            tableSourceIDs: Dictionary(uniqueKeysWithValues: identities.compactMap { key in
                tableSourceIDs[key].map { (key, $0) }
            }),
            preferredTextBlockName: preferredTextBlockName,
            textBlockNames: textBlockNames
        )
    }

    func forEachBlockInSourceOrder(
        _ visit: (ViewerDocument, Int, ViewerBlock) -> Void,
        finishing: (ViewerDocument) -> Void = { _ in }
    ) {
        var pending: [(ViewerDocument, Int)] = [(self, 0)]
        while case let (document, index)? = pending.popLast() {
            guard document.blocks.indices.contains(index) else {
                finishing(document)
                continue
            }
            let block = document.blocks[index]
            visit(document, index, block)
            pending.append((document, index + 1))
            guard let table = block.tableSurfaceSource, let tableKey = block.tableKey else { continue }
            let children = table.cells.compactMap { try? document.cellDocument(for: $0, in: tableKey) }
            pending.append(contentsOf: children.reversed().map { ($0, 0) })
        }
    }

    func withPreparedTheme(_ theme: PreparedProseTheme) -> ViewerDocument {
        ViewerDocument(
            semanticKey: semanticKey,
            blocks: blocks,
            isEmpty: isEmpty,
            retainedBytes: retainedBytes,
            trailingEmptyTextBlockCount: trailingEmptyTextBlockCount,
            preparedTheme: theme,
            tableAttributes: tableAttributes,
            tableRecords: tableRecords,
            frameIndex: frameIndex,
            tableSourceIDs: tableSourceIDs,
            preferredTextBlockName: preferredTextBlockName,
            textBlockNames: textBlockNames
        )
    }

    private static func validTables(_ elements: [FfiViewerElement], records: [String: FfiViewerTable], pool: [String: [String: Any]]) -> Bool {
        var pending = elements.map { ($0, 0, UInt64(0), UInt64(UInt32.max)) }
        var nodeCount = 0
        var slots: UInt64 = 0
        var referenced = Set<String>()
        while let (element, depth, start, end) = pending.popLast() {
            nodeCount += 1
            if nodeCount + pending.count > 7_000_000 || depth > 1024 { return false }
            guard case let .table(tableId) = element else { continue }
            guard referenced.insert(tableId).inserted, let table = records[tableId] else { return false }
            let rows = UInt64(table.rows), columns = UInt64(table.columns)
            if rows > 4_000_000 || columns > 4_000_000 { return false }
            slots += rows * columns
            if slots > 4_000_000 || UInt64(table.tablePos) < start || UInt64(table.sourceEnd) > end ||
                table.sourceEnd <= table.tablePos || UInt64(table.columnWidths.count) != columns ||
                table.columnWidths.contains(where: { $0 == 0 }) || ![nil, "ltr", "rtl"].contains(table.direction) ||
                table.readOnlyDescendants != (depth > 0) || pool[table.attrsKey] == nil { return false }
            if table.failure != nil {
                if rows != 0 || columns != 0 || !table.cells.isEmpty || !table.sourceRows.isEmpty ||
                    !table.syntheticRegions.isEmpty || table.compatibilityDiagnostic != nil { return false }
                continue
            }
            nodeCount += table.sourceRows.count + table.cells.count + table.syntheticRegions.count
            if nodeCount > 7_000_000 { return false }
            var previous = UInt64(table.tablePos) + 1
            for row in table.sourceRows {
                if UInt64(row.sourcePos) < previous || row.sourceEnd <= row.sourcePos || row.sourceEnd >= table.sourceEnd || pool[row.attrsKey] == nil { return false }
                previous = UInt64(row.sourceEnd)
            }
            var occupied = Set<UInt64>()
            func region(_ row: UInt32, _ column: UInt32, _ rowspan: UInt32, _ colspan: UInt32, _ key: String) -> Bool {
                if rowspan == 0 || colspan == 0 || UInt64(row) + UInt64(rowspan) > rows || UInt64(column) + UInt64(colspan) > columns || pool[key] == nil { return false }
                for regionRow in UInt64(row)..<(UInt64(row) + UInt64(rowspan)) {
                    for regionColumn in UInt64(column)..<(UInt64(column) + UInt64(colspan))
                        where !occupied.insert(regionRow * columns + regionColumn).inserted {
                        return false
                    }
                }
                return true
            }
            previous = UInt64(table.tablePos) + 1
            var rowIndex = 0
            for cell in table.cells {
                if !region(cell.row, cell.column, cell.rowspan, cell.colspan, cell.attrsKey) || UInt64(cell.sourcePos) < previous || cell.sourceEnd <= cell.sourcePos || cell.contentKey.isEmpty { return false }
                while rowIndex < table.sourceRows.count, table.sourceRows[rowIndex].sourceEnd <= cell.sourcePos { rowIndex += 1 }
                guard rowIndex < table.sourceRows.count else { return false }
                let row = table.sourceRows[rowIndex]
                if row.sourcePos >= cell.sourcePos || row.sourceEnd <= cell.sourceEnd { return false }
                previous = UInt64(cell.sourceEnd)
                for child in cell.elements {
                    pending.append((child, depth + 1, UInt64(cell.sourcePos) + 1, UInt64(cell.sourceEnd) - 1))
                }
            }
            for gap in table.syntheticRegions
                where !region(gap.row, gap.column, gap.rowspan, gap.colspan, gap.attrsKey) {
                return false
            }
        }
        return referenced == Set(records.keys)
    }

    private static func listContext(from json: String?) -> ViewerListContext? {
        guard let json,
              let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return ViewerListContext(
            ordered: (value["ordered"] as? Bool) ?? false,
            index: (value["index"] as? NSNumber)?.intValue ?? 1,
            kind: value["kind"] as? String,
            checked: (value["checked"] as? Bool) ?? false,
            isLast: (value["isLast"] as? Bool) ?? false
        )
    }
}

private extension FfiViewerElement {
    var mayAppearInsideInlineNode: Bool {
        switch self {
        case .textRun, .inlineNodeEnd: true
        case let .inlineAtom(nodeType, _, _, _): EditorNodeTypes.isHardBreak(nodeType)
        case .table, .blockStart, .blockAtom, .blockEnd, .inlineNodeStart: false
        }
    }
}

private enum SHA256Digest {
    static func hex(_ value: String) -> String {
        let data = Data(value.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
