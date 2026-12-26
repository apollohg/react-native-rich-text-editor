//! Serialization-ready editor commands and pure typed-transaction planning.

mod clipboard;
mod format;
mod structural_batch;
mod structure;
pub(crate) mod tables;
mod text;

use std::collections::HashMap;

use crate::model::{Document, Mark};
use crate::position::PositionMap;
use crate::schema::Schema;
use crate::selection::Selection;

use super::{
    OperationError, OperationResult, ResolvedSelection, RevisionedPosition, RevisionedRange,
    SelectionInput, TransactionOrigin, TypedOperation, TypedTransaction,
};

pub(crate) use tables::TableCommandSurface;

const TABLE_ACTION_ORIGIN_FIELD: &str = "origin";

#[derive(Debug, Clone, PartialEq)]
pub enum TypedCommand {
    InputRule(std::sync::Arc<crate::command_planner::MarkCommandPlan>),
    InsertText {
        text: String,
    },
    DeleteRange {
        range: RevisionedRange,
    },
    DeleteBackward,
    ReplaceSelectionText {
        text: String,
    },
    Paste {
        fragment: Option<String>,
        html: Option<String>,
        text: Option<String>,
        plain_text: bool,
        allow_base64_images: bool,
        input_filter: Option<String>,
        cell_drop: Option<TableCellDrop>,
    },
    SplitBlock,
    DeleteAndSplit,
    InsertContentJson {
        json: serde_json::Value,
    },
    InsertContentHtml {
        html: String,
    },
    ToggleMark {
        mark_type: String,
    },
    SetMark {
        mark_type: String,
        attrs: HashMap<String, serde_json::Value>,
    },
    UnsetMark {
        mark_type: String,
    },
    SetTextColor {
        color: Option<String>,
    },
    ToggleHeading {
        level: u8,
    },
    SetParagraph,
    SetTextAlign {
        align: crate::alignment::TextAlign,
    },
    UnsetTextAlign,
    ToggleCodeBlock,
    ToggleBlockquote,
    ApplyListType {
        list_type: String,
    },
    WrapInList {
        list_type: String,
        item_type: String,
    },
    UnwrapFromList,
    IndentListItem,
    OutdentListItem,
    ToggleTaskItemChecked {
        at: Option<RevisionedPosition>,
    },
    InsertNode {
        node_type: String,
    },
    UpdateNodeAttrs {
        doc_pos: u32,
        attrs: HashMap<String, serde_json::Value>,
    },
    UpdateInlineNode {
        doc_pos: u32,
        node_type: String,
        attrs: Option<HashMap<String, serde_json::Value>>,
        text: Option<String>,
    },
    ResizeImage {
        at: RevisionedPosition,
        width: u32,
        height: u32,
    },
    MoveSelection {
        range: RevisionedRange,
        at: RevisionedPosition,
    },
    Table(crate::tables::commands::TableCommand),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MovedTableCells {
    pub anchor_cell: u32,
    pub head_cell: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TableCellDrop {
    pub target_cell: u32,
    pub moved_cells: Option<MovedTableCells>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum CommandPlan {
    NotApplicable,
    Transaction(TypedTransaction),
    SelectionOnly(TypedTransaction),
}

pub(crate) struct PreparedCommandProof {
    pub document: Document,
    pub selection: Selection,
    pub execution_admission: crate::yrs_engine::prepared_admission::ExecutionSemanticAdmission,
}

#[cfg(test)]
impl PreparedCommandProof {
    pub(crate) fn eager_semantic_admission_mut_for_test(
        &mut self,
    ) -> &mut crate::yrs_engine::compiler::PreparedSemanticAdmission {
        let crate::yrs_engine::prepared_admission::ExecutionSemanticAdmission::Eager(admission) =
            &mut self.execution_admission
        else {
            panic!("test requires an eager prepared semantic admission")
        };
        admission
    }
}

pub(crate) struct PlanningContext<'a> {
    pub request_id: u64,
    pub revision: u64,
    pub state_revision: u64,
    pub document: &'a Document,
    pub position_map: &'a PositionMap,
    pub rendered_text: &'a str,
    pub selection: &'a ResolvedSelection,
    pub initial_selection: Option<&'a SelectionInput>,
    pub origin: TransactionOrigin,
    pub stored_marks: Option<&'a [Mark]>,
    pub schema: &'a Schema,
    pub resource_limits: &'a crate::boundary::ResourceLimits,
    pub editing_limits: &'a crate::yrs_engine::EditingLimits,
    pub max_length: Option<u32>,
    pub yrs_state_epoch: u64,
    pub canonical_schema: &'a crate::yrs_engine::canonical::CanonicalSchemaContext,
    pub canonical_artifact: &'a crate::yrs_engine::canonical::CanonicalArtifact,
    pub allow_deferred_admission: &'a dyn Fn() -> bool,
    pub preparation: Option<&'a std::cell::RefCell<Option<PreparedCommandProof>>>,
    pub localized_textblock_state: Option<&'a crate::yrs_engine::derived_state::DerivedStateCache>,
    pub compilation_view: Option<crate::yrs_engine::compiler::CachedCompilationView<'a>>,
    pub derived_state: Option<&'a crate::yrs_engine::derived_state::DerivedStateCache>,
    pub structural_representation_only: bool,
}

impl<'a> PlanningContext<'a> {
    pub(crate) fn validation_certificate(
        &self,
    ) -> Option<&'a crate::yrs_engine::derived_state::DocumentValidationCertificate> {
        self.compilation_view
            .filter(|view| view.document.shares_root_storage_with(self.document))
            .map(|view| view.validation_certificate)
    }

    fn structural_command_is_available(
        &self,
        selection: &Selection,
        command: crate::editor_state::StructuralCommand<'_>,
    ) -> bool {
        let document_node_count = self
            .derived_state
            .filter(|state| state.document.shares_root_storage_with(self.document))
            .map_or_else(
                || crate::editor_state::document_node_count(self.document.root()),
                |state| state.document_node_count,
            );
        crate::editor_state::structural_command_is_available(
            self.document,
            self.schema,
            selection,
            self.resource_limits,
            document_node_count,
            command,
        )
    }
}

pub(crate) fn plan(
    context: PlanningContext<'_>,
    command: TypedCommand,
) -> OperationResult<CommandPlan> {
    match command {
        TypedCommand::SetTextAlign { align } => plan_alignment(context, Some(align)),
        TypedCommand::UnsetTextAlign => plan_alignment(context, None),
        TypedCommand::DeleteBackward if tables::selection_is_a_cell_rectangle(&context) => {
            tables::plan_clear_cell_rectangle(context)
        }
        command @ (TypedCommand::InputRule(_)
        | TypedCommand::InsertText { .. }
        | TypedCommand::DeleteRange { .. }
        | TypedCommand::DeleteBackward
        | TypedCommand::ReplaceSelectionText { .. }
        | TypedCommand::Paste { .. }
        | TypedCommand::SplitBlock
        | TypedCommand::DeleteAndSplit
        | TypedCommand::InsertContentJson { .. }
        | TypedCommand::InsertContentHtml { .. }) => text::plan(context, command),
        command @ (TypedCommand::ToggleMark { .. }
        | TypedCommand::SetMark { .. }
        | TypedCommand::UnsetMark { .. }
        | TypedCommand::SetTextColor { .. }
        | TypedCommand::ToggleHeading { .. }
        | TypedCommand::SetParagraph
        | TypedCommand::ToggleCodeBlock
        | TypedCommand::ToggleBlockquote) => format::plan(context, command),
        command @ (TypedCommand::ApplyListType { .. }
        | TypedCommand::WrapInList { .. }
        | TypedCommand::UnwrapFromList
        | TypedCommand::IndentListItem
        | TypedCommand::OutdentListItem
        | TypedCommand::ToggleTaskItemChecked { .. }
        | TypedCommand::InsertNode { .. }
        | TypedCommand::UpdateNodeAttrs { .. }
        | TypedCommand::UpdateInlineNode { .. }
        | TypedCommand::ResizeImage { .. }
        | TypedCommand::MoveSelection { .. }) => structure::plan(context, command),
        command @ TypedCommand::Table(_) => tables::plan(context, command),
    }
}

#[allow(dead_code)]
pub(crate) fn table_action_transaction(
    context: &PlanningContext<'_>,
    prepared: crate::tables::command_context::PreparedTableAction,
) -> OperationResult<CommandPlan> {
    if context.origin != prepared.origin {
        return Err(OperationError::transaction_invalid(
            context.request_id,
            TABLE_ACTION_ORIGIN_FIELD,
            "table normalization belongs to a trusted local command only",
        ));
    }
    if context.revision != prepared.base_document_revision {
        return Err(OperationError::revision_mismatch(
            context.request_id,
            prepared.base_document_revision,
            context.revision,
        ));
    }
    let selection = structure::selection(context);
    let plan = text::admitted_semantic_transaction(context, &selection, prepared.plan)?;
    let CommandPlan::Transaction(transaction) = &plan else {
        return Ok(plan);
    };
    if transaction
        .operations
        .iter()
        .any(|operation| matches!(operation, TypedOperation::ReplaceStructure(_)))
    {
        return Err(OperationError::engine_invariant_failed(
            context.request_id,
            None,
            "a table action cannot be lowered without replacing its whole table",
        ));
    }
    Ok(plan)
}

#[cfg(test)]
pub(crate) fn structural_edit_batch_for_test(
    request_id: u64,
    document: &Document,
    schema: &Schema,
    operations: &[crate::command_planner::SemanticOperation],
    selection_after: &Selection,
) -> OperationResult<Option<crate::yrs_engine::StructuralEditBatch>> {
    structural_batch::structural_edit_batch(
        request_id,
        document,
        schema,
        operations,
        selection_after,
    )
}

#[cfg(test)]
pub(crate) struct TableActionTestRequest<'a> {
    pub document: &'a Document,
    pub schema: &'a Schema,
    pub resource_limits: &'a crate::boundary::ResourceLimits,
    pub editing_limits: &'a crate::yrs_engine::EditingLimits,
    pub revision: u64,
    pub state_revision: u64,
    pub yrs_state_epoch: u64,
    pub origin: TransactionOrigin,
}

