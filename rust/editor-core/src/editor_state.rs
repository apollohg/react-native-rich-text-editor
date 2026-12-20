//! Pure editor-state queries shared by the standalone and Yrs engines.

use std::collections::HashMap;

use crate::boundary::ResourceLimits;
use crate::command_planner::CommandReplacement;
use crate::model::{Document, Fragment, Mark, Node};
use crate::schema::content_rule::WorkBudget;
use crate::schema::{NodeRole, Schema};
use crate::selection::Selection;
use crate::tables::commands::{
    TableCommand, TableEdge, TableHeaderTarget, DEFAULT_INSERTED_TABLE_COLUMNS,
    DEFAULT_INSERTED_TABLE_HEADER_ROW, DEFAULT_INSERTED_TABLE_ROWS, DEFAULT_TAB_APPENDS_A_ROW,
};
use crate::tables::interchange::CellStep;
use crate::text_color::{COLOR_ATTR, SET_TEXT_COLOR, TEXT_STYLE_MARK};
use crate::transform::{Step, Transaction};

const FIXED_COMMAND_ENTRIES: usize = 13;
const HEADING_COMMAND_LEVELS: u8 = 6;
const TABLE_COMMAND_ENTRIES: usize = 18;
pub(crate) const ACTIVE_COMMAND_ENTRIES: usize =
    FIXED_COMMAND_ENTRIES + HEADING_COMMAND_LEVELS as usize + TABLE_COMMAND_ENTRIES;

/// Which marks and node types are active at the current selection.
#[derive(Debug, Clone, PartialEq)]
pub struct ActiveState {
    pub text_align: Option<String>,
    pub marks: HashMap<String, bool>,
    pub mark_attrs: HashMap<String, serde_json::Value>,
    pub nodes: HashMap<String, bool>,
    pub commands: HashMap<String, bool>,
    pub allowed_marks: Vec<String>,
    pub insertable_nodes: Vec<String>,
}

/// Whether undo/redo are available.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HistoryState {
    pub can_undo: bool,
    pub can_redo: bool,
}

/// Assemble active state from document semantics and preflighted command
/// applicability. Command planners stay with their owning engine while all
/// document/selection queries are shared here.
pub(crate) fn active_state(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    stored_marks: Option<&[Mark]>,
    commands: HashMap<String, bool>,
    limits: &ResourceLimits,
) -> ActiveState {
    crate::yrs_engine::record_active_state_full_assembly();
    active_state_impl(document, schema, selection, stored_marks, commands, limits)
}

fn active_state_impl(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    stored_marks: Option<&[Mark]>,
    mut commands: HashMap<String, bool>,
    limits: &ResourceLimits,
) -> ActiveState {
    let pos = match selection.from(document) {
        Some(from) => from,
        None => selection.anchor(document),
    };
    let marks_at = effective_marks_for_selection(document, schema, selection, stored_marks);
    let nodes_at = nodes_at_position(document, pos);

    let mut marks = HashMap::new();
    let mut mark_attrs = HashMap::new();
    for mark_spec in schema.all_marks() {
        let active_mark = marks_at
            .iter()
            .find(|mark| mark.mark_type() == mark_spec.name);
        marks.insert(mark_spec.name.clone(), active_mark.is_some());
        if let Some(mark) = active_mark.filter(|mark| !mark.attrs().is_empty()) {
            mark_attrs.insert(
                mark_spec.name.clone(),
                serde_json::Value::Object(mark.attrs().clone().into_iter().collect()),
            );
        }
    }

    let active_list_type =
        containing_list_node_at(document, schema, pos).map(|node| node.node_type().to_string());
    let mut nodes = HashMap::new();
    for node_name in nodes_at {
        if schema.is_list(&node_name) {
            if active_list_type.as_deref() == Some(node_name.as_str()) {
                nodes.insert(node_name, true);
            }
        } else {
            nodes.insert(node_name, true);
        }
    }

    let allowed_marks = match selection {
        Selection::All | Selection::Cell { .. } | Selection::Node { .. } => Vec::new(),
        Selection::Text { .. } => {
            let active_names = marks_at
                .iter()
                .map(|mark| mark.mark_type())
                .collect::<Vec<_>>();
            document
                .resolve(pos)
                .ok()
                .and_then(|resolved| schema.node(resolved.parent(document).node_type()))
                .map(|spec| schema.allowed_marks_at(spec, &active_names))
                .unwrap_or_default()
        }
    };
    if stored_marks.is_some() {
        commands.insert(
            SET_TEXT_COLOR.into(),
            can_set_text_color(document, schema, selection, stored_marks),
        );
    }
    let insertable_nodes = insertable_nodes_for_selection(document, schema, selection, limits);

    ActiveState {
        text_align: crate::alignment::state(&crate::alignment::targets(
            document, schema, selection, limits,
        ))
        .map(str::to_owned),
        marks,
        mark_attrs,
        nodes,
        commands,
        allowed_marks,
        insertable_nodes,
    }
}

