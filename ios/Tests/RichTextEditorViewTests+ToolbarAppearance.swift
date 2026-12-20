import ExpoModulesCore
import XCTest

extension RichTextEditorViewTests {
    func testToolbarButtonWidthsSurviveThemeChanges() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        let requestedWidth: CGFloat = 120
        let minimumWidth: CGFloat = 140
        toolbar.setItemsJSONForTesting("""
        [
            {"type":"action","key":"normal","label":"Normal",
                "icon":{"type":"glyph","text":"Normal"},"buttonStyle":{"width":120}},
            {"type":"action","key":"heading","label":"Heading 1",
                "icon":{"type":"glyph","text":"Heading 1"},"buttonStyle":{"width":100,"minWidth":140}},
            {"type":"action","key":"minimum","label":"Minimum",
                "icon":{"type":"glyph","text":"Normal"},"buttonStyle":{"minWidth":140}}
        ]
        """)

        for height in [32, 60] {
            toolbar.apply(theme: EditorToolbarTheme(dictionary: ["height": height]))
            let bindings = toolbar.constructedButtonBindings
            XCTAssertEqual(bindings.count, 3)
            guard bindings.count == 3 else { return }
            XCTAssertEqual(bindings[0].widthConstraint.relation, .equal)
            XCTAssertEqual(bindings[0].widthConstraint.constant, requestedWidth)
            XCTAssertEqual(bindings[1].widthConstraint.constant, minimumWidth)
            XCTAssertEqual(bindings[2].widthConstraint.relation, .greaterThanOrEqual)
            XCTAssertEqual(bindings[2].widthConstraint.constant, minimumWidth)
        }
    }

    func testToolbarThemeParsesNativeAppearance() {
        let theme = EditorTheme(dictionary: [
            "toolbar": [
                "appearance": "native",
                "height": 44
            ]
        ])

        XCTAssertEqual(theme.toolbar?.appearance, .native)
        XCTAssertEqual(theme.toolbar?.height ?? 0, 44, accuracy: 0.1)
        XCTAssertEqual(theme.toolbar?.resolvedKeyboardOffset ?? 0, 6, accuracy: 0.1)
        XCTAssertEqual(theme.toolbar?.resolvedHorizontalInset ?? -1, 10, accuracy: 0.1)
        XCTAssertEqual(theme.toolbar?.resolvedBorderRadius ?? -1, 20, accuracy: 0.1)
    }

    func testToolbarThemeHonorsExplicitInsetAndBorderRadius() {
        let theme = EditorTheme(dictionary: [
            "toolbar": [
                "appearance": "native",
                "horizontalInset": 10,
                "borderRadius": 22
            ]
        ])

        XCTAssertEqual(theme.toolbar?.resolvedHorizontalInset ?? -1, 10, accuracy: 0.1)
        XCTAssertEqual(theme.toolbar?.resolvedBorderRadius ?? -1, 22, accuracy: 0.1)
    }

    func testAccessoryToolbarAppliesNativeAppearanceChrome() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)

        toolbar.apply(theme: EditorToolbarTheme(dictionary: [
            "appearance": "native",
            "height": 44
        ]))
        XCTAssertTrue(toolbar.usesNativeAppearanceForTesting)
        if #available(iOS 26.0, *) {
            #if compiler(>=6.2)
                XCTAssertTrue(toolbar.usesUIGlassEffectForTesting)
            #else
                XCTAssertFalse(toolbar.usesUIGlassEffectForTesting)
            #endif
            XCTAssertEqual(toolbar.chromeBorderWidthForTesting, 1 / UIScreen.main.scale, accuracy: 0.1)
        } else {
            XCTAssertEqual(toolbar.chromeBorderWidthForTesting, 1 / UIScreen.main.scale, accuracy: 0.1)
        }
        let minimumNativeRowHeight: CGFloat = 50
        let verticalContentPadding: CGFloat = 12
        XCTAssertEqual(toolbar.intrinsicContentSize.height, minimumNativeRowHeight + verticalContentPadding, accuracy: 0.1)
    }

    func testAccessoryToolbarAppliesSelectedStateForActiveNativeButton() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)

        toolbar.apply(theme: EditorToolbarTheme(dictionary: [
            "appearance": "native"
        ]))
        toolbar.applyBoldStateForTesting(active: true, enabled: true)

        XCTAssertEqual(toolbar.selectedButtonCountForTesting, 1)
    }

    func testDefaultAccessoryToolbarUsesProseMirrorNodeNames() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.applyStateJSONForTesting("""
        {
        "activeState": {
            "marks": {},
            "nodes": { "bullet_list": true, "list_item": true },
            "commands": { "wrapBulletList": true, "wrapOrderedList": true },
            "allowedMarks": [],
            "insertableNodes": ["hard_break", "horizontal_rule"]
        },
        "historyState": { "canUndo": false, "canRedo": false }
        }
        """)

        let buttonItems = NativeToolbarItem.defaults.filter { $0.type != .separator }
        let buttonIndexes = ["Bullet List", "Line Break", "Horizontal Rule"].map { label in
            buttonItems.firstIndex { $0.label == label } ?? -1
        }
        XCTAssertEqual(buttonIndexes.map(toolbar.buttonLabelForTesting), ["Bullet List", "Line Break", "Horizontal Rule"])
        XCTAssertEqual(toolbar.selectedButtonCountForTesting, 1)
        XCTAssertEqual(buttonIndexes.map(toolbar.buttonIsEnabledForTesting), [true, true, true])
    }

    func testNativeToolbarCascadesGlobalAndPerButtonStyles() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItemsJSONForTesting("""
        [
        {
            "type": "action",
            "key": "global-idle",
            "label": "Global Idle",
            "icon": { "type": "glyph", "text": "G" }
        },
        {
            "type": "action",
            "key": "idle",
            "label": "Idle",
            "icon": { "type": "glyph", "text": "I" },
            "buttonStyle": { "backgroundColor": "#121212" }
        },
        {
            "type": "action",
            "key": "global-disabled",
            "label": "Global Disabled",
            "icon": { "type": "glyph", "text": "E" },
            "isActive": true,
            "isDisabled": true
        },
        {
            "type": "action",
            "key": "disabled",
            "label": "Disabled",
            "icon": { "type": "glyph", "text": "D" },
            "isActive": true,
            "isDisabled": true,
            "buttonStyle": {
            "disabledColor": "#444444",
            "disabledBackgroundColor": "#555555"
            }
        },
        {
            "type": "action",
            "key": "global-active",
            "label": "Global Active",
            "icon": { "type": "glyph", "text": "T" },
            "isActive": true
        },
        {
            "type": "action",
            "key": "active",
            "label": "Active",
            "icon": { "type": "glyph", "text": "A" },
            "isActive": true,
            "buttonStyle": {
            "iconSize": 26,
            "activeColor": "#555555",
            "activeBackgroundColor": "#666666",
            "borderRadius": 12
            }
        }
        ]
        """)
        let theme = EditorToolbarTheme(dictionary: [
            "appearance": "native",
            "buttonIconSize": 18,
            "buttonColor": "#111111",
            "buttonBackgroundColor": "#050505",
            "buttonActiveColor": "#222222",
            "buttonDisabledColor": "#333333",
            "buttonActiveBackgroundColor": "#777777",
            "buttonDisabledBackgroundColor": "#888888",
            "buttonBorderRadius": 9
        ])
        let buttonStyle = EditorToolbarButtonStyle(dictionary: [
            "backgroundColor": "#121212",
            "disabledBackgroundColor": "#555555"
        ])

        XCTAssertEqual(theme.buttonBackgroundColor, EditorTheme.color(from: "#050505"))
        XCTAssertEqual(theme.buttonDisabledBackgroundColor, EditorTheme.color(from: "#888888"))
        XCTAssertEqual(buttonStyle.backgroundColor, EditorTheme.color(from: "#121212"))
        XCTAssertEqual(buttonStyle.disabledBackgroundColor, EditorTheme.color(from: "#555555"))

        toolbar.apply(theme: theme)

        XCTAssertEqual(toolbar.buttonTintColorForTesting(0), EditorTheme.color(from: "#111111"))
        XCTAssertEqual(
            toolbar.buttonBackgroundColorForTesting(0),
            EditorTheme.color(from: "#050505")
        )
        XCTAssertEqual(toolbar.buttonTintColorForTesting(1), EditorTheme.color(from: "#111111"))
        XCTAssertEqual(toolbar.buttonFontSizeForTesting(1) ?? -1, 18, accuracy: 0.1)
        XCTAssertEqual(
            toolbar.buttonBackgroundColorForTesting(1),
            EditorTheme.color(from: "#121212")
        )
        XCTAssertEqual(toolbar.buttonCornerRadiusForTesting(1) ?? -1, 9, accuracy: 0.1)
        XCTAssertEqual(toolbar.buttonTintColorForTesting(2), EditorTheme.color(from: "#333333"))
        XCTAssertEqual(
            toolbar.buttonBackgroundColorForTesting(2),
            EditorTheme.color(from: "#888888")
        )
        XCTAssertEqual(toolbar.buttonTintColorForTesting(3), EditorTheme.color(from: "#444444"))
        XCTAssertEqual(
            toolbar.buttonBackgroundColorForTesting(3),
            EditorTheme.color(from: "#555555")
        )
        XCTAssertEqual(toolbar.buttonTintColorForTesting(4), EditorTheme.color(from: "#222222"))
        XCTAssertEqual(
            toolbar.buttonBackgroundColorForTesting(4),
            EditorTheme.color(from: "#777777")
        )
        XCTAssertEqual(toolbar.buttonTintColorForTesting(5), EditorTheme.color(from: "#555555"))
        XCTAssertEqual(toolbar.buttonFontSizeForTesting(5) ?? -1, 26, accuracy: 0.1)
        XCTAssertEqual(
            toolbar.buttonBackgroundColorForTesting(5),
            EditorTheme.color(from: "#666666")
        )
        XCTAssertEqual(toolbar.buttonCornerRadiusForTesting(5) ?? -1, 12, accuracy: 0.1)
    }

    /// A configured `UIButton` substitutes its own gray for disabled content
    /// unless the colour is forced through the configuration, so a themed
    /// disabled colour must be what the button actually paints.
    func testDisabledButtonPaintsThemedDisabledColor() {
        let disabledColor = EditorTheme.color(from: "#9aa1ad")
        for appearance in ["native", "custom"] {
            let toolbar = EditorAccessoryToolbarView(frame: .zero)
            toolbar.setItemsJSONForTesting("""
            [
                {
                    "type": "action",
                    "key": "glyph",
                    "label": "Glyph",
                    "icon": { "type": "glyph", "text": "G" },
                    "isDisabled": true
                },
                {
                    "type": "action",
                    "key": "symbol",
                    "label": "Symbol",
                    "icon": { "type": "platform", "ios": { "type": "sfSymbol", "name": "bold" } },
                    "isDisabled": true
                }
            ]
            """)
            toolbar.apply(theme: EditorToolbarTheme(dictionary: [
                "appearance": appearance,
                "buttonColor": "#ffffff",
                "buttonDisabledColor": "#9aa1ad"
            ]))

            for index in 0..<2 {
                XCTAssertEqual(toolbar.buttonIsEnabledForTesting(index), false)
                XCTAssertEqual(
                    toolbar.buttonPaintedForegroundColorForTesting(index),
                    disabledColor,
                    "disabled \(appearance) button \(index) must paint the themed disabled colour"
                )
            }
        }
    }

    /// A configured `UIButton` resolves its own selected-state background, so
    /// filling `backgroundColor` as well stacks two shapes into a double halo.
    func testActiveButtonPaintsExactlyOneBackground() {
        for appearance in ["native", "custom"] {
            let toolbar = EditorAccessoryToolbarView(frame: .zero)
            toolbar.apply(theme: EditorToolbarTheme(dictionary: [
                "appearance": appearance
            ]))

            toolbar.applyBoldStateForTesting(active: true, enabled: true)
            XCTAssertEqual(
                toolbar.buttonBackgroundSourceCountForTesting(0),
                1,
                "an active \(appearance) button must paint one background, not stack two"
            )

            toolbar.applyBoldStateForTesting(active: false, enabled: true)
            XCTAssertEqual(
                toolbar.buttonBackgroundSourceCountForTesting(0),
                0,
                "an inactive \(appearance) button must paint no background at all"
            )
        }
    }

    private func visibleToolbarSignature(_ toolbar: EditorAccessoryToolbarView) -> [String] {
        toolbar.rebuildButtonsIfNeeded()
        return toolbar.buttonBindings.map { binding in
            let button = binding.button
            return [
                binding.item.type.rawValue,
                button.accessibilityLabel ?? "-",
                button.currentImage == nil ? "no-image" : "image",
                button.currentTitle ?? "-",
                "enabled=\(button.isEnabled)",
                "selected=\(button.isSelected)",
                "alpha=\(button.alpha)",
                "tint=\(button.tintColor.map { String(describing: $0) } ?? "-")",
                "superview=\(button.superview.map { String(describing: type(of: $0)) } ?? "-")"
            ].joined(separator: "|")
        } + ["separators=\(toolbar.separators.count)"]
    }

    func testFreshEditorViewToolbarShowsTheSameDefaultButtonsAsAnExplicitDefaultItemsBuild() {
        let view = NativeEditorExpoView()
        let reference = EditorAccessoryToolbarView(frame: .zero)
        reference.setItems(NativeToolbarItem.defaults)
        reference.apply(state: view.toolbarState)

        let actual = visibleToolbarSignature(view.accessoryToolbar)
        let expected = visibleToolbarSignature(reference)
        XCTAssertEqual(actual.count, NativeToolbarItem.defaults.filter { $0.type != .separator }.count + 1,
            "fresh toolbar: \(actual)")
        XCTAssertEqual(actual, expected,
            "A fresh editor view must show the default toolbar exactly as an explicit default-items build does")
    }

    private func toolbarArrangedSubviews(_ toolbar: EditorAccessoryToolbarView) -> [UIView] {
        [toolbar.startPinnedStackView, toolbar.stackView, toolbar.endPinnedStackView].flatMap(\.arrangedSubviews)
    }

    func testAccessoryToolbarDefersButtonConstructionUntilLaidOutWithStateAppliedMeanwhile() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItems(NativeToolbarItem.defaults)
        toolbar.apply(theme: EditorToolbarTheme(dictionary: ["appearance": "native"]))
        toolbar.applyBoldStateForTesting(active: true, enabled: true)
        XCTAssertTrue(toolbarArrangedSubviews(toolbar).isEmpty,
            "an unlaid-out toolbar must not construct buttons: \(toolbarArrangedSubviews(toolbar))")

        let host = Self.attachToFixedWidthHost(toolbar, width: 390)
        host.layoutIfNeeded()

        let buttonCount = NativeToolbarItem.defaults.filter { $0.type != .separator }.count
        let separatorCount = NativeToolbarItem.defaults.count - buttonCount
        XCTAssertEqual(toolbarArrangedSubviews(toolbar).count, buttonCount + separatorCount,
            "layout must construct every default item: \(toolbarArrangedSubviews(toolbar))")
        XCTAssertEqual(toolbar.buttonBindings.count, buttonCount)
        XCTAssertEqual(toolbar.selectedButtonCountForTesting, 1,
            "state applied before construction must reach the built buttons")
        XCTAssertTrue(toolbar.usesNativeAppearanceForTesting)
    }

    func testHiddenEditorToolbarNeverConstructsButtonsWhileFocusedAndConstructsThemOnceShown() throws {
        let editorId = makeV2Editor()
        defer { destroyV2Editor(id: editorId) }
        let view = NativeEditorExpoView()
        let window = hostNativeEditorExpoView(view)
        view.frame = window.bounds
        let input = view.richTextView.textView
        defer {
            _ = input.resignFirstResponder()
            view.setEditorId(0)
            view.removeFromSuperview()
            window.isHidden = true
        }
        view.setEditorId(editorId)
        view.setShowToolbar(false)
        view.richTextView.setContent(html: "<p>Hidden toolbar</p>")
        input.inputView = UIView(frame: .zero)
        XCTAssertTrue(input.becomeFirstResponder())
        window.layoutIfNeeded()
        XCTAssertTrue(view.isUsingAccessoryPlaceholderForTesting())
        XCTAssertTrue(toolbarArrangedSubviews(view.accessoryToolbar).isEmpty,
            "a hidden toolbar must not construct buttons: \(toolbarArrangedSubviews(view.accessoryToolbar))")

        view.setShowToolbar(true)
        let accessoryMounted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            input.isFirstResponder && view.accessoryToolbar.window != nil
        }, object: view.accessoryToolbar)
        wait(for: [accessoryMounted], timeout: MountedEditorTestFixture.releaseTimeout)
        view.accessoryToolbar.layoutIfNeeded()
        XCTAssertTrue(view.isUsingAccessoryToolbarForTesting())
        XCTAssertEqual(view.accessoryToolbar.buttonBindings.count,
            NativeToolbarItem.defaults.filter { $0.type != .separator }.count,
            "a shown toolbar must construct its buttons: \(toolbarArrangedSubviews(view.accessoryToolbar))")
    }

}
