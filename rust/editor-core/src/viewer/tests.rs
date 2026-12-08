use super::{viewer_compile, FfiViewerCompileRequest, FfiViewerElement, FfiViewerSourceKind};
use crate::test_support::inline_node_schema::{
    inline_tag_node_spec_json, inline_tag_schema_json, tag_doc_json, INLINE_TAG_NODE,
    TAG_DOC_NODE_POSITION, TAG_DOC_NODE_TEXT, TAG_DOC_TAG_ID, TAG_DOC_TEXT_AFTER_NODE,
    TAG_DOC_TEXT_BEFORE_NODE, TAG_ID_ATTR,
};

fn local_config() -> String {
    serde_json::json!({
        "initialization": {"type": "localEmpty"}
    })
    .to_string()
}

fn table_config() -> String {
    serde_json::json!({
        "schema": {
            "nodes": [
                {"name": "doc", "content": "block+", "role": "doc"},
                {"name": "paragraph", "content": "inline*", "group": "block", "role": "textBlock"},
                {"name": "text", "content": "", "group": "inline", "role": "text"},
                {"name": "table", "content": "table_row+", "group": "block", "role": "block", "tableRole": "table", "attrs": {"class": {"default": null}}},
                {"name": "table_row", "content": "(table_cell | table_header)*", "role": "block", "tableRole": "row"},
                {"name": "table_cell", "content": "block+", "role": "block", "tableRole": "cell", "attrs": {"class": {"default": null}, "colspan": {"type": "number", "default": 1, "min": 1}, "rowspan": {"type": "number", "default": 1, "min": 1}, "colwidth": {"default": null}}},
                {"name": "table_header", "content": "block+", "role": "block", "tableRole": "header_cell", "attrs": {"class": {"default": null}, "colspan": {"type": "number", "default": 1, "min": 1}, "rowspan": {"type": "number", "default": 1, "min": 1}, "colwidth": {"default": null}}}
            ],
            "marks": []
        },
        "initialization": {"type": "localEmpty"}
    })
    .to_string()
}

fn mention_config() -> String {
    serde_json::json!({
        "schema": {
            "nodes": [
                {"name": "doc", "content": "block+", "role": "doc"},
                {"name": "paragraph", "content": "inline*", "group": "block", "role": "textBlock"},
                {"name": "text", "group": "inline", "role": "text"},
                {
                    "name": "mention",
                    "content": "",
                    "group": "inline",
                    "role": "inline",
                    "isVoid": true,
                    "allowUndeclaredAttrs": true,
                    "attrs": {"label": {"default": null}}
                }
            ],
            "marks": []
        },
        "initialization": {"type": "localEmpty"}
    })
    .to_string()
}

fn no_image_schema_config() -> String {
    serde_json::json!({
        "schema": {
            "nodes": [
                {"name": "doc", "content": "block*", "role": "doc"},
                {"name": "paragraph", "content": "inline*", "group": "block", "role": "textBlock"},
                {"name": "text", "group": "inline", "role": "text"}
            ],
            "marks": []
        },
        "initialization": {"type": "localEmpty"}
    })
    .to_string()
}

fn optional_image_schema_config() -> String {
    serde_json::json!({
        "schema": {
            "nodes": [
                {"name": "doc", "content": "block*", "role": "doc"},
                {"name": "paragraph", "content": "inline*", "group": "block", "role": "textBlock"},
                {
                    "name": "image",
                    "content": "",
                    "group": "block",
                    "role": "block",
                    "isVoid": true,
                    "attrs": {"src": {}}
                },
                {"name": "blockquote", "content": "block*", "group": "block", "role": "block"},
                {"name": "text", "group": "inline", "role": "text"}
            ],
            "marks": []
        },
        "initialization": {"type": "localEmpty"}
    })
    .to_string()
}

fn compile_json(document: serde_json::Value) -> super::FfiViewerCompileResult {
    viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Json,
        source: document.to_string(),
        config_json: local_config(),
        images_enabled: true,
        mention_prefix: None,
    })
}

fn compile_json_with(
    document: serde_json::Value,
    config_json: String,
    images_enabled: bool,
) -> super::FfiViewerCompileResult {
    viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Json,
        source: document.to_string(),
        config_json,
        images_enabled,
        mention_prefix: None,
    })
}

fn nested_table_document(nested_text: &str, nested_table_class: &str) -> serde_json::Value {
    serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "table",
            "attrs": {"class": "shared-table"},
            "content": [{
                "type": "table_row",
                "content": [{
                    "type": "table_cell",
                    "attrs": {"class": "outer-cell"},
                    "content": [{
                        "type": "table",
                        "attrs": {"class": nested_table_class},
                        "content": [{
                            "type": "table_row",
                            "content": [{
                                "type": "table_cell",
                                "attrs": {"class": "nested-cell"},
                                "content": [{
                                    "type": "paragraph",
                                    "content": [{"type": "text", "text": nested_text}]
                                }]
                            }]
                        }]
                    }]
                }]
            }]
        }]
    })
}

