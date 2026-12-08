#[test]
fn localized_text_index_proves_same_marked_leaf_edges_and_refuses_mark_changes() {
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let state = initialize_test_document(
        &schema,
        json!({
            "type": "doc",
            "content": [{
                "type": "paragraph",
                "content": [
                    {"type": "text", "text": "a🙂\\\"b", "marks": [{"type": "bold"}]},
                    {"type": "hardBreak"},
                    {"type": "text", "text": "tail"}
                ]
            }]
        }),
    )
    .expect("valid indexed state");
    let leaf = state
        .localized_text_index
        .as_ref()
        .unwrap()
        .leaf(0)
        .expect("first marked leaf");
    let at = leaf.doc_start() + 1;
    let marks = state.localized_text_index.as_ref().unwrap().leaves()[0]
        .resolve(&state.document, &state.position_map)
        .unwrap()
        .marks()
        .to_vec();

    let inserted = "‍x\\\"🙂";
    let proof = state
        .localized_insert_admission_for_test(at, inserted, &marks, &schema, &limits, Some(64), 0)
        .expect("strict-inside same-mark insertion is provable");
    assert_eq!(proof.plan.leaf.block_index, 0);
    assert_eq!(proof.plan.leaf.child_ordinal, 0);
    assert_eq!(proof.plan.inserted_scalars, 5);
    assert_eq!(proof.plan.inserted_utf8_bytes, inserted.len());
    assert_eq!(proof.plan.inserted_utf16, 6);
    assert_eq!(proof.plan.next_raw_text_scalars, 14);
    assert_eq!(proof.plan.next_raw_text_utf8_bytes, 22);
    assert_eq!(proof.plan.history_undo_units, 6);
    assert_eq!(proof.document_revision, state.document_revision);
    assert_eq!(proof.state_revision, state.state_revision);
    assert_eq!(proof.yrs_state_epoch, 0);
    assert_eq!(proof.selection, state.resolved_selection);
    assert_eq!(proof.relative_selection, state.relative_selection);
    assert_eq!(
        proof.stored_marks_sha256,
        state
            .stored_marks
            .as_deref()
            .map(|stored_marks| canonical_marks_sha256(stored_marks).unwrap())
    );
    assert_eq!(
        proof.canonical_fingerprint,
        state.canonical_artifact.sha256()
    );
    assert_eq!(
        proof.plan.next_canonical_serialized_len,
        state
            .canonical_artifact
            .serialized_len()
            .checked_add_signed(proof.plan.canonical_growth_bytes)
            .unwrap()
    );
    assert_eq!(
        proof.plan.next_rendered_scalars,
        state.rendered_scalars + proof.plan.inserted_scalars
    );
    assert!(Arc::ptr_eq(&proof.render_seal, &state.render_blocks));
    assert!(Arc::ptr_eq(&proof.lookup_seal, &state.mutation_lookup_seed));

    let (preview, step_map) = crate::transform::apply_step_canonical_marks(
        &state.document,
        &crate::transform::Step::InsertText {
            pos: at,
            text: inserted.into(),
            marks: marks.clone(),
        },
        &schema,
    )
    .unwrap();
    let full_stats = DocumentValidator::validate(&preview, &schema, &limits).unwrap();
    assert_eq!(full_stats, state.validation_certificate.stats());
    let full_artifact = state
        .canonical_artifact
        .schema_context()
        .derive(&preview)
        .unwrap();
    assert_eq!(
        full_artifact.text_scalar_len(),
        proof.plan.next_raw_text_scalars
    );
    assert_eq!(
        full_artifact.text_utf8_bytes(),
        proof.plan.next_raw_text_utf8_bytes
    );
    assert_eq!(
        full_artifact.serialized_len(),
        proof.plan.next_canonical_serialized_len
    );
    let mut full_position_map = state.position_map.clone();
    full_position_map.update(
        &step_map,
        &state.document,
        &preview,
        UpdateMode::InlineTextOnly,
        &schema,
    );
    full_position_map.compact();
    assert_eq!(
        full_position_map.total_scalars(),
        proof.plan.next_rendered_scalars
    );
    let full_rendered = crate::render::rendered_text(&preview, &schema);
    assert_eq!(
        u32::try_from(full_rendered.chars().count()).unwrap(),
        proof.plan.next_rendered_scalars
    );
    let expected_selection = Selection::cursor(at + proof.plan.inserted_scalars);
    let full_resolved = resolved_from_legacy_with_view(
        &preview,
        &expected_selection,
        &schema,
        &full_position_map,
        &full_rendered,
        &crate::tables::admission::TableProjectionIndex::empty(),
    )
    .unwrap();
    assert_eq!(full_resolved, proof.plan.operation_result);
    for edge in [leaf.doc_start(), leaf.doc_end()] {
        let edge_proof = state
            .localized_insert_admission_for_test(edge, "x", &marks, &schema, &limits, Some(64), 0)
            .expect("a same-marked leaf edge joins the existing leaf");
        assert_eq!(edge_proof.plan.leaf, leaf, "edge {edge}");
        assert!(!edge_proof.plan.creates_leaf, "edge {edge}");
    }
    assert!(state
        .localized_insert_admission_for_test(at, "x", &marks, &schema, &limits, Some(9), 0)
        .is_none());
    let mut different_limits = limits.clone();
    different_limits.max_document_nodes -= 1;
    assert!(state
        .localized_insert_admission_for_test(
            at,
            "x",
            &marks,
            &schema,
            &different_limits,
            Some(64),
            0,
        )
        .is_none());
    assert!(state
        .localized_insert_admission_for_test(at, "x", &marks, &schema, &limits, Some(64), 1)
        .is_none());
    for position in [leaf.doc_start(), at, leaf.doc_end()] {
        assert!(
            state
                .localized_insert_admission_for_test(
                    position,
                    "x",
                    &[],
                    &schema,
                    &limits,
                    Some(64),
                    0,
                )
                .is_none(),
            "a mark change at {position} would create a new text leaf"
        );
    }
    let mut stale_index = state;
    stale_index
        .localized_text_index
        .as_mut()
        .unwrap()
        .document_revision += 1;
    assert!(stale_index
        .localized_insert_admission_for_test(at, "x", &marks, &schema, &limits, Some(64), 0)
        .is_none());
}

