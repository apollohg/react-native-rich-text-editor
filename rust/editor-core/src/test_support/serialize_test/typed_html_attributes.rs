const TICKET_NODE: &str = "ticket";
const SECTION_NODE: &str = "section";
const SECTION_ORDER_ATTR: &str = "data-order";
const NUMBER_OR_NULL: &str = "number|null";
const BOOLEAN_OR_NULL: &str = "boolean|null";
const STRING_OR_NULL: &str = "string|null";
const NUMBER_ONLY: &str = "number";
const DECLARED_PRIORITY_DEFAULT: i64 = 3;

fn typed_attr(validate: Option<&str>, default: serde_json::Value) -> serde_json::Value {
    match validate {
        Some(validate) => serde_json::json!({ "default": default, "validate": validate }),
        None => serde_json::json!({ "default": default }),
    }
}

fn ticket_schema_json(declare_types: bool) -> serde_json::Value {
    let declared = |validate: &'static str| declare_types.then_some(validate);
    serde_json::json!({
        "nodes": [
            { "name": "doc", "content": "block+", "role": "doc" },
            { "name": "paragraph", "content": "text*", "group": "block", "role": "textBlock", "htmlTag": "p" },
            { "name": "text", "content": "", "role": "text" },
            {
                "name": TICKET_NODE, "content": "", "group": "block", "role": "block", "isVoid": true,
                "attrs": {
                    "id": typed_attr(declared(NUMBER_OR_NULL), serde_json::Value::Null),
                    "done": typed_attr(declared(BOOLEAN_OR_NULL), serde_json::Value::Null),
                    "parent": typed_attr(declared(NUMBER_OR_NULL), serde_json::Value::Null),
                    "label": typed_attr(declared(STRING_OR_NULL), serde_json::Value::Null),
                    "priority": typed_attr(declared(NUMBER_ONLY), serde_json::json!(DECLARED_PRIORITY_DEFAULT))
                },
                "html": {
                    "tag": "div",
                    "staticAttrs": { "data-type": TICKET_NODE },
                    "attrMap": {
                        "id": "data-id",
                        "done": "data-done",
                        "parent": "data-parent",
                        "label": "data-label",
                        "priority": "data-priority"
                    }
                }
            },
            {
                "name": SECTION_NODE, "content": "paragraph+", "group": "block", "role": "block",
                "htmlTag": SECTION_NODE,
                "attrs": { SECTION_ORDER_ATTR: typed_attr(declared(NUMBER_OR_NULL), serde_json::Value::Null) }
            }
        ],
        "marks": []
    })
}

fn ticket_schema(declare_types: bool) -> Schema {
    Schema::from_json(&ticket_schema_json(declare_types)).unwrap()
}

fn ticket_document() -> serde_json::Value {
    serde_json::json!({
        "type": "doc",
        "content": [
            {
                "type": TICKET_NODE,
                "attrs": { "id": 7, "done": true, "parent": 12, "label": "7", "priority": 5 }
            },
            {
                "type": TICKET_NODE,
                "attrs": { "id": null, "done": false, "parent": null, "label": "", "priority": 0 }
            },
            {
                "type": SECTION_NODE,
                "attrs": { SECTION_ORDER_ATTR: 2 },
                "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "x" }] }]
            }
        ]
    })
}

fn html_round_trip(schema: &Schema, source: &serde_json::Value) -> (String, serde_json::Value) {
    let document = from_prosemirror_json(source, schema, UnknownTypeMode::Error).unwrap();
    let html = to_html(&document, schema);
    let reparsed = from_html(&html, schema, &default_opts()).unwrap();
    DocumentValidator::validate(&reparsed, schema, &ResourceLimits::default())
        .unwrap_or_else(|error| panic!("re-imported HTML must stay valid: {error:?} from {html}"));
    (html, to_prosemirror_json(&reparsed, schema))
}

fn imported_ticket_attrs(schema: &Schema, attributes: &str) -> serde_json::Value {
    let html = format!("<div data-type=\"{TICKET_NODE}\" {attributes}></div>");
    let document = from_html(&html, schema, &default_opts()).unwrap();
    DocumentValidator::validate(&document, schema, &ResourceLimits::default())
        .unwrap_or_else(|error| panic!("imported HTML must stay valid: {error:?} from {html}"));
    effective_ticket_attrs(schema, &document, &html)
}

