use super::*;
use crate::document_api::DocumentApiFacade;
use crate::session::{EditorInitialization, InitialContent};

fn configured(document: Value, rules: Value, schema: crate::schema::Schema) -> EditorSession {
    let config = EditorSessionConfig {
        initialization: EditorInitialization::Local {
            initial_content: InitialContent::Json(document.to_string()),
        },
        input_rules: Some(serde_json::from_value(rules).unwrap()),
        ..EditorSessionConfig::local_for_test()
    };
    let mut session = DocumentApiFacade::admit(config, schema).unwrap();
    session.attach_collaboration_runtime();
    session
}

fn markdown(document: Value) -> EditorSession {
    configured(
        document,
        json!({"preset":"markdown"}),
        tiptap_table_schema(),
    )
}

fn caret(session: &EditorSession) -> u32 {
    let Some(ResolvedSelection::Text { anchor, head }) = session.engine.resolved_selection() else {
        panic!("input must leave a text caret")
    };
    assert_eq!(anchor, head);
    head.scalar
}

fn insert(text: &str) -> Value {
    json!({"type":"insertText","text":text})
}

fn convert(session: &mut EditorSession, offset: u32, text: &str) {
    let before = session_audit(session);
    let outcome = submit(
        session,
        FIRST_PLANNING_REQUEST,
        (offset, offset),
        insert(text),
    );
    assert_eq!(
        outcome["inputRuleApplied"],
        true,
        "expected {text:?} to convert at {offset}: {outcome}, {:?}",
        session.engine.document_json()
    );
    let after = session_audit(session);
    assert_eq!(after.document_revision, before.document_revision + 1);
    assert_eq!(
        after.outbox_pending_updates,
        before.outbox_pending_updates + 1
    );
    let replay = submit(
        session,
        FIRST_PLANNING_REQUEST,
        (offset, offset),
        insert(text),
    );
    assert_eq!(outcome, replay);
    assert_eq!(after, session_audit(session));
}

fn undo_rule(session: &mut EditorSession, request: u64) {
    let offset = caret(session);
    applied(
        session,
        request,
        (offset, offset),
        json!({"type":"undoInputRule"}),
    );
}

#[test]
fn heading_preserves_suffix_and_has_distinct_undo_and_backspace_semantics() {
    let original = doc(json!([paragraph(json!([text("##rest")]))]));
    let mut session = markdown(original.clone());
    convert(&mut session, 2, " ");
    let heading = doc(json!([{"type":"heading","attrs":{"level":2},"content":[text("rest")]}]));
    assert_eq!(session.engine.document_json().unwrap(), heading);
    assert_eq!(caret(&session), 0);
    session
        .engine
        .undo(FIRST_PLANNING_REQUEST + 1)
        .unwrap()
        .unwrap();
    assert_eq!(session.engine.document_json().unwrap(), original);
    session
        .engine
        .redo(FIRST_PLANNING_REQUEST + 2)
        .unwrap()
        .unwrap();
    assert_eq!(session.engine.document_json().unwrap(), heading);
    assert_no_undo(&mut session, FIRST_PLANNING_REQUEST + 3);

    let mut session = markdown(original);
    convert(&mut session, 2, " ");
    applied(
        &mut session,
        FIRST_PLANNING_REQUEST + 1,
        (0, 0),
        json!({"type":"setSelection"}),
    );
    undo_rule(&mut session, FIRST_PLANNING_REQUEST + 2);
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([text("## rest")]))]))
    );
    assert_eq!(caret(&session), 3);
}

fn assert_no_undo(session: &mut EditorSession, request: u64) {
    let offset = caret(session);
    let before = session_audit(session);
    let outcome = submit(
        session,
        request,
        (offset, offset),
        json!({"type":"undoInputRule"}),
    );
    assert_eq!(outcome["type"], NOT_APPLICABLE);
    assert_eq!(before, session_audit(session));
}

