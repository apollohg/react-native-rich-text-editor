import ExpoModulesCore
import XCTest

extension RichTextEditorViewTests {
    private static var sixHeadingGroupJSON: String {
        """
        [{"type":"group","key":"headings","label":"Headings","icon":{"type":"glyph","text":"H"},"presentation":"menu","items":[
            {"type":"heading","level":1,"label":"Heading 1","icon":{"type":"default","id":"h1"}},
            {"type":"heading","level":2,"label":"Heading 2","icon":{"type":"default","id":"h2"}},
            {"type":"heading","level":3,"label":"Heading 3","icon":{"type":"default","id":"h3"}},
            {"type":"heading","level":4,"label":"Heading 4","icon":{"type":"default","id":"h4"}},
            {"type":"heading","level":5,"label":"Heading 5","icon":{"type":"default","id":"h5"}},
            {"type":"heading","level":6,"label":"Heading 6","icon":{"type":"default","id":"h6"}}
        ]}]
        """
    }

    func testAccessoryToolbarExpandsGroupedButtonsInline() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItemsJSONForTesting("""
        [
        {
            "type": "group",
            "key": "headings",
            "label": "Headings",
            "icon": { "type": "glyph", "text": "H" },
            "presentation": "expand",
            "items": [
            {
                "type": "heading",
                "level": 1,
                "label": "Heading 1",
                "icon": { "type": "default", "id": "h1" }
            },
            {
                "type": "heading",
                "level": 2,
                "label": "Heading 2",
                "icon": { "type": "default", "id": "h2" }
            }
            ]
        }
        ]
        """)
        toolbar.applyStateJSONForTesting("""
        {
        "activeState": {
            "marks": {},
            "nodes": {},
            "commands": {
            "toggleHeading1": true,
            "toggleHeading2": true
            },
            "allowedMarks": [],
            "insertableNodes": []
        },
        "historyState": {
            "canUndo": false,
            "canRedo": false
        }
        }
        """)

        XCTAssertEqual(toolbar.buttonCountForTesting(), 1)

        toolbar.triggerButtonTapForTesting(0)

