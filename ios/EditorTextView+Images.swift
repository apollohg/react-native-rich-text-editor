import os
import UIKit

extension EditorTextView {
    @objc
    func handleImageAttachmentDidLoad(_ notification: Notification) {
        guard let attachment = notification.object as? NSTextAttachment else { return }
        guard textStorage.length > 0 else { return }
        var ownsAttachment = false
        textStorage.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: textStorage.length),
            options: [.longestEffectiveRangeNotRequired]
        ) { value, _, stop in
            guard let candidate = value as? NSTextAttachment,
                  candidate === attachment
            else {
                return
            }
            ownsAttachment = true
            stop.pointee = true
        }
        guard ownsAttachment else { return }

        textStorage.beginEditing()
        textStorage.edited(.editedAttributes, range: NSRange(location: 0, length: textStorage.length), changeInLength: 0)
        textStorage.endEditing()
        invalidateAutoGrowHeightMeasurement()
        setNeedsLayout()
        invalidateIntrinsicContentSize()
        onSelectionOrContentMayChange?()
    }

    @objc
    func handleImageSelectionTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, gesture.numberOfTouches == 1 else { return }
        let location = gesture.location(in: self)
        guard let range = imageAttachmentRange(at: location) else { return }
        scheduleDeferredImageSelection(for: range)
        _ = selectCharacterRange(range)
    }

    @discardableResult
    func selectImageAttachmentIfNeeded(at location: CGPoint) -> Bool {
        guard let range = imageAttachmentRange(at: location) else { return false }
        scheduleDeferredImageSelection(for: range)
        return selectCharacterRange(range)
    }

    @discardableResult
    func selectImageAttachment(at location: CGPoint) -> Bool {
        selectImageAttachmentIfNeeded(at: location)
    }

    func hasImageAttachment(at location: CGPoint) -> Bool {
        imageAttachmentRange(at: location) != nil
    }

    func hasTaskListMarker(at location: CGPoint) -> Bool {
        taskListMarkerParagraphStart(at: location) != nil
    }

    @discardableResult
    func toggleTaskListMarker(at location: CGPoint) -> Bool {
        guard editorId != 0 else { return false }
        guard finishExternalTextCompositionBeforeInteractionIfNeeded() else { return false }
        guard prepareForExternalEditorUpdate() else { return false }
        guard let paragraphStart = taskListMarkerParagraphStart(at: location) else {
            return false
        }

        let localScalar = PositionBridge.utf16OffsetToScalar(paragraphStart, in: self)
        guard let scalar = inputScalar(atLocalScalar: localScalar) else { return false }
        performInterceptedInput {
            toggleTaskItemCheckedAtScalarInRust(scalar)
        }
        return true
    }

    @discardableResult
    func selectCharacterRange(_ range: NSRange) -> Bool {
        guard finishExternalTextCompositionBeforeInteractionIfNeeded() else { return false }
        guard isSelectable,
              let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end)
        else {
            return false
        }

        _ = becomeFirstResponder()
        selectedTextRange = textRange
        noteSelectionDidChange()
        refreshNativeSelectionChromeVisibility()
        onSelectionOrContentMayChange?()
        scheduleSelectionSync()
        return true
    }

    private func scheduleDeferredImageSelection(for range: NSRange) {
        guard range.location < textStorage.length,
              let attachment = textStorage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment else { return }
        pendingDeferredImageSelectionRange = range
        pendingDeferredImageSelectionGeneration &+= 1
        let generation = pendingDeferredImageSelectionGeneration
        DispatchQueue.main.async { [weak self, weak attachment] in
            guard let attachment else { return }
            self?.applyDeferredImageSelectionIfNeeded(generation: generation, attachment: attachment)
        }
    }

    private func applyDeferredImageSelectionIfNeeded(generation: UInt64, attachment: NSTextAttachment) {
        guard pendingDeferredImageSelectionGeneration == generation,
              let pendingRange = pendingDeferredImageSelectionRange
        else {
            return
        }
        pendingDeferredImageSelectionRange = nil
        guard selectedUtf16Range() != pendingRange,
              NSMaxRange(pendingRange) <= textStorage.length,
              textStorage.attribute(.attachment, at: pendingRange.location, effectiveRange: nil) as? NSTextAttachment === attachment else { return }
        _ = selectCharacterRange(pendingRange)
    }

    func installExclusiveTapDependencies() {
        let exclusiveRecognizers = [imageSelectionTapRecognizer, inlineNodePressRecognizer, inlineNodeSelectionTapRecognizer]
        for view in gestureDependencyViews(startingAt: self) {
            guard let recognizers = view.gestureRecognizers else { continue }
            for recognizer in recognizers {
                guard let tapRecognizer = recognizer as? UITapGestureRecognizer,
                      !exclusiveRecognizers.contains(tapRecognizer)
                else {
                    continue
                }
                exclusiveRecognizers.forEach(tapRecognizer.require(toFail:))
            }
        }
    }

    private func gestureDependencyViews(startingAt rootView: UIView) -> [UIView] {
        var views: [UIView] = [rootView]
        for subview in rootView.subviews {
            views.append(contentsOf: gestureDependencyViews(startingAt: subview))
        }
        return views
    }

    func imageAttachmentRange(at location: CGPoint) -> NSRange? {
        guard allowImageResizing else { return nil }
        guard textStorage.length > 0 else { return nil }

        let fullRange = NSRange(location: 0, length: textStorage.length)
        var resolvedRange: NSRange?

        textStorage.enumerateAttribute(
            .attachment,
            in: fullRange,
            options: [.longestEffectiveRangeNotRequired]
        ) { value, range, stop in
            guard value is NSTextAttachment, range.length > 0 else { return }

            let attrs = textStorage.attributes(at: range.location, effectiveRange: nil)
            guard (attrs[RenderBridgeAttributes.voidNodeType] as? String) == "image" else { return }

            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: range,
                actualCharacterRange: nil
            )
            guard glyphRange.length > 0 else { return }

            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textContainerInset.left
            rect.origin.y += textContainerInset.top

            if rect.insetBy(dx: -8, dy: -8).contains(location) {
                resolvedRange = range
                stop.pointee = true
            }
        }

        return resolvedRange
    }

    func atomAttachmentRange(at location: CGPoint) -> NSRange? {
        guard textStorage.length > 0 else { return nil }
        var resolvedRange: NSRange?
        textStorage.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: textStorage.length),
            options: [.longestEffectiveRangeNotRequired]
        ) { value, range, stop in
            guard value is AtomBlockAttachment, range.length > 0 else { return }
            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: range,
                actualCharacterRange: nil
            )
            guard glyphRange.length > 0 else { return }
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textContainerInset.left
            rect.origin.y += textContainerInset.top
            if rect.contains(location) {
                resolvedRange = range
                stop.pointee = true
            }
        }
        return resolvedRange
    }

    func taskListMarkerParagraphStart(at location: CGPoint) -> Int? {
        guard let layoutManager = layoutManager as? EditorLayoutManager else { return nil }
        // Incoming points already include the scroll view's bounds origin.
        let origin = CGPoint(
            x: textContainerInset.left,
            y: textContainerInset.top
        )
        return layoutManager.taskListMarkerParagraphStart(
            at: location,
            in: textStorage,
            textContainerOrigin: origin
        )
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === caretPlacementTapRecognizer {
            if let input = self as? TableCellInputTextView,
               input.selectionHandleRole(at: touch.location(in: self)) != nil { return false }
            return !isDecelerating && touch.tapCount == 1 && canPlaceCaret(at: touch.location(in: self))
        }
        if gestureRecognizer === inlineNodePressRecognizer {
            let point = touch.location(in: self)
            return touch.tapCount == 1 && (hasPressableInlineNode(at: point) || hasPressableTableCellInlineNode(at: point))
        }
        if gestureRecognizer === inlineNodeSelectionTapRecognizer {
            return isSelectable && hasPressableInlineNode(at: touch.location(in: self))
        }
        if gestureRecognizer === inlineNodeSelectionPressRecognizer {
            return isSelectable && inlineNode(at: touch.location(in: self)) != nil
        }
        guard gestureRecognizer === imageSelectionTapRecognizer,
              touch.tapCount == 1
        else {
            return true
        }

        return imageAttachmentRange(at: touch.location(in: self)) != nil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        let inlineNodeTaps: [UIGestureRecognizer] = [inlineNodePressRecognizer, inlineNodeSelectionTapRecognizer]
        if inlineNodeTaps.contains(gestureRecognizer), inlineNodeTaps.contains(otherGestureRecognizer) { return true }
        return (gestureRecognizer === caretPlacementTapRecognizer || otherGestureRecognizer === caretPlacementTapRecognizer)
            && gestureRecognizer !== imageSelectionTapRecognizer
            && otherGestureRecognizer !== imageSelectionTapRecognizer
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === inlineNodeSelectionPressRecognizer
            && interactions.contains {
                ($0 as? UITextInteraction)?.gesturesForFailureRequirements.contains(otherGestureRecognizer) == true
            }
    }

    func selectedImageSelectionState() -> (docPos: UInt32, utf16Offset: Int)? {
        guard allowImageResizing else { return nil }
        guard isFirstResponder else { return nil }
        guard let selectedRange = selectedUtf16Range(),
              selectedRange.length == 1,
              selectedRange.location >= 0,
              selectedRange.location < textStorage.length
        else {
            return nil
        }

        let attrs = textStorage.attributes(at: selectedRange.location, effectiveRange: nil)
        guard (attrs[RenderBridgeAttributes.voidNodeType] as? String) == "image",
              attrs[.attachment] is NSTextAttachment
        else {
            return nil
        }

        let docPos = v2ExactUInt32(attrs[RenderBridgeAttributes.docPos] as? NSNumber)
            ?? (attrs[RenderBridgeAttributes.docPos] as? UInt32)
        guard let docPos else { return nil }
        return (docPos, selectedRange.location)
    }

    func selectedImageGeometry() -> (docPos: UInt32, rect: CGRect)? {
        guard let selectionState = selectedImageSelectionState() else { return nil }

        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: selectionState.utf16Offset, length: 1),
            actualCharacterRange: nil
        )
        guard glyphRange.length > 0 else { return nil }

        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerInset.left
        rect.origin.y += textContainerInset.top
        guard rect.width > 0, rect.height > 0 else { return nil }
        return (selectionState.docPos, rect)
    }

    func blockImageAttachment(docPos: UInt32) -> (range: NSRange, attachment: BlockImageAttachment)? {
        let fullRange = NSRange(location: 0, length: textStorage.length)
        var resolved: (range: NSRange, attachment: BlockImageAttachment)?
        textStorage.enumerateAttribute(
            .attachment,
            in: fullRange,
            options: [.longestEffectiveRangeNotRequired]
        ) { value, range, stop in
            guard let attachment = value as? BlockImageAttachment, range.length > 0 else { return }
            let attrs = textStorage.attributes(at: range.location, effectiveRange: nil)
            guard (attrs[RenderBridgeAttributes.voidNodeType] as? String) == "image" else { return }
            let attributeDocPos = v2ExactUInt32(attrs[RenderBridgeAttributes.docPos] as? NSNumber)
                ?? (attrs[RenderBridgeAttributes.docPos] as? UInt32)
            guard attributeDocPos == docPos else { return }
            resolved = (range, attachment)
            stop.pointee = true
        }
        return resolved
    }

    func maximumRenderableImageWidth() -> CGFloat {
        let containerWidth: CGFloat
        if bounds.width > 0 {
            containerWidth = bounds.width - textContainerInset.left - textContainerInset.right
        } else {
            containerWidth = textContainer.size.width
        }
        let linePadding = textContainer.lineFragmentPadding * 2
        return max(48, containerWidth - linePadding)
    }

    func resizeImageAtDocPos(_ docPos: UInt32, width: UInt32, height: UInt32) {
        guard editorId != 0 else { return }
        performInterceptedInput {
            let updateJSON = EditorV2Shadow.resizeImageAtDocPos(
                id: editorId,
                docPos: docPos,
                width: width,
                height: height
            )
            applyUpdateJSON(updateJSON)
        }
    }

    func previewResizeImageAtDocPos(_ docPos: UInt32, width: CGFloat?, height: CGFloat?) {
        guard let attachmentState = blockImageAttachment(docPos: docPos) else { return }
        updateImageResizePreview(attachmentState.attachment, range: attachmentState.range, width: width, height: height)
    }

    func restoreImageResizePreview(_ attachment: BlockImageAttachment, width: CGFloat?, height: CGFloat?) {
        var attachmentRange: NSRange?
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, range, stop in
            if value as? BlockImageAttachment === attachment {
                attachmentRange = range
                stop.pointee = true
            }
        }
        guard let attachmentRange else { return }
        updateImageResizePreview(attachment, range: attachmentRange, width: width, height: height)
    }

    private func updateImageResizePreview(_ attachment: BlockImageAttachment, range: NSRange, width: CGFloat?, height: CGFloat?) {
        guard attachment.preferredWidth != width || attachment.preferredHeight != height else { return }
        let previousOffset = contentOffset
        attachment.preferredWidth = width
        attachment.preferredHeight = height
        layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        layoutManager.invalidateDisplay(forCharacterRange: range)
        textStorage.beginEditing()
        textStorage.edited(.editedAttributes, range: range, changeInLength: 0)
        textStorage.endEditing()
        invalidateAutoGrowHeightMeasurement()
        layoutManager.ensureLayout(forCharacterRange: range)
        setNeedsLayout()
        layoutIfNeeded()
        setContentOffset(previousOffset, animated: false)
        notifyHeightChangeIfNeeded()
        onViewportMayChange?()
    }

    func setImageResizePreviewActive(_ active: Bool) {
        isPreviewingImageResize = active
    }

}