/// Exact, allocation-bounded command preflights shared by both engines.
/// Transaction-backed checks run only against derived documents and report
/// false whenever a complete applicability proof is unavailable.
pub(crate) fn command_applicability(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    limits: &ResourceLimits,
) -> HashMap<String, bool> {
    command_applicability_with_known_node_count(
        document,
        schema,
        selection,
        limits,
        document_node_count(document.root()),
    )
}

pub(crate) fn command_applicability_with_known_node_count(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    limits: &ResourceLimits,
    document_node_count: usize,
) -> HashMap<String, bool> {
    #[cfg(test)]
    crate::yrs_engine::observability::record_active_applicability_pass();
    command_applicability_with_known_node_count_impl(
        document,
        schema,
        selection,
        limits,
        document_node_count,
        None,
    )
}

pub(crate) fn command_applicability_with_cached_tables(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    limits: &ResourceLimits,
    document_node_count: usize,
    table_commands: HashMap<String, bool>,
) -> HashMap<String, bool> {
    command_applicability_with_known_node_count_impl(
        document,
        schema,
        selection,
        limits,
        document_node_count,
        Some(table_commands),
    )
}

fn command_applicability_with_known_node_count_impl(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    limits: &ResourceLimits,
    document_node_count: usize,
    cached_table_commands: Option<HashMap<String, bool>>,
) -> HashMap<String, bool> {
    let text_position = selection.from(document);
    let list_context = text_position.and_then(|pos| list_item_context_at(document, schema, pos));
    let block_range = selection
        .text_range(document)
        .and_then(|(from, to)| selected_block_range(document, schema, from, to));
    let root_wrap_range = root_wrap_range(document, schema, selection);
    let mut commands = HashMap::new();
    let table_surface = cached_table_commands.is_none().then(|| {
        crate::yrs_engine::TableCommandSurface::resolve(document, schema, selection, limits)
    });
    let alignment_targets = crate::alignment::targets_in(
        document,
        schema,
        selection,
        limits,
        table_surface
            .as_ref()
            .map(|surface| surface.projection_index()),
    );
    commands.insert(
        SET_TEXT_COLOR.into(),
        can_set_text_color(document, schema, selection, None),
    );
    commands.insert("setTextAlign".into(), !alignment_targets.is_empty());
    commands.insert(
        crate::alignment::JUSTIFY_COMMAND.into(),
        alignment_targets.iter().any(|(_, node)| {
            schema.node(node.node_type()).is_some_and(|spec| {
                crate::alignment::accepts(spec, crate::alignment::TextAlign::Justify)
            })
        }),
    );
    commands.insert(
        "unsetTextAlign".into(),
        alignment_targets
            .iter()
            .any(|(_, node)| crate::alignment::value(node).is_some()),
    );
    commands.insert(
        "indentList".into(),
        list_context
            .as_ref()
            .is_some_and(|context| context.list_item_index > 0),
    );
    commands.insert(
        "outdentList".into(),
        list_context
            .as_ref()
            .is_some_and(|context| context.parent_is_list_item),
    );
    commands.insert(
        "toggleBlockquote".into(),
        can_toggle_blockquote_local(
            document,
            schema,
            selection,
            limits,
            document_node_count,
            block_range.as_ref(),
        ),
    );
    for level in 1..=HEADING_COMMAND_LEVELS {
        commands.insert(
            format!("toggleHeading{level}"),
            can_toggle_heading(document, schema, block_range.as_ref(), level),
        );
    }
    commands.insert(
        "toggleCodeBlock".into(),
        can_toggle_code_block(document, schema, block_range.as_ref()),
    );
    commands.insert(
        "setParagraph".into(),
        can_set_paragraph(document, schema, block_range.as_ref()),
    );
    commands.insert(
        "toggleTaskItem".into(),
        text_position.is_some_and(|pos| can_toggle_task_item(document, schema, pos, limits)),
    );
    commands.insert(
        "wrapBulletList".into(),
        can_apply_list_type_local(
            document,
            schema,
            selection,
            if schema.node("bullet_list").is_some() {
                "bullet_list"
            } else {
                "bulletList"
            },
            limits,
            document_node_count,
            block_range.as_ref(),
            root_wrap_range.as_ref(),
        ),
    );
    commands.insert(
        "wrapOrderedList".into(),
        can_apply_list_type_local(
            document,
            schema,
            selection,
            if schema.node("ordered_list").is_some() {
                "ordered_list"
            } else {
                "orderedList"
            },
            limits,
            document_node_count,
            block_range.as_ref(),
            root_wrap_range.as_ref(),
        ),
    );
    if let Some(table_commands) = cached_table_commands {
        commands.extend(table_commands);
    } else {
        let table_commands = table_surface
            .as_ref()
            .expect("uncached table commands have a shared surface");
        for (name, command) in table_command_surface() {
            commands.insert(name.into(), table_commands.is_available(command));
        }
    }
    commands.insert(
        "wrapTaskList".into(),
        can_apply_list_type_local(
            document,
            schema,
            selection,
            if schema.node("task_list").is_some() {
                "task_list"
            } else {
                "taskList"
            },
            limits,
            document_node_count,
            block_range.as_ref(),
            root_wrap_range.as_ref(),
        ),
    );
    commands
}

