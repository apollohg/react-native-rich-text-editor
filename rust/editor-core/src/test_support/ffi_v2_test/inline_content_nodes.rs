use crate::test_support::inline_node_schema::{
    inline_node_edge_scalars, inline_tag_schema_json, scalar_len, tag_doc_json, INLINE_TAG_NODE,
    TAG_DOC_NODE_POSITION, TAG_DOC_NODE_TEXT, TAG_DOC_TAG_ID, TAG_DOC_TEXT_AFTER_NODE,
    TAG_DOC_TEXT_BEFORE_NODE, TAG_ID_ATTR,
};
use crate::test_support::prose_corpus::{
    ProseCorpus, ProseSize, LARGE_PROSE, MEDIUM_PROSE, PROSE_CORPUS_SIZES, PROSE_TITLE_PREFIX,
    SMALL_PROSE, VERY_LARGE_PROSE,
};
use sha2::{Digest, Sha256};

const PINNED_RENDER_SHA256: [(ProseSize, &str); 4] = [
    (
        SMALL_PROSE,
        "5c684c5bae4473400307ead48498ac92409ea2143d99d86d877ac2777d14af26",
    ),
    (
        MEDIUM_PROSE,
        "ac3e8fc58f14c95e015747ba757e050623a82040554d768bd10502294a48a531",
    ),
    (
        LARGE_PROSE,
        "cb23b8a3d354e23b4adefd4bbcfaf06c2e67f759bc79f3ade96fe752dccd5e13",
    ),
    (
        VERY_LARGE_PROSE,
        "d4255e7ebf1ff72b4e385ff964bab50a6a0640cb4d8bbcc226c3ba4e62b3df9f",
    ),
];

fn prose_corpus_render_blocks(size: ProseSize, schema: Value) -> String {
    let id = create_handle(json!({
        "schema": schema,
        "initialization": {
            "type": "localJson",
            "json": ProseCorpus::new(PROSE_TITLE_PREFIX, size).document_json(),
        }
    }));
    let render_blocks = render_of(&id)["renderBlocks"].take();
    destroy_handle(&id);
    assert!(
        render_blocks
            .as_array()
            .is_some_and(|blocks| !blocks.is_empty()),
        "render update carries renderBlocks for prose corpus {}",
        size.0
    );
    render_blocks.to_string()
}

fn render_blocks_sha256(size: ProseSize) -> String {
    format!(
        "{:x}",
        Sha256::digest(prose_corpus_render_blocks(size, tiptap_schema_json()).as_bytes())
    )
}

#[test]
fn render_output_for_the_prose_corpus_is_pinned() {
    assert_eq!(PINNED_RENDER_SHA256.len(), PROSE_CORPUS_SIZES.len());
    for size in PROSE_CORPUS_SIZES {
        let (_, pinned) = PINNED_RENDER_SHA256
            .iter()
            .find(|(pinned_size, _)| *pinned_size == size)
            .unwrap_or_else(|| panic!("no pinned digest for {size:?}"));
        assert_eq!(
            render_blocks_sha256(size),
            *pinned,
            "renderBlocks digest changed for prose corpus {}",
            size.0
        );
    }
}

#[test]
fn declaring_an_inline_node_does_not_change_other_render_output() {
    for size in PROSE_CORPUS_SIZES {
        assert_eq!(
            prose_corpus_render_blocks(size, inline_tag_schema_json()),
            prose_corpus_render_blocks(size, tiptap_schema_json()),
            "renderBlocks for prose corpus {} differ once the schema declares an inline node",
            size.0
        );
    }
}

fn inline_tag_config(document: Value) -> Value {
    json!({
        "schema": inline_tag_schema_json(),
        "initialization": { "type": "localJson", "json": document },
    })
}

const TAG_DOC_AFTER_NODE_POSITION: u32 = 7;
const TAG_DOC_NODE_START_SCALAR: u32 = 2;

fn tag_doc_node_end_scalar() -> u32 {
    tag_doc_node_text_start_scalar() + scalar_len(TAG_DOC_NODE_TEXT) + inline_node_edge_scalars()
}

const COLLAPSED_SELECTION_AFFINITY: &str = "after";
const FALLBACK_SELECTION_AFFINITY: &str = "before";
const UNREPRESENTABLE_AFFINITY_CODE: &str = "POSITION_INVALID";

fn select_scalars_as_the_native_adapters_do(
    id: &str,
    request_id: u64,
    anchor: u32,
    head: u32,
) -> Value {
    let submit = |affinity: &str| {
        v2::editor_v2_set_selection(
            id.to_string(),
            selection_envelope_with_affinity(request_id, revision_of(id), anchor, head, affinity),
        )
    };
    let collapsed = anchor == head;
    let mut result = submit(if collapsed {
        COLLAPSED_SELECTION_AFFINITY
    } else {
        FALLBACK_SELECTION_AFFINITY
    });
    if collapsed
        && result
            .error
            .as_ref()
            .is_some_and(|error| error.code == UNREPRESENTABLE_AFFINITY_CODE)
    {
        result = submit(FALLBACK_SELECTION_AFFINITY);
    }
    let outcome = ok_json(&result);
    assert_eq!(outcome["type"], "transaction", "{outcome:?}");
    render_of(id)["selection"].take()
}

fn doc_to_scalar_of(id: &str, doc_pos: u32) -> u32 {
    let scalar = ok_json(&v2_render::editor_v2_doc_to_scalar(id.to_string(), doc_pos))["scalar"]
        .as_u64()
        .expect("docToScalar returns a scalar offset");
    u32::try_from(scalar).expect("scalar offset fits u32")
}

#[test]
fn native_caret_inside_a_node_moves_to_the_nearer_side() {
    let id = create_handle(inline_tag_config(tag_doc_json()));
    let node_end = tag_doc_node_end_scalar();
    let caret = tag_doc_node_text_start_scalar() + ONE_CHARACTER;
    let mut sides = std::collections::BTreeSet::new();
    for (request_id, scalar) in std::iter::once(caret)
        .chain(TAG_DOC_NODE_START_SCALAR + ONE_CHARACTER..node_end)
        .enumerate()
    {
        let (position, position_scalar) = if scalar - TAG_DOC_NODE_START_SCALAR >= node_end - scalar
        {
            (TAG_DOC_AFTER_NODE_POSITION, node_end)
        } else {
            (TAG_DOC_NODE_POSITION, TAG_DOC_NODE_START_SCALAR)
        };
        let selection =
            select_scalars_as_the_native_adapters_do(&id, request_id as u64 + 1, scalar, scalar);
        assert_eq!(
            selection,
            json!({
                "type": "text",
                "anchor": position,
                "head": position,
                "anchorScalar": position_scalar,
                "headScalar": position_scalar,
            }),
            "caret at scalar {scalar}"
        );
        sides.insert(position);
    }
    assert_eq!(
        sides.into_iter().collect::<Vec<_>>(),
        [TAG_DOC_NODE_POSITION, TAG_DOC_AFTER_NODE_POSITION],
        "carets inside the node must reach both of its sides"
    );
    destroy_handle(&id);
}