#[cfg(test)]
pub(crate) fn table_action_plan_for_test(
    request: TableActionTestRequest<'_>,
    prepared: crate::tables::command_context::PreparedTableAction,
) -> OperationResult<CommandPlan> {
    let position_map = PositionMap::build(request.document, request.schema);
    let rendered_text = crate::render::rendered_text(request.document, request.schema);
    let canonical_schema =
        crate::yrs_engine::canonical::CanonicalSchemaContext::new(request.schema);
    let canonical_artifact = canonical_schema
        .derive(request.document)
        .expect("the table action fixture is canonical");
    let point = crate::yrs_engine::ResolvedPoint {
        document: 0,
        scalar: 0,
        utf16: 0,
    };
    let selection = ResolvedSelection::Text {
        anchor: point,
        head: point,
    };
    let context = PlanningContext {
        request_id: prepared.request_id,
        revision: request.revision,
        state_revision: request.state_revision,
        document: request.document,
        position_map: &position_map,
        rendered_text: &rendered_text,
        selection: &selection,
        initial_selection: None,
        origin: request.origin,
        stored_marks: None,
        schema: request.schema,
        resource_limits: request.resource_limits,
        editing_limits: request.editing_limits,
        max_length: None,
        yrs_state_epoch: request.yrs_state_epoch,
        canonical_schema: &canonical_schema,
        canonical_artifact: &canonical_artifact,
        allow_deferred_admission: &|| false,
        preparation: None,
        localized_textblock_state: None,
        compilation_view: None,
        derived_state: None,
        structural_representation_only: false,
    };
    table_action_transaction(&context, prepared)
}

