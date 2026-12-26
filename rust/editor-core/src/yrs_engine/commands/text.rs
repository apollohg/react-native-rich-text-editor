use super::{CommandPlan, PlanningContext, TypedCommand};
use crate::boundary::{BoundedInput, InputKind};
use crate::serialize::{FromHtmlOptions, UnknownTypeMode};
use crate::yrs_engine::derived_state::LocalizedTextblockEdit;
use crate::yrs_engine::{
    Affinity, EditorOffsetKind, HistoryPolicy, OperationError, OperationResult, RevisionedPosition,
    RevisionedRange, SelectionInput, SelectionIntent, StructuralReplacement, TransactionOrigin,
    TypedOperation, TypedTransaction,
};

fn point(offset: u32) -> RevisionedPosition {
    RevisionedPosition {
        offset,
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::After,
    }
}

fn bounded_json_bytes(
    request_id: u64,
    value: &serde_json::Value,
    limit: usize,
) -> OperationResult<usize> {
    struct Counter {
        bytes: usize,
        limit: usize,
    }
    impl std::io::Write for Counter {
        fn write(&mut self, buffer: &[u8]) -> std::io::Result<usize> {
            let actual = self.bytes.saturating_add(buffer.len());
            if actual > self.limit {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::FileTooLarge,
                    "JSON input exceeds its byte limit",
                ));
            }
            self.bytes = actual;
            Ok(buffer.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let mut counter = Counter { bytes: 0, limit };
    serde_json::to_writer(&mut counter, value).map_err(|error| {
        if counter.bytes >= limit || error.io_error_kind() == Some(std::io::ErrorKind::FileTooLarge)
        {
            OperationError::document_limit_exceeded(
                request_id,
                None,
                "maxInputBytes",
                limit as u64,
                counter.bytes.saturating_add(1) as u64,
            )
        } else {
            OperationError::document_invalid(request_id, None, "json", error.to_string())
        }
    })?;
    Ok(counter.bytes)
}

fn selection_range(
    _request_id: u64,
    selection: &crate::yrs_engine::ResolvedSelection,
) -> OperationResult<(u32, u32)> {
    match selection {
        crate::yrs_engine::ResolvedSelection::Text { anchor, head } => Ok((
            anchor.scalar.min(head.scalar),
            anchor.scalar.max(head.scalar),
        )),
        crate::yrs_engine::ResolvedSelection::Cell { .. }
        | crate::yrs_engine::ResolvedSelection::Node { .. }
        | crate::yrs_engine::ResolvedSelection::All => Err(OperationError::transaction_invalid(
            _request_id,
            "selection",
            "text command requires a text selection",
        )),
    }
}

fn transaction_with_selection(
    context: &PlanningContext<'_>,
    operations: Vec<TypedOperation>,
    selection_intent: SelectionIntent,
    history: crate::command_planner::SemanticCommandHistory,
) -> TypedTransaction {
    let selection_intent = if matches!(selection_intent, SelectionIntent::Preserve) {
        context
            .initial_selection
            .cloned()
            .map(SelectionIntent::Set)
            .unwrap_or(SelectionIntent::Preserve)
    } else {
        selection_intent
    };
    let history_policy = semantic_history_policy(history);
    TypedTransaction {
        request_id: context.request_id,
        base_document_revision: context.revision,
        origin: context.origin,
        operations,
        selection_intent,
        history_policy,
    }
}

fn semantic_history_policy(
    history: crate::command_planner::SemanticCommandHistory,
) -> HistoryPolicy {
    match history {
        crate::command_planner::SemanticCommandHistory::InputBoundary
        | crate::command_planner::SemanticCommandHistory::FormatBoundary => HistoryPolicy::Boundary,
    }
}

pub(super) fn semantic_transaction(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    plan: crate::command_planner::SemanticCommandPlan,
) -> OperationResult<CommandPlan> {
    semantic_transaction_impl(context, selection, plan, None)
}

pub(super) fn admitted_semantic_transaction(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    admitted: crate::command_planner::AdmittedSemanticCommandPlan,
) -> OperationResult<CommandPlan> {
    semantic_transaction_impl(context, selection, admitted.plan, Some(admitted.simulated))
}

fn semantic_transaction_impl(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    plan: crate::command_planner::SemanticCommandPlan,
    admitted_simulation: Option<crate::command_planner::SimulatedCommandPlan>,
) -> OperationResult<CommandPlan> {
    if plan.operations.len() > context.editing_limits.max_operations_per_transaction {
        return Err(OperationError::operation_limit_exceeded(
            context.request_id,
            None,
            "maxOperationsPerTransaction",
            context.editing_limits.max_operations_per_transaction as u64,
            plan.operations.len() as u64,
        ));
    }
    crate::tables::mutation_guard::admit_local_mutation(
        context.document,
        context.schema,
        context.resource_limits,
        context.origin,
        &plan.operations,
    )
    .map_err(|refusal| refusal.into_operation_error(context.request_id))?;
    let admitted = admitted_simulation.is_some();
    let simulated = match admitted_simulation {
        Some(simulated) => simulated,
        None => crate::command_planner::simulate_plan(
            context.document,
            context.schema,
            selection,
            &plan,
            context.resource_limits,
        )
        .map_err(|()| {
            OperationError::operation_invalid(
                context.request_id,
                0,
                "command",
                "command simulation failed",
            )
        })?,
    };
    if simulated.document == *context.document {
        return Ok(unchanged_document_selection_plan(context));
    }
    if let Some(preparation) = context
        .preparation
        .filter(|_| is_single_compile_prepared_plan(&plan))
    {
        let prepares_candidate_validation = plan.operations.iter().any(|operation| {
            matches!(
                operation,
                crate::command_planner::SemanticOperation::AddMark { .. }
                    | crate::command_planner::SemanticOperation::RemoveMark { .. }
                    | crate::command_planner::SemanticOperation::WrapInList { .. }
            )
        });
        let localized_marks = match plan.operations.as_slice() {
            [crate::command_planner::SemanticOperation::AddMark { from, to, .. }
            | crate::command_planner::SemanticOperation::RemoveMark { from, to, .. }] => {
                context.derived_state.and_then(|state| {
                    state.localized_mark_candidate(
                        &simulated.document,
                        *from,
                        *to,
                        context.schema,
                        context.canonical_schema,
                        context.resource_limits,
                    )
                })
            }
            _ => None,
        };
        let candidate_seed = (prepares_candidate_validation && localized_marks.is_none())
            .then(|| {
                crate::yrs_engine::compiler::PreparedCandidateSeed::mint(
                    context.request_id,
                    &simulated.document,
                    context.schema,
                    context.canonical_schema,
                    context.resource_limits,
                    context.editing_limits,
                    context.max_length,
                )
            })
            .transpose()?;
        let prepared = if plan.operations.iter().any(|operation| {
            matches!(
                operation,
                crate::command_planner::SemanticOperation::WrapInList { .. }
            )
        }) {
            let prepared_selection = candidate_seed
                .as_ref()
                .expect("prepared wrap retains candidate seed")
                .normalize_selection(&simulated.selection);
            let transaction = structural_fallback_transaction(
                context,
                plan.history,
                &simulated.document,
                &prepared_selection,
            )?;
            is_prepared_root_wrap_shape(&transaction).then_some((transaction, prepared_selection))
        } else {
            preferred_direct_transaction(context, selection, &plan)
                .map(|transaction| (transaction, simulated.selection.clone()))
        };
        if let Some((transaction, prepared_selection)) = prepared {
            let deferred_shape =
                crate::yrs_engine::prepared_admission::DeferredInsertShapeProof::prepare(
                    context.document,
                    plan.operations.as_slice(),
                );
            let allow_deferred_admission =
                deferred_shape.is_some() && (context.allow_deferred_admission)();
            let eager_known_serialized_len = (!allow_deferred_admission)
                .then(|| {
                    deferred_shape.as_ref().and_then(|shape| {
                        context
                            .canonical_artifact
                            .serialized_len()
                            .checked_add(shape.escaped_body_bytes())
                    })
                })
                .flatten();
            let execution_admission = match (
                allow_deferred_admission,
                deferred_shape,
                context
                    .canonical_artifact
                    .admitted_serialized_upper_bound_option(),
            ) {
                (true, Some(shape), Some(base_upper))
                    if base_upper
                        .checked_add(shape.escaped_body_bytes())
                        .is_some_and(|candidate| {
                            candidate <= context.editing_limits.max_derived_output_bytes
                        }) =>
                {
                    let admission =
                        crate::yrs_engine::prepared_admission::DeferredCommandAdmission::prepare(
                            context,
                            &transaction,
                            &simulated,
                            shape,
                        )?;
                    admission.pre_admit_seed_independent()?;
                    crate::yrs_engine::prepared_admission::ExecutionSemanticAdmission::Deferred(
                        admission,
                    )
                }
                _ => {
                    let admission = prepare_eager_semantic_admission(
                        context,
                        &plan,
                        &transaction,
                        &simulated,
                        candidate_seed,
                        localized_marks,
                        eager_known_serialized_len,
                    )?;
                    admission.pre_admit_seed_independent(
                        &transaction,
                        &simulated.document,
                        context.editing_limits,
                    )?;
                    crate::yrs_engine::prepared_admission::ExecutionSemanticAdmission::Eager(
                        admission,
                    )
                }
            };
            preparation.replace(Some(super::PreparedCommandProof {
                document: simulated.document,
                selection: prepared_selection,
                execution_admission,
            }));
            return Ok(CommandPlan::Transaction(transaction));
        }
    }
    let certified = context.validation_certificate().is_some_and(|certificate| {
        certificate.certifies_root_window(
            context.document,
            &simulated.document,
            context.schema,
            context.resource_limits,
        )
    });
    if !certified {
        crate::transform::DocumentValidator::validate(
            &simulated.document,
            context.schema,
            context.resource_limits,
        )
        .map_err(|error| {
            OperationError::document_invalid(context.request_id, None, "command", error.to_string())
        })?;
    }
    if let Some(limit) = context.max_length {
        let actual = simulated.document.root().text_content().chars().count() as u64;
        if crate::yrs_engine::max_length_rejects_growth(limit, actual, || {
            context.document.root().text_content().chars().count() as u64
        }) {
            return Err(OperationError::document_limit_exceeded(
                context.request_id,
                None,
                "maxLength",
                u64::from(limit),
                actual,
            ));
        }
    }
    if let Some(transaction) = direct_transaction(
        context,
        selection,
        &plan,
        &simulated.document,
        &simulated.selection,
    )? {
        return Ok(CommandPlan::Transaction(transaction));
    }
    // Block openings may have no text coordinate; attribute edits must retain their XML nodes.
    let attributes_only = plan.operations.iter().all(|operation| {
        matches!(
            operation,
            crate::command_planner::SemanticOperation::UpdateNodeAttrs { .. }
        )
    });
    if admitted || attributes_only {
        if let Some(transaction) = sealed_batch_transaction(context, selection, &plan, &simulated)?
        {
            return Ok(CommandPlan::Transaction(transaction));
        }
    }
    if attributes_only {
        return Err(OperationError::engine_invariant_failed(
            context.request_id,
            None,
            "attribute-only command could not retain its target XML nodes",
        ));
    }
    let transaction = structural_fallback_transaction(
        context,
        plan.history,
        &simulated.document,
        &simulated.selection,
    )?;
    Ok(CommandPlan::Transaction(transaction))
}

fn unchanged_document_selection_plan(context: &PlanningContext<'_>) -> CommandPlan {
    CommandPlan::SelectionOnly(TypedTransaction {
        request_id: context.request_id,
        base_document_revision: context.revision,
        origin: context.origin,
        operations: Vec::new(),
        selection_intent: SelectionIntent::Preserve,
        history_policy: HistoryPolicy::Skip,
    })
}

fn textblock_local_or_semantic_transaction(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    plan: crate::command_planner::SemanticCommandPlan,
) -> OperationResult<CommandPlan> {
    let Some(state) = context.localized_textblock_state else {
        return semantic_transaction(context, selection, plan);
    };
    if !matches!(
        context.origin,
        TransactionOrigin::LocalInput
            | TransactionOrigin::LocalCommand
            | TransactionOrigin::LocalApi
    ) {
        return semantic_transaction(context, selection, plan);
    }
    let (from, to, text, marks) = match plan.operations.as_slice() {
        [crate::command_planner::SemanticOperation::InsertText { pos, text, marks }] => {
            (*pos, *pos, text.as_str(), marks.as_slice())
        }
        [crate::command_planner::SemanticOperation::DeleteRange { from, to }] => {
            (*from, *to, "", &[][..])
        }
        [crate::command_planner::SemanticOperation::DeleteRange { from, to }, crate::command_planner::SemanticOperation::InsertText { pos, text, marks }]
            if pos == from =>
        {
            (*from, *to, text.as_str(), marks.as_slice())
        }
        _ => return semantic_transaction(context, selection, plan),
    };
    let Some(block_path) = state
        .localized_textblock_path(from)
        .filter(|_| plan.operations.len() <= context.editing_limits.max_operations_per_transaction)
    else {
        return semantic_transaction(context, selection, plan);
    };
    crate::tables::mutation_guard::admit_textblock_ancestry(
        context.document,
        context.schema,
        block_path,
    )
    .map_err(|refusal| refusal.into_operation_error(context.request_id))?;
    let edit = LocalizedTextblockEdit {
        block_path,
        replaced: from..to,
        text,
        marks,
    };
    if state.admits_localized_textblock_edit(
        &edit,
        context.schema,
        context.editing_limits,
        context.max_length,
    ) {
        if let Some(transaction) = preferred_direct_transaction(context, selection, &plan) {
            return Ok(CommandPlan::Transaction(transaction));
        }
    }
    semantic_transaction(context, selection, plan)
}

fn sealed_batch_transaction(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    plan: &crate::command_planner::SemanticCommandPlan,
    simulated: &crate::command_planner::SimulatedCommandPlan,
) -> OperationResult<Option<TypedTransaction>> {
    let Some(batch) = super::structural_batch::structural_edit_batch(
        context.request_id,
        context.document,
        context.schema,
        &plan.operations,
        &simulated.selection,
    )?
    else {
        return Ok(None);
    };
    let transaction = TypedTransaction {
        request_id: context.request_id,
        base_document_revision: context.revision,
        origin: context.origin,
        operations: vec![TypedOperation::EditStructure(batch)],
        selection_intent: SelectionIntent::UseOperationResult,
        history_policy: semantic_history_policy(plan.history),
    };
    let compiled = crate::yrs_engine::compiler::compile_transaction_with_view(
        crate::yrs_engine::compiler::CompilationContext {
            document: context.document,
            selection: Some(selection),
            schema: context.schema,
            resource_limits: context.resource_limits,
            editing_limits: context.editing_limits,
            document_revision: context.revision,
            max_length: context.max_length,
            validation_certificate: context.validation_certificate(),
        },
        transaction.clone(),
        context.compilation_view,
    )?;
    let compiled_selection = match compiled.selection_plan {
        crate::yrs_engine::compiler::SelectionPlan::Preserve => selection.clone(),
        crate::yrs_engine::compiler::SelectionPlan::Mapped(selection)
        | crate::yrs_engine::compiler::SelectionPlan::Explicit(selection) => selection,
    };
    if compiled.preview != simulated.document || compiled_selection != simulated.selection {
        return Err(OperationError::engine_invariant_failed(
            context.request_id,
            None,
            "a sealed structural edit batch did not reproduce its simulated candidate",
        ));
    }
    Ok(Some(transaction))
}

fn is_prepared_root_wrap_shape(transaction: &TypedTransaction) -> bool {
    let [TypedOperation::ReplaceStructure(replacement)] = transaction.operations.as_slice() else {
        return false;
    };
    let (from_child, to_child) = replacement.child_window();
    replacement.parent_path().is_empty()
        && replacement.content().child_count() == 1
        && from_child < to_child
}

fn is_single_compile_prepared_plan(plan: &crate::command_planner::SemanticCommandPlan) -> bool {
    plan.operations.len() == 1
        && plan.operations.iter().all(|operation| {
            matches!(
                operation,
                crate::command_planner::SemanticOperation::InsertText { .. }
                    | crate::command_planner::SemanticOperation::AddMark { .. }
                    | crate::command_planner::SemanticOperation::RemoveMark { .. }
                    | crate::command_planner::SemanticOperation::WrapInList { .. }
            )
        })
}

fn prepare_eager_semantic_admission(
    context: &PlanningContext<'_>,
    plan: &crate::command_planner::SemanticCommandPlan,
    transaction: &TypedTransaction,
    simulated: &crate::command_planner::SimulatedCommandPlan,
    candidate_seed: Option<crate::yrs_engine::compiler::PreparedCandidateSeed>,
    localized_marks: Option<crate::yrs_engine::derived_state::LocalizedMarkCandidate>,
    known_canonical_serialized_len: Option<usize>,
) -> OperationResult<crate::yrs_engine::compiler::PreparedSemanticAdmission> {
    let (undo_units, command_contract_kind) = match &plan.operations[0] {
        crate::command_planner::SemanticOperation::InsertText { text, .. } => (
            text.chars().count() as u64,
            crate::yrs_engine::compiler::PreparedCommandContractKind::None,
        ),
        crate::command_planner::SemanticOperation::AddMark { from, to, .. }
        | crate::command_planner::SemanticOperation::RemoveMark { from, to, .. } => (
            u64::from(to.saturating_sub(*from)),
            crate::yrs_engine::compiler::PreparedCommandContractKind::None,
        ),
        crate::command_planner::SemanticOperation::WrapInList { .. } => (
            0,
            crate::yrs_engine::compiler::PreparedCommandContractKind::RootWrap,
        ),
        _ => unreachable!("prepared eligibility admits only one direct operation"),
    };
    if let Some(candidate) = localized_marks {
        return crate::yrs_engine::compiler::PreparedSemanticAdmission::prepare_localized_marks(
            context.request_id,
            context.revision,
            context.state_revision,
            context.yrs_state_epoch,
            context.canonical_schema,
            context.resource_limits,
            context.editing_limits,
            context.max_length,
            transaction,
            &simulated.document,
            candidate,
            undo_units,
        );
    }
    crate::yrs_engine::compiler::PreparedSemanticAdmission::prepare_single_operation(
        context.request_id,
        context.revision,
        context.state_revision,
        context.yrs_state_epoch,
        context.schema,
        context.canonical_schema,
        context.resource_limits,
        context.editing_limits,
        context.max_length,
        transaction,
        context.document,
        &simulated.document,
        candidate_seed,
        known_canonical_serialized_len,
        undo_units,
        command_contract_kind,
    )
}

pub(super) fn structural_fallback_transaction(
    context: &PlanningContext<'_>,
    history: crate::command_planner::SemanticCommandHistory,
    simulated_document: &crate::model::Document,
    simulated_selection: &crate::selection::Selection,
) -> OperationResult<TypedTransaction> {
    let diff = crate::command_planner::structural_diff_bounded(
        context.document,
        simulated_document,
        context.resource_limits,
    )
    .map_err(|()| {
        OperationError::operation_work_budget_exceeded(
            context.request_id,
            "commandPlanningWork",
            "structural diff exceeded its bounded work budget",
        )
    })?
    .ok_or_else(|| {
        OperationError::operation_invalid(
            context.request_id,
            0,
            "command",
            "command produced no document change",
        )
    })?;
    if !crate::command_planner::prove_structural_diff(
        context.document,
        simulated_document,
        &diff,
        context.schema,
        context.resource_limits,
    )
    .map_err(|()| {
        OperationError::operation_work_budget_exceeded(
            context.request_id,
            "commandPlanningWork",
            "structural replacement proof exceeded its bounded work budget",
        )
    })? {
        return Err(OperationError::operation_invalid(
            context.request_id,
            0,
            "command",
            "structural replacement did not reproduce the simulated candidate",
        ));
    }
    Ok(TypedTransaction {
        request_id: context.request_id,
        base_document_revision: context.revision,
        origin: context.origin,
        operations: vec![TypedOperation::ReplaceStructure(
            StructuralReplacement::new(
                diff.parent_path,
                diff.from_child,
                diff.to_child,
                diff.content,
                simulated_selection.clone(),
            ),
        )],
        selection_intent: SelectionIntent::UseOperationResult,
        history_policy: semantic_history_policy(history),
    })
}

fn direct_typed_operations(
    context: &PlanningContext<'_>,
    operations: &[crate::command_planner::SemanticOperation],
) -> Option<Vec<TypedOperation>> {
    if !positions_are_base_relative(operations) {
        return None;
    }
    operations
        .iter()
        .map(|operation| direct_typed_operation(context, operation))
        .collect()
}

fn positions_are_base_relative(operations: &[crate::command_planner::SemanticOperation]) -> bool {
    operations.iter().enumerate().all(|(index, operation)| {
        let (_, last) = operation.position_span();
        operations[..index]
            .iter()
            .filter(|earlier| !earlier.preserves_positions())
            .all(|earlier| {
                let (start, _) = earlier.position_span();
                last < start
                    || (last == start
                        && matches!(
                            earlier,
                            crate::command_planner::SemanticOperation::DeleteRange { .. }
                        ))
            })
    })
}

fn direct_transaction(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    plan: &crate::command_planner::SemanticCommandPlan,
    simulated_document: &crate::model::Document,
    simulated_selection: &crate::selection::Selection,
) -> OperationResult<Option<TypedTransaction>> {
    if context.structural_representation_only {
        return Ok(None);
    }
    let Some(operations) = direct_typed_operations(context, &plan.operations) else {
        return Ok(None);
    };
    let preferred = if plan.selection_after.as_ref() == Some(selection) {
        SelectionIntent::Preserve
    } else {
        SelectionIntent::UseOperationResult
    };
    let compile = |selection_intent| {
        let transaction =
            transaction_with_selection(context, operations.clone(), selection_intent, plan.history);
        let compiled = crate::yrs_engine::compiler::compile_transaction_with_view(
            crate::yrs_engine::compiler::CompilationContext {
                document: context.document,
                selection: Some(selection),
                schema: context.schema,
                resource_limits: context.resource_limits,
                editing_limits: context.editing_limits,
                document_revision: context.revision,
                max_length: context.max_length,
                validation_certificate: context.validation_certificate(),
            },
            transaction.clone(),
            context.compilation_view,
        )?;
        let compiled_selection = match compiled.selection_plan {
            crate::yrs_engine::compiler::SelectionPlan::Preserve => selection.clone(),
            crate::yrs_engine::compiler::SelectionPlan::Mapped(selection)
            | crate::yrs_engine::compiler::SelectionPlan::Explicit(selection) => selection,
        };
        Ok((
            compiled.preview == *simulated_document && compiled_selection == *simulated_selection,
            transaction,
        ))
    };
    let (proved, transaction) = compile(preferred.clone())?;
    if proved {
        return Ok(Some(transaction));
    }

    let mut alternatives = Vec::new();
    let structural_selection_change = plan.selection_after.as_ref().unwrap_or(simulated_selection)
        != selection
        && plan.operations.iter().any(|operation| {
            matches!(
                operation,
                crate::command_planner::SemanticOperation::ReplaceRange { .. }
                    | crate::command_planner::SemanticOperation::SplitBlock { .. }
                    | crate::command_planner::SemanticOperation::JoinBlocks { .. }
                    | crate::command_planner::SemanticOperation::UnwrapFromList { .. }
                    | crate::command_planner::SemanticOperation::OutdentListItem { .. }
                    | crate::command_planner::SemanticOperation::WrapInList { .. }
                    | crate::command_planner::SemanticOperation::IndentListItem { .. }
                    | crate::command_planner::SemanticOperation::InsertNode { .. }
            )
        });
    if !matches!(preferred, SelectionIntent::UseOperationResult) {
        alternatives.push(SelectionIntent::UseOperationResult);
    }
    if !matches!(preferred, SelectionIntent::Preserve) && !structural_selection_change {
        alternatives.push(SelectionIntent::Preserve);
    }
    if let Some(explicit) = direct_selection_input(context, simulated_selection) {
        alternatives.push(SelectionIntent::Set(explicit));
    }
    for intent in alternatives {
        if let Ok((true, transaction)) = compile(intent) {
            return Ok(Some(transaction));
        }
    }
    Ok(None)
}

fn preferred_direct_transaction(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    plan: &crate::command_planner::SemanticCommandPlan,
) -> Option<TypedTransaction> {
    let operations = direct_typed_operations(context, &plan.operations)?;
    let preferred = if plan.selection_after.as_ref() == Some(selection) {
        SelectionIntent::Preserve
    } else {
        SelectionIntent::UseOperationResult
    };
    Some(transaction_with_selection(
        context,
        operations,
        preferred,
        plan.history,
    ))
}

fn direct_selection_input(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
) -> Option<SelectionInput> {
    let encoded = |position: u32| {
        let scalar = context
            .position_map
            .doc_to_scalar(position, context.document);
        let mut encoded = point(scalar);
        // A text block's end has no following Yrs item for After affinity.
        if context
            .position_map
            .find_block_for_doc_pos(position)
            .is_some_and(|index| {
                context.position_map.effective_doc_end(index) == position
                    && context
                        .position_map
                        .block(index)
                        .is_some_and(|block| !block.is_void_block)
            })
        {
            encoded.affinity = Affinity::Before;
        }
        (context.position_map.scalar_to_doc(scalar, context.document) == position)
            .then_some(encoded)
    };
    Some(match selection {
        crate::selection::Selection::Text { anchor, head } => SelectionInput::Text {
            anchor: encoded(*anchor)?,
            head: encoded(*head)?,
        },
        crate::selection::Selection::Node { pos } => SelectionInput::Node {
            at: crate::yrs_engine::NodeSelectionPoint::Document {
                opening: *pos,
                affinity: crate::yrs_engine::DEFAULT_POSITION_AFFINITY,
            },
        },
        crate::selection::Selection::Cell { anchor, head } => SelectionInput::Cell {
            anchor: crate::yrs_engine::CellSelectionPoint::Document {
                opening: *anchor,
                affinity: crate::yrs_engine::DEFAULT_POSITION_AFFINITY,
            },
            head: crate::yrs_engine::CellSelectionPoint::Document {
                opening: *head,
                affinity: crate::yrs_engine::DEFAULT_POSITION_AFFINITY,
            },
        },
        crate::selection::Selection::All => SelectionInput::All,
    })
}

fn lowers_as_a_direct_range(context: &PlanningContext<'_>, from: u32, to: u32) -> bool {
    endpoints_share_a_direct_parent(context.document, from, to)
        && crate::transform::apply::delete_range_joins_leaf_blocks(
            context.document,
            context.schema,
            from,
            to,
        )
}

fn endpoints_share_a_direct_parent(document: &crate::model::Document, from: u32, to: u32) -> bool {
    let (Ok(start), Ok(end)) = (document.resolve(from), document.resolve(to)) else {
        return false;
    };
    let shared = start
        .node_path
        .iter()
        .zip(end.node_path.iter())
        .take_while(|(left, right)| left == right)
        .count();
    start.node_path.len() == end.node_path.len() && start.node_path.len() <= shared + 1
}

fn direct_typed_operation(
    context: &PlanningContext<'_>,
    operation: &crate::command_planner::SemanticOperation,
) -> Option<TypedOperation> {
    let encoded = |position: u32| {
        let scalar = context
            .position_map
            .doc_to_scalar(position, context.document);
        (context.position_map.scalar_to_doc(scalar, context.document) == position)
            .then_some(point(scalar))
    };
    Some(match operation {
        crate::command_planner::SemanticOperation::InsertText { pos, text, marks } => {
            TypedOperation::InsertText {
                at: encoded(*pos)?,
                text: text.clone(),
                marks: marks.clone(),
            }
        }
        crate::command_planner::SemanticOperation::DeleteRange { from, to } => {
            if !lowers_as_a_direct_range(context, *from, *to) {
                return None;
            }
            TypedOperation::DeleteRange {
                range: RevisionedRange {
                    from: encoded(*from)?,
                    to: encoded(*to)?,
                },
            }
        }
        crate::command_planner::SemanticOperation::AddMark { from, to, mark } => {
            TypedOperation::AddMark {
                range: RevisionedRange {
                    from: encoded(*from)?,
                    to: encoded(*to)?,
                },
                mark: mark.clone(),
            }
        }
        crate::command_planner::SemanticOperation::RemoveMark {
            from,
            to,
            mark_type,
        } => TypedOperation::RemoveMark {
            range: RevisionedRange {
                from: encoded(*from)?,
                to: encoded(*to)?,
            },
            mark_type: mark_type.clone(),
        },
        crate::command_planner::SemanticOperation::ReplaceMark { from, to, mark } => {
            TypedOperation::ReplaceMark {
                range: RevisionedRange {
                    from: encoded(*from)?,
                    to: encoded(*to)?,
                },
                mark: mark.clone(),
            }
        }
        crate::command_planner::SemanticOperation::ReplaceRange { from, to, content } => {
            // The concrete Yrs ReplaceRange lowering writes into existing XML text
            // targets. Block fragments need the structural lowering below instead.
            if content.iter().any(|node| node.text_str().is_none())
                || !lowers_as_a_direct_range(context, *from, *to)
            {
                return None;
            }
            TypedOperation::ReplaceRange {
                range: RevisionedRange {
                    from: encoded(*from)?,
                    to: encoded(*to)?,
                },
                content: content.clone(),
            }
        }
        crate::command_planner::SemanticOperation::SplitBlock {
            pos,
            node_type,
            attrs,
        } => TypedOperation::SplitBlock {
            at: encoded(*pos)?,
            node_type: node_type.clone(),
            attrs: attrs.clone(),
        },
        crate::command_planner::SemanticOperation::JoinBlocks { pos } => {
            TypedOperation::JoinBlocks { at: encoded(*pos)? }
        }
        crate::command_planner::SemanticOperation::UnwrapFromList { pos } => {
            TypedOperation::UnwrapFromList { at: encoded(*pos)? }
        }
        crate::command_planner::SemanticOperation::OutdentListItem { pos } => {
            TypedOperation::OutdentListItem { at: encoded(*pos)? }
        }
        crate::command_planner::SemanticOperation::WrapInList {
            from,
            to,
            list_type,
            item_type,
            attrs,
            item_attrs,
        } => TypedOperation::WrapInList {
            range: RevisionedRange {
                from: encoded(*from)?,
                to: encoded(*to)?,
            },
            list_type: list_type.clone(),
            item_type: item_type.clone(),
            attrs: attrs.clone(),
            item_attrs: item_attrs.clone(),
        },
        crate::command_planner::SemanticOperation::IndentListItem { pos } => {
            TypedOperation::IndentListItem { at: encoded(*pos)? }
        }
        crate::command_planner::SemanticOperation::InsertNode { pos, node } => {
            TypedOperation::InsertNode {
                at: encoded(*pos)?,
                node: node.clone(),
            }
        }
        crate::command_planner::SemanticOperation::UpdateNodeAttrs { pos, attrs } => {
            TypedOperation::UpdateNodeAttrs {
                at: encoded(*pos)?,
                attrs: attrs.clone(),
            }
        }
    })
}

pub(super) fn plan(
    context: PlanningContext<'_>,
    command: TypedCommand,
) -> OperationResult<CommandPlan> {
    let command = match command {
        TypedCommand::InputRule(edit) => {
            let selection = crate::yrs_engine::derived_state::resolved_to_legacy(context.selection);
            let context = PlanningContext {
                preparation: None,
                ..context
            };
            return textblock_local_or_semantic_transaction(
                &context,
                &selection,
                edit.semantic.clone(),
            );
        }
        TypedCommand::Paste {
            fragment,
            html,
            text,
            plain_text,
            allow_base64_images,
            input_filter,
            cell_drop,
        } => {
            return super::clipboard::plan(
                context,
                super::clipboard::PastedContent {
                    fragment,
                    html,
                    text,
                    plain_text,
                    allow_base64_images,
                    input_filter,
                },
                cell_drop,
            );
        }
        TypedCommand::DeleteRange { range: requested } => {
            let rendered = context.localized_textblock_state.map_or_else(
                || {
                    std::borrow::Cow::Owned(crate::render::rendered_text(
                        context.document,
                        context.schema,
                    ))
                },
                |state| std::borrow::Cow::Borrowed(&*state.rendered_text),
            );
            let resolve = |position: RevisionedPosition, field| {
                let scalar = crate::yrs_engine::position::editor_offset_to_scalar(
                    position.offset,
                    position.kind,
                    &rendered,
                    context.position_map,
                )
                .ok_or_else(|| {
                    OperationError::position_invalid(
                        context.request_id,
                        0,
                        field,
                        format!("{field} is outside the rendered document"),
                    )
                })?;
                Ok(scalar)
            };
            let from = resolve(requested.from, "range.from")?;
            let to = resolve(requested.to, "range.to")?;
            if from == to {
                return Ok(CommandPlan::NotApplicable);
            }
            let (from, to) = if from < to { (from, to) } else { (to, from) };
            let Some(plan) = crate::command_planner::plan_delete_scalar_range(
                context.document,
                context.position_map,
                context.schema,
                from,
                to,
                context.resource_limits,
            )
            .map_err(|()| {
                OperationError::operation_invalid(
                    context.request_id,
                    0,
                    "command",
                    "delete command planning failed",
                )
            })?
            else {
                return Ok(CommandPlan::NotApplicable);
            };
            let (doc_from, doc_to) =
                context
                    .position_map
                    .scalar_range_to_doc(from, to, context.document);
            let selection = crate::selection::Selection::text(doc_from, doc_to);
            return textblock_local_or_semantic_transaction(&context, &selection, plan);
        }
        TypedCommand::DeleteBackward
            if matches!(
                context.selection,
                crate::yrs_engine::ResolvedSelection::Node { .. }
            ) =>
        {
            let crate::yrs_engine::ResolvedSelection::Node { at } = context.selection else {
                unreachable!();
            };
            let selection = crate::yrs_engine::derived_state::resolved_to_legacy(context.selection);
            let end = context
                .position_map
                .doc_to_scalar(at.document + 1, context.document);
            let Some(mut plan) = crate::command_planner::plan_delete_scalar_range(
                context.document,
                context.position_map,
                context.schema,
                at.scalar,
                end,
                context.resource_limits,
            )
            .map_err(|()| {
                OperationError::operation_invalid(
                    context.request_id,
                    0,
                    "command",
                    "node deletion planning failed",
                )
            })?
            else {
                return Ok(CommandPlan::NotApplicable);
            };
            if plan.selection_after.is_none() {
                plan.selection_after =
                    Some(crate::selection::Selection::text(at.document, at.document));
            }
            return semantic_transaction(&context, &selection, plan);
        }
        TypedCommand::InsertText { text } => {
            let selection = crate::yrs_engine::derived_state::resolved_to_legacy(context.selection);
            let Some(plan) = crate::command_planner::plan_insert_text(
                context.document,
                context.schema,
                &selection,
                context.stored_marks,
                &text,
            ) else {
                return Ok(CommandPlan::NotApplicable);
            };
            return textblock_local_or_semantic_transaction(&context, &selection, plan);
        }
        TypedCommand::ReplaceSelectionText { text } => {
            let selection = crate::yrs_engine::derived_state::resolved_to_legacy(context.selection);
            let Some(plan) = crate::command_planner::plan_replace_selection_text(
                context.document,
                context.schema,
                &selection,
                context.stored_marks,
                &text,
                context.resource_limits,
                context.editing_limits.max_operations_per_transaction,
            )
            .map_err(|exceeded| {
                OperationError::operation_limit_exceeded(
                    context.request_id,
                    None,
                    "maxOperationsPerTransaction",
                    exceeded.limit as u64,
                    exceeded.actual as u64,
                )
            })?
            else {
                return Ok(CommandPlan::NotApplicable);
            };
            return textblock_local_or_semantic_transaction(&context, &selection, plan);
        }
        command => command,
    };
    let Ok((_from, _to)) = selection_range(context.request_id, context.selection) else {
        return Ok(CommandPlan::NotApplicable);
    };
    match command {
        TypedCommand::DeleteBackward => {
            let selection = crate::yrs_engine::derived_state::resolved_to_legacy(context.selection);
            let Some(plan) = crate::command_planner::plan_delete_backward(
                context.document,
                context.position_map,
                context.schema,
                &selection,
                context.resource_limits,
            )
            .map_err(|()| {
                OperationError::operation_work_budget_exceeded(
                    context.request_id,
                    "commandPlanningWork",
                    "command planning exceeded its bounded work budget",
                )
            })?
            else {
                return Ok(CommandPlan::NotApplicable);
            };
            textblock_local_or_semantic_transaction(&context, &selection, plan)
        }
        TypedCommand::SplitBlock | TypedCommand::DeleteAndSplit => {
            let delete_selection = matches!(command, TypedCommand::DeleteAndSplit);
            let selection = crate::yrs_engine::derived_state::resolved_to_legacy(context.selection);
            let Some(plan) = crate::command_planner::plan_split(
                context.document,
                context.position_map,
                context.schema,
                &selection,
                delete_selection,
                context.resource_limits,
            )
            .map_err(|()| {
                OperationError::operation_work_budget_exceeded(
                    context.request_id,
                    "commandPlanningWork",
                    "command planning exceeded its bounded work budget",
                )
            })?
            else {
                return Ok(CommandPlan::NotApplicable);
            };
            semantic_transaction(&context, &selection, plan)
        }
        TypedCommand::InsertContentJson { .. } | TypedCommand::InsertContentHtml { .. } => {
            let parsed = match command {
                TypedCommand::InsertContentJson { json } => {
                    bounded_json_bytes(
                        context.request_id,
                        &json,
                        context.resource_limits.max_input_bytes,
                    )?;
                    crate::serialize::from_prosemirror_json_with_limits(
                        &json,
                        context.schema,
                        UnknownTypeMode::Preserve,
                        context.resource_limits,
                    )
                    .map_err(|error| {
                        OperationError::document_invalid(
                            context.request_id,
                            None,
                            "json",
                            error.to_string(),
                        )
                    })?
                }
                TypedCommand::InsertContentHtml { html } => {
                    BoundedInput::new(&html, InputKind::Html, context.resource_limits).map_err(
                        |error| {
                            OperationError::document_limit_exceeded(
                                context.request_id,
                                None,
                                "maxHtmlBytes",
                                error.limit.unwrap_or(0) as u64,
                                error.actual.unwrap_or(0) as u64,
                            )
                        },
                    )?;
                    crate::serialize::from_html_with_limits(
                        &html,
                        context.schema,
                        &FromHtmlOptions {
                            strict: false,
                            allow_base64_images: false,
                        },
                        context.resource_limits,
                    )
                    .map_err(|error| {
                        OperationError::document_invalid(
                            context.request_id,
                            None,
                            "html",
                            error.to_string(),
                        )
                    })?
                }
                _ => unreachable!(),
            };
            let Some(content) = parsed.root().content().cloned() else {
                return Ok(CommandPlan::NotApplicable);
            };
            if content.size() == 0 {
                return Ok(CommandPlan::NotApplicable);
            }
            let selection = crate::yrs_engine::derived_state::resolved_to_legacy(context.selection);
            let Some(plan) = crate::command_planner::plan_insert_content(
                context.document,
                context.schema,
                &selection,
                &content,
                context.resource_limits,
            ) else {
                return Ok(CommandPlan::NotApplicable);
            };
            semantic_transaction(&context, &selection, plan)
        }
        _ => unreachable!("text planner received non-text command"),
    }
}

#[cfg(test)]
#[path = "text/tests.rs"]
mod tests;