fn effective_ticket_attrs(schema: &Schema, document: &Document, source: &str) -> serde_json::Value {
    let stored = document.root().child(0).unwrap().attrs();
    let declared = &schema.node(TICKET_NODE).unwrap().attrs;
    assert!(
        stored.keys().all(|name| declared.contains_key(name)),
        "{source} stored undeclared attributes {stored:?}"
    );
    let effective = declared
        .iter()
        .map(|(name, spec)| {
            let value = stored.get(name).or(spec.default.as_ref()).cloned();
            (name.clone(), value.unwrap_or(serde_json::Value::Null))
        })
        .collect::<serde_json::Map<_, _>>();
    println!("{source} stored {stored:?}, effective {effective:?}");
    serde_json::Value::Object(effective)
}

fn assert_integer(value: &serde_json::Value, context: &str) {
    let serde_json::Value::Number(number) = value else {
        panic!("{context}: expected a number, got {value}");
    };
    assert!(
        number.is_i64() || number.is_u64(),
        "{context}: a whole number must be stored as an integer, got float {number}"
    );
}

fn assert_round_tripped_attrs(
    round_tripped: &serde_json::Value,
    expected: &serde_json::Value,
    html: &str,
) {
    for (index, expected_node) in expected["content"].as_array().unwrap().iter().enumerate() {
        for (name, expected_value) in expected_node["attrs"].as_object().unwrap() {
            assert_eq!(
                &round_tripped["content"][index]["attrs"][name], expected_value,
                "node {index} attribute {name:?} after the round trip of {html}"
            );
        }
    }
}

#[test]
fn declared_attribute_types_survive_an_html_round_trip() {
    let schema = ticket_schema(true);
    let source = ticket_document();
    let (html, round_tripped) = html_round_trip(&schema, &source);
    println!("typed html: {html}\ntyped json: {round_tripped}");

    assert_round_tripped_attrs(&round_tripped, &source, &html);
    assert_integer(&round_tripped["content"][0]["attrs"]["id"], "mapped id");
    assert_integer(
        &round_tripped["content"][0]["attrs"]["parent"],
        "mapped parent",
    );
    assert_integer(
        &round_tripped["content"][0]["attrs"]["priority"],
        "mapped priority",
    );
    assert_integer(
        &round_tripped["content"][2]["attrs"][SECTION_ORDER_ATTR],
        "unmapped section order",
    );
}

#[test]
fn undeclared_attribute_types_keep_importing_html_values_as_strings() {
    let schema = ticket_schema(false);
    let (html, round_tripped) = html_round_trip(&schema, &ticket_document());
    println!("untyped html: {html}\nuntyped json: {round_tripped}");

    let expected = serde_json::json!({
        "content": [
            {
                "attrs": { "id": "7", "done": "true", "parent": "12", "label": "7", "priority": 5 }
            },
            {
                "attrs": { "id": null, "done": "false", "parent": null, "label": "", "priority": 0 }
            },
            { "attrs": { SECTION_ORDER_ATTR: "2" } }
        ]
    });
    assert_round_tripped_attrs(&round_tripped, &expected, &html);
}

#[test]
fn whole_html_numbers_import_as_integers_and_fractions_stay_fractional() {
    let schema = ticket_schema(true);
    for raw in ["7", "7.0", "7e0", "70e-1", " 7 "] {
        let attrs = imported_ticket_attrs(&schema, &format!("data-id=\"{raw}\""));
        assert_eq!(attrs["id"], serde_json::json!(7), "data-id={raw:?}");
        assert_integer(&attrs["id"], &format!("data-id={raw:?}"));
    }
    for (raw, expected) in [
        ("-3", serde_json::json!(-3)),
        ("-0", serde_json::json!(0)),
        ("7.5", serde_json::json!(7.5)),
        (
            "9007199254740991",
            serde_json::json!(9_007_199_254_740_991_i64),
        ),
        (
            "-9007199254740991",
            serde_json::json!(-9_007_199_254_740_991_i64),
        ),
        ("-1234567.0", serde_json::json!(-1_234_567_i64)),
    ] {
        let attrs = imported_ticket_attrs(&schema, &format!("data-id=\"{raw}\""));
        assert_eq!(attrs["id"], expected, "data-id={raw:?}");
    }
}

#[test]
fn declared_booleans_strings_and_null_import_with_their_types() {
    let schema = ticket_schema(true);
    let attrs = imported_ticket_attrs(
        &schema,
        "data-id=\"null\" data-done=\"false\" data-label=\"42\" data-parent=\"12\"",
    );

    assert_eq!(attrs["id"], serde_json::Value::Null);
    assert_eq!(attrs["done"], serde_json::json!(false));
    assert_eq!(attrs["label"], serde_json::json!("42"));
    assert_eq!(attrs["parent"], serde_json::json!(12));
}