#[test]
fn viewer_reuses_the_admitted_table_projection() {
    use crate::yrs_engine::observability::{
        reset_full_pass_counts_for_test, take_full_pass_counts_for_test,
    };
    let mut config: serde_json::Value = serde_json::from_str(&table_config()).unwrap();
    for (index, tag) in [(1, "p"), (3, "table"), (4, "tr"), (5, "td"), (6, "th")] {
        config["schema"]["nodes"][index]["htmlTag"] = serde_json::json!(tag);
    }
    for (source_kind, source) in [
        (
            FfiViewerSourceKind::Json,
            nested_table_document("nested", "inner").to_string(),
        ),
        (
            FfiViewerSourceKind::Html,
            "<table><tr><td><table><tr><td>nested</td></tr></table></td></tr></table>".into(),
        ),
    ] {
        reset_full_pass_counts_for_test();
        let result = viewer_compile(FfiViewerCompileRequest {
            source_kind,
            source,
            config_json: config.to_string(),
            images_enabled: true,
            mention_prefix: None,
        });
        assert!(result.error.is_none(), "{:#?}", result.error);
        let compiled = result.value.unwrap();
        assert_eq!(compiled.table_records.len(), 2);
        let passes = take_full_pass_counts_for_test();
        assert_eq!(passes.table_projection_derivations, 0,
            "rendering must reuse the exact admitted projection instead of deriving it again: {passes:#?}");
    }
}

#[test]
fn nested_tables_compile_to_ordered_flat_records_and_affect_the_semantic_key() {
    let compile = |nested_text, nested_table_class| {
        compile_json_with(
            nested_table_document(nested_text, nested_table_class),
            table_config(),
            true,
        )
        .value
        .expect("nested table compiles")
    };
    let first = compile("first", "shared-table");
    let same = compile("first", "shared-table");
    let changed = compile("changed", "shared-table");
    let unshared = compile("first", "other--table");

    let root_table_id = first
        .elements()
        .into_iter()
        .find_map(|element| match element {
            FfiViewerElement::Table { table_id } => Some(table_id),
            _ => None,
        })
        .expect("root has a table reference");
    let records = first.table_records();
    assert_eq!(records.len(), 2);
    assert!(records
        .windows(2)
        .all(|pair| pair[0].table_pos < pair[1].table_pos));
    assert_eq!(root_table_id, format!("t{}", records[0].table_pos));
    assert_eq!(records[0].attrs_key, records[1].attrs_key);
    assert_eq!(
        first.table_attributes().get(&records[0].attrs_key),
        Some(&"{\"class\":\"shared-table\"}".to_owned())
    );
    assert!(records[0].cells[0].elements.iter().any(|element| matches!(
        element,
        FfiViewerElement::Table { table_id }
            if table_id == &format!("t{}", records[1].table_pos)
    )));
    assert_eq!(first.semantic_key(), same.semantic_key());
    assert_ne!(first.semantic_key(), changed.semantic_key());
    assert!(
        first.retained_bytes_decimal().parse::<usize>().unwrap()
            < unshared.retained_bytes_decimal().parse::<usize>().unwrap(),
        "the shared attrs payload is retained once"
    );
}

#[test]
fn paragraph_images_compile_in_reading_order() {
    for content in [
        serde_json::json!([{"type": "image", "attrs": {"src": "https://example.test/a.png"}}]),
        serde_json::json!([
            {"type": "text", "text": "Before", "marks": [{"type": "bold"}]},
            {"type": "image", "attrs": {"src": "https://example.test/a.png"}},
            {"type": "text", "text": "After"}
        ]),
    ] {
        let result = compile_json(serde_json::json!({
            "type": "doc",
            "content": [{"type": "paragraph", "content": content}]
        }));
        assert!(result.error.is_none(), "{:?}", result.error);
        let compiled = result.value.unwrap();
        let elements = compiled.elements();
        let leaves: Vec<_> = elements
            .iter()
            .filter_map(|element| match element {
                FfiViewerElement::TextRun { text, .. } => Some(text.as_str()),
                FfiViewerElement::BlockAtom {
                    node_type,
                    attrs_json,
                    ..
                } => {
                    assert!(attrs_json.contains("https://example.test/a.png"));
                    Some(node_type.as_str())
                }
                _ => None,
            })
            .collect();
        if content.as_array().unwrap().len() == 1 {
            assert_eq!(leaves, ["image"]);
        } else {
            assert_eq!(leaves, ["Before", "image", "After"]);
            assert!(
                matches!(&elements[1], FfiViewerElement::TextRun { marks, .. } if !marks.is_empty())
            );
            assert!(matches!(&elements[2], FfiViewerElement::BlockEnd));
        }
        assert!(!compiled.is_empty());
    }
}

