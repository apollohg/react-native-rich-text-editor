use super::*;

const DEBUG_TABLE_AVAILABILITY_PASSES: usize = cfg!(debug_assertions) as usize;
const TABLE_AVAILABILITY_PLANS_PER_PASS: usize = 19;

fn assert_seed_matches_full_traversal(engine: &YrsDocumentEngine, request_id: u64) {
    let state = engine.derived_state.as_ref().unwrap();
    let txn = engine.doc.transact();
    let fragment = txn.get_xml_fragment(engine.fragment_name.as_str()).unwrap();
    let fresh = crate::yrs_engine::mutation::MutationLookupSeed::build(
        request_id,
        &txn,
        &fragment,
        &engine.schema,
        &state.document,
        &engine.resource_limits,
        &engine.editing_limits,
        engine.max_length,
        &engine.schema_fingerprint,
        engine.yrs_state_epoch,
        engine.revision,
    )
    .unwrap();
    assert!(
        state
            .mutation_lookup_seed
            .has_same_ready_payload_for_test(&fresh),
        "effective seed must match a full traversal"
    );
}

const SEED_SHARING_REQUEST: u64 = 70_190;
const SEED_SHARING_PARAGRAPHS: usize = 96;
const SEED_SHARING_SELECTION_WIDTH: u32 = 4;

#[test]
fn localized_edits_layer_lookup_updates_over_shared_seed_bases() {
    let paragraphs = (0..SEED_SHARING_PARAGRAPHS)
        .map(|index| {
            serde_json::json!({
                "type": "paragraph",
                "content": [{ "type": "text", "text": format!("paragraph {index} body text") }]
            })
        })
        .collect::<Vec<_>>();
    let mut engine = transaction_engine();
    engine
        .import_json(
            &serde_json::json!({ "type": "doc", "content": paragraphs }).to_string(),
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    hydrate_import_for_compile_test(&mut engine);
    let steps = [
        (
            3,
            0,
            TypedCommand::InsertText {
                text: "typed".into(),
            },
        ),
        (
            5,
            SEED_SHARING_SELECTION_WIDTH,
            TypedCommand::ToggleMark {
                mark_type: "bold".into(),
            },
        ),
        (
            7,
            SEED_SHARING_SELECTION_WIDTH,
            TypedCommand::DeleteBackward,
        ),
        (
            9,
            0,
            TypedCommand::Paste {
                fragment: None,
                html: None,
                text: Some("one\ntwo\nthree".into()),
                plain_text: true,
                allow_base64_images: false,
                input_filter: None,
                cell_drop: None,
            },
        ),
        (
            11,
            SEED_SHARING_SELECTION_WIDTH,
            TypedCommand::ReplaceSelectionText { text: "x".into() },
        ),
        (
            13,
            0,
            TypedCommand::InsertText {
                text: "again".into(),
            },
        ),
        (
            5,
            SEED_SHARING_SELECTION_WIDTH,
            TypedCommand::ToggleMark {
                mark_type: "bold".into(),
            },
        ),
    ];
    let mut request = SEED_SHARING_REQUEST;
    for (step, (block, width, command)) in steps.into_iter().enumerate() {
        let start = engine
            .derived_state
            .as_ref()
            .unwrap()
            .position_map
            .block(block)
            .unwrap()
            .scalar_start
            + 1;
        request += 1;
        select_text(&mut engine, request, start, start + width);
        let before = Arc::clone(&engine.derived_state.as_ref().unwrap().mutation_lookup_seed);
        request += 1;
        engine
            .apply_command(request, command.clone())
            .unwrap()
            .unwrap_or_else(|| panic!("step {step} ({command:?}) must apply"));
        let after = &engine.derived_state.as_ref().unwrap().mutation_lookup_seed;
        assert!(
            before.shares_materialization_base_for_test(after),
            "step {step} ({command:?}) cloned the full text materialization map"
        );
        assert!(
            before.shares_path_parent_width_base_for_test(after),
            "step {step} ({command:?}) cloned the full structural parent width map"
        );
        assert_seed_matches_full_traversal(&engine, request);
    }
}

#[test]
fn repeated_local_input_shares_the_materialization_work_base() {
    use crate::yrs_engine::mutation::{
        set_lookup_seed_hydration_failpoint_for_test, LookupSeedHydrationFailpoint,
    };
    const REQUEST: u64 = 70_146;
    const TARGETS: [usize; 10] = [0, 0, 0, 1, 1, 1, 0, 0, 1, 1];
    let mut engine = transaction_engine();
    engine.import_json(
        r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"typing🦀"},{"type":"text","text":"bold","marks":[{"type":"bold"}]}]},{"type":"paragraph","content":[{"type":"text","text":"unchanged🦀"}]}]}"#,
        TransactionOrigin::DocumentImport,
    ).unwrap();
    hydrate_import_for_compile_test(&mut engine);
    let initial_document = engine.document_json().unwrap();
    let mut retained = Vec::new();
    for (edit, target) in TARGETS.into_iter().enumerate() {
        let before = Arc::clone(&engine.derived_state.as_ref().unwrap().mutation_lookup_seed);
        retained.push((
            Arc::clone(&before),
            before.materialization_entries_for_test(),
        ));
        let position = engine
            .derived_state
            .as_ref()
            .unwrap()
            .position_map
            .block(target)
            .unwrap()
            .scalar_start
            + 1;
        let mut transaction = insert_transaction(&engine, REQUEST + edit as u64);
        transaction.origin = TransactionOrigin::LocalInput;
        transaction.selection_intent = SelectionIntent::UseOperationResult;
        transaction.history_policy = HistoryPolicy::Auto;
        let TypedOperation::InsertText { at, .. } = &mut transaction.operations[0] else {
            panic!("insert fixture")
        };
        at.offset = position;
        if edit == 0 {
            set_lookup_seed_hydration_failpoint_for_test(Some(
                LookupSeedHydrationFailpoint::PromotionMapReservation,
            ));
        }
        let result = engine
            .compile_typed_transaction(transaction)
            .and_then(|compiled| {
                assert!(
                    compiled.localized_textblock_edit_admission.is_some(),
                    "edit {edit}: actual localized input required"
                );
                engine.apply_compiled_transaction(compiled, true)
            });
        set_lookup_seed_hydration_failpoint_for_test(None);
        result.unwrap();
        let state = engine.derived_state.as_ref().unwrap();
        let current = &state.mutation_lookup_seed;
        assert!(
            before.shares_materialization_base_for_test(current),
            "edit {edit}: a promotion must not clone the whole materialization map, even when it \
             switches targets"
        );
        assert_seed_matches_full_traversal(&engine, REQUEST);
        for (snapshot, expected) in &retained {
            assert_eq!(
                &snapshot.materialization_entries_for_test(),
                expected,
                "edit {edit}: retained seeds must remain immutable"
            );
        }
    }
    let point = |offset| RevisionedPosition {
        offset,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::After,
    };
    let scalar_start = engine
        .derived_state
        .as_ref()
        .unwrap()
        .position_map
        .block(1)
        .unwrap()
        .scalar_start;
    let edited_target = {
        use yrs::types::xml::{XmlFragment, XmlOut};
        let txn = engine.doc.transact();
        let fragment = txn.get_xml_fragment(engine.fragment_name.as_str()).unwrap();
        let Some(XmlOut::Element(paragraph)) = fragment.get(&txn, 1) else {
            panic!("the second root child is a paragraph")
        };
        let Some(XmlOut::Text(text)) = paragraph.get(&txn, 0) else {
            panic!("the second paragraph holds text")
        };
        AsRef::<yrs::branch::Branch>::as_ref(&text).id()
    };
    assert!(
        engine
            .derived_state
            .as_ref()
            .unwrap()
            .mutation_lookup_seed
            .overridden_targets_for_test()
            .contains(&edited_target),
        "the second paragraph's typed text work is layered over the shared base"
    );
    let mut deletion = insert_transaction(&engine, REQUEST + TARGETS.len() as u64);
    deletion.operations = vec![TypedOperation::DeleteRange {
        range: RevisionedRange {
            from: point(scalar_start + 1),
            to: point(scalar_start + 2),
        },
    }];
    deletion.origin = TransactionOrigin::LocalInput;
    deletion.selection_intent = SelectionIntent::UseOperationResult;
    deletion.history_policy = HistoryPolicy::Auto;
    crate::yrs_engine::mutation::reset_localized_lookup_counts_for_test();
    let compiled = engine.compile_typed_transaction(deletion).unwrap();
    assert!(
        compiled.localized_textblock_edit_admission.is_some(),
        "deletion must exercise the retained subtree replacement path"
    );
    engine.apply_compiled_transaction(compiled, true).unwrap();
    assert_eq!(
        crate::yrs_engine::mutation::take_localized_lookup_counts_for_test().0,
        0,
        "localized deletion must not rebuild the full lookup seed"
    );
    assert_seed_matches_full_traversal(&engine, REQUEST);
    let mut removal = insert_transaction(&engine, REQUEST + TARGETS.len() as u64 + 1);
    removal.operations = vec![TypedOperation::ReplaceStructure(
        crate::yrs_engine::StructuralReplacement::new(
            vec![],
            1,
            2,
            crate::model::Fragment::empty(),
            crate::selection::Selection::cursor(1),
        ),
    )];
    removal.origin = TransactionOrigin::LocalInput;
    removal.selection_intent = SelectionIntent::UseOperationResult;
    removal.history_policy = HistoryPolicy::Auto;
    engine.apply_typed_transaction(removal).unwrap();
    assert_seed_matches_full_traversal(&engine, REQUEST);
    let after_removal = engine
        .derived_state
        .as_ref()
        .unwrap()
        .mutation_lookup_seed
        .materialization_entries_for_test();
    assert!(
        !after_removal.contains_key(&edited_target),
        "structural deletion removes the overridden branch"
    );
    let final_document = engine.document_json().unwrap();
    let mut history_steps = 0;
    let mut history_request = REQUEST + TARGETS.len() as u64 + 2;
    while engine.can_undo() {
        assert!(engine.undo(history_request).unwrap().is_some());
        history_steps += 1;
        history_request += 1;
    }
    assert_eq!(engine.document_json().unwrap(), initial_document);
    for _ in 0..history_steps {
        assert!(engine.redo(history_request).unwrap().is_some());
        history_request += 1;
    }
    assert_eq!(engine.document_json().unwrap(), final_document);
    for (snapshot, expected) in retained {
        assert_eq!(snapshot.materialization_entries_for_test(), expected);
    }
}

