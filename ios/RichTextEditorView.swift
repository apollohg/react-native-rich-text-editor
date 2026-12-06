import UIKit

enum EditorHeightBehavior: String {
    case fixed
    case autoGrow
}

// MARK: - RichTextEditorView (Fabric Host)

final class AtomHostContainerView: UIView {
    let atomKey: String
    private(set) var hostedView: UIView?
    weak var editorView: RichTextEditorView?

    private var boundsObservation: NSKeyValueObservation?
    private var isDetachingHostedView = false
    private var lastReportedHeight: CGFloat?

    init(atomKey: String) {
        self.atomKey = atomKey
        super.init(frame: .zero)
        clipsToBounds = false
        isUserInteractionEnabled = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func host(_ view: UIView) {
        if hostedView !== view {
            _ = detachHostedView()
        }
        view.removeFromSuperview()
        hostedView = view
        addSubview(view)
        boundsObservation = view.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            self?.reportHeightIfNeeded()
        }
        setNeedsLayout()
        reportHeightIfNeeded()
    }

    @discardableResult
    func detachHostedView() -> UIView? {
        boundsObservation = nil
        guard let hostedView else { return nil }
        self.hostedView = nil
        lastReportedHeight = nil
        isDetachingHostedView = true
        hostedView.removeFromSuperview()
        isDetachingHostedView = false
        return hostedView
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportHeightIfNeeded()
        guard let hostedView, lastReportedHeight != nil else { return }
        let height = hostedView.bounds.height
        let frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        if hostedView.frame != frame {
            hostedView.frame = frame
        }
        reportHeightIfNeeded()
    }

    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        guard !isDetachingHostedView, subview === hostedView else { return }
        boundsObservation = nil
        hostedView = nil
        lastReportedHeight = nil
        editorView?.atomHostContainerDidLoseHostedView(self)
    }

    private func reportHeightIfNeeded() {
        guard let height = hostedView?.bounds.height,
              height.isFinite,
              height >= 0,
              height > 0 || (hostedView?.bounds.width ?? 0) > 0,
              lastReportedHeight.map({ abs($0 - height) > 0.5 }) ?? true
        else { return }
        lastReportedHeight = height
        editorView?.atomHostContainer(self, didMeasureHeight: height)
    }
}

/// The top-level container view that a Fabric component would own.
///
/// Hosts the EditorTextView. In a full Fabric integration, this would be
/// a `RCTViewComponentView` subclass registered via the component descriptor.
///
/// For now, this is a plain UIView that can be used in a UIKit context
/// and serves as the integration point for the future Fabric component.
final class RichTextEditorView: UIView, UIGestureRecognizerDelegate {

    struct HostedLayoutTrace {
        let intrinsicContentSizeNanos: UInt64
        let intrinsicContentSizeCount: Int
        let measuredEditorHeightNanos: UInt64
        let measuredEditorHeightCount: Int
        let layoutSubviewsNanos: UInt64
        let layoutSubviewsCount: Int
        let refreshOverlaysNanos: UInt64
        let refreshOverlaysCount: Int
        let overlayScheduleRequestCount: Int
        let overlayScheduleExecuteCount: Int
        let overlayScheduleSkipCount: Int
        let onHeightMayChangeNanos: UInt64
        let onHeightMayChangeCount: Int
    }

    // MARK: - Properties