#[test]
fn paragraph_images_preserve_list_structure_and_can_be_hidden() {
    let document = serde_json::json!({
        "type": "doc",
        "content": [{"type": "bullet_list", "content": [{
            "type": "list_item", "content": [{"type": "paragraph", "content": [
                {"type": "image", "attrs": {"src": "https://example.test/a.png"}},
                {"type": "text", "text": "Caption"}
            ]}]
        }]}]
    });
    for enabled in [true, false] {
        let result = compile_json_with(document.clone(), local_config(), enabled);
        assert!(result.error.is_none(), "{:?}", result.error);
        let elements = result.value.unwrap().elements();
        assert!(elements.iter().any(|element| matches!(element,
            FfiViewerElement::TextRun { text, .. } if text == "Caption")));
        assert_eq!(
            elements.iter().any(|element| matches!(element,
            FfiViewerElement::BlockAtom { node_type, .. } if node_type == "image")),
            enabled
        );
    }
}

#[test]
fn paragraph_images_preserve_unknown_inline_nodes() {
    let result = compile_json(serde_json::json!({"type": "doc", "content": [{
        "type": "paragraph", "content": [
            {"type": "text", "text": "Before"},
            {"type": "futureInline", "attrs": {"label": "Unknown"}},
            {"type": "image", "attrs": {"src": "https://example.test/a.png"}},
            {"type": "text", "text": "After"}
        ]
    }]}));
    assert!(result.error.is_none(), "{:?}", result.error);
    let elements = result.value.unwrap().elements();
    assert!(elements.iter().any(|element| matches!(element,
        FfiViewerElement::InlineAtom { node_type, .. } if node_type == "__opaque_json")));
    assert!(elements.iter().any(|element| matches!(element,
        FfiViewerElement::BlockAtom { node_type, .. } if node_type == "image")));
}

#[test]
fn json_and_html_with_the_same_content_have_the_same_semantic_key() {
    let json = serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph", "content": [{"type": "text", "text": "Hello"}]}]
    });
    let from_json = compile_json(json).value.expect("JSON document compiles");
    let from_html = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Html,
        source: "<p>Hello</p>".into(),
        config_json: local_config(),
        images_enabled: true,
        mention_prefix: None,
    })
    .value
    .expect("HTML document compiles");

    assert_eq!(from_json.semantic_key(), from_html.semantic_key());
    assert_eq!(from_json.elements(), from_html.elements());
}

#[test]
fn equivalent_requests_produce_a_stable_semantic_key() {
    let document = serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph", "content": [{"type": "text", "text": "stable"}]}]
    });

    let first = compile_json(document.clone()).value.expect("first compile");
    let second = compile_json(document).value.expect("second compile");

    assert_eq!(first.semantic_key(), second.semantic_key());
}

#[test]
fn code_language_changes_the_viewer_semantic_key() {
    let code = |language: &str| {
        compile_json(serde_json::json!({
            "type": "doc",
            "content": [{
                "type": "codeBlock", "attrs": {"language": language},
                "content": [{"type": "text", "text": "value = 1"}]
            }]
        }))
        .value
        .expect("code compiles")
    };
    assert_ne!(code("rust").semantic_key(), code("python").semantic_key());
}

#[test]
fn starter_kit_code_content_compiles_with_the_builtin_schema() {
    let inline = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [{
                "type": "text",
                "marks": [{"type": "code", "attrs": {}}],
                "text": "inline"
            }]
        }]
    }));
    let block = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "codeBlock",
            "content": [{
                "type": "text",
                "marks": [{"type": "code", "attrs": {}}],
                "text": "block"
            }]
        }]
    }));

    let inline = inline
        .value
        .unwrap_or_else(|| panic!("inline code should compile: {:?}", inline.error));
    let block = block
        .value
        .unwrap_or_else(|| panic!("code block should compile: {:?}", block.error));

    assert!(inline.elements().iter().any(|element| matches!(
        element,
        FfiViewerElement::TextRun { text, marks }
            if text == "inline" && marks.iter().any(|mark| mark.mark_type == "code")
    )));
    assert!(matches!(
        block.elements().first(),
        Some(FfiViewerElement::BlockStart { node_type, .. }) if node_type == "codeBlock"
    ));
    assert!(block.elements().iter().any(|element| matches!(
        element,
        FfiViewerElement::TextRun { text, marks }
            if text == "block" && marks.iter().any(|mark| mark.mark_type == "code")
    )));
}

#[test]
fn changed_input_changes_the_semantic_key() {
    let first = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph", "content": [{"type": "text", "text": "first"}]}]
    }))
    .value
    .expect("first compile");
    let second = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph", "content": [{"type": "text", "text": "second"}]}]
    }))
    .value
    .expect("second compile");

    assert_ne!(first.semantic_key(), second.semantic_key());
}

