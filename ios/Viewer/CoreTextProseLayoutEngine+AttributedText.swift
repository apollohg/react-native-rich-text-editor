import CoreText
import UIKit

private extension Int {
    func rendererSaturatingMultiply(_ other: Int) -> Int {
        let result = multipliedReportingOverflow(by: other)
        return result.overflow ? Int.max : result.partialValue
    }
}

private struct PlainTextTemplate {
    let font: UIFont
    let color: UIColor
    let resolvedColor: CGColor
    let spacing: CGFloat
    let traits: UITraitCollection
    let string: NSAttributedString
}

private struct PendingInlineNodeEdge {
    let side: EditorInlineNodeEdge.Side
    let range: NSRange
    let node: EditorInlineNodeRenderedBox
}

private struct OpenInlineNode {
    let node: EditorInlineNodeRenderedBox
    let docPos: UInt32
    let startEdge: NSRange
    let semanticIndex: Int
    var text = ""
}

extension CoreTextProseLayoutEngine {
    static let hardBreakText = "\n"
    private static let inlineNodeRetainedBytes = 256

    final class PlainTextPreparation {
        static let seedText = " "
        private var cached: PlainTextTemplate?

        func template(
            paint: PreparedTextPaint,
            spacing: CGFloat,
            build: () -> NSAttributedString
        ) -> NSAttributedString {
            let resolvedColor = paint.color.cgColor
            let traits = UITraitCollection.current
            if let cached, cached.font === paint.font, cached.color === paint.color,
               cached.resolvedColor == resolvedColor, cached.spacing == spacing,
               cached.traits.isEqual(traits) { return cached.string }
            let string = build()
            cached = PlainTextTemplate(
                font: paint.font,
                color: paint.color,
                resolvedColor: resolvedColor,
                spacing: spacing,
                traits: traits,
                string: string
            )
            return string
        }
    }

