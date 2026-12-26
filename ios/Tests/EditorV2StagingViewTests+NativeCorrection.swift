import ExpoModulesCore
import XCTest

extension EditorV2StagingViewTests {
    private static let markdownConfig =
        #"{"initialization":{"type":"localEmpty"},"policy":{"inputRules":{"preset":"markdown"}}}"#

    func testInputRuleNativeCorrectionUsesHeadingCaretAndBackspaceRestoresTrigger() {
        let prefix = "##"
        let suffix = "remaining text"
        let bound = makeBoundView(configJson: Self.markdownConfig, html: "<p>\(prefix)\(suffix)</p>")
        defer { bound.view.removeFromSuperview(); bound.window.isHidden = true }
        let textView = bound.view.textView
        let adapter = bound.adapter
        setCollapsedCaret(in: textView, utf16Offset: prefix.utf16.count)
        flushMain()
        XCTAssertTrue(textView.becomeFirstResponder())

        let calls = adapter.backendEnvelopeCallCountForTesting
        let revision = adapter.baseDocumentRevision
        textView.textStorage.replaceCharacters(in: textView.selectedRange, with: " ")
        setCollapsedCaret(in: textView, utf16Offset: prefix.utf16.count + 1)
        XCTAssertTrue(textView.flushPendingNativeTextMutationCommitIfNeeded())

        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, calls + 1, "No second selection against literal syntax")
        XCTAssertEqual(adapter.baseDocumentRevision, revision + 1)
        XCTAssertEqual(adapter.documentHtml(), "<h2>\(suffix)</h2>")
        XCTAssertEqual(textView.textStorage.string, suffix)
        XCTAssertEqual(textView.selectedRange, NSRange(location: 0, length: 0))
        XCTAssertEqual(adapter.cachedAuthoritativeScalarSelection?.head, 0)

        flushMain()
        textView.deleteBackward()