#[test]
fn disabled_images_are_absent_from_the_compiled_document() {
    let document = serde_json::json!({
        "type": "doc",
        "content": [{"type": "image", "attrs": {"src": "https://example.test/a.png"}}]
    });
    let config = serde_json::json!({
        "initialization": {"type": "localEmpty"}
    });
    let result = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Json,
        source: document.to_string(),
        config_json: config.to_string(),
        images_enabled: false,
        mention_prefix: Some("@".into()),
    });
    let compiled = result.value.expect("compiled document");
    assert!(result.error.is_none());
    assert!(compiled.elements().iter().all(|element| {
        !matches!(element, FfiViewerElement::InlineAtom { node_type, .. } |
            FfiViewerElement::BlockAtom { node_type, .. } if node_type == "image")
    }));
}

#[test]
fn enabled_images_remain_semantically_non_empty() {
    let image_only = serde_json::json!({
        "type": "doc",
        "content": [{"type": "image", "attrs": {"src": "https://example.test/a.png"}}]
    });

    let compiled = compile_json(image_only)
        .value
        .expect("enabled image compiles");

    assert!(!compiled.is_empty());
}

#[test]
fn default_schema_rejects_an_empty_json_root() {
    let result = compile_json_with(
        serde_json::json!({"type": "doc", "content": []}),
        local_config(),
        false,
    );

    assert!(result.value.is_none());
    let error = result
        .error
        .expect("invalid root reports an admission error");
    assert_eq!(error.code, "DOCUMENT_INVALID");
    assert_eq!(
        error.message,
        "node 'doc' content [] does not match its content expression"
    );
}

#[test]
fn disabled_known_image_only_content_is_semantically_empty() {
    let image_only = serde_json::json!({
        "type": "doc",
        "content": [{"type": "image", "attrs": {"src": "https://example.test/a.png"}}]
    });
    let empty = serde_json::json!({"type": "doc", "content": []});
    let config = optional_image_schema_config();

    let hidden_image = compile_json_with(image_only, config.clone(), false)
        .value
        .expect("hidden image compiles");
    let empty_document = compile_json_with(empty, config, false)
        .value
        .expect("empty document compiles");

    assert!(hidden_image.elements().is_empty());
    assert!(hidden_image.is_empty());
    assert_eq!(hidden_image.elements(), empty_document.elements());
    assert_eq!(hidden_image.semantic_key(), empty_document.semantic_key());
    assert_eq!(hidden_image.is_empty(), empty_document.is_empty());
}

#[test]
fn disabled_images_preserve_empty_paragraph_semantics() {
    let empty_paragraph = serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph"}]
    });
    let empty_paragraph_and_image = serde_json::json!({
        "type": "doc",
        "content": [
            {"type": "paragraph"},
            {"type": "image", "attrs": {"src": "https://example.test/a.png"}}
        ]
    });

    let paragraph = compile_json_with(empty_paragraph, local_config(), false)
        .value
        .expect("empty paragraph compiles");
    let paragraph_and_hidden_image =
        compile_json_with(empty_paragraph_and_image, local_config(), false)
            .value
            .expect("empty paragraph and hidden image compile");

    assert!(paragraph.is_empty());
    assert_eq!(paragraph_and_hidden_image.elements(), paragraph.elements());
    assert_eq!(
        paragraph_and_hidden_image.semantic_key(),
        paragraph.semantic_key()
    );
    assert_eq!(paragraph_and_hidden_image.is_empty(), paragraph.is_empty());
}

#[test]
fn authored_zero_width_text_is_not_semantically_empty() {
    let authored_zero_width_text = serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [{"type": "text", "text": "\u{200B}"}]
        }]
    });

    let compiled = compile_json_with(authored_zero_width_text, local_config(), false)
        .value
        .expect("authored zero-width text compiles");

    assert!(!compiled.is_empty());
}

#[test]
fn reports_only_structurally_empty_trailing_text_blocks() {
    let trailing_empty_paragraphs = serde_json::json!({
        "type": "doc",
        "content": [
            {"type": "paragraph", "content": [{"type": "text", "text": "first"}]},
            {"type": "paragraph"},
            {"type": "paragraph", "content": [{"type": "text", "text": "second"}]},
            {"type": "paragraph"},
            {"type": "paragraph"}
        ]
    });
    let authored_zero_width_text = serde_json::json!({
        "type": "doc",
        "content": [
            {"type": "paragraph", "content": [{"type": "text", "text": "first"}]},
            {"type": "paragraph", "content": [{"type": "text", "text": "\u{200B}"}]}
        ]
    });

    let trailing = compile_json_with(trailing_empty_paragraphs, local_config(), true)
        .value
        .expect("trailing empty paragraphs compile");
    let authored = compile_json_with(authored_zero_width_text, local_config(), true)
        .value
        .expect("authored zero-width text compiles");

    assert_eq!(trailing.trailing_empty_text_block_count(), 2);
    assert_eq!(trailing.preferred_text_block_name(), "paragraph");
    assert_eq!(authored.trailing_empty_text_block_count(), 0);
}

