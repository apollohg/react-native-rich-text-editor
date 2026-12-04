const SHARED_PARAGRAPHS: [&str; 3] = ["First", "Second paragraph", "Third"];
const CARET_AFTER_SECOND_PAR: u32 = 16;
const CARET_AFTER_TH: u32 = 25;

struct CollaboratorChange {
    name: &'static str,
    caret: u32,
    change: fn(&mut yrs::TransactionMut, &yrs::XmlFragmentRef),
    typed: &'static [&'static str],
}

fn change_remotely(
    local: &YrsDocumentEngine,
    change: impl FnOnce(&mut yrs::TransactionMut, &yrs::XmlFragmentRef),
) -> Vec<u8> {
    let peer = yrs::Doc::new();
    let mut txn = peer.transact_mut();
    txn.apply_update(yrs::Update::decode_v1(&local.encoded_state().unwrap()).unwrap())
        .unwrap();
    let before = txn.state_vector();
    let fragment = txn.get_or_insert_xml_fragment("prosemirror");
    change(&mut txn, &fragment);
    txn.encode_state_as_update_v1(&before)
}

fn shared_paragraphs() -> YrsDocumentEngine {
    let mut local = engine(InitializationMode::LocalEmpty);
    let content = SHARED_PARAGRAPHS.map(|text| {
        serde_json::json!({"type": "paragraph", "content": [{"type": "text", "text": text}]})
    });
    local
        .import_json(
            &serde_json::json!({"type": "doc", "content": content}).to_string(),
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    local
}

fn block_texts(engine: &YrsDocumentEngine) -> Vec<String> {
    let root = engine.document().unwrap().root();
    (0..root.child_count())
        .map(|index| root.child(index).unwrap().text_content())
        .collect()
}

fn insert_text_block(
    txn: &mut yrs::TransactionMut,
    parent: &impl XmlFragment,
    index: u32,
    node_type: &str,
    text: &str,
) -> yrs::XmlElementRef {
    let block = parent.insert(txn, index, yrs::XmlElementPrelim::empty(node_type));
    block.insert(txn, 0, yrs::XmlTextPrelim::new(text));
    block
}

fn text_of_block(
    txn: &yrs::TransactionMut,
    fragment: &yrs::XmlFragmentRef,
    index: u32,
) -> yrs::XmlTextRef {
    let Some(yrs::XmlOut::Element(block)) = fragment.get(txn, index) else {
        panic!("block {index} must be an element");
    };
    let Some(yrs::XmlOut::Text(text)) = block.get(txn, 0) else {
        panic!("block {index} must start with text");
    };
    text
}

fn replace_block(
    txn: &mut yrs::TransactionMut,
    fragment: &yrs::XmlFragmentRef,
    index: u32,
    text: &str,
) {
    fragment.remove_range(txn, index, 1);
    insert_text_block(txn, fragment, index, "paragraph", text);
}

#[test]
fn typing_and_undo_stay_beside_the_caret_after_a_collaborator_change() {
    for case in [
        CollaboratorChange {
            name: "caret inside a block replaced by a shorter one",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| replace_block(txn, fragment, 1, "Bot"),
            typed: &["First", "Bot!", "Third"],
        },
        CollaboratorChange {
            name: "caret inside a block replaced by a longer one",
            caret: 2,
            change: |txn, fragment| replace_block(txn, fragment, 0, "A much longer block"),
            typed: &["A much longer block!", "Second paragraph", "Third"],
        },
        CollaboratorChange {
            name: "caret after a replaced block",
            caret: CARET_AFTER_TH,
            change: |txn, fragment| replace_block(txn, fragment, 0, "Bot"),
            typed: &["Bot", "Second paragraph", "Th!ird"],
        },
        CollaboratorChange {
            name: "caret inside a removed middle block",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| fragment.remove_range(txn, 1, 1),
            typed: &["First", "!Third"],
        },
        CollaboratorChange {
            name: "caret inside a removed last block",
            caret: CARET_AFTER_TH,
            change: |txn, fragment| fragment.remove_range(txn, 2, 1),
            typed: &["First", "Second paragraph!"],
        },
        CollaboratorChange {
            name: "caret inside a block turned into a heading",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| {
                fragment.remove_range(txn, 1, 1);
                let heading = insert_text_block(txn, fragment, 1, "heading", SHARED_PARAGRAPHS[1]);
                heading.insert_attribute(txn, "level", yrs::Any::from(2.0));
            },
            typed: &["First", "Second paragraph!", "Third"],
        },
        CollaboratorChange {
            name: "caret inside a block wrapped in a quote",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| {
                fragment.remove_range(txn, 1, 1);
                let quote = fragment.insert(txn, 1, yrs::XmlElementPrelim::empty("blockquote"));
                insert_text_block(txn, &quote, 0, "paragraph", SHARED_PARAGRAPHS[1]);
            },
            typed: &["First", "Second paragraph!", "Third"],
        },
        CollaboratorChange {
            name: "caret stays at the split when its text moves to a new block",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| {
                let text = text_of_block(txn, fragment, 1);
                text.remove_range(txn, 6, 10);
                insert_text_block(txn, fragment, 2, "paragraph", " paragraph");
            },
            typed: &["First", "Second!", " paragraph", "Third"],
        },
        CollaboratorChange {
            name: "caret in the text a join moves to the previous block",
            caret: CARET_AFTER_TH,
            change: |txn, fragment| {
                fragment.remove_range(txn, 2, 1);
                let text = text_of_block(txn, fragment, 1);
                text.insert(txn, 16, "Third");
            },
            typed: &["First", "Second paragraphTh!ird"],
        },
        CollaboratorChange {
            name: "caret after a block inserted above it",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| {
                insert_text_block(txn, fragment, 0, "paragraph", "New");
            },
            typed: &["New", "First", "Second par!agraph", "Third"],
        },
        CollaboratorChange {
            name: "caret after text typed earlier in its block",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| text_of_block(txn, fragment, 1).insert(txn, 0, "The "),
            typed: &["First", "The Second par!agraph", "Third"],
        },
        CollaboratorChange {
            name: "caret inside text that becomes a Tiptap link",
            caret: CARET_AFTER_SECOND_PAR,
            change: |txn, fragment| {
                let text = text_of_block(txn, fragment, 1);
                text.format(txn, 0, 16, link_mark(LINK_ATTRIBUTES.len()));
            },
            typed: &["First", "Second par!agraph", "Third"],
        },
    ] {
        let mut local = shared_paragraphs();
        select_text(&mut local, 230, case.caret, case.caret);
        let update = change_remotely(&local, case.change);
        local.apply_remote_update_v1(231, &update).unwrap();
        let selection = local.resolved_selection().cloned();
        let changed = local.document_json();
        local
            .apply_command(232, TypedCommand::InsertText { text: "!".into() })
            .unwrap()
            .unwrap();
        assert_eq!(
            block_texts(&local),
            case.typed,
            "{}: typed at {selection:?}",
            case.name,
        );
        let typed = local.document_json();
        let undone = local.undo(233);
        assert!(
            matches!(undone, Ok(Some(_))),
            "{}: undo failed: {undone:?}",
            case.name,
        );
        assert_eq!(
            local.document_json(),
            changed,
            "{}: undo must remove only the local text",
            case.name,
        );
        let redone = local.redo(234);
        assert!(
            matches!(redone, Ok(Some(_))),
            "{}: redo failed: {redone:?}",
            case.name,
        );
        assert_eq!(
            local.document_json(),
            typed,
            "{}: redo must restore the local text",
            case.name,
        );
    }
}