#[test]
fn preset_lists_resolve_schema_and_undo_the_literal_marker() {
    for (syntax, list, item, checked) in [
        ("- ", "bulletList", "listItem", None),
        ("+ ", "bulletList", "listItem", None),
        ("* ", "bulletList", "listItem", None),
        ("7. ", "orderedList", "listItem", None),
        ("[x] ", "taskList", "taskItem", Some(true)),
        ("[X] ", "taskList", "taskItem", Some(true)),
        ("[ ] ", "taskList", "taskItem", Some(false)),
    ] {
        let mut session = markdown(doc(json!([empty_paragraph()])));
        convert(&mut session, 0, syntax);
        let output = session.engine.document_json().unwrap();
        let block = &output["content"][0];
        assert_eq!(block["type"], list, "{syntax:?}: {output}");
        assert_eq!(block["content"][0]["type"], item);
        if let Some(value) = checked {
            let node = session.engine.document().unwrap().node_at(&[0, 0]).unwrap();
            assert_eq!(
                crate::render::task_list_marker_metadata(list, node).1,
                Some(value),
                "{syntax:?}: {output}"
            );
        }
        if list == "orderedList" {
            assert_eq!(block["attrs"]["start"], 7);
        }
        undo_rule(&mut session, FIRST_PLANNING_REQUEST + 1);
        assert_eq!(
            session.engine.document_json().unwrap(),
            doc(json!([paragraph(json!([text(syntax)]))]))
        );
    }
}

#[test]
fn return_after_a_checked_markdown_task_starts_an_unchecked_task() {
    let mut session = markdown(doc(json!([empty_paragraph()])));
    convert(&mut session, 0, "[x] ");
    for (index, intent) in [insert("Done"), json!({"type":"splitBlock"}), insert("Next")]
        .into_iter()
        .enumerate()
    {
        let offset = caret(&session);
        applied(
            &mut session,
            FIRST_PLANNING_REQUEST + 1 + index as u64,
            (offset, offset),
            intent,
        );
    }
    assert_eq!(
        crate::render::rendered_text(session.engine.document().unwrap(), session.engine.schema()),
        "☑ Done\n☐ Next"
    );
}

#[test]
fn inline_commit_replaces_selected_text_in_scalars_and_ends_bold_after_redo() {
    let mut session = markdown(doc(json!([paragraph(json!([text("Hi world today")]))])));
    let outcome = submit(
        &mut session,
        FIRST_PLANNING_REQUEST,
        (8, 3),
        json!({"type":"replaceSelectionText","text":"**😀a**"}),
    );
    assert_eq!(outcome["inputRuleApplied"], true);
    assert_eq!(caret(&session), 5);
    let Some(ResolvedSelection::Text { head, .. }) = session.engine.resolved_selection() else {
        unreachable!()
    };
    assert_eq!(head.utf16, 6);
    session
        .engine
        .undo(FIRST_PLANNING_REQUEST + 1)
        .unwrap()
        .unwrap();
    session
        .engine
        .redo(FIRST_PLANNING_REQUEST + 2)
        .unwrap()
        .unwrap();
    applied(
        &mut session,
        FIRST_PLANNING_REQUEST + 3,
        (5, 5),
        insert("!"),
    );
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([
            text("Hi "),
            marked("😀a", json!([{"type":"bold"}])),
            text("! today")
        ]))]))
    );
}

#[test]
fn final_delimiter_keeps_mixed_marks_and_restores_literal_with_native_backspace() {
    let mut session = markdown(doc(json!([paragraph(json!([
        text("**ab"),
        marked("😀", json!([{"type":"italic"}])),
        text("*")
    ]))])));
    convert(&mut session, 6, "*");
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([
            marked("ab", json!([{"type":"bold"}])),
            marked("😀", json!([{"type":"bold"},{"type":"italic"}]))
        ]))]))
    );
    assert_eq!(caret(&session), 3);
    applied(
        &mut session,
        FIRST_PLANNING_REQUEST + 1,
        (3, 3),
        json!({"type":"deleteBackward"}),
    );
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([
            text("**ab"),
            marked("😀", json!([{"type":"italic"}])),
            text("**")
        ]))]))
    );
    assert_eq!(caret(&session), 7);
}

