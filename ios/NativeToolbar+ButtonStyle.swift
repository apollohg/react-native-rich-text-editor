import UIKit

extension EditorAccessoryToolbarView {
    func buttonState(
        for item: NativeToolbarItem,
        state: NativeToolbarState
    ) -> (enabled: Bool, active: Bool) {
        switch item.type {
        case .mark:
            let mark = item.mark ?? ""
            return (
                enabled: state.allowedMarks.contains(mark),
                active: state.marks[mark] == true
            )
        case .textAlign:
            return (
                enabled: state.commands[EditorTextAlignment.availabilityCommand(for: item.textAlign)] == true,
                active: state.commands[EditorTextAlignment.setCommand] == true && state.textAlign == item.textAlign
            )
        case .heading:
            let level = item.headingLevel ?? 0
            let headingType = "h\(level)"
            return (
                enabled: state.commands["toggleHeading\(level)"] == true,
                active: state.nodes[headingType] == true
            )
        case .paragraph:
            let active = state.nodes["paragraph"] == true
            return (
                enabled: active || state.commands["setParagraph"] == true,
                active: active
            )
        case .blockquote:
            return (
                enabled: state.commands["toggleBlockquote"] == true,
                active: state.nodes["blockquote"] == true
            )
        case .list:
            switch item.listType {
            case .bulletList, .legacyBulletList:
                return (
                    enabled: state.commands["wrapBulletList"] == true,
                    active: state.nodes[item.listType?.rawValue ?? ""] == true
                )
            case .orderedList, .legacyOrderedList:
                return (
                    enabled: state.commands["wrapOrderedList"] == true,
                    active: state.nodes[item.listType?.rawValue ?? ""] == true
                )
            case .none:
                return (enabled: false, active: false)
            }
        case .command:
            switch item.command {
            case .indentList:
                return (
                    enabled: state.commands["indentList"] == true,
                    active: false
                )
            case .outdentList:
                return (
                    enabled: state.commands["outdentList"] == true,
                    active: false
                )
            case .undo:
                return (enabled: state.canUndo, active: false)
            case .redo:
                return (enabled: state.canRedo, active: false)
            case .none:
                return (enabled: false, active: false)
            }
        case .node:
            let nodeType = item.nodeType ?? ""
            return (
                enabled: state.insertableNodes.contains(nodeType),
                active: state.nodes[nodeType] == true
            )
        case .action:
            return (
                enabled: !item.isDisabled,
                active: item.activeWhen?.matches(state) ?? item.isActive
            )
        case .textColor:
            return (
                enabled: state.commands[EditorV2Adapter.setTextColorCommand] == true,
                active: item.textColor != nil && item.textColor == state.textColor
            )
        case .group:
            let childStates = item.items.map { buttonState(for: $0, state: state) }
            let hasActiveContent = item.menuLayout == .palette
                ? state.textColor != nil
                : childStates.contains { $0.active }
            return (
                enabled: childStates.contains { $0.enabled },
                active: hasActiveContent ||
                    (
                        (item.presentation ?? .expand) == .expand &&
                            expandedGroupKey == item.key
                    )
            )
        case .separator:
            return (enabled: false, active: false)
        }
    }

    func updateButtonAppearance(
        _ button: UIButton,
        item: NativeToolbarItem,
        enabled: Bool,
        active: Bool
    ) {
        let batchConfigurationUpdates: Bool
        if #available(iOS 15.0, *) {
            batchConfigurationUpdates = button.configuration != nil && button.configurationUpdateHandler == nil
        } else {
            batchConfigurationUpdates = false
        }
        let buttonStyle = item.buttonStyle
        let tintColor: UIColor
        if !enabled {
            tintColor = buttonStyle?.disabledColor
                ?? theme?.buttonDisabledColor
                ?? (resolvedAppearance == .native
                    ? UIColor.label.withAlphaComponent(Self.nativeDisabledButtonOpacity)
                    : .tertiaryLabel)
        } else if active {
            tintColor = buttonStyle?.activeColor
                ?? theme?.buttonActiveColor
                ?? (resolvedAppearance == .native ? self.tintColor : .systemBlue)
        } else {
            tintColor = buttonStyle?.color
                ?? theme?.buttonColor
                ?? (resolvedAppearance == .native ? self.tintColor : .secondaryLabel)
        }

