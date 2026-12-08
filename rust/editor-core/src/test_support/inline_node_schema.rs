use serde_json::{json, Value};

use super::ffi_v2_test::tiptap_schema_json;
use super::mention_schema::{mention_node_spec_json, MENTION_NODE};
use crate::model::Document;
use crate::render::{inline_node_edge_scalar_len, INLINE_NODE_END_EDGE, INLINE_NODE_START_EDGE};
use crate::schema::presets::{tiptap_table_schema, with_inline_tag_node};
pub(crate) use crate::schema::presets::{INLINE_TAG_NODE, TAG_ID_ATTR};
use crate::schema::Schema;
use crate::serialize::{from_prosemirror_json, UnknownTypeMode};

pub(crate) const MENTION_LABEL: &str = "Ada";
pub(crate) const TAG_DOC_TAG_ID: u64 = 7;
pub(crate) const TAG_DOC_TEXT_BEFORE_NODE: &str = "ab";
pub(crate) const TAG_DOC_NODE_TEXT: &str = "xy";
pub(crate) const TAG_DOC_TEXT_AFTER_NODE: &str = "cd";
pub(crate) const TAG_DOC_NODE_POSITION: u32 = 3;
const PARAGRAPH_NODE: &str = "paragraph";
const BOLD_MARK: &str = "bold";
const HARD_BREAK_NODE: &str = "hardBreak";

pub(crate) fn inline_node_edge_scalars() -> u32 {
    let start = inline_node_edge_scalar_len(INLINE_NODE_START_EDGE);
    assert_eq!(
        start,
        inline_node_edge_scalar_len(INLINE_NODE_END_EDGE),
        "both inline node edges must share one scalar length"
    );
    start
}

pub(crate) fn scalar_len(text: &str) -> u32 {
    text.chars().count() as u32
}

pub(crate) fn inline_tag_schema_json() -> Value {
    let mut schema = tiptap_schema_json();
    let nodes = schema["nodes"]
        .as_array_mut()
        .expect("the Tiptap schema declares its nodes");
    nodes.push(inline_tag_node_spec_json());
    nodes.push(mention_node_spec_json());
    schema
}

pub(crate) fn inline_tag_node_spec_json() -> Value {
    json!({
        "name": INLINE_TAG_NODE,
        "content": "inline*",
        "group": "inline",
        "role": "inline",
        "attrs": { TAG_ID_ATTR: { "default": null } }
    })
}

pub(crate) fn inline_tag_schema() -> Schema {
    Schema::from_json(&inline_tag_schema_json()).expect("the inline tag schema is valid")
}

pub(crate) fn inline_tag_table_schema() -> Schema {
    with_inline_tag_node(tiptap_table_schema())
}

pub(crate) fn inline_tag_document(json: &Value, schema: &Schema) -> Document {
    from_prosemirror_json(json, schema, UnknownTypeMode::Preserve)
        .expect("the inline tag fixture document parses")
}

fn text_json(text: &str) -> Value {
    json!({ "type": "text", "text": text })
}

fn tag_json(content: Vec<Value>) -> Value {
    json!({ "type": INLINE_TAG_NODE, "content": content })
}

fn paragraph_json(content: Vec<Value>) -> Value {
    json!({ "type": PARAGRAPH_NODE, "content": content })
}

fn doc_json(blocks: Vec<Value>) -> Value {
    json!({ "type": "doc", "content": blocks })
}

pub(crate) fn tag_doc_json() -> Value {
    doc_json(vec![paragraph_json(vec![
        text_json(TAG_DOC_TEXT_BEFORE_NODE),
        json!({
            "type": INLINE_TAG_NODE,
            "attrs": { TAG_ID_ATTR: TAG_DOC_TAG_ID },
            "content": [text_json(TAG_DOC_NODE_TEXT)]
        }),
        text_json(TAG_DOC_TEXT_AFTER_NODE),
    ])])
}

pub(crate) fn empty_tag_doc_json() -> Value {
    doc_json(vec![paragraph_json(vec![tag_json(vec![])])])
}

pub(crate) fn back_to_back_tags_doc_json() -> Value {
    doc_json(vec![paragraph_json(vec![
        tag_json(vec![text_json("a")]),
        tag_json(vec![text_json("b")]),
    ])])
}

pub(crate) fn tags_at_block_edges_doc_json() -> Value {
    doc_json(vec![paragraph_json(vec![
        tag_json(vec![text_json("x")]),
        text_json("mid"),
        tag_json(vec![text_json("y")]),
    ])])
}

pub(crate) fn nested_tag_doc_json() -> Value {
    doc_json(vec![paragraph_json(vec![tag_json(vec![
        json!({ "type": "text", "text": "b", "marks": [{ "type": BOLD_MARK }] }),
        json!({ "type": HARD_BREAK_NODE }),
        json!({ "type": MENTION_NODE, "attrs": { "label": MENTION_LABEL } }),
        tag_json(vec![text_json("n")]),
    ])])])
}

pub(crate) const TAG_IN_CONTAINERS_TEXT: &str = "t";
pub(crate) const TAG_IN_CONTAINERS_BLOCK_COUNT: usize = 4;

pub(crate) fn tag_in_containers_doc_json() -> Value {
    let tag = || tag_json(vec![text_json(TAG_IN_CONTAINERS_TEXT)]);
    let tagged_paragraph = || paragraph_json(vec![tag()]);
    doc_json(vec![
        json!({
            "type": "bulletList",
            "content": [{ "type": "listItem", "content": [tagged_paragraph()] }]
        }),
        json!({ "type": "blockquote", "content": [tagged_paragraph()] }),
        json!({ "type": "heading", "attrs": { "level": 1 }, "content": [tag()] }),
        json!({
            "type": "table",
            "content": [{
                "type": "tableRow",
                "content": [{ "type": "tableCell", "content": [tagged_paragraph()] }]
            }]
        }),
    ])
}

pub(crate) fn edge_text_in_tag() -> String {
    format!("x{INLINE_NODE_START_EDGE}y")
}

pub(crate) fn edge_text_tag_doc_json() -> Value {
    doc_json(vec![paragraph_json(vec![tag_json(vec![text_json(
        &edge_text_in_tag(),
    )])])])
}