        XCTAssertEqual(adapter.baseDocumentRevision, revision + 2)
        XCTAssertEqual(adapter.documentHtml(), "<p>\(prefix) \(suffix)</p>")
        XCTAssertEqual(textView.textStorage.string, "\(prefix) \(suffix)")
        XCTAssertEqual(textView.selectedRange, NSRange(location: prefix.utf16.count + 1, length: 0))
    }

    func testInputRuleMarkedReplacementRestoresLiteralBeforeGraphemeDeletion() {
        let prefix = "Hi "
        let word = "old"
        let suffix = " later"
        let emoji = "👩‍💻"
        let syntax = "**\(emoji)**"
        let initial = "\(prefix)\(word)\(suffix)"
        let bound = makeBoundView(configJson: Self.markdownConfig, html: "<p>\(initial)</p>")
        defer { bound.view.removeFromSuperview(); bound.window.isHidden = true }
        let textView = bound.view.textView
        let adapter = bound.adapter
        XCTAssertTrue(textView.becomeFirstResponder())
        textView.selectedRange = (initial as NSString).range(of: word)
        flushMain()

        let revision = adapter.baseDocumentRevision
        textView.setMarkedText(syntax, selectedRange: NSRange(location: syntax.utf16.count, length: 0))
        XCTAssertEqual(adapter.baseDocumentRevision, revision)
        XCTAssertEqual(v2DocumentText(adapter), initial)

        textView.unmarkText()
        flushMain()
        let renderedPrefix = prefix + emoji
        XCTAssertEqual(adapter.documentHtml(), "<p>\(prefix)<strong>\(emoji)</strong>\(suffix)</p>")
        XCTAssertEqual(adapter.baseDocumentRevision, revision + 1)
        XCTAssertEqual(textView.textStorage.string, renderedPrefix + suffix)
        XCTAssertEqual(textView.selectedRange, NSRange(location: renderedPrefix.utf16.count, length: 0))
        XCTAssertEqual(textView.currentLogicalScalarSelection()?.head, UInt32(renderedPrefix.unicodeScalars.count))

        textView.syncSelectionImmediately()
        let calls = adapter.backendEnvelopeCallCountForTesting
        textView.deleteBackward()
        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, calls + 1)
        XCTAssertEqual(adapter.documentHtml(), "<p>\(prefix)\(syntax)\(suffix)</p>")
        XCTAssertEqual(textView.textStorage.string, prefix + syntax + suffix)
        XCTAssertEqual(textView.selectedRange, NSRange(location: (prefix + syntax).utf16.count, length: 0))

        textView.deleteBackward()
        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, calls + 2, "The inverse is consumed once")
        XCTAssertEqual(v2DocumentText(adapter), prefix + syntax.dropLast() + suffix)
        XCTAssertEqual(textView.reconciliationCount, 0)
    }

    func testInputRuleExternalCompositionConvertsOnlyTheFinalTextAndEndsBoldTyping() {
        let bound = makeBoundView(configJson: Self.markdownConfig, html: "<p>rest</p>")
        defer { bound.view.removeFromSuperview(); bound.window.isHidden = true }
        let textView = bound.view.textView
        let adapter = bound.adapter
        let session = "markdown-dictation"
        XCTAssertTrue(textView.becomeFirstResponder())
        setCollapsedCaret(in: textView, utf16Offset: 0)
        flushMain()
        let revision = adapter.baseDocumentRevision

        _ = textView.beginExternalTextComposition(sessionId: session)
        _ = textView.updateExternalTextComposition(sessionId: session, text: "**draft**")
        XCTAssertEqual(textView.textStorage.string, "**draft**rest")
        XCTAssertEqual(v2DocumentText(adapter), "rest")
        XCTAssertEqual(adapter.baseDocumentRevision, revision)

        _ = textView.commitExternalTextComposition(sessionId: session, finalText: "**final**")
        XCTAssertEqual(adapter.baseDocumentRevision, revision + 1)
        XCTAssertEqual(textView.textStorage.string, "finalrest")
        XCTAssertEqual(textView.selectedRange, NSRange(location: "final".utf16.count, length: 0))
        textView.insertText("!")
        XCTAssertEqual(adapter.documentHtml(), "<p><strong>final</strong>!rest</p>")
        let calls = adapter.backendEnvelopeCallCountForTesting
        textView.deleteBackward()
        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, calls + 1)
        XCTAssertEqual(adapter.documentHtml(), "<p><strong>final</strong>rest</p>")
    }

    func testInputRuleMovingCaretAwayAndBackKeepsOrdinaryBackspaceToOneCommand() {
        let bound = makeBoundView(configJson: Self.markdownConfig, html: "<p></p>")
        defer { bound.view.removeFromSuperview(); bound.window.isHidden = true }
        let textView = bound.view.textView
        let adapter = bound.adapter
        XCTAssertTrue(textView.becomeFirstResponder())
        let syntax = "**bold**"
        let calls = adapter.backendEnvelopeCallCountForTesting
        for character in syntax {
            textView.insertText(String(character))
        }
        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, calls + syntax.count)
        XCTAssertEqual(adapter.documentHtml(), "<p><strong>bold</strong></p>")

        for offset in [0, textView.textStorage.length] {
            setCollapsedCaret(in: textView, utf16Offset: offset)
            textView.textViewDidChangeSelection(textView)
        }
        flushMain()
        let callsBeforeDelete = adapter.backendEnvelopeCallCountForTesting
        textView.deleteBackward()

        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, callsBeforeDelete + 1)
        XCTAssertEqual(adapter.documentHtml(), "<p><strong>bol</strong></p>")
        XCTAssertEqual(textView.textStorage.string, "bol")
    }

    func testInputRuleUnavailableAfterExternalSelectionFallsThroughToGraphemeDeletion() {
        let bound = makeBoundView(configJson: Self.markdownConfig, html: "<p></p>")
        defer { bound.view.removeFromSuperview(); bound.window.isHidden = true }
        let textView = bound.view.textView
        let adapter = bound.adapter
        textView.insertText("**a👩‍💻**")
        XCTAssertEqual(textView.textStorage.string, "a👩‍💻")

        // Change Rust's selection before the view has adopted the new state.
        let result = adapter.callWithEnvelope(adapter.selectionEnvelope(anchor: 0, head: 0, affinity: "after")) {
            editorV2SetSelection(editorId: adapter.editorId, requestJson: $0)
        }
        XCTAssertNil(result.error)
        let calls = adapter.backendEnvelopeCallCountForTesting
        textView.deleteBackward()

        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, calls + 2, "A stale rule permits the normal range delete")
        XCTAssertEqual(adapter.documentHtml(), "<p><strong>a</strong></p>")
        XCTAssertEqual(textView.textStorage.string, "a")
    }

    func testInputRuleLengthLimitRejectsRestorationOnceAndAllowsTheNextDeletion() {
        let config = #"{"initialization":{"type":"localEmpty"},"policy":{"maxLength":2,"inputRules":{"preset":"markdown"}}}"#
        let bound = makeBoundView(configJson: config, html: "<p></p>")
        defer { bound.view.removeFromSuperview(); bound.window.isHidden = true }
        var errors: [FfiError] = []
        bound.adapter.onAutonomousError = { errors.append($0) }
        let textView = bound.view.textView
        textView.insertText("**hi**")
        XCTAssertEqual(textView.textStorage.string, "hi")

        textView.deleteBackward()
        XCTAssertEqual(errors.map(\.code), ["DOCUMENT_LIMIT_EXCEEDED"])
        XCTAssertEqual(textView.textStorage.string, "hi")
        textView.deleteBackward()
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(bound.adapter.documentHtml(), "<p><strong>h</strong></p>")
    }

    func testInputRuleBackspaceReportsExpiredEpochWithoutDeletingText() {
        let bound = makeBoundView(configJson: Self.markdownConfig, html: "<p></p>")
        defer { bound.view.removeFromSuperview(); bound.window.isHidden = true }
        let textView = bound.view.textView
        let adapter = bound.adapter
        var errors: [FfiError] = []
        adapter.onAutonomousError = { errors.append($0) }
        textView.insertText("**keep**")
        XCTAssertEqual(textView.textStorage.string, "keep")
        XCTAssertTrue(adapter.releaseCurrentNativeOwnerInRustForTesting())
        let calls = adapter.backendEnvelopeCallCountForTesting

        textView.deleteBackward()

        XCTAssertEqual(adapter.backendEnvelopeCallCountForTesting, calls + 1)
        XCTAssertEqual(errors.map(\.code), ["POSITION_EPOCH_INVALID"])
        XCTAssertEqual(adapter.documentHtml(), "<p><strong>keep</strong></p>")
        XCTAssertEqual(textView.textStorage.string, "keep")
    }

    func testStagingMarkedTextTransientNeverReachesRustAndCommitsOnce() {
        let bound = makeBoundView(html: "<p>ab</p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        setCollapsedCaret(in: view.textView, utf16Offset: 2)
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())

        let revisionBefore = adapter.baseDocumentRevision
        view.textView.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0))

        // Transient IME state stays native-only: no v2 traffic, no revision
        // movement, document untouched.
        XCTAssertEqual(adapter.baseDocumentRevision, revisionBefore)
        XCTAssertEqual(v2DocumentText(adapter), "ab")

        view.textView.unmarkText()

        // The final composition commit is exactly one typed local-input
        // transaction: one revision step, one undo removes it.
        XCTAssertEqual(adapter.baseDocumentRevision, revisionBefore + 1)
        XCTAssertEqual(v2DocumentText(adapter), "abn")
        _ = adapter.undo()
        XCTAssertEqual(v2DocumentText(adapter), "ab")
        XCTAssertEqual(view.textView.reconciliationCount, 0)
    }

    func testStagingAutocorrectAcceptCommitsOneTransaction() {
        let bound = makeBoundView(html: "<p>teh </p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        setCollapsedCaret(in: view.textView, utf16Offset: 4)
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())

        let revisionBefore = adapter.baseDocumentRevision
        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 3),
            with: "the"
        )
        flushMain()

        XCTAssertEqual(v2DocumentText(adapter), "the ")
        XCTAssertEqual(adapter.baseDocumentRevision, revisionBefore + 1)
        XCTAssertEqual(view.textView.textStorage.string, "the ")
    }

    func testStagingNativeCorrectionUpdateCarriesAuthoritativePostSelection() throws {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        let delegate = EditorTextViewDelegateSpy()
        view.textView.editorDelegate = delegate
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())
        for character in "teh " {
            view.textView.insertText(String(character))
        }
        delegate.receivedUpdates.removeAll()
        delegate.selectionChanges.removeAll()

        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 3),
            with: "the"
        )
        flushMain()

        let updateJSON = try XCTUnwrap(delegate.receivedUpdates.last)
        let updateData = try XCTUnwrap(updateJSON.data(using: .utf8))
        let update = try XCTUnwrap(
            JSONSerialization.jsonObject(with: updateData) as? [String: Any]
        )
        let selection = try XCTUnwrap(update["selection"] as? [String: Any])
        XCTAssertEqual((selection["anchorScalar"] as? NSNumber)?.uint32Value, 4)
        XCTAssertEqual((selection["headScalar"] as? NSNumber)?.uint32Value, 4)
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 4, length: 0))
        let expectedDocPosition = EditorV2Shadow.scalarToDoc(id: view.editorId, scalar: 4)
        XCTAssertEqual(delegate.selectionChanges.last?.anchor, expectedDocPosition)
        XCTAssertEqual(delegate.selectionChanges.last?.head, expectedDocPosition)
    }

    func testNativeCorrectionProjectsRustCaretAfterLengthChange() {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())
        for character in "thueh" {
            view.textView.insertText(String(character))
        }

        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 4),
            with: "thrus"
        )
        setCollapsedCaret(in: view.textView, utf16Offset: 6)
        flushMain()

        XCTAssertEqual(v2DocumentText(adapter), "thrush")
        XCTAssertEqual(view.textView.textStorage.string, "thrush")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 6, length: 0))
        XCTAssertEqual(view.textView.currentLogicalScalarSelection()?.head, 6)
    }

    func testNativeCorrectionDoesNotAdoptTransientBeginningSelection() {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())
        for character in "thueh" {
            view.textView.insertText(String(character))
        }

        view.textView.textStorage.beginEditing()
        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 4),
            with: "thrus"
        )
        view.textView.selectedRange = NSRange(location: 0, length: 0)
        view.textView.textStorage.endEditing()
        flushMain()

        XCTAssertEqual(v2DocumentText(adapter), "thrush")
        XCTAssertEqual(view.textView.textStorage.string, "thrush")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 6, length: 0))
        XCTAssertEqual(view.textView.currentLogicalScalarSelection()?.head, 6)
    }

    func testNativeCorrectionAdoptsSubsequentBeginningSelection() {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())
        for character in "thueh" {
            view.textView.insertText(String(character))
        }

        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 4),
            with: "thrus"
        )
        setCollapsedCaret(in: view.textView, utf16Offset: 0)
        flushMain()

        XCTAssertEqual(v2DocumentText(adapter), "thrush")
        XCTAssertEqual(view.textView.textStorage.string, "thrush")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 0, length: 0))
        XCTAssertEqual(view.textView.currentLogicalScalarSelection()?.head, 0)
    }

    func testStagingAutocorrectPreservesAcceptedSpaceWhenNativeReplacementConsumesIt() {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())

        for character in "teh " {
            view.textView.insertText(String(character))
        }
        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 4),
            with: "the"
        )
        setCollapsedCaret(in: view.textView, utf16Offset: 3)

        view.textView.insertText("n")

        XCTAssertEqual(v2DocumentText(adapter), "the n")
        XCTAssertEqual(view.textView.textStorage.string, "the n")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 5, length: 0))
    }

    func testStagingAutocorrectQueuesSpaceDeliveredDuringRustRender() {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())

        for character in "thueh" {
            view.textView.insertText(String(character))
        }

        view.textView.onApplyingRustTextForTesting = { [weak textView = view.textView] in
            textView?.onApplyingRustTextForTesting = nil
            textView?.insertText(" ")
        }
        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 4),
            with: "thrus"
        )
        setCollapsedCaret(in: view.textView, utf16Offset: 6)
        flushMain {
            v2DocumentText(adapter) == "thrush "
                && view.textView.textStorage.string == "thrush "
                && view.textView.selectedRange == NSRange(location: 7, length: 0)
        }

        XCTAssertEqual(v2DocumentText(adapter), "thrush ")
        XCTAssertEqual(view.textView.textStorage.string, "thrush ")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 7, length: 0))
    }

    func testStagingAutocorrectDoesNotLetFollowingInputOvertakeDeferredSpace() {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())

        for character in "thueh" {
            view.textView.insertText(String(character))
        }

        view.textView.onApplyingRustTextForTesting = { [weak textView = view.textView] in
            textView?.onApplyingRustTextForTesting = nil
            textView?.insertText(" ")
        }
        view.textView.textStorage.replaceCharacters(
            in: NSRange(location: 0, length: 4),
            with: "thrus"
        )
        setCollapsedCaret(in: view.textView, utf16Offset: 6)

        view.textView.insertText("x")
        view.textView.insertText("y")
        flushMain {
            v2DocumentText(adapter) == "thrush xy"
                && view.textView.textStorage.string == "thrush xy"
                && view.textView.selectedRange == NSRange(location: 9, length: 0)
        }

        XCTAssertEqual(v2DocumentText(adapter), "thrush xy")
        XCTAssertEqual(view.textView.textStorage.string, "thrush xy")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 9, length: 0))
    }

    func testStagingAutocorrectReplacePreservesAcceptedSpaceImmediately() throws {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())

        for character in "teh " {
            view.textView.insertText(String(character))
        }
        let start = try XCTUnwrap(
            view.textView.position(from: view.textView.beginningOfDocument, offset: 0)
        )
        let end = try XCTUnwrap(view.textView.position(from: start, offset: 4))
        let correctionRange = try XCTUnwrap(view.textView.textRange(from: start, to: end))

        view.textView.replace(correctionRange, withText: "the")

        XCTAssertEqual(v2DocumentText(adapter), "the ")
        XCTAssertEqual(view.textView.textStorage.string, "the ")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 4, length: 0))
    }

    func testStagingSelectedReplacementCanRemoveTrailingSpace() throws {
        let bound = makeBoundView(html: "<p></p>")
        let view = bound.view
        let adapter = bound.adapter
        let window = bound.window
        defer { view.removeFromSuperview(); window.isHidden = true }
        flushMain()
        XCTAssertTrue(view.textView.becomeFirstResponder())

        for character in "teh " {
            view.textView.insertText(String(character))
        }

        let start = try XCTUnwrap(
            view.textView.position(from: view.textView.beginningOfDocument, offset: 0)
        )
        let end = try XCTUnwrap(view.textView.position(from: start, offset: 4))
        let replacementRange = try XCTUnwrap(view.textView.textRange(from: start, to: end))
        view.textView.selectedTextRange = replacementRange

        view.textView.replace(replacementRange, withText: "the")

        XCTAssertEqual(v2DocumentText(adapter), "the")
        XCTAssertEqual(view.textView.textStorage.string, "the")
        XCTAssertEqual(view.textView.selectedRange, NSRange(location: 3, length: 0))
    }

}
