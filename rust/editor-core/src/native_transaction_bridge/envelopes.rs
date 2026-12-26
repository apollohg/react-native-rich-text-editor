#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct InputRequestEnvelope {
    version: u32,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    request_id: u64,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    base_document_revision: u64,
    text: String,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CommandRequestEnvelope {
    version: u32,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    request_id: u64,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    base_document_revision: u64,
    command: CommandEnvelope,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SelectionRequestEnvelope {
    version: u32,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    request_id: u64,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    base_document_revision: u64,
    selection: SelectionEnvelope,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LocalApiRequestEnvelope {
    version: u32,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    request_id: u64,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    base_document_revision: u64,
    #[serde(default)]
    set_json: Option<serde_json::Value>,
    #[serde(default)]
    set_html: Option<String>,
    history: HistoryModeEnvelope,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum HistoryModeEnvelope {
    UndoableBoundary,
    ResetAndClear,
}

impl From<HistoryModeEnvelope> for ReplacementHistory {
    fn from(mode: HistoryModeEnvelope) -> Self {
        match mode {
            HistoryModeEnvelope::UndoableBoundary => Self::UndoableBoundary,
            HistoryModeEnvelope::ResetAndClear => Self::ResetAndClear,
        }
    }
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct PositionEnvelope {
    offset: u32,
    kind: OffsetKindEnvelope,
    #[serde(default)]
    affinity: Option<AffinityEnvelope>,
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SelectionPositionEnvelope {
    offset: u32,
    kind: SelectionOffsetKindEnvelope,
    #[serde(default)]
    affinity: Option<AffinityEnvelope>,
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
enum SelectionOffsetKindEnvelope {
    Scalar,
    Utf16,
    Document,
}

impl From<SelectionPositionEnvelope> for crate::yrs_engine::CellSelectionPoint {
    fn from(position: SelectionPositionEnvelope) -> Self {
        let affinity = position_affinity(position.affinity);
        match position.kind {
            SelectionOffsetKindEnvelope::Scalar => Self::Editor(RevisionedPosition {
                offset: position.offset,
                kind: EditorOffsetKind::Scalar,
                affinity,
            }),
            SelectionOffsetKindEnvelope::Utf16 => Self::Editor(RevisionedPosition {
                offset: position.offset,
                kind: EditorOffsetKind::Utf16,
                affinity,
            }),
            SelectionOffsetKindEnvelope::Document => Self::Document {
                opening: position.offset,
                affinity,
            },
        }
    }
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
enum OffsetKindEnvelope {
    Scalar,
    Utf16,
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
enum AffinityEnvelope {
    Before,
    After,
}

fn position_affinity(affinity: Option<AffinityEnvelope>) -> Affinity {
    match affinity {
        Some(AffinityEnvelope::Before) => Affinity::Before,
        Some(AffinityEnvelope::After) => Affinity::After,
        None => DEFAULT_POSITION_AFFINITY,
    }
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct MovedCellsEnvelope {
    anchor_cell: u32,
    head_cell: u32,
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CellDropEnvelope {
    target_cell: u32,
    moved_cells: Option<MovedCellsEnvelope>,
}

impl From<CellDropEnvelope> for TableCellDrop {
    fn from(drop: CellDropEnvelope) -> Self {
        Self {
            target_cell: drop.target_cell,
            moved_cells: drop.moved_cells.map(|moved| MovedTableCells {
                anchor_cell: moved.anchor_cell,
                head_cell: moved.head_cell,
            }),
        }
    }
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct RangeEnvelope {
    from: PositionEnvelope,
    to: PositionEnvelope,
}

impl From<PositionEnvelope> for RevisionedPosition {
    fn from(position: PositionEnvelope) -> Self {
        Self {
            offset: position.offset,
            kind: match position.kind {
                OffsetKindEnvelope::Scalar => EditorOffsetKind::Scalar,
                OffsetKindEnvelope::Utf16 => EditorOffsetKind::Utf16,
            },
            affinity: position_affinity(position.affinity),
        }
    }
}

impl From<RangeEnvelope> for RevisionedRange {
    fn from(range: RangeEnvelope) -> Self {
        Self {
            from: range.from.into(),
            to: range.to.into(),
        }
    }
}

/// Data-only mirror of the full [`TypedCommand`] surface.
#[derive(serde::Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum CommandEnvelope {
    InsertText {
        text: String,
    },
    DeleteRange {
        range: RangeEnvelope,
    },
    DeleteBackward,
    ReplaceSelectionText {
        text: String,
    },
    Paste {
        fragment: Option<String>,
        html: Option<String>,
        text: Option<String>,
        #[serde(default, rename = "plainText")]
        plain_text: bool,
        #[serde(default, rename = "cellDrop")]
        cell_drop: Option<CellDropEnvelope>,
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
        #[serde(rename = "markType")]
        mark_type: String,
    },
    SetMark {
        #[serde(rename = "markType")]
        mark_type: String,
        #[serde(default)]
        attrs: HashMap<String, serde_json::Value>,
    },
    UnsetMark {
        #[serde(rename = "markType")]
        mark_type: String,
    },
    SetTextColor {
        #[serde(deserialize_with = "serde::Deserialize::deserialize")]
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
        #[serde(rename = "listType")]
        list_type: String,
    },
    WrapInList {
        #[serde(rename = "listType")]
        list_type: String,
        #[serde(rename = "itemType")]
        item_type: String,
    },
    UnwrapFromList,
    IndentListItem,
    OutdentListItem,
    ToggleTaskItemChecked {
        #[serde(default)]
        at: Option<PositionEnvelope>,
    },
    InsertNode {
        #[serde(rename = "nodeType")]
        node_type: String,
    },
    UpdateNodeAttrs {
        #[serde(rename = "docPos")]
        doc_pos: u32,
        #[serde(default)]
        attrs: HashMap<String, serde_json::Value>,
    },
    UpdateInlineNode {
        #[serde(rename = "docPos")]
        doc_pos: u32,
        #[serde(rename = "nodeType")]
        node_type: String,
        #[serde(default)]
        attrs: Option<HashMap<String, serde_json::Value>>,
        #[serde(default)]
        text: Option<String>,
    },
    ResizeImage {
        at: PositionEnvelope,
        width: u32,
        height: u32,
    },
    MoveSelection {
        range: RangeEnvelope,
        at: PositionEnvelope,
    },
    InsertTable {
        #[serde(default, deserialize_with = "deserialize_optional_table_dimension")]
        rows: Option<u32>,
        #[serde(default, deserialize_with = "deserialize_optional_table_dimension")]
        columns: Option<u32>,
        #[serde(default, rename = "withHeaderRow")]
        with_header_row: Option<bool>,
    },
    DeleteTable {
        #[serde(
            default,
            rename = "tablePos",
            deserialize_with = "deserialize_explicit_unsigned"
        )]
        table_pos: Option<u32>,
    },
    AddTableRow {
        side: TableEdgeEnvelope,
    },
    DeleteTableRows,
    AddTableColumn {
        side: TableEdgeEnvelope,
    },
    DeleteTableColumns,
    ToggleTableHeader {
        target: TableHeaderTargetEnvelope,
    },
    SelectTableRows,
    SelectTableColumns,
    ClearTableCells,
    MergeTableCells,
    SplitTableCell,
    SetTableColumnWidth {
        #[serde(deserialize_with = "deserialize_table_column_width")]
        width: u32,
        #[serde(default, deserialize_with = "deserialize_explicit_unsigned")]
        column: Option<u32>,
        #[serde(
            default,
            rename = "tablePos",
            deserialize_with = "deserialize_explicit_unsigned"
        )]
        table_pos: Option<u32>,
    },
    MoveToAdjacentCell {
        step: CellStepEnvelope,
        #[serde(default, rename = "appendRow")]
        append_row: Option<bool>,
    },
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
enum CellStepEnvelope {
    Forward,
    Backward,
}

impl From<CellStepEnvelope> for CellStep {
    fn from(step: CellStepEnvelope) -> Self {
        match step {
            CellStepEnvelope::Forward => Self::Forward,
            CellStepEnvelope::Backward => Self::Backward,
        }
    }
}

fn deserialize_table_column_width<'de, D>(deserializer: D) -> Result<u32, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let width = <u32 as serde::Deserialize>::deserialize(deserializer)?;
    if (MIN_TABLE_COLUMN_WIDTH..=MAX_TABLE_COLUMN_WIDTH).contains(&width) {
        return Ok(width);
    }
    Err(serde::de::Error::custom(format!(
        "table column width {width} is outside \
         {MIN_TABLE_COLUMN_WIDTH}..={MAX_TABLE_COLUMN_WIDTH}"
    )))
}

fn deserialize_explicit_unsigned<'de, D>(deserializer: D) -> Result<Option<u32>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    <u32 as serde::Deserialize>::deserialize(deserializer).map(Some)
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
enum TableEdgeEnvelope {
    Before,
    After,
}

impl From<TableEdgeEnvelope> for TableEdge {
    fn from(side: TableEdgeEnvelope) -> Self {
        match side {
            TableEdgeEnvelope::Before => Self::Before,
            TableEdgeEnvelope::After => Self::After,
        }
    }
}

#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
enum TableHeaderTargetEnvelope {
    Row,
    Column,
    Cell,
}

impl From<TableHeaderTargetEnvelope> for TableHeaderTarget {
    fn from(target: TableHeaderTargetEnvelope) -> Self {
        match target {
            TableHeaderTargetEnvelope::Row => Self::Row,
            TableHeaderTargetEnvelope::Column => Self::Column,
            TableHeaderTargetEnvelope::Cell => Self::Cell,
        }
    }
}

fn deserialize_optional_table_dimension<'de, D>(deserializer: D) -> Result<Option<u32>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = <Option<u32> as serde::Deserialize>::deserialize(deserializer)?;
    match value {
        None => Ok(None),
        Some(dimension)
            if (MIN_INSERTED_TABLE_DIMENSION..=MAX_INSERTED_TABLE_DIMENSION)
                .contains(&dimension) =>
        {
            Ok(Some(dimension))
        }
        Some(dimension) => Err(serde::de::Error::custom(format!(
            "table dimension {dimension} is outside \
             {MIN_INSERTED_TABLE_DIMENSION}..={MAX_INSERTED_TABLE_DIMENSION}"
        ))),
    }
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct NativeIntentRequestEnvelope {
    version: u32,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    request_id: u64,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    owner_id: u64,
    #[serde(deserialize_with = "deserialize_canonical_u64")]
    position_epoch: u64,
    intent: NativeIntentEnvelope,
}

#[derive(serde::Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum NativeIntentEnvelope {
    SetSelection {
        anchor: u32,
        head: u32,
    },
    InsertText {
        anchor: u32,
        head: u32,
        text: String,
    },
    ReplaceSelectionText {
        anchor: u32,
        head: u32,
        text: String,
    },
    UndoInputRule {
        anchor: u32,
        head: u32,
    },
    DeleteBackward {
        anchor: u32,
        head: u32,
    },
    DeleteForward {
        anchor: u32,
        head: u32,
    },
    DeleteSurroundingText {
        anchor: u32,
        head: u32,
        before: u32,
        after: u32,
    },
    DeleteRange {
        anchor: u32,
        head: u32,
    },
    SplitBlock {
        anchor: u32,
        head: u32,
    },
    DeleteAndSplit {
        anchor: u32,
        head: u32,
    },
    InsertContentHtml {
        anchor: u32,
        head: u32,
        html: String,
    },
    InsertContentJson {
        anchor: u32,
        head: u32,
        json: serde_json::Value,
    },
    Command {
        anchor: u32,
        head: u32,
        command: CommandEnvelope,
    },
}

impl From<CommandEnvelope> for TypedCommand {
    fn from(command: CommandEnvelope) -> Self {
        match command {
            CommandEnvelope::InsertText { text } => Self::InsertText { text },
            CommandEnvelope::DeleteRange { range } => Self::DeleteRange {
                range: range.into(),
            },
            CommandEnvelope::DeleteBackward => Self::DeleteBackward,
            CommandEnvelope::ReplaceSelectionText { text } => Self::ReplaceSelectionText { text },
            CommandEnvelope::Paste {
                fragment,
                html,
                text,
                plain_text,
                cell_drop,
            } => Self::Paste {
                fragment,
                html,
                text,
                plain_text,
                allow_base64_images: false,
                input_filter: None,
                cell_drop: cell_drop.map(TableCellDrop::from),
            },
            CommandEnvelope::SplitBlock => Self::SplitBlock,
            CommandEnvelope::DeleteAndSplit => Self::DeleteAndSplit,
            CommandEnvelope::InsertContentJson { json } => Self::InsertContentJson { json },
            CommandEnvelope::InsertContentHtml { html } => Self::InsertContentHtml { html },
            CommandEnvelope::ToggleMark { mark_type } => Self::ToggleMark { mark_type },
            CommandEnvelope::SetMark { mark_type, attrs } => Self::SetMark { mark_type, attrs },
            CommandEnvelope::UnsetMark { mark_type } => Self::UnsetMark { mark_type },
            CommandEnvelope::SetTextColor { color } => Self::SetTextColor { color },
            CommandEnvelope::ToggleHeading { level } => Self::ToggleHeading { level },
            CommandEnvelope::SetParagraph => Self::SetParagraph,
            CommandEnvelope::ToggleCodeBlock => Self::ToggleCodeBlock,
            CommandEnvelope::ToggleBlockquote => Self::ToggleBlockquote,
            CommandEnvelope::ApplyListType { list_type } => Self::ApplyListType { list_type },
            CommandEnvelope::WrapInList {
                list_type,
                item_type,
            } => Self::WrapInList {
                list_type,
                item_type,
            },
            CommandEnvelope::UnwrapFromList => Self::UnwrapFromList,
            CommandEnvelope::IndentListItem => Self::IndentListItem,
            CommandEnvelope::OutdentListItem => Self::OutdentListItem,
            CommandEnvelope::ToggleTaskItemChecked { at } => Self::ToggleTaskItemChecked {
                at: at.map(Into::into),
            },
            CommandEnvelope::InsertNode { node_type } => Self::InsertNode { node_type },
            CommandEnvelope::SetTextAlign { align } => Self::SetTextAlign { align },
            CommandEnvelope::UnsetTextAlign => Self::UnsetTextAlign,
            CommandEnvelope::UpdateNodeAttrs { doc_pos, attrs } => {
                Self::UpdateNodeAttrs { doc_pos, attrs }
            }
            CommandEnvelope::UpdateInlineNode {
                doc_pos,
                node_type,
                attrs,
                text,
            } => Self::UpdateInlineNode {
                doc_pos,
                node_type,
                attrs,
                text,
            },
            CommandEnvelope::ResizeImage { at, width, height } => Self::ResizeImage {
                at: at.into(),
                width,
                height,
            },
            CommandEnvelope::MoveSelection { range, at } => Self::MoveSelection {
                range: range.into(),
                at: at.into(),
            },
            CommandEnvelope::InsertTable {
                rows,
                columns,
                with_header_row,
            } => Self::Table(TableCommand::InsertTable {
                rows: rows.unwrap_or(DEFAULT_INSERTED_TABLE_ROWS),
                columns: columns.unwrap_or(DEFAULT_INSERTED_TABLE_COLUMNS),
                with_header_row: with_header_row.unwrap_or(DEFAULT_INSERTED_TABLE_HEADER_ROW),
            }),
            CommandEnvelope::DeleteTable { table_pos } => {
                Self::Table(TableCommand::DeleteTable { table_pos })
            }
            CommandEnvelope::AddTableRow { side } => {
                Self::Table(TableCommand::AddTableRow { side: side.into() })
            }
            CommandEnvelope::DeleteTableRows => Self::Table(TableCommand::DeleteTableRows),
            CommandEnvelope::AddTableColumn { side } => {
                Self::Table(TableCommand::AddTableColumn { side: side.into() })
            }
            CommandEnvelope::DeleteTableColumns => Self::Table(TableCommand::DeleteTableColumns),
            CommandEnvelope::ToggleTableHeader { target } => {
                Self::Table(TableCommand::ToggleTableHeader {
                    target: target.into(),
                })
            }
            CommandEnvelope::SelectTableRows => Self::Table(TableCommand::SelectTableRows),
            CommandEnvelope::SelectTableColumns => Self::Table(TableCommand::SelectTableColumns),
            CommandEnvelope::ClearTableCells => Self::Table(TableCommand::ClearTableCells),
            CommandEnvelope::MergeTableCells => Self::Table(TableCommand::MergeTableCells),
            CommandEnvelope::SplitTableCell => Self::Table(TableCommand::SplitTableCell),
            CommandEnvelope::SetTableColumnWidth {
                width,
                column,
                table_pos,
            } => Self::Table(TableCommand::SetTableColumnWidth {
                width,
                column,
                table_pos,
            }),
            CommandEnvelope::MoveToAdjacentCell { step, append_row } => {
                Self::Table(TableCommand::MoveToAdjacentCell {
                    step: step.into(),
                    append_row: append_row.unwrap_or(DEFAULT_TAB_APPENDS_A_ROW),
                })
            }
        }
    }
}

#[derive(serde::Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
enum SelectionEnvelope {
    Text {
        anchor: PositionEnvelope,
        head: PositionEnvelope,
    },
    Node {
        at: SelectionPositionEnvelope,
    },
    Cell {
        #[serde(rename = "anchorCell")]
        anchor_cell: SelectionPositionEnvelope,
        #[serde(rename = "headCell")]
        head_cell: SelectionPositionEnvelope,
    },
    Atom {
        #[serde(rename = "docPos")]
        doc_pos: u32,
        edge: AtomSelectionEdge,
    },
    All,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
enum AtomSelectionEdge {
    Node,
    Before,
    After,
}

impl From<SelectionEnvelope> for SelectionInput {
    fn from(selection: SelectionEnvelope) -> Self {
        match selection {
            SelectionEnvelope::Text { anchor, head } => Self::Text {
                anchor: anchor.into(),
                head: head.into(),
            },
            SelectionEnvelope::Node { at } => Self::Node { at: at.into() },
            SelectionEnvelope::Cell {
                anchor_cell,
                head_cell,
            } => Self::Cell {
                anchor: anchor_cell.into(),
                head: head_cell.into(),
            },
            SelectionEnvelope::All => Self::All,
            SelectionEnvelope::Atom { .. } => {
                unreachable!("atom selections require document mapping")
            }
        }
    }
}
