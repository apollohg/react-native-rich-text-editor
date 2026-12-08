use crate::boundary::ResourceLimits;
use crate::model::{Document, Node};
use crate::schema::Schema;
use crate::test_support::inline_node_schema::{inline_tag_schema, INLINE_TAG_NODE};
use crate::tiptap_schema;
use crate::yrs_engine::{
    force_eager_mutation_lowering_for_test, Affinity, DocumentScope, EditingLimits,
    EditorOffsetKind, HistoryPolicy, InitializationMode, ResolvedSelection, RevisionedPosition,
    RevisionedRange, SelectionInput, SelectionIntent, TransactionOrigin, TypedCommand,
    TypedOperation, TypedTransaction, TypedTransactionResult, YrsDocumentEngine, YrsEngineConfig,
};
use std::collections::HashMap;
use yrs::types::Attrs;
use yrs::updates::decoder::Decode;
use yrs::{
    Any, Doc, OffsetKind, Options, ReadTxn, StateVector, Text, Transact, TransactionMut, Update,
    WriteTxn, Xml, XmlElementPrelim, XmlElementRef, XmlFragment, XmlTextPrelim, XmlTextRef,
};

const FRAGMENT_NAME: &str = "prosemirror";

fn engine_with(
    schema: Schema,
    initialization_mode: InitializationMode,
    scope: Option<DocumentScope>,
) -> YrsDocumentEngine {
    YrsDocumentEngine::new(YrsEngineConfig {
        schema,
        fragment_name: FRAGMENT_NAME.into(),
        initialization_mode,
        resource_limits: ResourceLimits::default(),
        editing_limits: EditingLimits::default(),
        max_length: None,
        scope,
    })
    .unwrap()
}

fn engine() -> YrsDocumentEngine {
    engine_with(tiptap_schema(), InitializationMode::LocalEmpty, None)
}

fn point(offset: u32, affinity: Affinity) -> RevisionedPosition {
    RevisionedPosition {
        offset,
        kind: EditorOffsetKind::Scalar,
        affinity,
    }
}

fn apply(engine: &mut YrsDocumentEngine, request_id: u64, operations: Vec<TypedOperation>) {
    engine
        .apply_typed_transaction(TypedTransaction {
            request_id,
            base_document_revision: engine.revision(),
            origin: TransactionOrigin::LocalApi,
            operations,
            selection_intent: SelectionIntent::UseOperationResult,
            history_policy: HistoryPolicy::Skip,
        })
        .unwrap();
}

fn import_marked_text(engine: &mut YrsDocumentEngine) {
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"ab","marks":[{"type":"bold"}]}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
}

#[test]
fn split_at_start_after_deleting_marked_prefix() {
    let mut engine = engine();
    import_marked_text(&mut engine);

    apply(
        &mut engine,
        1,
        vec![TypedOperation::DeleteRange {
            range: RevisionedRange {
                from: point(0, Affinity::After),
                to: point(1, Affinity::After),
            },
        }],
    );
    apply(
        &mut engine,
        2,
        vec![TypedOperation::SplitBlock {
            at: point(0, Affinity::After),
            node_type: "paragraph".into(),
            attrs: Default::default(),
        }],
    );

    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph"},
                {"type": "paragraph", "content": [
                    {"type": "text", "text": "b", "marks": [{"type": "bold"}]}
                ]}
            ]
        }))
    );
}

#[test]
fn split_at_start_of_untouched_text() {
    let mut engine = engine();
    import_marked_text(&mut engine);

    apply(
        &mut engine,
        1,
        vec![TypedOperation::SplitBlock {
            at: point(0, Affinity::After),
            node_type: "paragraph".into(),
            attrs: Default::default(),
        }],
    );

    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph"},
                {"type": "paragraph", "content": [
                    {"type": "text", "text": "ab", "marks": [{"type": "bold"}]}
                ]}
            ]
        }))
    );
}

