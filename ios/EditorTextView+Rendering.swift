import os
import UIKit

private struct RootTablePositionMapping {
    let extents: [String: TableScalarExtent]
    let tableIDs: Set<String>
}

extension EditorTextView {
    func reserveRootTableHeights(_ heights: [String: CGFloat]) {
        guard !heights.isEmpty, textStorage.length > 0 else { return }
        var changed = false
        let fullRange = NSRange(location: 0, length: textStorage.length)
        let wasApplyingRustState = isApplyingRustState
        isApplyingRustState = true
        defer { isApplyingRustState = wasApplyingRustState }
        textStorage.beginEditing()
        textStorage.enumerateAttribute(
            RenderBridgeAttributes.rootTableMarker,
            in: fullRange,
            options: []
        ) { value, range, _ in
            guard let tableID = value as? String,
                  let height = heights[tableID],
                  height.isFinite,
                  height > 0
            else { return }
            let paragraphRange = (textStorage.string as NSString).paragraphRange(for: range)
            let current = textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                as? NSParagraphStyle
            let trailing = textStorage.attribute(.paragraphStyle, at: NSMaxRange(paragraphRange) - 1, effectiveRange: nil)
                as? NSParagraphStyle
            if let current,
               let trailing,
               abs(current.minimumLineHeight - height) < 0.5,
               abs(current.maximumLineHeight - height) < 0.5,
               abs(trailing.minimumLineHeight - height) < 0.5,
               abs(trailing.maximumLineHeight - height) < 0.5 {
                return
            }
            let paragraph = (current?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            paragraph.minimumLineHeight = height
            paragraph.maximumLineHeight = height
            paragraph.paragraphSpacing = 0
            paragraph.paragraphSpacingBefore = 0
            textStorage.addAttribute(.paragraphStyle, value: paragraph, range: paragraphRange)
            changed = true
        }
        textStorage.endEditing()
        guard changed else { return }
        layoutManager.invalidateLayout(forCharacterRange: fullRange, actualCharacterRange: nil)
        lastAuthorizedAttributedTextStorage.setAttributedString(textStorage)
        PositionBridge.invalidateCache(for: self)
    }

    func withImageLoadOwner<T>(_ body: () -> T) -> T {
        guard let imageLoadOwner else { return body() }
        return imageLoadOwner.withCurrent(body)
    }

    func imageLoadingPolicyDidChange() {
        renderAppearanceRevision &+= 1
    }

    enum PositionCacheUpdate {
        case scan
        case invalidate
        case plainText
        case attributed
    }

    @discardableResult
    func applyTheme(_ theme: EditorTheme?, baseFont: UIFont) -> Bool {
        if editorId != 0 {
            guard prepareForExternalEditorUpdate() else { return false }
            self.baseFont = baseFont
            self.theme = theme
            let previousOffset = contentOffset
            let stateJSON = EditorV2Shadow.getCurrentState(id: editorId)
            applyUpdateJSON(stateJSON, notifyDelegate: false)
            if heightBehavior == .fixed {
                preserveScrollOffset(previousOffset)
            }
        } else {
            self.baseFont = baseFont
            self.theme = theme
            refreshTypingAttributesForSelection()
        }
        if heightBehavior == .autoGrow {
            notifyHeightChangeIfNeeded(force: true)
        }
        return true
    }

    @discardableResult
    func applyAtomRenderConfiguration(_ configuration: AtomRenderConfiguration?) -> Bool {
        if editorId != 0 {
            guard prepareForExternalEditorUpdate() else { return false }
            atomRenderConfiguration = configuration
            let previousOffset = contentOffset
            applyUpdateJSON(EditorV2Shadow.getCurrentState(id: editorId), notifyDelegate: false)
            if heightBehavior == .fixed {
                preserveScrollOffset(previousOffset)
            }
        } else {
            atomRenderConfiguration = configuration
        }
        if heightBehavior == .autoGrow {
            notifyHeightChangeIfNeeded(force: true)
        }
        return true
    }

    private func performPostApplyMaintenance(forceHeightNotify: Bool = false) -> PostApplyTrace {
        let totalStartedAt = DispatchTime.now().uptimeNanoseconds

        let typingAttributesStartedAt = totalStartedAt
        refreshTypingAttributesForSelection()
        let typingAttributesNanos = DispatchTime.now().uptimeNanoseconds - typingAttributesStartedAt

        let heightNotifyStartedAt = DispatchTime.now().uptimeNanoseconds
        lastHeightNotifyMeasureNanosForTesting = 0
        lastHeightNotifyCallbackNanosForTesting = 0
        lastHeightNotifyEnsureLayoutNanosForTesting = 0
        lastHeightNotifyUsedRectNanosForTesting = 0
        lastHeightNotifyContentSizeNanosForTesting = 0
        lastHeightNotifySizeThatFitsNanosForTesting = 0
        if heightBehavior == .autoGrow {
            invalidateAutoGrowHeightMeasurement()
            if forceHeightNotify || window == nil {
                notifyHeightChangeIfNeeded(force: forceHeightNotify)
            } else {
                setNeedsLayout()
            }
        }
        let heightNotifyNanos = DispatchTime.now().uptimeNanoseconds - heightNotifyStartedAt

        let selectionOrContentStartedAt = DispatchTime.now().uptimeNanoseconds
        onSelectionOrContentMayChange?()
        let selectionOrContentCallbackNanos =
            DispatchTime.now().uptimeNanoseconds - selectionOrContentStartedAt

        return PostApplyTrace(
            totalNanos: DispatchTime.now().uptimeNanoseconds - totalStartedAt,
            typingAttributesNanos: typingAttributesNanos,
            heightNotifyNanos: heightNotifyNanos,
            heightNotifyMeasureNanos: lastHeightNotifyMeasureNanosForTesting,
            heightNotifyCallbackNanos: lastHeightNotifyCallbackNanosForTesting,
            heightNotifyEnsureLayoutNanos: lastHeightNotifyEnsureLayoutNanosForTesting,
            heightNotifyUsedRectNanos: lastHeightNotifyUsedRectNanosForTesting,
            heightNotifyContentSizeNanos: lastHeightNotifyContentSizeNanosForTesting,
            heightNotifySizeThatFitsNanos: lastHeightNotifySizeThatFitsNanosForTesting,
            selectionOrContentCallbackNanos: selectionOrContentCallbackNanos
        )
    }

    func applyAttributedRender(
        _ attrStr: NSAttributedString,
        replaceRange: NSRange? = nil,
        usedPatch: Bool,
        positionCacheUpdate: PositionCacheUpdate = .scan,
        authorizedReplaceRange: NSRange? = nil,
        authorizedReplacementAttributedText: NSAttributedString? = nil,
        allowsEmptyNativeTextReplacement: Bool = false
    ) -> ApplyRenderTrace {
        if tableCellPositionMap != nil { inputRerendersForTesting += 1 }
        let totalStartedAt = DispatchTime.now().uptimeNanoseconds
        let replaceUtf16Length = replaceRange?.length ?? textStorage.length
        let replacementUtf16Length = attrStr.length
        let shouldUseSmallPatchTextMutation =
            replaceRange != nil && shouldUseSmallPatchTextMutation(for: attrStr, replaceRange: replaceRange,
                allowsEmptyNativeTextReplacement: allowsEmptyNativeTextReplacement)
        isApplyingRustState = true
        let textMutationStartedAt = DispatchTime.now().uptimeNanoseconds
        var stringMutationNanos: UInt64 = 0
        var attributeMutationNanos: UInt64 = 0
        let previousTextStorageDelegate = textStorage.delegate
        textStorage.delegate = nil
        delegate = nil
        defer {
            textStorage.delegate = previousTextStorageDelegate
            ensureInternalTextViewDelegate()
        }
        let nativeTextReplacementApplied: Bool
        var stampedInlineNodeEdges: NSRange?
        if shouldUseSmallPatchTextMutation, let replaceRange {
            let stringMutationStartedAt = DispatchTime.now().uptimeNanoseconds
            nativeTextReplacementApplied = applyNativeTextReplacementIfPossible(replacing: replaceRange, with: attrStr)
            stringMutationNanos = DispatchTime.now().uptimeNanoseconds - stringMutationStartedAt
        } else {
            nativeTextReplacementApplied = false
        }
        let displayedRender = preservingCodeHighlighting(in: attrStr)
        let beginEditingStartedAt = DispatchTime.now().uptimeNanoseconds
        textStorage.beginEditing()
        let beginEditingNanos = DispatchTime.now().uptimeNanoseconds - beginEditingStartedAt
        if let replaceRange {
            if shouldUseSmallPatchTextMutation {
                if !nativeTextReplacementApplied {
                    let stringMutationStartedAt = DispatchTime.now().uptimeNanoseconds
                    textStorage.replaceCharacters(in: replaceRange, with: attrStr.string)
                    stringMutationNanos += DispatchTime.now().uptimeNanoseconds - stringMutationStartedAt
                }
                let destinationRange = NSRange(location: replaceRange.location, length: attrStr.length)
                let attributeMutationStartedAt = DispatchTime.now().uptimeNanoseconds
                stampedInlineNodeEdges = applyAttributes(from: displayedRender, to: destinationRange)
                attributeMutationNanos =
                    DispatchTime.now().uptimeNanoseconds - attributeMutationStartedAt
            } else {
                let stringMutationStartedAt = DispatchTime.now().uptimeNanoseconds
                textStorage.replaceCharacters(in: replaceRange, with: displayedRender)
                stringMutationNanos =
                    DispatchTime.now().uptimeNanoseconds - stringMutationStartedAt
            }
        } else {
            let stringMutationStartedAt = DispatchTime.now().uptimeNanoseconds
            textStorage.setAttributedString(displayedRender)
            stringMutationNanos =
                DispatchTime.now().uptimeNanoseconds - stringMutationStartedAt
        }
        onApplyingRustTextForTesting?()
        let endEditingStartedAt = DispatchTime.now().uptimeNanoseconds
        textStorage.endEditing()
        let endEditingNanos = DispatchTime.now().uptimeNanoseconds - endEditingStartedAt
        if let stampedInlineNodeEdges { editorLayoutManager.adoptInlineNodeEdges(stampedIn: stampedInlineNodeEdges) }
        let textMutationNanos = DispatchTime.now().uptimeNanoseconds - textMutationStartedAt
        let authorizedTextStartedAt = DispatchTime.now().uptimeNanoseconds
        let snapshotReplaceRange = authorizedReplaceRange ?? replaceRange
        let snapshotReplacementAttributedText = authorizedReplacementAttributedText ?? attrStr
        if let snapshotReplaceRange,
           snapshotReplaceRange.location >= 0,
           snapshotReplaceRange.location + snapshotReplaceRange.length <= lastAuthorizedAttributedTextStorage.length {
            lastAuthorizedAttributedTextStorage.replaceCharacters(
                in: snapshotReplaceRange,
                with: snapshotReplacementAttributedText
            )
        } else {
            let fallbackAttributedSnapshot = replaceRange == nil
                ? snapshotReplacementAttributedText
                : NSAttributedString(attributedString: textStorage)
            lastAuthorizedAttributedTextStorage.setAttributedString(fallbackAttributedSnapshot)
        }
        let authorizedTextNanos = DispatchTime.now().uptimeNanoseconds - authorizedTextStartedAt
        let cacheInvalidationStartedAt = DispatchTime.now().uptimeNanoseconds
        lastRenderAppliedPatchForTesting = usedPatch
        switch positionCacheUpdate {
        case .plainText:
            guard let replaceRange else {
                PositionBridge.invalidateCache(for: self)
                break
            }
            let patchedPositionCache = PositionBridge.applyPlainTextPatchIfPossible(
                for: self,
                replaceRange: replaceRange,
                replacementText: attrStr.string
            )
            if !patchedPositionCache {
                PositionBridge.invalidateCache(for: self)
            }
        case .attributed:
            guard let replaceRange else {
                PositionBridge.invalidateCache(for: self)
                break
            }
            let patchedPositionCache = PositionBridge.applyAttributedPatchIfPossible(
                for: self,
                replaceRange: replaceRange,
                replacement: attrStr
            )
            if !patchedPositionCache {
                PositionBridge.invalidateCache(for: self)
            }
        case .invalidate:
            PositionBridge.invalidateCache(for: self)
        case .scan:
            let canPatchPositionCache = if let replaceRange {
                replaceRange.location >= 0
                    && !textStorageRangeContainsAttachment(replaceRange)
                    && !attributedStringContainsAttachment(attrStr)
            } else {
                false
            }
            if let replaceRange, canPatchPositionCache {
                let patchedPositionCache: Bool
                if !textStorageRangeContainsPositionAdjustments(replaceRange),
                   !attributedStringContainsPositionAdjustments(attrStr) {
                    patchedPositionCache = PositionBridge.applyPlainTextPatchIfPossible(
                        for: self,
                        replaceRange: replaceRange,
                        replacementText: attrStr.string
                    )
                } else {
                    patchedPositionCache = PositionBridge.applyAttributedPatchIfPossible(
                        for: self,
                        replaceRange: replaceRange,
                        replacement: attrStr
                    )
                }

                if !patchedPositionCache {
                    PositionBridge.invalidateCache(for: self)
                }
            } else {
                PositionBridge.invalidateCache(for: self)
            }
        }
        let cacheInvalidationNanos = DispatchTime.now().uptimeNanoseconds - cacheInvalidationStartedAt
        isApplyingRustState = false
        if !nativeTextReplacementApplied {
            needsVisibleTextDisplayRefresh = true
            setNeedsLayout()
        }
        scheduleCodeHighlighting()
        return ApplyRenderTrace(
            totalNanos: DispatchTime.now().uptimeNanoseconds - totalStartedAt,
            replaceUtf16Length: replaceUtf16Length,
            replacementUtf16Length: replacementUtf16Length,
            textMutationNanos: textMutationNanos,
            beginEditingNanos: beginEditingNanos,
            endEditingNanos: endEditingNanos,
            stringMutationNanos: stringMutationNanos,
            attributeMutationNanos: attributeMutationNanos,
            authorizedTextNanos: authorizedTextNanos,
            cacheInvalidationNanos: cacheInvalidationNanos,
            usedSmallPatchTextMutation: shouldUseSmallPatchTextMutation
        )
    }

    /// Apply a full render update from Rust to the text view.
    ///
    /// Parses the update JSON, converts render elements to NSAttributedString
    /// via RenderBridge, and replaces the text view's content.
    ///
    /// - Parameter updateJSON: The JSON string from editor_insert_text, etc.
    @discardableResult
    func applyUpdateJSON(_ updateJSON: String, notifyDelegate: Bool = true) -> Bool {
        if let onProjectedUpdate {
            return onProjectedUpdate(updateJSON, notifyDelegate)
        }
        ensureInternalTextViewDelegate()
        let totalStartedAt = DispatchTime.now().uptimeNanoseconds
        let parseStartedAt = totalStartedAt
        guard let update = EditorV2Adapter.viewUpdateObject(
            updateJSON, adoptedBy: EditorV2Registry.adapter(forLegacyId: editorId)
        ) else { return false }
        let parseNanos = DispatchTime.now().uptimeNanoseconds - parseStartedAt
        resetPendingNativeTextMutationState()

        let renderElements = update["renderElements"] as? [[String: Any]]
        guard let rootTablePositionMapping = rootTablePositionMapping(from: update) else {
            return false
        }
        let selectionFromUpdate = (update["selection"] as? [String: Any])
            .map(self.selectionSummary(from:)) ?? "none"
        Self.updateLog.debug(
            "[applyUpdateJSON.begin] renderCount=\(renderElements?.count ?? 0) updateSelection=\(selectionFromUpdate, privacy: .public) before=\(self.textSnapshotSummary(), privacy: .public)"
        )
        let resolveRenderBlocksStartedAt = DispatchTime.now().uptimeNanoseconds
        let updateDocumentVersion = canonicalDocumentVersion(update["documentVersion"])
        let renderBlocks = parseRenderBlocks(update["renderBlocks"])
        let explicitRenderPatch = parseRenderPatch(update["renderPatch"])
        let resolvedRenderBlocks = renderBlocks
            ?? explicitRenderPatch.flatMap { patch in
                guard patchMatchesCurrentRenderBlocks(
                    patch,
                    updateDocumentVersion: updateDocumentVersion
                ) else { return nil }
                return currentRenderBlocks.flatMap { mergeRenderBlocks(applying: patch, to: $0) }
            }
        let resolveRenderBlocksNanos =
            DispatchTime.now().uptimeNanoseconds - resolveRenderBlocksStartedAt
        if renderBlocks == nil,
           renderElements == nil,
           explicitRenderPatch != nil,
           resolvedRenderBlocks == nil {
            return recoverRenderPatchBaseMismatch(notifyDelegate: notifyDelegate)
        }
        let incomingRootTableIDs = rootTableIDs(
            renderBlocks: resolvedRenderBlocks,
            renderElements: renderElements
        )
        guard incomingRootTableIDs.isSubset(of: rootTablePositionMapping.tableIDs) else {
            return false
        }
        let currentHasRootTableMarkers = PositionBridge.hasRootTableScalarExtents(in: self)

        let canSkipPatchDerivation = if let explicitRenderPatch {
            patchMatchesCurrentRenderBlocks(explicitRenderPatch, updateDocumentVersion: updateDocumentVersion)
                && (explicitRenderPatch.deleteCount > 0 || !explicitRenderPatch.renderBlocks.isEmpty)
                && incomingRootTableIDs.isEmpty && !currentHasRootTableMarkers
        } else {
            false
        }
        let derivedRenderPatch: DerivedRenderPatch?
        let deriveRenderPatchNanos: UInt64
        if !canSkipPatchDerivation, let currentRenderBlocks, let resolvedRenderBlocks {
            let startedAt = DispatchTime.now().uptimeNanoseconds
            derivedRenderPatch = deriveRenderPatch(from: currentRenderBlocks, to: resolvedRenderBlocks)
            deriveRenderPatchNanos = DispatchTime.now().uptimeNanoseconds - startedAt
        } else {
            derivedRenderPatch = nil
            deriveRenderPatchNanos = 0
        }
        let renderPatch: ParsedRenderPatch? = if let explicitRenderPatch {
            explicitRenderPatch
        } else if case let .patch(derivedPatch)? = derivedRenderPatch {
            derivedPatch
        } else {
            nil
        }
        let shouldSkipRender = if case .unchanged? = derivedRenderPatch {
            textStorageMatchesAuthorizedText()
                && lastAppliedRenderAppearanceRevision == renderAppearanceRevision
        } else {
            false
        }
        let rootTableScalarExtents = rootTablePositionMapping.extents.filter { incomingRootTableIDs.contains($0.key) }
        let prebuiltRootStartedAt = DispatchTime.now().uptimeNanoseconds
        let prebuiltRootRender: NSAttributedString?
        if !shouldSkipRender, !incomingRootTableIDs.isEmpty {
            prebuiltRootRender = withImageLoadOwner {
                if let resolvedRenderBlocks {
                    return RenderBridge.renderBlocks(
                        fromArray: resolvedRenderBlocks, baseFont: baseFont, textColor: baseTextColor,
                        theme: theme, atomConfiguration: atomRenderConfiguration,
                        rootTableIDs: Set(rootTableScalarExtents.keys)
                    )
                }
                return RenderBridge.renderElements(
                    fromArray: renderElements ?? [],
                    baseFont: baseFont, textColor: baseTextColor, theme: theme,
                    atomConfiguration: atomRenderConfiguration,
                    rootTableIDs: Set(rootTableScalarExtents.keys)
                )
            }
        } else {
            prebuiltRootRender = nil
        }
        let prebuiltRootNanos = prebuiltRootRender == nil ? 0 : DispatchTime.now().uptimeNanoseconds - prebuiltRootStartedAt
        let rootMapStartedAt = DispatchTime.now().uptimeNanoseconds
        let nextRootMap: RootTablePositionMap?
        if !incomingRootTableIDs.isEmpty {
            guard let scalarLength = v2ExactUInt32(update["scalarLength"] as? NSNumber)
                    ?? EditorV2Registry.adapter(forLegacyId: editorId)?.cachedScalarLength,
                  let map = RootTablePositionMap.fromRendered(
                    prebuiltRootRender ?? textStorage, extents: rootTableScalarExtents, scalarLength: scalarLength
                  ) else { return false }
            nextRootMap = map
        } else {
            nextRootMap = nil
        }

        let rootMapNanos = DispatchTime.now().uptimeNanoseconds - rootMapStartedAt

        let patchTrace: PatchApplyTrace? = if !shouldSkipRender
            && rootTableScalarExtents.isEmpty
            && !currentHasRootTableMarkers
            && textStorageMatchesAuthorizedText()
            && lastAppliedRenderAppearanceRevision == renderAppearanceRevision {
            renderPatch.map(applyRenderPatchIfPossible)
        } else {
            nil
        }
        let appliedPatch = patchTrace?.applied == true
        var usedSmallPatchTextMutation = patchTrace?.usedSmallPatchTextMutation ?? false
        var applyRenderReplaceUtf16Length = patchTrace?.applyRenderReplaceUtf16Length ?? 0
        var applyRenderReplacementUtf16Length =
            patchTrace?.applyRenderReplacementUtf16Length ?? 0
        var buildRenderNanos = patchTrace?.buildRenderNanos ?? 0
        var applyRenderNanos = patchTrace?.applyRenderNanos ?? 0
        var applyRenderTextMutationNanos = patchTrace?.applyRenderTextMutationNanos ?? 0
        var applyRenderBeginEditingNanos = patchTrace?.applyRenderBeginEditingNanos ?? 0
        var applyRenderEndEditingNanos = patchTrace?.applyRenderEndEditingNanos ?? 0
        var applyRenderStringMutationNanos = patchTrace?.applyRenderStringMutationNanos ?? 0
        var applyRenderAttributeMutationNanos =
            patchTrace?.applyRenderAttributeMutationNanos ?? 0
        var applyRenderAuthorizedTextNanos = patchTrace?.applyRenderAuthorizedTextNanos ?? 0
        var applyRenderCacheInvalidationNanos = patchTrace?.applyRenderCacheInvalidationNanos ?? 0
        if shouldSkipRender {
            lastRenderAppliedPatchForTesting = false
            if let resolvedRenderBlocks {
                retainCurrentRenderBlocks(
                    resolvedRenderBlocks,
                    documentVersion: updateDocumentVersion
                )
            }
        } else if !appliedPatch {
            let buildStartedAt = DispatchTime.now().uptimeNanoseconds
            let attrStr: NSAttributedString
            if let prebuiltRootRender {
                attrStr = prebuiltRootRender
                if let resolvedRenderBlocks {
                    retainCurrentRenderBlocks(resolvedRenderBlocks, documentVersion: updateDocumentVersion)
                } else {
                    invalidateCurrentRenderBlocks()
                }
            } else if let resolvedRenderBlocks {
                attrStr = withImageLoadOwner {
                    RenderBridge.renderBlocks(
                        fromArray: resolvedRenderBlocks,
                        baseFont: baseFont,
                        textColor: baseTextColor,
                        theme: theme,
                        atomConfiguration: atomRenderConfiguration,
                        rootTableIDs: Set(rootTableScalarExtents.keys)
                    )
                }
                retainCurrentRenderBlocks(
                    resolvedRenderBlocks,
                    documentVersion: updateDocumentVersion
                )
            } else if let renderElements {
                attrStr = withImageLoadOwner {
                    RenderBridge.renderElements(
                        fromArray: renderElements,
                        baseFont: baseFont,
                        textColor: baseTextColor,
                        theme: theme,
                        atomConfiguration: atomRenderConfiguration,
                        rootTableIDs: Set(rootTableScalarExtents.keys)
                    )
                }
                invalidateCurrentRenderBlocks()
            } else {
                return false
            }
            buildRenderNanos = prebuiltRootNanos + DispatchTime.now().uptimeNanoseconds - buildStartedAt
            let applyTrace = applyAttributedRender(
                attrStr,
                usedPatch: false,
                positionCacheUpdate: .invalidate
            )
            refreshTopLevelChildMetadata(from: attrStr)
            applyRenderReplaceUtf16Length = applyTrace.replaceUtf16Length
            applyRenderReplacementUtf16Length = applyTrace.replacementUtf16Length
            applyRenderNanos = applyTrace.totalNanos
            applyRenderTextMutationNanos = applyTrace.textMutationNanos
            applyRenderBeginEditingNanos = applyTrace.beginEditingNanos
            applyRenderEndEditingNanos = applyTrace.endEditingNanos
            applyRenderStringMutationNanos = applyTrace.stringMutationNanos
            applyRenderAttributeMutationNanos = applyTrace.attributeMutationNanos
            applyRenderAuthorizedTextNanos = applyTrace.authorizedTextNanos
            applyRenderCacheInvalidationNanos = applyTrace.cacheInvalidationNanos
            usedSmallPatchTextMutation = applyTrace.usedSmallPatchTextMutation
            lastAppliedRenderAppearanceRevision = renderAppearanceRevision
        } else if let resolvedRenderBlocks {
            retainCurrentRenderBlocks(
                resolvedRenderBlocks,
                documentVersion: updateDocumentVersion
            )
            lastAppliedRenderAppearanceRevision = renderAppearanceRevision
        }
        let retainedMetadataStartedAt = DispatchTime.now().uptimeNanoseconds
        if appliedPatch,
           let renderPatch,
           let resolvedRenderBlocks,
           !refreshRetainedPositionalMetadata(
               startingAt: renderPatch.startIndex + renderPatch.renderBlocks.count,
               updatedRenderBlocks: resolvedRenderBlocks
           ) {
            currentTopLevelChildMetadata = nil
            invalidateCurrentRenderBlocks()
            var recovery = update
            recovery["renderBlocks"] = resolvedRenderBlocks
            recovery["renderPatch"] = NSNull()
            guard let recoveryData = try? JSONSerialization.data(withJSONObject: recovery),
                  let recoveryJSON = String(data: recoveryData, encoding: .utf8)
            else { return false }
            return applyUpdateJSON(recoveryJSON, notifyDelegate: notifyDelegate)
        }
        let retainedMetadataNanos = DispatchTime.now().uptimeNanoseconds - retainedMetadataStartedAt

        PositionBridge.setRootTablePositionMap(nextRootMap, in: self)

        // The core is the authority on empty state; adopt it before the
        // placeholder is reconsidered.
        coreReportedDocumentIsEmpty = update["documentIsEmpty"] as? Bool
        refreshPlaceholderVisibility()
        Self.updateLog.debug(
            "[applyUpdateJSON.rendered] mode=\(appliedPatch ? "patch" : "full", privacy: .public) after=\(self.textSnapshotSummary(), privacy: .public)"
        )

        let selectionTrace: SelectionApplyTrace
        if let selection = update["selection"] as? [String: Any] {
            setAuthoritativeCellSelectionActive(selection["type"] as? String == "cell")
            let representable = rootSelectionIsRepresentable(selection)
            setRootTableSelectionRepresentable(representable)
            if representable {
                selectionTrace = applySelectionFromJSON(selection)
            } else {
                selectionTrace = SelectionApplyTrace(
                    totalNanos: 0,
                    resolveNanos: 0,
                    assignmentNanos: 0,
                    chromeNanos: 0
                )
            }
        } else {
            selectionTrace = SelectionApplyTrace(
                totalNanos: 0,
                resolveNanos: 0,
                assignmentNanos: 0,
                chromeNanos: 0
            )
        }
        let postApplyTrace = performPostApplyMaintenance()
        let postApplyNanos = postApplyTrace.totalNanos

        if !shouldSkipRender, !appliedPatch, !incomingRootTableIDs.isEmpty,
           isFirstResponder, isInterceptingInput, let selection = selectedTextRange {
            // Full table renders invalidate the layout preceding the accepted caret.
            _ = caretRect(for: selection.end)
            layoutIfNeeded()
        }

        if captureApplyUpdateTraceForTesting {
            lastApplyUpdateTraceForTesting = ApplyUpdateTrace(
                attemptedPatch: renderPatch != nil,
                patchStartIndex: renderPatch?.startIndex,
                patchDeleteCount: renderPatch?.deleteCount,
                patchRenderBlockCount: renderPatch?.renderBlocks.count,
                usedPatch: appliedPatch,
                usedSmallPatchTextMutation: usedSmallPatchTextMutation,
                applyRenderReplaceUtf16Length: applyRenderReplaceUtf16Length,
                applyRenderReplacementUtf16Length: applyRenderReplacementUtf16Length,
                parseNanos: parseNanos,
                resolveRenderBlocksNanos: resolveRenderBlocksNanos + rootMapNanos,
                patchEligibilityNanos: patchTrace?.eligibilityNanos ?? 0,
                patchTrimNanos: patchTrace?.trimNanos ?? 0,
                patchMetadataNanos: (patchTrace?.metadataNanos ?? 0) + retainedMetadataNanos,
                buildRenderNanos: buildRenderNanos,
                applyRenderNanos: applyRenderNanos,
                selectionNanos: selectionTrace.totalNanos,
                postApplyNanos: postApplyNanos,
                totalNanos: DispatchTime.now().uptimeNanoseconds - totalStartedAt,
                applyRenderTextMutationNanos: applyRenderTextMutationNanos,
                applyRenderBeginEditingNanos: applyRenderBeginEditingNanos,
                applyRenderEndEditingNanos: applyRenderEndEditingNanos,
                applyRenderStringMutationNanos: applyRenderStringMutationNanos,
                applyRenderAttributeMutationNanos: applyRenderAttributeMutationNanos,
                applyRenderAuthorizedTextNanos: applyRenderAuthorizedTextNanos,
                applyRenderCacheInvalidationNanos: applyRenderCacheInvalidationNanos,
                selectionResolveNanos: selectionTrace.resolveNanos,
                selectionAssignmentNanos: selectionTrace.assignmentNanos,
                selectionChromeNanos: selectionTrace.chromeNanos,
                postApplyTypingAttributesNanos: postApplyTrace.typingAttributesNanos,
                postApplyHeightNotifyNanos: postApplyTrace.heightNotifyNanos,
                postApplyHeightNotifyMeasureNanos: postApplyTrace.heightNotifyMeasureNanos,
                postApplyHeightNotifyCallbackNanos: postApplyTrace.heightNotifyCallbackNanos,
                postApplyHeightNotifyEnsureLayoutNanos: postApplyTrace.heightNotifyEnsureLayoutNanos,
                postApplyHeightNotifyUsedRectNanos: postApplyTrace.heightNotifyUsedRectNanos,
                postApplyHeightNotifyContentSizeNanos: postApplyTrace.heightNotifyContentSizeNanos,
                postApplyHeightNotifySizeThatFitsNanos: postApplyTrace.heightNotifySizeThatFitsNanos,
                postApplySelectionOrContentCallbackNanos:
                postApplyTrace.selectionOrContentCallbackNanos,
                selectionPositionNanos: selectionTrace.positionNanos,
                deriveRenderPatchNanos: deriveRenderPatchNanos
            )
        }
        recordAuthorizedSelectionIfPossible()
        Self.updateLog.debug(
            "[applyUpdateJSON.end] finalSelection=\(self.selectionSummary(), privacy: .public) textState=\(self.textSnapshotSummary(), privacy: .public)"
        )

        if notifyDelegate {
            editorDelegate?.editorTextView(self, didReceiveUpdate: updateJSON)
        }
        onAuthoritativeRenderApplied?(updateJSON)
        return true
    }

    private func rootTablePositionMapping(
        from update: [String: Any]
    ) -> RootTablePositionMapping? {
        guard tableCellPositionMap == nil else {
            return .init(extents: [:], tableIDs: [])
        }
        guard let adapter = EditorV2Registry.adapter(forLegacyId: editorId) else { return .init(extents: [:], tableIDs: []) }
        guard EditorV2Adapter.uint64Field(update, "documentVersion") == adapter.installedFrameRevision else {
            return adapter.tableIndex.tableKeys.isEmpty ? .init(extents: [:], tableIDs: []) : nil
        }
        let roots = adapter.tableIndex.rootExtents
        let extents = roots.compactMapValues { extent -> TableScalarExtent? in
            guard extent.scalarStart < extent.scalarEnd else { return nil }
            return .init(scalarStart: extent.scalarStart, scalarEnd: extent.scalarEnd)
        }
        return .init(extents: extents, tableIDs: Set(roots.keys))
    }

    private func rootTableIDs(
        renderBlocks: [[NSDictionary]]?,
        renderElements: [[String: Any]]?
    ) -> Set<String> {
        if let renderBlocks {
            return Set(renderBlocks.joined().compactMap(RenderBridge.rootTableID(of:)))
        }
        return Set((renderElements ?? []).compactMap { RenderBridge.rootTableID(of: $0 as NSDictionary) })
    }

    private func rootSelectionIsRepresentable(_ selection: [String: Any]) -> Bool {
        guard tableCellPositionMap == nil else { return true }
        guard PositionBridge.hasRootTableScalarExtents(in: self) else { return true }
        switch selection["type"] as? String {
        case "text":
            guard let anchor = v2ExactUInt32(selection["anchorScalar"] as? NSNumber),
                  let head = v2ExactUInt32(selection["headScalar"] as? NSNumber)
            else { return false }
            if anchor == head {
                return PositionBridge.isScalarPositionRepresentable(anchor, in: self)
            }
            return PositionBridge.isScalarRangeRepresentable(
                from: min(anchor, head),
                to: max(anchor, head),
                in: self
            )
        case "node":
            guard let bounds = EditorNodeSelection.scalarRange(selection) else { return false }
            return PositionBridge.isScalarRangeRepresentable(
                from: bounds.start,
                to: bounds.end,
                in: self
            ) && PositionBridge.isRootTextInputRangeSafe(
                from: bounds.start,
                to: bounds.end,
                in: self
            )
        default:
            return false
        }
    }

    /// Apply a render JSON string (just render elements, no update wrapper).
    ///
    /// Used for initial content loading (set_html / set_json return render
    /// elements directly, not wrapped in an EditorUpdate).
    func applyRenderJSON(_ renderJSON: String) {
        ensureInternalTextViewDelegate()
        resetPendingNativeTextMutationState()
        Self.updateLog.debug(
            "[applyRenderJSON.begin] before=\(self.textSnapshotSummary(), privacy: .public)"
        )
        let attrStr = withImageLoadOwner {
            RenderBridge.renderElements(
                fromJSON: renderJSON,
                baseFont: baseFont,
                textColor: baseTextColor,
                theme: theme,
                atomConfiguration: atomRenderConfiguration
            )
        }
        _ = applyAttributedRender(attrStr, usedPatch: false)
        PositionBridge.setRootTablePositionMap(nil, in: self)
        invalidateCurrentRenderBlocks()
        refreshTopLevelChildMetadata(from: attrStr)
        lastAppliedRenderAppearanceRevision = renderAppearanceRevision

        // A bare render carries no editor update, so there is no authoritative
        // empty state to adopt; fall back until the next update supplies one.
        coreReportedDocumentIsEmpty = nil
        refreshPlaceholderVisibility()
        _ = performPostApplyMaintenance()
        recordAuthorizedSelectionIfPossible()
        Self.updateLog.debug(
            "[applyRenderJSON.end] after=\(self.textSnapshotSummary(), privacy: .public)"
        )
    }

}