pub(crate) enum StructuralCommand<'a> {
    ToggleBlockquote,
    ToggleCodeBlock,
    ToggleHeading(u8),
    SetParagraph,
    ApplyListType(&'a str),
    WrapInList {
        list_type: &'a str,
        item_type: &'a str,
    },
}

pub(crate) fn structural_command_is_available(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    limits: &ResourceLimits,
    document_node_count: usize,
    command: StructuralCommand<'_>,
) -> bool {
    let block_range = selection
        .text_range(document)
        .and_then(|(from, to)| selected_block_range(document, schema, from, to));
    match command {
        StructuralCommand::ToggleBlockquote => can_toggle_blockquote_local(
            document,
            schema,
            selection,
            limits,
            document_node_count,
            block_range.as_ref(),
        ),
        StructuralCommand::ToggleCodeBlock => {
            can_toggle_code_block(document, schema, block_range.as_ref())
        }
        StructuralCommand::ToggleHeading(level) => {
            can_toggle_heading(document, schema, block_range.as_ref(), level)
        }
        StructuralCommand::SetParagraph => {
            can_set_paragraph(document, schema, block_range.as_ref())
        }
        StructuralCommand::ApplyListType(list_type) => can_apply_list_type_local(
            document,
            schema,
            selection,
            list_type,
            limits,
            document_node_count,
            block_range.as_ref(),
            root_wrap_range(document, schema, selection).as_ref(),
        ),
        StructuralCommand::WrapInList {
            list_type,
            item_type,
        } => block_range.is_some_and(|range| {
            can_wrap_range_in_list_local(
                document,
                schema,
                &range,
                list_type,
                item_type,
                limits,
                document_node_count,
            )
        }),
    }
}