#[test]
fn localized_text_index_maps_list_prefixes_and_joins_the_leaves_beside_a_void() {
    let schema = tiptap_schema();
    let limits = ResourceLimits::default();
    let state = initialize_test_document(
        &schema,
        json!({
            "type": "doc",
            "content": [{
                "type": "bulletList",
                "content": [{
                    "type": "listItem",
                    "content": [{
                        "type": "paragraph",
                        "content": [
                            {"type": "text", "text": "left"},
                            {"type": "hardBreak"},
                            {"type": "text", "text": "right"}
                        ]
                    }]
                }]
            }]
        }),
    )
    .expect("list fixture is valid");
    let index = state.localized_text_index.as_ref().unwrap();
    assert_eq!(index.leaves().len(), 2);
    let left = &index.leaves()[0];
    let right = &index.leaves()[1];
    assert!(left.scalar_start > 0, "list marker precedes text");
    assert_eq!(left.scalar_end - left.scalar_start, 4);
    assert_eq!(right.scalar_end - right.scalar_start, 5);
    assert_eq!(left.utf16_end - left.utf16_start, 4);
    assert_eq!(left.text_utf8_bytes, 4);
    assert!(state
        .localized_insert_admission_for_test(
            left.doc_start + 1,
            "🙂",
            &[],
            &schema,
            &limits,
            None,
            0,
        )
        .is_some());
    assert!(right.doc_start > left.doc_end);
    for (position, joined) in [(left.doc_end, left), (right.doc_start, right)] {
        let proof = state
            .localized_insert_admission_for_test(position, "x", &[], &schema, &limits, None, 0)
            .expect("text beside a void joins its adjoining same-marked leaf");
        assert_eq!(proof.plan.leaf, *joined, "position {position}");
    }
}

#[test]
fn localized_text_index_build_is_linear_and_lookup_is_logarithmic() {
    let schema = tiptap_schema();
    let content = (0..128)
        .map(|index| {
            json!({
                "type": "paragraph",
                "content": [{"type": "text", "text": format!("leaf-{index:03}")}]
            })
        })
        .collect::<Vec<_>>();
    reset_localized_index_metrics_for_test();
    let state = initialize_test_document(&schema, json!({"type": "doc", "content": content}))
        .expect("bounded index fixture");
    let (path_hops, build_visits, _, path_copy_elements, _) =
        take_localized_index_metrics_for_test();
    assert_eq!(path_hops, 256);
    assert_eq!(build_visits, 257);
    assert_eq!(path_copy_elements, 0);

    let index = state.localized_text_index.as_ref().unwrap();
    let last = index.leaf(index.leaf_count() - 1).unwrap();
    reset_localized_index_metrics_for_test();
    assert!(index
        .joined_leaf(last.block_index, last.doc_start + 1, last.marks_sha256)
        .is_some());
    let (_, _, comparisons, _, _) = take_localized_index_metrics_for_test();
    assert!(
        comparisons <= 8,
        "128 sorted intervals need at most 8 probes"
    );
}