#[test]
fn disabled_images_do_not_hide_empty_structural_containers() {
    let empty_blockquote = serde_json::json!({
        "type": "doc",
        "content": [{"type": "blockquote"}]
    });

    let compiled = compile_json_with(empty_blockquote, optional_image_schema_config(), false)
        .value
        .expect("empty blockquote compiles");

    assert!(!compiled.is_empty());
}

#[test]
fn disabled_images_omit_opaque_json_images_from_custom_schemas() {
    let result = compile_json_with(
        serde_json::json!({
            "type": "doc",
            "content": [{"type": "image", "attrs": {"src": "https://example.test/a.png"}}]
        }),
        no_image_schema_config(),
        false,
    );

    let compiled = result.value.expect("opaque JSON image compiles");
    assert!(result.error.is_none());
    assert!(compiled.elements().is_empty());
    assert!(compiled.is_empty());
}

#[test]
fn disabled_images_omit_opaque_html_images_from_custom_schemas() {
    let result = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Html,
        source: r#"<img src="https://example.test/a.png">"#.into(),
        config_json: no_image_schema_config(),
        images_enabled: false,
        mention_prefix: None,
    });

    let compiled = result.value.expect("opaque HTML image compiles");
    assert!(result.error.is_none());
    assert!(compiled.elements().is_empty());
    assert!(compiled.is_empty());
}

#[test]
fn empty_html_and_empty_json_paragraph_have_matching_viewer_semantics() {
    let empty_json = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph"}]
    }))
    .value
    .expect("empty JSON paragraph compiles");
    let empty_html = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Html,
        source: String::new(),
        config_json: local_config(),
        images_enabled: true,
        mention_prefix: None,
    })
    .value
    .expect("empty HTML compiles as an empty paragraph");

    assert_eq!(empty_html.elements(), empty_json.elements());
    assert_eq!(empty_html.semantic_key(), empty_json.semantic_key());
    assert_eq!(empty_html.is_empty(), empty_json.is_empty());
    assert!(empty_html.is_empty());
}

#[test]
fn opaque_inline_and_block_attrs_are_preserved_as_canonical_json() {
    let inline = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [{
                "type": "futureInline",
                "attrs": {"z": 2, "nested": {"b": true, "a": 1}}
            }]
        }]
    }))
    .value
    .expect("opaque inline compiles");
    let block = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "futureBlock",
            "attrs": {"z": 2, "nested": {"b": true, "a": 1}}
        }]
    }))
    .value
    .expect("opaque block compiles");

    let expected_inline = r#"{"opaque_placement":"inline","original_json":{"attrs":{"nested":{"a":1,"b":true},"z":2},"type":"futureInline"},"original_type":"futureInline"}"#;
    let expected_block = r#"{"opaque_placement":"block","original_json":{"attrs":{"nested":{"a":1,"b":true},"z":2},"type":"futureBlock"},"original_type":"futureBlock"}"#;
    assert!(inline.elements().iter().any(|element| {
        matches!(element, FfiViewerElement::InlineAtom { node_type, attrs_json, .. }
            if node_type == "__opaque_json" && attrs_json == expected_inline)
    }));
    assert!(block.elements().iter().any(|element| {
        matches!(element, FfiViewerElement::BlockAtom { node_type, attrs_json, .. }
            if node_type == "__opaque_json" && attrs_json == expected_block)
    }));
}

#[test]
fn opaque_attrs_change_compiled_elements_and_semantic_identity() {
    let red = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "futureBlock", "attrs": {"color": "red"}}]
    }))
    .value
    .expect("red opaque block compiles");
    let blue = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "futureBlock", "attrs": {"color": "blue"}}]
    }))
    .value
    .expect("blue opaque block compiles");

    assert_ne!(red.elements(), blue.elements());
    assert_ne!(red.semantic_key(), blue.semantic_key());
}

#[test]
fn viewer_canonicalizes_importable_mark_order_before_compilation() {
    let canonical = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph", "content": [{
            "type": "text",
            "text": "marked",
            "marks": [{"type": "bold"}, {"type": "italic"}]
        }]}]
    }))
    .value
    .expect("canonical marks compile");
    let out_of_order = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "paragraph", "content": [{
            "type": "text",
            "text": "marked",
            "marks": [{"type": "italic"}, {"type": "bold"}]
        }]}]
    }))
    .value
    .expect("importable mark order is canonicalized");

    assert_eq!(out_of_order.elements(), canonical.elements());
    assert_eq!(out_of_order.semantic_key(), canonical.semantic_key());
}