pub(crate) fn table_command_surface() -> [(&'static str, TableCommand); TABLE_COMMAND_ENTRIES] {
    [
        (
            "insertTable",
            TableCommand::InsertTable {
                rows: DEFAULT_INSERTED_TABLE_ROWS,
                columns: DEFAULT_INSERTED_TABLE_COLUMNS,
                with_header_row: DEFAULT_INSERTED_TABLE_HEADER_ROW,
            },
        ),
        ("deleteTable", TableCommand::DeleteTable { table_pos: None }),
        (
            "addTableRowBefore",
            TableCommand::AddTableRow {
                side: TableEdge::Before,
            },
        ),
        (
            "addTableRowAfter",
            TableCommand::AddTableRow {
                side: TableEdge::After,
            },
        ),
        ("deleteTableRows", TableCommand::DeleteTableRows),
        (
            "addTableColumnBefore",
            TableCommand::AddTableColumn {
                side: TableEdge::Before,
            },
        ),
        (
            "addTableColumnAfter",
            TableCommand::AddTableColumn {
                side: TableEdge::After,
            },
        ),
        ("deleteTableColumns", TableCommand::DeleteTableColumns),
        (
            "toggleTableHeaderRow",
            TableCommand::ToggleTableHeader {
                target: TableHeaderTarget::Row,
            },
        ),
        (
            "toggleTableHeaderColumn",
            TableCommand::ToggleTableHeader {
                target: TableHeaderTarget::Column,
            },
        ),
        (
            "toggleTableHeaderCell",
            TableCommand::ToggleTableHeader {
                target: TableHeaderTarget::Cell,
            },
        ),
        ("clearTableCells", TableCommand::ClearTableCells),
        ("selectTableRows", TableCommand::SelectTableRows),
        ("selectTableColumns", TableCommand::SelectTableColumns),
        ("mergeTableCells", TableCommand::MergeTableCells),
        ("splitTableCell", TableCommand::SplitTableCell),
        (
            "moveToNextTableCell",
            TableCommand::MoveToAdjacentCell {
                step: CellStep::Forward,
                append_row: DEFAULT_TAB_APPENDS_A_ROW,
            },
        ),
        (
            "moveToPreviousTableCell",
            TableCommand::MoveToAdjacentCell {
                step: CellStep::Backward,
                append_row: DEFAULT_TAB_APPENDS_A_ROW,
            },
        ),
    ]
}

#[cfg(test)]
pub(crate) fn active_state_for_debug_invariant(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    stored_marks: Option<&[Mark]>,
    limits: &ResourceLimits,
    document_node_count: usize,
) -> ActiveState {
    let commands = command_applicability_with_known_node_count_impl(
        document,
        schema,
        selection,
        limits,
        document_node_count,
        None,
    );
    active_state_impl(document, schema, selection, stored_marks, commands, limits)
}

include!("editor_state/structure.rs");

/// Whether the document holds nothing the user has authored.
///
/// True only for the single empty default text block a fresh editor starts
/// with. Anything else — text, a second block, or a block that carries
/// structure such as a list item, a blockquote, or a heading — is content, even
/// when it renders no characters at all.
///
/// This is the authority for a host's empty-state affordances (the placeholder
/// above all). Hosts must not re-derive it from rendered text: an empty bullet
/// contributes no characters, so any character-based test reports it as empty
/// and hides a structure the user can plainly see.
pub(crate) fn document_is_empty(document: &Document, schema: &Schema) -> bool {
    document_is_empty_after_omitting(document, schema, |_| false)
}

/// Whether the document remains empty after a caller omits selected direct
/// children from the root and the preferred text block.
///
/// The omission is intentionally structural: it never derives emptiness from
/// rendered text, so authored zero-width text and empty non-text containers
/// remain content. Callers use this for presentation-only visibility rules
/// without mutating the admitted document.
pub(crate) fn document_is_empty_after_omitting(
    document: &Document,
    schema: &Schema,
    mut is_omitted: impl FnMut(&Node) -> bool,
) -> bool {
    let Some(content) = document.root().content() else {
        return true;
    };
    let mut blocks = content.iter().filter(|node| !is_omitted(node));
    let Some(block) = blocks.next() else {
        return true;
    };
    if blocks.next().is_some() {
        return false;
    }
    schema
        .preferred_text_block()
        .is_some_and(|spec| spec.name == block.node_type())
        && block
            .content()
            .is_none_or(|content| content.iter().all(|node| is_omitted(node)))
}

pub(crate) fn trailing_empty_text_block_count_after_omitting(
    document: &Document,
    schema: &Schema,
    mut is_omitted: impl FnMut(&Node) -> bool,
) -> usize {
    let Some(content) = document.root().content() else {
        return 0;
    };
    let Some(preferred_text_block) = schema.preferred_text_block() else {
        return 0;
    };
    let visible_blocks = content
        .iter()
        .filter(|node| !is_omitted(node))
        .collect::<Vec<_>>();

    visible_blocks
        .into_iter()
        .rev()
        .take_while(|block| {
            block.node_type() == preferred_text_block.name
                && block
                    .content()
                    .is_none_or(|content| content.iter().all(|node| is_omitted(node)))
        })
        .count()
}

pub(crate) fn document_node_count(node: &Node) -> usize {
    node.content().map_or(1, |content| {
        content
            .iter()
            .map(document_node_count)
            .fold(1usize, usize::saturating_add)
    })
}

fn node_relative_depth(node: &Node) -> usize {
    node.content().map_or(1, |content| {
        content
            .iter()
            .map(node_relative_depth)
            .max()
            .unwrap_or(0)
            .saturating_add(1)
    })
}

fn containing_node_path_at<'a>(
    document: &'a Document,
    schema: &Schema,
    pos: u32,
    matches_node: impl Fn(&NodeRole, &str) -> bool,
) -> Option<(Vec<u32>, &'a Node)> {
    let resolved = document.resolve(pos).ok()?;
    let mut node = document.root();
    let mut path = Vec::new();
    let mut nearest = None;
    for index in resolved.node_path {
        node = node.child(index as usize)?;
        path.push(index);
        let spec = schema.node(node.node_type())?;
        if matches_node(&spec.role, node.node_type()) {
            nearest = Some((path.clone(), node));
        }
    }
    nearest
}