#[test]
fn unparseable_declared_html_values_fall_back_to_the_attribute_default() {
    let schema = ticket_schema(true);
    for (attributes, name, expected) in [
        ("data-id=\"abc\"", "id", serde_json::Value::Null),
        ("data-id=\"\"", "id", serde_json::Value::Null),
        ("data-id=\"true\"", "id", serde_json::Value::Null),
        ("data-id=\"07\"", "id", serde_json::Value::Null),
        ("data-id=\"[7]\"", "id", serde_json::Value::Null),
        (
            "data-id=\"9007199254740993\"",
            "id",
            serde_json::Value::Null,
        ),
        (
            "data-id=\"9007199254740993.0\"",
            "id",
            serde_json::Value::Null,
        ),
        (
            "data-id=\"9007199254740992\"",
            "id",
            serde_json::Value::Null,
        ),
        (
            "data-id=\"-9007199254740993\"",
            "id",
            serde_json::Value::Null,
        ),
        ("data-id=\"1e300\"", "id", serde_json::Value::Null),
        (
            "data-id=\"18446744073709551615\"",
            "id",
            serde_json::Value::Null,
        ),
        ("data-done=\"yes\"", "done", serde_json::Value::Null),
        ("data-done=\"1\"", "done", serde_json::Value::Null),
        (
            "data-priority=\"high\"",
            "priority",
            serde_json::json!(DECLARED_PRIORITY_DEFAULT),
        ),
        (
            "data-priority=\"null\"",
            "priority",
            serde_json::json!(DECLARED_PRIORITY_DEFAULT),
        ),
    ] {
        let attrs = imported_ticket_attrs(&schema, attributes);
        assert_eq!(
            attrs[name], expected,
            "{attributes} must fall back to the default"
        );
    }
}

#[test]
fn attributes_declared_with_type_share_the_validate_import_rules() {
    let mut json = ticket_schema_json(true);
    json["nodes"][3]["attrs"]["priority"] =
        serde_json::json!({ "type": NUMBER_ONLY, "default": DECLARED_PRIORITY_DEFAULT });
    let schema = Schema::from_json(&json).unwrap();

    let whole = imported_ticket_attrs(&schema, "data-priority=\"7.0\"");
    assert_eq!(whole["priority"], serde_json::json!(7));
    assert_integer(&whole["priority"], "type number priority");
    let unparseable = imported_ticket_attrs(&schema, "data-priority=\"high\"");
    assert_eq!(
        unparseable["priority"],
        serde_json::json!(DECLARED_PRIORITY_DEFAULT)
    );
}

#[test]
fn unparseable_declared_values_outside_the_attr_map_fall_back_to_the_default() {
    let schema = ticket_schema(true);
    let html = format!("<section {SECTION_ORDER_ATTR}=\"first\"><p>x</p></section>");
    let document = from_html(&html, &schema, &default_opts()).unwrap();
    DocumentValidator::validate(&document, &schema, &ResourceLimits::default()).unwrap();

    assert_eq!(
        to_prosemirror_json(&document, &schema)["content"][0]["attrs"][SECTION_ORDER_ATTR],
        serde_json::Value::Null,
        "html was: {html}"
    );
}

#[test]
fn unsafe_integers_read_outside_the_attr_map_fall_back_to_the_default() {
    const SECTION_ORDER_DEFAULT: u64 = 1;
    let mut json = ticket_schema_json(true);
    json["nodes"][4]["attrs"][SECTION_ORDER_ATTR] =
        serde_json::json!({ "default": SECTION_ORDER_DEFAULT, "validate": NUMBER_ONLY });
    let schema = Schema::from_json(&json).unwrap();
    for (raw, expected) in [
        ("02", serde_json::json!(2)),
        ("9007199254740993", serde_json::json!(SECTION_ORDER_DEFAULT)),
        (
            "18446744073709551615",
            serde_json::json!(SECTION_ORDER_DEFAULT),
        ),
    ] {
        let html = format!("<section {SECTION_ORDER_ATTR}=\"{raw}\"><p>x</p></section>");
        let document = from_html(&html, &schema, &default_opts()).unwrap();
        DocumentValidator::validate(&document, &schema, &ResourceLimits::default()).unwrap();
        let attrs = document.root().child(0).unwrap().attrs();
        println!("{html} stored {attrs:?}");
        let default = serde_json::json!(SECTION_ORDER_DEFAULT);

        assert_eq!(
            attrs.get(SECTION_ORDER_ATTR).unwrap_or(&default),
            &expected,
            "html was: {html}"
        );
    }
}