        XCTAssertEqual(toolbar.buttonCountForTesting(), 3)
        XCTAssertEqual(toolbar.buttonLabelForTesting(1), "Heading 1")
        XCTAssertEqual(toolbar.buttonLabelForTesting(2), "Heading 2")
    }

    func testAccessoryToolbarMenuGroupUsesNativeButtonMenuWithActiveActions() {
        let toolbar = EditorAccessoryToolbarView(frame: CGRect(x: 0, y: 0, width: 320, height: 56))
        let window = makeTestWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
        let viewController = UIViewController()
        window.rootViewController = viewController
        window.makeKeyAndVisible()
        viewController.view.addSubview(toolbar)
        defer {
            toolbar.removeFromSuperview()
            window.isHidden = true
        }
        toolbar.setItemsJSONForTesting("""
        [
        {
            "type": "group",
            "key": "headings",
            "label": "Headings",
            "icon": { "type": "glyph", "text": "H" },
            "presentation": "menu",
            "items": [
            {
                "type": "heading",
                "level": 1,
                "label": "Heading 1",
                "icon": { "type": "default", "id": "h1" }
            }
            ]
        },
        {
            "type": "group",
            "key": "insert",
            "label": "Insert",
            "icon": { "type": "glyph", "text": "+" },
            "presentation": "menu",
            "items": [
            {
                "type": "action",
                "key": "custom",
                "label": "Custom",
                "icon": { "type": "glyph", "text": "+" }
            }
            ]
        }
        ]
        """)
        toolbar.applyStateJSONForTesting("""
        {
        "activeState": {
            "marks": {},
            "nodes": { "h1": true },
            "commands": { "toggleHeading1": true },
            "allowedMarks": [],
            "insertableNodes": []
        },
        "historyState": {
            "canUndo": false,
            "canRedo": false
        }
        }
        """)
        toolbar.layoutIfNeeded()

        var descendants = toolbar.subviews
        var descendantIndex = 0
        while descendantIndex < descendants.count {
            descendants.append(contentsOf: descendants[descendantIndex].subviews)
            descendantIndex += 1
        }
        let visibleButton = descendants
            .compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Headings" }

        XCTAssertNotNil(visibleButton)
        XCTAssertNotNil(visibleButton?.menu)
        XCTAssertEqual(visibleButton?.accessibilityHint, "Shows menu")
        XCTAssertTrue(visibleButton?.showsMenuAsPrimaryAction == true)
        XCTAssertEqual(visibleButton?.preferredMenuElementOrder, .fixed)
        XCTAssertTrue(visibleButton?.menu?.children.first is UIDeferredMenuElement)
        let menu = toolbar.makeGroupMenu(item: toolbar.items[0])
        let headingAction = menu?.children.first as? UIAction

        XCTAssertEqual(menu?.title, "Headings")
        XCTAssertEqual(headingAction?.title, "Heading 1")
        XCTAssertEqual(headingAction?.state, .on)
        XCTAssertFalse(headingAction?.attributes.contains(.disabled) ?? true)
        XCTAssertTrue(headingAction?.attributes.contains(.keepsMenuPresented) == true)
        let otherButton = descendants.compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Insert" }
        XCTAssertTrue(otherButton?.menu?.children.first is UIDeferredMenuElement)
        XCTAssertEqual((toolbar.makeGroupMenu(item: toolbar.items[1])?.children.first as? UIAction)?.title, "Custom")
    }

    func testAccessoryToolbarSixItemGroupUsesNativeMenuWithPersistentActions() throws {
        let toolbar = EditorAccessoryToolbarView(frame: CGRect(x: 0, y: 0, width: 390, height: 56))
        let window = makeTestWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        window.rootViewController?.view.addSubview(toolbar)
        defer {
            toolbar.removeFromSuperview()
            window.isHidden = true
        }
        toolbar.setItemsJSONForTesting(Self.sixHeadingGroupJSON)
        toolbar.applyStateJSONForTesting("""
        {"activeState":{"commands":{"toggleHeading1":true,"toggleHeading2":true,"toggleHeading3":true,"toggleHeading4":true,"toggleHeading5":true,"toggleHeading6":true}}}
        """)
        toolbar.layoutIfNeeded()

        let button = try XCTUnwrap(toolbar.buttonBindings.first?.button)
        XCTAssertTrue(button.menu?.children.first is UIDeferredMenuElement)
        let menu = try XCTUnwrap(toolbar.makeGroupMenu(item: toolbar.items[0]))
        let actions = menu.children.compactMap { $0 as? UIAction }
        XCTAssertTrue(button.showsMenuAsPrimaryAction)
        XCTAssertEqual(actions.map(\.title), (1...6).map { "Heading \($0)" })
        let icons = try actions.map { action in
            try XCTUnwrap(action.image?.pngData(), "Missing menu icon for \(action.title)")
        }
        XCTAssertEqual(Set(icons).count, actions.count, "Every heading level needs distinct artwork")
        XCTAssertTrue(actions.allSatisfy { $0.attributes.contains(.keepsMenuPresented) })

        let attachedMenu = button.menu
        toolbar.applyStateJSONForTesting("""
        {"activeState":{"nodes":{"h6":true},"commands":{"toggleHeading1":true,"toggleHeading2":true,"toggleHeading3":true,"toggleHeading4":true,"toggleHeading5":true,"toggleHeading6":true}}}
        """)
        XCTAssertTrue(button.menu === attachedMenu, "state updates must not replace the menu while it is presented")
        let updatedMenu = try XCTUnwrap(toolbar.makeGroupMenu(item: toolbar.items[0]))
        XCTAssertEqual((updatedMenu.children.last as? UIAction)?.state, .on)
    }

    func testFocusedEditorTypingDoesNotReplaceNativeGroupMenu() throws {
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
        view.setToolbarButtonsJson(Self.sixHeadingGroupJSON)
        view.richTextView.setContent(html: "<p>hello</p>")
        view.layoutIfNeeded()
        XCTAssertTrue(input.becomeFirstResponder())
        setCollapsedSelection(in: input, utf16Offset: "hello".utf16.count)
        let accessoryMounted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            input.isFirstResponder && view.accessoryToolbar.window != nil
        }, object: view.accessoryToolbar)
        wait(for: [accessoryMounted], timeout: MountedEditorTestFixture.releaseTimeout)

        let button = try XCTUnwrap(view.accessoryToolbar.buttonBindings.first?.button)
        let attachedMenu = try XCTUnwrap(button.menu)
        XCTAssertTrue(button.showsMenuAsPrimaryAction)
        input.insertText("!")
        flushMainQueue()
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertTrue(input.text.contains("!"))
        XCTAssertTrue(button.menu === attachedMenu)
    }

    func testAccessoryToolbarGroupedChildrenCanOverrideParentPlacement() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItemsJSONForTesting("""
        [
        {
            "type": "group",
            "key": "headings",
            "label": "Headings",
            "icon": { "type": "glyph", "text": "H" },
            "presentation": "expand",
            "placement": "start",
            "items": [
            {
                "type": "action",
                "key": "inherited",
                "label": "Inherited",
                "icon": { "type": "glyph", "text": "I" }
            },
            {
                "type": "action",
                "key": "pinned",
                "label": "Pinned",
                "icon": { "type": "glyph", "text": "P" },
                "placement": "end"
            }
            ]
        }
        ]
        """)

        XCTAssertEqual(toolbar.buttonLabelsForPlacementForTesting("start"), ["Headings"])
        XCTAssertEqual(toolbar.buttonLabelsForPlacementForTesting("end"), [])

        toolbar.triggerButtonTapForTesting(0)

        XCTAssertEqual(toolbar.buttonLabelsForPlacementForTesting("start"), ["Headings", "Inherited"])
        XCTAssertEqual(toolbar.buttonLabelsForPlacementForTesting("end"), ["Pinned"])
    }

    func testAccessoryToolbarEnablesListDepthCommandsForTaskLists() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItemsJSONForTesting("""
        [
        {
            "type": "command",
            "command": "indentList",
            "label": "Indent",
            "icon": { "type": "default", "id": "indentList" }
        },
        {
            "type": "command",
            "command": "outdentList",
            "label": "Outdent",
            "icon": { "type": "default", "id": "outdentList" }
        }
        ]
        """)
        toolbar.applyStateJSONForTesting("""
        {
        "activeState": {
            "marks": {},
            "nodes": {
            "taskList": true,
            "taskItem": true
            },
            "commands": {
            "indentList": true,
            "outdentList": true
            },
            "allowedMarks": [],
            "insertableNodes": []
        },
        "historyState": {
            "canUndo": false,
            "canRedo": false
        }
        }
        """)

        XCTAssertEqual(toolbar.buttonIsEnabledForTesting(0), true)
        XCTAssertEqual(toolbar.buttonIsEnabledForTesting(1), true)
    }

    func testAccessoryToolbarGroupReflectsActiveChildState() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItemsJSONForTesting("""
        [
        {
            "type": "group",
            "key": "headings",
            "label": "Headings",
            "icon": { "type": "glyph", "text": "H" },
            "items": [
            {
                "type": "heading",
                "level": 2,
                "label": "Heading 2",
                "icon": { "type": "default", "id": "h2" }
            }
            ]
        }
        ]
        """)
        toolbar.applyStateJSONForTesting("""
        {
        "activeState": {
            "marks": {},
            "nodes": {
            "h2": true
            },
            "commands": {
            "toggleHeading2": true
            },
            "allowedMarks": [],
            "insertableNodes": []
        },
        "historyState": {
            "canUndo": false,
            "canRedo": false
        }
        }
        """)

        XCTAssertEqual(toolbar.selectedButtonCountForTesting, 1)
    }

    func testAccessoryToolbarPreservesScrolledOffsetWhenExpandingGroupedButtons() {
        let toolbar = EditorAccessoryToolbarView(frame: CGRect(x: 0, y: 0, width: 180, height: 56))
        toolbar.setItemsJSONForTesting("""
        [
        {
            "type": "action",
            "key": "bold",
            "label": "Bold",
            "icon": { "type": "default", "id": "bold" }
        },
        {
            "type": "action",
            "key": "italic",
            "label": "Italic",
            "icon": { "type": "default", "id": "italic" }
        },
        {
            "type": "action",
            "key": "underline",
            "label": "Underline",
            "icon": { "type": "default", "id": "underline" }
        },
        {
            "type": "group",
            "key": "headings",
            "label": "Headings",
            "icon": { "type": "glyph", "text": "H" },
            "presentation": "expand",
            "items": [
            {
                "type": "action",
                "key": "h1",
                "label": "Heading 1",
                "icon": { "type": "default", "id": "h1" }
            },
            {
                "type": "action",
                "key": "h2",
                "label": "Heading 2",
                "icon": { "type": "default", "id": "h2" }
            }
            ]
        },
        {
            "type": "action",
            "key": "undo",
            "label": "Undo",
            "icon": { "type": "default", "id": "undo" }
        },
        {
            "type": "action",
            "key": "redo",
            "label": "Redo",
            "icon": { "type": "default", "id": "redo" }
        }
        ]
        """)
        toolbar.layoutIfNeeded()

        let targetOffset = min(
            40,
            toolbar.nativeToolbarContentWidthForTesting - toolbar.nativeToolbarVisibleWidthForTesting
        )
        XCTAssertGreaterThan(targetOffset, 0)

        toolbar.setNativeToolbarContentOffsetXForTesting(targetOffset)
        toolbar.triggerButtonTapForTesting(3)
        toolbar.layoutIfNeeded()

        XCTAssertEqual(toolbar.nativeToolbarContentOffsetXForTesting, targetOffset, accuracy: 0.1)
    }

}