include!("editor_state/selection.rs");

pub(crate) fn paragraph_node_name(schema: &Schema) -> Option<&str> {
    schema
        .node_by_html_tag("p")
        .or_else(|| schema.node("paragraph"))
        .map(|spec| spec.name.as_str())
}

fn list_attrs_for_type(
    list_type: &str,
    current_attrs: &HashMap<String, serde_json::Value>,
) -> HashMap<String, serde_json::Value> {
    if matches!(list_type, "orderedList" | "ordered_list") {
        current_attrs
            .get("start")
            .map(|start| HashMap::from([("start".into(), start.clone())]))
            .unwrap_or_default()
    } else {
        HashMap::new()
    }
}

fn inline_nodes_at_position(document: &Document, position: u32) -> (Option<&Node>, Option<&Node>) {
    let Ok(resolved) = document.resolve(position) else {
        return (None, None);
    };
    let Some(content) = resolved.parent(document).content() else {
        return (None, None);
    };
    let mut offset = 0u32;
    let mut before = None;
    let mut after = None;
    for child in content.iter() {
        let end = offset.saturating_add(child.node_size());
        if offset < resolved.parent_offset && resolved.parent_offset < end {
            return (Some(child), Some(child));
        }
        if end == resolved.parent_offset {
            before = Some(child);
        }
        if offset == resolved.parent_offset {
            after = Some(child);
            break;
        }
        offset = end;
    }
    (before, after)
}

pub(crate) fn marks_at_position(document: &Document, schema: &Schema, position: u32) -> Vec<Mark> {
    let (before, after) = inline_nodes_at_position(document, position);
    let (main, other) = if let Some(before) = before {
        (Some(before), after)
    } else {
        (after, None)
    };
    boundary_marks(schema, main, other)
}

pub(crate) fn marks_across_range(
    document: &Document,
    schema: &Schema,
    from: u32,
    to: u32,
) -> Vec<Mark> {
    let (_, start) = inline_nodes_at_position(document, from);
    let (_, end) = inline_nodes_at_position(document, to);
    boundary_marks(schema, start, end)
}

fn boundary_marks(schema: &Schema, main: Option<&Node>, other: Option<&Node>) -> Vec<Mark> {
    main.map_or_else(Vec::new, |node| {
        node.marks()
            .iter()
            .filter(|mark| {
                schema
                    .mark(mark.mark_type())
                    .is_none_or(|spec| spec.inclusive)
                    || other.is_some_and(|node| node.marks().contains(mark))
            })
            .cloned()
            .collect()
    })
}