    func makeAttributedString(
        _ inlines: [ViewerInline],
        paint: PreparedTextPaint,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String,
        paragraphSpacing: CGFloat,
        ancestors: [String] = [],
        textPreparation: PlainTextPreparation? = nil
    ) -> PreparedAttributedBlock {
        var template: NSAttributedString?
        if let textPreparation, inlines.count == 1, theme.styleSheet == nil, paint.textValues.isEmpty,
           case let .text(text, marks) = inlines[0], !text.isEmpty, marks.isEmpty {
            template = textPreparation.template(paint: paint, spacing: paragraphSpacing) {
                let seed = makeAttributedString(
                    [.text(text: PlainTextPreparation.seedText, marks: [])],
                    paint: paint,
                    theme: theme,
                    warningSemanticGeneration: warningSemanticGeneration,
                    paragraphSpacing: paragraphSpacing
                )
                let immutable = NSAttributedString(attributedString: seed.string)
                plainTextTemplateBuildObserverForTesting?(immutable)
                return immutable
            }
        }
        let result = template.map { NSMutableAttributedString(attributedString: $0) } ?? NSMutableAttributedString()
        let immutableParagraphStyle: NSParagraphStyle?
        if template == nil {
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.paragraphSpacing = paragraphSpacing
            immutableParagraphStyle = unsafeDowncast(paragraphStyle.copy() as AnyObject, to: NSParagraphStyle.self)
        } else { immutableParagraphStyle = nil }
        var atoms: [PreparedAtomSpec] = []
        var inlineNodes: [PreparedInlineNodeSpec] = []
        var inlineNodeEdges: [PendingInlineNodeEdge] = []
        var openInlineNode: OpenInlineNode?
        var semanticRanges: [PreparedSemanticRange] = []
        var accessibilityRanges: [PreparedAccessibilityRange] = []

        func appendInlineNodeEdge(_ edge: String, side: EditorInlineNodeEdge.Side, node: EditorInlineNodeRenderedBox?) -> NSRange {
            var edgeAttributes = attributes(for: [], paint: paint, theme: theme, warningSemanticGeneration: warningSemanticGeneration, ancestors: ancestors)
            edgeAttributes[.paragraphStyle] = immutableParagraphStyle
            let range = NSRange(location: result.length, length: (edge as NSString).length)
            if let node {
                edgeAttributes[editorInlineNodeBoxAttribute] = node
                inlineNodeEdges.append(PendingInlineNodeEdge(side: side, range: range, node: node))
            }
            result.append(NSAttributedString(string: edge, attributes: edgeAttributes))
            return range
        }

        func appendAccessibilityRange(_ range: NSRange, label: String, role: PreparedAccessibilityRange.Role) {
            guard range.length > 0 else { return }
            if let previous = accessibilityRanges.last,
               previous.role == role,
               previous.range.upperBound == range.location {
                accessibilityRanges[accessibilityRanges.count - 1] = PreparedAccessibilityRange(
                    range: NSRange(location: previous.range.location, length: previous.range.length + range.length),
                    label: previous.label + label,
                    role: role
                )
            } else {
                accessibilityRanges.append(PreparedAccessibilityRange(range: range, label: label, role: role))
            }
        }

        for inline in inlines {
            switch inline {
            case let .text(text: text, marks: marks):
                let start = template == nil ? result.length : 0
                if template != nil {
                    result.replaceCharacters(in: NSRange(location: 0, length: result.length), with: text)
                } else {
                    var textAttributes = attributes(
                        for: marks,
                        paint: paint,
                        theme: theme,
                        warningSemanticGeneration: warningSemanticGeneration,
                        ancestors: ancestors,
                        inlineNodeTypography: openInlineNode?.node.typography
                    )
                    textAttributes[.paragraphStyle] = immutableParagraphStyle!
                    textAttributes[editorInlineNodeBoxAttribute] = openInlineNode?.node
                    result.append(NSAttributedString(string: text, attributes: textAttributes))
                }
                let range = NSRange(location: start, length: (text as NSString).length)
                openInlineNode?.text.append(text)
                let inlineNodeRole = openInlineNode.map { PreparedAccessibilityRange.Role.inlineNode(semanticIndex: $0.semanticIndex) }
                if let href = href(in: marks), !text.isEmpty {
                    let semanticIndex: Int
                    if case let .link(previous, previousHref, previousText)? = semanticRanges.last,
                       previousHref == href, previous.upperBound == range.location {
                        semanticRanges[semanticRanges.count - 1] = .link(range: NSRange(location: previous.location, length: previous.length + range.length), href: href, text: previousText + text)
                        semanticIndex = semanticRanges.count - 1
                    } else {
                        semanticRanges.append(.link(range: range, href: href, text: text))
                        semanticIndex = semanticRanges.count - 1
                    }
                    appendAccessibilityRange(range, label: text, role: inlineNodeRole ?? .link(semanticIndex: semanticIndex))
                } else {
                    appendAccessibilityRange(range, label: text, role: inlineNodeRole ?? .text)
                }
            case let .inlineNodeStart(nodeType: nodeType, docPos: docPos, attrsJSON: attrsJSON, edge: edge):
                let node = EditorInlineNodeRenderedBox(
                    box: EditorStyleBox(EditorTheme.inlineNodeStyle(for: nodeType, in: theme.inlineNodes)),
                    nodeType: nodeType,
                    attrsJSON: attrsJSON,
                    ordinal: inlineNodes.count
                )
                let startEdge = appendInlineNodeEdge(edge, side: .start, node: node)
                semanticRanges.append(.inlineNode(range: startEdge, nodeType: nodeType, docPos: docPos, text: "", attrsJSON: attrsJSON))
                openInlineNode = OpenInlineNode(node: node, docPos: docPos, startEdge: startEdge, semanticIndex: semanticRanges.count - 1)
            case let .inlineNodeEnd(edge: edge):
                let closing = openInlineNode
                openInlineNode = nil
                let endEdge = appendInlineNodeEdge(edge, side: .end, node: closing?.node)
                guard let closing else { continue }
                let range = NSRange(location: closing.startEdge.location, length: NSMaxRange(endEdge) - closing.startEdge.location)
                semanticRanges[closing.semanticIndex] = .inlineNode(
                    range: range,
                    nodeType: closing.node.nodeType,
                    docPos: closing.docPos,
                    text: closing.text,
                    attrsJSON: closing.node.attrsJSON
                )
                inlineNodes.append(PreparedInlineNodeSpec(range: range, startEdge: closing.startEdge, node: closing.node, semanticIndex: closing.semanticIndex))
            case let .atom(nodeType: nodeType, docPos: docPos, attrsJSON: attrsJSON, label: label):
                if nodeType == "hardBreak" || nodeType == "hard_break" {
                    RenderBridge.overrideTrailingParagraphSpacing(in: result, paragraphSpacing: 0)
                    let range = NSRange(location: result.length, length: 1)
                    var breakAttributes = baseAttributes(paint)
                    breakAttributes[editorInlineNodeBoxAttribute] = openInlineNode?.node
                    result.append(NSAttributedString(string: Self.hardBreakText, attributes: breakAttributes))
                    openInlineNode?.text.append(Self.hardBreakText)
                    let role = openInlineNode.map { PreparedAccessibilityRange.Role.inlineNode(semanticIndex: $0.semanticIndex) } ?? .text
                    appendAccessibilityRange(range, label: Self.hardBreakText, role: role)
                    continue
                }
                let appearance = atomAppearance(
                    nodeType: nodeType,
                    attrsJSON: attrsJSON,
                    paint: paint,
                    theme: theme,
                    warningSemanticGeneration: warningSemanticGeneration,
                    ancestors: ancestors
                )
                let displayLabel = label.isEmpty ? " " : label
                let labelLine = CTLineCreateWithAttributedString(
                    NSAttributedString(string: displayLabel, attributes: appearance.attributes)
                )
                var labelAscent: CGFloat = 0
                var labelDescent: CGFloat = 0
                var labelLeading: CGFloat = 0
                let labelWidth = CGFloat(CTLineGetTypographicBounds(labelLine, &labelAscent, &labelDescent, &labelLeading))
                let requestedHeight = EditorTheme.cgFloat(appearance.attributes[editorInlineLineHeightAttribute]) ?? 0
                let extra = max(0, requestedHeight - labelAscent - max(labelDescent, 2)) / 2
                let paddedWidth = labelWidth + appearance.padding.left + appearance.padding.right
                let metrics = PreparedAtomMetrics(
                    width: nodeType == "mention" ? paddedWidth : max(paint.font.lineHeight, paddedWidth),
                    ascent: labelAscent + extra + appearance.padding.top,
                    descent: max(labelDescent, 2) + extra + appearance.padding.bottom
                )
                let range = NSRange(location: result.length, length: 1)
                result.append(NSAttributedString(string: "\u{FFFC}", attributes: [
                    kCTRunDelegateAttributeName as NSAttributedString.Key: preparedAtomDelegate(metrics),
                    preparedAtomAttribute: nodeType
                ]))
                atoms.append(
                    PreparedAtomSpec(
                        range: range,
                        nodeType: nodeType,
                        docPos: docPos,
                        label: displayLabel,
                        metrics: metrics,
                        line: labelLine,
                        appearance: appearance
                    )
                )
                if nodeType == "mention" {
                    semanticRanges.append(.mention(range: range, docPos: docPos, label: displayLabel, attrsJSON: attrsJSON))
                    appendAccessibilityRange(
                        range,
                        label: displayLabel,
                        role: .mention(semanticIndex: semanticRanges.count - 1)
                    )
                } else {
                    appendAccessibilityRange(range, label: displayLabel, role: .text)
                }
            }
        }
        if !inlineNodeEdges.isEmpty {
            var paragraphLines: [NSRange: CTLine] = [:]
            for edge in inlineNodeEdges {
                let width = EditorInlineNodeEdgeTypesetting.resolvedWidth(edge.side, of: edge.node, edgeRange: edge.range, in: result) { paragraph in
                    if let line = paragraphLines[paragraph] { return line }
                    let line = CTLineCreateWithAttributedString(result.attributedSubstring(from: paragraph))
                    paragraphLines[paragraph] = line
                    return line
                }
                EditorInlineNodeEdgeTypesetting.applyCoreTextAttributes(
                    for: EditorInlineNodeEdge(side: edge.side, width: width),
                    to: result,
                    in: edge.range
                )
            }
            accessibilityRanges = Self.inlineNodeAccessibilityReadings(accessibilityRanges)
        }
        // NSMutableAttributedString retains UTF-16 storage, attribute runs,
        // atom delegates, and copied labels. This scales with every character,
        // even when a narrow width turns it into many CTLines.
        let stringBytes = result.length.rendererSaturatingMultiply(4)
        let attributeBytes = max(1, result.length).rendererSaturatingMultiply(48)
        let atomBytes = atoms.reduce(0) { partial, atom in
            partial + 256 + atom.label.utf8.count.rendererSaturatingMultiply(2)
        }
        let inlineNodeBytes = inlineNodes.reduce(0) { partial, inlineNode in
            partial + Self.inlineNodeRetainedBytes + inlineNode.node.attrsJSON.utf8.count.rendererSaturatingMultiply(2)
        }
        return PreparedAttributedBlock(
            string: result,
            atoms: atoms,
            inlineNodes: inlineNodes,
            semanticRanges: semanticRanges,
            accessibilityRanges: accessibilityRanges,
            retainedBytes: 256 + stringBytes + attributeBytes + atomBytes + inlineNodeBytes
        )
    }