#[test]
fn declarative_mention_prefix_is_applied_to_mention_labels() {
    let document = serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [{"type": "mention", "attrs": {"label": "Ada"}}]
        }]
    });
    let result = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Json,
        source: document.to_string(),
        config_json: mention_config(),
        images_enabled: true,
        mention_prefix: Some("@".into()),
    });
    let compiled = result.value.expect("compiled document");

    assert!(compiled.elements().iter().any(|element| {
        matches!(element, FfiViewerElement::InlineAtom { node_type, label, .. }
            if node_type == "mention" && label == "@Ada")
    }));
}

#[test]
fn elements_preserve_blocks_text_marks_and_atoms() {
    let document = serde_json::json!({
        "type": "doc",
        "content": [
            {"type": "paragraph", "content": [
                {"type": "text", "text": "linked", "marks": [{"type": "link", "attrs": {"href": "https://example.test"}}]},
                {"type": "hard_break"}
            ]},
            {"type": "horizontal_rule"},
            {"type": "image", "attrs": {"src": "https://example.test/a.png"}}
        ]
    });
    let compiled = compile_json(document).value.expect("compiled document");
    let elements = compiled.elements();

    assert!(
        matches!(elements.first(), Some(FfiViewerElement::BlockStart { node_type, .. }) if node_type == "paragraph")
    );
    assert!(elements.iter().any(|element| matches!(element,
        FfiViewerElement::TextRun { text, marks } if text == "linked" && marks.iter().any(|mark| mark.mark_type == "link" && mark.attrs_json == r#"{"href":"https://example.test"}"#)
    )));
    assert!(elements.iter().any(|element| matches!(element,
        FfiViewerElement::InlineAtom { node_type, .. } if node_type == "hard_break"
    )));
    assert!(elements.iter().any(|element| matches!(element,
        FfiViewerElement::BlockAtom { node_type, .. } if node_type == "horizontal_rule"
    )));
    assert!(elements.iter().any(|element| matches!(element,
        FfiViewerElement::BlockAtom { node_type, .. } if node_type == "image"
    )));
}

#[test]
fn malformed_source_returns_a_structured_error() {
    let result = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Json,
        source: "{not json}".into(),
        config_json: local_config(),
        images_enabled: true,
        mention_prefix: None,
    });

    assert!(result.value.is_none());
    assert!(result.error.is_some());
}

#[test]
fn configured_resource_limits_apply_to_viewer_source() {
    let config = serde_json::json!({
        "initialization": {"type": "localEmpty"},
        "limits": {"resource": {"maxInputBytes": 32}}
    });
    let result = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Html,
        source: format!("<p>{}</p>", "x".repeat(64)),
        config_json: config.to_string(),
        images_enabled: true,
        mention_prefix: None,
    });

    assert!(result.value.is_none());
    assert!(result.error.is_some());
}

#[test]
fn viewer_rejects_reserved_opaque_json_forgery_like_editor_import() {
    let result = compile_json(serde_json::json!({
        "type": "doc",
        "content": [{"type": "__opaque", "attrs": {"html_tag": "span"}}]
    }));

    let error = result.error.expect("reserved opaque JSON must reject");
    assert!(result.value.is_none());
    assert_eq!(error.code, "CODEC_INVARIANT_FAILED");
}

#[test]
fn viewer_enforces_editor_derived_output_limit() {
    let config = serde_json::json!({
        "initialization": {"type": "localEmpty"},
        "limits": {"editing": {"maxDerivedOutputBytes": 1}}
    });
    let result = compile_json_with(
        serde_json::json!({
            "type": "doc",
            "content": [{"type": "paragraph", "content": [{"type": "text", "text": "x"}]}]
        }),
        config.to_string(),
        true,
    );

    let error = result.error.expect("derived-output limit must reject");
    assert!(result.value.is_none());
    assert_eq!(error.code, "DOCUMENT_LIMIT_EXCEEDED");
    assert_eq!(
        error.details_json.as_deref(),
        Some(r#"{"field":"maxDerivedOutputBytes"}"#)
    );
}

#[test]
fn viewer_reuses_import_validation_for_the_render_cache() {
    use crate::yrs_engine::observability::{
        reset_full_pass_counts_for_test, take_full_pass_counts_for_test,
    };
    const ROWS: usize = 1000;
    const COLUMNS: usize = 20;
    let source =
        crate::test_support::large_table_fixture::plain_table_document(ROWS, COLUMNS).to_string();
    reset_full_pass_counts_for_test();
    let result = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Json,
        source,
        config_json: table_config(),
        images_enabled: true,
        mention_prefix: None,
    });
    assert!(result.error.is_none(), "{:?}", result.error);
    let counts = take_full_pass_counts_for_test();
    assert_eq!(counts.document_validations, 1, "{counts:#?}");
    assert_eq!(
        counts.canonical_projections, 0,
        "a viewer needs no retained canonical JSON: {counts:#?}"
    );
    assert_eq!(counts.render_limit_tree_scans, 0, "{counts:#?}");
    assert_eq!(counts.table_projection_derivations, 0, "{counts:#?}");
}