pub(crate) fn range_mark_coverage(
    document: &Document,
    from: u32,
    to: u32,
    mark_name: &str,
) -> Option<bool> {
    let resolved = document.resolve(from).ok()?;
    let content = resolved.parent(document).content()?;
    let from_offset = resolved.parent_offset;
    let to_offset = from_offset.saturating_add(to.saturating_sub(from));
    let mut offset = 0u32;
    let mut coverage = None;
    for child in content.iter() {
        let end = offset.saturating_add(child.node_size());
        if child.is_text() && end > from_offset && offset < to_offset {
            if !child
                .marks()
                .iter()
                .any(|mark| mark.mark_type() == mark_name)
            {
                return Some(false);
            }
            coverage = Some(true);
        }
        offset = end;
    }
    coverage
}

pub(crate) fn mark_range_at_position(
    document: &Document,
    position: u32,
    mark_name: &str,
) -> Option<(u32, u32)> {
    let resolved = document.resolve(position).ok()?;
    let content = resolved.parent(document).content()?;
    let parent_content_start = content_start_for_path(document, &resolved.node_path)?;
    let mut offset = 0u32;
    let mut target = None;
    for (index, child) in content.iter().enumerate() {
        let end = offset.checked_add(child.node_size())?;
        if child.is_text()
            && child
                .marks()
                .iter()
                .any(|mark| mark.mark_type() == mark_name)
            && offset <= resolved.parent_offset
            && resolved.parent_offset <= end
        {
            target = Some((index, offset, end));
            break;
        }
        offset = end;
    }
    let (index, mut start, mut end) = target?;
    let target_mark = content
        .child(index)?
        .marks()
        .iter()
        .find(|mark| mark.mark_type() == mark_name)?;
    let mut left = index;
    while left > 0 {
        let sibling = content.child(left - 1)?;
        if !sibling.is_text() || !sibling.marks().iter().any(|mark| mark == target_mark) {
            break;
        }
        start = start.checked_sub(sibling.node_size())?;
        left -= 1;
    }
    let mut right = index;
    while right + 1 < content.child_count() {
        let sibling = content.child(right + 1)?;
        if !sibling.is_text() || !sibling.marks().iter().any(|mark| mark == target_mark) {
            break;
        }
        end = end.checked_add(sibling.node_size())?;
        right += 1;
    }
    Some((
        parent_content_start.checked_add(start)?,
        parent_content_start.checked_add(end)?,
    ))
}

fn content_start_for_path(document: &Document, path: &[u32]) -> Option<u32> {
    let mut start = 0u32;
    let mut node = document.root();
    for index in path.iter().copied() {
        let content = node.content()?;
        for sibling in content.iter().take(index as usize) {
            start = start.checked_add(sibling.node_size())?;
        }
        start = start.checked_add(1)?;
        node = content.child(index as usize)?;
    }
    Some(start)
}

pub(crate) fn nodes_at_position(document: &Document, position: u32) -> Vec<String> {
    let Ok(resolved) = document.resolve(position) else {
        return Vec::new();
    };
    let mut result = vec![document.root().node_type().to_string()];
    let mut node = document.root();
    for index in resolved.node_path {
        let Some(child) = node.child(index as usize) else {
            break;
        };
        result.push(child.node_type().to_string());
        node = child;
    }
    result
}