#[test]
fn custom_rules_take_precedence_and_use_schema_specific_targets() {
    let rules = json!({"preset":"markdown","rules":[
        {"kind":"block","match":"^# ","action":{"type":"setHeading","level":4}},
        {"kind":"block","match":"^# ","action":{"type":"setHeading","level":2}},
        {"kind":"block","match":r"^([0-9]+)\) $","action":{"type":"wrapInList","listType":"ordered_list","start":{"capture":1,"as":"integer"}}},
        {"kind":"inline","open":"++","close":"++","action":{"type":"setMark","markType":"underline"}}
    ]});
    let fresh = || {
        configured(
            doc(json!([empty_paragraph()])),
            rules.clone(),
            crate::schema::presets::default_schema(),
        )
    };
    let mut session = fresh();
    convert(&mut session, 0, "# ");
    assert_eq!(
        session.engine.document_json().unwrap()["content"][0]["attrs"]["level"],
        4
    );
    let mut session = fresh();
    convert(&mut session, 0, "13) ");
    let document = session.engine.document_json().unwrap();
    assert_eq!(document["content"][0]["type"], "ordered_list");
    assert_eq!(document["content"][0]["attrs"]["start"], 13);
    let mut session = fresh();
    convert(&mut session, 0, "word ++hi++");
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([
            text("word "),
            marked("hi", json!([{"type":"underline"}]))
        ]))]))
    );
    let mut session = fresh();
    applied(&mut session, FIRST_PLANNING_REQUEST, (0, 0), insert("[X] "));
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([text("[X] ")]))]))
    );
}

#[test]
fn typing_each_character_and_committing_partial_delimiters_preserves_typing_marks() {
    for chunks in [
        vec!["*", "*", "a", "b", "*", "*"],
        vec!["*", "*ab**"],
        vec!["**a", "b**"],
        vec!["**ab**"],
    ] {
        let mut session = markdown(doc(json!([empty_paragraph()])));
        applied(
            &mut session,
            FIRST_PLANNING_REQUEST,
            (0, 0),
            mark_command(json!({"type":"toggleMark","markType":"italic"})),
        );
        for (index, chunk) in chunks.iter().enumerate() {
            let offset = caret(&session);
            let outcome = submit(
                &mut session,
                FIRST_PLANNING_REQUEST + index as u64 + 1,
                (offset, offset),
                insert(chunk),
            );
            assert_eq!(
                outcome["inputRuleApplied"] == true,
                index + 1 == chunks.len(),
                "{chunks:?} at {index}"
            );
        }
        assert_eq!(caret(&session), 2);
        applied(
            &mut session,
            FIRST_PLANNING_REQUEST + chunks.len() as u64 + 1,
            (2, 2),
            insert("!"),
        );
        assert_eq!(
            session.engine.document_json().unwrap(),
            doc(json!([paragraph(json!([
                marked("ab", json!([{"type":"bold"},{"type":"italic"}])),
                marked("!", json!([{"type":"italic"}]))
            ]))])),
            "{chunks:?}"
        );
    }
}

