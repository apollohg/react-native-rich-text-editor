import CoreText
import UIKit
import XCTest

final class InlineNodeEdgeWrapTests: XCTestCase {
    static let startEdge = "\u{FFFC}\u{2060}"
    static let endEdge = "\u{2060}\u{FFFC}"

    private static let edgeWidth: CGFloat = 4
    private static let fontSize: CGFloat = 17
    private static let geometryTolerance: CGFloat = 0.5
    private static let unboundedExtent: CGFloat = 10_000
    private static let wordSeparator = " "
    private static let leadingText = "aaaa" + wordSeparator
    private static let trailingText = wordSeparator + "bbbb"
    private static let firstNodeWord = "xxxx"
    private static let wrappingNodeText = firstNodeWord + wordSeparator + "yyyy"
    private static let unbreakableCharacter = "x"
    private static let unbreakableNodeLength = 60
    private static let unbreakableNodeText = String(repeating: unbreakableCharacter, count: unbreakableNodeLength)
    private static let unbreakableCharactersPerLine = 20
    private static let startEdgeMarker = "«"
    private static let endEdgeMarker = "»"

    private enum Stack: String, CaseIterable {
        case textKit
        case coreText
    }

    private struct Chip {
        let string: NSAttributedString
        let startEdge: NSRange
        let text: NSRange
        let endEdge: NSRange
    }

    private struct TextKitLayout {
        let storage: NSTextStorage
        let manager: EditorLayoutManager
    }