fn effective_marks_for_selection(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    stored_marks: Option<&[Mark]>,
) -> Vec<Mark> {
    let (anchor, head) = match selection {
        Selection::Text { anchor, head } => (anchor, head),
        Selection::Node { pos } => (pos, pos),
        Selection::Cell { .. } | Selection::All => return Vec::new(),
    };
    if anchor == head {
        return stored_marks
            .map(<[Mark]>::to_vec)
            .unwrap_or_else(|| marks_at_position(document, schema, *anchor));
    }
    let from = (*anchor).min(*head);
    let to = (*anchor).max(*head);
    let mut common: Option<Vec<Mark>> = None;
    let mut common_color = None;
    visit_text_runs(document.root(), schema, 0, from, to, &mut |run| {
        let color = run
            .style()
            .and_then(|style| style.attrs().get(COLOR_ATTR))
            .and_then(serde_json::Value::as_str);
        if let Some(marks) = &mut common {
            marks.retain(|mark| run.marks.contains(mark));
            if common_color != color {
                common_color = None;
            }
        } else {
            common = Some(run.marks.to_vec());
            common_color = color;
        }
        true
    });
    let Some(mut common) = common else {
        return marks_at_position(document, schema, from);
    };
    if let Some(color) = common_color.filter(|_| {
        !common
            .iter()
            .any(|mark| mark.mark_type() == TEXT_STYLE_MARK)
    }) {
        common.push(Mark::new(
            TEXT_STYLE_MARK.into(),
            HashMap::from([(COLOR_ATTR.into(), color.into())]),
        ));
    }
    common
}

struct TextRun<'a> {
    from: u32,
    to: u32,
    parent: &'a Node,
    marks: &'a [Mark],
}

impl<'a> TextRun<'a> {
    fn style(&self) -> Option<&'a Mark> {
        self.marks
            .iter()
            .find(|mark| mark.mark_type() == TEXT_STYLE_MARK)
    }
}

fn visit_text_runs<'a>(
    node: &'a Node,
    schema: &Schema,
    mut start: u32,
    from: u32,
    to: u32,
    visit: &mut impl FnMut(TextRun<'a>) -> bool,
) -> bool {
    let Some(content) = node.content() else {
        return true;
    };
    for child in content.iter() {
        if start >= to {
            break;
        }
        let end = start.saturating_add(child.node_size());
        if end > from {
            if child.is_text() {
                if !visit(TextRun {
                    from: start.max(from),
                    to: end.min(to),
                    parent: node,
                    marks: child.marks(),
                }) {
                    return false;
                }
            } else if !schema.is_inline_content_node(child.node_type())
                && !visit_text_runs(child, schema, start.saturating_add(1), from, to, visit)
            {
                return false;
            }
        }
        start = end;
    }
    true
}

fn can_set_text_color(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    stored_marks: Option<&[Mark]>,
) -> bool {
    visit_text_color_targets(document, schema, selection, stored_marks, |_, _, _| {})
}

pub(crate) fn visit_text_color_targets(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    stored_marks: Option<&[Mark]>,
    mut visit: impl FnMut(u32, u32, Option<&Mark>),
) -> bool {
    let Selection::Text { anchor, head } = *selection else {
        return false;
    };
    let Some(spec) = schema
        .mark(TEXT_STYLE_MARK)
        .filter(|spec| crate::text_color::supports_text_color(spec))
    else {
        return false;
    };
    let needs_style = spec
        .attrs
        .iter()
        .any(|(name, attr)| name != COLOR_ATTR && !attr.has_default);
    let mut found = false;
    let mut check = |run: TextRun<'_>| {
        let Some(parent) = schema.node(run.parent.node_type()) else {
            return false;
        };
        let style = run.style();
        if !matches!(parent.role, NodeRole::TextBlock)
            || (needs_style && style.is_none())
            || !schema.allows_mark_at(parent, spec, run.marks.iter().map(Mark::mark_type))
        {
            return false;
        }
        visit(run.from, run.to, style);
        found = true;
        true
    };
    if anchor == head {
        let Ok(resolved) = document.resolve(anchor) else {
            return false;
        };
        let inherited;
        let marks = if let Some(marks) = stored_marks {
            marks
        } else {
            inherited = marks_at_position(document, schema, anchor);
            &inherited
        };
        return check(TextRun {
            from: anchor,
            to: head,
            parent: resolved.parent(document),
            marks,
        });
    }
    visit_text_runs(
        document.root(),
        schema,
        0,
        anchor.min(head),
        anchor.max(head),
        &mut check,
    ) && found
}

pub(crate) fn insertable_nodes_for_selection(
    document: &Document,
    schema: &Schema,
    selection: &Selection,
    limits: &ResourceLimits,
) -> Vec<String> {
    let position = match selection.from(document) {
        Some(from) => from,
        None => selection.anchor(document),
    };
    match selection {
        Selection::All | Selection::Cell { .. } => Vec::new(),
        Selection::Node { .. } | Selection::Text { .. } => {
            insertable_nodes(document, schema, position, limits).unwrap_or_default()
        }
    }
}

