use crate::model::{Document, Node};
use crate::position::update::UpdateMode;
use crate::position::{InlineNodeExit, PositionMap};
use crate::schema::Schema;
use crate::selection::Selection;
use crate::tables::admission::ProjectionFailure;
use crate::tables::admission::TableProjectionIndex;
use crate::tables::selection::{
    admit_cell_opening, admit_cell_pair, admit_exact_cell_opening, snap_cell_selection,
    CellAdmission, CELL_SELECTION_ANCHOR_FIELD, CELL_SELECTION_HEAD_FIELD, CELL_SELECTION_INVALID,
    CELL_SELECTION_PROJECTION_EXHAUSTED, CELL_SELECTION_PROJECTION_INVALID,
};
use crate::transform::StepMap;
use crate::yrs_engine;
use crate::yrs_engine::compiler::positions::{
    map_position, resolve_position, resolve_position_exiting,
};
use crate::yrs_engine::compiler::{
    base_position_map, base_rendered_text, CachedCompilationView, CompilationContext, SelectionPlan,
};
use crate::yrs_engine::{
    OperationError, OperationResult, SelectionIntent, TypedOperation, TypedTransaction,
};

pub(super) fn planned_relative_selection<T: yrs::ReadTxn>(
    context: CompilationContext<'_>,
    transaction: &TypedTransaction,
    txn: &T,
    fragment: &yrs::types::xml::XmlFragmentRef,
    cached_view: Option<CachedCompilationView<'_>>,
) -> OperationResult<Option<yrs_engine::RelativeSelection>> {
    let SelectionIntent::Set(selection) = &transaction.selection_intent else {
        return Ok(None);
    };
    let owned_rendered;
    let owned_map;
    let (rendered, map, block_branch_index) = if let Some(cached) = cached_view {
        (
            cached.rendered_text,
            cached.position_map,
            cached.block_branch_index,
        )
    } else {
        owned_rendered = base_rendered_text(context.document, context.schema);
        owned_map = base_position_map(context.document, context.schema);
        (owned_rendered.as_str(), &owned_map, None)
    };
    let relative_point =
        |field: &'static str, point: yrs_engine::RevisionedPosition, exit: InlineNodeExit| {
            yrs_engine::revisioned_position_to_relative_point(
                txn,
                fragment,
                point,
                rendered,
                map,
                context.document,
                context.schema,
                block_branch_index,
                exit,
            )
            .ok_or_else(|| {
                OperationError::selection_position_invalid(
                    transaction.request_id,
                    field,
                    "selection cannot be represented with the requested Yrs affinity",
                )
            })
        };
    let text = |anchor, head| {
        let (anchor_exit, head_exit) =
            yrs_engine::position::inline_node_exits(anchor, head, rendered, map);
        Ok(yrs_engine::RelativeSelection::Text {
            anchor: relative_point("selection.anchor", anchor, anchor_exit)?,
            head: relative_point("selection.head", head, head_exit)?,
        })
    };
    let relative = match selection {
        yrs_engine::SelectionInput::Text { anchor, head } => text(*anchor, *head)?,
        yrs_engine::SelectionInput::Node { at } => {
            let opening = resolve_node_opening(
                context.document,
                context.schema,
                *at,
                rendered,
                map,
                transaction.request_id,
            )?;
            let point = yrs_engine::position::doc_pos_to_relative_point(
                txn,
                fragment,
                opening,
                at.affinity(),
                context.schema,
            )
            .ok_or_else(|| {
                OperationError::selection_position_invalid(
                    transaction.request_id,
                    "selection.at",
                    "node selection opening cannot be represented with the requested Yrs affinity",
                )
            })?;
            yrs_engine::RelativeSelection::Node { point }
        }
        yrs_engine::SelectionInput::Cell { anchor, head } => {
            let index = TableProjectionIndex::derive_or_fallback(
                context.document,
                context.schema,
                context.resource_limits,
            );
            let cell_point = |field: &'static str, point: yrs_engine::CellSelectionPoint| {
                let opening = resolve_cell_opening(
                    &index,
                    point,
                    rendered,
                    map,
                    context.document,
                    transaction.request_id,
                    field,
                )?;
                yrs_engine::doc_pos_to_relative_point(
                    txn,
                    fragment,
                    opening,
                    point.affinity(),
                    context.schema,
                )
                .ok_or_else(|| {
                    OperationError::selection_position_invalid(
                        transaction.request_id,
                        field,
                        "cell selection cannot be represented with the requested Yrs affinity",
                    )
                })
            };
            yrs_engine::RelativeSelection::Cell {
                anchor: cell_point(CELL_SELECTION_ANCHOR_FIELD, *anchor)?,
                head: cell_point(CELL_SELECTION_HEAD_FIELD, *head)?,
            }
        }
        yrs_engine::SelectionInput::All => yrs_engine::RelativeSelection::All,
    };
    Ok(Some(relative))
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn resolve_cell_opening(
    index: &TableProjectionIndex,
    point: yrs_engine::CellSelectionPoint,
    rendered_text: &str,
    position_map: &PositionMap,
    document: &Document,
    request_id: u64,
    field: &'static str,
) -> OperationResult<u32> {
    let admitted = match point {
        yrs_engine::CellSelectionPoint::Editor(point) => {
            let document_position = yrs_engine::position::editor_offset_to_doc_pos(
                point.offset,
                point.kind,
                rendered_text,
                position_map,
                document,
                InlineNodeExit::Nearest,
            )
            .ok_or_else(|| {
                OperationError::selection_position_invalid(
                    request_id,
                    field,
                    format!("{field} is outside the current document"),
                )
            })?;
            admit_cell_opening(index, document_position)
        }
        yrs_engine::CellSelectionPoint::Document { opening, .. } => {
            admit_exact_cell_opening(index, opening)
        }
    };
    admitted.map_err(|admission| cell_admission_error(request_id, field, admission))
}