#[test]
fn split_at_start_then_insert_can_target_either_side() {
    for (affinity, expected) in [
        (
            Affinity::Before,
            serde_json::json!({
                "type": "doc",
                "content": [
                    {"type": "paragraph", "content": [{"type": "text", "text": "x"}]},
                    {"type": "paragraph", "content": [
                        {"type": "text", "text": "ab", "marks": [{"type": "bold"}]}
                    ]}
                ]
            }),
        ),
        (
            Affinity::After,
            serde_json::json!({
                "type": "doc",
                "content": [
                    {"type": "paragraph"},
                    {"type": "paragraph", "content": [
                        {"type": "text", "text": "x"},
                        {"type": "text", "text": "ab", "marks": [{"type": "bold"}]}
                    ]}
                ]
            }),
        ),
    ] {
        let mut engine = engine();
        import_marked_text(&mut engine);
        apply(
            &mut engine,
            1,
            vec![
                TypedOperation::SplitBlock {
                    at: point(0, Affinity::After),
                    node_type: "paragraph".into(),
                    attrs: Default::default(),
                },
                TypedOperation::InsertText {
                    at: point(0, affinity),
                    text: "x".into(),
                    marks: vec![],
                },
            ],
        );
        assert_eq!(engine.document_json(), Some(expected));
    }
}

#[test]
fn delete_then_split_at_start_in_one_envelope() {
    let mut engine = engine();
    import_marked_text(&mut engine);
    apply(
        &mut engine,
        1,
        vec![
            TypedOperation::DeleteRange {
                range: RevisionedRange {
                    from: point(0, Affinity::After),
                    to: point(1, Affinity::After),
                },
            },
            TypedOperation::SplitBlock {
                at: point(0, Affinity::After),
                node_type: "paragraph".into(),
                attrs: Default::default(),
            },
        ],
    );
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph"},
                {"type": "paragraph", "content": [
                    {"type": "text", "text": "b", "marks": [{"type": "bold"}]}
                ]}
            ]
        }))
    );
}

#[test]
fn split_before_first_text_after_atom_keeps_a_left_insertion_gap() {
    let mut engine = engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"hardBreak"},{"type":"text","text":"b"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    apply(
        &mut engine,
        1,
        vec![
            TypedOperation::SplitBlock {
                at: point(1, Affinity::After),
                node_type: "paragraph".into(),
                attrs: Default::default(),
            },
            TypedOperation::InsertText {
                at: point(1, Affinity::Before),
                text: "x".into(),
                marks: vec![],
            },
        ],
    );
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [
                    {"type": "hardBreak"},
                    {"type": "text", "text": "x"}
                ]},
                {"type": "paragraph", "content": [{"type": "text", "text": "b"}]}
            ]
        }))
    );
}

// Return-at-end-of-block (E1): the v2 lowering must accept a SplitBlock whose
// boundary is the very end of a block (empty suffix) and materialize the
// right sibling from the compiler preview.

fn import(engine: &mut YrsDocumentEngine, json: &str) {
    engine
        .import_json(json, TransactionOrigin::DocumentImport)
        .unwrap();
}

fn split_paragraph(at: u32) -> TypedOperation {
    TypedOperation::SplitBlock {
        at: point(at, Affinity::After),
        node_type: "paragraph".into(),
        attrs: Default::default(),
    }
}

fn insert_text(at: u32, text: &str) -> TypedOperation {
    TypedOperation::InsertText {
        at: point(at, Affinity::After),
        text: text.into(),
        marks: vec![],
    }
}

fn apply_input(
    engine: &mut YrsDocumentEngine,
    request_id: u64,
    operations: Vec<TypedOperation>,
) -> TypedTransactionResult {
    engine
        .apply_typed_transaction_with_result(TypedTransaction {
            request_id,
            base_document_revision: engine.revision(),
            origin: TransactionOrigin::LocalInput,
            operations,
            selection_intent: SelectionIntent::UseOperationResult,
            history_policy: HistoryPolicy::Boundary,
        })
        .unwrap()
}

