use serde_json::{json, Value};

use super::ffi_v2_test::tiptap_schema_json;
use super::mention_schema::mention_node_spec_json;
use crate::schema::Schema;

pub(crate) const INLINE_TAG_NODE: &str = "tag";

pub(crate) fn inline_tag_schema_json() -> Value {
    let mut schema = tiptap_schema_json();
    let nodes = schema["nodes"]
        .as_array_mut()
        .expect("the Tiptap schema declares its nodes");
    nodes.push(json!({
        "name": INLINE_TAG_NODE,
        "content": "inline*",
        "group": "inline",
        "role": "inline",
        "attrs": { "id": { "default": null } }
    }));
    nodes.push(mention_node_spec_json());
    schema
}

pub(crate) fn inline_tag_schema() -> Schema {
    Schema::from_json(&inline_tag_schema_json()).expect("the inline tag schema is valid")
}

pub(crate) fn tag_doc_json() -> Value {
    json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [
                { "type": "text", "text": "ab" },
                {
                    "type": INLINE_TAG_NODE,
                    "attrs": { "id": 7 },
                    "content": [{ "type": "text", "text": "xy" }]
                },
                { "type": "text", "text": "cd" }
            ]
        }]
    })
}