#[test]
fn localized_insert_shares_unchanged_branch_index_and_preserves_position_mapping() {
    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"a🦀b"}]},{"type":"paragraph","content":[{"type":"text","text":"tail"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    hydrate_import_for_compile_test(&mut engine);
    let previous = Arc::clone(
        engine
            .derived_state
            .as_ref()
            .unwrap()
            .block_branch_index
            .as_ref()
            .unwrap(),
    );
    let previous_texts = previous.block_branches(0).unwrap().texts.clone();
    let mut transaction = insert_transaction(&engine, 70_144);
    transaction.origin = TransactionOrigin::LocalInput;
    transaction.selection_intent = SelectionIntent::UseOperationResult;
    transaction.history_policy = HistoryPolicy::Auto;
    let compiled = engine.compile_typed_transaction(transaction).unwrap();
    assert!(
        compiled.localized_textblock_edit_admission.is_some(),
        "fixture must use localized input admission"
    );
    engine.apply_compiled_transaction(compiled, true).unwrap();
    let state = engine.derived_state.as_ref().unwrap();
    let current = state.block_branch_index.as_ref().unwrap();
    assert!(
        Arc::ptr_eq(&previous, current),
        "text insertion must share unchanged branch IDs"
    );
    assert_eq!(previous.block_branches(0).unwrap().texts, previous_texts);
    let txn = engine.doc.transact();
    let fragment = txn.get_xml_fragment(engine.fragment_name.as_str()).unwrap();
    let rebuilt = crate::yrs_engine::block_branch_index::BlockBranchIndex::build(
        &txn,
        &fragment,
        &engine.schema,
        &state.position_map,
    )
    .unwrap();
    for position in 0..=state.document.root().content().unwrap().size() {
        for assoc in [Assoc::Before, Assoc::After] {
            let indexed = current.sticky_at_doc_pos(
                &txn,
                position,
                assoc,
                &state.position_map,
                &state.document,
                &engine.schema,
            );
            let walked = crate::yrs_engine::position::doc_pos_to_sticky_index(
                &txn,
                &fragment,
                position,
                assoc,
                &engine.schema,
            );
            assert_eq!(
                indexed,
                rebuilt.sticky_at_doc_pos(
                    &txn,
                    position,
                    assoc,
                    &state.position_map,
                    &state.document,
                    &engine.schema,
                ),
                "rebuilt position {position}, {assoc:?}"
            );
            if let Some(sticky) = indexed {
                assert_eq!(
                    Some(&sticky),
                    walked.as_ref(),
                    "position {position}, {assoc:?}"
                );
                assert_eq!(
                    current.doc_pos_of_offset(
                        &txn,
                        &sticky.get_offset(&txn).unwrap(),
                        &state.position_map,
                        &state.document,
                        &engine.schema,
                    ),
                    crate::yrs_engine::position::sticky_index_to_doc_pos(
                        &txn,
                        &fragment,
                        &sticky,
                        &engine.schema,
                    ),
                    "reverse position {position}, {assoc:?}"
                );
            }
        }
    }
}

#[test]
fn localized_branch_index_replaces_changed_text_branches_without_mutating_snapshots() {
    use yrs::types::xml::XmlElementRef;

    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"original"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let original = Arc::clone(
        engine
            .derived_state
            .as_ref()
            .unwrap()
            .block_branch_index
            .as_ref()
            .unwrap(),
    );
    let original_branches = original.block_branches(0).unwrap();
    let original_texts = original_branches.texts.clone();
    let mut txn = engine.doc.transact_mut();
    let element = XmlElementRef::from(original_branches.element.get_branch(&txn).unwrap());
    let inserted = element.push_back(&mut txn, XmlTextPrelim::new("added"));
    let inserted_id = AsRef::<Branch>::as_ref(&inserted).id();
    let expanded = original
        .with_block_replaced(&txn, 0, &engine.schema)
        .unwrap();
    assert!(
        !Arc::ptr_eq(&original, &expanded),
        "new text branch requires a new index"
    );
    assert_eq!(
        expanded.block_branches(0).unwrap().texts.as_slice(),
        &[original_texts[0].clone(), inserted_id.clone()]
    );
    assert_eq!(
        original.block_branches(0).unwrap().texts,
        original_texts,
        "retained snapshot must not acquire the new branch"
    );

    element.remove_range(&mut txn, 0, 1);
    let reduced = expanded
        .with_block_replaced(&txn, 0, &engine.schema)
        .unwrap();
    assert!(
        !Arc::ptr_eq(&expanded, &reduced),
        "removed text branch requires a new index"
    );
    assert_eq!(
        reduced.block_branches(0).unwrap().texts.as_slice(),
        &[inserted_id]
    );
    assert_eq!(
        expanded.block_branches(0).unwrap().texts.len(),
        2,
        "retained expanded snapshot must remain intact"
    );
    assert_eq!(original.block_branches(0).unwrap().texts, original_texts);
    let unchanged = reduced
        .with_block_replaced(&txn, 0, &engine.schema)
        .unwrap();
    assert!(Arc::ptr_eq(&reduced, &unchanged));
}

#[test]
fn localized_insert_preserves_semantic_validation_error_precedence_over_lowering_limits() {
    fn constrained_engine() -> YrsDocumentEngine {
        let mut engine = transaction_engine();
        engine
            .import_json(
                r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
                TransactionOrigin::DocumentImport,
            )
            .unwrap();
        engine.editing_limits.max_operations_per_transaction = 1;
        engine.resource_limits.max_document_depth = 1;
        engine.resource_limits.max_document_nodes = 1;
        engine
    }

    let localized = constrained_engine();
    let localized_error = localized
        .compile_typed_transaction(insert_transaction(&localized, 70_143))
        .unwrap_err();

    let eager = constrained_engine();
    let mut eager_transaction = insert_transaction(&eager, 70_143);
    eager_transaction.selection_intent = SelectionIntent::Set(SelectionInput::All);
    let eager_error = eager
        .compile_typed_transaction(eager_transaction)
        .unwrap_err();

    assert_eq!(localized_error, eager_error);
    assert_eq!(localized_error.code, "DOCUMENT_LIMIT_EXCEEDED");
}

#[test]
fn engine_compile_reuses_all_cached_base_semantic_inputs() {
    use crate::yrs_engine::compiler::{
        reset_base_compilation_build_counts_for_test, take_base_compilation_build_counts_for_test,
    };

    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let mut transaction = insert_transaction(&engine, 70_002);
    let TypedOperation::InsertText { at, .. } = &mut transaction.operations[0] else {
        unreachable!()
    };
    at.offset = 2;
    let point = RevisionedPosition {
        offset: 2,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::Before,
    };
    transaction.selection_intent = SelectionIntent::Set(SelectionInput::Text {
        anchor: point,
        head: point,
    });
    reset_base_compilation_build_counts_for_test();

    engine.compile_typed_transaction(transaction).unwrap();

    assert_eq!(take_base_compilation_build_counts_for_test(), (0, 0, 0));
}

#[test]
fn text_command_proofs_reuse_the_installed_base_semantic_inputs() {
    use crate::yrs_engine::compiler::{
        reset_base_compilation_build_counts_for_test, take_base_compilation_build_counts_for_test,
    };

    for (command, expected_text) in [
        (TypedCommand::InsertText { text: "x".into() }, "abxc"),
        (TypedCommand::SplitBlock, "abc"),
        (TypedCommand::DeleteBackward, "ac"),
    ] {
        let label = format!("{command:?}");
        let mut engine = transaction_engine();
        engine
            .import_json(
                r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
                TransactionOrigin::DocumentImport,
            )
            .unwrap();
        select_text(&mut engine, 70_010, 2, 2);
        reset_base_compilation_build_counts_for_test();

        engine
            .apply_command(70_011, command)
            .unwrap()
            .unwrap_or_else(|| panic!("{label} must change the document"));

        assert_eq!(
            take_base_compilation_build_counts_for_test(),
            (0, 0, 0),
            "{label} must not rebuild the base position map, rendered text, or text bytes"
        );
        assert_eq!(
            engine.document().unwrap().root().text_content(),
            expected_text,
            "{label}"
        );
    }
}

#[test]
fn selection_only_revision_refreshes_the_cached_compilation_view() {
    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let point = |offset| RevisionedPosition {
        offset,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::Before,
    };
    engine
        .apply_typed_transaction(TypedTransaction {
            request_id: 70_003,
            base_document_revision: engine.revision(),
            origin: TransactionOrigin::LocalApi,
            operations: Vec::new(),
            selection_intent: SelectionIntent::Set(SelectionInput::Text {
                anchor: point(1),
                head: point(2),
            }),
            history_policy: HistoryPolicy::Skip,
        })
        .unwrap();

    assert_eq!(
        engine.derived_state.as_ref().unwrap().legacy_selection,
        crate::selection::Selection::text(2, 3)
    );
    engine
        .compile_typed_transaction(TypedTransaction {
            request_id: 70_004,
            base_document_revision: engine.revision(),
            origin: TransactionOrigin::LocalApi,
            operations: Vec::new(),
            selection_intent: SelectionIntent::Preserve,
            history_policy: HistoryPolicy::Skip,
        })
        .unwrap();
}

#[test]
fn changed_rich_command_derives_preview_map_and_render_at_most_once() {
    use crate::yrs_engine::derived_state::{
        reset_preview_derivation_counts_for_test, take_preview_derivation_counts_for_test,
    };

    let mut engine = transaction_engine();
    reset_preview_derivation_counts_for_test();

    engine
        .apply_command(70_007, TypedCommand::InsertText { text: "x".into() })
        .unwrap()
        .unwrap();

    let (position_maps, rendered_texts) = take_preview_derivation_counts_for_test();
    assert!(position_maps <= 1, "built {position_maps} preview maps");
    assert!(
        rendered_texts <= 1,
        "built {rendered_texts} preview renders"
    );
}

#[test]
fn existing_text_command_skips_every_proved_document_wide_compiler_pass() {
    use crate::yrs_engine::observability::{
        reset_full_pass_counts_for_test, take_full_pass_counts_for_test, FullPassCounts,
    };

    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let caret = RevisionedPosition {
        offset: 1,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::After,
    };
    engine
        .apply_typed_transaction(TypedTransaction {
            request_id: 70_008,
            base_document_revision: engine.revision(),
            origin: TransactionOrigin::LocalApi,
            operations: Vec::new(),
            selection_intent: SelectionIntent::Set(SelectionInput::Text {
                anchor: caret,
                head: caret,
            }),
            history_policy: HistoryPolicy::Skip,
        })
        .unwrap();
    hydrate_import_for_compile_test(&mut engine);
    reset_full_pass_counts_for_test();

    engine
        .apply_command(70_009, TypedCommand::InsertText { text: "x".into() })
        .unwrap()
        .unwrap();

    assert_eq!(
        take_full_pass_counts_for_test(),
        FullPassCounts {
            import_model_parses: 0,
            json_value_deserializations: 0,
            validated_evidence_constructions: 0,
            validation_certificate_constructions: 0,
            planner_simulations: 1,
            document_validations: 1,
            canonical_mark_tree_scans: 0,
            canonical_mark_validation_attempts: 0,
            canonical_mark_validation_completions: 0,
            canonical_mark_nodes_visited: 2,
            canonical_identity_predicate_nodes_visited: 3,
            canonical_projections: 0,
            canonical_serializations: 0,
            canonical_hashes: 0,
            affected_top_level_scans: 0,
            position_map_clones: 1,
            position_map_compactions: 1,
            rendered_text_derivations: 0,
            raw_document_text_scans: 1,
            document_node_count_scans: 0,
            render_limit_tree_scans: 0,
            render_identity_scans: 0,
            render_top_level_start_scans: 0,
            active_applicability_passes: 1,
            ordinary_step_applications: 1,
            table_projection_derivations: 1 + DEBUG_TABLE_AVAILABILITY_PASSES,
            table_command_availability_plans: (1 + DEBUG_TABLE_AVAILABILITY_PASSES)
                * TABLE_AVAILABILITY_PLANS_PER_PASS,
            yrs_tree_walks: 0,
            whole_state_encodings: 1,
            mutation_guard_snapshot_requests: 0,
            compilation_snapshot_scans: 0,
            compilation_snapshot_reuses: 0,
            cell_content_keys: 0,
            attribute_serializations: 0,
            epoch_block_rebuilds: 0,
            cell_content_generations: 0,
        }
    );
}

#[test]
fn existing_text_admission_certificate_matches_legacy_compiler_and_commit() {
    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let point = RevisionedPosition {
        offset: 1,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::After,
    };
    engine
        .apply_typed_transaction(TypedTransaction {
            request_id: 70_010,
            base_document_revision: engine.revision(),
            origin: TransactionOrigin::LocalApi,
            operations: Vec::new(),
            selection_intent: SelectionIntent::Set(SelectionInput::Text {
                anchor: point,
                head: point,
            }),
            history_policy: HistoryPolicy::Skip,
        })
        .unwrap();
    hydrate_import_for_compile_test(&mut engine);
    let transaction = TypedTransaction {
        request_id: 70_011,
        base_document_revision: engine.revision(),
        origin: TransactionOrigin::LocalInput,
        operations: vec![TypedOperation::InsertText {
            at: point,
            text: "🙂\\\"‍".into(),
            marks: Vec::new(),
        }],
        selection_intent: SelectionIntent::UseOperationResult,
        history_policy: HistoryPolicy::Auto,
    };

    let compiled = engine
        .compile_typed_transaction(transaction.clone())
        .unwrap();
    let proof = compiled
        .localized_textblock_edit_admission
        .as_ref()
        .expect("strict-inside existing text produces E1 admission evidence")
        .clone();
    let read_txn = engine.doc.transact();
    let fragment = read_txn
        .get_xml_fragment(engine.fragment_name.as_str())
        .unwrap();
    let current = engine.derived_state.as_ref().unwrap();
    let admission_document_position = crate::yrs_engine::position::editor_offset_to_doc_pos(
        point.offset,
        point.kind,
        &current.rendered_text,
        &current.position_map,
        &current.document,
        crate::position::InlineNodeExit::Nearest,
    )
    .unwrap();
    let validated = proof
        .validate_current(
            current,
            &transaction,
            admission_document_position,
            &read_txn,
            &fragment,
            &engine.schema,
            &engine.resource_limits,
            &engine.editing_limits,
            engine.max_length,
            engine.yrs_state_epoch,
        )
        .expect("every private admission claim revalidates");
    let mut same_metrics_different_text = transaction.clone();
    let [TypedOperation::InsertText { text, .. }] =
        same_metrics_different_text.operations.as_mut_slice()
    else {
        unreachable!()
    };
    *text = "🙃\\\"‍".into();
    assert!(proof
        .validate_current(
            current,
            &same_metrics_different_text,
            admission_document_position,
            &read_txn,
            &fragment,
            &engine.schema,
            &engine.resource_limits,
            &engine.editing_limits,
            engine.max_length,
            engine.yrs_state_epoch,
        )
        .is_none());
    for (claim, tampered) in proof.tampered_claims_for_test() {
        assert!(
            tampered
                .validate_current(
                    current,
                    &transaction,
                    admission_document_position,
                    &read_txn,
                    &fragment,
                    &engine.schema,
                    &engine.resource_limits,
                    &engine.editing_limits,
                    engine.max_length,
                    engine.yrs_state_epoch,
                )
                .is_none(),
            "tampered private claim must fail closed: {claim}"
        );
    }
    drop(read_txn);
    let full_stats =
        DocumentValidator::validate(&compiled.preview, &engine.schema, &engine.resource_limits)
            .unwrap();
    assert_eq!(
        full_stats,
        engine
            .derived_state
            .as_ref()
            .unwrap()
            .validation_certificate
            .stats()
    );
    let artifact = compiled.canonical_artifact.as_ref().unwrap();
    assert_eq!(
        artifact.text_scalar_len(),
        validated.next_raw_text_scalars()
    );
    assert_eq!(
        artifact.text_utf8_bytes(),
        validated.next_raw_text_utf8_bytes()
    );
    assert_eq!(
        artifact.serialized_len(),
        validated.next_canonical_serialized_len()
    );
    assert_eq!(compiled.undo_units_bound, validated.history_undo_units());
    assert_eq!(
        compiled.replay_work_units_bound,
        validated.history_undo_units()
    );
    assert_eq!(
        compiled
            .preview_derivations
            .as_ref()
            .unwrap()
            .position_map
            .total_scalars(),
        validated.next_rendered_scalars()
    );
    let expected_fingerprint = artifact.sha256();
    let expected_operation_result = validated.operation_result().clone();
    let expected_stored_marks = validated.stored_marks().map(<[_]>::to_vec);
    let expected_rendered_scalars = validated.next_rendered_scalars();

    let result = engine
        .apply_compiled_transaction(compiled, true)
        .unwrap()
        .1
        .unwrap();
    assert_eq!(result.selection, expected_operation_result);
    assert_eq!(engine.stored_marks(), expected_stored_marks.as_deref());
    assert!(engine.can_undo());
    let next = engine.derived_state.as_ref().unwrap();
    assert_eq!(next.validation_certificate.stats(), full_stats);
    assert_eq!(
        next.validation_certificate.canonical_fingerprint(),
        expected_fingerprint
    );
    assert_eq!(next.position_map.total_scalars(), expected_rendered_scalars);
    assert_eq!(
        u32::try_from(next.rendered_text.chars().count()).unwrap(),
        expected_rendered_scalars
    );
}

#[test]
fn admission_evidence_does_zero_work_before_envelope_admission() {
    use crate::yrs_engine::derived_state::{
        reset_localized_insert_admission_work_for_test,
        take_localized_insert_admission_work_for_test,
    };

    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let position = RevisionedPosition {
        offset: 1,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::After,
    };
    let insert = |base_document_revision, origin, text: &str| TypedTransaction {
        request_id: 70_012,
        base_document_revision,
        origin,
        operations: vec![TypedOperation::InsertText {
            at: position,
            text: text.into(),
            marks: Vec::new(),
        }],
        selection_intent: SelectionIntent::UseOperationResult,
        history_policy: HistoryPolicy::Auto,
    };

    reset_localized_insert_admission_work_for_test();
    assert!(engine
        .compile_typed_transaction(insert(
            engine.revision().saturating_add(1),
            TransactionOrigin::LocalInput,
            "x",
        ))
        .is_err());
    assert_eq!(take_localized_insert_admission_work_for_test(), 0);

    reset_localized_insert_admission_work_for_test();
    assert!(engine
        .compile_typed_transaction(insert(
            engine.revision(),
            TransactionOrigin::RemoteSync,
            "x",
        ))
        .is_err());
    assert_eq!(take_localized_insert_admission_work_for_test(), 0);

    engine.editing_limits.max_operations_per_transaction = 1;
    let mut excess = insert(engine.revision(), TransactionOrigin::LocalInput, "x");
    excess.operations.push(excess.operations[0].clone());
    reset_localized_insert_admission_work_for_test();
    assert!(engine.compile_typed_transaction(excess).is_err());
    assert_eq!(take_localized_insert_admission_work_for_test(), 0);

    engine.resource_limits.max_input_bytes = 1;
    reset_localized_insert_admission_work_for_test();
    assert!(engine
        .compile_typed_transaction(insert(
            engine.revision(),
            TransactionOrigin::LocalInput,
            "oversized",
        ))
        .is_err());
    assert_eq!(take_localized_insert_admission_work_for_test(), 0);
}

#[test]
fn localized_insert_admission_does_zero_work_before_cached_view_and_yrs_scan_admission() {
    use crate::yrs_engine::derived_state::{
        reset_localized_insert_admission_work_for_test,
        take_localized_insert_admission_work_for_test,
    };

    let fixture = || {
        let mut engine = transaction_engine();
        engine
            .import_json(
                r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
                TransactionOrigin::DocumentImport,
            )
            .unwrap();
        hydrate_import_for_compile_test(&mut engine);
        engine
    };
    let transaction = |engine: &YrsDocumentEngine, request_id| TypedTransaction {
        request_id,
        base_document_revision: engine.revision(),
        origin: TransactionOrigin::LocalInput,
        operations: vec![TypedOperation::InsertText {
            at: RevisionedPosition {
                offset: 1,
                kind: EditorOffsetKind::Scalar,
                affinity: Affinity::After,
            },
            text: "x".into(),
            marks: Vec::new(),
        }],
        selection_intent: SelectionIntent::UseOperationResult,
        history_policy: HistoryPolicy::Auto,
    };

    let mut cached_view_rejection = fixture();
    let cached_transaction = transaction(&cached_view_rejection, 700_122);
    cached_view_rejection
        .derived_state
        .as_mut()
        .unwrap()
        .rendered_scalars += 1;
    reset_localized_insert_admission_work_for_test();
    assert!(cached_view_rejection
        .compile_typed_transaction(cached_transaction)
        .is_err());
    assert_eq!(take_localized_insert_admission_work_for_test(), 0);

    let mut yrs_scan_rejection = fixture();
    let scan_transaction = transaction(&yrs_scan_rejection, 700_123);
    yrs_scan_rejection.resource_limits.max_input_bytes = 8;
    reset_localized_insert_admission_work_for_test();
    let error = yrs_scan_rejection
        .compile_typed_transaction(scan_transaction)
        .unwrap_err();
    assert_eq!(error.code, "OPERATION_LIMIT_EXCEEDED");
    assert_eq!(error.details.as_ref().unwrap()["field"], "maxInputBytes");
    assert_eq!(take_localized_insert_admission_work_for_test(), 0);
}

#[test]
fn localized_insert_admission_runs_before_mutation_preflight() {
    use crate::yrs_engine::compiler::{set_atomic_failpoint_for_test, AtomicFailpoint};
    use crate::yrs_engine::derived_state::{
        reset_localized_insert_admission_work_for_test,
        take_localized_insert_admission_work_for_test,
    };

    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    hydrate_import_for_compile_test(&mut engine);
    let transaction = TypedTransaction {
        request_id: 700_121,
        base_document_revision: engine.revision(),
        origin: TransactionOrigin::LocalInput,
        operations: vec![TypedOperation::InsertText {
            at: RevisionedPosition {
                offset: 1,
                kind: EditorOffsetKind::Scalar,
                affinity: Affinity::After,
            },
            text: "x".into(),
            marks: Vec::new(),
        }],
        selection_intent: SelectionIntent::UseOperationResult,
        history_policy: HistoryPolicy::Auto,
    };

    reset_localized_insert_admission_work_for_test();
    set_atomic_failpoint_for_test(Some(AtomicFailpoint::MutationPreflight));
    let result = engine.compile_typed_transaction(transaction);
    set_atomic_failpoint_for_test(None);

    assert!(result.is_err());
    assert_eq!(take_localized_insert_admission_work_for_test(), 1);
}

#[test]
fn admission_evidence_rejects_unsupported_selection_and_history_contracts() {
    let mut engine = transaction_engine();
    engine
        .import_json(
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
            TransactionOrigin::DocumentImport,
        )
        .unwrap();
    let point = RevisionedPosition {
        offset: 1,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::After,
    };
    let transaction = |selection_intent, history_policy| TypedTransaction {
        request_id: 70_013,
        base_document_revision: engine.revision(),
        origin: TransactionOrigin::LocalInput,
        operations: vec![TypedOperation::InsertText {
            at: point,
            text: "x".into(),
            marks: Vec::new(),
        }],
        selection_intent,
        history_policy,
    };

    assert!(engine
        .compile_typed_transaction(transaction(SelectionIntent::Preserve, HistoryPolicy::Auto,))
        .unwrap()
        .localized_textblock_edit_admission
        .is_none());
    assert!(engine
        .compile_typed_transaction(transaction(
            SelectionIntent::UseOperationResult,
            HistoryPolicy::Skip,
        ))
        .unwrap()
        .localized_textblock_edit_admission
        .is_none());
}

#[test]
fn localized_insert_admission_eligibility_is_exact() {
    let fixture = |marked: bool| {
        let mut engine = transaction_engine();
        let json = if marked {
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","marks":[{"type":"bold"}],"text":"abc"}]}]}"#
        } else {
            r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#
        };
        engine
            .import_json(json, TransactionOrigin::DocumentImport)
            .unwrap();
        hydrate_import_for_compile_test(&mut engine);
        engine
    };
    let point = |offset| RevisionedPosition {
        offset,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::After,
    };
    let transaction = |engine: &YrsDocumentEngine,
                       origin,
                       at,
                       text: &str,
                       marks,
                       selection_intent,
                       history_policy| TypedTransaction {
        request_id: 700_131,
        base_document_revision: engine.revision(),
        origin,
        operations: vec![TypedOperation::InsertText {
            at,
            text: text.into(),
            marks,
        }],
        selection_intent,
        history_policy,
    };

    let engine = fixture(false);
    for origin in [
        TransactionOrigin::LocalInput,
        TransactionOrigin::LocalCommand,
        TransactionOrigin::LocalApi,
    ] {
        assert!(engine
            .compile_typed_transaction(transaction(
                &engine,
                origin,
                point(1),
                "x",
                Vec::new(),
                SelectionIntent::UseOperationResult,
                HistoryPolicy::Auto,
            ))
            .unwrap()
            .localized_textblock_edit_admission
            .is_some());
    }

    for leaf_edge in [point(0), point(3)] {
        assert!(engine
            .compile_typed_transaction(transaction(
                &engine,
                TransactionOrigin::LocalInput,
                leaf_edge,
                "x",
                Vec::new(),
                SelectionIntent::UseOperationResult,
                HistoryPolicy::Auto,
            ))
            .unwrap()
            .localized_textblock_edit_admission
            .is_some());
    }

    for origin in [
        TransactionOrigin::LocalInput,
        TransactionOrigin::LocalCommand,
        TransactionOrigin::LocalApi,
    ] {
        assert!(engine
            .compile_typed_transaction(transaction(
                &engine,
                origin,
                point(1),
                "x",
                Vec::new(),
                SelectionIntent::UseOperationResult,
                HistoryPolicy::Boundary,
            ))
            .unwrap()
            .localized_textblock_edit_admission
            .is_some());
    }
    assert!(engine
        .compile_typed_transaction(transaction(
            &engine,
            TransactionOrigin::LocalInput,
            point(1),
            "x",
            Vec::new(),
            SelectionIntent::UseOperationResult,
            HistoryPolicy::Skip,
        ))
        .unwrap()
        .localized_textblock_edit_admission
        .is_none());
    assert!(engine
        .compile_typed_transaction(transaction(
            &engine,
            TransactionOrigin::LocalInput,
            point(1),
            "x",
            Vec::new(),
            SelectionIntent::Preserve,
            HistoryPolicy::Auto,
        ))
        .unwrap()
        .localized_textblock_edit_admission
        .is_none());
    assert!(engine
        .compile_typed_transaction(transaction(
            &engine,
            TransactionOrigin::LocalInput,
            point(1),
            "x",
            Vec::new(),
            SelectionIntent::Set(SelectionInput::Text {
                anchor: point(1),
                head: point(1),
            }),
            HistoryPolicy::Auto,
        ))
        .unwrap()
        .localized_textblock_edit_admission
        .is_none());

    let mut multiple = transaction(
        &engine,
        TransactionOrigin::LocalInput,
        point(1),
        "x",
        Vec::new(),
        SelectionIntent::UseOperationResult,
        HistoryPolicy::Auto,
    );
    multiple.operations.push(multiple.operations[0].clone());
    assert!(engine
        .compile_typed_transaction(multiple)
        .unwrap()
        .localized_textblock_edit_admission
        .is_none());

    let marked_engine = fixture(true);
    let bold = vec![Mark::new("bold".into(), HashMap::new())];
    assert!(marked_engine
        .compile_typed_transaction(transaction(
            &marked_engine,
            TransactionOrigin::LocalInput,
            point(1),
            "x",
            bold,
            SelectionIntent::UseOperationResult,
            HistoryPolicy::Auto,
        ))
        .unwrap()
        .localized_textblock_edit_admission
        .is_some());
    assert!(marked_engine
        .compile_typed_transaction(transaction(
            &marked_engine,
            TransactionOrigin::LocalInput,
            point(1),
            "x",
            Vec::new(),
            SelectionIntent::UseOperationResult,
            HistoryPolicy::Auto,
        ))
        .unwrap()
        .localized_textblock_edit_admission
        .is_none());
}

#[test]
fn localized_insert_admission_preserves_generic_results_errors_and_full_pass_counts() {
    use crate::yrs_engine::observability::{
        reset_full_pass_counts_for_test, take_full_pass_counts_for_test,
    };

    let fixture = || {
        let mut engine = transaction_engine();
        engine
            .import_json(
                r#"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"abc"}]}]}"#,
                TransactionOrigin::DocumentImport,
            )
            .unwrap();
        hydrate_import_for_compile_test(&mut engine);
        engine
    };
    let transaction = |engine: &YrsDocumentEngine, request_id, marks| TypedTransaction {
        request_id,
        base_document_revision: engine.revision(),
        origin: TransactionOrigin::LocalInput,
        operations: vec![TypedOperation::InsertText {
            at: RevisionedPosition {
                offset: 1,
                kind: EditorOffsetKind::Scalar,
                affinity: Affinity::After,
            },
            text: "x".into(),
            marks,
        }],
        selection_intent: SelectionIntent::UseOperationResult,
        history_policy: HistoryPolicy::Auto,
    };

    let mut admitted = fixture();
    reset_full_pass_counts_for_test();
    let admitted_result = admitted
        .apply_typed_transaction_with_result(transaction(&admitted, 700_132, Vec::new()))
        .unwrap();
    let admitted_counts = take_full_pass_counts_for_test();

    let mut generic = fixture();
    generic.derived_state.as_mut().unwrap().localized_text_index = None;
    reset_full_pass_counts_for_test();
    let generic_result = generic
        .apply_typed_transaction_with_result(transaction(&generic, 700_132, Vec::new()))
        .unwrap();
    let generic_counts = take_full_pass_counts_for_test();

    assert_eq!(admitted_result, generic_result);
    assert_eq!(admitted.document_json(), generic.document_json());
    assert_eq!(admitted_counts.ordinary_step_applications, 0);
    assert_eq!(generic_counts.ordinary_step_applications, 1);
    assert_eq!(admitted.can_undo(), generic.can_undo());
    assert_eq!(admitted.can_redo(), generic.can_redo());

    let admitted_undo = admitted.undo(700_141).unwrap();
    let generic_undo = generic.undo(700_141).unwrap();
    assert_eq!(admitted_undo, generic_undo);
    assert_eq!(admitted.document_json(), generic.document_json());
    assert_eq!(admitted.can_undo(), generic.can_undo());
    assert_eq!(admitted.can_redo(), generic.can_redo());

    let admitted_redo = admitted.redo(700_142).unwrap();
    let generic_redo = generic.redo(700_142).unwrap();
    assert_eq!(admitted_redo, generic_redo);
    assert_eq!(admitted.document_json(), generic.document_json());
    assert_eq!(admitted.can_undo(), generic.can_undo());
    assert_eq!(admitted.can_redo(), generic.can_redo());

    let invalid_mark = vec![Mark::new("unknown".into(), HashMap::new())];
    let mut admitted_error_engine = fixture();
    let mut generic_error_engine = fixture();
    generic_error_engine
        .derived_state
        .as_mut()
        .unwrap()
        .localized_text_index = None;
    let admitted_error = admitted_error_engine
        .apply_typed_transaction_with_result(transaction(
            &admitted_error_engine,
            700_133,
            invalid_mark.clone(),
        ))
        .unwrap_err();
    let generic_error = generic_error_engine
        .apply_typed_transaction_with_result(transaction(
            &generic_error_engine,
            700_133,
            invalid_mark,
        ))
        .unwrap_err();
    assert_eq!(admitted_error, generic_error);
    assert_eq!(
        admitted_error_engine.document_json(),
        generic_error_engine.document_json()
    );
}

include!("localized_compilation/insert_parity.rs");

include!("localized_compilation/render_evidence.rs");

include!("localized_compilation/optional_indexes.rs");

include!("localized_compilation/active_state_evidence.rs");

include!("localized_compilation/active_state_parity.rs");

#[test]
fn a_lazily_materialized_canonical_value_equals_eager_derivation() {
    use crate::test_support::large_table_fixture::{
        multi_paragraph_cell_document, plain_table_document, session_with_document,
    };
    const TABLE_SIZE: usize = 3;
    const MULTI_PARAGRAPH_SECOND_PARAGRAPH: [u32; 4] = [0, 1, 1, 2];
    use crate::transform::{apply_step, Step};
    use crate::yrs_engine::canonical::{CanonicalArtifact, CanonicalSchemaContext};

    const EQUIVALENCE_SEEDED_STEPS: usize = 200;
    const SEED: u64 = 0x8a4f_31cb;
    const MULTIPLIER: u64 = 6364136223846793005;
    const INCREMENT: u64 = 1442695040888963407;
    const INSERTIONS: [&str; 5] = ["x", "😀", "\"\n", "é", "ab"];
    let fixtures = [
        (
            plain_table_document(TABLE_SIZE, TABLE_SIZE),
            vec![0, 1, 1, 0],
        ),
        (
            serde_json::json!({"type": "doc", "content": [{"type": "paragraph", "content": [{"type": "text", "text": "Prose"}]}]}),
            vec![0],
        ),
        (
            multi_paragraph_cell_document(),
            MULTI_PARAGRAPH_SECOND_PARAGRAPH.to_vec(),
        ),
    ];
    for (fixture, path) in fixtures {
        let session = session_with_document(&fixture);
        let schema = session.engine.schema();
        let context = CanonicalSchemaContext::new(schema);
        let mut document = session.engine.document().unwrap().clone();
        let mut artifact = context.derive(&document).unwrap();
        let mut seed = SEED;
        for step_index in 0..EQUIVALENCE_SEEDED_STEPS {
            seed = seed.wrapping_mul(MULTIPLIER).wrapping_add(INCREMENT);
            let old_block = document.node_at(&path).unwrap();
            let length = old_block.text_content().chars().count() as u32;
            let offset = (seed >> u32::BITS) as u32 % (length + 1);
            let mut position = 0;
            let mut parent = document.root();
            for index in &path {
                for sibling in 0..*index {
                    position += parent.child(sibling as usize).unwrap().node_size();
                }
                parent = parent.child(*index as usize).unwrap();
                position += 1;
            }
            let step = if length > 0 && step_index % INSERTIONS.len() == 0 {
                let from = position + offset.min(length - 1);
                Step::DeleteRange { from, to: from + 1 }
            } else {
                Step::InsertText {
                    pos: position + offset,
                    text: INSERTIONS[seed as usize % INSERTIONS.len()].into(),
                    marks: Vec::new(),
                }
            };
            let (next, _) = apply_step(&document, &step, schema).unwrap();
            crate::yrs_engine::observability::reset_full_pass_counts_for_test();
            let localized = CanonicalArtifact::derive_localized(&artifact, &next, &path)
                .expect("a textblock delta fits");
            let counts = crate::yrs_engine::observability::take_full_pass_counts_for_test();
            assert_eq!(
                counts.canonical_projections, 0,
                "lazy projection at step {step_index}"
            );
            assert_eq!(
                counts.canonical_serializations, 0,
                "lazy serialization at step {step_index}"
            );
            assert_eq!(counts.canonical_hashes, 0, "lazy hash at step {step_index}");
            let eager = context.derive(&next).unwrap();
            assert_eq!(
                localized.serialized_len(),
                eager.serialized_len(),
                "path {path:?}, step {step_index}"
            );
            assert_eq!(
                localized.history_snapshot_retained_charge(),
                eager.history_snapshot_retained_charge(),
                "retention path {path:?}, step {step_index}"
            );
            assert_eq!(
                localized.projected_value(),
                eager.projected_value(),
                "JSON path {path:?}, step {step_index}"
            );
            assert_eq!(
                localized.sha256(),
                eager.sha256(),
                "hash path {path:?}, step {step_index}"
            );
            artifact = localized;
            document = next;
        }
    }
}

#[test]
fn large_table_history_document_snapshots_exceed_the_snapshot_budget() {
    use crate::test_support::large_table_fixture::{plain_table_document, session_with_document};
    use crate::yrs_engine::engine::imports::HISTORY_DOCUMENT_SNAPSHOTS_PER_EDIT;
    const ROWS: usize = 1000;
    const COLUMNS: usize = 20;
    let session = session_with_document(&plain_table_document(ROWS, COLUMNS));
    let state = session.engine.derived_state.as_ref().unwrap();
    let charge = state
        .canonical_artifact
        .history_snapshot_retained_charge()
        .unwrap();
    let budget = session.engine.editing_limits.max_derived_output_bytes;
    eprintln!(
        "canonical retained bytes={}, source document bytes={}, history snapshot budget={budget}",
        charge.canonical_retained_bytes, charge.source_document_retained_bytes
    );
    assert!(charge.canonical_retained_bytes * HISTORY_DOCUMENT_SNAPSHOTS_PER_EDIT > budget);
}

#[test]
fn large_table_native_input_reuses_materialization_costs() {
    use crate::native_transaction_bridge::NativeTransactionBridge;
    use crate::test_support::large_table_fixture::{
        fixture_cell_text, keystroke_cell, plain_table_document, session_with_document,
    };
    const ROWS: usize = 1_000;
    const COLUMNS: usize = 20;
    const OWNER: u64 = 71;
    const REQUEST: u64 = 71_000;
    const EDITS: usize = 4;
    const CHANGED_CELLS_PER_METERING_PASS: usize = 2;
    const CELL_METERING_PASSES: usize = 2;
    const CELL_BOUNDARY_SCALARS: usize = 1;
    let mut session = session_with_document(&plain_table_document(ROWS, COLUMNS));
    let text_len = fixture_cell_text(0, 0).chars().count();
    let caret = keystroke_cell(ROWS, COLUMNS) * (text_len + CELL_BOUNDARY_SCALARS) + text_len;
    for edit in 0..EDITS {
        let epoch = session
            .pin_position_epoch(OWNER, session.engine.revision())
            .unwrap();
        let before = Arc::clone(
            &session
                .engine
                .derived_state
                .as_ref()
                .unwrap()
                .mutation_lookup_seed,
        );
        let request = serde_json::json!({
            "version": 1, "requestId": (REQUEST + edit as u64).to_string(),
            "ownerId": OWNER.to_string(), "positionEpoch": epoch.to_string(),
            "intent": {"type": "insertText", "anchor": caret + edit, "head": caret + edit, "text": "x"},
        }).to_string();
        crate::yrs_engine::derived_state::LocalizedTextLeafIndex::take_carried_leaf_copies_for_test(
        );
        crate::tables::render::CELL_OUTPUT_METER_VISITS.set(0);
        crate::yrs_engine::observability::reset_full_pass_counts_for_test();
        NativeTransactionBridge::new(&mut session)
            .submit_native_intent(&request)
            .unwrap();
        let passes = crate::yrs_engine::observability::take_full_pass_counts_for_test();
        let cell_visits = crate::tables::render::CELL_OUTPUT_METER_VISITS.replace(0);
        let copied_leaves = crate::yrs_engine::derived_state::LocalizedTextLeafIndex::take_carried_leaf_copies_for_test();
        if edit > 0 {
            assert_eq!(
                copied_leaves, 0,
                "native edit {edit} copied unchanged leaf certificates"
            );
            assert_eq!(
                cell_visits,
                CHANGED_CELLS_PER_METERING_PASS * CELL_METERING_PASSES,
                "native edit {edit}: the render transition and the history snapshot charge must \
                 each meter only the old and new changed cell"
            );
        }
        let after = &session
            .engine
            .derived_state
            .as_ref()
            .unwrap()
            .mutation_lookup_seed;
        assert!(
            before.shares_materialization_base_for_test(after),
            "native table edit {edit} cloned the full materialization map"
        );
        assert_eq!(
            passes.canonical_hashes, 1,
            "only the approved over-budget history hash is required for native table edit {edit}"
        );
        assert_eq!(
            passes.mutation_guard_snapshot_requests, 0,
            "native edit {edit} authenticates compiler, live, and candidate guards through the held read scope: {passes:#?}"
        );
        assert_eq!(
            passes.compilation_snapshot_scans, 0,
            "native insertion must not scan the delete set while its read scope remains held"
        );
        assert_eq!(
            passes.compilation_snapshot_reuses, 0,
            "held read-scope evidence requires no snapshot reuse"
        );
        assert!(
            session.engine.doc.try_transact_mut().is_ok(),
            "native edit {edit} left the compilation read lock held after commit"
        );
    }
}

#[test]
fn localized_history_charges_and_eviction_equal_the_generic_path() {
    use crate::native_transaction_bridge::NativeTransactionBridge;
    use crate::test_support::large_table_fixture::{
        plain_table_document, session_with_document_and_editing_limits,
    };
    use crate::yrs_engine::EditingLimits;
    const HISTORY_EVICTION_KEYSTROKES: usize = 40;
    const RETAINED_UNITS: u64 = 16;
    const OWNER_ID: u64 = 71;
    const FIRST_REQUEST_ID: u64 = 100;
    const CARET: u32 = 3;
    let run = |localized: bool| {
        let _clients = crate::test_support::deterministic_clients::DeterministicClients::new();
        let mut session = session_with_document_and_editing_limits(
            &plain_table_document(3, 3),
            EditingLimits {
                max_undo_retained_units: RETAINED_UNITS,
                ..EditingLimits::default()
            },
        );
        let mut records = Vec::new();
        let mut evicted = false;
        for index in 0..HISTORY_EVICTION_KEYSTROKES {
            session.engine.history.force_next_capture_boundary();
            if !localized {
                session.engine.drop_localized_text_index_for_test();
            }
            let epoch = session
                .pin_position_epoch(OWNER_ID, session.engine.revision())
                .unwrap();
            let request = serde_json::json!({
                "version": 1,
                "requestId": (FIRST_REQUEST_ID + index as u64).to_string(),
                "ownerId": OWNER_ID.to_string(),
                "positionEpoch": epoch.to_string(),
                "intent": {"type": "insertText", "anchor": CARET, "head": CARET, "text": "x"},
            })
            .to_string();
            crate::yrs_engine::observability::reset_full_pass_counts_for_test();
            NativeTransactionBridge::new(&mut session)
                .submit_native_intent(&request)
                .unwrap();
            let counts = crate::yrs_engine::observability::take_full_pass_counts_for_test();
            if localized {
                assert_eq!(
                    (
                        counts.canonical_projections,
                        counts.canonical_serializations,
                        counts.canonical_hashes
                    ),
                    (0, 0, 0),
                    "native edit {index}"
                );
            }
            let counts = session.engine.history.stack_depths_for_test();
            evicted |= counts.0 < index + 1;
            records.push((
                counts,
                session.engine.retained_history_for_test(),
                session.engine.document_json().unwrap(),
            ));
        }
        assert!(
            evicted,
            "the fixture must evict before {HISTORY_EVICTION_KEYSTROKES} keystrokes"
        );
        let mut undo_results = Vec::new();
        while session.engine.can_undo() {
            NativeTransactionBridge::new(&mut session)
                .undo(
                    FIRST_REQUEST_ID
                        + HISTORY_EVICTION_KEYSTROKES as u64
                        + undo_results.len() as u64,
                )
                .unwrap();
            undo_results.push((
                session.engine.document_json().unwrap(),
                session.engine.retained_history_for_test(),
                session.engine.resolved_selection().cloned(),
            ));
            assert!(undo_results.len() <= HISTORY_EVICTION_KEYSTROKES);
        }
        (records, undo_results)
    };
    assert_eq!(
        run(true),
        run(false),
        "history charges, stack depth and every retained undo must agree"
    );
}