extension RichTextEditorViewTests {
    func testAlignmentToolbarUsesExplicitStateAndEngineAvailability() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        let items = ["left", "center", "right"].map {
            NativeToolbarItem(type: .textAlign, label: $0, textAlign: $0)
        } + [NativeToolbarItem(type: .textAlign, label: "Reset")]
        for alignment in ["left", "center", "right", "mixed", "inherit"] {
            let state = NativeToolbarState(update: ["activeState": [
                "textAlign": alignment == "inherit" ? NSNull() : alignment as Any,
                "commands": ["setTextAlign": true, "unsetTextAlign": alignment != "inherit"]
            ]])
            for item in items {
                let result = toolbar.buttonState(for: item, state: state)
                XCTAssertEqual(result.active, item.textAlign == (alignment == "inherit" ? nil : alignment))
                XCTAssertEqual(result.enabled, item.textAlign != nil || alignment != "inherit")
            }
        }
        for item in items {
            let result = toolbar.buttonState(for: item, state: .empty)
            XCTAssertFalse(result.active)
            XCTAssertFalse(result.enabled)
        }
    }
}

extension RichTextEditorViewTests {
    func testJustifyItemFollowsItsOwnAvailability() throws {
        XCTAssertEqual(
            NativeToolbarItem.defaults.compactMap(\.textAlign),
            ["left", "center", "right", "justify"]
        )
        let items = NativeToolbarItem.from(json: """
        [
            {"type":"textAlign","align":"left","label":"Left","icon":{"type":"default","id":"alignLeft"}},
            {"type":"textAlign","align":"justify","label":"Justify","icon":{"type":"default","id":"alignJustify"}}
        ]
        """)
        XCTAssertEqual(items.map(\.textAlign), ["left", "justify"])
        let justify = try XCTUnwrap(items.last)
        XCTAssertEqual(justify.icon?.resolvedSFSymbolName(), "text.justify")
        XCTAssertNotNil(UIImage(systemName: "text.justify"))

        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        for accepted in [false, true] {
            let state = NativeToolbarState(update: ["activeState": [
                "textAlign": accepted ? "justify" : "left",
                "commands": ["setTextAlign": true, "unsetTextAlign": true, "setTextAlignJustify": accepted]
            ]])
            let result = toolbar.buttonState(for: justify, state: state)
            XCTAssertEqual(result.enabled, accepted, "Justify enabled when accepted=\(accepted)")
            XCTAssertEqual(result.active, accepted, "Justify active when accepted=\(accepted)")
            XCTAssertTrue(toolbar.buttonState(for: items[0], state: state).enabled)
        }
    }

