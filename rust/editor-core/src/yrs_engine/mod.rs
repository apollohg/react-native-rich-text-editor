mod awareness;
mod block_branch_index;
mod canonical;
mod codec;
mod commands;
mod compiler;
#[cfg(test)]
pub(crate) use compiler::cell_admission_error;
mod derived_state;
pub(crate) use derived_state::record_active_state_full_assembly;
#[cfg(test)]
pub(crate) use derived_state::take_localized_leaf_text_hashes_for_test;
mod editing_limits;
mod engine;
mod error;
mod history;
mod mutation;
#[cfg(test)]
#[path = "mutation_tests.rs"]
mod mutation_tests;
#[cfg(test)]
pub(crate) mod observability;
mod operation;
mod origin;
mod position;
mod prepared_admission;
mod snapshot;
mod update_preflight;
mod wire_number;

const RAW_STORAGE_WORK_MULTIPLIER: usize = 128;

fn raw_storage_work_limit(limits: &crate::boundary::ResourceLimits) -> usize {
    limits
        .max_document_nodes
        .saturating_mul(RAW_STORAGE_WORK_MULTIPLIER)
}

#[allow(unused_imports)]
pub use awareness::{
    decode_relative_cell_rectangle, encode_relative_cell_rectangle, AwarenessApplied,
    AwarenessCodec, AwarenessLimits, AwarenessPeer, RelativeCellRectangle,
    AWARENESS_CELL_RECTANGLE_KEY,
};
pub(crate) use block_branch_index::BlockBranchIndex;
pub(crate) use codec::YrsDocumentCodec;
pub(crate) use commands::TableCommandSurface;
pub use commands::{CommandPlan, MovedTableCells, TableCellDrop, TypedCommand};
pub(crate) use editing_limits::max_length_rejects_growth;
#[allow(unused_imports)]
pub use editing_limits::{
    EditingLimitOverrides, EditingLimits, HARD_MAX_DERIVED_OUTPUT_BYTES,
    HARD_MAX_OPERATIONS_PER_TRANSACTION, HARD_MAX_UNDO_GROUPS, HARD_MAX_UNDO_RETAINED_UNITS,
};
pub(crate) use engine::admit_local_import_document;
#[allow(unused_imports)]
pub use engine::PreparedRemoteUpdate;
pub use engine::{
    EngineCommit, EngineRenderState, InitializationMode, YrsDocumentEngine, YrsEngineConfig,
};
pub use error::{YrsEngineError, YrsEngineResult};
pub(crate) use operation::LoweringRefusal;
pub use operation::{
    Affinity, CellSelectionPoint, EditorOffsetKind, HistoryPolicy, NodeSelectionPoint,
    OperationError, OperationResult, RenderUpdate, ResolvedPoint, ResolvedSelection,
    RevisionedPosition, RevisionedRange, SelectionInput, SelectionIntent, StructuralEdit,
    StructuralEditBatch, StructuralReplacement, TransactionCommit, TypedOperation,
    TypedTransaction, TypedTransactionResult, DEFAULT_POSITION_AFFINITY,
};
pub use operation::{ReplacementHistory, RootReplacementError};
pub use origin::{DocumentOrigin, TransactionOrigin};
pub(crate) use position::editor_offset_to_doc_pos;
#[allow(unused_imports)]
pub(crate) use position::{
    cursor_sticky_index_from_doc_pos, relative_selection_resolves, sticky_index_to_doc_pos,
    surviving_relative_point_to_doc_pos,
};
#[allow(unused_imports)]
pub use position::{
    doc_pos_to_relative_point, relative_point_to_doc_pos, relative_selection_to_selection,
    revisioned_position_to_relative_point, scalar_offset_to_utf16, utf16_offset_to_scalar,
    RelativePoint, RelativeSelection,
};
pub(crate) use position::{scalar_offset_to_byte, scalar_offset_to_byte_and_utf16};

pub use snapshot::{DocumentScope, DocumentSnapshot, SNAPSHOT_FORMAT_VERSION};

#[cfg(test)]
pub(crate) use commands::{
    structural_edit_batch_for_test, table_action_plan_for_test, TableActionTestRequest,
};

#[cfg(test)]
mod block_branch_index_tests;

#[cfg(test)]
pub(crate) use mutation::{
    force_eager_mutation_lowering_for_test, reset_import_lookup_event_count_for_test,
    reset_range_format_lowering_counts_for_test, take_import_lookup_event_count_for_test,
    take_localized_inline_content_node_lookups_for_test, take_range_format_lowering_counts_for_test,
};
