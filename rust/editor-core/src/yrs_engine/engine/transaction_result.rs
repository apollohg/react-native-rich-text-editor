use super::commit::CompiledCommitAuthority;
use super::YrsDocumentEngine;
use crate::boundary::ResourceLimits;
use crate::model::Document;
use crate::position::PositionMap;
use crate::schema::Schema;
use crate::selection::Selection;
use crate::tables::admission::TableProjectionIndex;
use crate::tables::command_context::{text_selection_between, text_selection_near_mapped};
use crate::tables::selection::{cell_pair_is_usable, CellSelectionOrigin};
use crate::transform::StepMap;
use crate::yrs_engine;
use crate::yrs_engine::compiler::{
    map_position, node_selection_position, CompiledTransaction, SelectionPlan, StoredMarksPlan,
};
use crate::yrs_engine::{
    surviving_relative_point_to_doc_pos, RelativePoint, RelativeSelection, TransactionOrigin,
};
use std::sync::Arc;
use yrs::types::xml::XmlFragmentRef;
use yrs::ReadTxn;

impl YrsDocumentEngine {
    pub(super) fn prepare_empty_skip_result(
        &self,
        request_id: u64,
        origin: TransactionOrigin,
        selection: &yrs_engine::ResolvedSelection,
        stored_marks: Option<&[crate::model::Mark]>,
        changed: bool,
        state_revision: u64,
    ) -> yrs_engine::OperationResult<yrs_engine::TypedTransactionResult> {
        let current = self
            .derived_state
            .as_ref()
            .ok_or_else(|| yrs_engine::OperationError::engine_not_ready(request_id))?;
        let legacy_selection = yrs_engine::derived_state::resolved_to_legacy(selection);
        let commands = match current.table_command_availability(
            &current.document,
            &self.schema,
            &legacy_selection,
            &self.resource_limits,
            self.editing_limits.max_derived_output_bytes,
            &current.render_blocks,
            self.document_scope_revision(),
        ) {
            Some(commands) => crate::editor_state::command_applicability_with_cached_tables(
                &current.document,
                &self.schema,
                &legacy_selection,
                &self.resource_limits,
                current.document_node_count,
                commands,
            ),
            None => crate::editor_state::command_applicability_with_known_node_count(
                &current.document,
                &self.schema,
                &legacy_selection,
                &self.resource_limits,
                current.document_node_count,
            ),
        };
        let active_state = crate::editor_state::active_state(
            &current.document,
            &self.schema,
            &legacy_selection,
            stored_marks,
            commands,
            &self.resource_limits,
        );
        let result = yrs_engine::TypedTransactionResult {
            request_id,
            origin,
            changed,
            document_revision: self.revision,
            state_revision,
            selection: selection.clone(),
            active_state,
            history_state: crate::editor_state::HistoryState {
                can_undo: self.can_undo(),
                can_redo: self.can_redo(),
            },
            render_update: yrs_engine::RenderUpdate::None,
        };
        self.admit_typed_result(request_id, &result, None)?;
        Ok(result)
    }