        applyButtonForeground(to: button, color: tintColor, batchConfigurationUpdates: batchConfigurationUpdates)
        button.tintAdjustmentMode = enabled ? .automatic : .normal
        button.alpha = enabled || resolvedAppearance == .native ? 1 : 0.7
        let inactiveBackgroundColor = buttonStyle?.backgroundColor
            ?? theme?.buttonBackgroundColor
            ?? .clear
        let activeBackgroundColor = buttonStyle?.activeBackgroundColor
            ?? theme?.buttonActiveBackgroundColor
            ?? (resolvedAppearance == .native
                ? UIColor.white.withAlphaComponent(0.18)
                : UIColor.systemBlue.withAlphaComponent(0.12))
        let disabledBackgroundColor = buttonStyle?.disabledBackgroundColor
            ?? theme?.buttonDisabledBackgroundColor
            ?? (active ? activeBackgroundColor : inactiveBackgroundColor)
        let backgroundColor: UIColor
        if !enabled {
            backgroundColor = disabledBackgroundColor
        } else if active {
            backgroundColor = activeBackgroundColor
        } else {
            backgroundColor = inactiveBackgroundColor
        }
        let cornerRadius = resolvedButtonBorderRadius(for: item)
        button.layer.cornerRadius = cornerRadius
        applyButtonBackground(
            to: button,
            color: backgroundColor,
            cornerRadius: cornerRadius,
            batchConfigurationUpdates: batchConfigurationUpdates
        )
        applyButtonIconStyle(
            to: button,
            item: item,
            color: tintColor,
            backgroundColor: backgroundColor,
            cornerRadius: cornerRadius,
            batchConfigurationUpdates: batchConfigurationUpdates
        )
    }

    /// A configured `UIButton` paints disabled content in its own system gray,
    /// ignoring `tintColor`, so the colour must be forced through the
    /// configuration's transformers as well.
    private func applyButtonForeground(
        to button: UIButton,
        color: UIColor,
        batchConfigurationUpdates: Bool
    ) {
        button.tintColor = color
        button.setTitleColor(color, for: .normal)
        button.setTitleColor(color, for: .disabled)
        guard !batchConfigurationUpdates,
              #available(iOS 15.0, *), var configuration = button.configuration else { return }
        applyButtonForeground(to: &configuration, color: color)
        button.configuration = configuration
    }

    @available(iOS 15.0, *)
    private func applyButtonForeground(to configuration: inout UIButton.Configuration, color: UIColor) {
        configuration.baseForegroundColor = color
        configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in color }
    }

    /// Own the configured background to avoid stacking it with UIButton state fills.
    private func applyButtonBackground(
        to button: UIButton,
        color: UIColor,
        cornerRadius: CGFloat,
        batchConfigurationUpdates: Bool
    ) {
        guard #available(iOS 15.0, *), var configuration = button.configuration else {
            button.backgroundColor = color
            return
        }
        if !batchConfigurationUpdates {
            applyButtonBackground(to: &configuration, color: color, cornerRadius: cornerRadius)
            button.configuration = configuration
        }
        button.backgroundColor = .clear
    }

    @available(iOS 15.0, *)
    private func applyButtonBackground(
        to configuration: inout UIButton.Configuration,
        color: UIColor,
        cornerRadius: CGFloat
    ) {
        var background = UIBackgroundConfiguration.clear()
        background.backgroundColor = color
        background.cornerRadius = cornerRadius
        configuration.background = background
    }

    func resolvedButtonWidth(for item: NativeToolbarItem) -> CGFloat {
        let defaultWidth = item.type == .group && item.disclosure != .none
            ? max(resolvedButtonSize, resolvedButtonIconSize(for: item) +
                ToolbarDisclosureButton.disclosureSpace + ToolbarDisclosureButton.contentPadding)
            : resolvedButtonSize
        return max(item.buttonStyle?.width ?? defaultWidth, item.buttonStyle?.minWidth ?? 0)
    }

    func resolvedButtonBorderRadius(for item: NativeToolbarItem) -> CGFloat {
        guard let radius = item.buttonStyle?.borderRadius, radius.isFinite else {
            return max(0, resolvedButtonBorderRadius)
        }
        return max(0, radius)
    }

    func resolvedButtonIconSize(for item: NativeToolbarItem) -> CGFloat {
        let requestedSize = item.buttonStyle?.iconSize ?? theme?.buttonIconSize
        guard let requestedSize, requestedSize.isFinite, requestedSize > 0 else {
            return 16
        }
        return min(requestedSize, resolvedButtonSize)
    }

    private func applyButtonIconStyle(
        to button: UIButton,
        item: NativeToolbarItem,
        color: UIColor,
        backgroundColor: UIColor,
        cornerRadius: CGFloat,
        batchConfigurationUpdates: Bool
    ) {
        let iconSize = resolvedButtonIconSize(for: item)
        let activeChildren = item.type == .group && item.iconSource == .activeChild
            ? item.items.filter { buttonState(for: $0, state: currentState).active }
            : []
        let icon = activeChildren.count == 1 ? activeChildren[0].icon : item.icon
        var image: UIImage?
        if let source = icon?.imageSource {
            imageLoader.load(source)
            image = imageLoader.image(for: source).map {
                ToolbarImageLoader.rendered($0, source: source, size: iconSize, tintable: icon?.tintable ?? true)
            }
        } else if let symbolName = icon?.resolvedSFSymbolName() {
            image = UIImage(systemName: symbolName)
        }
        button.setImage(image, for: .normal)
        button.setTitle(image == nil ? icon?.resolvedGlyphText() ?? "?" : nil, for: .normal)
        let font = UIFont.systemFont(ofSize: iconSize, weight: .semibold)
        if #available(iOS 15.0, *), var configuration = button.configuration {
            if batchConfigurationUpdates {
                applyButtonForeground(to: &configuration, color: color)
                applyButtonBackground(to: &configuration, color: backgroundColor, cornerRadius: cornerRadius)
            }
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = font
                outgoing.foregroundColor = color
                return outgoing
            }
            button.configuration = configuration
            button.updateConfiguration()
        }
        button.setNeedsLayout()
        button.titleLabel?.font = font
        if button.image(for: .normal) != nil {
            button.setPreferredSymbolConfiguration(
                UIImage.SymbolConfiguration(pointSize: iconSize, weight: .semibold),
                forImageIn: .normal
            )
        }
    }

    func resolvedBlurEffect() -> UIVisualEffect {
        #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let effect = UIGlassEffect(style: .regular)
                effect.isInteractive = true
                effect.tintColor = resolvedGlassEffectTintColor
                return effect
            }
        #endif
        if #available(iOS 13.0, *) {
            return UIBlurEffect(style: .systemUltraThinMaterial)
        }
        return UIBlurEffect(style: .extraLight)
    }

}
