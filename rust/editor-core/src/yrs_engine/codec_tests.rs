use super::{
    actual_marks_equal, any_matches_json, any_to_json_bounded, attrs_to_marks,
    insert_prepared_nodes, marks_to_attrs, prepare_xml_nodes,
    take_json_projection_materialization_count_for_test, YrsDocumentCodec,
};
use crate::boundary::ResourceLimits;
use crate::schema::presets::tiptap_schema;
use crate::schema::Schema;
use serde_json::{json, Value};
use yrs::types::text::{Text, YChange};
use yrs::types::xml::{
    Xml, XmlElementPrelim, XmlFragment, XmlFragmentPrelim, XmlIn, XmlTextPrelim,
};
use yrs::types::Attrs;
use yrs::{Any, ArrayPrelim};
use yrs::{Doc, OffsetKind, Options, ReadTxn, Transact, WriteTxn};

fn utf16_doc() -> Doc {
    let options = Options {
        offset_kind: OffsetKind::Utf16,
        ..Default::default()
    };
    Doc::with_options(options)
}

fn empty_json(document_root_type: &str) -> Value {
    json!({
        "type": document_root_type,
        "content": [],
    })
}

fn round_trip(next: Value) -> Value {
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let doc = utf16_doc();
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        codec
            .apply_json(&fragment, &mut txn, &empty_json("doc"), &next)
            .unwrap();
    }
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    codec.read_json(&fragment, &txn).unwrap()
}

#[test]
fn task_checked_attributes_are_native_yjs_booleans_in_both_directions() {
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    for checked in [true, false] {
        let next = json!({ "type": "doc", "content": [{
            "type": "taskList", "content": [{
                "type": "taskItem", "attrs": { "checked": checked },
                "content": [{ "type": "paragraph" }]
            }]
        }] });
        let doc = utf16_doc();
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        codec
            .apply_json(&fragment, &mut txn, &empty_json("doc"), &next)
            .unwrap();
        let list = fragment.get(&txn, 0).unwrap().into_xml_element().unwrap();
        let item = list.get(&txn, 0).unwrap().into_xml_element().unwrap();
        assert_eq!(
            item.get_attribute(&txn, "checked"),
            Some(yrs::Out::Any(Any::Bool(checked)))
        );
        // Mirror y-prosemirror changing an XmlElement attribute on the web.
        item.insert_attribute(&mut txn, "checked", Any::Bool(!checked));
        let read = codec.read_json(&fragment, &txn).unwrap();
        let value = &read["content"][0]["content"][0]["attrs"]["checked"];
        assert_eq!(
            value.as_bool(),
            Some(!checked),
            "checked must remain a JSON boolean: {read}"
        );
    }
}

#[test]
fn custom_json_projection_round_trips_through_yrs() {
    let schema = Schema::from_json(&json!({
        "nodes": [
            { "name": "doc", "content": "block+", "role": "doc" },
            {
                "name": "info-box", "content": "inline*", "group": "block callout",
                "role": "textBlock", "htmlTag": "aside-info",
                "attrs": { "level": { "default": 0 } },
                "json": { "type": "callout", "attrs": { "tone": "info" } }
            },
            { "name": "text", "content": "", "group": "inline", "role": "text" }
        ],
        "marks": []
    }))
    .unwrap();
    let next = json!({
        "type": "doc",
        "content": [{
            "type": "callout",
            "attrs": { "tone": "info", "level": 7.0 },
            "content": [{ "type": "text", "text": "Projected" }]
        }]
    });
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let doc = utf16_doc();
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        codec
            .apply_json(&fragment, &mut txn, &empty_json("doc"), &next)
            .unwrap();
    }
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    assert_eq!(codec.read_json(&fragment, &txn).unwrap(), next);
    assert!(codec
        .matches_validated_json_with_lookup(&fragment, &txn, &next)
        .0
        .unwrap());

    let malformed = utf16_doc();
    {
        let mut txn = malformed.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        let callout = fragment.push_back(&mut txn, XmlElementPrelim::empty("callout"));
        callout.push_back(&mut txn, XmlTextPrelim::new("Projected"));
    }
    let txn = malformed.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    assert!(!codec
        .matches_validated_json_with_lookup(&fragment, &txn, &next)
        .0
        .unwrap());
}

#[test]
fn ordinary_numeric_attrs_match_a_json_number_of_the_same_value() {
    assert!(any_matches_json(&Any::from(2.0), Some(&json!(2))));
    assert!(any_matches_json(&Any::from(2_i64), Some(&json!(2.0))));
    assert!(!any_matches_json(&Any::from(2.5), Some(&json!(2))));
    assert!(!any_matches_json(&Any::from(3.0), Some(&json!(2))));
}