    private static func inlineNodeAccessibilityReadings(_ ranges: [PreparedAccessibilityRange]) -> [PreparedAccessibilityRange] {
        var readings: [PreparedAccessibilityRange] = []
        var textRun: [PreparedAccessibilityRange] = []
        func flushTextRun() {
            defer { textRun.removeAll() }
            guard let first = textRun.first, let last = textRun.last,
                  textRun.contains(where: { if case .inlineNode = $0.role { true } else { false } })
            else {
                readings.append(contentsOf: textRun)
                return
            }
            readings.append(PreparedAccessibilityRange(
                range: NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location),
                label: textRun.map(\.label).joined(),
                role: .text,
                presence: .inlineNodesPlain
            ))
            readings.append(contentsOf: textRun.map {
                PreparedAccessibilityRange(range: $0.range, label: $0.label, role: $0.role, presence: .inlineNodesPressable)
            })
        }
        for range in ranges {
            switch range.role {
            case .text, .inlineNode:
                textRun.append(range)
            case .link, .mention:
                flushTextRun()
                readings.append(range)
            }
        }
        flushTextRun()
        return readings
    }

    func href(in marks: [FfiViewerMark]) -> String? {
        for mark in marks where mark.markType == "link" {
            if let href = jsonDictionary(mark.attrsJson)["href"] as? String, !href.isEmpty { return href }
        }
        return nil
    }

    func attributes(
        for marks: [FfiViewerMark],
        paint: PreparedTextPaint,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String,
        ancestors: [String] = [],
        inlineNodeTypography: [String: Any]? = nil
    ) -> [NSAttributedString.Key: Any] {
        let markValues: [Any] = marks.map { mark in
            var values = jsonDictionary(mark.attrsJson)
            values["type"] = mark.markType
            return values
        }
        if let sheet = theme.styleSheet {
            var base: [NSAttributedString.Key: Any] = [.font: paint.font, .foregroundColor: paint.color]
            EditorStyleSheet.applyText(paint.textValues, to: &base, scale: theme.fontScale)
            if let inlineNodeTypography {
                EditorStyleSheet.applyText(inlineNodeTypography, to: &base, scale: theme.fontScale)
            }
            var resolved = sheet.inlineAttributes(markValues, base: base, scale: theme.fontScale, ancestors: ancestors)
            for mark in marks where mark.markType == EditorStyleSheet.textStyleMark || mark.markType == EditorStyleSheet.fontMark {
                EditorStyleSheet.applyText(jsonDictionary(mark.attrsJson), to: &resolved, scale: theme.fontScale)
            }
            EditorStyleSheet.applyMarkAppearance(markValues, to: &resolved, bareHighlightColor: nil)
            return coreTextAttributes(resolved)
        }
        if marks.isEmpty && paint.textValues.isEmpty { return baseAttributes(paint) }
        var linkTheme: EditorLinkTheme?
        var linkBackground: UIColor?
        var fontFamily: String?
        var fontSize: CGFloat?
        var underline = false
        var useMonospace = false
        var strike = false
        var wantsBold = false
        var wantsItalic = false
        var hasLink = false
        for mark in marks {
            let values = jsonDictionary(mark.attrsJson)
            switch mark.markType {
            case "bold", "strong": wantsBold = true
            case "italic", "em": wantsItalic = true
            case "underline": underline = true
            case "strike", "strikethrough": strike = true
            case "code": useMonospace = true
            case "link":
                hasLink = true
                linkTheme = theme.link
                linkBackground = theme.link?.backgroundColor ?? linkBackground
                underline = underline || (theme.link?.underline ?? true)
            case EditorStyleSheet.textStyleMark, EditorStyleSheet.fontMark:
                if let family = values["fontFamily"] as? String, !family.isEmpty { fontFamily = family }
                if let markedSize = (values["fontSize"] as? NSNumber).map({ CGFloat(truncating: $0) }), markedSize.isFinite, markedSize > 0 {
                    fontSize = markedSize
                }
            default: break
            }
        }
        let linkStyle = linkTheme.map {
            EditorTextStyle(fontFamily: $0.fontFamily, fontSize: $0.fontSize, fontWeight: $0.fontWeight, fontStyle: $0.fontStyle)
        }
        var font = ViewerFontEnvironment.shared.resolveFont(
            style: linkStyle,
            fallback: paint.font,
            fontScale: theme.fontScale,
            semanticGeneration: warningSemanticGeneration
        )
        let scaledMarkSize = fontSize.map { $0 * theme.fontScale }
        if let fontFamily {
            font = ViewerFontEnvironment.shared.resolveFont(
                family: fontFamily,
                size: scaledMarkSize ?? font.pointSize,
                fallback: font,
                semanticGeneration: warningSemanticGeneration
            )
        }
        if let scaledMarkSize { font = font.withSize(scaledMarkSize) }
        var markTraits: UIFontDescriptor.SymbolicTraits = []
        if wantsBold { markTraits.insert(.traitBold) }
        if wantsItalic { markTraits.insert(.traitItalic) }
        if useMonospace {
            font = ViewerFontEnvironment.shared.resolveFont(
                family: "monospace",
                size: font.pointSize,
                fallback: font,
                additionalTraits: markTraits,
                semanticGeneration: warningSemanticGeneration
            )
        } else {
            font = ViewerFontEnvironment.shared.resolveFont(
                family: nil,
                size: font.pointSize,
                fallback: font,
                additionalTraits: markTraits,
                semanticGeneration: warningSemanticGeneration
            )
        }
        var attributes = baseAttributes(paint)
        var appearance: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: hasLink ? linkTheme?.color ?? UIColor.systemBlue : paint.color
        ]
        if let linkBackground { appearance[.backgroundColor] = linkBackground }
        // An explicit text-color mark is document content and therefore wins
        // over link-theme paint regardless of compiler mark ordering.
        EditorStyleSheet.applyMarkAppearance(markValues, to: &appearance, bareHighlightColor: EditorTheme.color(from: EditorStyleSheet.defaultHighlightColor))
        attributes.merge(coreTextAttributes(appearance)) { _, new in new }
        if underline { attributes[kCTUnderlineStyleAttributeName as NSAttributedString.Key] = NSNumber(value: CTUnderlineStyle.single.rawValue) }
        if strike { attributes[preparedStrikeAttribute] = NSNumber(value: true) }
        return attributes
    }

    func strikeFragments(
        for line: CTLine,
        lineOrigin: CGPoint,
        displayScale: CGFloat
    ) -> [PreparedProseFragment] {
        let unit = displayScale.isFinite && displayScale > 0 ? 1 / displayScale : 1
        return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).flatMap { run -> [PreparedProseFragment] in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard (attributes[preparedStrikeAttribute.rawValue] as? NSNumber)?.boolValue == true,
                  let colorValue = attributes[kCTForegroundColorAttributeName as String]
            else { return [] }
            guard let color = (attributes[NSAttributedString.Key.strikethroughColor.rawValue] as? UIColor)?.cgColor ?? coreTextColor(colorValue) else { return [] }
            var ascent: CGFloat = 0
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, nil, nil))
            let stringRange = CTRunGetStringRange(run)
            let start = CGFloat(CTLineGetOffsetForStringIndex(line, stringRange.location, nil))
            let end = CGFloat(CTLineGetOffsetForStringIndex(line, stringRange.location + stringRange.length, nil))
            let extent = max(width, abs(end - start))
            guard extent.isFinite, extent > 0, ascent.isFinite, ascent > 0 else { return [] }
            let thickness = max(unit, min(2, ascent * 0.08))
            let centerY = lineOrigin.y - ascent * 0.35
            let style = NSUnderlineStyle(rawValue: attributes[NSAttributedString.Key.strikethroughStyle.rawValue] as? Int ?? NSUnderlineStyle.single.rawValue)
            let dotted = style.contains(.patternDot)
            let dashed = style.contains(.patternDash)
            let doubleLine = style.rawValue & 0xff == NSUnderlineStyle.double.rawValue
            var result: [PreparedProseFragment] = []
            for offset: CGFloat in doubleLine ? [-thickness, thickness] : [0] {
                var x: CGFloat = 0
                while x < extent {
                    let length = min(extent - x, dotted ? thickness : (dashed ? thickness * 4 : extent))
                    result.append(PreparedProseFragment(
                        kind: .strike,
                        bounds: CGRect(x: lineOrigin.x + min(start, end) + x, y: centerY + offset - thickness / 2, width: length, height: thickness),
                        color: color,
                        cornerRadius: dotted ? thickness / 2 : 0,
                        strokeWidth: thickness
                    ))
                    x += length + thickness * 2
                }
            }
            return result
        }
    }

    private func coreTextAttributes(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var result = attributes
        if let font = attributes[.font] as? UIFont { result[kCTFontAttributeName as NSAttributedString.Key] = Self.coreTextFont(from: font) }
        if let color = attributes[.foregroundColor] as? UIColor { result[kCTForegroundColorAttributeName as NSAttributedString.Key] = color.cgColor }
        if let color = attributes[.backgroundColor] as? UIColor { result[kCTBackgroundColorAttributeName as NSAttributedString.Key] = color.cgColor }
        if let color = attributes[.underlineColor] as? UIColor { result[kCTUnderlineColorAttributeName as NSAttributedString.Key] = color.cgColor }
        if let decoration = attributes[.underlineStyle] { result[kCTUnderlineStyleAttributeName as NSAttributedString.Key] = decoration }
        if let spacing = attributes[.kern] { result[kCTKernAttributeName as NSAttributedString.Key] = spacing }
        if let offset = attributes[.baselineOffset] { result[kCTBaselineOffsetAttributeName as NSAttributedString.Key] = offset }
        if let decoration = attributes[.strikethroughStyle] as? Int, decoration != 0 { result[preparedStrikeAttribute] = NSNumber(value: true) }
        return result
    }

    func baseAttributes(_ paint: PreparedTextPaint) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.font: paint.font, .foregroundColor: paint.color]
        if paint.textValues.isEmpty {
            attributes[kCTFontAttributeName as NSAttributedString.Key] = Self.coreTextFont(from: paint.font)
            attributes[kCTForegroundColorAttributeName as NSAttributedString.Key] = paint.color.cgColor
            return attributes
        }
        EditorStyleSheet.applyText(paint.textValues, to: &attributes)
        return coreTextAttributes(attributes)
    }

    func makeListMarker(
        _ context: ViewerListContext,
        nestingDepth: Int,
        paint: PreparedTextPaint,
        theme: PreparedProseTheme,
        ancestors: [String] = []
    ) -> PreparedListMarker {
        let marker = theme.styleSheet?.resolvedValues("listMarker", ancestors: ancestors) ?? [:]
        let ordered = (marker["ordered"] as? [String: Any]).map(EditorOrderedListMarkerTheme.init(dictionary:)) ?? theme.orderedListMarker
        let color = EditorTheme.color(from: marker["color"]) ?? theme.listMarkerColor
        let scale: CGFloat
        if theme.styleSheet != nil {
            scale = !context.ordered && context.kind != "task"
                ? EditorTheme.cgFloat(marker["scale"])
                ?? LayoutConstants.unorderedListMarkerFontScale
                : 1
            if !context.ordered, context.kind != "task" {
                let diameter = EditorLayoutManager.unorderedBulletDrawingRect(usedRect: .zero, lineFragmentRect: .zero, markerWidth: 0, baselineY: 0, baseFont: paint.font, markerScale: scale, origin: .zero).width
                return PreparedListMarker(line: nil, label: "•", width: diameter, ascent: diameter / 2, descent: diameter / 2, checked: false)
            }
        } else {
            scale = !context.ordered && context.kind != "task" ? max(0.01, theme.listMarkerScale) : 1
        }
        let font = paint.font.withSize(max(1, paint.font.pointSize * scale))
        let label: String
        if context.kind == "task" {
            label = ""
        } else if context.ordered {
            label = OrderedListMarkerFormatter.label(
                index: UInt32(exactly: context.index) ?? 0,
                nestingDepth: nestingDepth,
                theme: ordered
            )
        } else {
            label = "•"
        }
        guard !label.isEmpty else {
            let side = theme.styleSheet?.checkbox(checked: context.checked, ancestors: ancestors).number("size", fallback: 24) ?? max(font.lineHeight, font.pointSize)
            return PreparedListMarker(line: nil, label: label, width: side, ascent: side * 0.75, descent: side * 0.25, checked: context.checked)
        }
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: label,
                attributes: [
                    kCTFontAttributeName as NSAttributedString.Key: Self.coreTextFont(from: font),
                    kCTForegroundColorAttributeName as NSAttributedString.Key: color.cgColor
                ]
            )
        )
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let imageBounds = CTLineGetImageBounds(line, nil)
        let visualAscent = imageBounds.isNull || imageBounds.isEmpty ? ascent : imageBounds.maxY
        let visualDescent = imageBounds.isNull || imageBounds.isEmpty ? descent : -imageBounds.minY
        return PreparedListMarker(line: line, label: label, width: max(1, width), ascent: visualAscent, descent: visualDescent, checked: context.checked)
    }

    private func atomAppearance(
        nodeType: String,
        attrsJSON: String,
        paint: PreparedTextPaint,
        theme: PreparedProseTheme,
        warningSemanticGeneration: String,
        ancestors: [String]
    ) -> PreparedAtomAppearance {
        if nodeType == "mention" {
            let values = jsonDictionary(attrsJSON)
            let localMention = (values["mentionTheme"] as? [String: Any]).map(EditorMentionTheme.init(dictionary:))
            var globalMention = theme.mention
            if let sheet = theme.styleSheet, !sheet.rules.isEmpty {
                let projection = EditorTheme.legacyProjection(
                    styles: ["mention": sheet.resolvedValues("mention", ancestors: ancestors)],
                    root: theme.mentionOverrides.map { ["mentions": $0] } ?? [:]
                )
                globalMention = (projection["mentions"] as? [String: Any]).map(EditorMentionTheme.init(dictionary:))
            }
            let mention = (globalMention?.merged(with: localMention) ?? localMention)?.node
            var attributes = baseAttributes(paint)
            if let weight = mention?.fontWeight {
                let font = ViewerFontEnvironment.shared.resolveFont(
                    style: EditorTextStyle(fontWeight: weight),
                    fallback: paint.font,
                    fontScale: 1,
                    semanticGeneration: warningSemanticGeneration
                )
                attributes[kCTFontAttributeName as NSAttributedString.Key] = Self.coreTextFont(from: font)
            }
            attributes[kCTForegroundColorAttributeName as NSAttributedString.Key] = (mention?.textColor ?? paint.color).cgColor
            if let values = mention?.style, !values.isEmpty {
                var styled: [NSAttributedString.Key: Any] = [.font: paint.font, .foregroundColor: mention?.textColor ?? paint.color]
                EditorStyleSheet.applyText(values, to: &styled, scale: theme.fontScale)
                var boxValues = values
                boxValues["backgroundColor"] = values["backgroundColor"] ?? "#007aff1f"
                let box = EditorStyleBox(boxValues)
                return PreparedAtomAppearance(styleBox: box, attributes: coreTextAttributes(styled), background: box.color("backgroundColor") ?? .clear, borderColor: nil, borderWidth: 0, radius: 0, padding: box.mentionInsets)
            }
            return PreparedAtomAppearance(
                attributes: attributes,
                background: mention?.backgroundColor ?? UIColor.systemBlue.withAlphaComponent(0.12),
                borderColor: mention?.borderColor,
                borderWidth: max(0, mention?.borderWidth ?? 0),
                radius: max(0, mention?.borderRadius ?? 6),
                padding: UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
            )
        }
        return PreparedAtomAppearance(
            attributes: baseAttributes(paint),
            background: UIColor.systemGray5,
            borderColor: nil,
            borderWidth: 0,
            radius: 5,
            padding: UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        )
    }

    func jsonDictionary(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return value
    }

}

extension CoreTextProseLayoutEngine {
    private func coreTextColor(_ value: Any) -> CGColor? {
        guard CFGetTypeID(value as CFTypeRef) == CGColor.typeID else { return nil }
        return unsafeDowncast(value as AnyObject, to: CGColor.self)
    }

    func inlineBackgroundFragments(for line: CTLine, bounds: CGRect) -> [PreparedProseFragment] {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTBackgroundColorAttributeName as String] else { return nil }
            guard let color = coreTextColor(value) else { return nil }
            let range = CTRunGetStringRange(run)
            let start = CGFloat(CTLineGetOffsetForStringIndex(line, range.location, nil))
            let end = CGFloat(CTLineGetOffsetForStringIndex(line, range.location + range.length, nil))
            return PreparedProseFragment(kind: .background, bounds: CGRect(x: bounds.minX + min(start, end), y: bounds.minY, width: abs(end - start), height: bounds.height), color: color)
        }
    }
}
