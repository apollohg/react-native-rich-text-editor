import CoreText
import UIKit

let editorInlineNodeEdgeAttribute = NSAttributedString.Key("com.apollohg.editor.inlineNodeEdge")

final class EditorInlineNodeEdge: NSObject {
    enum Side {
        case start
        case end
    }

    let side: Side
    let width: CGFloat

    init(side: Side, width: CGFloat) {
        self.side = side
        self.width = width
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(side)
        hasher.combine(width)
        return hasher.finalize()
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? EditorInlineNodeEdge else { return false }
        return side == other.side && width == other.width
    }
}

enum EditorInlineNodeEdgeTypesetting {
    static func applyCoreTextAttributes(for edge: EditorInlineNodeEdge, to text: NSMutableAttributedString, in range: NSRange) {
        text.addAttributes([
            kCTRunDelegateAttributeName as NSAttributedString.Key: zeroHeightRunDelegate(width: 0),
            .foregroundColor: UIColor.clear,
            kCTForegroundColorAttributeName as NSAttributedString.Key: UIColor.clear.cgColor
        ], range: range)
        text.addAttribute(
            kCTRunDelegateAttributeName as NSAttributedString.Key,
            value: zeroHeightRunDelegate(width: edge.width),
            range: firstGlyphRange(in: text, edgeRange: range)
        )
    }

    private static func zeroHeightRunDelegate(width: CGFloat) -> CTRunDelegate {
        preparedAtomDelegate(PreparedAtomMetrics(width: width, ascent: 0, descent: 0))
    }

    private static func firstGlyphRange(in text: NSAttributedString, edgeRange: NSRange) -> NSRange {
        var location = edgeRange.location
        for scalar in (text.string as NSString).substring(with: edgeRange).unicodeScalars {
            let length = scalar.utf16.count
            if !scalar.properties.isDefaultIgnorableCodePoint {
                return NSRange(location: location, length: length)
            }
            location += length
        }
        return NSRange(location: edgeRange.location, length: 0)
    }
}