fn assert_collapsed_text_selection(result: &TypedTransactionResult, scalar: u32) {
    let ResolvedSelection::Text { anchor, head } = result.selection else {
        panic!("expected a text selection, got {:?}", result.selection);
    };
    assert_eq!(anchor, head, "split selection must be collapsed");
    assert_eq!(
        head.scalar, scalar,
        "selection must land at the start of the new block"
    );
}

#[test]
fn split_at_end_of_text_block_creates_empty_right_block_and_accepts_input() {
    let mut engine = engine();
    import(
        &mut engine,
        r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"ab"}]}]}"#,
    );

    // Caret at the very end of "ab" (scalar 2): Return-at-EOL.
    let split = apply_input(&mut engine, 1, vec![split_paragraph(2)]);
    assert!(split.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]},
                {"type": "paragraph"}
            ]
        }))
    );
    // Standard Return-at-EOL: selection at the start of the new block.
    // An empty block occupies one rendered scalar and the engine maps its
    // only cursor position to the end of that range ("ab" = 2, block
    // separator = 1, empty-block cursor = 4).
    assert_collapsed_text_selection(&split, 4);

    // Subsequent typed input lands in the new block.
    let insert = apply_input(&mut engine, 2, vec![insert_text(4, "x")]);
    assert!(insert.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]},
                {"type": "paragraph", "content": [{"type": "text", "text": "x"}]}
            ]
        }))
    );

    // Undo restores one block step by step; redo re-applies both steps.
    assert!(engine.can_undo());
    engine.undo(3).unwrap();
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]},
                {"type": "paragraph"}
            ]
        }))
    );
    engine.undo(4).unwrap();
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]}
            ]
        }))
    );
    assert!(engine.can_redo());
    engine.redo(5).unwrap();
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]},
                {"type": "paragraph"}
            ]
        }))
    );
    engine.redo(6).unwrap();
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]},
                {"type": "paragraph", "content": [{"type": "text", "text": "x"}]}
            ]
        }))
    );
}

#[test]
fn split_at_end_of_empty_paragraph_creates_two_empty_blocks() {
    let mut engine = engine();
    import(
        &mut engine,
        r#"{"type":"doc","content":[{"type":"paragraph"}]}"#,
    );

    // Caret at scalar 0 of an empty block is also an end-of-block split.
    let split = apply_input(&mut engine, 1, vec![split_paragraph(0)]);
    assert!(split.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [{"type": "paragraph"}, {"type": "paragraph"}]
        }))
    );
    // Two empty blocks: the second block starts at scalar 2 (empty block = 1,
    // separator = 1) and its cursor maps to scalar 3.
    assert_collapsed_text_selection(&split, 3);

    let insert = apply_input(&mut engine, 2, vec![insert_text(3, "x")]);
    assert!(insert.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph"},
                {"type": "paragraph", "content": [{"type": "text", "text": "x"}]}
            ]
        }))
    );
}

#[test]
fn split_at_end_of_list_item_paragraph_creates_sibling_list_item() {
    let mut engine = engine();
    import(
        &mut engine,
        r#"{"type":"doc","content":[{"type":"bulletList","content":[{"type":"listItem","content":[{"type":"paragraph","content":[{"type":"text","text":"ab"}]}]}]}]}"#,
    );

    // The rendered "• " marker occupies two scalars, so the caret at the very
    // end of "ab" sits at scalar 4.
    let split = apply_input(&mut engine, 1, vec![split_paragraph(4)]);
    assert!(split.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [{
                "type": "bulletList",
                "content": [
                    {"type": "listItem", "content": [
                        {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]}
                    ]},
                    {"type": "listItem", "content": [{"type": "paragraph"}]}
                ]
            }]
        }))
    );
    // New item cursor: 2 (marker) + 2 ("ab") + 1 (separator) + 2 (new marker)
    // + 1 (empty-block cursor) = 8.
    assert_collapsed_text_selection(&split, 8);

    let insert = apply_input(&mut engine, 2, vec![insert_text(8, "x")]);
    assert!(insert.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [{
                "type": "bulletList",
                "content": [
                    {"type": "listItem", "content": [
                        {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]}
                    ]},
                    {"type": "listItem", "content": [
                        {"type": "paragraph", "content": [{"type": "text", "text": "x"}]}
                    ]}
                ]
            }]
        }))
    );
}

