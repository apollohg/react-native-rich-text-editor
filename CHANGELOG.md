# Changelog

## [2.5.0] - 2026-12-26

### Added

- The editor and optional code-highlighting package now support Swift Package Manager in Expo SDK 59 apps on iOS. Existing CocoaPods projects can keep their current setup.
- Enable Markdown shortcuts on iOS and Android by setting `policy.inputRules` to `{ preset: 'markdown' }` when creating a document handle (#74). The editor formats headings, bulleted and numbered lists, task lists and `**bold**` as you type. Press Backspace immediately after a conversion to restore the text you typed.
- Define custom shortcuts in `policy.inputRules.rules` using block patterns for headings and lists or inline delimiters for marks. Custom rules can run on their own or before the Markdown preset.

### Fixed

- Pressing Return in a checked task now creates an unchecked task and keeps the original task checked.
- Fixed the Rust benchmark build by including the input rules module in `perf_suite` and `perf_release`.

## [2.4.1] - 2026-12-20

### Added

- Added a `textColor` toolbar item with a swatch palette and an `onRequestTextColor` callback for custom pickers. Use `setTextColor(color)` on the editor ref or pass `null` to clear the colour while preserving other `textStyle` attributes (#65).
- Paragraphs and headings now support `setTextAlign('justify')`. The default toolbar includes Justify, and the editor preserves the alignment in HTML and JSON. Android renders justified text on API 26 and later (#66).
- Custom toolbar actions can use `activeWhen` to follow a mark attribute at the selection, such as the current text colour (#71).
- Rust hosts can render native frames through `ffi_v2::native_frame`.

### Fixed

- On iOS, Select All keeps the entire selection highlighted as you scroll through a long document (#64).
- On iOS, `autoFocus` now waits for the initial selection, so a note opened with `selection: 'end'` starts with the caret at the end (#67).
- On Android, `autoFocus` now opens the keyboard when an editor appears in a modal.
- Android preserves the selection when the keyboard finishes composing text.
- Android editors now reserve space for the keyboard toolbar so the last line and table controls stay visible. Remove any extra spacer used to work around the overlap (#70).
- Destroying a document handle during parent cleanup no longer causes `ENGINE_DESTROYED` errors when the editor unmounts (#69).
- The inline toolbar now fills the editor width.
- Heading levels H1 through H6 now have distinct default icons (#68).
- Toolbar group menus now indicate the active item and update as the selection changes (#71, #73).
- List markers and task checkboxes now follow each item's reading direction in the editor and viewer. On iOS, unaligned right-to-left viewer text also starts on the right.
- Fixed the Rust editor core build on Windows by disabling assembly in `sha2`.

## [2.4.0] - 2026-12-08

### Added

- Inline content nodes: schema nodes with inline text content render as styled, pressable boxes in the editor and viewer. Style them with `theme.inlineNodes`, handle taps with `onPressInlineNode`, and change them with `updateInlineNode()`.
- `validate` on attribute specs, which types attributes imported from HTML. It takes ProseMirror type names joined by `|`, such as `'number|null'`.

### Changed

- Attributes declared with `type` or `validate` are now typed on HTML import. Values that fail to parse, and whole numbers beyond the safe-integer range, now use the attribute default instead of the raw text.
- The Android library now ships a baseline profile, so typing is faster right after the app starts.

### Fixed

- Fixed Android table cell text breaking onto different lines when the cell becomes active.
- Whole-number attributes are now written to Yjs as integers, as Yjs in JavaScript writes them, instead of as floats.
- Fixed long decimals in JSON content being imported one step off, such as `-9007199254740991.0`.

## [2.3.1] - 2026-12-06

### Added

- The editor and `RichTextViewer` now render highlight, text color, background color, subscript and superscript marks. Style bare highlights with the new `highlight` style sheet entry.
- In development, the editor and `RichTextViewer` warn when content uses node types the schema does not declare, and name the schema preset that declares them.

### Changed

- The package now ships a prelinked iOS framework and xz-compressed Android libraries, which makes the download smaller. CocoaPods and Gradle expand them at build time (#23).

## [2.3.0] - 2026-12-04

### Added

- Editor text now follows the system text size (Dynamic Type on iOS, font size on Android). Set `allowFontScaling={false}` to opt out (#58).

### Fixed

- VoiceOver now announces headings, list markers and task state, and no longer reads placeholder characters. Unknown nodes are labelled with their own type instead of `[__opaque_json]` (#59).
- Fixed Japanese and other CJK keyboards on iOS committing text past the caret (#53).
- Fixed the caret jumping to a later block when a collaborator replaces or rewraps the caret's block (#54).
- Fixed undo failing when a mark has several attributes, such as Tiptap links (#55).
- Fixed the iOS editor going blank when a custom container node is used in a document with a table (#56).
- Fixed iOS collaboration sockets sending an empty `Sec-WebSocket-Protocol` header that servers reject (#57).
- Fixed text after a deleted line break being lost when splitting a block.

## [2.2.5] - 2026-11-26

### Fixed

- Fixed iOS apps crashing at launch on 2.2.4 because the published package left out the native focus host component.
- Fixed codegen failing on React Native 0.76 over the focus host command types.
- Android no longer rolls back visible text when input arrives after the editor has been destroyed.

## [2.2.4] - 2026-11-23

### Added

- Added a `setParagraph()` ref method, a `paragraph` toolbar item for "Normal text", and `activeState.commands.setParagraph` (#48).
- Added a `blockSeparator` option to `getTextContent()` that separates paragraphs, headings and other text blocks (#50).
- Added `htmlClassMap` to node schemas, which maps attribute values to HTML classes on import and export, such as another editor's alignment classes (#51).

### Changed

- `policy.maxLength` now only rejects local edits that lengthen the document. Over-limit content loads, and `setContent`, undo/redo and remote updates are no longer limited (#52).

### Fixed

- `Keyboard.dismiss()` now blurs a focused editor and hides the keyboard (#49).
- Fixed typed text staying visible on Android after the editor rejected it, such as input past `maxLength`.
- Fixed some pastes being rejected instead of inserted when the pasted text matched the text beside it but had different formatting.
- Fixed Android selection highlights painting some rows twice and slowing down on long selections.

## [2.2.3] - 2026-11-01

### Fixed

- Fixed an Android viewer crash when cancelling pending image loads or switching document generations.

## [2.2.2] - 2026-10-28

### Fixed

- iOS toolbar groups now open as native menus (#45).
- Fixed text being dropped when pasting HTML containing classed `span` elements (#43).
- Fixed the caret always starting at the beginning of existing content; `localHtml` and `localJson` initialization now accept `selection: 'end'` (#47).

## [2.2.1] - 2026-10-27

### Added

- Added configurable toolbar group disclosure indicators and active-child icons (#39).

### Fixed

- Removed unwanted checkboxes from Android toolbar group menus (#38).
- Fixed the iOS caret jumping to the wrong position after Return in right-aligned paragraphs (#41).

## [2.2.0] - 2026-10-25

### Added

- Added text colour marks and paragraph/heading alignment (#30, #31).
- Added custom toolbar icon libraries and button widths (#28, #33).
- Added lightweight `onDocumentChange` notifications without exporting content (#29).

### Changed

- Reduced native binary and package size (#34).

### Fixed

- Fixed typing at link boundaries extending links and inline paste inheriting incorrect marks (#26).
- Fixed iOS scroll extents losing styled paragraph spacing during table input (#26).
- Fixed table geometry cleanup accessing destroyed document handles (#27).
- Fixed plain-text queries returning HTML entities and made emptiness checks independent of rendering (#29).
- Fixed localized edits rejecting omitted default attributes (#31).
- Fixed default heading typography when no theme is supplied (#32).
- Fixed native build/test validation and Android compiler warnings; improved CI caching and test reuse (#35).

## [2.1.3] - 2026-10-22

### Fixed

- Fixed iOS text being clipped or disappearing after switching headings, paragraphs, or lists without typing (#11).
- Fixed the Android keyboard toolbar not appearing when the editor is inside a React Native modal (#15).

## [2.1.2] - 2026-10-19

### Changed

- Reduced editing latency on iOS and Android. In the Rust core on a very large document, Return dropped from 44 ms to 3.2 ms, paste from 21 ms to 7.5 ms, typing from 1.7 ms to 0.6 ms, and delete and bold from about 4 ms to 0.8 ms. Caret moves no longer re-render the document.
- Inserting content over a selection now replaces the selection.
- A table pasted or inserted into a table cell now arrives as that cell's blocks instead of a nested table.
- Commands that cannot apply at the current selection now return `notApplicable` instead of an error, and the toolbar no longer offers them.
- `onActiveStateChange` now fires once when a document binds, with the document's real state.

### Fixed

- Fixed multi-line typing or paste over a selection that spans from a paragraph into a list deleting the rest of the list.
- Fixed bold across paragraphs, and marks over hard breaks or mentions, failing from the toolbar.
- Fixed undo history keeping only about one step on large documents.
- Fixed editing errors and invalid documents from Backspace, Delete, paste, list, quote, and code-block commands in nested lists, quotes, and table cells.
- Fixed deeply nested tables crashing iOS and Android and hanging Android re-layout.
- Fixed the image toolbar button staying disabled for documents created with `localEmpty` (#8).
- Fixed Android reporting a local commit when the editor mounts.
- Fixed Backspace at the start of an empty table cell moving the iOS caret into the neighbouring cell.

## [2.1.1] - 2026-10-12

### Added

- Added Markdown export through the editor ref, document hook, and bridge on iOS and Android. CommonMark is the default and optional GitHub Flavored Markdown (GFM).

### Fixed

- Fixed task-checkbox toggles resetting the iOS editor's scroll position.

## [2.1.0]

### Added

- Added native collaborative tables to iOS and Android editors and viewers, with rich cell content, merged cells, column resizing, horizontal scrolling, remote cursors, and configurable styling and margins.
- Added `withTablesSchema`, typed table commands, and `TableToolbar`, with row/column/header editing, merge/split, cell selection, clipboard and drag-and-drop support, keyboard navigation, and VoiceOver/TalkBack accessibility.
- Added task lists to the Tiptap-compatible schema and exported `withTaskListSchema`, including HTML import/export that preserves checkbox state.
- Added interactive swipe-to-dismiss keyboard support on iOS.

### Changed

- Reduced layout, editing, and collaboration overhead and memory usage for large documents.

### Fixed

- Fixed Backspace around custom atoms and empty lists, preserved multi-code-point characters during deletion, and kept cleared rich content editable.
- Fixed Android heading and inline styles appearing incorrectly while typing or composing text, and stale styling after replacements.
- Fixed iOS caret movement when stopping a scroll, unwanted focus from invalid taps, and caret overlap with keyboard accessories.
- Fixed collaborative undo/redo to preserve peer content, selections, and formatting, and recover past obsolete history entries.
- Preserved out-of-order collaboration updates and corrected ProseMirror-compatible formatting and numeric attribute serialization.

## [2.0.12] - 2026-09-28

### Changed

- Replaced `@expo/vector-icons` with `@react-native-vector-icons/material-design-icons` and updated the toolbar icons and bundled Android font. Thanks to [@mathers101](https://github.com/mathers101) for contributing [#5](https://github.com/apollohg/react-native-rich-text-editor/pull/5).

### Fixed

- Built Android Rust libraries before packaging the release consumer in CI.

## [2.0.11] - 2026-09-24

### Added

- Added optional `snapshotScope` to `localHtml` initialization, enabling scoped local snapshot export and restore while keeping the editor detached from collaboration.

## [2.0.10] - 2026-09-24

### Fixed

- Fixed Android viewers rendering with no text or height in minified release builds by preserving the JNI bridge class and native entry points during R8 optimisation.

## [2.0.9] - 2026-09-23

### Fixed

- Fixed Android viewer text overflowing its available width by correcting display-density conversion during final layout. Text now wraps to the parent width and matches the measured height without an explicit viewer width.

## [2.0.8] - 2026-09-22

### Fixed

- Exported `useEditorToolbarMentionState` and `EditorToolbarMentionState` from the package entry point so custom mention suggestion components can subscribe to mention state independently of the rest of the toolbar state.

## [2.0.7] - 2026-09-22

### Fixed

- Fixed the iOS caret appearing an extra mention-width after a styled mention inserted at the start of an empty editor.

## [2.0.6] - 2026-09-19

### Fixed

- Fixed an iOS Debug-build assertion crash when a rich-text viewer first appears by initialising its default Fabric props in the constructor.

## [2.0.5]

### Added

- Added ancestry-aware style rules: a `rules` array on `EditorTheme` lets a style target an element by its full ancestor path, for example a list marker or paragraph nested inside a blockquote.

### Fixed

- Fixed toggling a list's type (bullet, ordered, or task) so it converts the existing list in place instead of nesting a new list inside it.
- Aligned iOS unordered bullet sizing with Android's fixed-ratio diameter instead of measuring the glyph's bounding box.
- Fixed the ordered list marker scale being affected by the unordered marker scale setting, and corrected ordered marker indentation to use the visual nesting depth.
- Fixed the viewer ignoring an explicitly configured zero height on horizontal rules and falling back to the default thickness. non-contiguous ancestry rules could leak into marker styling.

### Tests

- Added Android and iOS regression coverage for ancestry-based style rule resolution, contextual marker and code-font typography, list marker geometry, and list type conversion.

## [2.0.4] - 2026-09-09

### Fixed

- Fixed a fatal iOS stack overflow when focusing or tapping an empty editor, caused by recursive caret updates between tap handling and autocapitalization.
- Fixed Android clipboard compilation with Kotlin 1.9.

## [2.0.3] - 2026-09-09

### Added

- Added rich copy, cut, and paste on iOS and Android, preserving selected marks, nodes, custom attributes, and atoms between compatible editors.
- Added `pasteMode` with `rich` (default), `plainText`, and `disabled` options, including runtime updates and explicit Paste as Plain Text support.
- Added clipboard HTML normalization for supported semantic and inline CSS formatting, lists, and preformatted text, plus iOS RTF import with supported formatting and whitespace preservation.

## [2.0.2] - 2026-09-08

### Added

- Added configurable mention padding, including per-side overrides and zero padding, for the editor and viewer.

### Fixed

- Aligned iOS mention text with surrounding text regardless of vertical padding and removed excess width from short mentions in both native viewers.
- Made content reflow during image resizing on iOS and Android.
- Fixed iOS toolbar buttons ignoring configured disabled colors.

### Changed

- Removed image placeholder icons.

## [2.0.1] - 2026-09-08

Cumulative v2 changes since 1.0.3.

### Breaking changes

- Renamed the package from `@apollohg/react-native-prose-editor` to `@apollohg/react-native-rich-text-editor`. Update dependencies, imports, and the Expo config-plugin entry, then regenerate and rebuild the native app.
- Replaced nested theme configuration with flat, typed element entries through `EditorStyleSheet.create`. Migrate `links` to `link`, heading maps to `h1`–`h6`, `spacingAfter` to `marginBottom`, and `contentInsets` to `content.padding*`. Flatten blockquote and code-block typography into their element entries, and split list styling across container, item, marker, and checkbox entries. The `toolbar` configuration remains supported.
- Changed `addons` to a readonly array of addon definitions. Replace mention configuration objects with `[createMentionsAddon(options)]`. Conditional `false`, `null`, and `undefined` entries are accepted; duplicate capabilities are rejected. Mention-enabled document handles still require a mention-enabled schema.
- Removed `V2` from public document, snapshot, state, and error API names. For example, use `NativeEditorCreateConfig`, `NativeEditorState`, `NativeEditorAtomicRenderSnapshot`, and `NATIVE_EDITOR_NON_RETRYABLE_CODES`. `NativeEditorV2BoundaryError` is now `NativeEditorEngineBoundaryError`; the existing `NativeEditorBoundaryError` keeps its name.

### Added

- Added `RichTextEditor` and `RichTextViewer` as the preferred component names, with matching public types. `NativeRichTextEditor`, `NativeProseViewer`, and their associated types remain available as deprecated aliases.
- Added per-element typography, backgrounds, margins, padding, borders, and corner radii for the editor and viewer. Styles support nested conditional arrays, property overrides, and separate list-marker and task-checkbox appearance. Exported `serializeEditorTheme` for consumers needing the native theme representation.
- Added optional native syntax highlighting through `@apollohg/react-native-rich-text-editor-code-highlighting` and `createCodeHighlightingAddon`. Set code-block `attrs.language` to select a language; missing or unsupported languages retain ordinary code styling. The extension requires a separate install and native rebuild, and keeps syntect and its grammars out of the base package.
- Added custom React atom components to `RichTextViewer`, including measured native slots, stable mounting across layout refreshes, and controlled attribute updates.
- Added inferred atom attribute types, declarative attribute validation, and `updateAttrs` support for partial objects, updater functions, and batches. Atom components expose interaction and pending/error state, plus editor actions for selection, deletion, and focus before or after the atom.
- Added native SVG image rendering on iOS and Android and improved handling of imported image content.

### Changed

- Replaced Android's stock editing layout with an owned per-block text surface supporting physical margins, borders, padding, and RTL content. Block justification is available on API 26+; API 24/25 use normal alignment.
- Mounted Android custom atoms inside native scrolling content so measured heights participate in document layout and embedded React controls receive normal touch events.
- Split large TypeScript, Rust, Swift, and Kotlin implementations and test suites into focused modules. Updated release validation to coordinate the editor and optional extension releases and reuse native builds.

### Fixed

- Made explicit document resets authoritative over pending native input so queued edits cannot restore content from before the reset.
- Fixed caret placement, selection handles, gesture handling, and input reconciliation on Android, including empty IME corrections at hidden placeholders. Task-checkbox taps preserve selection and do not focus or scroll an unfocused editor.
- Stabilized iOS caret placement and keyboard overlap handling, corrected scrolled checkbox hit testing, and preserved image scrolling and node selection.
- Fixed Backspace behavior around nested lists and paragraphs following lists, along with task-checkbox editing and wrapped list text alignment.
- Collapsed adjacent block margins and removed excess blockquote spacing. Preserved loaded images across render refreshes and improved custom-atom sizing, interaction while scrolled, and rendering resilience.
- Bounded retained awareness identities, including removed peers, to twice `maxAwarenessPeers`. Exhaustion triggers a retryable reconnect that clears retained metadata; the existing live-peer limit is unchanged.
- Preserved remote awareness removal clocks across undo/redo so stale updates cannot resurrect removed peers.
- Matched awareness JSON admission to snapshot parsing limits, rejecting unsupported nesting atomically instead of silently omitting accepted peers from snapshots.
- Fixed create-config whitespace handling so valid pretty-printed JSON and HTML initialization payloads receive the same payload-size exemption as compact configs.

### Tests

- Expanded TypeScript and native regression coverage for styles, addons, SVG images, custom atoms, document resets, caret behavior, list editing, and checkbox interactions.
- Added Rust regressions for bounded peer churn, reconnect recovery, removal-clock preservation through undo/redo, awareness JSON admission, and formatted create configs.

## [1.0.3] - 2026-09-04

### Fixed

- Added StarterKit `code` marks and `codeBlock` nodes to the built-in Tiptap and ProseMirror schema presets so prepared viewers render these documents instead of producing a zero-height error view.
- Prevented React Native viewers from collapsing to zero height when Fabric measures a new generation after the previous generation has mounted, including after the app returns from the background.

### Changed

- Updated the built-in schema fingerprints. Stored snapshots created with either previous built-in schema must be refetched, re-exported, or reconnected before restoration.

### Tests

- Added iOS and Android regression coverage for measuring and mounting a new Fabric generation after an earlier generation has committed.

## [1.0.2] - 2026-09-03

### Fixed

- Fixed iOS caret hit testing in fixed-height editors created from an initially zero-sized Fabric frame, including content that scrolls beneath the keyboard.
- Fixed Android images reflowing after asynchronous decoding and preserved theme spacing below rendered images.
- Positioned the Android image-resize overlay correctly while scrolling, enlarged its handle touch targets, protected edge handles from system gestures, and hid the text-selection tint beneath selected images.
- Preserved the selected image and editor position after resizing on Android instead of moving the caret to the start of the document.

### Tests

- Added native regression coverage for iOS fixed-height caret placement and Android image rendering, selection, resize-overlay positioning, handle interaction, and post-resize selection.
- Removed obsolete package-contract assertions for the benchmark screen retired by the example-app redesign.

## [1.0.1] - 2026-09-02

### Added

- Added consumer-rendered custom atom blocks with `defineAtomNode`, `withAtomsSchema`, the `defineSchema` `atoms` key, and the `NativeRichTextEditor` `atoms` prop.
- Added revision-guarded atom attribute updates through the component `updateAttrs` helper. Declared attributes participate in JSON and HTML conversion, undo history, persistence, and Yjs collaboration.
- Added declarative schema HTML rules for losslessly parsing and serializing custom nodes, including validated attribute mappings and stable atom identities.
- Added native iOS and Android atom mounting with measured layout, theme-controlled spacing, selection state, interactive React children, and drag-and-drop movement.
- Added an interactive counter-card atom to the example app and expanded the README and GitHub wiki with custom-atom API, persistence, schema, and lifecycle guidance.

### Fixed

- Fixed height measurement, auto-grow layout, theme spacing, touch forwarding, selection, deletion, drag cleanup, and render synchronization across iOS and Android.
- Made Rust-owned Android content and selection authoritative across external renders, rejected native input, IME composition, host detach, caret geometry, resize handles, and final Fabric layout handoff.
- Preserved Android incremental render-patch baselines across optimistic IME input and external engine updates.
- Preserved native collaboration transport state and protocol boundaries across editor host lifecycles.
- Bounded decoded-image ownership by process, viewer, and request limits; constrained approximate decoder results before admission; and exposed `maxDecodedBytes` consistently to Android image loading.
- Kept Android viewer semantics actionable and synchronized viewer fonts, dynamic appearance invalidation, and toolbar border rendering.
- Preserved API 24 runtime compatibility and restored package compatibility with React Native 0.76 and Expo 52 consumers while retaining current React Native and Expo support.
- Isolated the Expo Android facade project from React Native codegen outputs so current Expo example and consumer apps assemble reliably.

### Tests

- Added cross-platform regression coverage for atom schema composition, HTML and JSON round-tripping, attribute updates, mounting, interaction, layout, editing, and lifecycle behavior.
- Expanded Android regression coverage for IME reconciliation, collaboration lifecycles, image budgets, viewer behavior, API 24, React Native 0.76 consumers, and CI timing boundaries.

## [1.0.0] - 2026-08-28

### Changed

- [**Breaking:**](./BREAKING_CHANGES.md) raised the minimum supported iOS version to 16.4 across the package, native test host, Rust artifacts, and packaged XCFramework validation.
- Updated GitHub Actions dependencies to Node.js 24-compatible releases.

### Fixed

- Serialized iOS editor lifecycle and module teardown around Rust FFI access, kept replacement-module collaboration state alive during old-module teardown, and re-elected a surviving native view when a shared editor's active owner detaches.
- Rejected stale equal-document render revisions, preserved backward native selections across shifted text ranges, and restored Rust content immediately when a UIKit text mutation is rejected.
- Restored the authorized render baseline before committing iOS external text composition so immediate follow-up input cannot be blocked by provisional TextKit content.
- Aligned native WebSocket frame admission with Rust collaboration limits and invalidated cleanly closed URL sessions.
- Exposed viewer content to VoiceOver in document order with shaped inline focus geometry, heading traits, and image alt text; kept disabled links readable as static text; and prevented stale accessibility elements from activating replacement-layout interactions.
- Refreshed viewer image requests during ancestor scrolling, released offscreen and detached pixel references, and restored cached images when they re-enter the viewport on Fabric and direct UIKit viewers.
- Rebuilt prepared viewer layouts for their effective light, dark, and accessibility-contrast appearance so dynamic system colors cannot be reused across incompatible cached artifacts.
- Preserved the iOS caret through transient UIKit autocorrection selection changes.
- Prevented delayed controlled HTML and JSON echoes from rolling back newer native edits and moving the caret to the start of the document.

## [1.0.0-alpha.7] - 2026-08-27

### Added

- Added customizable schema projections so application-specific node names can map onto the editor's native and Rust schema roles.

### Changed

- [**Breaking:**](./BREAKING_CHANGES.md) the default schema node names are now `snake_case`, changed from `camelCase`, i.e. `list_item` instead of `listItem`.
- Default native schema handling now supports canonical ProseMirror node names while preserving configured custom-schema names.
- Upgraded Yrs from 0.27.2 to 0.27.4.

### Fixed

- Preserved Android external composition sessions when an IME finishes composition.
- Preserved iOS autocorrect spaces and input ordering during rapid corrections and made the Rust-owned selection authoritative after native text changes.
- Resolved Expo native modules consistently in the example app Metro setup.
- Made npm dist-tag resolution independent of a checked-out Git repository.

## [1.0.0-alpha.6] - 2026-08-25

### Added

- Added `EditorToolbarTheme` button sizing, icon colors, and idle, active, and disabled background colors, plus matching per-item `buttonStyle` overrides across the React, Android, and iOS toolbars.
- Added `androidInputOptions.privateImeOptions` for passing IME-specific options to the focused Android editor.

### Fixed

- Stabilized Android list and block editing around Return, Backspace, blank paragraphs, nested-list outdenting, and blockquote boundaries without shifting indentation, dropping content, or losing adjacent block styling.
- Kept Android's rendered selection synchronized with the Rust-owned caret through optimistic and deferred input, ambiguous native projections, generated separators, spellcheck composition, and replacement actions.
- Fixed Android list `spacingAfter`, paragraph spacing, incremental list and blockquote span preservation, and caret placement when tapping inside a list item's leading margin.
- Restored Android's native long-press magnifier and insertion controls without exposing the formatting accessibility hint as a tooltip.
- Focused Android auto-grow editors now scroll ancestor containers for every coalesced caret movement and keep the caret above the keyboard toolbar using the toolbar's actual on-screen occlusion.
- Kept end-placed native toolbar items visible when middle toolbar content overflows.
- Clipped Android toolbar touch feedback to each button's configured rounded shape.

## [1.0.0-alpha.5] - 2026-08-23

### Fixed

- Ready-to-ready document handle rebinding now preserves the mounted native editor, focus, keyboard, caret selection, and current replacement document content without a transient loading state. Handles awaiting a remote document still use the loading state and do not inherit focus.

## [1.0.0-alpha.4] - 2026-08-23

### Added

- Added external text composition sessions to `NativeRichTextEditorRef` on iOS and Android, including capability detection and provisional update, commit, cancel, and terminal-event APIs.
- Added provisional text presentation that can be revised without changing the document, undo history, collaboration state, or content callbacks until the session commits.

### Changed

- External composition commits now follow normal editor selection, policy, undo, collaboration reconciliation, error, interruption, and lifecycle behavior.

## [1.0.0-alpha.3] - 2026-08-15

### Fixed

- Fixed the Android native viewer intermittently rendering blank after Fabric prop updates.

## [1.0.0-alpha.2] - 2026-08-14

### Fixed

- Fixed JSON object inputs rejecting optional properties explicitly set to`undefined`, including collaboration awareness, custom schemas, and local document initialization.

## [1.0.0-alpha.1] - 2026-08-14

### Fixed

- Fixed the Android native keyboard toolbar so it animates in sync with the keyboard.

## [1.0.0-alpha] - 2026-08-01

This is a hard cutover to shared native document, collaboration, and viewer boundaries. Pre-1.0 compatibility adapters are not retained; see [`BREAKING_CHANGES.md`](./BREAKING_CHANGES.md) for upgrade guidance.

### Added

- Added `createNativeEditorDocumentHandle` as the document construction path, plus `useNativeEditorDocument`, document-scoped snapshots, and typed structured errors.
- Added the exact-size, JSON/HTML `NativeProseViewer` Fabric surface and public`ProseViewerView` facades for UIKit and Android Views.
- Added bounded document, editing, collaboration, and image-loading policies, with stricter custom-schema and content validation.
- Added task-list editing, native code-block rendering and commands, and start/scroll/end toolbar item placement.
- Added `NativeRichTextEditor.focusPreservingRefs` for external controls that should preserve editor focus, keyboard, and selection.
- Added `EditorTheme.list.markerGap` for spacing between markers and item content, plus `spacingAfter` for spacing after lists, including nested lists.
- Added `EditorTheme.list.orderedMarker` with decimal, alphabetic, and Roman numbering schemes plus `.` and `)` suffixes. Schemes cycle by nesting depth; the default cycle is `decimal`, `lowerAlpha`, `lowerRoman`.
- Added `useNativeEditorDocument().documentOrigin` to identify the source of the current document revision.

### Changed

- [**Breaking:**](./BREAKING_CHANGES.md) `NativeRichTextEditor` now binds to a required document handle. One Yrs-backed session owns document state, local-only undo history, schema, policy, and limits across editor and collaboration consumers.
- [**Breaking:**](./BREAKING_CHANGES.md) `useYjsCollaboration` now accepts the shared handle and`transport: { url, connect } | null`. Native code owns WebSockets while Rust owns y-sync, awareness, retries, peers, and outbound state; new rooms are initialized by the server handshake.
- Mounted editors now publish their live caret directly into Rust-owned sticky awareness, removing stale JavaScript selection mirroring from focus and state updates.
- `NativeProseViewer` now consumes document JSON or HTML directly, requires the React Native New Architecture, and measures from prepared native layout at the host width. Disabled images are omitted from layout and loading.
- Compiled Rust artifacts are no longer tracked in Git. Release validation builds them from the shipped source with the pinned toolchain, while published packages continue to include the required native binaries.
- `NativeEditorV2AtomicRenderSnapshot` now contains either full render blocks or an incremental render patch.

### Fixed

- Fixed collaboration document and cursor mapping around emoji and other non-ASCII text by separating Yjs UTF-16 offsets from editor scalar positions.
- Hardened native selection and awareness synchronization, bounded image loading, task-marker and viewer tap handling, schema admission, and atomic rejection of invalid or oversized content.
- Fixed dropped input and reduced typing latency during fast collaborative editing on iOS and Android, including when local edits overlap remote content or presence changes.
- Fixed `onContentChange` and `onContentChangeJSON` after native editor changes on iOS and Android.
- Fixed iOS toolbar group menus so they stay anchored to their parent button, open vertically, toggle closed on a second tap, and switch directly between groups.
- Fixed `NativeProseViewer` trailing-empty-paragraph collapse so every trailing empty paragraph is removed, including when the entire document is empty.
- Removed extra bottom space after the final viewer element and corrected spacing at nested list boundaries.

### Removed / migration

- Removed legacy component-owned initialization and engine configuration. Move `initialContent`/`initialJSON`, schema, `maxLength`, and base64-image admission to `createNativeEditorDocumentHandle()` and configure the new engine policies and limits there.
- Removed JavaScript WebSocket/retry plumbing, raw collaboration-state APIs, and document/selection mirroring through `editorBindings`. Use native transport configuration, document snapshots, and the handle-bound bindings.
- Removed Paper/Expo viewer registration, render-ops inputs, viewer render and height-measurement module functions, width/content height caches, and JavaScript mention render resolvers. Pass JSON or HTML directly to the Fabric viewer or native facade with serializable configuration.
- Removed `EditorTheme.mentions`. The mentions addon owns its own styling:set a base style with `addons.mentions.theme` and vary it per suggestion with`addons.mentions.resolveTheme`.
- [**Breaking:**](./BREAKING_CHANGES.md) `EditorMentionTheme` is grouped by the surface each property styles instead of one flat set of keys. Use `node` for the mention rendered in the document, `suggestions` for the container behind the suggestion list, and`suggestions.option` for an individual row. The node and a suggestion row are now styled independently; previously `backgroundColor`, `border*`, and`fontWeight` silently drove both. `node.borderColor`, `node.borderWidth`, and`node.borderRadius` are drawn by `NativeProseViewer`; the editor renders the node with text spans and ignores them.

## [0.5.25] - 2026-06-28

### Fixed

- Mention suggestion chips now render raw suggestion labels prefixed by the configured trigger, so labels no longer need to include `@` in addon configuration.

### Tests

- Added React, Android, and iOS regression coverage for trigger-prefixed mention suggestion chip display with raw labels.

## [0.5.24] - 2026-06-22

### Fixed

- Android now defers host-level outside-tap observer and keyboard toolbar view removals, avoiding framework `ViewGroup.dispatchGetDisplayList` crashes during focused editor teardown and rapid re-entry.
- Android release builds now preserve native editor `View` class names in crash reports, making framework ViewGroup crashes actionable after minification.

### Tests

- Updated Android native view lifecycle coverage for deferred outside-tap observer cleanup.

## [0.5.23] - 2026-06-15

### Fixed

- Android auto-grow updates after editor recreation.

## [0.5.22] - 2026-06-12

### Fixed

- iOS no longer crashes with a stack overflow when a delegate-proxying keyboard library (e.g. react-native-keyboard-controller) wraps the focused editor's delegate. The editor now uses a dedicated internal `UITextViewDelegate` object instead of acting as its own delegate, so proxies can't forward private UITextView selectors back into the text view.

### Tests

- Added iOS regression coverage for keyboard-controller-style delegate proxies forwarding `keyboardInputChangedSelection:` back to the editor.

## [0.5.21] - 2026-06-06

### Added

- Added `NativeRichTextEditorRef.clearContent()` as a schema-aware cross-platform way to clear the editor for chat composer and draft reset flows.

### Fixed

- Android now preserves the same-editor input connection while refreshing IME state after JS-driven full-content replacements and native-mutation preflight.
- Android imperative whole-document content setters now retry after an in-flight native update is acknowledged, so chat-style composers can repeatedly call `clearContent()` or `setContentJson({ type: 'doc', content: [] })` after sending messages.
- Android now requests a fresh IME input connection when a focused editor is made editable again, preventing chat composers from getting stuck after send flows that briefly pass `editable={false}` while clearing content.
- Android `clearContent()` now uses a reset-style native update that bypasses composition preflight and clears stale pending update queues.
- Android now explicitly invalidates the rendered editor view after Rust-backed full-content updates, preventing `clearContent()` resets from leaving stale pre-send text visible until the next key press.
- Android `clearContent()` now also sends reset updates through a dedicated prop-backed native reset lane, so composer clears are delivered even when the immediate Expo view command is delayed, resolves `false`, or races native view readiness.
- Android Expo prebuild projects can use the package config plugin to exclude obsolete JNA `armeabi`, `mips`, and `mips64` native libraries, avoiding NDK strip warnings in consuming apps.

### Tests

- Added Android regression coverage for committing and composing text again after an external clear, including after preflight adopts a native text mutation.
- Added React wrapper regression coverage for retrying Android `setContentJson()` after an in-flight native update and for `clearContent()`.
- Added Android regression coverage for a focused read-only toggle keeping the old input connection blocked while allowing a fresh connection to type again.
- Added React wrapper and Android native view coverage for reset updates bypassing blocked preflight, invalidating rendered content, retrying when native readiness is delayed, and superseding stale in-flight editor updates.

## [0.5.20] - 2026-06-06

### Fixed

- Android refreshes the focused IME session after JS-driven full-content replacements.

## [0.5.19] - 2026-06-03

### Fixed

- iOS renders an emoji correctly when it is the first character in the editor.
- iOS native toolbar mention suggestions now use adaptive foreground rendering without nesting glass inside the toolbar chrome, with semibold glass labels, an animated chrome transition, and tighter item padding.
- iOS native toolbar disabled buttons now use transparent native foreground color instead of fixed gray.
- Enabling mentions after editing no longer leaves the example editor bound to a stale or reset native editor instance.

### Tests

- Added iOS regression coverage for leading emoji rendering without splitting UTF-16 surrogate pairs.
- Added iOS regression coverage for adaptive native toolbar mention suggestion text.
- Added React wrapper regression coverage for preserving uncontrolled content and native view commands across live mentions toggles.

## [0.5.18] - 2026-06-02

### Changed

- Android Rust render application is deferred after `finishComposingText` and composition commits so the `InputConnection` stays alive for Samsung's follow-up space or autocorrect commit.
- Android editor update events are debounced and batch-drained, skipping stale-editor payloads.
- Android IME context strips synthetic empty-block placeholders from surrounding text and reports sentence-caps at rendered line starts (including after list markers), with a Samsung Keyboard fallback for stale shift state.
- Android composing text carries transient paragraph font styling so Samsung's pre-commit composition matches the surrounding text.
- iOS tracks an authorized UTF-16 selection range to detect stale UIKit carets left behind by autocomplete/autocorrect and maps them through the replacement range before committing to Rust.
- iOS inline predictions (marked text without `insertText`) are no longer committed to Rust.
- Example app output panel updates are debounced during fast typing.

### Fixed

- Android `commitCorrection` followed by a matching `commitText` no longer double-inserts the corrected word.
- Android `commitCorrection` during active composition defers the Rust insert until the IME's follow-up `commitText`, preventing a missing-word or double-word race.
- Android `finishComposingText` no longer triggers an `InputConnection` recreation before Samsung's pending space commit arrives.
- Android single-character delete-and-replace autocorrections, such as Gboard changing `i` to `I`, no longer lose the replacement commit.
- Android skips redundant spannable re-application when the visible text already matches the incoming Rust render, avoiding a scroll-position reset.
- Android refreshes IME state after block-split operations and corrects Samsung Keyboard composing text when the keyboard ignores line-boundary sentence caps.
- iOS caret after autocomplete insertion, autocorrect replacement, and list-context mutations now lands after the replacement text instead of at the pre-mutation offset.
- iOS `setMarkedText` flushes any pending native autocorrect before entering composition.

### Tests

- Expanded iOS regression coverage for stale-caret mapping, inline prediction isolation, list-context mutations, length-changing autocorrect, and marked-text flushing.
- Expanded Android regression coverage for sentence-caps, placeholder stripping, Samsung keyboard composing, `InputConnection` lifecycle, correction commit deduplication, render deferral, optimistic render reuse, and surrounding-delete autocorrect handling.

## [0.5.17] - 2026-05-19

### Added

- Added Android device IME regression coverage and a `test:android:device:ime` script for native keyboard suggestion and autocorrect flows.

### Changed

- Hardened JS/native command coordination so toolbar actions, mention insertion, content updates, and cached reads prepare or flush native editor state before mutating Rust content.
- Added editor identity and document-version scoping across native events, mention queries, editor-ready retries, pending native actions, and command retries to ignore stale native work.
- Refreshed native iOS core framework metadata from the rebuilt editor core artifacts.

### Fixed

- iOS autocorrect, autocomplete, marked text, paste, blur, input trait updates, toolbar actions, and mention selection now preserve authorized native text changes through reconciliation.
- Android IME composition, autocorrect, autocomplete, hardware keys, selection/range mapping, destroyed-editor handling, and pending native actions are guarded against stale or conflicting updates.
- Native UTF-16/scalar position bridging now handles Unicode and list-marker offsets more consistently across Android and iOS.

### Tests

- Expanded Android, iOS, and JS regression coverage for autocorrect/autocomplete, command preflight and retry, mention query and selection scoping, controlled content sync, editor lifecycle guards, and Unicode position mapping.

## [0.5.16] - 2026-05-14

### Fixed

- iOS and Android keyboard suggestions and autocorrections now commit into the Rust-backed editor state instead of being immediately reverted by reconciliation.

## [0.5.15] - 2026-05-12

### Added

- `NativeRichTextEditor` now exposes `autoCapitalize`, `autoCorrect`, and `keyboardType` props on iOS and Android.

### Fixed

- Standalone `EditorToolbar` instances now render mention suggestions while the editor's built-in toolbar is hidden.
- Standalone mention suggestion chips now apply mention addon popover styles and per-suggestion `resolveTheme` overrides.
- iOS focus restoration calls now explicitly discard `becomeFirstResponder()` return values, removing Swift unused-result warnings.

## [0.5.14] - 2026-05-06

### Fixed

- Hardened Android consumer ProGuard rules and JNA dependency metadata so minified apps keep the UniFFI/JNA runtime classes, including `com.sun.jna.Native`.

## [0.5.13] - 2026-05-06

### Fixed

- Android release builds with R8 minification now include package consumer ProGuard rules for the UniFFI/JNA bridge, fixing missing `java.awt.Component` failures from JNA desktop-only references.

## [0.5.12] - 2026-05-06

### Fixed

- Android standalone toolbar taps no longer dismiss the keyboard before the first editor newline has been entered.
- Android backspace now continues correctly after breaking an empty trailing item out of a multi-item list.
- Backspacing over list marker prefixes now joins previous list items or unwraps the first item instead of leaving the cursor stuck.
- Empty-block placeholder backspace handling now sends the caret scalar on Android and tolerates the pre-placeholder scalar path in the Rust core.

## [0.5.11] - 2026-05-05

### Added

- `NativeRichTextEditorRef.getCaretRect()` returns the current caret rectangle and editor dimensions in editor-local coordinates on iOS and Android.
- Standalone `EditorToolbar` instances now preserve editor focus by default via measured toolbar hit-test frames, with `preserveEditorFocus={false}` available for embedded toolbar cases.

### Fixed

- Standalone toolbar taps no longer blur the editor or dismiss and immediately re-show the keyboard on Android and iOS.
- Android standalone toolbar hit testing now handles multiple toolbar frames and Android coordinate-space differences between React Native `measureInWindow` and native raw touch events.
- Android focus-preservation state now starts inactive and is cleared on real blur so outside taps can still dismiss the keyboard.
- Android no longer mutates the keyboard toolbar view hierarchy from inside `WindowInsets` dispatch, avoiding a framework `dispatchApplyWindowInsets` null-reference crash.
- Android native toolbar active-button color resolution now uses the AppCompat `colorPrimary` attribute fallback, avoiding a Material `R.attr.colorPrimary` `NoSuchFieldError`.
- Added regression coverage for caret geometry, standalone toolbar frame serialization, Android toolbar hit testing, and toolbar focus-preservation state.

## [0.5.10] - 2026-05-04

### Fixed

- Android CRDT editing now keeps Samsung Keyboard and other IME composing text transient until commit, then applies the final text at the original Rust-authorised range.
- iOS marked-text composition now uses the same original-range commit path, preventing transient `UITextView` composition state from shifting CRDT insertion or replacement offsets.
- Added Android and iOS regression coverage for composition commits, selection replacement, transient deletes, and reconciliation suppression during composing text.

## [0.5.9] - 2026-05-03

### Fixed

- iOS no longer crashes under `KeyboardProvider` when the editor is wrapped by `react-native-keyboard-controller`.
- Android now respects `theme.backgroundColor: "transparent"` instead of falling back to a white editor background.

## [0.5.8] - 2026-05-02

### Added
- `EditorTheme.placeholderColor` for customising the placeholder text color.

## [0.5.7] - 2026-05-02

### Added

- `NativeProseViewer.contentId` and `NativeProseViewer.containerWidth` props for height pre-measurement, removing the brief zero-height flash on mount in `FlatList`.
- `clearHeightCache()` export to free cached viewer heights.
- `EditorLinkTheme` interface and `EditorTheme.links` for styling link text.
- `MentionsAddonConfig.resolveTheme` callback for per-mention theme overrides at insertion time. The resolved theme is stored as a `mentionTheme` attribute on the mention node.
- Rust render engine now includes `mentionTheme` on `OpaqueInlineAtom` elements and applies `mentionSuggestionChar` trigger prefixes to mention labels.

### Fixed

- Mention insertion in `NativeRichTextEditor` now resolves per-mention theme via `resolveTheme` before writing attributes.

## [0.5.6] - 2026-05-01

### Fixed

- Updated Android JNA to `5.18.1` so bundled native JNA libraries support 16 KB page-size Android devices required by Google Play.

## [0.5.5] - 2026-04-30

### Fixed

- `NativeProseViewer` no longer emits height before the native text view has been laid out, fixing inflated heights for long messages in list contexts on both iOS and Android.
- `NativeProseViewer` now converts Android pixel heights to density-independent points, matching `NativeRichTextEditor` behaviour.
- `NativeProseViewer` on Android no longer shows spellcheck underlines on rendered text.

## [0.5.4] - 2026-04-30

### Fixed

- `NativeProseViewer` now collapses to zero height when `collapseTrailingEmptyParagraphs` is enabled and the rendered document contains only empty paragraphs.
- `NativeProseViewer` now accepts later corrected height measurements so very long messages do not keep stale extra bottom spacing.

## [0.5.3] - 2026-04-14

### Added

- `NativeProseViewer.collapseTrailingEmptyParagraphs` to trim trailing empty paragraph blocks in viewer output, enabled by default.
- `NativeProseViewer` link taps are now enabled by default, with `onPressLink` available to intercept taps and run custom actions instead of the native default open behaviour.
- `NativeProseViewer.contentHTML` for rendering read-only HTML input directly.
- `EditorTheme.list.baseIndentMultiplier` to control the starting list indent level independently from the per-level `indent` step.
- `EditorTheme.toolbar.marginTop` and `EditorTheme.toolbar.showTopBorder` to tune the inline toolbar spacing and top separator.

### Changed

- `NativeProseViewer.contentRevision` replaces the JSON-specific `contentJSONRevision` prop name.
- Mention suggestions now render inside the JS inline toolbar path when `NativeRichTextEditor.toolbarPlacement` is set to `"inline"`.

## [0.5.2] - 2026-04-13

### Added

- `NativeRichTextEditor.autoDetectLinks` for opt-in automatic URL detection.
- Mentions addon `resolveSelectionAttrs` to merge custom attrs into mention nodes.
- `NativeProseViewer` mention rendering hooks for prefix insertion and per-mention theme overrides.

### Fixed

- Mention insertions now preserve `mentionSuggestionChar` in node attrs for parity with Tiptap-style mention payloads.
- `NativeProseViewer` auto-height is more stable for long content in delayed-layout contexts and ignores stale late shrink measurements.
- iOS now removes the leftover leading text gutter when `contentInsets` are explicitly set to zero.
- iOS list bullets and ordered markers no longer inherit bold sizing or weight from the first inline run in a list item.

## [0.5.1] - 2026-04-12

### Added

- `NativeProseViewer` mention rendering hooks for viewer-side prefix insertion and per-mention theme overrides.

### Fixed

- Moved prettier to dev dependencies.

## [0.5.0] - 2026-04-12

### Added

- `NativeProseViewer` for rendering static ProseMirror/Prose JSON without creating a full editable editor instance.
- Tappable mention support in the viewer via `onPressMention`.
- Native `renderDocumentJson` bridge support for turning document JSON into render elements without mounting an editor surface.

## [0.4.3] - 2026-04-11

### Fixed

- iOS now restores sentence-start auto-capitalization when focus lands in a fully empty editor.
- `insertContentHtml()` and `insertContentJson()` now resolve mixed block fragments such as paragraph-plus-list content at the block level instead of trying to nest block nodes inside the current paragraph, preventing `paragraph has unexpected child 'paragraph'` transform errors.

## [0.4.2] - 2026-04-11

### Fixed

- Whole-document JSON entry points now normalize `{ type: 'doc', content: [] }` to a schema-valid empty document before passing content into the Rust core. This covers `initialJSON`, controlled `valueJSON`, and imperative `setContentJson()` or bridge-level JSON replacement calls, preventing `doc requires at least 1 child` transform errors with schemas that require block content.

## [0.4.1] - 2026-04-11

### Fixed

- Collaboration disconnect and destroy flows now clear and broadcast removal of the local awareness session so remote peers do not keep stale duplicate cursors after unmounts or reconnects.
- Collaboration state now preserves legitimately empty shared documents. The schema-aware empty-document fallback is bootstrap-only and is no longer reported back as durable shared content.
- Android placeholders now follow the effective paragraph text style and auto-grow height accounts for wrapped placeholder lines while the editor is empty.

### Performance

- iOS now applies localised render-block patches and faster attributed-text mutations for many in-place edits.
- iOS position conversion now uses cached UTF-16/scalar lookup tables with incremental patch updates.
- iOS auto-grow layout and remote-selection rendering now do less redundant work by caching measured content height, coalescing overlay refreshes, and skipping unchanged native prop payloads for theme, addons, toolbar, and remote selections.
- Android now skips full native render rebuilds for no-op updates when the resolved render blocks and visual styling are unchanged.
- Collaboration now avoids rebroadcasting identical local selection and focus awareness payloads.

## [0.4.0] - 2026-04-07

### Added

- Heading support with `h1` through `h6` schema nodes in both `tiptapSchema` and `prosemirrorSchema` presets.
- `group` toolbar item type for collapsing multiple buttons behind one slot, with `'expand'` and `'menu'` presentation modes.

## [0.3.0] - 2026-04-06

### Added

- Block image node with native resize handles on iOS and Android.
- `onRequestImage`, `insertImage(src, attrs?)`, `ImageRequestContext`, `allowBase64Images`, `allowImageResizing`.
- `imageNodeSpec`, `withImagesSchema`, `buildImageFragmentJson` schema helpers.
- `onHistoryStateChange` callback for standalone toolbar undo/redo state.
- `attrs` field on `RenderElement`.

### Fixed

- iOS native toolbar disabled buttons invisible on dark blur backgrounds.

### Changed

- Default toolbar icon set now includes `image`.

## [0.2.0] - 2026-04-02

### Added

- Real-time collaboration support via `useYjsCollaboration` hook and `createYjsCollaborationController` factory.
- Collaboration types: `YjsCollaborationOptions`, `YjsCollaborationState`, `YjsTransportStatus`, `LocalAwarenessUser`, `LocalAwarenessState`, `CollaborationPeer`, `EncodedCollaborationStateInput`.
- Remote selection decorations for rendering other users' cursors and selections as native overlays.
- Blockquote support: `toggleBlockquote()` ref method and default toolbar item.
- Link toolbar item type with `onRequestLink` callback and `LinkRequestContext` for host-driven URL entry.
- `markAttrs` field on `ActiveState` exposing active mark attributes (e.g. link `href`).
- `EditorLayoutManager` on iOS for custom glyph and list marker rendering.
- `PositionBridge` on iOS for UTF-16 to Unicode scalar offset conversion.
- `RemoteSelectionOverlayView` on Android for rendering remote user selections.
- Native collaboration session management in the bridge layer (create, destroy, encode/decode state).
- `encodeCollaborationStateBase64` and `decodeCollaborationStateBase64` utility functions.
- `buildMentionFragmentJson` helper for programmatic mention insertion.
- Collaboration guide with full API reference documentation.
- Documentation for `RemoteSelectionDecoration`, `EditorAddonEvent`, and mention schema helpers.

### Changed

- Default `heightBehavior` is now `'autoGrow'` instead of `'fixed'`.
- Android toolbar updated with blockquote and link icon mappings and Material Design color support.
- iOS native module now exposes `editorSetMark`, `editorUnsetMark`, and `editorToggleBlockquote`.
- Example app restructured with collaboration panel and updated demo components.

## [0.1.1] - 2026-03-30

### Fixed

- iOS test destination configuration.

## [0.1.0] - 2026-03-30

### Added

- Initial release with native rich text editor for React Native (Expo module).
- Rust-powered editor core with ProseMirror-compatible document model.
- iOS and Android native rendering with platform text views.
- Built-in formatting toolbar with configurable items.
- Tiptap and ProseMirror schema presets.
- `EditorTheme` system for content, mention, and toolbar styling.
- Mentions addon with native suggestion UI.
- Controlled and uncontrolled content modes (HTML and JSON).
- Undo/redo history.

[2.5.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.4.1...2.5.0
[2.4.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.4.0...2.4.1
[2.4.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.3.1...2.4.0
[2.3.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.3.0...2.3.1
[2.3.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.2.5...2.3.0
[2.2.5]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.2.4...2.2.5
[2.2.4]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.2.3...2.2.4
[2.2.3]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.2.2...2.2.3
[2.2.2]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.2.1...2.2.2
[2.2.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.2.0...2.2.1
[2.2.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.1.3...2.2.0
[2.1.3]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.1.2...2.1.3
[2.1.2]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.1.1...2.1.2
[2.1.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.1.0...2.1.1
[2.1.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.12...2.1.0
[2.0.12]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.11...2.0.12
[2.0.11]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.10...2.0.11
[2.0.10]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.9...2.0.10
[2.0.9]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.8...2.0.9
[2.0.8]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.7...2.0.8
[2.0.7]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.6...2.0.7
[2.0.6]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.5...2.0.6
[2.0.5]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.4...2.0.5
[2.0.4]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.3...2.0.4
[2.0.3]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.2...2.0.3
[2.0.2]: https://github.com/apollohg/react-native-rich-text-editor/compare/2.0.1...2.0.2
[2.0.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.3...2.0.1
[1.0.3]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.2...1.0.3
[1.0.2]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.1...1.0.2
[1.0.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0...1.0.1
[1.0.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha.7...1.0.0
[1.0.0-alpha.7]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha.6...1.0.0-alpha.7
[1.0.0-alpha.6]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha.5...1.0.0-alpha.6
[1.0.0-alpha.5]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha.4...1.0.0-alpha.5
[1.0.0-alpha.4]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha.3...1.0.0-alpha.4
[1.0.0-alpha.3]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha.2...1.0.0-alpha.3
[1.0.0-alpha.2]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha.1...1.0.0-alpha.2
[1.0.0-alpha.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/1.0.0-alpha...1.0.0-alpha.1
[1.0.0-alpha]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.25...1.0.0-alpha
[0.5.25]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.24...0.5.25
[0.5.24]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.23...0.5.24
[0.5.23]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.22...0.5.23
[0.5.22]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.21...0.5.22
[0.5.21]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.20...0.5.21
[0.5.20]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.19...0.5.20
[0.5.19]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.18...0.5.19
[0.5.18]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.17...0.5.18
[0.5.17]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.16...0.5.17
[0.5.16]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.15...0.5.16
[0.5.15]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.14...0.5.15
[0.5.14]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.13...0.5.14
[0.5.13]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.12...0.5.13
[0.5.12]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.11...0.5.12
[0.5.11]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.10...0.5.11
[0.5.10]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.9...0.5.10
[0.5.9]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.8...0.5.9
[0.5.8]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.7...0.5.8
[0.5.7]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.6...0.5.7
[0.5.6]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.5...0.5.6
[0.5.5]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.4...0.5.5
[0.5.4]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.3...0.5.4
[0.5.3]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.2...0.5.3
[0.5.2]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.1...0.5.2
[0.5.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.5.0...0.5.1
[0.5.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.4.3...0.5.0
[0.4.3]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.4.2...0.4.3
[0.4.2]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.4.1...0.4.2
[0.4.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.4.0...0.4.1
[0.4.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.3.0...0.4.0
[0.3.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.2.0...0.3.0
[0.2.0]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.1.0...0.2.0
[0.1.1]: https://github.com/apollohg/react-native-rich-text-editor/compare/0.1.0...0.1.1
[0.1.0]: https://github.com/apollohg/react-native-rich-text-editor/releases/tag/0.1.0