fn plan_alignment(
    context: PlanningContext<'_>,
    align: Option<crate::alignment::TextAlign>,
) -> OperationResult<CommandPlan> {
    let selection = structure::selection(&context);
    let mut targets = crate::alignment::targets(
        context.document,
        context.schema,
        &selection,
        context.resource_limits,
    );
    if let Some(align) = align {
        targets.retain(|(_, node)| {
            context
                .schema
                .node(node.node_type())
                .is_some_and(|spec| crate::alignment::accepts(spec, align))
        });
    }
    if targets.is_empty() {
        return Ok(CommandPlan::NotApplicable);
    }
    let operations = targets
        .into_iter()
        .filter(|(_, node)| crate::alignment::value(node) != align)
        .map(|(pos, node)| {
            let mut attrs = node.attrs().clone();
            attrs.insert(
                crate::alignment::TEXT_ALIGN_ATTR.to_owned(),
                align
                    .map(|a| serde_json::Value::String(a.as_str().to_owned()))
                    .unwrap_or(serde_json::Value::Null),
            );
            crate::command_planner::SemanticOperation::UpdateNodeAttrs { pos, attrs }
        })
        .collect();
    text::semantic_transaction(
        &context,
        &selection,
        crate::command_planner::SemanticCommandPlan {
            operations,
            selection_after: None,
            history: crate::command_planner::SemanticCommandHistory::FormatBoundary,
        },
    )
}