#[test]
fn html_attributes_missing_from_the_attr_map_are_not_imported() {
    let schema = ticket_schema(true);
    let attrs = imported_ticket_attrs(&schema, "data-id=\"7\" data-extra=\"9\" id=\"5\"");

    assert_eq!(
        attrs,
        serde_json::json!({
            "id": 7,
            "done": null,
            "parent": null,
            "label": null,
            "priority": DECLARED_PRIORITY_DEFAULT
        })
    );
}

const COLLABORATION_FRAGMENT_NAME: &str = "prosemirror";

fn ticket_engine() -> crate::yrs_engine::YrsDocumentEngine {
    crate::yrs_engine::YrsDocumentEngine::new(crate::yrs_engine::YrsEngineConfig {
        schema: ticket_schema(true),
        fragment_name: COLLABORATION_FRAGMENT_NAME.into(),
        initialization_mode: crate::yrs_engine::InitializationMode::LocalEmpty,
        resource_limits: ResourceLimits::default(),
        editing_limits: crate::yrs_engine::EditingLimits::default(),
        max_length: None,
        scope: None,
    })
    .unwrap()
}

fn stored_ticket_attribute(update: &[u8], name: &str) -> Option<yrs::Out> {
    use yrs::updates::decoder::Decode;
    use yrs::{GetString, ReadTxn, Transact, Xml, XmlFragment};
    let doc = yrs::Doc::new();
    doc.transact_mut()
        .apply_update(yrs::Update::decode_v1(update).unwrap())
        .unwrap();
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment(COLLABORATION_FRAGMENT_NAME).unwrap();
    println!("stored fragment: {}", fragment.get_string(&txn));
    fragment
        .get(&txn, 0)
        .unwrap()
        .into_xml_element()
        .unwrap()
        .get_attribute(&txn, name)
}

#[test]
fn html_imported_whole_numbers_are_stored_as_yjs_integers() {
    for raw in ["7", "7.0", "7e0"] {
        let mut engine = ticket_engine();
        engine
            .import_html(
                &format!("<div data-type=\"{TICKET_NODE}\" data-id=\"{raw}\"></div>"),
                &default_opts(),
                crate::yrs_engine::TransactionOrigin::DocumentImport,
            )
            .unwrap();
        let update = engine.encoded_state().unwrap();

        let stored = stored_ticket_attribute(&update, "id");
        assert!(
            matches!(
                stored,
                Some(yrs::Out::Any(yrs::Any::Number(yrs::Number::Int(7))))
            ),
            "data-id={raw:?} must reach Yjs as a lib0 integer, got {stored:?}"
        );
        assert_eq!(
            engine.document_json().unwrap()["content"][0]["attrs"]["id"],
            serde_json::json!(7)
        );
    }
}

#[test]
fn html_import_of_an_unparseable_declared_value_succeeds_with_the_default() {
    let html =
        format!("<div data-type=\"{TICKET_NODE}\" data-id=\"abc\" data-priority=\"high\"></div>");
    let mut engine = ticket_engine();
    engine
        .import_html(
            &html,
            &default_opts(),
            crate::yrs_engine::TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let attrs = effective_ticket_attrs(&ticket_schema(true), engine.document().unwrap(), &html);

    assert_eq!(attrs["id"], serde_json::Value::Null, "{attrs}");
    assert_eq!(attrs["priority"], DECLARED_PRIORITY_DEFAULT, "{attrs}");
}

#[test]
fn json_import_keeps_values_and_enforces_declared_types_without_coercion() {
    let schema = ticket_schema(true);
    let source = serde_json::json!({
        "type": "doc",
        "content": [{ "type": TICKET_NODE, "attrs": { "id": "7" } }]
    });
    let document = from_prosemirror_json(&source, &schema, UnknownTypeMode::Error).unwrap();

    assert_eq!(document.root().child(0).unwrap().attrs()["id"], "7");
    let error = DocumentValidator::validate(&document, &schema, &ResourceLimits::default())
        .expect_err("a string id must not satisfy validate 'number|null'");
    assert_eq!(error.code, "DOCUMENT_INVALID", "{error:?}");
}
