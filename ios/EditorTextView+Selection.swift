import os
import UIKit

class CaretPlacementTapRecognizer: UITapGestureRecognizer {
    private weak var trackedTouch: UITouch?

    // UIKit can publish selection after recognition, before tap actions run.
    var pendingCaretPoint: CGPoint? {
        guard state == .possible || state == .ended,
              let touch = trackedTouch,
              touch.tapCount == 1,
              touch.phase != .moved,
              touch.phase != .cancelled
        else { return nil }
        return touch.location(in: view)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        trackedTouch = touches.count == 1 ? touches.first : nil
        super.touchesBegan(touches, with: event)
    }

    override func reset() {
        trackedTouch = nil
        super.reset()
    }
}

extension EditorTextView: UITextInteractionDelegate {
    func installTextInteractionDelegates() {
        for interaction in interactions.compactMap({ $0 as? UITextInteraction }) where interaction.delegate == nil {
            interaction.delegate = self
        }
    }

    func interactionShouldBegin(_ interaction: UITextInteraction, at point: CGPoint) -> Bool {
        !hasTableOrAtom(at: point)
    }

    func hasTableOrAtom(at point: CGPoint) -> Bool {
        atomAttachmentRange(at: point) != nil || rootTableContains?(point) == true
    }

    @objc
    func handleCaretPlacementTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, selectedRange.length == 0 else { return }
        // UIKit single taps otherwise snap to word boundaries.
        _ = placeCaret(at: recognizer.location(in: self))
    }

    func canPlaceCaret(at point: CGPoint) -> Bool {
        isEditable && isSelectable
            && editorId != 0
            && !hasImageAttachment(at: point)
            && !hasTaskListMarker(at: point)
            && !hasTableOrAtom(at: point)
            && !hasPressableInlineNode(at: point)
    }

    @discardableResult
    func placeCaret(at point: CGPoint) -> Bool {
        guard canPlaceCaret(at: point),
              finishExternalTextCompositionBeforeInteractionIfNeeded(),
              prepareForExternalEditorUpdate(),
              let position = closestPosition(to: point)
        else { return false }
        let caretPosition = autocapitalizationFriendlyEmptyBlockPosition(for: position) ?? position
        let offset = caretOffsetOutsideInlineNode(self.offset(from: beginningOfDocument, to: caretPosition), at: point)
        guard !isAtomBoundaryCaretOffset(offset) else { return false }
        if authoritativeCellSelectionActive {
            let scalar = PositionBridge.utf16OffsetToScalar(offset, in: self)
            guard PositionBridge.isRootTextInputRangeSafe(from: scalar, to: scalar, in: self) else { return false }
            setAuthoritativeCellSelectionActive(false)
            rootTableSelectionInputBlocked = false
        }
        _ = becomeFirstResponder()
        logicalSelectionScalarRange = nil
        logicalSelectionUtf16Range = nil
        selectedRange = NSRange(location: offset, length: 0)
        textViewDidChangeSelection(self)
        return true
    }

    func selectedUtf16Range() -> NSRange? {
        guard let range = selectedTextRange else { return nil }
        let location = offset(from: beginningOfDocument, to: range.start)
        let length = offset(from: range.start, to: range.end)
        guard location >= 0, length >= 0 else { return nil }
        return NSRange(location: location, length: length)
    }

    func selectedAtomAttachment() -> AtomBlockAttachment? {
        guard selectedRange.length == 1, selectedRange.location >= 0,
              selectedRange.location < textStorage.length
        else { return nil }
        return textStorage.attribute(.attachment, at: selectedRange.location, effectiveRange: nil) as? AtomBlockAttachment
    }

    func isAtomBoundaryCaretOffset(_ offset: Int) -> Bool {
        guard offset >= 0, offset <= textStorage.length else { return false }
        if offset < textStorage.length,
           textStorage.attribute(.attachment, at: offset, effectiveRange: nil) is AtomBlockAttachment {
            return true
        }
        return offset > 0
            && textStorage.attribute(.attachment, at: offset - 1, effectiveRange: nil)
            is AtomBlockAttachment
    }

    func isCollapsedAtomBoundary(_ range: NSRange?) -> Bool {
        guard let range, range.length == 0 else { return false }
        return isAtomBoundaryCaretOffset(range.location)
    }

    @discardableResult
    private func restoreSelectionFromAtomBoundaryIfNeeded() -> Bool {
        guard isCollapsedAtomBoundary(selectedUtf16Range()) else { return false }
        logicalSelectionScalarRange = nil
        logicalSelectionUtf16Range = nil
        if let authorized = lastAuthorizedSelectedUtf16Range,
           NSMaxRange(authorized) <= textStorage.length,
           !isCollapsedAtomBoundary(authorized) {
            performTransientTextMutation {
                selectedRange = authorized
                noteSelectionDidChange()
            }
        }
        refreshNativeSelectionChromeVisibility()
        onSelectionOrContentMayChange?()
        return true
    }

    func noteSelectionDidChange() {
        selectionRevision &+= 1
    }

    func recordAuthorizedSelectionIfPossible() {
        guard editorId != 0 else {
            lastAuthorizedSelectedUtf16Range = nil
            lastAuthorizedSelectionIsBackward = false
            return
        }
        let currentText = textStorage.string
        guard currentText.utf16.count == lastAuthorizedTextStorage.length,
              textStorageMatchesAuthorizedText()
        else {
            return
        }
        lastAuthorizedSelectedUtf16Range = selectedUtf16Range()
        lastAuthorizedSelectionIsBackward = currentLogicalScalarSelection().map {
            $0.anchor > $0.head
        } ?? false
    }

    func scalarRange(forUtf16Range range: NSRange) -> (from: UInt32, to: UInt32)? {
        let start = PositionBridge.utf16OffsetToScalar(range.location, in: self)
        let end = PositionBridge.utf16OffsetToScalar(NSMaxRange(range), in: self)
        return inputScalarRange(fromLocal: start, toLocal: end)
    }

    func scalarRange(
        forUtf16Range range: NSRange,
        in storage: NSAttributedString,
        rootTablePositionMap: RootTablePositionMap? = nil
    ) -> (from: UInt32, to: UInt32)? {
        let start = PositionBridge.utf16OffsetToScalar(range.location, in: storage)
        let end = PositionBridge.utf16OffsetToScalar(NSMaxRange(range), in: storage)
        if let rootTablePositionMap {
            let from = rootTablePositionMap.globalBoundary(local: start)
            let to = rootTablePositionMap.globalBoundary(local: end)
            guard !rootTableSelectionInputBlocked,
                  rootTablePositionMap.isRangeRepresentable(from: from, to: to),
                  rootTablePositionMap.isInputRangeSafe(from: from, to: to)
            else { return nil }
            return (from, to)
        }
        return inputScalarRange(fromLocal: start, toLocal: end)
    }

    /// UITextViewDelegate hook for user-driven selection updates.
    ///
    /// Using the delegate callback is more reliable than observing
    /// `selectedTextRange` directly because UIKit can adjust selection
    /// internally during tap handling and word-boundary resolution.
    func textViewDidChangeSelection(_ textView: UITextView) {
        guard textView === self else { return }
        ensureInternalTextViewDelegate()
        refreshInlineNodeSelectionHighlight()
        guard !authoritativeCellSelectionActive else { return }
        if !isApplyingRustState,
           !isComposing,
           externalTextComposition == nil,
           !nativeTextMutationCommitScheduled,
           pendingNativeTextMutation == nil,
           selectedRange.length == 0,
           let point = caretPlacementTapRecognizer.pendingCaretPoint,
           let position = closestPosition(to: point) {
            // Match empty-block normalization so synchronous callbacks cannot alternate offsets.
            let caretPosition = autocapitalizationFriendlyEmptyBlockPosition(for: position) ?? position
            let offset = caretOffsetOutsideInlineNode(self.offset(from: beginningOfDocument, to: caretPosition), at: point)
            if selectedRange.location != offset, !isAtomBoundaryCaretOffset(offset) {
                // Correct UIKit's word snap before publishing or drawing the selection.
                selectedRange = NSRange(location: offset, length: 0)
            }
        }
        noteSelectionDidChange()
        if externalTextComposition != nil {
            guard !isApplyingRustState else { return }
            let interactionSelection = selectedRange
            guard finishExternalTextCompositionBeforeInteractionIfNeeded() else { return }
            if interactionSelection.location != NSNotFound,
               interactionSelection.location >= 0,
               interactionSelection.length >= 0,
               interactionSelection.location + interactionSelection.length <= textStorage.length {
                logicalSelectionScalarRange = nil
                logicalSelectionUtf16Range = nil
                performTransientTextMutation {
                    selectedRange = interactionSelection
                    noteSelectionDidChange()
                }
            }
        }
        guard !isApplyingRustState,
              !isComposing,
              !nativeTextMutationCommitScheduled,
              pendingNativeTextMutation == nil
        else {
            return
        }
        moveSelectionOutOfInlineNodes()
        if restoreSelectionFromAtomBoundaryIfNeeded() {
            return
        }
        if normalizeSelectionForEmptyBlockAutocapitalizationIfNeeded() {
            return
        }
        if rootTableSelectionInputBlocked {
            guard selectedRange != lastAuthorizedSelectedUtf16Range,
                  let range = selectedTextRange
            else { return }
            let scalars = PositionBridge.textRangeToScalarRange(range, in: self)
            guard PositionBridge.isScalarRangeRepresentable(
                from: scalars.from,
                to: scalars.to,
                in: self
            ), PositionBridge.isRootTextInputRangeSafe(
                from: scalars.from,
                to: scalars.to,
                in: self
            ) else { return }
            rootTableSelectionInputBlocked = false
            logicalSelectionScalarRange = nil
            logicalSelectionUtf16Range = nil
        }
        let movedAfterInputRule = selectedRange != lastAuthorizedSelectedUtf16Range
            && EditorV2Registry.adapter(forLegacyId: editorId)?.hasPendingInputRule == true
            && hasAuthorizedNativeInputOwner()
        recordAuthorizedSelectionIfPossible()
        refreshNativeSelectionChromeVisibility()
        onSelectionOrContentMayChange?()
        if movedAfterInputRule {
            // Coalescing a move away and back would keep the rule reversible.
            syncSelectionImmediately()
        } else {
            scheduleSelectionSync()
        }
    }

    func textView(
        _ textView: UITextView,
        shouldInteractWith URL: URL,
        in characterRange: NSRange,
        interaction: UITextItemInteraction
    ) -> Bool {
        return false
    }

    func textView(
        _ textView: UITextView,
        shouldInteractWith textAttachment: NSTextAttachment,
        in characterRange: NSRange,
        interaction: UITextItemInteraction
    ) -> Bool {
        guard textView === self,
              characterRange.location >= 0,
              characterRange.location < textStorage.length
        else {
            return false
        }

        let attrs = textStorage.attributes(at: characterRange.location, effectiveRange: nil)
        guard (attrs[RenderBridgeAttributes.voidNodeType] as? String) == "image",
              let start = position(from: beginningOfDocument, offset: characterRange.location),
              let end = position(from: start, offset: characterRange.length)
        else {
            return false
        }

        selectedTextRange = textRange(from: start, to: end)
        noteSelectionDidChange()
        refreshNativeSelectionChromeVisibility()
        onSelectionOrContentMayChange?()
        scheduleSelectionSync()
        return false
    }

    func refreshTypingAttributesForSelection() {
        guard let range = selectedTextRange else {
            typingAttributes = defaultTypingAttributes()
            return
        }

        if textStorage.length == 0 {
            typingAttributes = defaultTypingAttributes()
            return
        }

        let startOffset = offset(from: beginningOfDocument, to: range.start)
        let attributeIndex: Int
        if startOffset < textStorage.length {
            attributeIndex = max(0, startOffset)
        } else {
            attributeIndex = textStorage.length - 1
        }

        var attrs = textStorage.attributes(at: attributeIndex, effectiveRange: nil)
        if editorLayoutManager.holdsInlineNodeEdges { RenderBridge.removeInlineNode(from: &attrs) }
        attrs[.font] = attrs[.font] ?? resolvedDefaultFont()
        attrs[.foregroundColor] = attrs[.foregroundColor] ?? resolvedDefaultTextColor()
        typingAttributes = attrs
    }

    private func setNativeSelectionChromeHidden(_ hidden: Bool) {
        guard hidesNativeSelectionChrome != hidden else { return }
        hidesNativeSelectionChrome = hidden
        super.tintColor = hidden ? .clear : visibleSelectionTintColor
    }

    func refreshInlineNodeSelectionHighlight() {
        editorLayoutManager.highlightInlineNodeSelection(isFirstResponder ? selectedRange : nil, tintColor: tintColor)
    }

    func refreshSelectionHighlightAfterViewportChange() {
        guard selectionHighlightViewport != bounds else { return }
        selectionHighlightViewport = bounds
        guard #available(iOS 17.0, *),
              isScrollEnabled, !hidesNativeSelectionChrome,
              let selectedLines = visibleSelectedLineCenters(),
              let display = interactions.lazy.compactMap({ $0 as? UITextSelectionDisplayInteraction }).first,
              display.isActivated
        else { return }
        let highlight = display.highlightView.selectionRects.reduce(CGRect.null) { $0.union($1.rect) }
        if selectedLines.lowerBound < highlight.minY || selectedLines.upperBound > highlight.maxY {
            display.setNeedsSelectionUpdate()
            display.layoutManagedSubviews()
        }
    }

    private func visibleSelectedLineCenters() -> ClosedRange<CGFloat>? {
        guard selectedRange.length > 0 else { return nil }
        let visibleGlyphs = layoutManager.glyphRange(
            forBoundingRect: bounds.offsetBy(dx: -textContainerInset.left, dy: -textContainerInset.top),
            in: textContainer
        )
        let visibleCharacters = layoutManager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        let selectedCharacters = NSIntersectionRange(visibleCharacters, selectedRange)
        guard selectedCharacters.length > 0 else { return nil }
        let selectedGlyphs = layoutManager.glyphRange(forCharacterRange: selectedCharacters, actualCharacterRange: nil)
        guard selectedGlyphs.length > 0 else { return nil }
        let firstLine = layoutManager.lineFragmentUsedRect(forGlyphAt: selectedGlyphs.location, effectiveRange: nil)
        let lastLine = layoutManager.lineFragmentUsedRect(forGlyphAt: NSMaxRange(selectedGlyphs) - 1, effectiveRange: nil)
        let firstCenter = firstLine.midY + textContainerInset.top
        return firstCenter...max(firstCenter, lastLine.midY + textContainerInset.top)
    }

    func refreshNativeSelectionChromeVisibility() {
        let hidden = authoritativeCellSelectionActive || selectedImageSelectionState() != nil
        if !hidden, tintColor.cgColor.alpha > 0 {
            visibleSelectionTintColor = tintColor
        }
        setNativeSelectionChromeHidden(hidden)
    }

    private func showNativeSelectionChromeIfNeeded() {
        if tintColor.cgColor.alpha > 0 {
            visibleSelectionTintColor = tintColor
        }
        setNativeSelectionChromeHidden(false)
    }

    func refreshSelectionVisualState() {
        _ = normalizeSelectionForEmptyBlockAutocapitalizationIfNeeded()
        refreshNativeSelectionChromeVisibility()
        refreshTypingAttributesForSelection()
        onSelectionOrContentMayChange?()
    }

    func scheduleSelectionSync() {
        pendingSelectionSyncGeneration &+= 1
        let generation = pendingSelectionSyncGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.pendingSelectionSyncGeneration == generation else { return }
            self.syncSelectionToRustAndNotifyDelegate()
        }
    }

    func syncSelectionImmediately() {
        pendingSelectionSyncGeneration &+= 1
        syncSelectionToRustAndNotifyDelegate()
    }

    private func syncSelectionToRustAndNotifyDelegate() {
        guard !isApplyingRustState,
              !isComposing,
              !nativeTextMutationCommitScheduled,
              pendingNativeTextMutation == nil,
              editorId != 0
        else {
            return
        }
        guard let selection = currentLogicalScalarSelection() else { return }

        let anchor = selection.anchor
        let head = selection.head
        let sync: EditorV2SelectionSync?
        if let snapshot = EditorV2Registry.adapter(forLegacyId: editorId)?.cachedAtomicRenderSelection(),
           let node = resolvedNodeSelection(snapshot), node.range == selectedRange {
            sync = EditorV2Shadow.setNodeSelection(id: editorId, docPos: node.docPos)
        } else if let image = selectedImageSelectionState() {
            sync = EditorV2Shadow.setNodeSelection(id: editorId, docPos: image.docPos)
        } else if let atom = selectedAtomAttachment() {
            sync = EditorV2Shadow.setNodeSelection(id: editorId, docPos: atom.docPos)
        } else {
            sync = EditorV2Shadow.setSelectionScalar(
                id: editorId,
                scalarAnchor: anchor,
                scalarHead: head
            )
        }
        guard let sync else { return }
        Self.selectionLog.debug(
            "[textViewDidChangeSelection] scalar=\(anchor)-\(head) doc=\(sync.docAnchor)-\(sync.docHead) textState=\(self.textSnapshotSummary(), privacy: .public)"
        )
        if let refreshed = sync.refreshedUpdateJSON {
            applyUpdateJSON(refreshed, notifyDelegate: false)
        }
        recordAuthorizedSelectionIfPossible()
        refreshTypingAttributesForSelection()
        editorDelegate?.editorTextView(
            self,
            selectionDidChange: sync.docAnchor,
            head: sync.docHead
        )
        onAuthoritativeTextSelectionSynced?()
    }

    func setRootTableSelectionRepresentable(_ representable: Bool) {
        guard tableCellPositionMap == nil else { return }
        rootTableSelectionInputBlocked = !representable
        if !representable {
            logicalSelectionScalarRange = nil
            logicalSelectionUtf16Range = nil
        }
    }

    func setAuthoritativeCellSelectionActive(_ active: Bool) {
        guard authoritativeCellSelectionActive != active else { return }
        authoritativeCellSelectionActive = active
        if active {
            pendingSelectionSyncGeneration &+= 1
            resetPendingNativeTextMutationState()
            logicalSelectionScalarRange = nil
            logicalSelectionUtf16Range = nil
        }
        refreshNativeSelectionChromeVisibility()
    }

    func currentLogicalScalarSelection() -> (anchor: UInt32, head: UInt32)? {
        guard !rootTableSelectionInputBlocked else { return nil }
        guard let range = selectedTextRange else { return nil }
        let scalarRange = PositionBridge.textRangeToScalarRange(range, in: self)
        if tableCellPositionMap != nil {
            guard let mapped = inputScalarRange(
                fromLocal: scalarRange.from,
                toLocal: scalarRange.to
            ) else { return nil }
            if let logicalSelectionScalarRange,
               min(logicalSelectionScalarRange.anchor, logicalSelectionScalarRange.head) == mapped.from,
               max(logicalSelectionScalarRange.anchor, logicalSelectionScalarRange.head) == mapped.to {
                return logicalSelectionScalarRange
            }
            logicalSelectionScalarRange = nil
            logicalSelectionUtf16Range = nil
            return (anchor: mapped.from, head: mapped.to)
        }
        guard PositionBridge.isScalarRangeRepresentable(
            from: scalarRange.from,
            to: scalarRange.to,
            in: self
        ), PositionBridge.isRootTextInputRangeSafe(
            from: scalarRange.from,
            to: scalarRange.to,
            in: self
        ) else { return nil }
        if let logicalSelectionScalarRange,
           min(logicalSelectionScalarRange.anchor, logicalSelectionScalarRange.head) == scalarRange.from,
           max(logicalSelectionScalarRange.anchor, logicalSelectionScalarRange.head) == scalarRange.to {
            return logicalSelectionScalarRange
        }
        // A lone empty block parks the caret ahead of the placeholder so UIKit
        // offers autocapitalization, which makes the UIKit caret disagree with
        // the engine scalar by exactly the placeholder. Matching the range that
        // nudge produced keeps the engine authoritative.
        //
        // Confined to that block: a matching UTF-16 range is not evidence a
        // scalar is current. Wrapping a line in a list shifts every scalar
        // while leaving UTF-16 offsets untouched, so a stale pre-wrap caret
        // would match here and place the next character inside the word.
        if let logicalSelectionScalarRange,
           let logicalSelectionUtf16Range,
           logicalSelectionUtf16Range == selectedRange,
           isLoneEmptyPlaceholderBlock {
            return logicalSelectionScalarRange
        }
        logicalSelectionScalarRange = nil
        logicalSelectionUtf16Range = nil
        return (anchor: scalarRange.from, head: scalarRange.to)
    }

    func currentScalarSelection() -> (anchor: UInt32, head: UInt32)? {
        currentLogicalScalarSelection()
    }

    func isAuthorizedForTableCellInput(forScalarRange range: (from: UInt32, to: UInt32)? = nil) -> Bool {
        guard hasAuthorizedNativeInputOwner() else { return false }
        guard tableCellPositionMap == nil else { return true }
        guard let scalarRange = range ?? selectedTextRange.map({ PositionBridge.textRangeToScalarRange($0, in: self) })
        else { return true }
        return PositionBridge.isRootTextInputRangeSafe(
            from: min(scalarRange.from, scalarRange.to),
            to: max(scalarRange.from, scalarRange.to),
            in: self
        )
    }

    func hasAuthorizedNativeInputOwner() -> Bool {
        guard !authoritativeCellSelectionActive else { return false }
        guard let map = tableCellPositionMap else {
            guard !rootTableSelectionInputBlocked else { return false }
            if editorId != 0 {
                guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
                      hasAuthorizedRootNativeOwner(adapter) else { return false }
            }
            return true
        }
        guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              adapter.baseDocumentRevision == map.binding.documentRevision,
              adapter.positionEpoch == map.binding.positionEpoch
        else {
            return false
        }
        return tableCellInputAuthority?() ?? ownsNativeBinding(adapter)
    }

    func hasAuthorizedRootNativeOwner(_ adapter: EditorV2Adapter) -> Bool {
        rootTableNativeOwnerAuthority?(adapter) ?? ownsNativeBinding(adapter)
    }

    func isAuthorizedForHistoryCommand() -> Bool {
        guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId) else { return false }
        return tableCellInputAuthority?() ?? hasAuthorizedRootNativeOwner(adapter)
    }

    func inputScalar(atLocalScalar localScalar: UInt32) -> UInt32? {
        guard let map = tableCellPositionMap else {
            return !rootTableSelectionInputBlocked
                && PositionBridge.isScalarPositionRepresentable(localScalar, in: self)
                && PositionBridge.isRootTextInputRangeSafe(from: localScalar, to: localScalar, in: self)
                ? localScalar : nil
        }
        guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              isAuthorizedForTableCellInput(),
              adapter.baseDocumentRevision == map.binding.documentRevision,
              adapter.positionEpoch == map.binding.positionEpoch
        else { return nil }
        return map.globalScalar(
            forLocalScalar: localScalar,
            currentRevision: adapter.baseDocumentRevision,
            currentEpoch: adapter.positionEpoch
        )
    }

    func inputScalarRange(fromLocal: UInt32, toLocal: UInt32) -> (from: UInt32, to: UInt32)? {
        guard fromLocal <= toLocal else { return nil }
        guard let map = tableCellPositionMap else {
            guard !rootTableSelectionInputBlocked,
                  PositionBridge.isScalarRangeRepresentable(from: fromLocal, to: toLocal, in: self),
                  PositionBridge.isRootTextInputRangeSafe(from: fromLocal, to: toLocal, in: self)
            else { return nil }
            return (fromLocal, toLocal)
        }
        guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
              isAuthorizedForTableCellInput(),
              adapter.baseDocumentRevision == map.binding.documentRevision,
              adapter.positionEpoch == map.binding.positionEpoch
        else { return nil }
        return map.globalScalarRange(fromLocalScalar: fromLocal, toLocalScalar: toLocal)
    }

    private struct ResolvedNodeSelection {
        let docPos: UInt32
        let scalar: UInt32
        let range: NSRange
    }

    private func resolvedNodeSelection(_ selection: [String: Any]) -> ResolvedNodeSelection? {
        guard selection["type"] as? String == "node",
              let pos = v2ExactUInt32(selection["pos"] as? NSNumber) else { return nil }
        let startScalar: UInt32
        if let value = selection["posScalar"] {
            guard let scalar = v2ExactUInt32(value as? NSNumber) else { return nil }
            startScalar = scalar
        } else {
            startScalar = EditorV2Shadow.docToScalar(id: editorId, docPos: pos)
        }
        var scalarSelection = selection
        scalarSelection["posScalar"] = startScalar
        guard let bounds = EditorNodeSelection.scalarRange(scalarSelection) else { return nil }
        func localScalar(_ scalar: UInt32) -> UInt32? {
            guard let map = tableCellPositionMap else { return scalar }
            guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
                  adapter.baseDocumentRevision == map.binding.documentRevision,
                  adapter.positionEpoch == map.binding.positionEpoch else { return nil }
            return map.localScalar(forGlobalScalar: scalar, currentRevision: adapter.baseDocumentRevision, currentEpoch: adapter.positionEpoch)
        }
        guard let localStart = localScalar(bounds.start), let localEnd = localScalar(bounds.end) else { return nil }
        let start = PositionBridge.scalarToUtf16Offset(localStart, in: self)
        let length = max(0, PositionBridge.scalarToUtf16Offset(localEnd, in: self) - start)
        return ResolvedNodeSelection(docPos: pos, scalar: startScalar, range: NSRange(location: start, length: length))
    }

    /// Apply a selection from a parsed JSON selection object.
    ///
    /// The selection JSON matches the format from `serialize_editor_update`:
    /// ```json
    /// {"type": "text", "anchor": 5, "head": 5}
    /// {"type": "node", "pos": 10}
    /// {"type": "all"}
    /// ```
    func applySelectionFromJSON(_ selection: [String: Any]) -> SelectionApplyTrace {
        guard let type = selection["type"] as? String else {
            return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
        }

        let totalStartedAt = DispatchTime.now().uptimeNanoseconds
        isApplyingRustState = true
        delegate = nil
        defer {
            ensureInternalTextViewDelegate()
            isApplyingRustState = false
        }

        switch type {
        case "text":
            let resolveStartedAt = DispatchTime.now().uptimeNanoseconds
            guard let anchor = v2ExactUInt32(selection["anchor"] as? NSNumber),
                  let head = v2ExactUInt32(selection["head"] as? NSNumber)
            else {
                return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
            }
            // anchor/head from Rust are document positions; convert to scalar offsets first.
            let anchorScalar: UInt32
            if let rawAnchorScalar = selection["anchorScalar"] {
                guard let exactAnchorScalar = v2ExactUInt32(rawAnchorScalar as? NSNumber) else {
                    return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
                }
                anchorScalar = exactAnchorScalar
            } else {
                anchorScalar = EditorV2Shadow.docToScalar(id: editorId, docPos: anchor)
            }
            let headScalar: UInt32
            if let rawHeadScalar = selection["headScalar"] {
                guard let exactHeadScalar = v2ExactUInt32(rawHeadScalar as? NSNumber) else {
                    return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
                }
                headScalar = exactHeadScalar
            } else {
                headScalar = EditorV2Shadow.docToScalar(id: editorId, docPos: head)
            }
            let localAnchor: UInt32
            let localHead: UInt32
            if let map = tableCellPositionMap {
                guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId),
                      adapter.baseDocumentRevision == map.binding.documentRevision,
                      adapter.positionEpoch == map.binding.positionEpoch,
                      let resolvedAnchor = map.localScalar(forGlobalScalar: anchorScalar, currentRevision: adapter.baseDocumentRevision, currentEpoch: adapter.positionEpoch),
                      let resolvedHead = map.localScalar(forGlobalScalar: headScalar, currentRevision: adapter.baseDocumentRevision, currentEpoch: adapter.positionEpoch)
                else {
                    return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
                }
                localAnchor = resolvedAnchor
                localHead = resolvedHead
            } else {
                localAnchor = anchorScalar
                localHead = headScalar
            }
            let startUtf16 = PositionBridge.scalarToUtf16Offset(min(localAnchor, localHead), in: self)
            let endUtf16 = PositionBridge.scalarToUtf16Offset(max(localAnchor, localHead), in: self)
            let resolveNanos = DispatchTime.now().uptimeNanoseconds - resolveStartedAt

            let assignmentStartedAt = DispatchTime.now().uptimeNanoseconds
            var positionNanos: UInt64 = 0
            logicalSelectionScalarRange = (anchor: anchorScalar, head: headScalar)
            if anchorScalar == headScalar {
                let positionStartedAt = DispatchTime.now().uptimeNanoseconds
                let endPos = position(from: beginningOfDocument, offset: endUtf16) ?? endOfDocument
                let adjustedPosition = autocapitalizationFriendlyEmptyBlockPosition(for: endPos)
                positionNanos = DispatchTime.now().uptimeNanoseconds - positionStartedAt
                if let adjustedPosition {
                    let adjustedOffset = offset(from: beginningOfDocument, to: adjustedPosition)
                    let adjustedRange = NSRange(location: adjustedOffset, length: 0)
                    if selectedRange != adjustedRange {
                        selectedRange = adjustedRange
                        noteSelectionDidChange()
                    }
                } else {
                    let targetRange = NSRange(location: endUtf16, length: 0)
                    if selectedRange != targetRange {
                        selectedRange = targetRange
                        noteSelectionDidChange()
                    }
                }
            } else {
                let targetRange = NSRange(location: startUtf16, length: endUtf16 - startUtf16)
                if selectedRange != targetRange {
                    selectedRange = targetRange
                    noteSelectionDidChange()
                }
            }
            logicalSelectionUtf16Range = selectedRange
            let assignmentNanos = DispatchTime.now().uptimeNanoseconds - assignmentStartedAt
            let chromeStartedAt = DispatchTime.now().uptimeNanoseconds
            showNativeSelectionChromeIfNeeded()
            let chromeNanos = DispatchTime.now().uptimeNanoseconds - chromeStartedAt
            Self.selectionLog.debug(
                "[applySelectionFromJSON.text] doc=\(anchor)-\(head) scalar=\(anchorScalar)-\(headScalar) final=\(self.selectionSummary(), privacy: .public)"
            )
            return SelectionApplyTrace(
                totalNanos: DispatchTime.now().uptimeNanoseconds - totalStartedAt,
                resolveNanos: resolveNanos,
                assignmentNanos: assignmentNanos,
                chromeNanos: chromeNanos,
                positionNanos: positionNanos
            )

        case "node":
            let resolveStartedAt = DispatchTime.now().uptimeNanoseconds
            guard let node = resolvedNodeSelection(selection) else {
                return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
            }
            let pos = node.docPos
            let posScalar = node.scalar
            let targetRange = node.range
            let resolveNanos = DispatchTime.now().uptimeNanoseconds - resolveStartedAt
            let assignmentStartedAt = DispatchTime.now().uptimeNanoseconds
            logicalSelectionScalarRange = nil
            logicalSelectionUtf16Range = nil
            if selectedRange != targetRange {
                selectedRange = targetRange
                noteSelectionDidChange()
            }
            let assignmentNanos = DispatchTime.now().uptimeNanoseconds - assignmentStartedAt
            let chromeStartedAt = DispatchTime.now().uptimeNanoseconds
            refreshNativeSelectionChromeVisibility()
            let chromeNanos = DispatchTime.now().uptimeNanoseconds - chromeStartedAt
            Self.selectionLog.debug(
                "[applySelectionFromJSON.node] doc=\(pos) scalar=\(posScalar) final=\(self.selectionSummary(), privacy: .public)"
            )
            return SelectionApplyTrace(
                totalNanos: DispatchTime.now().uptimeNanoseconds - totalStartedAt,
                resolveNanos: resolveNanos,
                assignmentNanos: assignmentNanos,
                chromeNanos: chromeNanos
            )

        case "all":
            guard tableCellPositionMap == nil else {
                return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
            }
            let assignmentStartedAt = DispatchTime.now().uptimeNanoseconds
            logicalSelectionScalarRange = nil
            logicalSelectionUtf16Range = nil
            selectedTextRange = textRange(from: beginningOfDocument, to: endOfDocument)
            noteSelectionDidChange()
            let assignmentNanos = DispatchTime.now().uptimeNanoseconds - assignmentStartedAt
            let chromeStartedAt = DispatchTime.now().uptimeNanoseconds
            showNativeSelectionChromeIfNeeded()
            let chromeNanos = DispatchTime.now().uptimeNanoseconds - chromeStartedAt
            Self.selectionLog.debug(
                "[applySelectionFromJSON.all] final=\(self.selectionSummary(), privacy: .public)"
            )
            return SelectionApplyTrace(
                totalNanos: DispatchTime.now().uptimeNanoseconds - totalStartedAt,
                resolveNanos: 0,
                assignmentNanos: assignmentNanos,
                chromeNanos: chromeNanos
            )

        default:
            return SelectionApplyTrace(totalNanos: 0, resolveNanos: 0, assignmentNanos: 0, chromeNanos: 0)
        }
    }

    private func autocapitalizationFriendlyEmptyBlockPosition(
        for position: UITextPosition
    ) -> UITextPosition? {
        guard isLoneEmptyPlaceholderBlock else { return nil }

        let utf16Offset = offset(from: beginningOfDocument, to: position)
        guard utf16Offset == textStorage.length else { return nil }
        return beginningOfDocument
    }

}
