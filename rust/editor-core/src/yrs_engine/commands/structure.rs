use super::{CommandPlan, PlanningContext, TypedCommand};
use crate::position::InlineNodeExit;
use crate::yrs_engine::{OperationError, OperationResult, RevisionedPosition};

pub(super) fn selection(context: &PlanningContext<'_>) -> crate::selection::Selection {
    match context.selection {
        crate::yrs_engine::ResolvedSelection::Text { anchor, head } => {
            crate::selection::Selection::text(anchor.document, head.document)
        }
        crate::yrs_engine::ResolvedSelection::Node { at } => {
            crate::selection::Selection::node(at.document)
        }
        crate::yrs_engine::ResolvedSelection::Cell { anchor, head } => {
            crate::selection::Selection::cell(anchor.document, head.document)
        }
        crate::yrs_engine::ResolvedSelection::All => crate::selection::Selection::all(),
    }
}

fn explicit_doc_position(
    context: &PlanningContext<'_>,
    rendered: &str,
    position: RevisionedPosition,
    field: &'static str,
    exit: InlineNodeExit,
) -> OperationResult<u32> {
    crate::yrs_engine::position::editor_offset_to_doc_pos(
        position.offset,
        position.kind,
        rendered,
        context.position_map,
        context.document,
        exit,
    )
    .ok_or_else(|| {
        OperationError::position_invalid(
            context.request_id,
            0,
            field,
            format!("{field} is outside the rendered document"),
        )
    })
}

fn admitted_transaction(
    context: &PlanningContext<'_>,
    selection: &crate::selection::Selection,
    admitted: Option<crate::command_planner::AdmittedSemanticCommandPlan>,
) -> OperationResult<CommandPlan> {
    match admitted {
        Some(admitted) => super::text::admitted_semantic_transaction(context, selection, admitted),
        None => Ok(CommandPlan::NotApplicable),
    }
}

pub(super) fn plan(
    context: PlanningContext<'_>,
    command: TypedCommand,
) -> OperationResult<CommandPlan> {
    let selection = selection(&context);
    let semantic = match command {
        TypedCommand::ApplyListType { list_type } => {
            if !context.structural_command_is_available(
                &selection,
                crate::editor_state::StructuralCommand::ApplyListType(&list_type),
            ) {
                return Ok(CommandPlan::NotApplicable);
            }
            crate::command_planner::plan_apply_list_type(
                context.document,
                context.schema,
                &selection,
                &list_type,
                context.resource_limits,
            )
        }
        TypedCommand::WrapInList {
            list_type,
            item_type,
        } => {
            if !context.structural_command_is_available(
                &selection,
                crate::editor_state::StructuralCommand::WrapInList {
                    list_type: &list_type,
                    item_type: &item_type,
                },
            ) {
                return Ok(CommandPlan::NotApplicable);
            }
            let admitted = crate::command_planner::plan_wrap_in_list_admitted(
                context.document,
                context.schema,
                &selection,
                &list_type,
                &item_type,
                context.resource_limits,
            );
            return admitted_transaction(&context, &selection, admitted);
        }
        TypedCommand::UnwrapFromList => crate::command_planner::plan_unwrap_from_list(
            context.document,
            context.schema,
            &selection,
            context.resource_limits,
        ),
        TypedCommand::IndentListItem => crate::command_planner::plan_indent_list_item(
            context.document,
            context.schema,
            &selection,
            context.resource_limits,
        ),
        TypedCommand::OutdentListItem => crate::command_planner::plan_outdent_list_item(
            context.document,
            context.schema,
            &selection,
            context.resource_limits,
        ),
        TypedCommand::ToggleTaskItemChecked { at } => {
            let position = at
                .map(|position| {
                    let rendered = crate::render::rendered_text(context.document, context.schema);
                    explicit_doc_position(
                        &context,
                        &rendered,
                        position,
                        "at",
                        InlineNodeExit::Nearest,
                    )
                })
                .transpose()?;
            crate::command_planner::plan_toggle_task_item_checked(
                context.document,
                context.schema,
                &selection,
                position,
                context.resource_limits,
            )
        }
        TypedCommand::InsertNode { node_type }
            if !crate::editor_state::insertable_nodes_for_selection(
                context.document,
                context.schema,
                &selection,
                context.resource_limits,
            )
            .contains(&node_type) =>
        {
            return Ok(CommandPlan::NotApplicable);
        }
        TypedCommand::InsertNode { node_type } => crate::command_planner::plan_insert_node(
            context.document,
            context.schema,
            &selection,
            &node_type,
            context.resource_limits,
        ),
        TypedCommand::UpdateNodeAttrs { doc_pos, attrs } => {
            crate::command_planner::plan_update_node_attrs(
                context.document,
                context.position_map,
                context.schema,
                &selection,
                doc_pos,
                attrs,
                context.resource_limits,
            )
        }
        TypedCommand::UpdateInlineNode {
            doc_pos,
            node_type,
            attrs,
            text,
        } => {
            let admitted = crate::command_planner::plan_update_inline_node(
                context.document,
                context.schema,
                &selection,
                crate::command_planner::UpdateInlineNodeRequest {
                    doc_pos,
                    node_type,
                    attrs,
                    text,
                },
                context.resource_limits,
            );
            return admitted_transaction(&context, &selection, admitted);
        }
        TypedCommand::ResizeImage { at, width, height } => {
            let rendered = crate::render::rendered_text(context.document, context.schema);
            let doc_position =
                explicit_doc_position(&context, &rendered, at, "at", InlineNodeExit::Nearest)?;
            crate::command_planner::plan_resize_image(
                context.document,
                context.position_map,
                context.schema,
                &selection,
                crate::command_planner::ResizeImageRequest {
                    doc_position,
                    width,
                    height,
                },
                context.resource_limits,
            )
        }
        TypedCommand::MoveSelection { range, at } => {
            let rendered = crate::render::rendered_text(context.document, context.schema);
            let (from_exit, to_exit) = crate::yrs_engine::position::inline_node_exits(
                range.from,
                range.to,
                &rendered,
                context.position_map,
            );
            let from =
                explicit_doc_position(&context, &rendered, range.from, "range.from", from_exit)?;
            let to = explicit_doc_position(&context, &rendered, range.to, "range.to", to_exit)?;
            let destination =
                explicit_doc_position(&context, &rendered, at, "at", InlineNodeExit::Nearest)?;
            crate::command_planner::plan_move_selection(
                context.document,
                context.schema,
                &selection,
                from,
                to,
                destination,
                context.resource_limits,
            )
        }
        _ => unreachable!("structural planner received non-structural command"),
    };
    match semantic {
        Some(plan) => super::text::semantic_transaction(&context, &selection, plan),
        None => Ok(CommandPlan::NotApplicable),
    }
}