pub(crate) fn cell_admission_error(
    request_id: u64,
    field: &'static str,
    admission: CellAdmission,
) -> OperationError {
    match admission {
        CellAdmission::ProjectionUnavailable(ProjectionFailure::ResourceExhausted) => {
            OperationError::operation_resource_exhausted(
                request_id,
                field,
                CELL_SELECTION_PROJECTION_EXHAUSTED,
            )
        }
        CellAdmission::ProjectionUnavailable(ProjectionFailure::Structural) => {
            OperationError::document_invalid(
                request_id,
                None,
                field,
                CELL_SELECTION_PROJECTION_INVALID,
            )
        }
        CellAdmission::Admitted | CellAdmission::NotCells => {
            OperationError::selection_position_invalid(request_id, field, CELL_SELECTION_INVALID)
        }
    }
}

pub(super) fn position_update_mode(operations: &[TypedOperation]) -> UpdateMode {
    if operations.iter().all(|operation| {
        matches!(
            operation,
            TypedOperation::AddMark { .. }
                | TypedOperation::RemoveMark { .. }
                | TypedOperation::ReplaceMark { .. }
        )
    }) {
        UpdateMode::MarksOnly
    } else if operations.iter().all(|operation| {
        matches!(
            operation,
            TypedOperation::InsertText { .. } | TypedOperation::DeleteRange { .. }
        )
    }) {
        UpdateMode::InlineTextOnly
    } else {
        UpdateMode::Rebuild
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn selection_plan(
    context: CompilationContext<'_>,
    intent: &SelectionIntent,
    rendered_text: &str,
    base_position_map: &PositionMap,
    composed_map: &StepMap,
    operation_result: Option<Selection>,
    request_id: u64,
    preview: &Document,
    prepared_preview_map: Option<&PositionMap>,
) -> OperationResult<SelectionPlan> {
    let owned_preview_map;
    let preview_map = if let Some(prepared) = prepared_preview_map {
        prepared
    } else {
        yrs_engine::derived_state::record_preview_position_map_derivation();
        owned_preview_map = PositionMap::build(preview, context.schema);
        &owned_preview_map
    };
    let uses_preserved_fallback =
        matches!(intent, SelectionIntent::UseOperationResult) && operation_result.is_none();
    let mut candidate = match intent {
        SelectionIntent::Preserve => context
            .selection
            .map(|selection| selection.map(composed_map).normalized(preview, preview_map)),
        SelectionIntent::UseOperationResult => operation_result
            .or_else(|| {
                context
                    .selection
                    .map(|selection| selection.map(composed_map))
            })
            .map(|selection| selection.normalized(preview, preview_map)),
        SelectionIntent::Set(input) => Some(
            match input {
                yrs_engine::SelectionInput::Text { anchor, head } => {
                    let (anchor_exit, head_exit) = yrs_engine::position::inline_node_exits(
                        *anchor,
                        *head,
                        rendered_text,
                        base_position_map,
                    );
                    Selection::text(
                        map_position(
                            composed_map,
                            resolve_position_exiting(
                                request_id,
                                None,
                                "selection.anchor",
                                *anchor,
                                rendered_text,
                                base_position_map,
                                context.document,
                                anchor_exit,
                            )?,
                            anchor.affinity,
                        ),
                        map_position(
                            composed_map,
                            resolve_position_exiting(
                                request_id,
                                None,
                                "selection.head",
                                *head,
                                rendered_text,
                                base_position_map,
                                context.document,
                                head_exit,
                            )?,
                            head.affinity,
                        ),
                    )
                }
                yrs_engine::SelectionInput::Node { at } => Selection::node(map_position(
                    composed_map,
                    resolve_node_opening(
                        context.document,
                        context.schema,
                        *at,
                        rendered_text,
                        base_position_map,
                        request_id,
                    )?,
                    at.affinity(),
                )),
                yrs_engine::SelectionInput::Cell { anchor, head } => {
                    let index = TableProjectionIndex::derive_or_fallback(
                        context.document,
                        context.schema,
                        context.resource_limits,
                    );
                    let opening = |field, point| {
                        resolve_cell_opening(
                            &index,
                            point,
                            rendered_text,
                            base_position_map,
                            context.document,
                            request_id,
                            field,
                        )
                    };
                    Selection::cell(
                        composed_map.map_pos(opening(CELL_SELECTION_ANCHOR_FIELD, *anchor)?),
                        composed_map.map_pos(opening(CELL_SELECTION_HEAD_FIELD, *head)?),
                    )
                }
                yrs_engine::SelectionInput::All => Selection::all(),
            }
            .normalized(preview, preview_map),
        ),
    };

    candidate = admit_cell_candidate(
        context,
        intent,
        candidate,
        request_id,
        preview,
        preview_map,
        uses_preserved_fallback,
    )?;

    if let Some(Selection::Node { pos }) = candidate.as_ref() {
        let pos = *pos;
        if let Some(opening) = node_selection_position(preview, context.schema, pos) {
            candidate = Some(Selection::node(opening));
        } else {
            match intent {
                SelectionIntent::Set(yrs_engine::SelectionInput::Node { .. }) => {
                    return Err(OperationError::selection_position_invalid(
                        request_id,
                        "selection.at",
                        "node selection must target a selectable atom, paragraph, or heading",
                    ));
                }
                SelectionIntent::Preserve => {
                    candidate = Some(Selection::cursor(pos).normalized(preview, preview_map));
                }
                SelectionIntent::UseOperationResult if uses_preserved_fallback => {
                    candidate = Some(Selection::cursor(pos).normalized(preview, preview_map));
                }
                SelectionIntent::UseOperationResult => {
                    return Err(OperationError::engine_invariant_failed(
                        request_id,
                        None,
                        "operation result produced a node selection for a non-selectable node",
                    ));
                }
                SelectionIntent::Set(_) => {
                    return Err(OperationError::engine_invariant_failed(
                        request_id,
                        None,
                        "non-node explicit selection compiled to an invalid node selection",
                    ));
                }
            }
        }
    } else if matches!(
        intent,
        SelectionIntent::Set(yrs_engine::SelectionInput::Node { .. })
    ) {
        return Err(OperationError::engine_invariant_failed(
            request_id,
            None,
            "node selection did not compile to a node selection",
        ));
    }

    match (intent, candidate) {
        (_, None) => Ok(SelectionPlan::Preserve),
        (SelectionIntent::Preserve, Some(_)) if preview == context.document => {
            Ok(SelectionPlan::Preserve)
        }
        (SelectionIntent::Preserve, Some(candidate)) => Ok(SelectionPlan::Mapped(candidate)),
        (SelectionIntent::UseOperationResult, Some(_))
            if uses_preserved_fallback && preview == context.document =>
        {
            Ok(SelectionPlan::Preserve)
        }
        (SelectionIntent::UseOperationResult, Some(candidate)) if uses_preserved_fallback => {
            Ok(SelectionPlan::Mapped(candidate))
        }
        (_, Some(candidate)) => Ok(SelectionPlan::Explicit(candidate)),
    }
}

#[allow(clippy::too_many_arguments)]
fn admit_cell_candidate(
    context: CompilationContext<'_>,
    intent: &SelectionIntent,
    candidate: Option<Selection>,
    request_id: u64,
    preview: &Document,
    preview_map: &PositionMap,
    uses_preserved_fallback: bool,
) -> OperationResult<Option<Selection>> {
    let explicit_cell = matches!(
        intent,
        SelectionIntent::Set(yrs_engine::SelectionInput::Cell { .. })
    );
    let Some(&Selection::Cell { anchor, head }) = candidate.as_ref() else {
        if explicit_cell {
            return Err(OperationError::engine_invariant_failed(
                request_id,
                None,
                "cell selection did not compile to a cell selection",
            ));
        }
        return Ok(candidate);
    };
    let index =
        TableProjectionIndex::derive_or_fallback(preview, context.schema, context.resource_limits);
    let admission = admit_cell_pair(&index, anchor, head);
    if admission == CellAdmission::Admitted {
        return Ok(candidate);
    }
    if explicit_cell {
        return Err(cell_admission_error(
            request_id,
            CELL_SELECTION_ANCHOR_FIELD,
            admission,
        ));
    }
    if matches!(admission, CellAdmission::ProjectionUnavailable(_)) {
        return Ok(candidate);
    }
    match intent {
        SelectionIntent::Preserve => {}
        SelectionIntent::UseOperationResult if uses_preserved_fallback => {}
        SelectionIntent::UseOperationResult => {
            return Err(OperationError::engine_invariant_failed(
                request_id,
                None,
                "operation result produced a cell selection outside a real table",
            ));
        }
        SelectionIntent::Set(_) => {
            return Err(OperationError::engine_invariant_failed(
                request_id,
                None,
                "non-cell explicit selection compiled to an invalid cell selection",
            ));
        }
    }
    Ok(Some(
        snap_cell_selection(&index, anchor, head)
            .unwrap_or_else(|| Selection::cursor(anchor).normalized(preview, preview_map)),
    ))
}

pub(crate) fn selectable_void_at(
    node: &Node,
    target: u32,
    content_start: u32,
    schema: &Schema,
) -> bool {
    let Some(content) = node.content() else {
        return false;
    };
    let mut offset = content_start;
    for child in content.iter() {
        let selectable = child.is_void()
            || schema
                .node(child.node_type())
                .is_some_and(|spec| spec.is_void);
        if selectable && target == offset {
            return true;
        }
        if child.content().is_some()
            && target > offset
            && target < offset.saturating_add(child.node_size())
            && selectable_void_at(child, target, offset.saturating_add(1), schema)
        {
            return true;
        }
        offset = offset.saturating_add(child.node_size());
    }
    false
}

pub(crate) fn node_selection_position(
    document: &Document,
    schema: &Schema,
    position: u32,
) -> Option<u32> {
    if selectable_void_at(document.root(), position, 0, schema) {
        return Some(position);
    }
    if crate::yrs_engine::compiler::positions::direct_attribute_target(document, position)
        .is_some_and(|node| {
            schema
                .node(node.node_type())
                .is_some_and(crate::alignment::eligible)
        })
    {
        return Some(position);
    }
    let resolved = document.resolve(position).ok()?;
    let parent = resolved.parent(document);
    (resolved.parent_offset == 0
        && !resolved.node_path.is_empty()
        && schema
            .node(parent.node_type())
            .is_some_and(crate::alignment::eligible))
    .then(|| position.saturating_sub(1))
}

pub(crate) fn resolve_node_opening(
    document: &Document,
    schema: &Schema,
    point: yrs_engine::NodeSelectionPoint,
    rendered: &str,
    map: &PositionMap,
    request_id: u64,
) -> OperationResult<u32> {
    let invalid = || {
        OperationError::selection_position_invalid(
            request_id,
            "selection.at",
            "node selection must target a selectable atom, paragraph, or heading opening",
        )
    };
    match point {
        yrs_engine::NodeSelectionPoint::Document { opening, .. } => {
            node_selection_position(document, schema, opening)
                .filter(|canonical| *canonical == opening)
                .ok_or_else(invalid)
        }
        yrs_engine::NodeSelectionPoint::Editor(point) => {
            let position = resolve_position(
                request_id,
                None,
                "selection.at",
                point,
                rendered,
                map,
                document,
            )?;
            node_selection_position(document, schema, position).ok_or_else(invalid)
        }
    }
}
