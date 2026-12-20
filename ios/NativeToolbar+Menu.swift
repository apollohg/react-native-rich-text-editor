import UIKit

extension EditorAccessoryToolbarView {
    func makeGroupMenu(item: NativeToolbarItem) -> UIMenu? {
        guard item.type == .group else { return nil }
        let actions = item.items.map { child in
            let state = buttonState(for: child, state: currentState)
            let image: UIImage?
            if child.type == .textColor {
                image = ToolbarSwatchImage.make(colorString: child.textColor)
            } else if let source = child.icon?.imageSource {
                imageLoader.load(source)
                image = imageLoader.image(for: source).map {
                    ToolbarImageLoader.rendered(
                        $0,
                        source: source,
                        size: resolvedButtonIconSize(for: child),
                        tintable: child.icon?.tintable ?? true
                    )
                }
            } else if let name = child.icon?.resolvedSFSymbolName(), let symbol = UIImage(systemName: name) {
                image = symbol
            } else if child.icon?.defaultId != nil, let glyph = child.icon?.resolvedGlyphText() {
                let text = NSAttributedString(string: glyph, attributes: [
                    .font: UIFont.systemFont(ofSize: resolvedButtonIconSize(for: child), weight: .semibold)
                ])
                image = UIGraphicsImageRenderer(size: text.size()).image { _ in
                    text.draw(at: .zero)
                }.withRenderingMode(.alwaysTemplate)
            } else {
                image = nil
            }
            var title = child.label ?? child.icon?.resolvedGlyphText() ?? "Item"
            if child.icon?.imageSource != nil, image == nil {
                let fallback = child.icon?.resolvedGlyphText() ?? "?"
                if fallback != title {
                    title = "\(fallback) \(title)"
                }
            }
            return UIAction(
                title: title,
                image: image,
                identifier: nil,
                discoverabilityTitle: child.label,
                attributes: menuActionAttributes(for: child, enabled: state.enabled),
                state: state.active ? .on : .off
            ) { [weak self] _ in
                self?.handleToolbarButtonPress(child)
            }
        }
        guard !actions.isEmpty else { return nil }
        if item.menuLayout == .palette, #available(iOS 17.0, *) {
            return UIMenu(title: item.label ?? "", children: [
                UIMenu(options: [.displayInline, .displayAsPalette], children: actions)
            ])
        }
        return UIMenu(title: item.label ?? "", children: actions)
    }

    private func menuActionAttributes(for child: NativeToolbarItem, enabled: Bool) -> UIMenuElement.Attributes {
        guard enabled else { return [.disabled] }
        return child.type == .textColor ? [] : [.keepsMenuPresented]
    }
}

enum ToolbarSwatchImage {
    private static let diameter: CGFloat = 22
    private static let outlineWidth: CGFloat = 1
    private static let defaultStrokeWidth: CGFloat = 1.5
    private static let diagonalUnitOffset = CGFloat(0.5.squareRoot())

    static func make(colorString: String?) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        let fill = colorString.flatMap { EditorTheme.color(from: $0) }
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let inset = max(outlineWidth, defaultStrokeWidth) / 2
            let circle = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            let outline = UIBezierPath(ovalIn: circle)
            guard let fill else {
                UIColor.secondaryLabel.setStroke()
                outline.lineWidth = defaultStrokeWidth
                outline.stroke()
                let offset = circle.width / 2 * diagonalUnitOffset
                let diagonal = UIBezierPath()
                diagonal.move(to: CGPoint(x: circle.midX - offset, y: circle.midY + offset))
                diagonal.addLine(to: CGPoint(x: circle.midX + offset, y: circle.midY - offset))
                diagonal.lineWidth = defaultStrokeWidth
                diagonal.stroke()
                return
            }
            fill.setFill()
            outline.fill()
            UIColor.separator.setStroke()
            outline.lineWidth = outlineWidth
            outline.stroke()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}
