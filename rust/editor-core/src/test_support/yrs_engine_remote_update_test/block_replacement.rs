const REPLACED_PARAGRAPHS: [&str; 3] = ["First", "Second paragraph", "Third"];

struct BlockReplacement {
    name: &'static str,
    caret: u32,
    replaced_block: u32,
    replacement: Option<&'static str>,
    typed: &'static [&'static str],
}

fn replace_block_remotely(
    local: &YrsDocumentEngine,
    block: u32,
    replacement: Option<&str>,
) -> Vec<u8> {
    let peer = yrs::Doc::new();
    let mut txn = peer.transact_mut();
    txn.apply_update(yrs::Update::decode_v1(&local.encoded_state().unwrap()).unwrap())
        .unwrap();
    let before = txn.state_vector();
    let fragment = txn.get_or_insert_xml_fragment("prosemirror");
    fragment.remove_range(&mut txn, block, 1);
    if let Some(text) = replacement {
        let paragraph = fragment.insert(&mut txn, block, yrs::XmlElementPrelim::empty("paragraph"));
        paragraph.insert(&mut txn, 0, yrs::XmlTextPrelim::new(text));
    }
    txn.encode_state_as_update_v1(&before)
}

fn block_texts(engine: &YrsDocumentEngine) -> Vec<String> {
    let root = engine.document().unwrap().root();
    (0..root.child_count())
        .map(|index| root.child(index).unwrap().text_content())
        .collect()
}

#[test]
fn typing_after_a_remote_block_replacement_stays_at_the_replacement() {
    for case in [
        BlockReplacement {
            name: "caret inside a block replaced by a shorter one",
            caret: 16,
            replaced_block: 1,
            replacement: Some("Bot"),
            typed: &["First", "Bot!", "Third"],
        },
        BlockReplacement {
            name: "caret inside a block replaced by a longer one",
            caret: 2,
            replaced_block: 0,
            replacement: Some("A much longer block"),
            typed: &["A much longer block!", "Second paragraph", "Third"],
        },
        BlockReplacement {
            name: "caret inside a removed middle block",
            caret: 16,
            replaced_block: 1,
            replacement: None,
            typed: &["First", "!Third"],
        },
        BlockReplacement {
            name: "caret inside a removed last block",
            caret: 25,
            replaced_block: 2,
            replacement: None,
            typed: &["First", "Second paragraph!"],
        },
        BlockReplacement {
            name: "caret after the replaced block",
            caret: 25,
            replaced_block: 0,
            replacement: Some("Bot"),
            typed: &["Bot", "Second paragraph", "Th!ird"],
        },
    ] {
        let mut local = engine(InitializationMode::LocalEmpty);
        let content = REPLACED_PARAGRAPHS.map(|text| {
            serde_json::json!({"type": "paragraph", "content": [{"type": "text", "text": text}]})
        });
        local
            .import_json(
                &serde_json::json!({"type": "doc", "content": content}).to_string(),
                TransactionOrigin::DocumentImport,
            )
            .unwrap();
        select_text(&mut local, 230, case.caret, case.caret);
        let update = replace_block_remotely(&local, case.replaced_block, case.replacement);
        local.apply_remote_update_v1(231, &update).unwrap();
        let selection = local.resolved_selection().cloned();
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
    }
}