#[test]
fn plain_table_viewer_avoids_document_value_deserialization() {
    use crate::yrs_engine::observability::{
        reset_full_pass_counts_for_test, take_full_pass_counts_for_test,
    };
    const ROWS: usize = 1000;
    const COLUMNS: usize = 20;
    let request = FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Json,
        source: crate::test_support::large_table_fixture::plain_table_document(ROWS, COLUMNS)
            .to_string(),
        config_json: table_config(),
        images_enabled: true,
        mention_prefix: None,
    };
    reset_full_pass_counts_for_test();
    let actual = viewer_compile(request.clone());
    let actual_values = take_full_pass_counts_for_test().json_value_deserializations;
    reset_full_pass_counts_for_test();
    let expected = crate::serialize::json_in::with_legacy_json_for_test(|| viewer_compile(request));
    let expected_values = take_full_pass_counts_for_test().json_value_deserializations;
    assert!(actual.error.is_none(), "{:?}", actual.error);
    assert!(expected.error.is_none(), "{:?}", expected.error);
    assert_eq!(
        actual_values + 1,
        expected_values,
        "eligible viewer content must avoid exactly its document Value tree"
    );
    assert_viewer_documents_equal(actual.value.unwrap(), expected.value.unwrap());
}

fn assert_viewer_documents_equal(
    actual: std::sync::Arc<super::ViewerCompiledDocument>,
    expected: std::sync::Arc<super::ViewerCompiledDocument>,
) {
    assert_eq!(actual.table_attributes, expected.table_attributes);
    assert_eq!(actual.semantic_key, expected.semantic_key);
    assert_eq!(actual.elements, expected.elements);
    assert_eq!(actual.table_records, expected.table_records);
    assert_eq!(actual.is_empty, expected.is_empty);
    assert_eq!(
        actual.preferred_text_block_name,
        expected.preferred_text_block_name
    );
    assert_eq!(
        actual.trailing_empty_text_block_count,
        expected.trailing_empty_text_block_count
    );
    assert_eq!(actual.retained_bytes, expected.retained_bytes);
}

#[test]
fn compact_viewer_json_preserves_complete_output_and_error_precedence() {
    let sources = [
        r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"a\n\uD83E\uDD80"}]}]}"#,
        r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"rich","marks":[{"type":"bold"}]}]}]}"#,
        r#"{"type":"doc","content":[{"type":"future","extra":{"nested":[null]}}]}"#,
        r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":null,"text":"last wins"}]}]}"#,
        r#"{"type":"doc","content":[{"type":"paragraph","content":null}]}"#,
        r#"{"type":"doc","content":[{"type":"paragraph"}]} trailing"#,
    ];
    for source in sources {
        for limits in [
            serde_json::json!({}),
            serde_json::json!({"resource":{"maxInputBytes":source.len() - 1}}),
            serde_json::json!({"resource":{"maxDocumentNodes":2}}),
            serde_json::json!({"resource":{"maxDocumentDepth":2}}),
            serde_json::json!({"editing":{"maxDerivedOutputBytes":1}}),
        ] {
            let request = FfiViewerCompileRequest {
                source_kind: FfiViewerSourceKind::Json,
                source: source.into(),
                config_json: serde_json::json!({
                    "initialization":{"type":"localEmpty"}, "limits":limits,
                })
                .to_string(),
                images_enabled: true,
                mention_prefix: None,
            };
            let actual = viewer_compile(request.clone());
            let expected =
                crate::serialize::json_in::with_legacy_json_for_test(|| viewer_compile(request));
            assert_eq!(
                actual.error, expected.error,
                "source {source}; limits {limits}"
            );
            match (actual.value, expected.value) {
                (Some(actual), Some(expected)) => assert_viewer_documents_equal(actual, expected),
                (None, None) => assert!(actual.error.is_some()),
                _ => panic!("viewer success parity for source {source}; limits {limits}"),
            }
        }
    }
}

#[test]
fn compiled_viewer_exposes_custom_text_block_roles_for_empty_leaves() {
    let config = serde_json::json!({"schema":{"nodes":[{"name":"doc","content":"block+","role":"doc"},{"name":"body","content":"inline*","group":"block","role":"textBlock","htmlTag":"p"},{"name":"customTitle","content":"inline*","group":"block","role":"textBlock","htmlTag":"h2"},{"name":"quote","content":"block+","group":"block","role":"block","htmlTag":"blockquote"},{"name":"text","group":"inline","role":"text"}],"marks":[]},"initialization":{"type":"localEmpty"}});
    let result = viewer_compile(FfiViewerCompileRequest {
        source_kind: FfiViewerSourceKind::Html,
        source: "<h2></h2>".into(),
        config_json: config.to_string(),
        images_enabled: true,
        mention_prefix: None,
    });
    let document = result.value.expect("custom text-block schema compiles");
    assert_eq!(
        document.text_block_names(),
        vec!["body", "customTitle"],
        "only schema-declared text blocks identify empty leaves"
    );
}

