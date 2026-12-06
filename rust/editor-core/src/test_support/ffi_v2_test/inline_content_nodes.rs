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

fn render_blocks_sha256(size: ProseSize) -> String {
    let id = create_handle(json!({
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
    format!("{:x}", Sha256::digest(render_blocks.to_string().as_bytes()))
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

fn inline_tag_config(document: Value) -> Value {
    json!({
        "schema": crate::test_support::inline_node_schema::inline_tag_schema_json(),
        "initialization": { "type": "localJson", "json": document },
    })
}

const TAG_DOC_NODE_POSITION: u32 = 3;
const TAG_DOC_AFTER_NODE_POSITION: u32 = 7;
const TAG_DOC_NODE_START_SCALAR: u32 = 2;

fn inline_node_edge_scalars() -> u32 {
    crate::render::INLINE_NODE_START_EDGE.chars().count() as u32
}

fn tag_doc_node_end_scalar() -> u32 {
    4 + 2 * inline_node_edge_scalars()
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
    let id = create_handle(inline_tag_config(
        crate::test_support::inline_node_schema::tag_doc_json(),
    ));
    let l = inline_node_edge_scalars();
    let node_end = tag_doc_node_end_scalar();
    let caret = 3 + l;
    let mut sides = std::collections::BTreeSet::new();
    for (request_id, scalar) in std::iter::once(caret)
        .chain(TAG_DOC_NODE_START_SCALAR + 1..node_end)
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
    let id = create_handle(inline_tag_config(
        crate::test_support::inline_node_schema::tag_doc_json(),
    ));
    let inside = 3 + inline_node_edge_scalars();
    let node_end = tag_doc_node_end_scalar();
    assert_eq!(
        select_scalars_as_the_native_adapters_do(&id, 1, inside, 0),
        json!({
            "type": "text",
            "anchor": TAG_DOC_AFTER_NODE_POSITION,
            "head": 1,
            "anchorScalar": node_end,
            "headScalar": 0,
        }),
        "a backward range starting inside the node"
    );
    assert_eq!(
        select_scalars_as_the_native_adapters_do(&id, 2, 0, inside),
        json!({
            "type": "text",
            "anchor": 1,
            "head": TAG_DOC_AFTER_NODE_POSITION,
            "anchorScalar": 0,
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
        json!([{ "type": "paragraph", "content": [{ "type": "text", "text": "cd" }] }]),
    );
    destroy_handle(&id);
}

#[test]
fn document_position_selection_inside_a_node_moves_out() {
    let id = create_handle(inline_tag_config(
        crate::test_support::inline_node_schema::tag_doc_json(),
    ));
    let l = inline_node_edge_scalars();
    let inside_scalars = [4, 5].map(|doc_pos| doc_to_scalar_of(&id, doc_pos));
    assert_eq!(
        inside_scalars,
        [
            TAG_DOC_NODE_START_SCALAR + l,
            TAG_DOC_NODE_START_SCALAR + l + 1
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
    let id = create_handle(inline_tag_config(
        crate::test_support::inline_node_schema::tag_doc_json(),
    ));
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
    type_at(1, "p");
    type_at(tag_doc_node_end_scalar() + 2, "q");
    type_at(tag_doc_node_end_scalar() + 1, "r");
    type_at(TAG_DOC_NODE_START_SCALAR + 1, "s");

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
        paragraph[1]["content"],
        json!([{ "type": "text", "text": "xy" }]),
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
        1 + TEXT_BEFORE_NODE.chars().count() as u32,
        "the caret follows the last typed character and stays before the node"
    );
    destroy_handle(&rebuilt_id);
    destroy_handle(&id);
}

#[test]
fn formatting_text_beside_a_node_keeps_render_and_positions_in_step_with_a_rebuild() {
    let id = create_handle(inline_tag_config(
        crate::test_support::inline_node_schema::tag_doc_json(),
    ));
    select_scalars_as_the_native_adapters_do(&id, 1, 0, TAG_DOC_NODE_START_SCALAR);
    let outcome = ok_json(&v2::editor_v2_apply_command(
        id.clone(),
        command_envelope(
            2,
            revision_of(&id),
            json!({ "type": "toggleMark", "markType": "bold" }),
        ),
    ));
    assert_eq!(outcome["type"], "transaction", "{outcome:?}");
    assert_eq!(outcome["changed"], true, "{outcome:?}");

    let document = document_json_of(&id);
    let paragraph = &document["content"][0]["content"];
    assert_eq!(
        paragraph[0],
        json!({ "type": "text", "text": "ab", "marks": [{ "type": "bold" }] }),
        "{document}"
    );
    assert_eq!(
        paragraph[1]["content"],
        json!([{ "type": "text", "text": "xy" }]),
        "{document}"
    );
    assert_eq!(
        paragraph[2],
        json!({ "type": "text", "text": "cd" }),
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