#[test]
fn split_at_end_of_blockquote_paragraph_creates_sibling_inside_quote() {
    let mut engine = engine();
    import(
        &mut engine,
        r#"{"type":"doc","content":[{"type":"blockquote","content":[{"type":"paragraph","content":[{"type":"text","text":"ab"}]}]}]}"#,
    );

    let split = apply_input(&mut engine, 1, vec![split_paragraph(2)]);
    assert!(split.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [{
                "type": "blockquote",
                "content": [
                    {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]},
                    {"type": "paragraph"}
                ]
            }]
        }))
    );
    assert_collapsed_text_selection(&split, 4);
}

#[test]
fn split_block_on_empty_blockquote_paragraph_exits_quote() {
    let mut engine = engine();
    import(
        &mut engine,
        r#"{"type":"doc","content":[{"type":"blockquote","content":[{"type":"paragraph","content":[{"type":"text","text":"Hello"}]},{"type":"paragraph"}]}]}"#,
    );

    // Caret in the empty paragraph: "Hello" = 5 scalars, block separator = 1,
    // empty-block cursor = 7. Selection normalization places the caret at the
    // doc position that resolves into the empty paragraph.
    engine
        .apply_typed_transaction(TypedTransaction {
            request_id: 1,
            base_document_revision: engine.revision(),
            origin: TransactionOrigin::LocalApi,
            operations: vec![],
            selection_intent: SelectionIntent::Set(SelectionInput::Text {
                anchor: point(7, Affinity::Before),
                head: point(7, Affinity::Before),
            }),
            history_policy: HistoryPolicy::Skip,
        })
        .unwrap();

    let split = engine
        .apply_command(2, TypedCommand::SplitBlock)
        .unwrap()
        .expect("split command must apply");
    assert!(split.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {
                    "type": "blockquote",
                    "content": [
                        {"type": "paragraph", "content": [{"type": "text", "text": "Hello"}]}
                    ]
                },
                {"type": "paragraph"}
            ]
        }))
    );

    // The caret lands in the new sibling paragraph outside the quote, so typed
    // input continues outside the blockquote.
    let insert = engine
        .apply_command(3, TypedCommand::InsertText { text: "x".into() })
        .unwrap()
        .expect("insert command must apply");
    assert!(insert.changed);
    assert_eq!(
        engine.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {
                    "type": "blockquote",
                    "content": [
                        {"type": "paragraph", "content": [{"type": "text", "text": "Hello"}]}
                    ]
                },
                {"type": "paragraph", "content": [{"type": "text", "text": "x"}]}
            ]
        }))
    );
}