#[test]
fn ordered_join_only_continues_numbering_and_backspace_restores_both_blocks() {
    let previous = json!({"type":"orderedList","attrs":{"start":6},"content":[list_item(json!([paragraph(json!([text("first")]))]))]});
    for (number, joins) in [("7.", true), ("9.", false)] {
        let mut session = markdown(doc(json!([
            previous.clone(),
            paragraph(json!([text(number)]))
        ])));
        let offset = session.engine.position_map().unwrap().total_scalars();
        convert(&mut session, offset, " ");
        let document = session.engine.document_json().unwrap();
        assert_eq!(
            document["content"].as_array().unwrap().len(),
            if joins { 1 } else { 2 },
            "{document}"
        );
        assert_eq!(
            document["content"][0]["content"].as_array().unwrap().len(),
            if joins { 2 } else { 1 }
        );
        let next = caret(&session);
        assert_eq!(next, session.engine.position_map().unwrap().total_scalars());
        undo_rule(&mut session, FIRST_PLANNING_REQUEST + 1);
        assert_eq!(
            session.engine.document_json().unwrap(),
            doc(json!([
                previous.clone(),
                paragraph(json!([text(&format!("{number} "))]))
            ]))
        );
    }
}

#[test]
fn task_list_inside_an_item_preserves_the_required_leading_paragraph() {
    let first = paragraph(json!([text("first")]));
    let mut session = markdown(doc(json!([bullet_list(json!([list_item(json!([
        first.clone(),
        empty_paragraph()
    ]))]))])));
    let offset = session.engine.position_map().unwrap().total_scalars();
    convert(&mut session, offset, "[X] ");
    let document = session.engine.document_json().unwrap();
    let children = &document["content"][0]["content"][0]["content"];
    assert_eq!(children[0], first);
    assert_eq!(children[1]["type"], "taskList");
    assert_eq!(children[1]["content"][0]["attrs"]["checked"], true);

    let mut session = markdown(doc(json!([bullet_list(json!([list_item(json!([
        empty_paragraph()
    ]))]))])));
    let offset = session.engine.position_map().unwrap().total_scalars();
    applied(
        &mut session,
        FIRST_PLANNING_REQUEST,
        (offset, offset),
        insert("- "),
    );
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([bullet_list(json!([list_item(json!([
            paragraph(json!([text("- ")]))
        ]))]))]))
    );
}

#[test]
fn disabled_or_ineligible_inputs_are_literal() {
    let empty = doc(json!([empty_paragraph()]));
    let mut disabled = planning_session(empty.clone());
    applied(&mut disabled, FIRST_PLANNING_REQUEST, (0, 0), insert("# "));
    assert_eq!(
        disabled.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([text("# ")]))]))
    );
    for literal in [
        r"\**no**",
        r"**no\**",
        "****",
        "** **",
        "####### ",
        "123456789012. ",
        "prefix ## ",
    ] {
        let mut session = markdown(empty.clone());
        applied(
            &mut session,
            FIRST_PLANNING_REQUEST,
            (0, 0),
            insert(literal),
        );
        assert_eq!(
            session.engine.document_json().unwrap(),
            doc(json!([paragraph(json!([text(literal)]))])),
            "{literal:?}"
        );
    }
    for block in [
        json!({"type":"codeBlock","content":[text("**code*")]}),
        paragraph(json!([marked("**code*", json!([{"type":"code"}]))])),
        paragraph(json!([text("**a"),{"type":"hardBreak"},text("b*")])),
        paragraph(json!([
            text("**a"),
            marked("code", json!([{"type":"code"}])),
            text("b*")
        ])),
        paragraph(json!([text(&format!("**{}*", "a".repeat(600)))])),
    ] {
        let mut session = markdown(doc(json!([block.clone()])));
        let before = session.engine.document().unwrap().root().text_content();
        let offset = session.engine.position_map().unwrap().total_scalars();
        let outcome = submit(
            &mut session,
            FIRST_PLANNING_REQUEST,
            (offset, offset),
            insert("*"),
        );
        assert_ne!(outcome["inputRuleApplied"], true, "{block}");
        assert_eq!(
            session.engine.document().unwrap().root().text_content(),
            before + "*"
        );
    }
}