#[test]
fn localized_text_index_visits_nested_document_once_at_one_x_and_two_x_scale() {
    fn metrics(paragraphs: usize) -> (usize, usize) {
        let schema = tiptap_schema();
        let content = (0..paragraphs)
            .map(|index| {
                json!({
                    "type": "paragraph",
                    "content": [{"type": "text", "text": format!("leaf-{index}")}]
                })
            })
            .collect::<Vec<_>>();
        reset_localized_index_metrics_for_test();
        let state = initialize_test_document(
            &schema,
            json!({
                "type": "doc",
                "content": [{"type": "blockquote", "content": content}]
            }),
        )
        .expect("nested fixture remains valid");
        assert_eq!(
            state.localized_text_index.as_ref().unwrap().leaves().len(),
            paragraphs
        );
        let (path_hops, node_visits, _, path_copy_elements, _) =
            take_localized_index_metrics_for_test();
        assert_eq!(path_copy_elements, 0);
        (path_hops, node_visits)
    }

    assert_eq!(metrics(64), (129, 130));
    assert_eq!(metrics(128), (257, 258));
}

#[test]
fn localized_text_index_deep_wide_block_discovery_has_zero_path_comparisons() {
    fn metrics(depth: usize, block_count: usize) -> (usize, usize, usize) {
        let schema = tiptap_schema();
        let paragraphs = (0..block_count)
            .map(|index| {
                json!({
                    "type": "paragraph",
                    "content": [{"type": "text", "text": format!("leaf-{index}")}]
                })
            })
            .collect::<Vec<_>>();
        let mut nested = json!({"type": "blockquote", "content": paragraphs});
        for _ in 1..depth {
            nested = json!({"type": "blockquote", "content": [nested]});
        }

        reset_localized_index_metrics_for_test();
        let state = initialize_test_document(&schema, json!({"type": "doc", "content": [nested]}))
            .expect("deep and wide fixture remains valid");
        assert_eq!(
            state.localized_text_index.as_ref().unwrap().leaves().len(),
            block_count
        );
        let (path_hops, node_visits, _, path_copy_elements, path_comparison_elements) =
            take_localized_index_metrics_for_test();
        assert_eq!(path_copy_elements, 0);
        (path_hops, node_visits, path_comparison_elements)
    }

    assert_eq!(metrics(24, 32), (24 + 64, 24 + 64 + 1, 0));
    assert_eq!(metrics(48, 64), (48 + 128, 48 + 128 + 1, 0));
}

#[test]
fn localized_text_index_deep_fragmented_leaf_scaling_has_no_path_copies() {
    fn metrics(depth: usize, leaf_count: usize) -> (usize, usize, usize, usize) {
        let schema = tiptap_schema();
        let leaves = (0..leaf_count)
            .map(|index| {
                json!({
                    "type": "text",
                    "text": "x",
                    "marks": [{
                        "type": "link",
                        "attrs": {"href": format!("https://example.test/{index}")}
                    }]
                })
            })
            .collect::<Vec<_>>();
        let mut nested = json!({"type": "paragraph", "content": leaves});
        for _ in 0..depth {
            nested = json!({"type": "blockquote", "content": [nested]});
        }

        reset_localized_index_metrics_for_test();
        let state = initialize_test_document(&schema, json!({"type": "doc", "content": [nested]}))
            .expect("deep fragmented fixture remains valid");
        let index = state.localized_text_index.as_ref().unwrap();
        assert_eq!(index.leaves().len(), leaf_count);
        assert_eq!(
            index.retained_bytes(),
            index
                .leaves
                .capacity()
                .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())
                .unwrap()
        );
        let (path_hops, node_visits, _, path_copy_elements, path_comparison_elements) =
            take_localized_index_metrics_for_test();
        assert_eq!(path_comparison_elements, 0);
        (
            path_hops,
            node_visits,
            path_copy_elements,
            index.retained_bytes(),
        )
    }

    let depth = 24;
    let one_x = metrics(depth, 32);
    let two_x = metrics(depth, 64);
    assert_eq!(one_x.0, depth + 32 + 1);
    assert_eq!(one_x.1, depth + 32 + 2);
    assert_eq!(one_x.2, 0);
    assert_eq!(two_x.0, depth + 64 + 1);
    assert_eq!(two_x.1, depth + 64 + 2);
    assert_eq!(two_x.2, 0);
    assert_eq!(
        one_x.3,
        32 * std::mem::size_of::<LocalizedTextLeafCertificate>()
    );
    assert_eq!(two_x.3, 2 * one_x.3);
}