    pub(super) fn prepare_typed_result(
        &self,
        compiled: &CompiledTransaction,
        render_update: yrs_engine::RenderUpdate,
        render: &crate::render::incremental::CachedRenderBlocks,
        commit_authority: &CompiledCommitAuthority<'_, '_>,
    ) -> yrs_engine::OperationResult<(
        yrs_engine::TypedTransactionResult,
        Option<Arc<yrs_engine::derived_state::CachedActiveState>>,
    )> {
        let current = self
            .derived_state
            .as_ref()
            .ok_or_else(|| yrs_engine::OperationError::engine_not_ready(compiled.request_id))?;
        let selection = match &compiled.selection_plan {
            SelectionPlan::Preserve => current.resolved_selection.clone(),
            SelectionPlan::Explicit(selection) | SelectionPlan::Mapped(selection) => {
                let (position_map, rendered_text) = compiled
                    .preview_derivations
                    .as_ref()
                    .map(|derivations| (&derivations.position_map, &*derivations.rendered_text))
                    .unwrap_or((&current.position_map, &*current.rendered_text));
                yrs_engine::derived_state::resolved_from_legacy_with_view(
                    &compiled.preview,
                    selection,
                    &self.schema,
                    position_map,
                    rendered_text,
                    &yrs_engine::derived_state::selection_table_index(
                        &compiled.preview,
                        selection,
                        &self.schema,
                        &self.resource_limits,
                    ),
                )
                .ok_or_else(|| {
                    yrs_engine::OperationError::engine_invariant_failed(
                        compiled.request_id,
                        None,
                        "compiled result selection cannot be resolved",
                    )
                })?
            }
        };
        let StoredMarksPlan::Set(stored_marks) = &compiled.stored_marks_plan else {
            return Err(yrs_engine::OperationError::engine_invariant_failed(
                compiled.request_id,
                None,
                "compiled result stored-mark plan is not sealed",
            ));
        };
        let legacy_selection = yrs_engine::derived_state::resolved_to_legacy(&selection);
        let document_node_count = compiled
            .preview_derivations
            .as_ref()
            .map(|derivations| derivations.document_node_count)
            .unwrap_or(current.document_node_count);
        let generic_active_state = || {
            yrs_engine::derived_state::record_active_state_generic_build();
            let commands = crate::editor_state::command_applicability_with_known_node_count(
                &compiled.preview,
                &self.schema,
                &legacy_selection,
                &self.resource_limits,
                document_node_count,
            );
            crate::editor_state::active_state(
                &compiled.preview,
                &self.schema,
                &legacy_selection,
                stored_marks.as_deref(),
                commands,
                &self.resource_limits,
            )
        };
        let availability_scope_revision = if compiled.localized_textblock_edit_admission.is_some()
            || compiled.preview.shares_root_storage_with(&current.document)
        {
            self.document_scope_revision()
        } else {
            self.revision.saturating_add(1)
        };
        let table_commands = current.table_command_availability(
            &compiled.preview,
            &self.schema,
            &legacy_selection,
            &self.resource_limits,
            self.editing_limits.max_derived_output_bytes,
            render,
            availability_scope_revision,
        );
        let (active_state, prepared_active_cache) = if let Some(table_commands) = table_commands {
            let commands = crate::editor_state::command_applicability_with_cached_tables(
                &compiled.preview,
                &self.schema,
                &legacy_selection,
                &self.resource_limits,
                document_node_count,
                table_commands,
            );
            (
                crate::editor_state::active_state(
                    &compiled.preview,
                    &self.schema,
                    &legacy_selection,
                    stored_marks.as_deref(),
                    commands,
                    &self.resource_limits,
                ),
                None,
            )
        } else if let Some(transition) = &compiled.prepared_active_state_transition {
            yrs_engine::derived_state::record_active_state_cache_attempt();
            let structural = compiled.localized_textblock_edit_admission.as_ref().map(
                yrs_engine::derived_state::LocalizedTextblockEditAdmission::active_state_structural_seal,
            );
            let validated = if let Some(structural) = structural.as_ref() {
                current.validate_active_state_transition(
                    commit_authority.derived(),
                    transition,
                    structural,
                    &compiled.preview,
                    &selection,
                    stored_marks.as_deref(),
                    &self.resource_limits,
                    &self.editing_limits,
                    self.max_length,
                    self.yrs_state_epoch,
                )
            } else {
                None
            };
            match validated {
                Some(cached) => {
                    yrs_engine::derived_state::record_active_state_candidate_build();
                    let warm_cached = cached.filter(|_| {
                        !yrs_engine::derived_state::active_state_cache_hit_fallback_forced()
                    });
                    let was_warm = warm_cached.is_some();
                    let cached = if let Some(cached) = warm_cached {
                        cached
                    } else {
                        yrs_engine::derived_state::record_active_state_cache_fallback();
                        let generic = generic_active_state();
                        match yrs_engine::derived_state::CachedActiveState::try_new(
                            generic,
                            &self.resource_limits,
                            &self.editing_limits,
                        ) {
                            Ok(cached) => cached,
                            Err(generic) => {
                                let result = yrs_engine::TypedTransactionResult {
                                    request_id: compiled.request_id,
                                    origin: compiled.origin,
                                    changed: current.document != compiled.preview,
                                    document_revision: self.revision,
                                    state_revision: self.state_revision,
                                    selection,
                                    active_state: generic,
                                    history_state: crate::editor_state::HistoryState {
                                        can_undo: self.can_undo(),
                                        can_redo: self.can_redo(),
                                    },
                                    render_update,
                                };
                                self.admit_typed_result(
                                    compiled.request_id,
                                    &result,
                                    Some(render),
                                )?;
                                return Ok((result, None));
                            }
                        }
                    };
                    #[cfg(test)]
                    debug_assert_eq!(
                        cached.value(),
                        &crate::editor_state::active_state_for_debug_invariant(
                            &compiled.preview,
                            &self.schema,
                            &legacy_selection,
                            stored_marks.as_deref(),
                            &self.resource_limits,
                            document_node_count,
                        )
                    );
                    if let Some(active_state) =
                        cached.clone_public(&self.resource_limits, &self.editing_limits)
                    {
                        if was_warm {
                            yrs_engine::derived_state::record_active_state_cache_hit();
                        }
                        (active_state, Some(cached))
                    } else {
                        if was_warm {
                            yrs_engine::derived_state::record_active_state_cache_fallback();
                            (generic_active_state(), None)
                        } else {
                            let generic =
                                yrs_engine::derived_state::CachedActiveState::try_into_value(
                                    cached,
                                )
                                .unwrap_or_else(|cached| cached.value().clone());
                            (generic, None)
                        }
                    }
                }
                None => {
                    yrs_engine::derived_state::record_active_state_cache_fallback();
                    (generic_active_state(), None)
                }
            }
        } else {
            // Non-eligible result paths retain the existing generic behavior
            // and are outside the active-state cache lifecycle counters.
            let commands = crate::editor_state::command_applicability_with_known_node_count(
                &compiled.preview,
                &self.schema,
                &legacy_selection,
                &self.resource_limits,
                document_node_count,
            );
            (
                crate::editor_state::active_state(
                    &compiled.preview,
                    &self.schema,
                    &legacy_selection,
                    stored_marks.as_deref(),
                    commands,
                    &self.resource_limits,
                ),
                None,
            )
        };
        let result = yrs_engine::TypedTransactionResult {
            request_id: compiled.request_id,
            origin: compiled.origin,
            changed: current.document != compiled.preview,
            document_revision: self.revision,
            state_revision: self.state_revision,
            selection,
            active_state,
            history_state: crate::editor_state::HistoryState {
                can_undo: self.can_undo(),
                can_redo: self.can_redo(),
            },
            render_update,
        };
        self.admit_typed_result(compiled.request_id, &result, Some(render))?;
        Ok((result, prepared_active_cache))
    }

