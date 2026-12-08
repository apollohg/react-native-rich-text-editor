#[test]
fn task_checked_mutations_write_boolean_xml_attributes() {
    let source = json!({ "type": "doc", "content": [{
        "type": "taskList", "content": [{
            "type": "taskItem", "content": [{ "type": "paragraph" }]
        }]
    }] });
    for checked in [true, false] {
        let (_, _, _, compiled) = compile_attribute_operations(
            source.clone(),
            vec![HashMap::from([("checked".into(), Value::Bool(checked))])],
        );
        assert!(
            matches!(
                compiled.mutation_plan.actions.as_slice(),
                [YrsMutationAction::SetXmlAttribute { key, value: Any::Bool(value), .. }]
                    if key.as_ref() == "checked" && *value == checked
            ),
            "checkbox mutations must write Yjs booleans: {:?}",
            compiled.mutation_plan.actions
        );
    }
}

#[test]
fn update_node_attrs_toggles_and_removes_task_item_default() {
    let source = json!({
        "type": "doc",
        "content": [{
            "type": "taskList",
            "content": [{
                "type": "taskItem",
                "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "todo" }] }]
            }]
        }]
    });
    let (actual, expected) = compile_and_execute_attribute_update(
        source,
        HashMap::from([("checked".into(), Value::Bool(true))]),
    );
    assert_eq!(actual, expected);
    assert_eq!(actual["content"][0]["content"][0]["attrs"]["checked"], true);

    let checked_source = json!({
        "type": "doc",
        "content": [{
            "type": "taskList",
            "content": [{
                "type": "taskItem",
                "attrs": { "checked": true },
                "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "done" }] }]
            }]
        }]
    });
    let (removed, removed_expected) =
        compile_and_execute_attribute_update(checked_source, HashMap::new());
    assert_eq!(removed, removed_expected);
    assert!(removed["content"][0]["content"][0]["attrs"]["checked"].is_null());
}

#[test]
fn update_node_attrs_sets_and_removes_image_attributes() {
    let source = json!({
        "type": "doc",
        "content": [{ "type": "image", "attrs": { "src": "old", "alt": "old alt" } }]
    });
    let (actual, expected) = compile_and_execute_attribute_update(
        source,
        HashMap::from([("src".into(), Value::String("new".into()))]),
    );
    assert_eq!(actual, expected);
    assert_eq!(actual["content"][0]["attrs"]["src"], "new");
    assert!(actual["content"][0]["attrs"]["alt"].is_null());
}

#[test]
fn update_node_attrs_preserves_nested_custom_any_values() {
    let source = json!({
        "type": "doc",
        "content": [{ "type": "customBlock", "attrs": { "old": true } }]
    });
    let attrs = HashMap::from([
        ("flag".into(), Value::Bool(true)),
        ("count".into(), json!(7.0)),
        ("label".into(), Value::String("custom".into())),
        ("items".into(), json!([1.0, false, "x"])),
        ("meta".into(), json!({ "nested": { "ok": true } })),
    ]);
    let (actual, expected) = compile_and_execute_attribute_update(source, attrs);
    assert_eq!(actual, expected);
    assert_eq!(
        actual["content"][0]["attrs"]["items"],
        json!([1.0, false, "x"])
    );
    assert_eq!(
        actual["content"][0]["attrs"]["meta"],
        json!({ "nested": { "ok": true } })
    );
}