#[test]
fn filters_precede_rules_and_paste_commands_and_imperative_input_stay_literal() {
    let mut session = collaborative_session_with_filter(Some("[^!]"));
    session.policy.input_rules = serde_json::from_value::<crate::input_rules::InputRulesConfig>(
        json!({"preset":"markdown"}),
    )
    .unwrap()
    .compile(session.engine.schema())
    .unwrap();
    convert(&mut session, 0, "#! ");
    undo_rule(&mut session, FIRST_PLANNING_REQUEST + 1);
    assert_eq!(
        session.engine.document().unwrap().root().text_content(),
        "# abcd"
    );
    for intent in [
        mark_command(insert("**abc**")),
        mark_command(json!({"type":"paste","text":"**abc**"})),
    ] {
        let mut session = markdown(doc(json!([empty_paragraph()])));
        applied(&mut session, FIRST_PLANNING_REQUEST, (0, 0), intent);
        assert_eq!(
            session.engine.document_json().unwrap(),
            doc(json!([paragraph(json!([text("**abc**")]))]))
        );
    }
    let mut session = markdown(doc(json!([empty_paragraph()])));
    let request = json!({"version":1,"requestId":FIRST_PLANNING_REQUEST.to_string(),"baseDocumentRevision":session.engine.revision().to_string(),"text":"**abc**"});
    NativeTransactionBridge::new(&mut session)
        .submit_input(&request.to_string())
        .unwrap();
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([text("**abc**")]))]))
    );
}

#[test]
fn selection_changes_owner_release_and_remote_edits_invalidate_backspace() {
    for invalidate in ["selection", "unbind", "reset", "peer"] {
        let mut session = markdown(doc(json!([empty_paragraph()])));
        convert(&mut session, 0, "**hi**");
        match invalidate {
            "selection" => {
                applied(
                    &mut session,
                    FIRST_PLANNING_REQUEST + 1,
                    (1, 1),
                    json!({"type":"setSelection"}),
                );
                applied(
                    &mut session,
                    FIRST_PLANNING_REQUEST + 2,
                    (2, 2),
                    json!({"type":"setSelection"}),
                );
            }
            "unbind" => session.release_native_binding(PLANNING_OWNER),
            "reset" => {
                let same_json = session.engine.document_json_string().unwrap();
                session
                    .replace_document_json(
                        FIRST_PLANNING_REQUEST + 1,
                        &same_json,
                        ReplacementHistory::ResetAndClear,
                    )
                    .unwrap();
            }
            _ => apply_remote_peer_edit(&mut session, |replica| {
                assert_eq!(
                    replica.document_json().unwrap(),
                    doc(json!([paragraph(json!([marked(
                        "hi",
                        json!([{"type":"bold"}])
                    )]))]))
                );
                remote_command_at(
                    replica,
                    0,
                    0,
                    TypedCommand::InsertText {
                        text: "peer".into(),
                    },
                );
            }),
        }
        assert_no_undo(&mut session, FIRST_PLANNING_REQUEST + 3);
    }
}

#[test]
fn exhausted_outbox_rejects_the_entire_shortcut_without_consuming_the_request() {
    let mut session = markdown(doc(json!([paragraph(json!([text("##")]))])));
    session
        .engine_and_outbox()
        .1
        .unwrap()
        .set_ceilings_for_test(0, usize::MAX);
    let request = native_intent_request(
        &mut session,
        PLANNING_OWNER,
        FIRST_PLANNING_REQUEST,
        json!({"type":"insertText","anchor":2,"head":2,"text":" "}),
    );
    let before = session_audit(&session);
    let error = NativeTransactionBridge::new(&mut session)
        .submit_native_intent(&request)
        .unwrap_err();
    assert_eq!(error.code, "OPERATION_LIMIT_EXCEEDED");
    let after = session_audit(&session);
    assert_eq!(before.document_json, after.document_json);
    assert_eq!(before.encoded_state, after.encoded_state);
    assert_eq!(before.state_revision, after.state_revision);
    assert_eq!(before.outbox_pending_updates, after.outbox_pending_updates);
    assert_eq!(after.outbox_reserved_messages, 0);
    session
        .engine_and_outbox()
        .1
        .unwrap()
        .set_ceilings_for_test(1, usize::MAX);
    convert(&mut session, 2, " ");
}