    /// The editor text view that handles input interception.
    let textView: EditorTextView
    private lazy var tableInputCoordinator = EditorTableInputCoordinator()
    private lazy var tableSurface = EditorTableSurface(inputCoordinator: tableInputCoordinator)
    private(set) lazy var tableCellTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTableCellTap(_:)))
        recognizer.delegate = self
        return recognizer
    }()
    private lazy var tableCellDoubleTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTableCellDoubleTap(_:)))
        recognizer.numberOfTapsRequired = 2
        recognizer.delegate = self
        return recognizer
    }()
    private var tableCellTapTimestamp: TimeInterval = 0
    private lazy var tableCellLongPressRecognizer: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleTableCellLongPress(_:)))
        recognizer.delegate = self
        return recognizer
    }()
    var tableEditMenuEnabled = true {
        didSet { if !tableEditMenuEnabled { tableSurface.dismissCellEditMenu() } }
    }
    var tableCellBindingAuthority: ((EditorV2Adapter) -> Bool)?
    var inlineNodePressEnabled = false {
        didSet {
            textInputs.forEach { $0.inlineNodePressEnabled = inlineNodePressEnabled }
            tableSurface.inlineNodePressEnabled = inlineNodePressEnabled
        }
    }
    var onTableCellInlineNodePress: ((PreparedProseInteraction) -> Void)? {
        get { tableSurface.onInlineNodePress }
        set { tableSurface.onInlineNodePress = newValue }
    }

    var activeTextInput: EditorTextView {
        switch tableInputCoordinator.phase {
        case .inactive:
            return textView
        case .bound, .composing:
            return tableInputCoordinator.cellInput
        }
    }

    var textInputs: [EditorTextView] {
        [textView, tableInputCoordinator.cellInput]
    }

    var hasPendingCompositionForExternalRefresh: Bool {
        activeTextInput.hasPendingCompositionForExternalRefresh
    }
    private let defaultImageLoadOwner = RenderImageLoadOwner(policy: .default)
    var imageLoadOwner: RenderImageLoadOwner {
        get { textView.imageLoadOwner ?? defaultImageLoadOwner }
        set {
            guard textView.imageLoadOwner !== newValue else { return }
            textView.imageLoadOwner?.cancelAll()
            textView.imageLoadOwner = newValue
            textView.imageLoadingPolicyDidChange()
        }
    }
    private let remoteSelectionOverlayView = RemoteSelectionOverlayView()
    private let taskListMarkerTapOverlayView = TaskListMarkerTapOverlayView()
    private let imageTapOverlayView = ImageTapOverlayView()
    private let imageResizeOverlayView = ImageResizeOverlayView()
    var onHeightMayChange: ((CGFloat) -> Void)?
    var onAtomContentWidthChange: ((CGFloat) -> Void)?
    private var lastAutoGrowWidth: CGFloat = 0
    private var cachedAutoGrowMeasuredHeight: CGFloat = 0
    private var atomRenderConfiguration: AtomRenderConfiguration?
    private var atomHostContainers: [String: AtomHostContainerView] = [:]
    private var measuredAtomHeights: [String: CGFloat] = [:]
    private var fallbackAtomHeights: [String: CGFloat] = [:]
    private var lastAtomContentWidth: CGFloat = 0
    private var lastAtomPositions: [[String: AnyHashable]] = []
    private var lastAtomViewport = CGRect.zero
    private var cachedAtomAttachmentEntries: [String: (AtomBlockAttachment, NSRange)]?
    private var atomAttachmentEditGeneration: UInt64 = 0
    private(set) var atomLayoutInvalidationCountForTesting = 0
    private var remoteSelections: [RemoteSelectionDecoration] = []
    private var initialUpdateJSONForNextEditorBind: String?
    private var overlayRefreshScheduled = false
    var captureHostedLayoutTraceForTesting = false
    private var hostedLayoutTraceNanos = (
        intrinsicContentSize: UInt64(0),
        measuredEditorHeight: UInt64(0),
        layoutSubviews: UInt64(0),
        refreshOverlays: UInt64(0),
        onHeightMayChange: UInt64(0)
    )
    private var hostedLayoutTraceCounts = (
        intrinsicContentSize: 0,
        measuredEditorHeight: 0,
        layoutSubviews: 0,
        refreshOverlays: 0,
        overlayScheduleRequest: 0,
        overlayScheduleExecute: 0,
        overlayScheduleSkip: 0,
        onHeightMayChange: 0
    )
    var allowsFontScaling = true
    private var configuredFont: UIFont
    var allowImageResizing = true {
        didSet {
            guard oldValue != allowImageResizing else { return }
            textView.allowImageResizing = allowImageResizing
            textView.refreshSelectionVisualState()
            imageTapOverlayView.isHidden = editorId == 0 || !allowImageResizing
            imageResizeOverlayView.refresh()
        }
    }

    var onTableSelectionGeometryMayChange: (() -> Void)? {
        get { tableSurface.onSelectionGeometryMayChange }
        set { tableSurface.onSelectionGeometryMayChange = newValue }
    }

    func tableSelectionGeometry(obstructions: TableSelectionObstructions) -> TableSelectionGeometry? {
        tableSurface.selectionGeometry(obstructions: obstructions)
    }

    var tableDirection: TableLayoutDirection? {
        didSet {
            guard oldValue != tableDirection else { return }
            tableSurface.hostTableDirection = tableDirection
            refreshTablePresentation()
        }
    }

    var heightBehavior: EditorHeightBehavior = .fixed {
        didSet {
            guard oldValue != heightBehavior else { return }
            textView.heightBehavior = heightBehavior
            textView.updateAutoGrowHostHeight(heightBehavior == .autoGrow ? bounds.height : 0)
            if heightBehavior != .autoGrow {
                cachedAutoGrowMeasuredHeight = 0
            }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            if heightBehavior == .autoGrow {
                let measuredHeight = measuredEditorHeight()
                if measuredHeight > 0 {
                    cachedAutoGrowMeasuredHeight = measuredHeight
                    onHeightMayChange?(measuredHeight)
                } else {
                    onHeightMayChange?(0)
                }
            } else {
                onHeightMayChange?(0)
            }
            remoteSelectionOverlayView.refresh()
            imageResizeOverlayView.refresh()
        }
    }

    /// The Rust editor instance ID. Setting this binds/unbinds the editor.
    var editorId: UInt64 = 0 {
        didSet {
            guard oldValue != editorId else { return }
            invalidateTableCellBinding()
            tableSurface.clearPresentation()
            textView.discardTransientNativeInputForEditorRebind()
            if editorId != 0 {
                let initialUpdateJSON = initialUpdateJSONForNextEditorBind
                initialUpdateJSONForNextEditorBind = nil
                textView.bindEditor(id: editorId, initialUpdateJSON: initialUpdateJSON)
            } else {
                initialUpdateJSONForNextEditorBind = nil
                textView.unbindEditor()
            }
            remoteSelectionOverlayView.update(
                selections: remoteSelections,
                editorId: editorId,
                captureFrame: false
            )
            imageTapOverlayView.isHidden = editorId == 0 || !allowImageResizing
            imageResizeOverlayView.refresh()
        }
    }

    func bindEditor(id: UInt64, initialUpdateJSON: String?) {
        guard editorId != id else { return }
        initialUpdateJSONForNextEditorBind = initialUpdateJSON
        editorId = id
    }

    @discardableResult
    func bindTableCell(tableID: String, cellIndex: UInt32, contentRect: CGRect, selection: [String: Any]? = nil) -> Bool {
        guard editorId != 0,
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              hasTableCellBindingAuthority(adapter),
              let table = adapter.tableIndex.record(tableKey: tableID),
              let epoch = adapter.positionEpoch,
              let projection = EditorTableInputCoordinator.projection(
                  cellIndex: cellIndex,
                  tableKey: tableID,
                  index: adapter.tableIndex,
                  documentRevision: adapter.baseDocumentRevision,
                  positionEpoch: epoch,
                  baseFont: textView.baseFont,
                  textColor: textView.baseTextColor,
                  theme: textView.theme,
                  atomConfiguration: textView.atomRenderConfiguration,
                  imageLoadOwner: imageLoadOwner
              )
        else { return false }
        let nestedHeights = tableSurface.nestedTableHeights(tableID: tableID, cellIndex: cellIndex) ?? [:]
        guard table.cells[Int(cellIndex)].nestedTables.allSatisfy({ nestedHeights[$0.tableKey] != nil }) else {
            return false
        }
        if let selection, !selectionFitsTableCell(selection, map: projection.positionMap) {
            return false
        }

        tableInputCoordinator.copyInputTraits(from: textView)
        guard tableInputCoordinator.bind(
            projection.target,
            text: projection.text,
            positionMap: projection.positionMap,
            editorId: editorId,
            tableID: tableID,
            cellIndex: cellIndex,
            inputAuthority: { [weak self, weak adapter] in
                guard let self,
                      let adapter,
                      adapter.editorId == String(self.editorId)
                else { return false }
                return self.hasTableCellBindingAuthority(adapter)
            }
        ) else { return false }
        tableInputCoordinator.cellInput.backgroundColor = .clear
        tableInputCoordinator.cellInput.isOpaque = false
        tableInputCoordinator.cellInput.onProjectedUpdate = { [weak self] updateJSON, notifyDelegate in
            self?.applyActiveTableCellUpdate(updateJSON, notifyDelegate: notifyDelegate) ?? false
        }
        tableInputCoordinator.cellInput.onTableCellTab = { [weak self] backward in
            self?.moveFromActiveTableCell(backward: backward)
        }
        tableInputCoordinator.cellInput.onTableCellArrow = { [weak self] direction in
            self?.moveFromActiveTableCell(by: direction)
        }
        let cellInput = tableInputCoordinator.cellInput
        cellInput.onAuthoritativeTextSelectionSynced = { [weak self, weak cellInput] in
            guard let self, let cellInput else { return }
            self.settleTableSelectionAfterTextSync(from: cellInput)
        }
        tableSurface.placeActiveInput(tableID: tableID, cellIndex: cellIndex, fallback: contentRect)
        return true
    }

    private func settleTableSelectionAfterTextSync(from input: EditorTextView) {
        guard editorId != 0,
              input.editorId == editorId,
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              hasTableCellBindingAuthority(adapter),
              let selection = adapter.cachedAtomicRenderSelection(),
              selection["type"] as? String == "text"
        else { return }
        if input === textView {
            tableSurface.clearCellSelection()
            return
        }
        guard input === tableInputCoordinator.cellInput,
              activeTextInput === input,
              let tableID = tableInputCoordinator.activeTableID,
              let cellIndex = tableInputCoordinator.activeCellIndex,
              let oldMap = tableInputCoordinator.positionMap,
              oldMap.binding.documentRevision == adapter.baseDocumentRevision,
              let epoch = adapter.positionEpoch,
              oldMap.binding.tableKey == tableID, oldMap.binding.cellIndex == cellIndex,
              let projection = EditorTableInputCoordinator.projection(
                  cellIndex: cellIndex, tableKey: tableID, index: adapter.tableIndex,
                  documentRevision: adapter.baseDocumentRevision, positionEpoch: epoch,
                  baseFont: textView.baseFont, textColor: textView.baseTextColor,
                  theme: textView.theme, atomConfiguration: textView.atomRenderConfiguration
              ),
              projection.text.string == input.textStorage.string,
              tableInputCoordinator.refreshPositionMap(projection.positionMap)
        else { return }
        textView.setAuthoritativeCellSelectionActive(false)
        tableSurface.clearCellSelection()
    }

    private var isApplyingActiveTableCellUpdate = false

    func invalidateTableCellBinding() {
        tableSurface.hideActiveInput()
        _ = tableInputCoordinator.invalidateBinding()
    }

    func hasTableCellBindingAuthority(_ adapter: EditorV2Adapter) -> Bool {
        textView.ownsNativeBinding(adapter) || tableCellBindingAuthority?(adapter) == true
    }

    private func applyActiveTableCellUpdate(_ updateJSON: String, notifyDelegate: Bool) -> Bool {
        isApplyingActiveTableCellUpdate = true
        defer { isApplyingActiveTableCellUpdate = false }
        let applied = textView.applyUpdateJSON(updateJSON, notifyDelegate: notifyDelegate)
        if applied { tableSurface.scheduleActiveInputReveal() }
        return applied
    }

    private func moveFromActiveTableCell(backward: Bool) {
        let input = tableInputCoordinator.cellInput
        guard activeTextInput === input,
              case .bound = tableInputCoordinator.phase,
              input.isEditable,
              tableInputCoordinator.activeTableID != nil,
              let currentMap = tableInputCoordinator.positionMap,
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              hasTableCellBindingAuthority(adapter),
              input.isAuthorizedForTableCellInput()
        else { return }
        guard input.prepareForExternalEditorUpdate(),
              activeTextInput === input,
              case .bound = tableInputCoordinator.phase,
              input.isAuthorizedForTableCellInput(),
              tableInputCoordinator.positionMap?.binding == currentMap.binding,
              tableInputCoordinator.positionMap?.segments == currentMap.segments,
              let selection = input.currentScalarSelection(),
              let authoritativeSelection = adapter.cachedAtomicRenderSelection(),
              authoritativeSelection["type"] as? String == "text"
        else { return }

        let command: [String: Any] = [
            "type": "moveToAdjacentCell",
            "step": backward ? "backward" : "forward",
            "appendRow": !backward
        ]
        guard let update = adapter.commandAtSelection(command, anchor: selection.anchor, head: selection.head),
              let updateData = update.data(using: .utf8),
              let updateObject = try? JSONSerialization.jsonObject(with: updateData) as? [String: Any],
              let targetSelection = updateObject["selection"] as? [String: Any],
              targetSelection["type"] as? String == "text",
              let targetScalar = v2ExactUInt32(targetSelection["anchorScalar"] as? NSNumber),
              targetScalar == v2ExactUInt32(targetSelection["headScalar"] as? NSNumber)
        else { return }

        let commandRevision = adapter.baseDocumentRevision
        let commandStateRevision = adapter.stateRevision
        let commandEpoch = adapter.positionEpoch
        let focused = input.isFirstResponder
        guard input.applyUpdateJSON(update) else {
            invalidateTableCellBinding()
            return
        }
        guard editorId != 0,
              EditorV2Registry.adapter(forLegacyId: editorId) === adapter,
              hasTableCellBindingAuthority(adapter),
              adapter.baseDocumentRevision == commandRevision,
              adapter.stateRevision == commandStateRevision,
              adapter.positionEpoch == commandEpoch
        else { return }
        guard activeTextInput === input,
              tableInputCoordinator.positionMap.map({ selectionFitsTableCell(targetSelection, map: $0) }) == true
        else {
            invalidateTableCellBinding()
            return
        }
        _ = input.applySelectionFromJSON(targetSelection)
        if focused { _ = input.becomeFirstResponder() }
    }

    private func moveFromActiveTableCell(by direction: TableCellArrowDirection) {
        let input = tableInputCoordinator.cellInput
        guard activeTextInput === input,
              case .bound = tableInputCoordinator.phase,
              input.isAtTableCellArrowBoundary(direction),
              let tableID = tableInputCoordinator.activeTableID,
              let cellIndex = tableInputCoordinator.activeCellIndex,
              let currentMap = tableInputCoordinator.positionMap,
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              hasTableCellBindingAuthority(adapter)
        else { return }
        guard input.prepareForExternalEditorUpdate(),
              activeTextInput === input,
              tableInputCoordinator.activeTableID == tableID,
              tableInputCoordinator.activeCellIndex == cellIndex,
              tableInputCoordinator.positionMap?.binding == currentMap.binding,
              input.isAtTableCellArrowBoundary(direction),
              hasTableCellBindingAuthority(adapter),
              EditorV2Registry.adapter(forLegacyId: editorId) === adapter,
              let currentPosition = input.selectedTextRange,
              currentPosition.isEmpty
        else { return }
        let caretRect = input.caretRect(for: currentPosition.start)
        let caret = tableSurface.convert(CGPoint(x: caretRect.midX, y: caretRect.midY), from: input)
        guard let destination = tableSurface.arrowDestination(
            tableID: tableID, cellIndex: cellIndex, direction: direction, caret: caret
        ) else { return }
        let focused = input.isFirstResponder
        let stateRevision = adapter.stateRevision
        switch destination {
        case .blocked:
            return
        case .surroundingProse:
            guard let rightToLeft = tableSurface.isRightToLeft(tableID: tableID) else { return }
            let forward: Bool
            switch direction {
            case .left: forward = rightToLeft
            case .right: forward = !rightToLeft
            case .up: forward = false
            case .down: forward = true
            }
            guard let scalar = surroundingProseScalar(tableID: tableID, forward: forward),
                  adapter.stateRevision == stateRevision,
                  adapter.positionEpoch == currentMap.binding.positionEpoch,
                  tableInputCoordinator.positionMap?.binding == currentMap.binding,
                  activeTextInput === input
            else { return }
            invalidateTableCellBinding()
            guard EditorV2Registry.adapter(forLegacyId: editorId) === adapter,
                  hasTableCellBindingAuthority(adapter),
                  adapter.baseDocumentRevision == currentMap.binding.documentRevision,
                  adapter.stateRevision == stateRevision
            else { return }
            let offset = PositionBridge.scalarToUtf16Offset(scalar, in: textView)
            textView.setRootTableSelectionRepresentable(true)
            if focused { _ = textView.becomeFirstResponder() }
            guard activeTextInput === textView,
                  EditorV2Registry.adapter(forLegacyId: editorId) === adapter,
                  hasTableCellBindingAuthority(adapter),
                  adapter.baseDocumentRevision == currentMap.binding.documentRevision,
                  adapter.stateRevision == stateRevision,
                  adapter.positionEpoch == currentMap.binding.positionEpoch
            else { return }
            textView.selectedRange = NSRange(location: offset, length: 0)
            textView.syncSelectionImmediately()
        case .cell(let targetIndex):
            guard targetIndex != cellIndex,
                  bindTableCell(
                      tableID: tableID,
                      cellIndex: targetIndex,
                      contentRect: input.frame
                  ),
                  let targetMap = tableInputCoordinator.positionMap,
                  activeTextInput === input,
                  tableInputCoordinator.activeTableID == tableID,
                  tableInputCoordinator.activeCellIndex == targetIndex,
                  input.tableCellPositionMap?.binding == targetMap.binding,
                  adapter.stateRevision == stateRevision,
                  adapter.positionEpoch == currentMap.binding.positionEpoch,
                  EditorV2Registry.adapter(forLegacyId: editorId) === adapter,
                  hasTableCellBindingAuthority(adapter)
            else { return }
            let entry: CGPoint
            switch direction {
            case .right:
                entry = CGPoint(x: input.bounds.minX, y: input.bounds.minY)
            case .left:
                entry = CGPoint(x: input.bounds.maxX, y: input.bounds.maxY)
            case .down:
                entry = CGPoint(x: tableSurface.convert(caret, to: input).x, y: input.bounds.minY)
            case .up:
                entry = CGPoint(x: tableSurface.convert(caret, to: input).x, y: input.bounds.maxY)
            }
            let nearest = input.closestPosition(to: entry).map {
                PositionBridge.utf16OffsetToScalar(input.offset(from: input.beginningOfDocument, to: $0), in: input)
            }
            let fallback = (direction == .left || direction == .up)
                ? targetMap.segments.last.map { $0.localScalarRange.upperBound - 1 }
                : targetMap.segments.first?.localScalarRange.lowerBound
            guard let local = nearest.flatMap({ targetMap.globalScalar(forLocalScalar: $0) }) != nil
                ? nearest : fallback,
                let scalar = targetMap.globalScalar(forLocalScalar: local)
            else {
                if activeTextInput === input && tableInputCoordinator.activeTableID == tableID
                    && tableInputCoordinator.activeCellIndex == targetIndex {
                    invalidateTableCellBinding()
                }
                return
            }
            input.selectedRange = NSRange(
                location: PositionBridge.scalarToUtf16Offset(local, in: input), length: 0
            )
            input.syncSelectionImmediately()
            guard EditorV2Registry.adapter(forLegacyId: editorId) === adapter,
                  hasTableCellBindingAuthority(adapter),
                  adapter.baseDocumentRevision == currentMap.binding.documentRevision,
                  tableInputCoordinator.activeTableID == tableID,
                  tableInputCoordinator.activeCellIndex == targetIndex,
                  input.currentScalarSelection()?.head == scalar,
                  authoritativeTextSelectionIsAt(scalar, adapter: adapter)
            else { return }
            if focused { _ = input.becomeFirstResponder() }
        }
    }

    private func authoritativeTextSelectionIsAt(_ scalar: UInt32, adapter: EditorV2Adapter) -> Bool {
        guard let selection = adapter.cachedAtomicRenderSelection(),
              selection["type"] as? String == "text"
        else { return false }
        return v2ExactUInt32(selection["anchorScalar"] as? NSNumber) == scalar
            && v2ExactUInt32(selection["headScalar"] as? NSNumber) == scalar
    }

    private func surroundingProseScalar(tableID: String, forward: Bool) -> UInt32? {
        let root = textView
        guard root.textStorage.length > 0 else { return nil }
        var result: UInt32?
        root.textStorage.enumerateAttribute(
            RenderBridgeAttributes.rootTableMarker,
            in: NSRange(location: 0, length: root.textStorage.length)
        ) { value, range, stop in
            guard value as? String == tableID,
                  let extent = PositionBridge.rootTablePositionMap(in: root)?.extents[tableID]
            else { return }
            var neighbor = forward ? NSMaxRange(range) : range.location - 1
            let rendered = root.textStorage.string as NSString
            while neighbor >= 0 && neighbor < rendered.length,
                  rendered.substring(with: NSRange(location: neighbor, length: 1))
                  .rangeOfCharacter(from: .newlines) != nil {
                neighbor += forward ? 1 : -1
            }
            guard neighbor >= 0,
                  neighbor < rendered.length,
                  root.textStorage.attribute(
                      RenderBridgeAttributes.rootTableMarker, at: neighbor, effectiveRange: nil
                  ) == nil
            else { return }
            let scalar = forward ? extent.scalarEnd.addingReportingOverflow(1)
                : extent.scalarStart.subtractingReportingOverflow(1)
            guard !scalar.overflow,
                  PositionBridge.isScalarPositionRepresentable(scalar.partialValue, in: root),
                  PositionBridge.isRootTextInputRangeSafe(
                      from: scalar.partialValue, to: scalar.partialValue, in: root
                  )
            else { return }
            result = scalar.partialValue
            stop.pointee = true
        }
        return result
    }

    private func selectionScalarRange(_ selection: [String: Any]) -> (start: UInt32, end: UInt32)? {
        switch selection["type"] as? String {
        case "text":
            guard let anchor = v2ExactUInt32(selection["anchorScalar"] as? NSNumber),
                  let head = v2ExactUInt32(selection["headScalar"] as? NSNumber)
            else { return nil }
            return (min(anchor, head), max(anchor, head))
        case "node":
            return EditorNodeSelection.scalarRange(selection)
        default:
            return nil
        }
    }

    private func selectionFitsTableCell(_ selection: [String: Any], map: TableCellPositionMap) -> Bool {
        guard let (start, end) = selectionScalarRange(selection) else { return false }
        guard let localStart = map.localScalar(forGlobalScalar: start),
              let localEnd = map.localScalar(forGlobalScalar: end),
              let range = map.globalScalarRange(fromLocalScalar: localStart, toLocalScalar: localEnd)
        else { return false }
        return range.from == start && range.to == end
    }

    private func refreshActiveTableCell(after updateJSON: String) {
        guard let tableID = tableInputCoordinator.activeTableID else { return }
        let update = updateJSON.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let selection = update?["selection"] as? [String: Any]
        if selection?["type"] as? String == "cell" {
            retireActiveTableCell(refocusingRoot: tableInputCoordinator.cellInput.isFirstResponder)
            return
        }
        guard let cellIndex = tableInputCoordinator.activeCellIndex,
              let binding = tableInputCoordinator.positionMap?.binding,
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              let selection
        else {
            invalidateTableCellBinding()
            return
        }
        let frame = tableSurface.convert(
            tableInputCoordinator.cellInput.bounds,
            from: tableInputCoordinator.cellInput
        )
        guard isApplyingActiveTableCellUpdate,
              binding.tableKey == tableID, binding.cellIndex == cellIndex,
              adapter.cachedTablePresentation?.changes.replacedTables.contains(tableID) != true,
              bindTableCell(tableID: tableID, cellIndex: cellIndex, contentRect: frame, selection: selection)
        else {
            moveActiveTableCell(to: selection, adapter: adapter, fallback: frame)
            return
        }
        _ = tableInputCoordinator.cellInput.applySelectionFromJSON(selection)
    }

    private func moveActiveTableCell(to selection: [String: Any], adapter: EditorV2Adapter, fallback: CGRect) {
        let cellWasFocused = tableInputCoordinator.cellInput.isFirstResponder
        guard !bindTableCell(holding: selection, adapter: adapter, fallback: fallback, focus: cellWasFocused) else {
            return
        }
        retireActiveTableCell(refocusingRoot: cellWasFocused)
    }

    private func retireActiveTableCell(refocusingRoot: Bool) {
        invalidateTableCellBinding()
        if refocusingRoot {
            _ = textView.becomeFirstResponder()
        }
    }

    private func followRootSelectionIntoTableCell(after updateJSON: String) {
        guard activeTextInput === textView,
              textView.isFirstResponder,
              editorId != 0,
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              hasTableCellBindingAuthority(adapter),
              !adapter.tableIndex.tableKeys.isEmpty,
              let data = updateJSON.data(using: .utf8),
              let update = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let selection = update["selection"] as? [String: Any]
        else { return }
        _ = bindTableCell(holding: selection, adapter: adapter, fallback: .zero, focus: true)
    }

    private func bindTableCell(
        holding selection: [String: Any],
        adapter: EditorV2Adapter,
        fallback: CGRect,
        focus: Bool
    ) -> Bool {
        guard let range = selectionScalarRange(selection),
              let tableID = adapter.tableIndex.tableKey(containingScalar: range.start),
              let index = adapter.tableIndex.cellIndex(tableKey: tableID, containingScalar: range.start),
              let cellIndex = UInt32(exactly: index) else { return false }
        let contentRect = tableSurface.cellFrame(tableID: tableID, cellIndex: cellIndex) ?? fallback
        guard bindTableCell(tableID: tableID, cellIndex: cellIndex, contentRect: contentRect, selection: selection) else { return false }
        let cellInput = tableInputCoordinator.cellInput
        _ = cellInput.applySelectionFromJSON(selection)
        if focus { _ = cellInput.becomeFirstResponder() }
        return true
    }

    // MARK: - Initialization

    override init(frame: CGRect) {
        textView = EditorTextView(frame: .zero, textContainer: nil)
        configuredFont = textView.baseFont
        super.init(frame: frame)
        setupView()
    }

    required init?(coder: NSCoder) {
        textView = EditorTextView(frame: .zero, textContainer: nil)
        configuredFont = textView.baseFont
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        // Rust renders temporarily remove the storage delegate.
        NotificationCenter.default.addObserver(self, selector: #selector(atomTextStorageDidProcessEditing(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
        // Add the text view as a subview. These views always track the host bounds,
        // so manual layout is cheaper than driving them through Auto Layout.
        textView.imageLoadOwner = defaultImageLoadOwner
        remoteSelectionOverlayView.bind(textView: textView, tableSurface: tableSurface)
        taskListMarkerTapOverlayView.bind(editorView: self)
        imageTapOverlayView.bind(editorView: self)
        imageResizeOverlayView.bind(editorView: self)
        textView.allowImageResizing = allowImageResizing
        imageTapOverlayView.isHidden = editorId == 0 || !allowImageResizing
        textView.onHeightMayChange = { [weak self] measuredHeight in
            guard let self, self.heightBehavior == .autoGrow else { return }
            let startedAt = DispatchTime.now().uptimeNanoseconds
            self.cachedAutoGrowMeasuredHeight = measuredHeight
            self.invalidateIntrinsicContentSize()
            self.onHeightMayChange?(measuredHeight)
            self.recordHostedLayoutTrace(
                durationNanos: DispatchTime.now().uptimeNanoseconds - startedAt,
                keyPath: .onHeightMayChange
            )
        }
        textView.onViewportMayChange = { [weak self] in
            guard let self else { return }
            self.layoutManagedSubviews()
            self.tableSurface.updateGeometry(from: self.textView)
            self.refreshOverlaysIfNeeded()
            self.emitAtomContentWidthIfAvailable()
        }
        textView.onSelectionOrContentMayChange = { [weak self] in
            self?.scheduleRefreshOverlaysIfNeeded()
        }
        textView.onAuthoritativeTextSelectionSynced = { [weak self] in
            guard let self else { return }
            self.settleTableSelectionAfterTextSync(from: self.textView)
        }
        textView.rootTableNativeOwnerAuthority = { [weak self] adapter in
            self?.hasTableCellBindingAuthority(adapter) ?? false
        }
        textView.onFirstResponderResigned = { [weak self] in
            self?.tableSurface.dismissCellEditMenu()
        }
        textView.tableCellDropHandler = tableSurface
        textView.onAuthoritativeRenderApplied = { [weak self] updateJSON in
            self?.refreshTablePresentation()
            self?.refreshActiveTableCell(after: updateJSON)
            self?.followRootSelectionIntoTableCell(after: updateJSON)
        }
        addSubview(textView)
        textView.addGestureRecognizer(tableCellTapRecognizer)
        addGestureRecognizer(tableCellLongPressRecognizer)
        textView.addGestureRecognizer(tableCellDoubleTapRecognizer)
        addSubview(tableSurface)
        tableSurface.installTableInteraction(on: self)
        textView.rootTableContains = { [weak self] point in
            guard let self else { return false }
            return self.tableSurface.rootTableContains(self.textView.convert(point, to: self.tableSurface))
        }
        textView.tableCellInlineNodeContains = { [weak self] point in
            guard let self else { return false }
            return self.tableSurface.inlineNodeInteraction(at: self.textView.convert(point, to: self.tableSurface)) != nil
        }
        textView.pressTableCellInlineNode = { [weak self] point in
            guard let self else { return }
            self.tableSurface.pressInlineNode(at: self.textView.convert(point, to: self.tableSurface))
        }
        textView.focusedTableCellInput = { [weak self] in
            guard let self, self.activeTextInput !== self.textView, self.activeTextInput.isFirstResponder
            else { return nil }
            return self.activeTextInput
        }
        addSubview(remoteSelectionOverlayView)
        addSubview(taskListMarkerTapOverlayView)
        // Image touches must stay inside the scroll view's gesture hierarchy.
        textView.addSubview(imageTapOverlayView)
        addSubview(imageResizeOverlayView)
        layoutManagedSubviews()
        ViewerFontEnvironment.shared.refreshContentSizeCategory()
        applyTheme(nil)
    }

    override var intrinsicContentSize: CGSize {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        defer {
            recordHostedLayoutTrace(
                durationNanos: DispatchTime.now().uptimeNanoseconds - startedAt,
                keyPath: .intrinsicContentSize
            )
        }
        guard heightBehavior == .autoGrow else {
            return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }

        let measuredHeight = measuredEditorHeight()
        guard measuredHeight > 0 else {
            return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
        return CGSize(width: UIView.noIntrinsicMetric, height: measuredHeight)
    }

    override func layoutSubviews() {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        defer {
            recordHostedLayoutTrace(
                durationNanos: DispatchTime.now().uptimeNanoseconds - startedAt,
                keyPath: .layoutSubviews
            )
        }
        super.layoutSubviews()
        updateStyleContentMask()
        layoutManagedSubviews()
        layoutAtomHostContainers()
        refreshOverlaysIfNeeded()
        guard heightBehavior == .autoGrow else { return }
        textView.updateAutoGrowHostHeight(bounds.height)
        let currentWidth = bounds.width.rounded(.towardZero)
        guard currentWidth != lastAutoGrowWidth else { return }
        lastAutoGrowWidth = currentWidth
        cachedAutoGrowMeasuredHeight = 0
        invalidateIntrinsicContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        tableSurface.invalidateAppearance()
        setNeedsLayout()
    }

    // MARK: - Configuration

    /// Configure the editor's appearance.
    ///
    /// - Parameters:
    ///   - font: Base font for unstyled text.
    ///   - textColor: Default text color.
    ///   - backgroundColor: Background color for the text view.
    func configure(
        font: UIFont = .systemFont(ofSize: 16),
        textColor: UIColor = .label,
        backgroundColor: UIColor = .systemBackground
    ) {
        configuredFont = font
        textView.baseFont = scaledConfiguredFont(by: EditorTheme.fontScale(of: textView.theme))
        textView.baseTextColor = textColor
        textView.baseBackgroundColor = backgroundColor
        textView.font = textView.baseFont
        textView.textColor = textColor
        textView.backgroundColor = backgroundColor
        tableSurface.invalidateAppearance()
        refreshTablePresentation()
    }

    var fontScale: CGFloat {
        allowsFontScaling ? ViewerFontEnvironment.shared.currentFontScale() : EditorTheme.unscaledFontScale
    }

    var appliedFontScale: CGFloat {
        EditorTheme.fontScale(of: textView.theme)
    }

    private func scaledConfiguredFont(by fontScale: CGFloat) -> UIFont {
        configuredFont.withSize(configuredFont.pointSize * fontScale)
    }

    @discardableResult
    func applyTheme(_ theme: EditorTheme?) -> Bool {
        let fontScale = fontScale
        guard textView.applyTheme(
            EditorTheme.scaled(theme, by: fontScale),
            baseFont: scaledConfiguredFont(by: fontScale)
        ) else { return false }
        let cornerRadius = theme?.borderRadius ?? 0
        layer.cornerRadius = cornerRadius
        clipsToBounds = cornerRadius > 0
        updateStyleContentMask()
        tableSurface.invalidateAppearance()
        refreshTablePresentation()
        refreshOverlays()
        return true
    }

    private func updateStyleContentMask() {
        guard let box = textView.theme?.styleSheet?.box("content"), box.radii.contains(where: { $0 > 0 }) else {
            layer.mask = nil
            return
        }
        let mask = (layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        mask.path = box.path(in: bounds).cgPath
        layer.mask = mask
    }

    @discardableResult
    func applyAtomRenderConfiguration(_ configuration: AtomRenderConfiguration?) -> Bool {
        let previousConfiguration = atomRenderConfiguration
        atomRenderConfiguration = configuration
        guard textView.applyAtomRenderConfiguration(resolvedAtomRenderConfiguration()) else {
            atomRenderConfiguration = previousConfiguration
            return false
        }
        layoutAtomHostContainers()
        refreshOverlays()
        return true
    }

    func mountAtomChild(_ child: UIView, atomKey: String) {
        if let existing = atomHostContainers[atomKey] {
            if existing.hostedView === child {
                if child.superview !== existing {
                    existing.host(child)
                }
                layoutAtomHostContainers()
                return
            }
            _ = existing.detachHostedView()
            existing.removeFromSuperview()
        }

        let container = AtomHostContainerView(atomKey: atomKey)
        container.editorView = self
        atomHostContainers[atomKey] = container
        textView.addSubview(container)
        container.host(child)
        layoutAtomHostContainers()
    }

    @discardableResult
    func unmountAtomChild(_ child: UIView) -> Bool {
        guard let entry = atomHostContainers.first(where: { $0.value.hostedView === child }) else {
            return false
        }
        removeAtomHostContainer(for: entry.key, removeChild: true)
        return true
    }

    func atomHostContainer(for atomKey: String) -> AtomHostContainerView? {
        atomHostContainers[atomKey]
    }

    func measuredAtomHeight(for atomKey: String) -> CGFloat? {
        measuredAtomHeights[atomKey]
    }

    func emitAtomContentWidthIfAvailable(force: Bool = false) {
        let width = atomContentWidth()
        let positions = atomLayoutPositions()
        let viewport = textView.bounds
        guard width > 0,
              force || abs(width - lastAtomContentWidth) > 0.5
              || positions != lastAtomPositions || viewport != lastAtomViewport
        else { return }
        lastAtomContentWidth = width
        lastAtomPositions = positions
        lastAtomViewport = viewport
        onAtomContentWidthChange?(width)
    }

    func atomLayoutPositions() -> [[String: AnyHashable]] {
        let padding = textView.textContainer.lineFragmentPadding
        return atomAttachmentEntries().sorted { $0.value.1.location < $1.value.1.location }.map { key, entry in
            let (attachment, range) = entry
            textView.layoutManager.ensureLayout(forCharacterRange: range)
            let glyphs = textView.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = textView.layoutManager.boundingRect(forGlyphRange: glyphs, in: textView.textContainer)
            return [
                "key": key,
                "x": Double(textView.textContainerInset.left + padding),
                "y": Double(textView.textContainerInset.top + rect.minY),
                "height": Double(attachment.reservedHeight)
            ]
        }
    }

    fileprivate func atomHostContainer(
        _ container: AtomHostContainerView,
        didMeasureHeight height: CGFloat
    ) {
        setAtomHeight(key: container.atomKey, height: height)
    }

    fileprivate func atomHostContainerDidLoseHostedView(_ container: AtomHostContainerView) {
        guard atomHostContainers[container.atomKey] === container else { return }
        removeAtomHostContainer(for: container.atomKey, removeChild: false)
    }

    func setAtomHeight(key atomKey: String, height: CGFloat) {
        let previousMeasuredHeight = measuredAtomHeights[atomKey]
        guard height.isFinite,
              height >= 0,
              measuredAtomHeights[atomKey].map({ abs($0 - height) > 0.5 }) ?? true
        else { return }

        measuredAtomHeights[atomKey] = height
        textView.atomRenderConfiguration = resolvedAtomRenderConfiguration()
        guard let entry = atomAttachmentEntry(for: atomKey) else { return }
        let fallbackHeight = atomRenderConfiguration?.estimatedHeights[entry.attachment.nodeType]
            ?? (previousMeasuredHeight == nil && entry.attachment.reservedHeight > 0
                ? entry.attachment.reservedHeight
                : nil)
        if let fallbackHeight {
            fallbackAtomHeights[atomKey] = fallbackAtomHeights[atomKey] ?? fallbackHeight
        }
        updateAtomAttachment(entry, height: height)
    }

    private func removeAtomHostContainer(for atomKey: String, removeChild: Bool) {
        guard let container = atomHostContainers.removeValue(forKey: atomKey) else { return }
        container.editorView = nil
        let child = container.detachHostedView()
        container.removeFromSuperview()
        if removeChild {
            child?.removeFromSuperview()
        }

        measuredAtomHeights.removeValue(forKey: atomKey)
        textView.atomRenderConfiguration = resolvedAtomRenderConfiguration()
        if let entry = atomAttachmentEntry(for: atomKey) {
            let fallbackHeight = fallbackAtomHeights.removeValue(forKey: atomKey)
                ?? atomRenderConfiguration?.estimatedHeights[entry.attachment.nodeType]
            if let fallbackHeight {
                updateAtomAttachment(entry, height: fallbackHeight)
            }
        }
    }

    private func resolvedAtomRenderConfiguration() -> AtomRenderConfiguration? {
        guard let atomRenderConfiguration else { return nil }
        var heights = atomRenderConfiguration.measuredHeights
        heights.merge(measuredAtomHeights) { _, measured in measured }
        return AtomRenderConfiguration(
            registeredNodeTypes: atomRenderConfiguration.registeredNodeTypes,
            estimatedHeights: atomRenderConfiguration.estimatedHeights,
            measuredHeights: heights
        )
    }

    private func updateAtomAttachment(
        _ entry: (attachment: AtomBlockAttachment, range: NSRange),
        height: CGFloat
    ) {
        guard abs(entry.attachment.reservedHeight - height) > 0.5 else { return }
        entry.attachment.reservedHeight = height
        atomLayoutInvalidationCountForTesting += 1
        textView.layoutManager.invalidateLayout(
            forCharacterRange: entry.range,
            actualCharacterRange: nil
        )
        textView.layoutManager.invalidateDisplay(forCharacterRange: entry.range)
        textView.setNeedsLayout()
        setNeedsLayout()
        layoutAtomHostContainers()
    }

    private func atomAttachmentEntry(
        for atomKey: String
    ) -> (attachment: AtomBlockAttachment, range: NSRange)? {
        guard textView.textStorage.length > 0 else { return nil }
        var match: (attachment: AtomBlockAttachment, range: NSRange)?
        textView.textStorage.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: textView.textStorage.length),
            options: [.longestEffectiveRangeNotRequired]
        ) { value, range, stop in
            guard let attachment = value as? AtomBlockAttachment,
                  attachment.atomKey == atomKey
            else { return }
            match = (attachment, range)
            stop.pointee = true
        }
        return match
    }

    func atomAttachmentEntries() -> [String: (AtomBlockAttachment, NSRange)] {
        guard textView.textStorage.length > 0 else { return [:] }
        if textView.textStorage.editedMask.isEmpty, let cachedAtomAttachmentEntries {
            return cachedAtomAttachmentEntries
        }
        let generation = atomAttachmentEditGeneration
        let startedAt = PreparedProseInstrumentation.now()
        defer { PreparedProseInstrumentation.recordTableStage(.atomAttachmentEnumeration, start: startedAt) }
        var entries: [String: (AtomBlockAttachment, NSRange)] = [:]
        textView.textStorage.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: textView.textStorage.length),
            options: [.longestEffectiveRangeNotRequired]
        ) { value, range, _ in
            guard let attachment = value as? AtomBlockAttachment else { return }
            entries[attachment.atomKey] = (attachment, range)
        }
        if textView.textStorage.editedMask.isEmpty, generation == atomAttachmentEditGeneration {
            cachedAtomAttachmentEntries = entries
        }
        return entries
    }

    @objc private func atomTextStorageDidProcessEditing(_: Notification) {
        atomAttachmentEditGeneration &+= 1
        cachedAtomAttachmentEntries = nil
    }

    private func atomContentWidth() -> CGFloat {
        let padding = textView.textContainer.lineFragmentPadding
        return max(0, textView.textContainer.size.width - (padding * 2))
    }

    private func layoutAtomHostContainers() {
        emitAtomContentWidthIfAvailable()
        guard !atomHostContainers.isEmpty else { return }
        let entries = atomAttachmentEntries()
        let padding = textView.textContainer.lineFragmentPadding
        let width = atomContentWidth()

        for (atomKey, container) in atomHostContainers {
            guard let (attachment, characterRange) = entries[atomKey] else {
                container.isHidden = true
                continue
            }
            textView.layoutManager.ensureLayout(forCharacterRange: characterRange)
            let glyphRange = textView.layoutManager.glyphRange(
                forCharacterRange: characterRange,
                actualCharacterRange: nil
            )
            let attachmentRect = textView.layoutManager.boundingRect(
                forGlyphRange: glyphRange,
                in: textView.textContainer
            )
            let frame = CGRect(
                x: textView.textContainerInset.left + padding,
                y: textView.textContainerInset.top + attachmentRect.minY,
                width: width,
                height: attachment.reservedHeight
            )
            if container.frame != frame {
                container.frame = frame
                container.setNeedsLayout()
            }
            textView.bringSubviewToFront(container)
            container.isHidden = false
        }
    }

    func setRemoteSelections(_ selections: [RemoteSelectionDecoration]) {
        remoteSelections = selections
        remoteSelectionOverlayView.update(
            selections: selections,
            editorId: editorId
        )
    }

    func refreshRemoteSelections() {
        guard remoteSelectionOverlayView.hasSelectionsOrVisibleDecorations else { return }
        remoteSelectionOverlayView.refresh()
    }

    func currentCaretRect() -> CGRect? {
        guard let selectedTextRange = textView.selectedTextRange else { return nil }
        let rect = textView.caretRect(for: selectedTextRange.end)
        guard rect.height > 0 else { return nil }
        return textView.convert(rect, to: self)
    }

    func remoteSelectionOverlaySubviewsForTesting() -> [UIView] {
        remoteSelectionOverlayView.subviews.filter { !$0.isHidden }
    }

    func resetHostedLayoutTraceForTesting() {
        hostedLayoutTraceNanos = (
            intrinsicContentSize: 0,
            measuredEditorHeight: 0,
            layoutSubviews: 0,
            refreshOverlays: 0,
            onHeightMayChange: 0
        )
        hostedLayoutTraceCounts = (
            intrinsicContentSize: 0,
            measuredEditorHeight: 0,
            layoutSubviews: 0,
            refreshOverlays: 0,
            overlayScheduleRequest: 0,
            overlayScheduleExecute: 0,
            overlayScheduleSkip: 0,
            onHeightMayChange: 0
        )
    }

    func lastHostedLayoutTraceForTesting() -> HostedLayoutTrace {
        HostedLayoutTrace(
            intrinsicContentSizeNanos: hostedLayoutTraceNanos.intrinsicContentSize,
            intrinsicContentSizeCount: hostedLayoutTraceCounts.intrinsicContentSize,
            measuredEditorHeightNanos: hostedLayoutTraceNanos.measuredEditorHeight,
            measuredEditorHeightCount: hostedLayoutTraceCounts.measuredEditorHeight,
            layoutSubviewsNanos: hostedLayoutTraceNanos.layoutSubviews,
            layoutSubviewsCount: hostedLayoutTraceCounts.layoutSubviews,
            refreshOverlaysNanos: hostedLayoutTraceNanos.refreshOverlays,
            refreshOverlaysCount: hostedLayoutTraceCounts.refreshOverlays,
            overlayScheduleRequestCount: hostedLayoutTraceCounts.overlayScheduleRequest,
            overlayScheduleExecuteCount: hostedLayoutTraceCounts.overlayScheduleExecute,
            overlayScheduleSkipCount: hostedLayoutTraceCounts.overlayScheduleSkip,
            onHeightMayChangeNanos: hostedLayoutTraceNanos.onHeightMayChange,
            onHeightMayChangeCount: hostedLayoutTraceCounts.onHeightMayChange
        )
    }

    func imageResizeOverlayRectForTesting() -> CGRect? {
        imageResizeOverlayView.visibleRectForTesting
    }

    func imageTapOverlayInterceptsPointForTesting(_ point: CGPoint) -> Bool {
        imageTapOverlayView.interceptsPointForTesting(convert(point, to: imageTapOverlayView))
    }

    func hasTaskListMarker(at point: CGPoint) -> Bool {
        if let hit = tableSurface.cellHit(at: convert(point, to: tableSurface)) {
            let input = activeTextInput
            if input !== textView, tableInputCoordinator.activeTableID == hit.tableID,
               tableInputCoordinator.activeCellIndex == hit.cellIndex {
                return input.hasTaskListMarker(at: convert(point, to: input))
            }
            return tableSurface.taskListMarkerHit(at: convert(point, to: tableSurface)) != nil
        }
        return textView.hasTaskListMarker(at: convert(point, to: textView))
    }

    @discardableResult
    func toggleTaskListMarker(at point: CGPoint) -> Bool {
        guard textView.isEditable else { return false }
        guard let hit = tableSurface.cellHit(at: convert(point, to: tableSurface)) else {
            return textView.toggleTaskListMarker(at: convert(point, to: textView))
        }
        let input = activeTextInput
        if input !== textView, tableInputCoordinator.activeTableID == hit.tableID,
           tableInputCoordinator.activeCellIndex == hit.cellIndex {
            return input.toggleTaskListMarker(at: convert(point, to: input))
        }
        guard input.finishExternalTextCompositionBeforeInteractionIfNeeded(),
              input.prepareForExternalEditorUpdate(),
              let markerHit = tableSurface.taskListMarkerHit(at: convert(point, to: tableSurface)),
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              hasTableCellBindingAuthority(adapter), let epoch = adapter.positionEpoch,
              let projection = EditorTableInputCoordinator.projection(
                  cellIndex: markerHit.cell.cellIndex, tableKey: markerHit.cell.tableID, index: adapter.tableIndex,
                  documentRevision: adapter.baseDocumentRevision, positionEpoch: epoch,
                  baseFont: textView.baseFont, textColor: textView.baseTextColor,
                  theme: textView.theme, atomConfiguration: textView.atomRenderConfiguration
              ) else { return false }
        let text = projection.text.string as NSString
        var paragraphStart = 0
        var markerIndex = 0
        while paragraphStart < text.length {
            if let context = projection.text.attribute(RenderBridgeAttributes.listMarkerContext, at: paragraphStart, effectiveRange: nil) as? [String: Any],
               context["kind"] as? String == "task",
               !RenderBridge.isListContinuationParagraph(paragraphStart, in: projection.text) {
                if markerIndex == markerHit.markerIndex {
                    let localScalar = PositionBridge.utf16OffsetToScalar(paragraphStart, in: projection.text)
                    guard let scalar = projection.positionMap.globalScalar(forLocalScalar: localScalar),
                          let update = adapter.toggleTaskItemChecked(at: scalar) else { return false }
                    return textView.applyUpdateJSON(update)
                }
                markerIndex += 1
            }
            paragraphStart = NSMaxRange(text.paragraphRange(for: NSRange(location: paragraphStart, length: 0)))
        }
        return false
    }

    func taskListMarkerTapOverlayInterceptsPointForTesting(_ point: CGPoint) -> Bool {
        taskListMarkerTapOverlayView.interceptsPointForTesting(
            convert(point, to: taskListMarkerTapOverlayView)
        )
    }

    @discardableResult
    func tapTaskListMarkerOverlayForTesting(at point: CGPoint) -> Bool {
        taskListMarkerTapOverlayView.handleTapForTesting(
            convert(point, to: taskListMarkerTapOverlayView)
        )
    }

    @discardableResult
    func tapImageOverlayForTesting(at point: CGPoint) -> Bool {
        imageTapOverlayView.handleTapForTesting(convert(point, to: imageTapOverlayView))
    }

    func refreshSelectionVisualStateForTesting() {
        textView.refreshSelectionVisualState()
    }

    func imageResizeOverlayInterceptsPointForTesting(_ point: CGPoint) -> Bool {
        imageResizeOverlayView.interceptsPointForTesting(convert(point, to: imageResizeOverlayView))
    }

    func maximumImageWidthForTesting() -> CGFloat {
        textView.maximumRenderableImageWidth()
    }

    func resizeSelectedImageForTesting(width: CGFloat, height: CGFloat) {
        imageResizeOverlayView.simulateResizeForTesting(width: width, height: height)
    }

    func previewResizeSelectedImageForTesting(width: CGFloat, height: CGFloat) {
        imageResizeOverlayView.simulatePreviewResizeForTesting(width: width, height: height)
    }

    func previewImageResizeDragForTesting(corner: ImageResizeOverlayView.Corner, translation: CGPoint) {
        imageResizeOverlayView.simulatePreviewDragForTesting(corner: corner, translation: translation)
    }

    func commitPreviewResizeForTesting() {
        imageResizeOverlayView.commitPreviewResizeForTesting()
    }

    /// Set initial content from HTML.
    ///
    /// - Parameter html: The HTML string to load.
    func setContent(html: String) {
        guard editorId != 0 else { return }
        let updateJSON = EditorV2Shadow.setHtml(id: editorId, html: html)
        if !textView.applyUpdateJSON(updateJSON, notifyDelegate: false) {
            textView.applyUpdateJSON(EditorV2Shadow.getCurrentState(id: editorId), notifyDelegate: false)
        }
    }

    /// Set initial content from ProseMirror JSON.
    ///
    /// - Parameter json: The JSON string to load.
    func setContent(json: String) {
        guard editorId != 0 else { return }
        let updateJSON = EditorV2Shadow.setJson(id: editorId, json: json)
        if !textView.applyUpdateJSON(updateJSON, notifyDelegate: false) {
            textView.applyUpdateJSON(EditorV2Shadow.getCurrentState(id: editorId), notifyDelegate: false)
        }
    }

    private func measuredEditorHeight() -> CGFloat {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        defer {
            recordHostedLayoutTrace(
                durationNanos: DispatchTime.now().uptimeNanoseconds - startedAt,
                keyPath: .measuredEditorHeight
            )
        }
        if cachedAutoGrowMeasuredHeight > 0 {
            return cachedAutoGrowMeasuredHeight
        }
        let width = resolvedMeasurementWidth()
        guard width > 0 else { return 0 }
        let measuredHeight = textView.measuredAutoGrowHeightForTesting(width: width)
        if measuredHeight > 0 {
            cachedAutoGrowMeasuredHeight = measuredHeight
        }
        return measuredHeight
    }

    func remeasureAutoGrowHeight() -> CGFloat {
        guard heightBehavior == .autoGrow else { return 0 }
        cachedAutoGrowMeasuredHeight = 0
        let measuredHeight = measuredEditorHeight()
        invalidateIntrinsicContentSize()
        return measuredHeight
    }

    private func resolvedMeasurementWidth() -> CGFloat {
        if bounds.width > 0 {
            return bounds.width
        }
        if superview?.bounds.width ?? 0 > 0 {
            return superview?.bounds.width ?? 0
        }
        return UIScreen.main.bounds.width
    }

    private func layoutManagedSubviews() {
        let managedFrame = bounds
        if textView.frame != managedFrame {
            textView.frame = managedFrame
        }
        if tableSurface.frame != managedFrame {
            tableSurface.frame = managedFrame
        }
        tableSurface.updateGeometry(from: textView)
        if remoteSelectionOverlayView.frame != managedFrame {
            remoteSelectionOverlayView.frame = managedFrame
        }
        if taskListMarkerTapOverlayView.frame != managedFrame {
            taskListMarkerTapOverlayView.frame = managedFrame
        }
        if imageTapOverlayView.frame != textView.bounds {
            imageTapOverlayView.frame = textView.bounds
        }
        if imageResizeOverlayView.frame != managedFrame {
            imageResizeOverlayView.frame = managedFrame
        }
    }

    private func refreshTablePresentation() {
        defer { refreshRemoteSelections() }
        guard editorId != 0,
              let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              let presentation = adapter.cachedTablePresentation
        else {
            tableSurface.clearPresentation()
            return
        }
        let selectionValue = adapter.cachedAtomicRenderSelection()
        let selection = selectionValue.flatMap {
            EditorCellSelection.resolve($0, index: adapter.tableIndex)
        }
        tableSurface.present(
            presentation, selection: selection,
            endpoints: selectionValue.flatMap(EditorCellSelection.endpointPositions),
            ownerIdentity: "\(editorId):\(adapter.tableResetGeneration)",
            from: textView
        )
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: tableSurface)
        guard !tableSurface.hasSelectionHandle(at: point) else { return false }
        if gestureRecognizer === tableCellLongPressRecognizer {
            return canPresentTableMenu(at: point, touchedView: touch.view)
        }
        if gestureRecognizer === tableCellDoubleTapRecognizer {
            return tableSurface.cellSelectionContains(point)
        }
        guard gestureRecognizer === tableCellTapRecognizer,
              touch.tapCount == 1,
              tableSurface.cellHit(at: point) != nil
        else { return false }
        guard !hasTaskListMarker(at: touch.location(in: self)) else { return false }
        tableCellTapTimestamp = touch.timestamp
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === tableCellTapRecognizer && otherGestureRecognizer === tableCellDoubleTapRecognizer
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === tableCellLongPressRecognizer else { return false }
        return otherGestureRecognizer === tableCellTapRecognizer
            || otherGestureRecognizer === tableCellDoubleTapRecognizer
            || textView.interactions.compactMap { $0 as? UITextInteraction }.contains {
                $0.gesturesForFailureRequirements.contains(otherGestureRecognizer)
            }
    }

    @objc
    private func handleTableCellTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        tapTableCell(at: recognizer.location(in: tableSurface), touchedAt: tableCellTapTimestamp)
    }

    @objc
    private func handleTableCellDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        doubleTapTableCell(at: recognizer.location(in: tableSurface))
    }

    func doubleTapTableCell(at point: CGPoint) {
        tableSurface.dismissCellEditMenu()
        _ = activateTableCell(at: point)
    }

    func tapTableCell(at point: CGPoint, touchedAt timestamp: TimeInterval) {
        let hostPoint = tableSurface.convert(point, to: self)
        if hasTaskListMarker(at: hostPoint) {
            _ = toggleTaskListMarker(at: hostPoint)
            return
        }
        if !tableEditMenuEnabled,
           tableSurface.toggleCellEditMenu(at: point, touchedAt: timestamp) { return }
        tableSurface.dismissCellEditMenu()
        _ = activateTableCell(at: point)
    }

    func canPresentTableMenu(at point: CGPoint, touchedView: UIView?) -> Bool {
        guard tableEditMenuEnabled, !hasPendingCompositionForExternalRefresh,
              let touchedView, touchedView === textView || touchedView.isDescendant(of: textView),
              !tableSurface.hasSelectionHandle(at: point), let hit = tableSurface.cellHit(at: point),
              tableSurface.tableMutationContext(tableID: hit.tableID) != nil else { return false }
        return true
    }

    @objc private func handleTableCellLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        tableSurface.presentCellEditMenu(at: recognizer.location(in: tableSurface))
    }

    @discardableResult
    func activateTableCell(at point: CGPoint) -> Bool {
        guard let hit = tableSurface.cellHit(at: point),
              bindTableCell(tableID: hit.tableID, cellIndex: hit.cellIndex, contentRect: hit.contentRect)
        else { return false }
        let input = tableInputCoordinator.cellInput
        let location = tableSurface.convert(point, to: input)
        return input.selectImageAttachment(at: location) || input.placeCaret(at: location)
    }

    func selectedImageGeometry() -> (docPos: UInt32, rect: CGRect)? {
        guard let geometry = textView.selectedImageGeometry() else { return nil }
        return (
            docPos: geometry.docPos,
            rect: textView.convert(geometry.rect, to: imageResizeOverlayView)
        )
    }

    func setImageResizePreviewActive(_ active: Bool) {
        textView.setImageResizePreviewActive(active)
    }

    func maximumImageWidthForResizeGesture() -> CGFloat {
        textView.maximumRenderableImageWidth()
    }

    func clampedImageSize(_ size: CGSize, maximumWidth: CGFloat? = nil) -> CGSize {
        let aspectRatio = max(size.width / max(size.height, 1), 0.1)
        let maxWidth = max(48, maximumWidth ?? textView.maximumRenderableImageWidth())
        let clampedWidth = min(maxWidth, max(48, size.width))
        let clampedHeight = max(48, clampedWidth / aspectRatio)
        return CGSize(width: clampedWidth, height: clampedHeight)
    }

    func resizeImage(docPos: UInt32, size: CGSize) {
        let clampedSize = clampedImageSize(size)
        let width = max(48, Int(clampedSize.width.rounded()))
        let height = max(48, Int(clampedSize.height.rounded()))
        textView.resizeImageAtDocPos(docPos, width: UInt32(width), height: UInt32(height))
    }

    private func refreshOverlays() {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        defer {
            recordHostedLayoutTrace(
                durationNanos: DispatchTime.now().uptimeNanoseconds - startedAt,
                keyPath: .refreshOverlays
            )
        }
        layoutAtomHostContainers()
        remoteSelectionOverlayView.refresh()
        imageResizeOverlayView.refresh()
    }

    private func refreshOverlaysIfNeeded() {
        guard shouldRefreshOverlays() else { return }
        refreshOverlays()
    }

    private func scheduleRefreshOverlaysIfNeeded() {
        if !shouldRefreshOverlays() {
            if captureHostedLayoutTraceForTesting {
                hostedLayoutTraceCounts.overlayScheduleSkip += 1
            }
            return
        }
        scheduleRefreshOverlays()
    }

    private func scheduleRefreshOverlays() {
        if captureHostedLayoutTraceForTesting {
            hostedLayoutTraceCounts.overlayScheduleRequest += 1
        }
        guard !overlayRefreshScheduled else { return }
        overlayRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.overlayRefreshScheduled = false
            if self.captureHostedLayoutTraceForTesting {
                self.hostedLayoutTraceCounts.overlayScheduleExecute += 1
            }
            self.refreshOverlays()
        }
    }

    private func shouldRefreshOverlays() -> Bool {
        if !atomHostContainers.isEmpty {
            return true
        }
        if !remoteSelections.isEmpty || remoteSelectionOverlayView.hasVisibleDecorations {
            return true
        }
        if imageResizeOverlayView.isOverlayVisible {
            return true
        }
        if textView.selectedImageGeometry() != nil {
            return true
        }
        return false
    }

    private enum HostedLayoutTraceKey {
        case intrinsicContentSize
        case measuredEditorHeight
        case layoutSubviews
        case refreshOverlays
        case onHeightMayChange
    }

    private func recordHostedLayoutTrace(durationNanos: UInt64, keyPath: HostedLayoutTraceKey) {
        guard captureHostedLayoutTraceForTesting else { return }
        switch keyPath {
        case .intrinsicContentSize:
            hostedLayoutTraceNanos.intrinsicContentSize += durationNanos
            hostedLayoutTraceCounts.intrinsicContentSize += 1
        case .measuredEditorHeight:
            hostedLayoutTraceNanos.measuredEditorHeight += durationNanos
            hostedLayoutTraceCounts.measuredEditorHeight += 1
        case .layoutSubviews:
            hostedLayoutTraceNanos.layoutSubviews += durationNanos
            hostedLayoutTraceCounts.layoutSubviews += 1
        case .refreshOverlays:
            hostedLayoutTraceNanos.refreshOverlays += durationNanos
            hostedLayoutTraceCounts.refreshOverlays += 1
        case .onHeightMayChange:
            hostedLayoutTraceNanos.onHeightMayChange += durationNanos
            hostedLayoutTraceCounts.onHeightMayChange += 1
        }
    }

    // MARK: - Cleanup

    deinit {
        NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification,
            object: textView.textStorage)
        textView.imageLoadOwner?.cancelAll()
        if editorId != 0 {
            textView.unbindEditor()
        }
    }
}