#[test]
fn update_node_attrs_normalizes_sequential_same_key_changes() {
    let source = json!({
        "type": "doc",
        "content": [{ "type": "customBlock", "attrs": { "old": true } }]
    });
    let (_, _, _, compiled) = compile_attribute_operations(
        source.clone(),
        vec![
            HashMap::from([("label".into(), Value::String("first".into()))]),
            HashMap::from([("label".into(), Value::String("final".into()))]),
        ],
    );
    assert_eq!(compiled.mutation_plan.actions.len(), 2);
    assert!(matches!(
        compiled.mutation_plan.actions.as_slice(),
        [
            YrsMutationAction::SetXmlAttribute { key, value: Any::String(value), .. },
            YrsMutationAction::RemoveXmlAttribute { key: removed, .. }
        ] if key.as_ref() == "label" && value.as_ref() == "final" && removed.as_ref() == "old"
    ));

    let (_, _, _, removed) = compile_attribute_operations(
        source,
        vec![
            HashMap::from([("label".into(), Value::String("temporary".into()))]),
            HashMap::new(),
        ],
    );
    assert!(matches!(
        removed.mutation_plan.actions.as_slice(),
        [YrsMutationAction::RemoveXmlAttribute { key, .. }] if key.as_ref() == "old"
    ));
}

#[test]
fn update_node_attrs_identical_map_is_a_complete_no_op() {
    let source = json!({
        "type": "doc",
        "content": [{ "type": "customBlock", "attrs": { "flag": true } }]
    });
    let (_, _, _, compiled) = compile_attribute_operations(
        source,
        vec![HashMap::from([("flag".into(), Value::Bool(true))])],
    );
    assert!(compiled.mutation_plan.actions.is_empty());
    assert_eq!(compiled.encoded_growth_bound, 0);
    assert_eq!(compiled.undo_units_bound, 0);
}

#[test]
fn update_node_attrs_rejects_stale_same_count_attribute_substitution_atomically() {
    let source = json!({
        "type": "doc",
        "content": [{ "type": "image", "attrs": { "src": "old", "alt": "old alt" } }]
    });
    let (doc, _, _, compiled) = compile_attribute_operations(
        source,
        vec![HashMap::from([("src".into(), Value::String("new".into()))])],
    );
    {
        let mut txn = doc.transact_mut();
        let fragment = txn.get_xml_fragment("prosemirror").unwrap();
        let XmlOut::Element(image) = fragment.get(&txn, 0).unwrap() else {
            panic!("expected image")
        };
        image.insert_attribute(&mut txn, "src", Any::String("raced".into()));
    }
    let before = doc
        .transact()
        .encode_state_as_update_v1(&StateVector::default());
    let error = {
        let txn = doc.transact();
        preflight_mutation_plan(118, &compiled.mutation_plan, &txn).unwrap_err()
    };
    assert_eq!(error.code, "ENGINE_INVARIANT_FAILED");
    assert_eq!(
        doc.transact()
            .encode_state_as_update_v1(&StateVector::default()),
        before
    );
}

#[test]
fn update_node_attrs_keeps_heading_synthetic_level_unchanged() {
    let source = json!({
        "type": "doc",
        "content": [{
            "type": "h2",
            "attrs": { "id": "old" },
            "content": [{ "type": "text", "text": "Heading" }]
        }]
    });
    let (_, _, _, compiled) = compile_attribute_operations(
        source,
        vec![HashMap::from([("id".into(), Value::String("new".into()))])],
    );
    assert!(matches!(
        compiled.mutation_plan.actions.as_slice(),
        [YrsMutationAction::SetXmlAttribute { key, .. }] if key.as_ref() == "id"
    ));
}

#[test]
fn update_node_attrs_rejects_ambiguous_attrless_target() {
    let source = json!({
        "type": "doc",
        "content": [{ "type": "paragraph", "content": [{ "type": "text", "text": "x" }] }]
    });
    let (doc, schema, limits, editing_limits, document) =
        diagnostic_doc_with_schema(&source, attribute_schema());
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    let error = compile_transaction_with_yrs(
        CompilationContext {
            document: &document,
            selection: None,
            schema: &schema,
            resource_limits: &limits,
            editing_limits: &editing_limits,
            document_revision: 0,
            max_length: None,
            validation_certificate: None,
        },
        TypedTransaction {
            request_id: 119,
            base_document_revision: 0,
            origin: TransactionOrigin::LocalInput,
            operations: vec![TypedOperation::UpdateNodeAttrs {
                at: point_for_test(0),
                attrs: HashMap::new(),
            }],
            selection_intent: SelectionIntent::UseOperationResult,
            history_policy: HistoryPolicy::Auto,
        },
        &txn,
        &fragment,
    )
    .unwrap_err();
    assert_eq!(error.code, "POSITION_INVALID");
    assert_eq!(error.details.as_ref().unwrap()["field"], "at");
}