fn insertable_nodes(
    document: &Document,
    schema: &Schema,
    position: u32,
    limits: &ResourceLimits,
) -> Result<Vec<String>, ()> {
    let resolved = document.resolve(position).map_err(|_| ())?;
    let (parent, prefix, suffix) =
        block_parent_and_siblings(document, schema, &resolved).ok_or(())?;
    let spec = schema.node(parent.node_type()).ok_or(())?;
    let work = limits.max_document_nodes.saturating_mul(128);
    let budget = WorkBudget::new(work);
    let insertable = schema.insertable_nodes_at_with_budget(spec, &prefix, &suffix, &budget)?;
    let mut filtered = insertable
        .into_iter()
        .filter(|node_type| {
            schema
                .node(node_type)
                .is_some_and(|spec| matches!(spec.role, NodeRole::Block) && spec.is_void)
        })
        .collect::<Vec<_>>();
    if matches!(parent.node_type(), "listItem" | "list_item") {
        filtered.retain(|node_type| {
            !matches!(node_type.as_str(), "horizontalRule" | "horizontal_rule")
        });
    }
    let inline_parent = resolved.parent(document);
    if let Some(inline_parent_spec) = schema
        .node(inline_parent.node_type())
        .filter(|spec| matches!(spec.role, NodeRole::TextBlock))
    {
        for node_type in schema
            .all_nodes()
            .filter(|spec| {
                matches!(spec.role, NodeRole::HardBreak | NodeRole::Inline)
                    && spec.is_void
                    && inline_parent_spec
                        .content
                        .matches(&[spec.name.as_str()], |child, symbol| {
                            schema.node_matches_symbol(child, symbol)
                        })
            })
            .map(|spec| spec.name.clone())
        {
            if !filtered.contains(&node_type) {
                filtered.push(node_type);
            }
        }
    }
    Ok(filtered)
}

fn block_parent_and_siblings<'a>(
    document: &'a Document,
    schema: &Schema,
    resolved: &crate::model::resolved_pos::ResolvedPos,
) -> Option<(&'a Node, Vec<&'a str>, Vec<&'a str>)> {
    let mut path_nodes = vec![document.root()];
    let mut current = document.root();
    for index in &resolved.node_path {
        current = current.child(*index as usize)?;
        path_nodes.push(current);
    }
    for depth in (0..path_nodes.len()).rev() {
        let node = path_nodes[depth];
        if schema
            .node(node.node_type())
            .is_some_and(|spec| matches!(spec.role, NodeRole::TextBlock))
        {
            continue;
        }
        let insertion_index = if let Some(index) = resolved.node_path.get(depth) {
            usize::try_from(*index).ok()?.saturating_add(1)
        } else {
            let mut consumed = 0u32;
            node.content()?
                .iter()
                .take_while(|child| {
                    let before =
                        consumed.saturating_add(child.node_size()) <= resolved.parent_offset;
                    if before {
                        consumed = consumed.saturating_add(child.node_size());
                    }
                    before
                })
                .count()
        };
        let content = node.content()?;
        let prefix = content
            .iter()
            .take(insertion_index)
            .map(Node::node_type)
            .collect();
        let suffix = content
            .iter()
            .skip(insertion_index)
            .map(Node::node_type)
            .collect();
        return Some((node, prefix, suffix));
    }
    None
}

fn containing_list_node_at<'a>(
    document: &'a Document,
    schema: &Schema,
    position: u32,
) -> Option<&'a Node> {
    let resolved = document.resolve(position).ok()?;
    let mut node = document.root();
    let mut nearest = None;
    for index in resolved.node_path {
        node = node.child(index as usize)?;
        if schema
            .node(node.node_type())
            .is_some_and(|spec| matches!(spec.role, NodeRole::List { .. }))
        {
            nearest = Some(node);
        }
    }
    nearest
}

#[cfg(test)]
#[path = "editor_state/tests.rs"]
mod tests;