    func testAlignmentToolbarParsesResetAndRejectsUnsupportedItems() {
        let parsed = NativeToolbarItem.from(json: """
        [
            {"type":"textAlign","align":"left","label":"Left","icon":{"type":"default","id":"alignLeft"}},
            {"type":"textAlign","align":null,"label":"Reset","icon":{"type":"default","id":"alignReset"}},
            {"type":"textAlign","align":"start","label":"Invalid","icon":{"type":"default","id":"alignRight"}},
            {"type":"textAlign","label":"Missing","icon":{"type":"default","id":"alignCenter"}}
        ]
        """)
        XCTAssertEqual(parsed.map(\.label), ["Left", "Reset"])
        XCTAssertEqual(parsed.map(\.textAlign), ["left", nil])
        XCTAssertEqual(parsed.map { $0.icon?.resolvedSFSymbolName() }, ["text.alignleft", "arrow.uturn.backward"])
    }
}

extension RichTextEditorViewTests {
    func testCustomActionAndMenuFollowSelectionAttributes() throws {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItemsJSONForTesting("""
        [{"type":"group","key":"size","label":"Size","icon":{"type":"glyph","text":"S"},
        "presentation":"menu","iconSource":"activeChild","items":[
        {"type":"action","key":"small","label":"Small","icon":{"type":"glyph","text":"1"},
        "isActive":true,"activeWhen":{"mark":"textStyle","attribute":"size","value":1}},
        {"type":"action","key":"auto","label":"Auto","icon":{"type":"glyph","text":"A"},
        "activeWhen":{"mark":"textStyle","attribute":"size","value":true}},
        {"type":"action","key":"reset","label":"Reset","icon":{"type":"glyph","text":"R"},
        "activeWhen":{"mark":"textStyle","attribute":"size","value":null}}
        ]},
        {"type":"action","key":"large","label":"Large","icon":{"type":"glyph","text":"L"},
        "activeWhen":{"mark":"textStyle","attribute":"size","value":"large"}},
        {"type":"action","key":"pin","label":"Pin","icon":{"type":"glyph","text":"P"},"isActive":true}]
        """)
        let buttons = toolbar.constructedButtonBindings.map(\.button)
        struct SelectionCase {
            let attrs: String
            let icon: String
            let selected: [String]
            let large: Bool
        }
        let cases = [
            SelectionCase(attrs: #"{"size":1.0}"#, icon: "1", selected: ["Small"], large: false),
            SelectionCase(attrs: #"{"size":true}"#, icon: "A", selected: ["Auto"], large: false),
            SelectionCase(attrs: #"{"size":null}"#, icon: "R", selected: ["Reset"], large: false),
            SelectionCase(attrs: #"{"size":"large"}"#, icon: "S", selected: [], large: true),
            SelectionCase(attrs: "{}", icon: "S", selected: [], large: false)
        ]
        for test in cases {
            toolbar.applyStateJSONForTesting("""
            {"activeState":{"markAttrs":{"textStyle":\(test.attrs)}}}
            """)
            let menu = try XCTUnwrap(toolbar.makeGroupMenu(item: toolbar.items[0]))
            let actions = menu.children.compactMap { $0 as? UIAction }
            XCTAssertEqual(actions.filter { $0.state == .on }.map(\.title), test.selected, test.attrs)
            XCTAssertEqual(buttons.map(\.isSelected), [!test.selected.isEmpty, test.large, true], test.attrs)
            XCTAssertEqual(buttons.first?.title(for: .normal), test.icon, test.attrs)
        }
    }

    func testGroupIconFollowsLiveSelectionAndFallsBackForAmbiguousState() {
        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        toolbar.setItemsJSONForTesting("""
        [{"type":"group","key":"format","label":"Format",
            "icon":{"type":"glyph","text":"F"},"iconSource":"activeChild",
            "items":[
            {"type":"mark","mark":"bold","label":"Bold","icon":{"type":"glyph","text":"B"}},
            {"type":"mark","mark":"italic","label":"Italic","icon":{"type":"glyph","text":"I"}}
            ]}]
        """)
        toolbar.rebuildButtonsIfNeeded()
        let button = toolbar.buttonBindings[0].button
        for (marks, expected) in [
            ("{\"bold\":true}", "B"), ("{\"italic\":true}", "I"),
            ("{\"bold\":true,\"italic\":true}", "F"), ("{}", "F")
        ] {
            toolbar.applyStateJSONForTesting("""
            {"activeState":{"marks":\(marks),"allowedMarks":["bold","italic"]}}
            """)
            XCTAssertEqual(button.title(for: .normal), expected, "Group icon for \(marks)")
            XCTAssertEqual(button.accessibilityLabel, "Format")
        }
    }
}

extension RichTextEditorViewTests {
    func testGroupDisclosureStaysInsideButtonAndCanBeHidden() {
        let toolbar = EditorAccessoryToolbarView(frame: CGRect(x: 0, y: 0, width: 320, height: 56))
        let groupJSON = """
        [{"type":"group","key":"format","label":"Format","icon":{"type":"glyph","text":"F"},
            "items":[{"type":"action","key":"custom","label":"Custom","icon":{"type":"glyph","text":"C"}}]}]
        """
        let group = NativeToolbarItem.from(json: groupJSON)[0]
        for (name, icon) in [
            ("text", NativeToolbarIcon.from(jsonValue: ["type": "glyph", "text": "Normal"])!),
            ("alignment", NativeToolbarIcon.defaultIcon(.alignCenter))
        ] {
            var displayed = group
            displayed.icon = icon
            toolbar.setItems([displayed])
            toolbar.layoutIfNeeded()
            let button = toolbar.buttonBindings[0].button
            for direction in [UISemanticContentAttribute.forceLeftToRight, .forceRightToLeft] {
                button.semanticContentAttribute = direction
                button.setNeedsLayout()
                button.layoutIfNeeded()
                let disclosure = button.subviews.first { $0.accessibilityIdentifier == "toolbar-disclosure" }
                XCTAssertNotNil(disclosure)
                if let disclosure {
                    XCTAssertTrue(button.bounds.contains(disclosure.frame), "Disclosure must stay inside the rounded button")
                    let primary: UIView? = button.image(for: .normal) == nil ? button.titleLabel : button.imageView
                    if direction == .forceLeftToRight {
                        XCTAssertGreaterThan(disclosure.frame.minX, primary?.frame.maxX ?? 0)
                    } else {
                        XCTAssertLessThan(disclosure.frame.maxX, primary?.frame.minX ?? 0)
                    }
                }
                let image = UIGraphicsImageRenderer(size: button.bounds.size).image { context in
                    button.layer.render(in: context.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "toolbar-\(name)-\(direction.rawValue)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        var hidden = group
        hidden.disclosure = .none
        toolbar.setItems([hidden])
        toolbar.rebuildButtonsIfNeeded()
        XCTAssertFalse(toolbar.buttonBindings[0].button.subviews.contains { $0.accessibilityIdentifier == "toolbar-disclosure" })
        toolbar.triggerButtonTapForTesting(0)
        XCTAssertEqual(toolbar.buttonCountForTesting(), 2)
        var action: String?
        toolbar.onPressItem = { action = $0.key }
        toolbar.triggerButtonTapForTesting(1)
        XCTAssertEqual(action, "custom")
        XCTAssertEqual(toolbar.buttonCountForTesting(), 1)
    }
}

extension RichTextEditorViewTests {
    func testGroupDisclosureUsesRequestedDirection() throws {
        let toolbar = EditorAccessoryToolbarView(frame: CGRect(x: 0, y: 0, width: 320, height: 56))
        for direction in ["up", "down"] {
            toolbar.setItemsJSONForTesting("""
            [{"type":"group","key":"format","label":"Format","disclosure":"\(direction)",
                "icon":{"type":"glyph","text":"F"},"items":[
                {"type":"action","key":"custom","label":"Custom","icon":{"type":"glyph","text":"C"}}
                ]}]
            """)
            toolbar.layoutIfNeeded()
            let button = try XCTUnwrap(toolbar.buttonBindings.first?.button)
            let disclosure = try XCTUnwrap(button.subviews.first {
                $0.accessibilityIdentifier == "toolbar-disclosure"
            } as? UIImageView)
            XCTAssertEqual(disclosure.image?.pngData(), UIImage(systemName: "chevron.\(direction)")?.pngData())
            toolbar.triggerButtonTapForTesting(0)
            XCTAssertEqual(toolbar.buttonCountForTesting(), 2)
            let expandedButton = try XCTUnwrap(toolbar.buttonBindings.first?.button)
            let expandedDisclosure = try XCTUnwrap(expandedButton.subviews.first {
                $0.accessibilityIdentifier == "toolbar-disclosure"
            } as? UIImageView)
            XCTAssertEqual(expandedDisclosure.image?.pngData(), disclosure.image?.pngData())
            toolbar.triggerButtonTapForTesting(0)
        }
    }
}

extension RichTextEditorViewTests {
    func testParagraphToolbarItemStaysPressableInParagraphsAndConvertsSelectedBlocks() throws {
        let item = try XCTUnwrap(NativeToolbarItem.from(json: """
        [{"type":"paragraph","label":"Normal text","icon":{"type":"default","id":"paragraph"}}]
        """).first)
        XCTAssertEqual(item.type, .paragraph)
        XCTAssertEqual(item.icon?.resolvedSFSymbolName(), "paragraphsign")

        let toolbar = EditorAccessoryToolbarView(frame: .zero)
        let cases: [String: (activeState: [String: Any], expected: (enabled: Bool, active: Bool))] = [
            "heading": (["nodes": ["h2": true], "commands": ["setParagraph": true]], (true, false)),
            "paragraph": (["nodes": ["paragraph": true], "commands": ["setParagraph": false]], (true, true)),
            "image": (["nodes": ["image": true], "commands": ["setParagraph": false]], (false, false))
        ]
        for (selection, testCase) in cases {
            let state = NativeToolbarState(update: ["activeState": testCase.activeState])
            let result = toolbar.buttonState(for: item, state: state)
            XCTAssertEqual(result.enabled, testCase.expected.enabled, "enabled in \(selection)")
            XCTAssertEqual(result.active, testCase.expected.active, "active in \(selection)")
        }

        let editorId = makeV2Editor()
        defer { destroyV2Editor(id: editorId) }
        let view = RichTextEditorView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let window = hostEditorView(view)
        let textView = view.textView
        defer {
            _ = textView.resignFirstResponder()
            view.removeFromSuperview()
            window.isHidden = true
        }
        view.editorId = editorId
        view.setContent(html: "<h2>Title</h2><pre>code</pre><p>body</p>")
        XCTAssertTrue(textView.becomeFirstResponder())
        setSelection(in: textView, utf16Range: NSRange(location: 0, length: textView.textStorage.length))

        textView.performToolbarSetParagraph()

        XCTAssertEqual(EditorV2Shadow.getHtml(id: editorId), "<p>Title</p><p>code</p><p>body</p>")
    }
}

private enum TextColorPaletteFixture {
    static let red = "#e53935ff"
    static let blue = "#1e88e5ff"
    static let outsidePalette = "#00ff00ff"
    static let markName = "textStyle"
    static let labels = ["Red", "Blue", "Default"]
    static let documentHTML = "<p>hello</p>"
    static let swatchesJSON = """
    [{"type":"textColor","color":"\(red)","label":"Red"},
    {"type":"textColor","color":"\(blue)","label":"Blue"},
    {"type":"textColor","color":null,"label":"Default"}]
    """
    static let itemsJSON = """
    [{"type":"group","key":"colour","label":"Text colour","icon":{"type":"default","id":"textColor"},
    "presentation":"menu","disclosure":"none","menuLayout":"palette","items":\(swatchesJSON)}]
    """

    static func stateJSON(color: String?, allowed: Bool = true) -> String {
        let attrs = color.map { "{\"\(markName)\":{\"color\":\"\($0)\"}}" } ?? "{}"
        let allowedMarks = allowed ? "[\"\(markName)\"]" : "[]"
        return """
        {"activeState":{"markAttrs":\(attrs),"allowedMarks":\(allowedMarks),"commands":{"setTextColor":\(allowed)}}}
        """
    }
}

private struct TextColorPaletteCase {
    let color: String?
    let states: [UIMenuElement.State]
    let buttonActive: Bool
}

extension RichTextEditorViewTests {
    private func makeTextColorToolbar(color: String?, allowed: Bool = true) -> EditorAccessoryToolbarView {
        let toolbar = EditorAccessoryToolbarView(frame: CGRect(x: 0, y: 0, width: 390, height: 56))
        toolbar.setItemsJSONForTesting(TextColorPaletteFixture.itemsJSON)
        toolbar.applyStateJSONForTesting(TextColorPaletteFixture.stateJSON(color: color, allowed: allowed))
        return toolbar
    }

    private func textColorActions(_ toolbar: EditorAccessoryToolbarView) throws -> [UIAction] {
        let menu = try XCTUnwrap(toolbar.makeGroupMenu(item: toolbar.items[0]))
        return menu.children
            .flatMap { ($0 as? UIMenu)?.children ?? [$0] }
            .compactMap { $0 as? UIAction }
    }

    func testTextColorPaletteParsesItsSwatches() throws {
        let items = NativeToolbarItem.from(json: TextColorPaletteFixture.itemsJSON)
        let group = try XCTUnwrap(items.first)

        XCTAssertEqual(group.type, .group)
        XCTAssertEqual(group.menuLayout, .palette)
        XCTAssertEqual(group.disclosure, .none)
        XCTAssertEqual(group.items.map(\.type), [.textColor, .textColor, .textColor])
        XCTAssertEqual(
            group.items.map(\.textColor),
            [TextColorPaletteFixture.red, TextColorPaletteFixture.blue, nil]
        )
        XCTAssertEqual(group.items.map(\.label), TextColorPaletteFixture.labels)
        XCTAssertFalse(
            NativeToolbarItem.from(json: """
            [{"type":"textColor","color":"\(TextColorPaletteFixture.red)","label":"Red"}]
            """).contains { $0.type == .textColor },
            "a swatch is only valid inside its palette group"
        )
    }

    func testToolbarStateReadsTheActiveTextColor() {
        let coloured = NativeToolbarState(update: [
            "activeState": ["markAttrs": [TextColorPaletteFixture.markName: ["color": TextColorPaletteFixture.red]]]
        ])
        let nullColour = NativeToolbarState(update: [
            "activeState": ["markAttrs": [TextColorPaletteFixture.markName: ["color": NSNull()]]]
        ])
        let plain = NativeToolbarState(update: ["activeState": ["markAttrs": [String: Any]()]])

        XCTAssertEqual(coloured.textColor, TextColorPaletteFixture.red)
        XCTAssertNil(nullColour.textColor)
        XCTAssertNil(plain.textColor)
    }

    func testTextColorPaletteMarksOnlyTheMatchingSwatch() throws {
        let cases = [
            TextColorPaletteCase(color: TextColorPaletteFixture.blue, states: [.off, .on, .off], buttonActive: true),
            TextColorPaletteCase(
                color: TextColorPaletteFixture.outsidePalette,
                states: [.off, .off, .off],
                buttonActive: true
            ),
            TextColorPaletteCase(color: nil, states: [.off, .off, .off], buttonActive: false)
        ]
        for testCase in cases {
            let toolbar = makeTextColorToolbar(color: testCase.color)
            let actions = try textColorActions(toolbar)
            let label = "selection colour \(testCase.color ?? "none")"

            XCTAssertEqual(actions.map(\.title), TextColorPaletteFixture.labels, label)
            XCTAssertEqual(actions.map(\.state), testCase.states, label)
            XCTAssertTrue(actions.allSatisfy { $0.image != nil }, "\(label): every swatch draws its colour")
            XCTAssertTrue(actions.allSatisfy { !$0.attributes.contains(.disabled) }, label)
            XCTAssertTrue(
                actions.allSatisfy { !$0.attributes.contains(.keepsMenuPresented) },
                "\(label): choosing a colour closes the palette"
            )
            XCTAssertEqual(
                toolbar.buttonState(for: toolbar.items[0], state: toolbar.currentState).active,
                testCase.buttonActive,
                "\(label): button active state"
            )
        }
    }

    func testTextColorPaletteUsesAPaletteMenuWhereAvailable() throws {
        let toolbar = makeTextColorToolbar(color: nil)
        let menu = try XCTUnwrap(toolbar.makeGroupMenu(item: toolbar.items[0]))

        if #available(iOS 17.0, *) {
            let palette = try XCTUnwrap(menu.children.first as? UIMenu, "children: \(menu.children)")
            XCTAssertEqual(menu.children.count, 1)
            XCTAssertTrue(palette.options.contains(.displayAsPalette))
            XCTAssertTrue(palette.options.contains(.displayInline))
            XCTAssertEqual(palette.children.count, TextColorPaletteFixture.labels.count)
        } else {
            XCTAssertEqual(menu.children.compactMap { $0 as? UIAction }.count, TextColorPaletteFixture.labels.count)
        }
    }

    func testTextColorSwatchesAreDisabledWhenTheMarkIsNotAllowed() throws {
        let toolbar = makeTextColorToolbar(color: nil, allowed: false)
        let actions = try textColorActions(toolbar)

        XCTAssertEqual(actions.count, TextColorPaletteFixture.labels.count)
        XCTAssertTrue(actions.allSatisfy { $0.attributes.contains(.disabled) })
        XCTAssertFalse(toolbar.buttonState(for: toolbar.items[0], state: toolbar.currentState).enabled)
    }

    func testChoosingATextColorSwatchColoursTheSelection() throws {
        let editorId = makeV2Editor()
        defer { destroyV2Editor(id: editorId) }
        _ = EditorV2Shadow.setHtml(id: editorId, html: TextColorPaletteFixture.documentHTML)
        let view = NativeEditorExpoView()
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 160)
        let window = hostNativeEditorExpoView(view)
        defer {
            view.removeFromSuperview()
            window.isHidden = true
        }
        view.setEditorId(editorId)
        let textView = view.richTextView.textView
        XCTAssertTrue(textView.becomeFirstResponder())
        let swatches = try XCTUnwrap(NativeToolbarItem.from(json: TextColorPaletteFixture.itemsJSON).first).items
        let selectAll = { [self] in
            setSelection(in: textView, utf16Range: NSRange(location: 0, length: textView.textStorage.length))
            flushMainQueue()
        }

        selectAll()
        view.handleToolbarItemPress(swatches[0])
        flushMainQueue()

        let colouredHTML = EditorV2Shadow.getHtml(id: editorId)
        XCTAssertTrue(colouredHTML.contains("color"), "the red swatch must colour the text: \(colouredHTML)")
        XCTAssertEqual(view.toolbarState.textColor, TextColorPaletteFixture.red, "html: \(colouredHTML)")

        selectAll()
        view.handleToolbarItemPress(swatches[2])
        flushMainQueue()

        XCTAssertEqual(EditorV2Shadow.getHtml(id: editorId), TextColorPaletteFixture.documentHTML)
        XCTAssertNil(view.toolbarState.textColor)
    }
}