#[test]
fn split_at_end_update_applies_cleanly_to_a_raw_yrs_replica() {
    let scope = || {
        Some(DocumentScope {
            document_id: "e1-split-document".into(),
            lineage_id: "e1-split-lineage".into(),
        })
    };
    let mut engine = engine_with(tiptap_schema(), InitializationMode::LocalEmpty, scope());
    import(
        &mut engine,
        r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"ab"}]}]}"#,
    );
    let base_encoded = engine.encoded_state().unwrap();

    apply_input(&mut engine, 1, vec![split_paragraph(2)]);
    apply_input(&mut engine, 2, vec![insert_text(4, "x")]);

    // The produced update-v1: diff the engine's post-split state against the
    // pre-split base, encoded from a raw yrs replica of the engine state.
    let engine_raw = Doc::with_options(Options {
        client_id: yrs::ClientID::new(70_002),
        offset_kind: OffsetKind::Utf16,
        ..Options::default()
    });
    engine_raw.get_or_insert_xml_fragment(FRAGMENT_NAME);
    engine_raw
        .transact_mut()
        .apply_update(Update::decode_v1(&engine.encoded_state().unwrap()).unwrap())
        .unwrap();

    // Independent raw yrs replica: base state, then the produced update-v1.
    let raw = Doc::with_options(Options {
        client_id: yrs::ClientID::new(70_001),
        offset_kind: OffsetKind::Utf16,
        ..Options::default()
    });
    raw.get_or_insert_xml_fragment(FRAGMENT_NAME);
    raw.transact_mut()
        .apply_update(Update::decode_v1(&base_encoded).unwrap())
        .unwrap();
    let diff = {
        let base_txn = raw.transact();
        let base_vector = base_txn.state_vector();
        engine_raw
            .transact()
            .encode_state_as_update_v1(&base_vector)
    };
    raw.transact_mut()
        .apply_update(Update::decode_v1(&diff).unwrap())
        .unwrap();

    // Convergence: the merged replica holds exactly the engine's item set —
    // no duplicated structure, nothing extra.
    assert_eq!(
        raw.transact().state_vector(),
        engine_raw.transact().state_vector(),
        "merged raw replica must converge to the engine's exact state"
    );

    // The merged replica hydrates to the same two-block document.
    let merged_update = {
        let txn = raw.transact();
        txn.encode_state_as_update_v1(&StateVector::default())
    };
    let mut snapshot = engine.export_snapshot().unwrap();
    snapshot.encoded_state = merged_update;
    let mut replica = engine_with(tiptap_schema(), InitializationMode::AwaitRemote, scope());
    replica.restore_snapshot(&snapshot).unwrap();
    assert_eq!(replica.document_json(), engine.document_json());
    assert_eq!(
        replica.document_json(),
        Some(serde_json::json!({
            "type": "doc",
            "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "ab"}]},
                {"type": "paragraph", "content": [{"type": "text", "text": "x"}]}
            ]
        }))
    );
}

const INLINE_TAG_DOCUMENT_ID: &str = "inline-tag-split-document";
const INLINE_TAG_LINEAGE_ID: &str = "inline-tag-split-lineage";
const PARAGRAPH_NODE: &str = "paragraph";
const BOLD_MARK: &str = "bold";
const TAG_ID_ATTR: &str = "id";
const TAG_ID: i64 = 7;
const UNMARKED_PREFIX: &str = "a";
const BOLD_TEXT: &str = "b";
const UNMARKED_SUFFIX: &str = " ";
const TAG_TEXT: &str = "x";
const TAIL_TEXT: &str = "tail";
const TAIL_SPLIT_OFFSET: usize = 1;
const BLOCK_OPEN_TOKEN_SIZE: u32 = 1;
const PEER_STATE_REQUEST_ID: u64 = 1;
const STATE_VECTOR_REQUEST_ID: u64 = 2;
const SPLIT_REQUEST_ID: u64 = 3;
const DIFF_REQUEST_ID: u64 = 4;
const REPLICA_UPDATE_REQUEST_ID: u64 = 5;

fn inline_tag_engine(initialization_mode: InitializationMode) -> YrsDocumentEngine {
    engine_with(
        inline_tag_schema(),
        initialization_mode,
        Some(DocumentScope {
            document_id: INLINE_TAG_DOCUMENT_ID.into(),
            lineage_id: INLINE_TAG_LINEAGE_ID.into(),
        }),
    )
}

fn bold_attrs() -> Attrs {
    Attrs::from([(BOLD_MARK.into(), Any::from(HashMap::<String, Any>::new()))])
}

fn append_run(txn: &mut TransactionMut, text: &XmlTextRef, run: &str, attrs: Attrs) {
    let end = text.len(txn);
    text.insert_with_attributes(txn, end, run, attrs);
}