#[test]
fn native_range_ending_inside_a_node_covers_the_whole_node() {
    let id = create_handle(inline_tag_config(tag_doc_json()));
    let inside = tag_doc_node_text_start_scalar() + ONE_CHARACTER;
    let node_end = tag_doc_node_end_scalar();
    assert_eq!(
        select_scalars_as_the_native_adapters_do(&id, 1, inside, TAG_DOC_CONTENT_START_SCALAR),
        json!({
            "type": "text",
            "anchor": TAG_DOC_AFTER_NODE_POSITION,
            "head": TAG_DOC_CONTENT_START,
            "anchorScalar": node_end,
            "headScalar": TAG_DOC_CONTENT_START_SCALAR,
        }),
        "a backward range starting inside the node"
    );
    assert_eq!(
        select_scalars_as_the_native_adapters_do(&id, 2, TAG_DOC_CONTENT_START_SCALAR, inside),
        json!({
            "type": "text",
            "anchor": TAG_DOC_CONTENT_START,
            "head": TAG_DOC_AFTER_NODE_POSITION,
            "anchorScalar": TAG_DOC_CONTENT_START_SCALAR,
            "headScalar": node_end,
        }),
        "a forward range ending inside the node"
    );
    let outcome = ok_json(&v2::editor_v2_apply_command(
        id.clone(),
        command_envelope(3, revision_of(&id), json!({ "type": "deleteBackward" })),
    ));
    assert_eq!(outcome["type"], "transaction", "{outcome:?}");
    assert_eq!(
        document_json_of(&id)["content"],
        json!([{ "type": "paragraph", "content": [{ "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE }] }]),
    );
    destroy_handle(&id);
}

#[test]
fn document_position_selection_inside_a_node_moves_out() {
    let id = create_handle(inline_tag_config(tag_doc_json()));
    let inside_scalars = [
        TAG_DOC_NODE_TEXT_POSITION,
        TAG_DOC_NODE_TEXT_POSITION + ONE_CHARACTER,
    ]
    .map(|doc_pos| doc_to_scalar_of(&id, doc_pos));
    assert_eq!(
        inside_scalars,
        [
            tag_doc_node_text_start_scalar(),
            tag_doc_node_text_start_scalar() + ONE_CHARACTER
        ],
        "document positions inside the node map exactly"
    );
    assert_eq!(
        select_scalars_as_the_native_adapters_do(&id, 1, inside_scalars[0], inside_scalars[1]),
        json!({
            "type": "text",
            "anchor": TAG_DOC_NODE_POSITION,
            "head": TAG_DOC_AFTER_NODE_POSITION,
            "anchorScalar": TAG_DOC_NODE_START_SCALAR,
            "headScalar": tag_doc_node_end_scalar(),
        }),
    );
    destroy_handle(&id);
}

#[test]
fn typing_around_a_node_keeps_render_and_positions_in_step_with_a_rebuild() {
    const TEXT_BEFORE_NODE: &str = "apbs";
    let id = create_handle(inline_tag_config(tag_doc_json()));
    let mut request_id = 0;
    let mut type_at = |scalar: u32, text: &str| {
        request_id += 2;
        select_scalars_as_the_native_adapters_do(&id, request_id, scalar, scalar);
        let outcome = ok_json(&v2::editor_v2_apply_command(
            id.clone(),
            command_envelope(
                request_id + 1,
                revision_of(&id),
                json!({ "type": "insertText", "text": text }),
            ),
        ));
        assert_eq!(outcome["type"], "transaction", "{outcome:?}");
    };
    type_at(TAG_DOC_CONTENT_START_SCALAR + ONE_CHARACTER, "p");
    let node_start_after_p = TAG_DOC_NODE_START_SCALAR + ONE_CHARACTER;
    let node_end_after_p = tag_doc_node_end_scalar() + ONE_CHARACTER;
    type_at(node_end_after_p + ONE_CHARACTER, "q");
    type_at(node_end_after_p, "r");
    type_at(node_start_after_p, "s");

    let document = document_json_of(&id);
    let paragraph = document["content"][0]["content"]
        .as_array()
        .expect("the paragraph keeps its inline content");
    assert_eq!(
        paragraph
            .iter()
            .map(|child| child["text"].as_str().unwrap_or("<node>"))
            .collect::<Vec<_>>(),
        [TEXT_BEFORE_NODE, "<node>", "rcqd"],
        "{document}"
    );
    assert_eq!(
        paragraph[TAG_DOC_NODE_INDEX]["content"],
        json!([{ "type": "text", "text": TAG_DOC_NODE_TEXT }]),
        "typing beside the node never lands inside it"
    );

    let (incremental, rebuilt_id) = assert_render_and_positions_match_a_rebuild(&id, &document);
    let selection = &incremental["selection"];
    assert_eq!(selection["anchor"], selection["head"], "{selection}");
    let caret = u32::try_from(selection["anchor"].as_u64().expect("caret position")).unwrap();
    assert_eq!(
        selection["anchorScalar"],
        doc_to_scalar_of(&rebuilt_id, caret),
        "{selection}"
    );
    assert_eq!(
        caret,
        TAG_DOC_CONTENT_START + scalar_len(TEXT_BEFORE_NODE),
        "the caret follows the last typed character and stays before the node"
    );
    destroy_handle(&rebuilt_id);
    destroy_handle(&id);
}

#[test]
fn formatting_text_beside_a_node_keeps_render_and_positions_in_step_with_a_rebuild() {
    let id = create_handle(inline_tag_config(tag_doc_json()));
    select_scalars_as_the_native_adapters_do(
        &id,
        1,
        TAG_DOC_CONTENT_START_SCALAR,
        TAG_DOC_NODE_START_SCALAR,
    );
    let outcome = ok_json(&v2::editor_v2_apply_command(
        id.clone(),
        command_envelope(
            2,
            revision_of(&id),
            json!({ "type": "toggleMark", "markType": BOLD }),
        ),
    ));
    assert_eq!(outcome["type"], "transaction", "{outcome:?}");
    assert_eq!(outcome["changed"], true, "{outcome:?}");

    let document = document_json_of(&id);
    let paragraph = &document["content"][0]["content"];
    assert_eq!(
        paragraph[TAG_DOC_TEXT_BEFORE_NODE_INDEX],
        json!({ "type": "text", "text": TAG_DOC_TEXT_BEFORE_NODE, "marks": [{ "type": BOLD }] }),
        "{document}"
    );
    assert_eq!(
        paragraph[TAG_DOC_NODE_INDEX]["content"],
        json!([{ "type": "text", "text": TAG_DOC_NODE_TEXT }]),
        "{document}"
    );
    assert_eq!(
        paragraph[TAG_DOC_TEXT_AFTER_NODE_INDEX],
        json!({ "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE }),
        "{document}"
    );
    let (_, rebuilt_id) = assert_render_and_positions_match_a_rebuild(&id, &document);
    destroy_handle(&rebuilt_id);
    destroy_handle(&id);
}

fn assert_render_and_positions_match_a_rebuild(id: &str, document: &Value) -> (Value, String) {
    let incremental = render_of(id);
    let rebuilt_id = create_handle(inline_tag_config(document.clone()));
    let rebuilt = render_of(&rebuilt_id);
    assert_eq!(incremental["renderBlocks"], rebuilt["renderBlocks"]);
    for doc_pos in 0..=document_content_size(document) {
        assert_eq!(
            doc_to_scalar_of(id, doc_pos),
            doc_to_scalar_of(&rebuilt_id, doc_pos),
            "doc {doc_pos}"
        );
    }
    (incremental, rebuilt_id)
}

fn document_content_size(document: &Value) -> u32 {
    let schema = crate::test_support::inline_node_schema::inline_tag_schema();
    crate::test_support::inline_node_schema::inline_tag_document(document, &schema).content_size()
}

const TAG_DOC_CONTENT_START: u32 = 1;
const TAG_DOC_CONTENT_END: u32 = 9;
const TAG_DOC_CONTENT_START_SCALAR: u32 = 0;
const TAG_DOC_TEXT_BEFORE_NODE_INDEX: usize = 0;
const TAG_DOC_NODE_INDEX: usize = 1;
const TAG_DOC_TEXT_AFTER_NODE_INDEX: usize = 2;
const PASTED_TAG_INDEX: usize = 3;
const ONE_CHARACTER: u32 = 1;
const DELETE_RANGE_COMMAND: &str = "deleteRange";
const INSERT_TEXT_INTENT: &str = "insertText";
const TAG_DOC_NODE_TEXT_INSERTION_OFFSET: u32 = 1;
const BACK_TO_BACK_TAGS_BETWEEN_POSITION: u32 = 4;
const NATIVE_EDIT_OWNER_ID: &str = "7100";
const TRANSACTION: &str = "transaction";
const NOT_APPLICABLE: &str = "notApplicable";
const BOLD: &str = "bold";
const ITALIC: &str = "italic";
const REMOTE_INSERTED_TEXT: &str = "q";

fn tag_doc_editor() -> String {
    create_handle(inline_tag_config(tag_doc_json()))
}

fn tag_doc_with_marks(node_text_marks: &[&str], outside_text_marks: &[&str]) -> Value {
    let marks =
        |names: &[&str]| Value::Array(names.iter().map(|name| json!({ "type": name })).collect());
    let mut document = tag_doc_json();
    let paragraph = &mut document["content"][0]["content"];
    if !outside_text_marks.is_empty() {
        for index in [
            TAG_DOC_TEXT_BEFORE_NODE_INDEX,
            TAG_DOC_TEXT_AFTER_NODE_INDEX,
        ] {
            paragraph[index]["marks"] = marks(outside_text_marks);
        }
    }
    if !node_text_marks.is_empty() {
        paragraph[TAG_DOC_NODE_INDEX]["content"][0]["marks"] = marks(node_text_marks);
    }
    document
}

fn paragraph_content_of(id: &str) -> Value {
    document_json_of(id)["content"][0]["content"].take()
}

fn abcd_content() -> Value {
    json!([{ "type": "paragraph", "content": [{ "type": "text", "text": "abcd" }] }])
}

fn place_caret(id: &str, request_id: u64, doc_pos: u32) {
    let scalar = doc_to_scalar_of(id, doc_pos);
    select_scalars_as_the_native_adapters_do(id, request_id, scalar, scalar);
}

fn select_doc_range(id: &str, request_id: u64, from: u32, to: u32) {
    let (anchor, head) = (doc_to_scalar_of(id, from), doc_to_scalar_of(id, to));
    select_scalars_as_the_native_adapters_do(id, request_id, anchor, head);
}

fn command_outcome(id: &str, request_id: u64, command: Value) -> Value {
    ok_json(&v2::editor_v2_apply_command(
        id.to_string(),
        command_envelope(request_id, revision_of(id), command),
    ))
}

fn apply_command_transaction(id: &str, request_id: u64, command: Value) {
    let outcome = command_outcome(id, request_id, command.clone());
    assert_eq!(outcome["type"], TRANSACTION, "{command}: {outcome:?}");
    assert_eq!(outcome["changed"], true, "{command}: {outcome:?}");
}

fn native_intent_outcome(id: &str, request_id: u64, intent: Value) -> Value {
    let (_, epoch) = native_frame(id, NATIVE_EDIT_OWNER_ID);
    let request = json!({
        "version": 1,
        "requestId": request_id.to_string(),
        "ownerId": NATIVE_EDIT_OWNER_ID,
        "positionEpoch": epoch,
        "intent": intent,
    });
    ok_json(&v2::editor_v2_apply_native_intent(
        id.to_string(),
        request.to_string(),
    ))
}

fn tag_doc_node_text_start_scalar() -> u32 {
    TAG_DOC_NODE_START_SCALAR + inline_node_edge_scalars()
}

fn delete_scalar_range_command(from: u32, to: u32) -> Value {
    let point = |offset: u32| json!({ "offset": offset, "kind": "scalar", "affinity": FALLBACK_SELECTION_AFFINITY });
    json!({ "type": DELETE_RANGE_COMMAND, "range": { "from": point(from), "to": point(to) } })
}

fn assert_undo_restores_the_tag_doc(id: &str, request_id: u64) {
    let outcome = ok_json(&v2::editor_v2_undo(
        id.to_string(),
        history_envelope(request_id),
    ));
    assert_eq!(outcome, json!({ "changed": true }), "{outcome:?}");
    let document = document_json_of(id);
    assert_eq!(
        document["content"].as_array().map(Vec::len),
        Some(1),
        "{document}"
    );
    let paragraph = &document["content"][0]["content"];
    assert_eq!(
        paragraph.as_array().map(Vec::len),
        Some(TAG_DOC_TEXT_AFTER_NODE_INDEX + 1),
        "{document}"
    );
    assert_eq!(
        paragraph[TAG_DOC_TEXT_BEFORE_NODE_INDEX],
        json!({ "type": "text", "text": TAG_DOC_TEXT_BEFORE_NODE }),
        "{document}"
    );
    assert_whole_tag(&paragraph[TAG_DOC_NODE_INDEX]);
    assert_eq!(
        paragraph[TAG_DOC_TEXT_AFTER_NODE_INDEX],
        json!({ "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE }),
        "{document}"
    );
}

#[test]
fn backspace_directly_after_a_node_deletes_it_in_one_step() {
    let id = tag_doc_editor();
    place_caret(&id, 1, TAG_DOC_AFTER_NODE_POSITION);
    apply_command_transaction(&id, 2, json!({ "type": "deleteBackward" }));
    assert_eq!(document_json_of(&id)["content"], abcd_content());
    assert_undo_restores_the_tag_doc(&id, 3);
    destroy_handle(&id);
}

#[test]
fn forward_delete_directly_before_a_node_deletes_it_in_one_step() {
    let id = tag_doc_editor();
    let caret = doc_to_scalar_of(&id, TAG_DOC_NODE_POSITION);
    place_caret(&id, 1, TAG_DOC_NODE_POSITION);
    let outcome = native_intent_outcome(
        &id,
        2,
        json!({ "type": "deleteForward", "anchor": caret, "head": caret }),
    );
    assert_eq!(outcome["type"], TRANSACTION, "{outcome:?}");
    assert_eq!(document_json_of(&id)["content"], abcd_content());
    assert_undo_restores_the_tag_doc(&id, 3);
    destroy_handle(&id);
}

#[test]
fn backspace_between_two_nodes_removes_only_the_first() {
    let id = create_handle(inline_tag_config(
        crate::test_support::inline_node_schema::back_to_back_tags_doc_json(),
    ));
    place_caret(&id, 1, BACK_TO_BACK_TAGS_BETWEEN_POSITION);
    apply_command_transaction(&id, 2, json!({ "type": "deleteBackward" }));
    let paragraph = paragraph_content_of(&id);
    assert_eq!(paragraph.as_array().map(Vec::len), Some(1), "{paragraph}");
    assert_eq!(paragraph[0]["type"], INLINE_TAG_NODE, "{paragraph}");
    assert_eq!(
        paragraph[0]["content"],
        json!([{ "type": "text", "text": "b" }]),
        "{paragraph}"
    );
    destroy_handle(&id);
}

#[test]
fn typing_beside_a_node_lands_outside_and_inherits_no_marks() {
    for (caret, expected_before, expected_after) in [
        (TAG_DOC_AFTER_NODE_POSITION, TAG_DOC_TEXT_BEFORE_NODE, "zcd"),
        (TAG_DOC_NODE_POSITION, "abz", TAG_DOC_TEXT_AFTER_NODE),
    ] {
        let id = create_handle(inline_tag_config(tag_doc_with_marks(&[BOLD], &[])));
        let node = paragraph_content_of(&id)[TAG_DOC_NODE_INDEX].clone();
        place_caret(&id, 1, caret);
        apply_command_transaction(&id, 2, json!({ "type": "insertText", "text": "z" }));
        assert_eq!(
            paragraph_content_of(&id),
            json!([
                { "type": "text", "text": expected_before },
                node,
                { "type": "text", "text": expected_after },
            ]),
            "typing at {caret}"
        );
        destroy_handle(&id);
    }
}

#[test]
fn pasted_and_inserted_content_beside_a_node_lands_outside() {
    let id = tag_doc_editor();
    let node = paragraph_content_of(&id)[TAG_DOC_NODE_INDEX].clone();
    place_caret(&id, 1, TAG_DOC_AFTER_NODE_POSITION);
    apply_command_transaction(
        &id,
        2,
        json!({ "type": "paste", "text": "p", "plainText": true }),
    );
    apply_command_transaction(
        &id,
        3,
        json!({
            "type": "insertContentJson",
            "json": { "type": "doc", "content": [{ "type": "text", "text": "j" }] },
        }),
    );
    assert_eq!(
        paragraph_content_of(&id),
        json!([
            { "type": "text", "text": TAG_DOC_TEXT_BEFORE_NODE },
            node,
            { "type": "text", "text": "pjcd" },
        ])
    );
    destroy_handle(&id);
}

#[test]
fn enter_beside_a_node_splits_the_paragraph_not_the_node() {
    let id = tag_doc_editor();
    let node = paragraph_content_of(&id)[TAG_DOC_NODE_INDEX].clone();
    place_caret(&id, 1, TAG_DOC_AFTER_NODE_POSITION);
    apply_command_transaction(&id, 2, json!({ "type": "splitBlock" }));
    assert_eq!(
        document_json_of(&id)["content"],
        json!([
            { "type": "paragraph", "content": [{ "type": "text", "text": TAG_DOC_TEXT_BEFORE_NODE }, node] },
            { "type": "paragraph", "content": [{ "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE }] },
        ])
    );
    destroy_handle(&id);
}

#[test]
fn mark_commands_leave_node_text_unchanged() {
    let id = create_handle(inline_tag_config(tag_doc_with_marks(&[BOLD], &[])));
    let node = paragraph_content_of(&id)[TAG_DOC_NODE_INDEX].clone();
    select_doc_range(&id, 1, TAG_DOC_CONTENT_START, TAG_DOC_CONTENT_END);
    apply_command_transaction(&id, 2, json!({ "type": "toggleMark", "markType": ITALIC }));
    assert_eq!(
        paragraph_content_of(&id),
        json!([
            { "type": "text", "text": TAG_DOC_TEXT_BEFORE_NODE, "marks": [{ "type": ITALIC }] },
            node,
            { "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE, "marks": [{ "type": ITALIC }] },
        ])
    );
    destroy_handle(&id);
}

#[test]
fn active_marks_ignore_node_text() {
    let id = create_handle(inline_tag_config(tag_doc_with_marks(&[], &[BOLD])));
    select_doc_range(&id, 1, TAG_DOC_CONTENT_START, TAG_DOC_CONTENT_END);
    let active = render_of(&id)["activeState"]["marks"].take();
    assert_eq!(active[BOLD], json!(true), "{active}");
    let node = paragraph_content_of(&id)[TAG_DOC_NODE_INDEX].clone();
    apply_command_transaction(&id, 2, json!({ "type": "toggleMark", "markType": BOLD }));
    assert_eq!(
        paragraph_content_of(&id),
        json!([
            { "type": "text", "text": TAG_DOC_TEXT_BEFORE_NODE },
            node,
            { "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE },
        ])
    );
    destroy_handle(&id);
}

fn clipboard_of_doc_range(id: &str, request_id: u64, from: u32, to: u32) -> Value {
    select_doc_range(id, request_id, from, to);
    ok_json(&v2::editor_v2_get_clipboard(id.to_string()))
}

fn assert_whole_tag(node: &Value) {
    assert_eq!(node["type"], INLINE_TAG_NODE, "{node}");
    assert_eq!(
        node["attrs"][TAG_ID_ATTR].as_u64(),
        Some(TAG_DOC_TAG_ID),
        "{node}"
    );
    assert_eq!(
        node["content"],
        json!([{ "type": "text", "text": TAG_DOC_NODE_TEXT }]),
        "{node}"
    );
}

#[test]
fn copy_cut_and_paste_carry_the_whole_node() {
    let id = tag_doc_editor();
    let clipboard =
        clipboard_of_doc_range(&id, 1, TAG_DOC_NODE_POSITION, TAG_DOC_AFTER_NODE_POSITION);
    let fragment: Value = serde_json::from_str(
        clipboard["fragment"]
            .as_str()
            .expect("a text selection copies a fragment"),
    )
    .expect("the fragment is JSON");
    let copied = &fragment["document"]["content"][0]["content"];
    assert_eq!(copied.as_array().map(Vec::len), Some(1), "{fragment}");
    assert_whole_tag(&copied[0]);

    place_caret(&id, 2, TAG_DOC_CONTENT_END);
    apply_command_transaction(
        &id,
        3,
        json!({
            "type": "paste",
            "fragment": clipboard["fragment"],
            "html": clipboard["html"],
            "text": clipboard["text"],
        }),
    );
    let paragraph = paragraph_content_of(&id);
    let children = paragraph
        .as_array()
        .expect("the paragraph keeps its content");
    assert_eq!(children.len(), PASTED_TAG_INDEX + 1, "{paragraph}");
    assert_whole_tag(&children[TAG_DOC_NODE_INDEX]);
    assert_whole_tag(&children[PASTED_TAG_INDEX]);
    destroy_handle(&id);

    let id = tag_doc_editor();
    let cut = clipboard_of_doc_range(&id, 1, TAG_DOC_NODE_POSITION, TAG_DOC_AFTER_NODE_POSITION);
    assert_eq!(
        cut, clipboard,
        "cut reads the same clipboard content as copy"
    );
    apply_command_transaction(&id, 2, json!({ "type": "deleteBackward" }));
    assert_eq!(document_json_of(&id)["content"], abcd_content());
    destroy_handle(&id);
}

fn replacement_intents() -> [Value; 4] {
    let replacement_json = json!({ "type": "doc", "content": [{ "type": "text", "text": "Z" }] });
    [
        json!({ "type": INSERT_TEXT_INTENT, "text": "Z" }),
        json!({ "type": "replaceSelectionText", "text": "Z" }),
        json!({ "type": "insertContentHtml", "html": "<p>Z</p>" }),
        json!({ "type": "insertContentJson", "json": replacement_json }),
    ]
}

fn replacement_outcome(id: &str, request_id: u64, intent: &Value, anchor: u32, head: u32) -> Value {
    let mut intent = intent.clone();
    intent["anchor"] = json!(anchor);
    intent["head"] = json!(head);
    native_intent_outcome(id, request_id, intent)
}

#[test]
fn replacement_text_with_a_range_ending_inside_a_node_is_not_applicable() {
    let id = tag_doc_editor();
    let original = document_json_of(&id);
    let inside = tag_doc_node_text_start_scalar() + ONE_CHARACTER;
    let after_node = tag_doc_node_end_scalar() + ONE_CHARACTER;
    let mut request_id = 0;
    for intent in replacement_intents() {
        for (anchor, head) in [(TAG_DOC_CONTENT_START_SCALAR, inside), (inside, after_node)] {
            request_id += 1;
            let outcome = replacement_outcome(&id, request_id, &intent, anchor, head);
            assert_eq!(
                outcome["type"], NOT_APPLICABLE,
                "{intent} over {anchor}..{head}: {outcome:?}"
            );
            assert_eq!(
                document_json_of(&id),
                original,
                "{intent} over {anchor}..{head}"
            );
        }
    }
    destroy_handle(&id);
}

#[test]
fn replacement_text_with_a_range_touching_a_node_edge_applies() {
    for intent in replacement_intents()
        .into_iter()
        .filter(|intent| intent["type"] != INSERT_TEXT_INTENT)
    {
        for (name, from_doc_pos, to_doc_pos, replaced) in [
            (
                "ending at the node start",
                TAG_DOC_CONTENT_START,
                TAG_DOC_NODE_POSITION,
                TAG_DOC_TEXT_BEFORE_NODE,
            ),
            (
                "starting at the node end",
                TAG_DOC_AFTER_NODE_POSITION,
                TAG_DOC_CONTENT_END,
                TAG_DOC_TEXT_AFTER_NODE,
            ),
        ] {
            let id = tag_doc_editor();
            let (anchor, head) = (
                doc_to_scalar_of(&id, from_doc_pos),
                doc_to_scalar_of(&id, to_doc_pos),
            );
            let outcome = replacement_outcome(&id, 1, &intent, anchor, head);
            assert_eq!(
                outcome["type"], TRANSACTION,
                "{intent} {name} ({anchor}..{head}): {outcome:?}"
            );
            let document = document_json_of(&id);
            let text = document.to_string();
            assert!(
                !text.contains(&format!("\"{replaced}\"")),
                "{intent} {name}: {document}"
            );
            let tags = document["content"]
                .as_array()
                .into_iter()
                .flatten()
                .flat_map(|block| block["content"].as_array().into_iter().flatten())
                .filter(|child| child["type"] == INLINE_TAG_NODE)
                .collect::<Vec<_>>();
            assert_eq!(tags.len(), 1, "{intent} {name}: {document}");
            assert_whole_tag(tags[0]);
            destroy_handle(&id);
        }
    }
}

#[test]
fn explicit_delete_range_ending_inside_a_node_takes_the_whole_node() {
    let id = tag_doc_editor();
    apply_command_transaction(
        &id,
        1,
        delete_scalar_range_command(
            TAG_DOC_CONTENT_START_SCALAR,
            tag_doc_node_text_start_scalar(),
        ),
    );
    assert_eq!(
        document_json_of(&id)["content"],
        json!([{ "type": "paragraph", "content": [{ "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE }] }]),
        "a range ending inside the node ends after it"
    );
    destroy_handle(&id);

    let id = tag_doc_editor();
    apply_command_transaction(
        &id,
        1,
        delete_scalar_range_command(
            tag_doc_node_text_start_scalar() + ONE_CHARACTER,
            tag_doc_node_end_scalar() + ONE_CHARACTER,
        ),
    );
    assert_eq!(
        document_json_of(&id)["content"],
        json!([{ "type": "paragraph", "content": [{ "type": "text", "text": "abd" }] }]),
        "a range starting inside the node starts before it"
    );
    destroy_handle(&id);
}

fn inline_tag_room_snapshot(document: &Value) -> DocumentSnapshot {
    snapshot_source_with(
        crate::test_support::inline_node_schema::inline_tag_schema(),
        &document.to_string(),
    )
}

fn inline_tag_room_handle(snapshot: &DocumentSnapshot, state: Vec<u8>) -> String {
    let mut config = room_config(Some(snapshot));
    config["schema"] = inline_tag_schema_json();
    create_handle_with_state(config, Some(state))
}

fn inline_tag_room_editors(count: usize, document: &Value) -> (RawPeer, Vec<(String, String)>) {
    let snapshot = inline_tag_room_snapshot(document);
    let server = RawPeer::from_snapshot(&snapshot);
    let editors = (0..count)
        .map(|_| {
            let id = inline_tag_room_handle(&snapshot, snapshot.encoded_state.clone());
            let generation = synchronize_v2(&id, &server);
            (id, generation)
        })
        .collect();
    (server, editors)
}

fn raw_peer_document_json(server: &RawPeer) -> Value {
    let full_state = server.diff_for(&StateVector::default().encode_v1());
    let id = inline_tag_room_handle(&inline_tag_room_snapshot(&tag_doc_json()), full_state);
    let document = document_json_of(&id);
    destroy_handle(&id);
    document
}

fn drain_published_document_updates(from: &(String, String)) -> Vec<(Vec<u8>, Vec<u8>)> {
    let mut published = Vec::new();
    loop {
        let result =
            v2_collab::editor_v2_collaboration_lease_outbound(from.0.clone(), from.1.clone());
        if result.empty {
            break;
        }
        let lease = ok_lease(&result);
        if let Message::Sync(SyncMessage::Update(update)) =
            Message::decode_v1(&lease.frame).expect("outbound frame must decode")
        {
            published.push((lease.frame.clone(), update));
        }
        ack_v2(&from.0, &from.1, lease.lease_id);
    }
    assert!(!published.is_empty(), "the peer published its edit");
    published
}

fn forward_document_updates(from: &(String, String), to: &(String, String)) {
    for (frame, _) in drain_published_document_updates(from) {
        receive_v2(&to.0, &to.1, frame, 0);
    }
}

fn insert_into_first_tag_text(server: &RawPeer, offset: u32, text: &str) -> Vec<u8> {
    let before = server.doc.transact().state_vector();
    {
        let mut txn = server.doc.transact_mut();
        let fragment = txn
            .get_xml_fragment(FRAGMENT_NAME)
            .expect("peer must hold the configured fragment");
        let Some(XmlOut::Element(paragraph)) = fragment.get(&txn, 0) else {
            panic!("the fixture starts with a paragraph");
        };
        let Some(XmlOut::Element(tag)) = paragraph.get(&txn, TAG_DOC_NODE_INDEX as u32) else {
            panic!("the paragraph holds the tag after its first text");
        };
        let Some(XmlOut::Text(content)) = tag.get(&txn, 0) else {
            panic!("the tag holds text");
        };
        content.insert(&mut txn, offset, text);
    }
    server.doc.transact().encode_state_as_update_v1(&before)
}

fn selection_positions(id: &str) -> (Value, Value) {
    let selection = render_of(id)["selection"].take();
    (selection["anchor"].clone(), selection["head"].clone())
}

#[test]
fn remote_delete_of_a_node_beside_the_caret_keeps_a_valid_selection() {
    let (_server, editors) = inline_tag_room_editors(2, &tag_doc_json());
    let (local, peer) = (&editors[0], &editors[1]);
    place_caret(&local.0, 1, TAG_DOC_AFTER_NODE_POSITION);
    select_doc_range(
        &peer.0,
        1,
        TAG_DOC_NODE_POSITION,
        TAG_DOC_AFTER_NODE_POSITION,
    );
    apply_command_transaction(&peer.0, 2, json!({ "type": "deleteBackward" }));
    forward_document_updates(peer, local);
    assert_eq!(
        selection_positions(&local.0),
        (json!(TAG_DOC_NODE_POSITION), json!(TAG_DOC_NODE_POSITION))
    );
    assert_eq!(document_json_of(&local.0)["content"], abcd_content());
    assert_eq!(document_json_of(&local.0), document_json_of(&peer.0));
    for (id, _) in &editors {
        destroy_handle(id);
    }
}

#[test]
fn remote_text_change_inside_a_selected_node_keeps_the_selection_outside() {
    let (server, editors) = inline_tag_room_editors(1, &tag_doc_json());
    let local = &editors[0];
    select_doc_range(
        &local.0,
        1,
        TAG_DOC_NODE_POSITION,
        TAG_DOC_AFTER_NODE_POSITION,
    );
    let update = insert_into_first_tag_text(
        &server,
        TAG_DOC_NODE_TEXT_INSERTION_OFFSET,
        REMOTE_INSERTED_TEXT,
    );
    receive_v2(
        &local.0,
        &local.1,
        sync_frame(SyncMessage::Update(update)),
        0,
    );
    assert_eq!(
        paragraph_content_of(&local.0)[TAG_DOC_NODE_INDEX]["content"],
        json!([{ "type": "text", "text": format!("x{REMOTE_INSERTED_TEXT}y") }])
    );
    assert_eq!(
        selection_positions(&local.0),
        (
            json!(TAG_DOC_NODE_POSITION),
            json!(TAG_DOC_AFTER_NODE_POSITION + REMOTE_INSERTED_TEXT.len() as u32)
        )
    );
    destroy_handle(&local.0);
}

const UPDATE_INLINE_NODE_COMMAND: &str = "updateInlineNode";
const TAG_DOC_NODE_TEXT_POSITION: u32 = 4;
const TAG_LABEL_ATTR: &str = "label";
const TAG_LABEL: &str = "L";
const REPLACEMENT_NODE_TEXT: &str = "new";
const LONGER_NODE_TEXT: &str = "longer";
const NON_EMPTY_CONTENT_RULE: &str = "inline+";
const REVISION_MISMATCH_CODE: &str = "REVISION_MISMATCH";
const OPERATION_ERROR_DOMAIN: &str = "operation";

fn inline_tag_config_with_tag_spec(document: Value, change: impl FnOnce(&mut Value)) -> Value {
    let mut config = inline_tag_config(document);
    let tag_spec = config["schema"]["nodes"]
        .as_array_mut()
        .expect("the inline tag schema declares its nodes")
        .iter_mut()
        .find(|spec| spec["name"] == INLINE_TAG_NODE)
        .expect("the inline tag schema declares the tag node");
    change(tag_spec);
    config
}

fn update_inline_node_command(doc_pos: u32, node_type: &str, update: Value) -> Value {
    let mut command = json!({
        "type": UPDATE_INLINE_NODE_COMMAND,
        "docPos": doc_pos,
        "nodeType": node_type,
    });
    for (key, value) in update
        .as_object()
        .expect("an inline node update is an object")
    {
        command[key] = value.clone();
    }
    command
}

fn tag_text_update(text: &str) -> Value {
    update_inline_node_command(
        TAG_DOC_NODE_POSITION,
        INLINE_TAG_NODE,
        json!({ "text": text }),
    )
}

#[test]
fn update_inline_node_merges_attrs_and_replaces_text_in_one_undo_step() {
    let id = create_handle(inline_tag_config_with_tag_spec(tag_doc_json(), |spec| {
        spec["attrs"][TAG_LABEL_ATTR] = json!({ "default": null })
    }));
    apply_command_transaction(
        &id,
        1,
        update_inline_node_command(
            TAG_DOC_NODE_POSITION,
            INLINE_TAG_NODE,
            json!({
                "attrs": { TAG_LABEL_ATTR: TAG_LABEL },
                "text": REPLACEMENT_NODE_TEXT,
            }),
        ),
    );
    let paragraph = paragraph_content_of(&id);
    let node = &paragraph[TAG_DOC_NODE_INDEX];
    assert_eq!(node["type"], INLINE_TAG_NODE, "{paragraph}");
    assert_eq!(
        node["attrs"][TAG_ID_ATTR].as_u64(),
        Some(TAG_DOC_TAG_ID),
        "{paragraph}"
    );
    assert_eq!(node["attrs"][TAG_LABEL_ATTR], TAG_LABEL, "{paragraph}");
    assert_eq!(
        node["content"],
        json!([{ "type": "text", "text": REPLACEMENT_NODE_TEXT }]),
        "{paragraph}"
    );
    assert_eq!(
        paragraph[TAG_DOC_TEXT_BEFORE_NODE_INDEX],
        json!({ "type": "text", "text": TAG_DOC_TEXT_BEFORE_NODE }),
        "{paragraph}"
    );
    assert_eq!(
        paragraph[TAG_DOC_TEXT_AFTER_NODE_INDEX],
        json!({ "type": "text", "text": TAG_DOC_TEXT_AFTER_NODE }),
        "{paragraph}"
    );

    assert_undo_restores_the_tag_doc(&id, 2);
    let restored = paragraph_content_of(&id);
    assert_eq!(
        restored[TAG_DOC_NODE_INDEX]["attrs"][TAG_LABEL_ATTR],
        Value::Null,
        "{restored}"
    );
    destroy_handle(&id);
}

#[test]
fn concurrent_peer_typing_inside_the_node_survives_a_text_update() {
    let (server, editors) = inline_tag_room_editors(1, &tag_doc_json());
    let local = &editors[0];
    let peer_update = insert_into_first_tag_text(
        &server,
        TAG_DOC_NODE_TEXT_INSERTION_OFFSET,
        REMOTE_INSERTED_TEXT,
    );
    apply_command_transaction(&local.0, 1, tag_text_update(REPLACEMENT_NODE_TEXT));
    for (_, update) in drain_published_document_updates(local) {
        server.apply(&update);
    }
    receive_v2(
        &local.0,
        &local.1,
        sync_frame(SyncMessage::Update(peer_update)),
        0,
    );

    let local_document = document_json_of(&local.0);
    assert_eq!(
        local_document,
        raw_peer_document_json(&server),
        "both sides converge"
    );
    assert_eq!(
        local_document["content"][0]["content"][TAG_DOC_NODE_INDEX]["content"],
        json!([{
            "type": "text",
            "text": format!("{REMOTE_INSERTED_TEXT}{REPLACEMENT_NODE_TEXT}"),
        }]),
        "the replacement and the peer's character both survive and the original text is gone: {local_document}"
    );
    destroy_handle(&local.0);
}

#[test]
fn update_inline_node_with_empty_text_empties_the_node_when_allowed() {
    let id = tag_doc_editor();
    apply_command_transaction(&id, 1, tag_text_update(""));
    let paragraph = paragraph_content_of(&id);
    let node = &paragraph[TAG_DOC_NODE_INDEX];
    assert_eq!(node["type"], INLINE_TAG_NODE, "{paragraph}");
    assert_eq!(node.get("content"), None, "{paragraph}");
    assert_eq!(
        node["attrs"][TAG_ID_ATTR].as_u64(),
        Some(TAG_DOC_TAG_ID),
        "{paragraph}"
    );
    apply_command_transaction(&id, 2, tag_text_update(REPLACEMENT_NODE_TEXT));
    assert_eq!(
        paragraph_content_of(&id)[TAG_DOC_NODE_INDEX]["content"],
        json!([{ "type": "text", "text": REPLACEMENT_NODE_TEXT }]),
        "an emptied node takes new text"
    );
    destroy_handle(&id);

    let id = create_handle(inline_tag_config_with_tag_spec(tag_doc_json(), |spec| {
        spec["content"] = json!(NON_EMPTY_CONTENT_RULE)
    }));
    let original = document_json_of(&id);
    let outcome = command_outcome(&id, 1, tag_text_update(""));
    assert_eq!(outcome["type"], NOT_APPLICABLE, "{outcome:?}");
    assert_eq!(document_json_of(&id), original);
    destroy_handle(&id);
}

#[test]
fn update_inline_node_that_changes_nothing_is_not_applicable() {
    let id = tag_doc_editor();
    let original = document_json_of(&id);
    let revision = revision_of(&id);
    for (request_id, update) in [
        json!({ "text": TAG_DOC_NODE_TEXT }),
        json!({ "attrs": { TAG_ID_ATTR: TAG_DOC_TAG_ID } }),
        json!({ "attrs": { TAG_ID_ATTR: TAG_DOC_TAG_ID }, "text": TAG_DOC_NODE_TEXT }),
    ]
    .into_iter()
    .enumerate()
    {
        let outcome = command_outcome(
            &id,
            request_id as u64 + 1,
            update_inline_node_command(TAG_DOC_NODE_POSITION, INLINE_TAG_NODE, update.clone()),
        );
        assert_eq!(outcome["type"], NOT_APPLICABLE, "{update}: {outcome:?}");
        assert_eq!(document_json_of(&id), original, "{update}");
        assert_eq!(revision_of(&id), revision, "{update}");
    }
    destroy_handle(&id);
}

#[test]
fn update_inline_node_rejects_a_wrong_type_or_position() {
    let id = tag_doc_editor();
    let original = document_json_of(&id);
    for (request_id, (doc_pos, node_type)) in [
        (
            TAG_DOC_NODE_POSITION,
            crate::test_support::mention_schema::MENTION_NODE,
        ),
        (TAG_DOC_NODE_TEXT_POSITION, INLINE_TAG_NODE),
    ]
    .into_iter()
    .enumerate()
    {
        let outcome = command_outcome(
            &id,
            request_id as u64 + 1,
            update_inline_node_command(
                doc_pos,
                node_type,
                json!({ "text": REPLACEMENT_NODE_TEXT }),
            ),
        );
        assert_eq!(
            outcome["type"], NOT_APPLICABLE,
            "{node_type} at {doc_pos}: {outcome:?}"
        );
        assert_eq!(document_json_of(&id), original, "{node_type} at {doc_pos}");
    }
    destroy_handle(&id);
}

#[test]
fn update_inline_node_with_a_stale_revision_is_rejected() {
    const STALE_REQUEST_ID: u64 = 3;
    let id = tag_doc_editor();
    let base = revision_of(&id);
    place_caret(&id, 1, TAG_DOC_CONTENT_START);
    apply_command_transaction(
        &id,
        2,
        json!({ "type": INSERT_TEXT_INTENT, "text": REMOTE_INSERTED_TEXT }),
    );
    let error = err_json(&v2::editor_v2_apply_command(
        id.clone(),
        command_envelope(
            STALE_REQUEST_ID,
            base,
            tag_text_update(REPLACEMENT_NODE_TEXT),
        ),
    ));
    assert_error(
        &error,
        OPERATION_ERROR_DOMAIN,
        REVISION_MISMATCH_CODE,
        Some(&STALE_REQUEST_ID.to_string()),
    );
    assert_eq!(
        paragraph_content_of(&id)[TAG_DOC_NODE_INDEX]["content"],
        json!([{ "type": "text", "text": TAG_DOC_NODE_TEXT }]),
        "a stale update leaves the node unchanged"
    );
    destroy_handle(&id);
}

#[test]
fn update_inline_node_keeps_a_selection_after_the_node_after_it() {
    let id = tag_doc_editor();
    place_caret(&id, 1, TAG_DOC_AFTER_NODE_POSITION);
    apply_command_transaction(&id, 2, tag_text_update(LONGER_NODE_TEXT));
    let expected =
        TAG_DOC_AFTER_NODE_POSITION + scalar_len(LONGER_NODE_TEXT) - scalar_len(TAG_DOC_NODE_TEXT);
    assert_eq!(
        selection_positions(&id),
        (json!(expected), json!(expected)),
        "{}",
        document_json_of(&id)
    );
    assert_eq!(
        paragraph_content_of(&id)[TAG_DOC_NODE_INDEX]["content"],
        json!([{ "type": "text", "text": LONGER_NODE_TEXT }])
    );
    destroy_handle(&id);
}

const UNDECLARED_TAG_ATTR: &str = "undeclared";
const NESTED_TAG_DOC_NODE_POSITION: u32 = 1;
const NESTED_TAG_DOC_NODE_INDEX: usize = 0;

#[test]
fn update_inline_node_with_attrs_outside_the_spec_is_not_applicable() {
    let id = tag_doc_editor();
    let original = document_json_of(&id);
    let outcome = command_outcome(
        &id,
        1,
        update_inline_node_command(
            TAG_DOC_NODE_POSITION,
            INLINE_TAG_NODE,
            json!({
                "attrs": { UNDECLARED_TAG_ATTR: TAG_LABEL },
                "text": REPLACEMENT_NODE_TEXT,
            }),
        ),
    );
    assert_eq!(outcome["type"], NOT_APPLICABLE, "{outcome:?}");
    assert_eq!(document_json_of(&id), original);
    destroy_handle(&id);
}

#[test]
fn update_inline_node_replaces_nested_nodes_and_marked_text_and_peers_converge() {
    let document = crate::test_support::inline_node_schema::nested_tag_doc_json();
    let (_server, editors) = inline_tag_room_editors(2, &document);
    let (local, peer) = (&editors[0], &editors[1]);
    apply_command_transaction(
        &local.0,
        1,
        update_inline_node_command(
            NESTED_TAG_DOC_NODE_POSITION,
            INLINE_TAG_NODE,
            json!({ "text": REPLACEMENT_NODE_TEXT }),
        ),
    );
    let local_document = document_json_of(&local.0);
    assert_eq!(
        local_document["content"][0]["content"][NESTED_TAG_DOC_NODE_INDEX]["content"],
        json!([{ "type": "text", "text": REPLACEMENT_NODE_TEXT }]),
        "{local_document}"
    );
    forward_document_updates(local, peer);
    assert_eq!(
        document_json_of(&peer.0),
        local_document,
        "the peer decodes the same document from the Yrs update"
    );
    for (id, _) in &editors {
        destroy_handle(id);
    }
}

#[test]
fn render_blocks_carry_inline_node_elements_with_edge_text() {
    let id = tag_doc_editor();
    let render_blocks = render_of(&id)["renderBlocks"].take();
    destroy_handle(&id);
    assert_eq!(
        render_blocks[0],
        json!([
            { "type": "blockStart", "nodeType": "paragraph", "depth": 0 },
            { "type": "textRun", "text": TAG_DOC_TEXT_BEFORE_NODE, "marks": [] },
            {
                "type": "inlineNodeStart",
                "nodeType": INLINE_TAG_NODE,
                "docPos": TAG_DOC_NODE_POSITION,
                "attrs": { TAG_ID_ATTR: TAG_DOC_TAG_ID },
                "text": crate::render::INLINE_NODE_START_EDGE,
            },
            { "type": "textRun", "text": TAG_DOC_NODE_TEXT, "marks": [] },
            { "type": "inlineNodeEnd", "text": crate::render::INLINE_NODE_END_EDGE },
            { "type": "textRun", "text": TAG_DOC_TEXT_AFTER_NODE, "marks": [] },
            { "type": "blockEnd" },
        ]),
        "{render_blocks:#}"
    );
}