fn compile_and_execute_attribute_update(
    source: Value,
    attrs: HashMap<String, Value>,
) -> (Value, Value) {
    let (doc, schema, limits, editing_limits, document) =
        diagnostic_doc_with_schema(&source, attribute_schema());
    let (before_ids, before_full_len, sticky) = {
        let txn = doc.transact();
        let fragment = txn.get_xml_fragment("prosemirror").unwrap();
        let sticky = first_xml_text(&fragment, &txn).and_then(|text| {
            StickyIndex::at(
                &txn,
                BranchPtr::from(<XmlTextRef as AsRef<Branch>>::as_ref(&text)),
                0,
                Assoc::After,
            )
        });
        (
            collect_xml_ids(&fragment, &txn),
            txn.encode_state_as_update_v1(&StateVector::default()).len(),
            sticky,
        )
    };
    let mut compiled = {
        let txn = doc.transact();
        let fragment = txn.get_xml_fragment("prosemirror").unwrap();
        compile_transaction_with_yrs(
            CompilationContext {
                document: &document,
                selection: None,
                schema: &schema,
                resource_limits: &limits,
                editing_limits: &editing_limits,
                document_revision: 0,
                max_length: None,
                validation_certificate: None,
            },
            TypedTransaction {
                request_id: 117,
                base_document_revision: 0,
                origin: TransactionOrigin::LocalInput,
                operations: vec![TypedOperation::UpdateNodeAttrs {
                    at: point_for_test(0),
                    attrs,
                }],
                selection_intent: SelectionIntent::UseOperationResult,
                history_policy: HistoryPolicy::Auto,
            },
            &txn,
            &fragment,
        )
        .unwrap()
    };
    let keys = compiled
        .mutation_plan
        .actions
        .iter()
        .filter_map(|action| match action {
            YrsMutationAction::SetXmlAttribute { key, .. }
            | YrsMutationAction::RemoveXmlAttribute { key, .. } => Some(key.as_ref()),
            _ => None,
        })
        .collect::<Vec<_>>();
    assert!(keys.windows(2).all(|pair| pair[0] < pair[1]));
    assert_eq!(keys.len(), compiled.mutation_plan.actions.len());
    {
        let txn = doc.transact();
        let preflight =
            preflight_mutation_work_for_test(117, &compiled.mutation_plan, &txn).unwrap();
        let exact = compiled.mutation_plan.compilation_work_for_test() + preflight;
        compiled.mutation_plan.set_work_limit_for_test(exact);
        preflight_mutation_plan(117, &compiled.mutation_plan, &txn).unwrap();
        compiled.mutation_plan.set_work_limit_for_test(exact - 1);
        assert_eq!(
            preflight_mutation_plan(117, &compiled.mutation_plan, &txn)
                .unwrap_err()
                .code,
            "OPERATION_LIMIT_EXCEEDED"
        );
        compiled.mutation_plan.set_work_limit_for_test(exact);
    }
    let expected = to_prosemirror_json(&compiled.preview, &schema);
    let estimate = compiled.encoded_growth_bound;
    let has_actions = !compiled.mutation_plan.actions.is_empty();
    let update = if has_actions {
        let mut txn = doc.transact_mut();
        execute_mutation_plan(compiled.mutation_plan, &mut txn);
        txn.commit();
        txn.encode_update_v1()
    } else {
        Vec::new()
    };
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    assert_eq!(collect_xml_ids(&fragment, &txn), before_ids);
    if let Some(sticky) = sticky {
        assert!(sticky.get_offset(&txn).is_some());
    }
    let update_len = update.len();
    assert!(update_len <= estimate, "{update_len} > {estimate}");
    let after_full_len = txn.encode_state_as_update_v1(&StateVector::default()).len();
    assert!(after_full_len <= before_full_len + estimate);
    (
        YrsDocumentCodec::new(&schema, &limits)
            .read_json(&fragment, &txn)
            .unwrap(),
        expected,
    )
}