fn inline_tag_table_config() -> String {
    let mut config: serde_json::Value = serde_json::from_str(&table_config()).unwrap();
    config["schema"]["nodes"]
        .as_array_mut()
        .expect("the table schema declares its nodes")
        .push(inline_tag_node_spec_json());
    config.to_string()
}

fn tag_doc_with_id(id: u64) -> serde_json::Value {
    let mut document = tag_doc_json();
    for node in document["content"][0]["content"]
        .as_array_mut()
        .expect("the tag document paragraph has content")
    {
        if node["type"] == INLINE_TAG_NODE {
            node["attrs"][TAG_ID_ATTR] = serde_json::json!(id);
        }
    }
    document
}

fn compile_tag_doc(document: serde_json::Value) -> std::sync::Arc<super::ViewerCompiledDocument> {
    let config = serde_json::json!({
        "schema": inline_tag_schema_json(),
        "initialization": {"type": "localEmpty"}
    });
    let result = compile_json_with(document, config.to_string(), true);
    assert!(result.error.is_none(), "{:#?}", result.error);
    result.value.expect("the tag document compiles")
}

fn tag_doc_inline_node_elements(doc_pos: u32) -> Vec<FfiViewerElement> {
    vec![
        FfiViewerElement::InlineNodeStart {
            node_type: INLINE_TAG_NODE.to_owned(),
            doc_pos,
            attrs_json: serde_json::json!({ TAG_ID_ATTR: TAG_DOC_TAG_ID }).to_string(),
            text: crate::render::INLINE_NODE_START_EDGE.to_owned(),
        },
        FfiViewerElement::TextRun {
            text: TAG_DOC_NODE_TEXT.to_owned(),
            marks: Vec::new(),
        },
        FfiViewerElement::InlineNodeEnd {
            text: crate::render::INLINE_NODE_END_EDGE.to_owned(),
        },
    ]
}

fn inline_node_elements(elements: &[FfiViewerElement]) -> &[FfiViewerElement] {
    let start = elements
        .iter()
        .position(|element| matches!(element, FfiViewerElement::InlineNodeStart { .. }))
        .unwrap_or_else(|| panic!("no inline node start in {elements:#?}"));
    let end = elements
        .iter()
        .position(|element| matches!(element, FfiViewerElement::InlineNodeEnd { .. }))
        .unwrap_or_else(|| panic!("no inline node end in {elements:#?}"));
    &elements[start..=end]
}

#[test]
fn viewer_compiles_inline_node_elements() {
    let compiled = compile_tag_doc(tag_doc_json());
    let elements = compiled.elements();
    assert_eq!(
        inline_node_elements(&elements),
        tag_doc_inline_node_elements(TAG_DOC_NODE_POSITION),
        "{elements:#?}"
    );
    let texts = elements
        .iter()
        .filter_map(|element| match element {
            FfiViewerElement::TextRun { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect::<Vec<_>>();
    assert_eq!(
        texts,
        [
            TAG_DOC_TEXT_BEFORE_NODE,
            TAG_DOC_NODE_TEXT,
            TAG_DOC_TEXT_AFTER_NODE
        ],
        "the node edges are not text runs: {elements:#?}"
    );
}

#[test]
fn viewer_semantic_key_differs_when_only_node_attrs_differ() {
    let original = compile_tag_doc(tag_doc_with_id(TAG_DOC_TAG_ID));
    let same = compile_tag_doc(tag_doc_with_id(TAG_DOC_TAG_ID));
    let changed = compile_tag_doc(tag_doc_with_id(TAG_DOC_TAG_ID + 1));
    assert_eq!(original.semantic_key(), same.semantic_key());
    assert_ne!(
        original.semantic_key(),
        changed.semantic_key(),
        "original {:#?}\nchanged {:#?}",
        original.elements(),
        changed.elements()
    );
}

#[test]
fn viewer_table_cell_keeps_inline_node_elements() {
    const CELL_OPEN_TOKEN: u32 = 1;
    let paragraph = tag_doc_json()["content"][0].take();
    let document = serde_json::json!({
        "type": "doc",
        "content": [{
            "type": "table",
            "content": [{
                "type": "table_row",
                "content": [{"type": "table_cell", "content": [paragraph]}]
            }]
        }]
    });
    let result = compile_json_with(document, inline_tag_table_config(), true);
    assert!(result.error.is_none(), "{:#?}", result.error);
    let compiled = result.value.expect("the tagged table compiles");
    let records = compiled.table_records();
    let cell = &records[0].cells[0];
    assert_eq!(
        inline_node_elements(&cell.elements),
        tag_doc_inline_node_elements(cell.source_pos + CELL_OPEN_TOKEN + TAG_DOC_NODE_POSITION),
        "{cell:#?}"
    );
}