    func testStartEdgeStaysWithFirstNodeCharacter() {
        let width = measuredWidth(Self.leadingText) + Self.edgeWidth + measuredWidth(Self.firstNodeWord) / 2
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: "", edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: width, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: width)
            let firstTextLine = lines.first { NSLocationInRange(chip.text.location, $0) }
            XCTAssertNotNil(firstTextLine, context)
            XCTAssertEqual(firstTextLine.map { NSIntersectionRange($0, chip.startEdge) }, chip.startEdge, context)
            XCTAssertGreaterThan(lines.count, 1, "The width must force a wrap near the start edge. \(context)")
        }
    }

    func testEndEdgeStaysWithLastNodeCharacter() {
        let width = measuredWidth(Self.leadingText) + Self.edgeWidth + measuredWidth(Self.wrappingNodeText) + Self.edgeWidth / 2
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: width, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: width)
            let lastTextLine = lines.first { NSLocationInRange(NSMaxRange(chip.text) - 1, $0) }
            XCTAssertNotNil(lastTextLine, context)
            XCTAssertEqual(lastTextLine.map { NSIntersectionRange($0, chip.endEdge) }, chip.endEdge, context)
        }
    }

    func testWrapIsAllowedBeforeStartEdgeAndAfterEndEdge() {
        let beforeStartWidth = measuredWidth(Self.leadingText) + Self.edgeWidth / 2
        let afterEndWidth = measuredWidth(Self.leadingText) + measuredWidth(Self.wrappingNodeText) + Self.edgeWidth * 2 + Self.edgeWidth / 2
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let narrow = lines(chip, width: beforeStartWidth, stack: stack)
            let narrowContext = describe(narrow, in: chip, stack: stack, width: beforeStartWidth)
            XCTAssertGreaterThan(narrow.count, 1, narrowContext)
            XCTAssertEqual(narrow.dropFirst().first?.location, chip.startEdge.location, narrowContext)

            let wide = lines(chip, width: afterEndWidth, stack: stack)
            let wideContext = describe(wide, in: chip, stack: stack, width: afterEndWidth)
            let firstTrailingWordCharacter = NSMaxRange(chip.endEdge) + (Self.wordSeparator as NSString).length
            XCTAssertGreaterThan(wide.count, 1, wideContext)
            XCTAssertEqual(wide.dropFirst().first?.location, firstTrailingWordCharacter, wideContext)
        }
    }

    func testEdgeAdvancesExactlyItsWidthAndAddsNoHeight() {
        let plain = Self.leadingText + Self.wrappingNodeText + Self.trailingText
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.wrappingNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: Self.unboundedExtent, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: Self.unboundedExtent)
            XCTAssertEqual(lines.count, 1, context)
            let startAdvance = horizontalOffset(at: chip.text.location, in: chip.string, stack: stack)
                - horizontalOffset(at: chip.startEdge.location, in: chip.string, stack: stack)
            let endAdvance = horizontalOffset(at: NSMaxRange(chip.endEdge), in: chip.string, stack: stack)
                - horizontalOffset(at: chip.endEdge.location, in: chip.string, stack: stack)
            XCTAssertEqual(startAdvance, Self.edgeWidth, accuracy: Self.geometryTolerance, "start edge advance. \(context)")
            XCTAssertEqual(endAdvance, Self.edgeWidth, accuracy: Self.geometryTolerance, "end edge advance. \(context)")
            let plainHeight = lineHeight(of: NSAttributedString(string: plain, attributes: [.font: font]), stack: stack)
            XCTAssertEqual(lineHeight(of: chip.string, stack: stack), plainHeight, accuracy: Self.geometryTolerance, "line height. \(context)")
        }
    }

    func testUnbreakableNodeTextWiderThanTheLineKeepsEdgesAttached() {
        let width = measuredWidth(String(repeating: Self.unbreakableCharacter, count: Self.unbreakableCharactersPerLine))
        for stack in Stack.allCases {
            let chip = self.chip(before: Self.leadingText, text: Self.unbreakableNodeText, after: Self.trailingText, edgeWidth: Self.edgeWidth, stack: stack)
            let lines = self.lines(chip, width: width, stack: stack)
            let context = describe(lines, in: chip, stack: stack, width: width)
            let firstTextLine = lines.first { NSLocationInRange(chip.text.location, $0) }
            let lastTextLine = lines.first { NSLocationInRange(NSMaxRange(chip.text) - 1, $0) }
            XCTAssertEqual(firstTextLine.map { NSIntersectionRange($0, chip.startEdge) }, chip.startEdge, context)
            XCTAssertEqual(lastTextLine.map { NSIntersectionRange($0, chip.endEdge) }, chip.endEdge, context)
            XCTAssertNotEqual(firstTextLine, lastTextLine, "The node text must wrap across lines. \(context)")
            XCTAssertEqual(lines.first?.location, 0, context)
            XCTAssertEqual(lines.last.map(NSMaxRange), chip.string.length, context)
            for (previous, next) in zip(lines, lines.dropFirst()) {
                XCTAssertEqual(NSMaxRange(previous), next.location, "Lines must cover the string without gaps. \(context)")
            }
        }
    }

    private var font: UIFont {
        UIFont.systemFont(ofSize: Self.fontSize)
    }

    private func measuredWidth(_ string: String) -> CGFloat {
        NSAttributedString(string: string, attributes: [.font: font]).size().width
    }

    private func chip(before: String, text: String, after: String, edgeWidth: CGFloat, stack: Stack) -> Chip {
        let string = NSMutableAttributedString(
            string: before + Self.startEdge + text + Self.endEdge + after,
            attributes: [.font: font]
        )
        let startEdge = NSRange(location: (before as NSString).length, length: (Self.startEdge as NSString).length)
        let textRange = NSRange(location: NSMaxRange(startEdge), length: (text as NSString).length)
        let endEdge = NSRange(location: NSMaxRange(textRange), length: (Self.endEdge as NSString).length)
        let edges: [(EditorInlineNodeEdge.Side, NSRange)] = [(.start, startEdge), (.end, endEdge)]
        for (side, range) in edges {
            let edge = EditorInlineNodeEdge(side: side, width: edgeWidth)
            switch stack {
            case .textKit:
                string.addAttribute(editorInlineNodeEdgeAttribute, value: edge, range: range)
            case .coreText:
                EditorInlineNodeEdgeTypesetting.applyCoreTextAttributes(for: edge, to: string, in: range)
            }
        }
        return Chip(string: string, startEdge: startEdge, text: textRange, endEdge: endEdge)
    }

    private func lines(_ chip: Chip, width: CGFloat, stack: Stack) -> [NSRange] {
        switch stack {
        case .textKit: return textKitLines(chip.string, width: width)
        case .coreText: return coreTextLines(chip.string, width: width)
        }
    }

    private func textKitLayout(_ text: NSAttributedString, width: CGFloat) -> TextKitLayout {
        let storage = NSTextStorage(attributedString: text)
        let manager = EditorLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: Self.unboundedExtent))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return TextKitLayout(storage: storage, manager: manager)
    }

    private func textKitLines(_ text: NSAttributedString, width: CGFloat) -> [NSRange] {
        let layout = textKitLayout(text, width: width)
        var lines: [NSRange] = []
        layout.manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.manager.numberOfGlyphs)) { _, _, _, glyphRange, _ in
            lines.append(layout.manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil))
        }
        return lines
    }

    private func coreTextLines(_ text: NSAttributedString, width: CGFloat) -> [NSRange] {
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var lines: [NSRange] = []
        var location = 0
        while location < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, location, Double(width)))
            lines.append(NSRange(location: location, length: count))
            location += count
        }
        return lines
    }

    private func horizontalOffset(at characterIndex: Int, in text: NSAttributedString, stack: Stack) -> CGFloat {
        switch stack {
        case .textKit:
            let layout = textKitLayout(text, width: Self.unboundedExtent)
            return layout.manager.location(forGlyphAt: layout.manager.glyphIndexForCharacter(at: characterIndex)).x
        case .coreText:
            return CTLineGetOffsetForStringIndex(CTLineCreateWithAttributedString(text), characterIndex, nil)
        }
    }

    private func lineHeight(of text: NSAttributedString, stack: Stack) -> CGFloat {
        switch stack {
        case .textKit:
            let layout = textKitLayout(text, width: Self.unboundedExtent)
            return layout.manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height
        case .coreText:
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), &ascent, &descent, &leading)
            return ascent + descent + leading
        }
    }

    private func describe(_ lines: [NSRange], in chip: Chip, stack: Stack, width: CGFloat) -> String {
        let source = chip.string.string as NSString
        let rendered = lines.map { line -> String in
            let text = (line.location..<NSMaxRange(line)).map { index -> String in
                if NSLocationInRange(index, chip.startEdge) { return Self.startEdgeMarker }
                if NSLocationInRange(index, chip.endEdge) { return Self.endEdgeMarker }
                return source.substring(with: NSRange(location: index, length: 1))
            }.joined()
            return "\(NSStringFromRange(line)) \"\(text)\""
        }
        return "[\(stack.rawValue) width \(width)] start \(NSStringFromRange(chip.startEdge)) end \(NSStringFromRange(chip.endEdge)) lines: \(rendered.joined(separator: " | "))"
    }
}