pub(super) fn compile_attribute_operations(
    source: Value,
    updates: Vec<HashMap<String, Value>>,
) -> (
    Doc,
    crate::schema::Schema,
    ResourceLimits,
    CompiledTransaction,
) {
    let (doc, schema, limits, editing_limits, document) =
        diagnostic_doc_with_schema(&source, attribute_schema());
    let compiled = {
        let txn = doc.transact();
        let fragment = txn.get_xml_fragment("prosemirror").unwrap();
        compile_transaction_with_yrs(
            CompilationContext {
                document: &document,
                selection: None,
                schema: &schema,
                resource_limits: &limits,
                editing_limits: &editing_limits,
                document_revision: 0,
                max_length: None,
                validation_certificate: None,
            },
            TypedTransaction {
                request_id: 118,
                base_document_revision: 0,
                origin: TransactionOrigin::LocalInput,
                operations: updates
                    .into_iter()
                    .map(|attrs| TypedOperation::UpdateNodeAttrs {
                        at: point_for_test(0),
                        attrs,
                    })
                    .collect(),
                selection_intent: SelectionIntent::UseOperationResult,
                history_policy: HistoryPolicy::Auto,
            },
            &txn,
            &fragment,
        )
        .unwrap()
    };
    (doc, schema, limits, compiled)
}

fn collect_xml_ids<T: ReadTxn>(
    fragment: &yrs::types::xml::XmlFragmentRef,
    txn: &T,
) -> Vec<yrs::branch::BranchID> {
    fn visit<T: ReadTxn>(out: XmlOut, txn: &T, ids: &mut Vec<yrs::branch::BranchID>) {
        ids.push(out.id());
        match out {
            XmlOut::Element(element) => {
                for child in element.children(txn) {
                    visit(child, txn, ids);
                }
            }
            XmlOut::Fragment(fragment) => {
                for child in fragment.children(txn) {
                    visit(child, txn, ids);
                }
            }
            XmlOut::Text(_) => {}
        }
    }
    let mut ids = Vec::new();
    for child in fragment.children(txn) {
        visit(child, txn, &mut ids);
    }
    ids
}

fn first_xml_text<T: ReadTxn>(
    fragment: &yrs::types::xml::XmlFragmentRef,
    txn: &T,
) -> Option<XmlTextRef> {
    fn visit<T: ReadTxn>(out: XmlOut, txn: &T) -> Option<XmlTextRef> {
        match out {
            XmlOut::Text(text) => Some(text),
            XmlOut::Element(element) => element.children(txn).find_map(|child| visit(child, txn)),
            XmlOut::Fragment(fragment) => {
                fragment.children(txn).find_map(|child| visit(child, txn))
            }
        }
    }
    fragment.children(txn).find_map(|child| visit(child, txn))
}

const INLINE_WIDGET_AFTER_TEXT_POSITION: u32 = 3;
const INLINE_WIDGET_AFTER_TEXT_PATH: [u32; 2] = [0, 1];
const SEALED_PATCH_REQUEST_ID: u64 = 124;
const WIDGET_META: &str = "meta";
const WIDGET_META_VALUE: &str = "patched";
const TEXT_BEFORE_WIDGET: &str = "ab";

fn inline_widget_after_text_source() -> Value {
    json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [
                { "type": "text", "text": TEXT_BEFORE_WIDGET },
                { "type": "inlineWidget", "attrs": { "id": "w" } }
            ]
        }]
    })
}