#[test]
fn local_uniform_shortcuts_and_non_matches_stay_on_the_textblock_path() {
    use crate::yrs_engine::observability::{
        reset_full_pass_counts_for_test, take_full_pass_counts_for_test,
    };
    const BLOCKS: usize = 1000;
    let mut paragraphs = vec![paragraph(json!([text("untouched")])); BLOCKS];
    paragraphs[0] = paragraph(json!([text("**😀a*")]));
    let document = doc(json!(paragraphs));
    for (enabled, key, formatted) in [(false, "*", false), (true, " ", false), (true, "*", true)] {
        let mut session = default_schema_session(&document.to_string());
        if enabled {
            session.policy.input_rules = serde_json::from_value::<
                crate::input_rules::InputRulesConfig,
            >(json!({"preset":"markdown"}))
            .unwrap()
            .compile(session.engine.schema())
            .unwrap();
        }
        let request = native_intent_request(
            &mut session,
            PLANNING_OWNER,
            FIRST_PLANNING_REQUEST,
            json!({
                "type":"insertText","anchor":5,"head":5,"text":key
            }),
        );
        reset_full_pass_counts_for_test();
        let result = NativeTransactionBridge::new(&mut session)
            .submit_native_intent(&request)
            .unwrap();
        let passes = take_full_pass_counts_for_test();
        let outcome: Value = serde_json::from_str(&result).unwrap();
        assert_eq!(outcome["inputRuleApplied"] == true, formatted, "{outcome}");
        assert_eq!(
            passes.planner_simulations, 0,
            "enabled={enabled}, key={key:?}: {passes:?}"
        );
        assert_eq!(
            passes.canonical_serializations, 0,
            "enabled={enabled}, key={key:?}: {passes:?}"
        );
        assert_eq!(
            passes.canonical_mark_tree_scans, 0,
            "enabled={enabled}, key={key:?}: {passes:?}"
        );
        let expected = if formatted {
            marked("😀a", json!([{"type":"bold"}]))
        } else {
            text(&format!("**😀a*{key}"))
        };
        assert_eq!(
            session.engine.document_json().unwrap()["content"][0],
            paragraph(json!([expected]))
        );
        if formatted {
            assert_eq!(caret(&session), 2);
            applied(
                &mut session,
                FIRST_PLANNING_REQUEST + 1,
                (2, 2),
                insert("!"),
            );
            assert_eq!(
                session.engine.document_json().unwrap()["content"][0],
                paragraph(json!([expected, text("!")]))
            );
        }
    }
}

#[test]
fn max_length_is_checked_on_the_result_and_also_on_backspace_reversal() {
    let config = EditorSessionConfig {
        max_length: Some(2),
        input_rules: Some(serde_json::from_value(json!({"preset":"markdown"})).unwrap()),
        ..EditorSessionConfig::local_for_test()
    };
    let mut session = DocumentApiFacade::admit(config, tiptap_schema()).unwrap();
    session.attach_collaboration_runtime();
    convert(&mut session, 0, "**hi**");
    let before = session_audit(&session);
    let request = native_intent_request(
        &mut session,
        PLANNING_OWNER,
        FIRST_PLANNING_REQUEST + 1,
        json!({
            "type":"undoInputRule","anchor":2,"head":2
        }),
    );
    let error = NativeTransactionBridge::new(&mut session)
        .submit_native_intent(&request)
        .unwrap_err();
    assert_eq!(error.code, "DOCUMENT_LIMIT_EXCEEDED", "{error:?}");
    assert_eq!(error.details, Some(json!({"field":"maxLength"})));
    assert_eq!(error.limit, Some(2));
    assert_eq!(error.actual, Some(6));
    assert_eq!(session_audit(&session), before);
}