    pub(super) fn admit_typed_result(
        &self,
        request_id: u64,
        result: &yrs_engine::TypedTransactionResult,
        render: Option<&crate::render::incremental::CachedRenderBlocks>,
    ) -> yrs_engine::OperationResult<()> {
        let actual = render.map_or_else(
            || result.derived_output_bytes(),
            |render| result.derived_output_bytes_with_render_cache(Some(render)),
        );
        if actual > self.editing_limits.max_derived_output_bytes {
            return Err(yrs_engine::OperationError::document_limit_exceeded(
                request_id,
                None,
                "maxDerivedOutputBytes",
                u64::try_from(self.editing_limits.max_derived_output_bytes).unwrap_or(u64::MAX),
                u64::try_from(actual).unwrap_or(u64::MAX),
            ));
        }
        let render_elements = match &result.render_update {
            yrs_engine::RenderUpdate::None => 0,
            yrs_engine::RenderUpdate::Patch(patch) => patch.blocks.iter().map(Vec::len).sum(),
            yrs_engine::RenderUpdate::Full(blocks) => blocks.iter().map(Vec::len).sum(),
        };
        let render_element_limit = self.resource_limits.max_document_nodes.saturating_mul(3);
        if render_elements > render_element_limit {
            return Err(yrs_engine::OperationError::document_limit_exceeded(
                request_id,
                None,
                "maxDocumentNodes",
                u64::try_from(render_element_limit).unwrap_or(u64::MAX),
                u64::try_from(render_elements).unwrap_or(u64::MAX),
            ));
        }
        let schema_marks = self.schema.all_marks().count();
        let schema_nodes = self.schema.all_nodes().count();
        let active_is_bounded = result.active_state.marks.len() <= schema_marks
            && result.active_state.mark_attrs.len() <= schema_marks
            && result.active_state.allowed_marks.len() <= schema_marks
            && result.active_state.nodes.len()
                <= self.resource_limits.max_document_depth.saturating_add(1)
            && result.active_state.insertable_nodes.len() <= schema_nodes
            && result.active_state.commands.len() <= crate::editor_state::ACTIVE_COMMAND_ENTRIES;
        if !active_is_bounded {
            return Err(yrs_engine::OperationError::document_limit_exceeded(
                request_id,
                None,
                "maxSchemaNodes",
                u64::try_from(schema_nodes.max(schema_marks)).unwrap_or(u64::MAX),
                u64::MAX,
            ));
        }
        Ok(())
    }
}