fn patched_inline_widget_attrs(document: &Document) -> HashMap<String, Value> {
    let mut attrs = document
        .node_at(&INLINE_WIDGET_AFTER_TEXT_PATH)
        .expect("the widget follows the text")
        .attrs()
        .clone();
    attrs.insert(WIDGET_META.into(), Value::String(WIDGET_META_VALUE.into()));
    attrs
}

#[test]
fn a_sealed_attribute_patch_reaches_an_inline_node_after_text_and_matches_the_model() {
    let source = inline_widget_after_text_source();
    let schema = attribute_schema();
    let document = from_prosemirror_json(&source, &schema, UnknownTypeMode::Preserve).unwrap();
    let attrs = patched_inline_widget_attrs(&document);
    let batch = crate::yrs_engine::structural_edit_batch_for_test(
        SEALED_PATCH_REQUEST_ID,
        &document,
        &schema,
        &[crate::command_planner::SemanticOperation::UpdateNodeAttrs {
            pos: INLINE_WIDGET_AFTER_TEXT_POSITION,
            attrs: attrs.clone(),
        }],
        &crate::selection::Selection::cursor(INLINE_WIDGET_AFTER_TEXT_POSITION),
    )
    .unwrap()
    .expect("a patch on a node after text seals when its parent has no pending edit");
    assert_eq!(
        batch.edits(),
        [crate::yrs_engine::StructuralEdit::PatchAttributes {
            path: INLINE_WIDGET_AFTER_TEXT_PATH.to_vec(),
            attrs,
        }]
    );

    let (doc, schema, limits, compiled) =
        compile_operations_with_schema(&source, vec![TypedOperation::EditStructure(batch)], schema);
    let expected = to_prosemirror_json(&compiled.preview, &schema);
    {
        let mut txn = doc.transact_mut();
        preflight_mutation_plan(SEALED_PATCH_REQUEST_ID, &compiled.mutation_plan, &txn).unwrap();
        execute_mutation_plan(compiled.mutation_plan, &mut txn);
    }
    let txn = doc.transact();
    let fragment = txn.get_xml_fragment("prosemirror").unwrap();
    let actual = YrsDocumentCodec::new(&schema, &limits)
        .read_json(&fragment, &txn)
        .unwrap();
    assert_eq!(actual, expected, "Yrs storage matches the model preview");
    let paragraph = &actual["content"][0]["content"];
    assert_eq!(paragraph[0]["text"], TEXT_BEFORE_WIDGET, "{actual}");
    assert_eq!(
        paragraph[1]["attrs"][WIDGET_META], WIDGET_META_VALUE,
        "{actual}"
    );
}

#[test]
fn a_patch_on_a_node_after_text_does_not_seal_once_its_parent_has_a_pending_edit() {
    const TYPED_TEXT: &str = "z";
    const TEXT_START: u32 = 1;
    let source = inline_widget_after_text_source();
    let schema = attribute_schema();
    let document = from_prosemirror_json(&source, &schema, UnknownTypeMode::Preserve).unwrap();
    let attrs = patched_inline_widget_attrs(&document);
    let batch = crate::yrs_engine::structural_edit_batch_for_test(
        SEALED_PATCH_REQUEST_ID,
        &document,
        &schema,
        &[
            crate::command_planner::SemanticOperation::InsertText {
                pos: TEXT_START,
                text: TYPED_TEXT.into(),
                marks: vec![],
            },
            crate::command_planner::SemanticOperation::UpdateNodeAttrs {
                pos: INLINE_WIDGET_AFTER_TEXT_POSITION + TYPED_TEXT.chars().count() as u32,
                attrs,
            },
        ],
        &crate::selection::Selection::cursor(TEXT_START),
    )
    .unwrap();
    assert!(
        batch.is_none(),
        "child indices after a pending text edit are not base indices: {batch:?}"
    );
}