fn y_prosemirror_peer_update(
    write_text_before_tag: impl Fn(&mut TransactionMut, &XmlElementRef) -> u32,
) -> Vec<u8> {
    let peer = Doc::new();
    let mut txn = peer.transact_mut();
    let fragment = txn.get_or_insert_xml_fragment(FRAGMENT_NAME);
    let first = fragment.insert(&mut txn, 0, XmlElementPrelim::empty(PARAGRAPH_NODE));
    let tag_storage_index = write_text_before_tag(&mut txn, &first);
    let tag = first.insert(
        &mut txn,
        tag_storage_index,
        XmlElementPrelim::empty(INLINE_TAG_NODE),
    );
    tag.insert_attribute(&mut txn, TAG_ID_ATTR, Any::Number(yrs::Number::Int(TAG_ID)));
    tag.insert(&mut txn, 0, XmlTextPrelim::new(TAG_TEXT));
    let second = fragment.insert(&mut txn, 1, XmlElementPrelim::empty(PARAGRAPH_NODE));
    second.insert(&mut txn, 0, XmlTextPrelim::new(TAIL_TEXT));
    txn.encode_state_as_update_v1(&StateVector::default())
}

fn y_prosemirror_marked_text_then_tag_update() -> Vec<u8> {
    y_prosemirror_peer_update(|txn, paragraph| {
        let marked_text = paragraph.insert(txn, 0, XmlTextPrelim::new(UNMARKED_PREFIX));
        append_run(txn, &marked_text, BOLD_TEXT, bold_attrs());
        append_run(txn, &marked_text, UNMARKED_SUFFIX, Attrs::new());
        1
    })
}

fn y_prosemirror_equal_marks_across_text_siblings_then_tag_update() -> Vec<u8> {
    y_prosemirror_peer_update(|txn, paragraph| {
        let first_text = paragraph.insert(txn, 0, XmlTextPrelim::new(UNMARKED_PREFIX));
        append_run(txn, &first_text, BOLD_TEXT, bold_attrs());
        let second_text = paragraph.insert(txn, 1, XmlTextPrelim::new(""));
        append_run(txn, &second_text, BOLD_TEXT, bold_attrs());
        append_run(txn, &second_text, UNMARKED_SUFFIX, Attrs::new());
        2
    })
}

fn text_paragraph(text: &str) -> serde_json::Value {
    serde_json::json!({"type": PARAGRAPH_NODE, "content": [{"type": "text", "text": text}]})
}

fn marked_text_then_tag_paragraph() -> serde_json::Value {
    paragraph_with_bold_text_then_tag(BOLD_TEXT)
}

fn equal_marks_across_text_siblings_then_tag_paragraph() -> serde_json::Value {
    paragraph_with_bold_text_then_tag(&BOLD_TEXT.repeat(2))
}

fn paragraph_with_bold_text_then_tag(bold_text: &str) -> serde_json::Value {
    serde_json::json!({"type": PARAGRAPH_NODE, "content": [
        {"type": "text", "text": UNMARKED_PREFIX},
        {"type": "text", "text": bold_text, "marks": [{"type": BOLD_MARK}]},
        {"type": "text", "text": UNMARKED_SUFFIX},
        {"type": INLINE_TAG_NODE, "attrs": {TAG_ID_ATTR: TAG_ID}, "content": [
            {"type": "text", "text": TAG_TEXT}
        ]}
    ]})
}

fn block_content_start(document: &Document, block_index: usize) -> u32 {
    let preceding_blocks_size = document
        .root()
        .content()
        .unwrap()
        .iter()
        .take(block_index)
        .map(Node::node_size)
        .sum::<u32>();
    preceding_blocks_size + BLOCK_OPEN_TOKEN_SIZE
}