#[test]
fn match_and_reversal_inside_a_table_do_not_change_the_other_cell() {
    let mut session = configured(
        serde_json::from_str(TWO_CELL_TABLE_DOCUMENT).unwrap(),
        json!({"preset":"markdown"}),
        prosemirror_table_schema(),
    );
    let offset = cell_text_scalar(&session, 0);
    convert(&mut session, offset, "**hi**");
    assert_eq!(caret(&session), offset + 2);
    let output = session.engine.document_json().unwrap();
    let row = &output["content"][0]["content"][0]["content"];
    assert_eq!(
        row[0]["content"][0],
        paragraph(json!([
            marked("hi", json!([{"type":"bold"}])),
            text("First")
        ]))
    );
    assert_eq!(row[1]["content"][0], paragraph(json!([text("Second")])));
    undo_rule(&mut session, FIRST_PLANNING_REQUEST + 1);
    assert_eq!(table_row_texts(&session, 0), ["**hi**First", "Second"]);
}

#[test]
fn remote_edits_in_a_pending_expression_are_resolved_before_the_final_key() {
    let mut session = markdown(doc(json!([paragraph(json!([text("**a*")]))])));
    let request = native_intent_request(
        &mut session,
        PLANNING_OWNER,
        FIRST_PLANNING_REQUEST,
        json!({"type":"insertText","anchor":4,"head":4,"text":"*"}),
    );
    let mut peer = table_engine(
        session.engine.schema().clone(),
        InitializationMode::AwaitRemote,
    );
    peer.apply_remote_update_v1(REMOTE_REQUEST_ID, &session.engine.encoded_state().unwrap())
        .unwrap();
    remote_command_at(
        &mut peer,
        3,
        3,
        TypedCommand::InsertText {
            text: "😀".into()
        },
    );
    session
        .engine
        .apply_remote_update_v1(REMOTE_DELIVERY_REQUEST_ID, &peer.encoded_state().unwrap())
        .unwrap();
    let result = NativeTransactionBridge::new(&mut session)
        .submit_native_intent(&request)
        .unwrap();
    let outcome: Value = serde_json::from_str(&result).unwrap();
    assert_eq!(outcome["inputRuleApplied"], true, "{outcome}");
    let expected = doc(json!([paragraph(json!([marked(
        "a😀",
        json!([{"type":"bold"}])
    )]))]));
    assert_eq!(session.engine.document_json().unwrap(), expected);
    peer.apply_remote_update_v1(
        FIRST_PLANNING_REQUEST + 1,
        &session.engine.encoded_state().unwrap(),
    )
    .unwrap();
    assert_eq!(peer.document_json().unwrap(), expected);
    assert_eq!(caret(&session), 2);
}

#[test]
fn rules_only_accepts_a_custom_checkbox_and_leaves_preset_syntax_alone() {
    let rules = json!({"rules":[
        {"kind":"block","match":r"^\(([Xx ])\) $","action":{"type":"wrapInList","listType":"taskList","checked":{"capture":1,"as":"checkbox"}}},
        {"kind":"block","match":r"^h([1-6]) $","action":{"type":"setHeading","level":{"capture":1,"as":"integer"}}}
    ]});
    let fresh = || {
        configured(
            doc(json!([empty_paragraph()])),
            rules.clone(),
            tiptap_schema(),
        )
    };
    let mut session = fresh();
    convert(&mut session, 0, "(X) ");
    assert_eq!(
        session.engine.document_json().unwrap()["content"][0]["content"][0]["attrs"]["checked"],
        true
    );
    let mut session = fresh();
    convert(&mut session, 0, "h5 ");
    assert_eq!(
        session.engine.document_json().unwrap()["content"][0]["attrs"]["level"],
        5
    );
    let mut session = fresh();
    applied(&mut session, FIRST_PLANNING_REQUEST, (0, 0), insert("# "));
    assert_eq!(
        session.engine.document_json().unwrap(),
        doc(json!([paragraph(json!([text("# ")]))]))
    );
}