pub(super) fn affinity_aware_mapped_selection(
    selection: &crate::selection::Selection,
    relative: &yrs_engine::RelativeSelection,
    map: &crate::transform::StepMap,
    preview: &Document,
    schema: &Schema,
    prepared_position_map: Option<&PositionMap>,
) -> crate::selection::Selection {
    let mapped = match (selection, relative) {
        (
            crate::selection::Selection::Text { anchor, head },
            yrs_engine::RelativeSelection::Text {
                anchor: relative_anchor,
                head: relative_head,
            },
        ) => crate::selection::Selection::text(
            map_position(map, *anchor, relative_anchor.affinity),
            map_position(map, *head, relative_head.affinity),
        ),
        (
            crate::selection::Selection::Node { pos },
            yrs_engine::RelativeSelection::Node { point },
        ) => {
            let mapped = map_position(map, *pos, point.affinity);
            if map.map_node_pos(*pos).is_some() {
                crate::selection::Selection::node(mapped)
            } else {
                crate::selection::Selection::cursor(mapped)
            }
        }
        (
            crate::selection::Selection::Cell { anchor, head },
            yrs_engine::RelativeSelection::Cell {
                anchor: relative_anchor,
                head: relative_head,
            },
        ) => crate::selection::Selection::cell(
            map_position(map, *anchor, relative_anchor.affinity),
            map_position(map, *head, relative_head.affinity),
        ),
        (crate::selection::Selection::All, yrs_engine::RelativeSelection::All) => {
            crate::selection::Selection::all()
        }
        (
            crate::selection::Selection::Text { .. },
            yrs_engine::RelativeSelection::Node { .. }
            | yrs_engine::RelativeSelection::Cell { .. }
            | yrs_engine::RelativeSelection::All,
        )
        | (
            crate::selection::Selection::Node { .. },
            yrs_engine::RelativeSelection::Text { .. }
            | yrs_engine::RelativeSelection::Cell { .. }
            | yrs_engine::RelativeSelection::All,
        )
        | (
            crate::selection::Selection::Cell { .. },
            yrs_engine::RelativeSelection::Text { .. }
            | yrs_engine::RelativeSelection::Node { .. }
            | yrs_engine::RelativeSelection::All,
        )
        | (
            crate::selection::Selection::All,
            yrs_engine::RelativeSelection::Text { .. }
            | yrs_engine::RelativeSelection::Node { .. }
            | yrs_engine::RelativeSelection::Cell { .. },
        ) => selection.map(map),
    };
    let owned_position_map;
    let position_map = if let Some(prepared) = prepared_position_map {
        prepared
    } else {
        yrs_engine::derived_state::record_preview_position_map_derivation();
        owned_position_map = PositionMap::build(preview, schema);
        &owned_position_map
    };
    let normalized = mapped.normalized(preview, position_map);
    match normalized {
        crate::selection::Selection::Node { pos } => {
            match node_selection_position(preview, schema, pos) {
                Some(opening) => crate::selection::Selection::node(opening),
                None => crate::selection::Selection::cursor(pos).normalized(preview, position_map),
            }
        }
        selection => selection,
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn surviving_selection<T: ReadTxn>(
    relative: &RelativeSelection,
    legacy: Selection,
    txn: &T,
    fragment: &XmlFragmentRef,
    document: &Document,
    schema: &Schema,
    position_map: &PositionMap,
    table_index: &TableProjectionIndex,
    previous_document: Option<&Document>,
) -> Selection {
    let surviving =
        |point: &RelativePoint| surviving_relative_point_to_doc_pos(txn, fragment, point, schema);
    match (relative, &legacy) {
        (RelativeSelection::Text { anchor, head }, Selection::Text { .. }) => {
            if let (Some(anchor), Some(head)) = (surviving(anchor), surviving(head)) {
                return text_selection_near_mapped(position_map, document, anchor, head);
            }
        }
        (RelativeSelection::Cell { anchor, head }, Selection::Cell { .. }) => {
            if let (Some(anchor), Some(head)) = (surviving(anchor), surviving(head)) {
                return if cell_pair_is_usable(
                    table_index,
                    anchor,
                    head,
                    CellSelectionOrigin::Preserved,
                ) {
                    Selection::cell(anchor, head)
                } else {
                    text_selection_between(position_map, document, anchor, head)
                };
            }
        }
        (RelativeSelection::Node { point }, Selection::Node { .. }) => {
            if let Some(pos) = surviving(point) {
                return affinity_aware_mapped_selection(
                    &Selection::node(pos),
                    relative,
                    &StepMap::empty(),
                    document,
                    schema,
                    Some(position_map),
                );
            }
        }
        _ => {}
    }
    let change = previous_document.map_or_else(StepMap::empty, |previous| {
        StepMap::between(previous, document)
    });
    if let (
        Some(_),
        RelativeSelection::Text { anchor, head },
        Selection::Text {
            anchor: previous_anchor,
            head: previous_head,
        },
    ) = (previous_document, relative, &legacy)
    {
        let place = |position: u32, point: &RelativePoint| {
            position_map
                .backward_cursor_pos(map_position(&change, position, point.affinity), document)
        };
        return Selection::text(place(*previous_anchor, anchor), place(*previous_head, head));
    }
    affinity_aware_mapped_selection(
        &legacy,
        relative,
        &change,
        document,
        schema,
        Some(position_map),
    )
}

pub(super) fn cached_transition_render_update(
    update: crate::render::incremental::CachedRenderTransitionUpdate,
) -> yrs_engine::RenderUpdate {
    match update {
        crate::render::incremental::CachedRenderTransitionUpdate::None => {
            yrs_engine::RenderUpdate::None
        }
        crate::render::incremental::CachedRenderTransitionUpdate::Patch(patch) => {
            yrs_engine::RenderUpdate::Patch(patch)
        }
        crate::render::incremental::CachedRenderTransitionUpdate::Full(blocks) => {
            yrs_engine::RenderUpdate::Full(blocks)
        }
    }
}

pub(super) fn cached_render_operation_error(
    request_id: u64,
    resource_limits: &ResourceLimits,
    error: crate::render::incremental::CachedRenderError,
) -> yrs_engine::OperationError {
    match error {
        crate::render::incremental::CachedRenderError::ResourceLimitExceeded => {
            let limit = resource_limits.max_document_nodes.saturating_mul(3);
            yrs_engine::OperationError::document_limit_exceeded(
                request_id,
                None,
                "maxDocumentNodes",
                u64::try_from(limit).unwrap_or(u64::MAX),
                u64::try_from(limit.saturating_add(1)).unwrap_or(u64::MAX),
            )
        }
        crate::render::incremental::CachedRenderError::InvalidOrderedListStart => {
            yrs_engine::OperationError::document_invalid(
                request_id,
                None,
                "start",
                "ordered-list start attribute is not a readable unsigned integer",
            )
        }
        crate::render::incremental::CachedRenderError::AllocationFailed
        | crate::render::incremental::CachedRenderError::PositionOverflow
        | crate::render::incremental::CachedRenderError::CacheInvariantViolation => {
            yrs_engine::OperationError::engine_invariant_failed(
                request_id,
                None,
                format!("cached render preparation failed: {error:?}"),
            )
        }
    }
}

impl YrsDocumentEngine {
    pub(super) fn prepare_commit_render_transition(
        &self,
        compiled: &CompiledTransaction,
    ) -> yrs_engine::OperationResult<crate::render::incremental::CachedRenderTransition> {
        let current = self
            .derived_state
            .as_ref()
            .ok_or_else(|| yrs_engine::OperationError::engine_not_ready(compiled.request_id))?;
        if let Some(validation) = compiled.prepared_candidate_validation.as_ref() {
            if let Some(cache) = validation.render_blocks().filter(|cache| {
                cache.matches_identity(&compiled.preview, &self.schema_fingerprint)
                    && compiled
                        .canonical_artifact
                        .as_ref()
                        .is_some_and(|artifact| {
                            validation.admits_context(
                                &compiled.preview,
                                artifact,
                                &self.resource_limits,
                                &self.editing_limits,
                                self.max_length,
                                &self.schema_fingerprint,
                                &self.canonical_schema,
                            )
                        })
            }) {
                return Ok(crate::render::incremental::CachedRenderTransition {
                    update: validation
                        .localized_render_update(&current.render_blocks)
                        .unwrap_or_else(|| {
                            current.render_blocks.classify_transition_to(
                                &current.document,
                                &compiled.preview,
                                cache,
                                &compiled.affected_top_level_blocks,
                            )
                        }),
                    rerendered_new_blocks: compiled.preview.root().child_count(),
                    cache: cache.clone(),
                });
            }
        }
        let generic_transition = || {
            current.render_blocks.transition(
                &current.document,
                &compiled.preview,
                &self.schema,
                &[],
                &self.resource_limits,
            )
        };
        let transition = if compiled.localized_semantic_used {
            crate::render::incremental::record_localized_render_transition_attempt();
            let specialized = compiled
                .prepared_derived_evidence
                .as_ref()
                .and_then(|evidence| {
                    evidence.prepare_localized_render_transition(
                        current,
                        &compiled.preview,
                        compiled.preview_derivations.as_ref()?,
                        &compiled.affected_top_level_blocks,
                        &self.schema,
                        &self.schema_fingerprint,
                        &self.resource_limits,
                        &self.editing_limits,
                        self.max_length,
                    )
                });
            match specialized {
                Some(Ok(transition)) => {
                    crate::render::incremental::record_localized_render_transition_success();
                    Ok(transition)
                }
                Some(Err(_)) => {
                    crate::render::incremental::record_localized_render_transition_fallback();
                    generic_transition()
                }
                None => {
                    crate::render::incremental::record_localized_render_transition_fallback();
                    generic_transition()
                }
            }
        } else {
            generic_transition()
        };
        transition.map_err(|error| {
            cached_render_operation_error(compiled.request_id, &self.resource_limits, error)
        })
    }
}

#[cfg(test)]
mod cached_render_error_classification_tests {
    use super::cached_render_operation_error;
    use crate::boundary::ResourceLimits;
    use crate::render::incremental::CachedRenderError;

    fn code(error: CachedRenderError) -> &'static str {
        cached_render_operation_error(7, &ResourceLimits::default(), error).code
    }

    #[test]
    fn an_unreadable_ordered_list_start_is_reported_as_invalid_document_content() {
        assert_eq!(
            code(CachedRenderError::InvalidOrderedListStart),
            "DOCUMENT_INVALID"
        );
        assert_eq!(
            code(CachedRenderError::CacheInvariantViolation),
            "ENGINE_INVARIANT_FAILED"
        );
        assert_eq!(
            code(CachedRenderError::PositionOverflow),
            "ENGINE_INVARIANT_FAILED"
        );
        assert_eq!(
            code(CachedRenderError::ResourceLimitExceeded),
            "DOCUMENT_LIMIT_EXCEEDED"
        );
    }
}

#[cfg(test)]
mod output_meter_tests {
    use super::*;

    #[test]
    fn cached_table_output_admission_preserves_exact_and_one_byte_short_limits() {
        use crate::test_support::large_table_fixture::{
            multi_paragraph_cell_document, session_with_document,
        };
        const REQUEST_ID: u64 = 1;
        let mut session = session_with_document(&multi_paragraph_cell_document());
        let engine = &mut session.engine;
        let render = engine.derived_state.as_ref().unwrap().render_blocks.clone();
        let mut result = engine
            .prepare_empty_skip_result(
                REQUEST_ID,
                TransactionOrigin::LocalApi,
                &yrs_engine::ResolvedSelection::All,
                None,
                false,
                0,
            )
            .unwrap();
        result.render_update = yrs_engine::RenderUpdate::Full(render.materialize());
        let exact = result.derived_output_bytes();
        assert_eq!(
            result.derived_output_bytes_with_render_cache(Some(&render)),
            exact
        );
        engine.editing_limits.max_derived_output_bytes = exact;
        engine
            .admit_typed_result(REQUEST_ID, &result, Some(&render))
            .unwrap();
        engine
            .admit_typed_result(REQUEST_ID, &result, None)
            .unwrap();
        engine.editing_limits.max_derived_output_bytes = exact - 1;
        let cached_error = engine
            .admit_typed_result(REQUEST_ID, &result, Some(&render))
            .unwrap_err();
        let ordinary_error = engine
            .admit_typed_result(REQUEST_ID, &result, None)
            .unwrap_err();
        assert_eq!(cached_error, ordinary_error);
        assert_eq!(cached_error.actual, Some(exact as u64));
        assert_eq!(cached_error.limit, Some((exact - 1) as u64));
    }
}