#[test]
fn numeric_projection_preserves_integer_precision_and_nonfinite_nulls() {
    const FIRST_INEXACT_INTEGER: i64 = (1_i64 << 53) + 1;
    let limits = ResourceLimits::default();
    for (value, expected) in [
        (Any::from(i64::MIN), json!(i64::MIN)),
        (Any::from(i64::MAX), json!(i64::MAX)),
        (
            Any::from(FIRST_INEXACT_INTEGER),
            json!(FIRST_INEXACT_INTEGER),
        ),
        (Any::from(2.5), json!(2.5)),
        (Any::from(f64::NAN), Value::Null),
        (Any::from(f64::INFINITY), Value::Null),
        (Any::from(f64::NEG_INFINITY), Value::Null),
    ] {
        assert_eq!(
            any_to_json_bounded(&value, &limits).unwrap(),
            expected,
            "{value:?}"
        );
        assert!(any_matches_json(&value, Some(&expected)), "{value:?}");
    }
    assert!(!any_matches_json(
        &Any::from(FIRST_INEXACT_INTEGER),
        Some(&json!(FIRST_INEXACT_INTEGER as f64)),
    ));
    assert!(!any_matches_json(
        &Any::from(i64::MAX),
        Some(&json!(i64::MAX as f64)),
    ));
}

#[test]
fn legacy_heading_resolution_precedes_a_native_heading_node() {
    let schema = Schema::from_json(&json!({
        "nodes": [
            { "name": "doc", "content": "block+", "role": "doc" },
            { "name": "heading", "content": "inline*", "group": "block", "role": "textBlock" },
            { "name": "h2", "content": "inline*", "group": "block", "role": "textBlock" },
            { "name": "text", "content": "", "group": "inline", "role": "text" }
        ],
        "marks": []
    }))
    .unwrap();
    let doc = utf16_doc();
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        let heading = fragment.push_back(&mut txn, XmlElementPrelim::empty("heading"));
        heading.insert_attribute(&mut txn, "level", Any::from(2_i64));
    }
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    assert_eq!(
        YrsDocumentCodec::new(&schema, &ResourceLimits::default())
            .read_json(&fragment, &txn)
            .unwrap(),
        json!({ "type": "doc", "content": [{ "type": "h2" }] })
    );
}

#[test]
fn unresolved_legacy_heading_does_not_fall_back_to_a_native_heading_node() {
    let schema = Schema::from_json(&json!({
        "nodes": [
            { "name": "doc", "content": "block+", "role": "doc" },
            { "name": "heading", "content": "inline*", "group": "block", "role": "textBlock" },
            { "name": "text", "content": "", "group": "inline", "role": "text" }
        ],
        "marks": []
    }))
    .unwrap();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let doc = utf16_doc();
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        let heading = fragment.push_back(&mut txn, XmlElementPrelim::empty("heading"));
        heading.insert_attribute(&mut txn, "level", Any::from(2_i64));
    }
    let expected = json!({ "type": "doc", "content": [{ "type": "h2" }] });
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();

    assert_eq!(codec.read_json(&fragment, &txn).unwrap(), expected);
    assert!(codec
        .matches_validated_json_with_lookup(&fragment, &txn, &expected)
        .0
        .unwrap());
}

#[test]
fn projected_native_wire_attributes_must_match_their_canonical_values() {
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let doc = utf16_doc();
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        let heading = fragment.push_back(&mut txn, XmlElementPrelim::empty("h2"));
        heading.insert_attribute(&mut txn, "level", Any::from(3_i64));
    }
    let expected = json!({
        "type": "doc",
        "content": [{ "type": "heading", "attrs": { "level": 2 } }]
    });
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();

    assert_eq!(codec.read_json(&fragment, &txn).unwrap(), expected);
    assert!(!codec
        .matches_validated_json_with_lookup(&fragment, &txn, &expected)
        .0
        .unwrap());
}

#[test]
fn legacy_heading_alias_drops_synthetic_level_before_unrelated_projection() {
    let schema = Schema::from_json(&json!({
        "nodes": [
            { "name": "doc", "content": "block+", "role": "doc" },
            {
                "name": "h2", "content": "inline*", "group": "block", "role": "textBlock",
                "json": { "type": "callout", "attrs": { "tone": "info" } }
            },
            { "name": "text", "content": "", "group": "inline", "role": "text" }
        ],
        "marks": []
    }))
    .unwrap();
    let limits = ResourceLimits::default();
    let codec = YrsDocumentCodec::new(&schema, &limits);
    let doc = utf16_doc();
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_or_insert_xml_fragment("prosemirror");
        let heading = fragment.push_back(&mut txn, XmlElementPrelim::empty("heading"));
        heading.insert_attribute(&mut txn, "level", Any::from(2_i64));
    }
    let expected = json!({
        "type": "doc",
        "content": [{ "type": "callout", "attrs": { "tone": "info" } }]
    });
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();

    assert_eq!(codec.read_json(&fragment, &txn).unwrap(), expected);
    assert!(codec
        .matches_validated_json_with_lookup(&fragment, &txn, &expected)
        .0
        .unwrap());
}

include!("codec_tests/json_matching.rs");

include!("codec_tests/roundtrip_limits.rs");

include!("codec_tests/model_preparation.rs");

include!("codec_tests/chained_insertion.rs");

include!("codec_tests/numeric_wire_types.rs");
