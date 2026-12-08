import UIKit

enum EditorAccessibilityText {
    case checkedTask
    case uncheckedTask

    var localized: String {
        switch self {
        case .checkedTask:
            return Self.string("editor.accessibility.checkedTask", "checked")
        case .uncheckedTask:
            return Self.string("editor.accessibility.uncheckedTask", "unchecked")
        }
    }

    private static func string(_ key: String, _ value: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: Bundle(for: EditorTextView.self), value: value, comment: "")
    }

    private static let placeholderCharacters = CharacterSet(charactersIn:
        LayoutConstants.objectReplacementCharacter
            + RenderBridge.rootTableAnchor
            + String(EditorTextView.emptyBlockPlaceholderScalar)
    )
    private static let markerSeparator = " "

    static func spokenText(of text: NSAttributedString) -> NSAttributedString {
        let spoken = NSMutableAttributedString()
        let string = text.string as NSString
        var paragraphStart = 0
        while paragraphStart < string.length {
            let paragraph = string.paragraphRange(for: NSRange(location: paragraphStart, length: 0))
            if let marker = listMarker(at: paragraph.location, in: text) {
                spoken.append(NSAttributedString(string: marker + markerSeparator))
            }
            spoken.append(text.attributedSubstring(from: paragraph))
            paragraphStart = NSMaxRange(paragraph)
        }
        removeInlineNodeEdges(from: spoken)
        removePlaceholders(from: spoken)
        return spoken
    }

    private static func listMarker(at paragraphStart: Int, in text: NSAttributedString) -> String? {
        guard !RenderBridge.isListContinuationParagraph(paragraphStart, in: text),
              let listContext = text.attribute(
                  RenderBridgeAttributes.listMarkerContext,
                  at: paragraphStart,
                  effectiveRange: nil
              ) as? [String: Any]
        else { return nil }
        if (listContext["kind"] as? String) == "task" {
            let checked = (listContext["checked"] as? NSNumber)?.boolValue ?? false
            return (checked ? Self.checkedTask : Self.uncheckedTask).localized
        }
        let orderedLabel = text.attribute(
            RenderBridgeAttributes.orderedListMarkerLabel,
            at: paragraphStart,
            effectiveRange: nil
        ) as? String
        return orderedLabel ?? RenderBridge.listMarkerString(listContext: listContext)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func removeInlineNodeEdges(from text: NSMutableAttributedString) {
        text.enumerateAttribute(editorInlineNodeEdgeAttribute, in: NSRange(location: 0, length: text.length), options: [.reverse]) { edge, range, _ in
            if edge != nil { text.deleteCharacters(in: range) }
        }
    }

    private static func removePlaceholders(from text: NSMutableAttributedString) {
        var range = (text.string as NSString).rangeOfCharacter(from: placeholderCharacters, options: .backwards)
        while range.location != NSNotFound {
            text.deleteCharacters(in: range)
            range = (text.string as NSString).rangeOfCharacter(
                from: placeholderCharacters,
                options: .backwards,
                range: NSRange(location: 0, length: range.location)
            )
        }
    }
}

extension EditorTextView {
    override var accessibilityAttributedValue: NSAttributedString? {
        get { EditorAccessibilityText.spokenText(of: textStorage) }
        set { }
    }

    override var accessibilityValue: String? {
        get { accessibilityAttributedValue?.string }
        set { }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            let inherited = super.accessibilityCustomActions
            let pressActions = inlineNodePressAccessibilityActions()
            return pressActions.isEmpty ? inherited : (inherited ?? []) + pressActions
        }
        set { super.accessibilityCustomActions = newValue }
    }

    func inlineNodePressAccessibilityActions() -> [UIAccessibilityCustomAction] {
        guard inlineNodePressEnabled, editorLayoutManager.holdsInlineNodeEdges else { return [] }
        return inlineNodeRanges(touching: selectedRange)
            .compactMap(inlineNodeHit(forCharacterRange:))
            .map(inlineNodePressAction)
    }

    private func inlineNodePressAction(_ hit: EditorInlineNodeHit) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: hit.text) { [weak self] _ in
            guard let self, self.inlineNodePressEnabled,
                  self.inlineNodeHit(forCharacterRange: hit.characterRange) == hit
            else { return false }
            self.onInlineNodePress?(hit)
            return true
        }
    }
}