#[test]
fn localized_text_index_retains_fixed_mark_digests_not_mark_payloads() {
    let schema = tiptap_schema();
    let content = (0..256)
        .map(|index| {
            json!({
                "type": "text",
                "text": "x",
                "marks": [{
                    "type": "link",
                    "attrs": {"href": format!("https://example.test/{index}/{}", "z".repeat(2048))}
                }]
            })
        })
        .collect::<Vec<_>>();
    let state = initialize_test_document(
        &schema,
        json!({
            "type": "doc",
            "content": [{"type": "paragraph", "content": content}]
        }),
    )
    .expect("large marked fixture remains valid");
    let index = state.localized_text_index.as_ref().unwrap();
    assert_eq!(index.leaves().len(), 256);
    assert!(index.retained_bytes() < 64 * 1024);
    for leaf in index.leaves() {
        let live = leaf.resolve(&state.document, &state.position_map).unwrap();
        assert_eq!(
            canonical_marks_sha256(live.marks()).unwrap(),
            leaf.marks_sha256
        );
    }
}

#[test]
fn localized_text_index_is_bounded_for_ascii_and_non_bmp_and_fails_closed_on_allocation() {
    let schema = tiptap_schema();
    for text in ["a".repeat(16_384), "🙂".repeat(4_096)] {
        let state = initialize_test_document(
            &schema,
            json!({
                "type": "doc",
                "content": [{"type": "paragraph", "content": [{"type": "text", "text": text}]}]
            }),
        )
        .expect("maximum-shaped text builds without per-scalar side arrays");
        assert!(
            state
                .localized_text_index
                .as_ref()
                .unwrap()
                .retained_bytes()
                <= ResourceLimits::default().max_input_bytes
        );
    }

    force_localized_index_allocation_failure_for_test(true);
    let failed = initialize_test_document(
        &schema,
        json!({
            "type": "doc",
            "content": [{"type": "paragraph", "content": [{"type": "text", "text": "abc"}]}]
        }),
    );
    force_localized_index_allocation_failure_for_test(false);
    let state = failed.expect("optional evidence failure must not reject derived state");
    assert!(state.localized_text_index.is_none());
}

#[test]
fn localized_text_index_fails_closed_at_each_fallible_allocation_stage() {
    let schema = tiptap_schema();
    for stage in [
        LocalizedIndexAllocationStage::InitialLeafCapacity,
        LocalizedIndexAllocationStage::TraversalPath,
        LocalizedIndexAllocationStage::LeafGrowth,
    ] {
        force_localized_index_allocation_stage_for_test(Some(stage));
        let state = initialize_test_document(
            &schema,
            json!({
                "type": "doc",
                "content": [{
                    "type": "paragraph",
                    "content": [
                        {"type": "text", "text": "ab"},
                        {"type": "hardBreak"},
                        {"type": "text", "text": "cd"}
                    ]
                }]
            }),
        )
        .expect("optional index allocation failure must not reject derived state");
        force_localized_index_allocation_stage_for_test(None);
        assert!(state.localized_text_index.is_none(), "stage {stage:?}");
    }
}

#[test]
fn localized_text_index_counts_inline_content_node_scalars() {
    use crate::test_support::inline_node_schema::{inline_tag_schema, tag_doc_json};

    let schema = inline_tag_schema();
    let state = initialize_test_document(&schema, tag_doc_json()).expect("valid indexed state");
    let leaves = state
        .localized_text_index
        .as_ref()
        .expect("a document holding an inline content node keeps its text leaf index")
        .leaves();
    let node_scalars = crate::render::inline_content_node_scalar_len(
        state.document.root().child(0).unwrap().child(1).unwrap(),
        &schema,
    );
    assert_eq!(
        leaves
            .iter()
            .map(|leaf| (
                leaf.doc_start,
                leaf.doc_end,
                leaf.scalar_start,
                leaf.scalar_end
            ))
            .collect::<Vec<_>>(),
        [(1, 3, 0, 2), (7, 9, 2 + node_scalars, 4 + node_scalars)],
        "only the paragraph's own text is addressable, after the node's scalars"
    );
    for leaf in &leaves {
        assert_eq!(
            state
                .position_map
                .doc_to_scalar(leaf.doc_start, &state.document),
            leaf.scalar_start
        );
        assert_eq!(
            state
                .position_map
                .doc_to_scalar(leaf.doc_end, &state.document),
            leaf.scalar_end
        );
    }
    assert_eq!(state.rendered_scalars, state.position_map.total_scalars());
}