fn assert_split_beside_marked_text_and_tag_converges(
    peer_update: &[u8],
    first_paragraph: &serde_json::Value,
    split_doc_pos: impl Fn(&Document) -> u32,
    expected_after_first_paragraph: serde_json::Value,
) {
    let mut expected_content = vec![first_paragraph.clone()];
    expected_content.extend(
        expected_after_first_paragraph
            .as_array()
            .expect("the blocks after the first paragraph are an array")
            .iter()
            .cloned(),
    );
    let expected = serde_json::json!({"type": "doc", "content": expected_content});
    for forced_eager_lowering in [false, true] {
        let mut engine = inline_tag_engine(InitializationMode::AwaitRemote);
        engine
            .apply_remote_update_v1(PEER_STATE_REQUEST_ID, peer_update)
            .unwrap();
        assert_eq!(
            engine.document_json(),
            Some(serde_json::json!({"type": "doc", "content": [
                first_paragraph,
                text_paragraph(TAIL_TEXT)
            ]})),
            "the y-prosemirror layout must decode to the marked text and tag document"
        );
        let base_snapshot = engine.export_snapshot().unwrap();
        let base_state_vector = engine
            .encode_state_vector_v1(STATE_VECTOR_REQUEST_ID)
            .unwrap();
        let document = engine.document().unwrap();
        let doc_pos = split_doc_pos(document);
        let scalar = engine
            .position_map()
            .unwrap()
            .doc_to_scalar(doc_pos, document);
        let context = format!(
            "split at doc {doc_pos} (scalar {scalar}), forced eager: {forced_eager_lowering}"
        );
        eprintln!("{context}");

        {
            let _eager_lowering =
                forced_eager_lowering.then(force_eager_mutation_lowering_for_test);
            apply_input(&mut engine, SPLIT_REQUEST_ID, vec![split_paragraph(scalar)]);
        }

        assert_eq!(engine.document_json(), Some(expected.clone()), "{context}");
        let update = engine
            .encode_diff_v1(DIFF_REQUEST_ID, &base_state_vector)
            .unwrap();
        let mut replica = inline_tag_engine(InitializationMode::AwaitRemote);
        replica.restore_snapshot(&base_snapshot).unwrap();
        replica
            .apply_remote_update_v1(REPLICA_UPDATE_REQUEST_ID, &update)
            .unwrap();
        assert_eq!(replica.document_json(), engine.document_json(), "{context}");
    }
}

fn tail_split_doc_pos(document: &Document) -> u32 {
    block_content_start(document, 1) + TAIL_SPLIT_OFFSET as u32
}

fn tail_split_blocks() -> serde_json::Value {
    let (head, tail) = TAIL_TEXT.split_at(TAIL_SPLIT_OFFSET);
    serde_json::json!([text_paragraph(head), text_paragraph(tail)])
}

fn after_first_paragraph_doc_pos(document: &Document) -> u32 {
    let first_block = document.root().content().unwrap().child(0).unwrap();
    block_content_start(document, 0) + first_block.content_size()
}

fn empty_paragraph_then_tail_blocks() -> serde_json::Value {
    serde_json::json!([{"type": PARAGRAPH_NODE}, text_paragraph(TAIL_TEXT)])
}

#[test]
fn enter_elsewhere_in_a_document_with_marked_text_before_an_inline_node_keeps_the_node() {
    assert_split_beside_marked_text_and_tag_converges(
        &y_prosemirror_marked_text_then_tag_update(),
        &marked_text_then_tag_paragraph(),
        tail_split_doc_pos,
        tail_split_blocks(),
    );
}

#[test]
fn enter_after_an_inline_node_that_follows_marked_text_keeps_the_node() {
    assert_split_beside_marked_text_and_tag_converges(
        &y_prosemirror_marked_text_then_tag_update(),
        &marked_text_then_tag_paragraph(),
        after_first_paragraph_doc_pos,
        empty_paragraph_then_tail_blocks(),
    );
}

#[test]
fn enter_beside_an_inline_node_after_equal_marks_across_text_siblings_keeps_the_node() {
    let peer_update = y_prosemirror_equal_marks_across_text_siblings_then_tag_update();
    let first_paragraph = equal_marks_across_text_siblings_then_tag_paragraph();
    assert_split_beside_marked_text_and_tag_converges(
        &peer_update,
        &first_paragraph,
        tail_split_doc_pos,
        tail_split_blocks(),
    );
    assert_split_beside_marked_text_and_tag_converges(
        &peer_update,
        &first_paragraph,
        after_first_paragraph_doc_pos,
        empty_paragraph_then_tail_blocks(),
    );
}
