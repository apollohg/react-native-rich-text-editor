use serde_json::{json, Value};

use super::inline_node_schema::{inline_tag_schema, tag_doc_json, MENTION_LABEL};
use super::large_table_fixture::{
    fixture_cell_text, keystroke_cell, multi_paragraph_cell_document, plain_table_document,
    session_with_document, session_with_document_and_editing_limits,
    session_with_schema_and_document, FRAGMENT_NAME,
};
use super::mention_schema::MENTION_NODE;
use crate::boundary::ResourceLimits;
use crate::model::Mark;
use crate::native_transaction_bridge::NativeTransactionBridge;
use crate::render::incremental::CachedRenderBlocks;
use crate::render::{RenderElement, INLINE_NODE_END_EDGE, INLINE_NODE_START_EDGE};
use crate::session::{EditorSession, SessionError};
use crate::tables::render::TableRenderRecord;
use crate::yrs_engine::observability::{
    reset_full_pass_counts_for_test, take_full_pass_counts_for_test, FullPassCounts,
};
use crate::yrs_engine::take_localized_leaf_text_hashes_for_test;
use crate::yrs_engine::{
    reset_range_format_lowering_counts_for_test,
    take_localized_inline_content_node_lookups_for_test,
    take_range_format_lowering_counts_for_test,
};
use crate::yrs_engine::{
    Affinity, EditingLimits, EditorOffsetKind, HistoryPolicy, InitializationMode,
    ResolvedSelection, RevisionedPosition, SelectionInput, SelectionIntent, TransactionOrigin,
    TypedCommand, TypedTransaction, YrsDocumentEngine, YrsEngineConfig,
};

const OWNER_ID: u64 = 9;
const INSERT_REQUEST_ID: u64 = 5;
const UNDO_REQUEST_ID: u64 = 6;
const REDO_REQUEST_ID: u64 = 7;
const INSERTED_TEXT: &str = "x";
const INSERT_INTENTS: [&str; 2] = ["insertText", "replaceSelectionText"];
const PROSE_TEXT: &str = "Prose";
const TABLE_SIZE: usize = 3;
const EMPTY_CELL: (usize, usize) = (1, 1);
const TEXT_CELL: (usize, usize) = (0, 1);
const MIDDLE_OFFSET: u32 = 3;
const LEAF_START: u32 = 0;
const IDENTITY_PREDICATE_VISIT_CEILING: usize = 64;
const INSERT_MARK_VALIDATION_NODES: usize = 2;
const DELETE_MARK_VALIDATION_NODES: usize = 10;
const LARGE_TABLE_ROWS: usize = 1000;
const LARGE_TABLE_COLUMNS: usize = 20;
const FIRST_EDIT_AFTER_LOAD_REPLICA_ENCODINGS: usize = 1;
const PROSE_PATH: [u32; 1] = [0];
const EMPTY_PARAGRAPH_PATH: [u32; 1] = [1];
const PROSE_TABLE_INDEX: u32 = 2;
const CELL_PARAGRAPH_INDEX: u32 = 0;
const MULTI_PARAGRAPH_SECOND_PARAGRAPH: [u32; 4] = [0, 1, 1, 2];
const MULTI_PARAGRAPH_ATOM_PARAGRAPH: [u32; 4] = [0, 1, 1, 0];
const NESTED_TABLE_CELL_PARAGRAPH: [u32; 7] = [0, 2, 2, 0, 0, 0, 0];
const INLINE_NODE_TYPED_TEXT: &str = "z";
const BOLD_MARK: &str = "bold";
const ITALIC_MARK: &str = "italic";
const TAG_DOC_NODE_POINTER: &str = "/content/0/content/1";
const TAG_DOC_TEXT_POINTERS: [&str; 3] = [
    "/content/0/content/0",
    "/content/0/content/1/content/0",
    "/content/0/content/2",
];
const PARAGRAPH_BOUNDARY_TOKENS: u32 = 2;
const PARAGRAPH_CONTENT_START: u32 = 1;
const TAG_DOC_CONTENT_END: u32 = 9;
const TAG_DOC_TYPED_NODE_POSITION: u32 = 4;
const TAG_DOC_NODE_POSITION: u32 = 3;
const TAG_DOC_AFTER_NODE_POSITION: u32 = 7;
const NODE_FREE_TEXT: &str = "abxycd";
const NODE_FREE_AB_END: u32 = 3;
const NODE_FREE_CD_START: u32 = 5;
const NODE_FREE_CONTENT_END: u32 = 7;
const TRAILING_PARAGRAPHS: usize = 64;
const TRAILING_PARAGRAPH_TEXT: &str = "trailing prose";
const REPLICA_REQUEST_ID: u64 = 30;
const BOLD_RANGE_SELECTION_REQUEST_ID: u64 = 31;
const LOCALIZED_FORMAT_HITS_PER_TOGGLE: usize = 1;
const HARD_BREAK_NODE: &str = "hardBreak";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ExpectedRoute {
    Localized,
    Generic,
    NestedTableRefusal,
    CellEdgeNoOp,
}

#[derive(Debug, Clone, Copy)]
enum CaretOffset {
    At(u32),
    FirstLeafEnd,
    ContentEnd,
}

struct TextblockEditCase {
    name: &'static str,
    document: Value,
    block_path: Vec<u32>,
    offset: CaretOffset,
    route: ExpectedRoute,
    intent: &'static str,
    selection_len: u32,
    replacement_text: &'static str,
    editing_limits: EditingLimits,
}

#[derive(Debug, PartialEq)]
struct CommitAudit {
    document_json: Value,
    encoded_state: Vec<u8>,
    document_revision: u64,
    state_revision: u64,
    selection: Option<ResolvedSelection>,
    stored_marks: Option<Vec<Mark>>,
    can_undo: bool,
    can_redo: bool,
    outbox_updates: usize,
    retained_history: (u64, usize),
}

#[derive(Debug, PartialEq)]
struct RunAudit {
    insert: Result<Value, SessionError>,
    after_insert: CommitAudit,
    undone: Result<bool, SessionError>,
    after_undo: CommitAudit,
    redone: Result<bool, SessionError>,
    after_redo: CommitAudit,
}

fn prose_and_table_document() -> Value {
    let mut table = plain_table_document(TABLE_SIZE, TABLE_SIZE)["content"][0].clone();
    let (row, column) = EMPTY_CELL;
    table["content"][row]["content"][column]["content"] = json!([{"type": "paragraph"}]);
    json!({
        "type": "doc",
        "content": [
            {"type": "paragraph", "content": [{"type": "text", "text": PROSE_TEXT}]},
            {"type": "paragraph"},
            table,
        ],
    })
}

fn cell_paragraph(cell: (usize, usize)) -> Vec<u32> {
    let (row, column) = cell;
    vec![
        PROSE_TABLE_INDEX,
        u32::try_from(row).expect("fixture rows fit u32"),
        u32::try_from(column).expect("fixture columns fit u32"),
        CELL_PARAGRAPH_INDEX,
    ]
}

fn textblock_edit_cases() -> Vec<TextblockEditCase> {
    let prose = prose_and_table_document;
    let cell_text_len =
        u32::try_from(fixture_cell_text(0, 0).chars().count()).expect("fixture cell text fits u32");
    let case = |name, document, block_path: &[u32], offset, route| TextblockEditCase {
        name,
        document,
        block_path: block_path.to_vec(),
        offset,
        route,
        intent: INSERT_INTENTS[0],
        selection_len: 0,
        replacement_text: INSERTED_TEXT,
        editing_limits: EditingLimits::default(),
    };
    vec![
        case(
            "prose mid-leaf",
            prose(),
            &PROSE_PATH,
            CaretOffset::At(MIDDLE_OFFSET),
            ExpectedRoute::Localized,
        ),
        case(
            "prose leaf end",
            prose(),
            &PROSE_PATH,
            CaretOffset::ContentEnd,
            ExpectedRoute::Localized,
        ),
        case(
            "prose leaf start",
            prose(),
            &PROSE_PATH,
            CaretOffset::At(LEAF_START),
            ExpectedRoute::Localized,
        ),
        case(
            "empty paragraph",
            prose(),
            &EMPTY_PARAGRAPH_PATH,
            CaretOffset::At(LEAF_START),
            ExpectedRoute::Localized,
        ),
        case(
            "cell mid-leaf",
            prose(),
            &cell_paragraph(TEXT_CELL),
            CaretOffset::At(MIDDLE_OFFSET),
            ExpectedRoute::Localized,
        ),
        case(
            "cell leaf end",
            prose(),
            &cell_paragraph(TEXT_CELL),
            CaretOffset::At(cell_text_len),
            ExpectedRoute::Localized,
        ),
        case(
            "cell leaf start",
            prose(),
            &cell_paragraph(TEXT_CELL),
            CaretOffset::At(LEAF_START),
            ExpectedRoute::Localized,
        ),
        case(
            "first keystroke into an empty cell",
            prose(),
            &cell_paragraph(EMPTY_CELL),
            CaretOffset::At(LEAF_START),
            ExpectedRoute::Localized,
        ),
        case(
            "second paragraph of a multi-paragraph cell",
            multi_paragraph_cell_document(),
            &MULTI_PARAGRAPH_SECOND_PARAGRAPH,
            CaretOffset::At(MIDDLE_OFFSET),
            ExpectedRoute::Localized,
        ),
        case(
            "text leaf end beside the inline atom",
            multi_paragraph_cell_document(),
            &MULTI_PARAGRAPH_ATOM_PARAGRAPH,
            CaretOffset::FirstLeafEnd,
            ExpectedRoute::Localized,
        ),
        case(
            "after the inline atom",
            multi_paragraph_cell_document(),
            &MULTI_PARAGRAPH_ATOM_PARAGRAPH,
            CaretOffset::ContentEnd,
            ExpectedRoute::Generic,
        ),
        case(
            "inside the nested table",
            multi_paragraph_cell_document(),
            &NESTED_TABLE_CELL_PARAGRAPH,
            CaretOffset::At(MIDDLE_OFFSET),
            ExpectedRoute::NestedTableRefusal,
        ),
    ]
}

fn caret_scalar(session: &EditorSession, block_path: &[u32], offset: CaretOffset) -> u32 {
    let document = session.engine.document().expect("the fixture is ready");
    let mut block = document.root();
    let mut position = 0u32;
    for &index in block_path {
        let index = usize::try_from(index).expect("fixture paths fit usize");
        let content = block
            .content()
            .expect("fixture path descends through elements");
        position += content
            .iter()
            .take(index)
            .map(|sibling| sibling.node_size())
            .sum::<u32>();
        block = content.child(index).expect("fixture path names a child");
        position += 1;
    }
    let offset = match offset {
        CaretOffset::At(offset) => offset,
        CaretOffset::FirstLeafEnd => block
            .child(0)
            .expect("fixture block has a first leaf")
            .node_size(),
        CaretOffset::ContentEnd => block
            .content()
            .expect("fixture path names a textblock")
            .size(),
    };
    session
        .engine
        .position_map()
        .expect("the fixture is ready")
        .doc_to_scalar(position + offset, document)
}

fn insert_request(session: &mut EditorSession, caret: u32) -> String {
    let epoch = session
        .pin_position_epoch(OWNER_ID, session.engine.revision())
        .expect("the fixture pins a position epoch");
    json!({
        "version": 1,
        "requestId": INSERT_REQUEST_ID.to_string(),
        "ownerId": OWNER_ID.to_string(),
        "positionEpoch": epoch.to_string(),
        "intent": {"type": "insertText", "anchor": caret, "head": caret, "text": INSERTED_TEXT},
    })
    .to_string()
}

fn commit_audit(session: &EditorSession) -> CommitAudit {
    CommitAudit {
        document_json: session
            .engine
            .document_json()
            .expect("the fixture is ready"),
        encoded_state: session.engine.encoded_state().expect("the fixture encodes"),
        document_revision: session.engine.revision(),
        state_revision: session.engine.state_revision(),
        selection: session.engine.resolved_selection().cloned(),
        stored_marks: session.engine.stored_marks().map(<[Mark]>::to_vec),
        can_undo: session.engine.can_undo(),
        can_redo: session.engine.can_redo(),
        outbox_updates: session
            .collaboration_outbox()
            .expect("the fixture attaches a collaboration runtime")
            .pending_document_update_count(),
        retained_history: session.engine.retained_history_for_test(),
    }
}

fn prepared_session(case: &TextblockEditCase, localized: bool) -> (EditorSession, String) {
    let mut session =
        session_with_document_and_editing_limits(&case.document, case.editing_limits.clone());
    session.attach_collaboration_runtime();
    if !localized {
        session.engine.drop_localized_text_index_for_test();
    }
    let caret = caret_scalar(&session, &case.block_path, case.offset);
    let request = insert_request(&mut session, caret);
    let mut request: Value = serde_json::from_str(&request).expect("request is JSON");
    request["intent"]["type"] = json!(case.intent);
    request["intent"]["head"] = json!(caret + case.selection_len);
    if INSERT_INTENTS.contains(&case.intent) {
        request["intent"]["text"] = json!(case.replacement_text);
    } else {
        request["intent"]
            .as_object_mut()
            .expect("intent is an object")
            .remove("text");
    }
    (session, request.to_string())
}

fn submit_insert(session: &mut EditorSession, request: &str) -> Result<Value, SessionError> {
    NativeTransactionBridge::new(session)
        .submit_native_intent(request)
        .map(|outcome| serde_json::from_str(&outcome).expect("native outcomes are JSON"))
}

fn run_case(case: &TextblockEditCase, localized: bool, intent: &str) -> (RunAudit, FullPassCounts) {
    let _clients = super::deterministic_clients::DeterministicClients::new();
    let (mut session, request) = prepared_session(case, localized);
    let mut request: Value = serde_json::from_str(&request).expect("request is JSON");
    request["intent"]["type"] = json!(intent);
    let request = request.to_string();
    reset_full_pass_counts_for_test();
    let insert = submit_insert(&mut session, &request);
    let passes = take_full_pass_counts_for_test();
    let after_insert = commit_audit(&session);
    let undone = NativeTransactionBridge::new(&mut session).undo(UNDO_REQUEST_ID);
    let after_undo = commit_audit(&session);
    let redone = NativeTransactionBridge::new(&mut session).redo(REDO_REQUEST_ID);
    let after_redo = commit_audit(&session);
    (
        RunAudit {
            insert,
            after_insert,
            undone,
            after_undo,
            redone,
            after_redo,
        },
        passes,
    )
}

fn document_wide_passes(passes: &FullPassCounts) -> [(&'static str, usize); 7] {
    [
        ("canonical_projections", passes.canonical_projections),
        ("canonical_serializations", passes.canonical_serializations),
        ("canonical_hashes", passes.canonical_hashes),
        ("yrs_tree_walks", passes.yrs_tree_walks),
        ("document_validations", passes.document_validations),
        ("planner_simulations", passes.planner_simulations),
        (
            "ordinary_step_applications",
            passes.ordinary_step_applications,
        ),
    ]
}

fn assert_route(case: &TextblockEditCase, audit: &RunAudit, passes: &FullPassCounts) {
    let name = case.name;
    let document_wide = document_wide_passes(passes);
    match case.route {
        ExpectedRoute::Localized => {
            assert!(audit.insert.is_ok(), "{name}: {:?}", audit.insert);
            for (kind, count) in document_wide {
                assert_eq!(
                    count, 0,
                    "{name}: the localized insert ran {kind}: {passes:#?}"
                );
            }
        }
        ExpectedRoute::Generic => {
            assert!(audit.insert.is_ok(), "{name}: {:?}", audit.insert);
            assert!(
                passes.planner_simulations > 0,
                "{name}: a refused insert must take the generic planner: {passes:#?}"
            );
        }
        ExpectedRoute::CellEdgeNoOp => {
            assert_eq!(
                audit
                    .insert
                    .as_ref()
                    .ok()
                    .and_then(|outcome| outcome.get("type")),
                Some(&json!("notApplicable")),
                "{name}: a deletion at a cell edge is a successful no-op: {:?}",
                audit.insert
            );
            assert!(
                !audit.after_insert.can_undo,
                "{name}: a no-op must not create history"
            );
        }
        ExpectedRoute::NestedTableRefusal => {
            let error = audit
                .insert
                .as_ref()
                .expect_err("an insert into a nested table is refused");
            assert_eq!(error.code, "OPERATION_INVALID", "{name}: {error:?}");
        }
    }
}

#[test]
fn textblock_local_inserts_commit_exactly_like_the_generic_path() {
    for intent in INSERT_INTENTS {
        for case in textblock_edit_cases() {
            let (localized, localized_passes) = run_case(&case, true, intent);
            let (generic, _) = run_case(&case, false, intent);
            eprintln!(
                "{intent} {}: route {:?}, localized passes {localized_passes:?}",
                case.name, case.route
            );
            assert_route(&case, &localized, &localized_passes);
            assert_eq!(
                localized, generic,
                "{intent} {}: the localized and generic runs diverged",
                case.name
            );
        }
    }
}

fn textblock_range_cases() -> Vec<TextblockEditCase> {
    let case = |name, document, block_path: Vec<u32>, offset, selection_len, intent, route| {
        TextblockEditCase {
            name,
            document,
            block_path,
            offset,
            selection_len,
            intent,
            route,
            replacement_text: INSERTED_TEXT,
            editing_limits: EditingLimits::default(),
        }
    };
    let mut two_leaves = prose_and_table_document();
    two_leaves["content"][0]["content"] = json!([
        {"type": "text", "text": "ab", "marks": [{"type": "bold"}]},
        {"type": "text", "text": "cd"}
    ]);
    let unicode = json!({"type": "doc", "content": [{"type": "paragraph", "content": [
        {"type": "text", "text": "a😀", "marks": [{"type": "bold"}]},
        {"type": "text", "text": "λcd"}
    ]}]});
    let mut expanding = case(
        "growing non-BMP replacement",
        prose_and_table_document(),
        cell_paragraph(TEXT_CELL),
        CaretOffset::At(MIDDLE_OFFSET),
        1,
        "replaceSelectionText",
        ExpectedRoute::Localized,
    );
    expanding.replacement_text = "😀xy";
    vec![
        expanding,
        case(
            "delete non-BMP text across marked leaves",
            unicode.clone(),
            PROSE_PATH.to_vec(),
            CaretOffset::At(1),
            2,
            "deleteRange",
            ExpectedRoute::Localized,
        ),
        case(
            "replace non-BMP text across marked leaves",
            unicode,
            PROSE_PATH.to_vec(),
            CaretOffset::At(1),
            2,
            "replaceSelectionText",
            ExpectedRoute::Localized,
        ),
        case(
            "IME replaces two characters",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::At(MIDDLE_OFFSET),
            2,
            "replaceSelectionText",
            ExpectedRoute::Localized,
        ),
        case(
            "backspace within a leaf",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::At(MIDDLE_OFFSET),
            0,
            "deleteBackward",
            ExpectedRoute::Localized,
        ),
        case(
            "forward delete within a leaf",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::At(MIDDLE_OFFSET),
            0,
            "deleteForward",
            ExpectedRoute::Localized,
        ),
        case(
            "delete across adjacent differently marked leaves",
            two_leaves,
            PROSE_PATH.to_vec(),
            CaretOffset::At(1),
            2,
            "deleteRange",
            ExpectedRoute::Localized,
        ),
        case(
            "delete a cell range",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::At(MIDDLE_OFFSET),
            2,
            "deleteRange",
            ExpectedRoute::Localized,
        ),
        case(
            "backspace at a cell start",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::At(LEAF_START),
            0,
            "deleteBackward",
            ExpectedRoute::CellEdgeNoOp,
        ),
        case(
            "delete forward at a cell end",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::ContentEnd,
            0,
            "deleteForward",
            ExpectedRoute::CellEdgeNoOp,
        ),
        case(
            "delete text before an inline atom",
            multi_paragraph_cell_document(),
            MULTI_PARAGRAPH_ATOM_PARAGRAPH.to_vec(),
            CaretOffset::At(MIDDLE_OFFSET),
            2,
            "deleteRange",
            ExpectedRoute::Localized,
        ),
        case(
            "delete covering an inline atom",
            multi_paragraph_cell_document(),
            MULTI_PARAGRAPH_ATOM_PARAGRAPH.to_vec(),
            CaretOffset::FirstLeafEnd,
            1,
            "deleteRange",
            ExpectedRoute::Generic,
        ),
        case(
            "delete inside a nested table",
            multi_paragraph_cell_document(),
            NESTED_TABLE_CELL_PARAGRAPH.to_vec(),
            CaretOffset::At(MIDDLE_OFFSET),
            2,
            "deleteRange",
            ExpectedRoute::NestedTableRefusal,
        ),
        case(
            "same-length text replacement",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::At(MIDDLE_OFFSET),
            1,
            "replaceSelectionText",
            ExpectedRoute::Localized,
        ),
        case(
            "delete deepest text from the only paragraph",
            json!({"type": "doc", "content": [{"type": "paragraph", "content": [{"type": "text", "text": "a"}]}]}),
            PROSE_PATH.to_vec(),
            CaretOffset::At(LEAF_START),
            1,
            "deleteRange",
            ExpectedRoute::Localized,
        ),
        case(
            "delete all text leaves an empty cell",
            prose_and_table_document(),
            cell_paragraph(TEXT_CELL),
            CaretOffset::At(LEAF_START),
            u32::try_from(fixture_cell_text(0, 0).len()).unwrap(),
            "deleteRange",
            ExpectedRoute::Localized,
        ),
    ]
}

#[test]
fn textblock_local_ranges_commit_exactly_like_the_generic_path() {
    for case in textblock_range_cases() {
        let (localized, passes) = run_case(&case, true, case.intent);
        let (generic, _) = run_case(&case, false, case.intent);
        assert_eq!(
            localized, generic,
            "{}: local and generic range edits diverged",
            case.name
        );
        assert_route(&case, &localized, &passes);
    }
}

#[test]
fn textblock_local_replacement_preserves_aggregate_output_budget_rejections() {
    const OUTPUT_BUDGETS: [usize; 3] = [1024, 2048, 4096];
    const PROSE_SCALARS: usize = 512;
    let mut rejected = 0;
    let mut accepted = 0;
    for budget in OUTPUT_BUDGETS {
        let mut case = TextblockEditCase {
            name: "replacement at output budget",
            document: json!({"type": "doc", "content": [{"type": "paragraph", "content": [{"type": "text", "text": "a".repeat(PROSE_SCALARS)}]}]}),
            block_path: PROSE_PATH.to_vec(),
            offset: CaretOffset::At(MIDDLE_OFFSET),
            selection_len: 1,
            intent: "replaceSelectionText",
            replacement_text: "😀xy",
            editing_limits: EditingLimits::default(),
            route: ExpectedRoute::Localized,
        };
        case.editing_limits.max_derived_output_bytes = budget;
        let (local, _) = run_case(&case, true, case.intent);
        let (generic, _) = run_case(&case, false, case.intent);
        assert_eq!(
            local, generic,
            "replacement diverged at output budget {budget}"
        );
        if local.insert.is_ok() {
            accepted += 1;
        } else {
            rejected += 1;
        }
    }
    assert!(
        rejected > 0 && accepted > 0,
        "budgets must exercise rejection and acceptance: rejected {rejected}, accepted {accepted}"
    );
}

fn table_records(cache: &CachedRenderBlocks) -> Vec<TableRenderRecord> {
    let mut records = Vec::new();
    cache.visit_table_records(&mut records);
    records
        .into_iter()
        .map(|(_, table)| table.clone())
        .collect()
}

#[test]
fn localized_render_transitions_equal_a_fresh_full_render() {
    for case in textblock_edit_cases()
        .into_iter()
        .chain(textblock_range_cases())
    {
        let (mut session, request) = prepared_session(&case, true);
        let inserted = submit_insert(&mut session, &request);
        if case.route == ExpectedRoute::NestedTableRefusal {
            assert!(inserted.is_err(), "{}: {inserted:?}", case.name);
        } else {
            assert!(inserted.is_ok(), "{}: {inserted:?}", case.name);
        }
        assert_render_matches_fresh(&session, case.name);
        if inserted.is_ok() && session.engine.can_undo() {
            NativeTransactionBridge::new(&mut session)
                .undo(UNDO_REQUEST_ID)
                .unwrap();
            assert_render_matches_fresh(&session, &format!("{} undo", case.name));
            NativeTransactionBridge::new(&mut session)
                .redo(REDO_REQUEST_ID)
                .unwrap();
            assert_render_matches_fresh(&session, &format!("{} redo", case.name));
        }
    }
    use crate::tables::commands::{TableCommand, TableEdge};
    use crate::yrs_engine::{InitializationMode, TypedCommand, YrsDocumentEngine, YrsEngineConfig};
    const FIRST_REQUEST: u64 = 20;
    const REQUESTS_PER_COMMAND: u64 = 4;
    let mut session = session_with_document(&plain_table_document(TABLE_SIZE, TABLE_SIZE));
    let mut replica = YrsDocumentEngine::new(YrsEngineConfig {
        schema: session.engine.schema().clone(),
        fragment_name: "prosemirror".into(),
        initialization_mode: InitializationMode::AwaitRemote,
        resource_limits: ResourceLimits::default(),
        editing_limits: EditingLimits::default(),
        max_length: None,
        scope: None,
    })
    .unwrap();
    replica
        .apply_remote_update_v1(FIRST_REQUEST, &session.engine.encoded_state().unwrap())
        .unwrap();
    for (index, command) in [
        TableCommand::AddTableRow {
            side: TableEdge::Before,
        },
        TableCommand::AddTableColumn {
            side: TableEdge::Before,
        },
        TableCommand::DeleteTableRows,
        TableCommand::DeleteTableColumns,
    ]
    .into_iter()
    .enumerate()
    {
        let request = FIRST_REQUEST + REQUESTS_PER_COMMAND * (index as u64 + 1);
        let name = format!("structural {command:?}");
        assert!(
            session
                .engine
                .apply_command(request, TypedCommand::Table(command))
                .unwrap()
                .is_some(),
            "{name} applies"
        );
        assert_render_matches_fresh(&session, &name);
        session.engine.undo(request + 1).unwrap();
        assert_render_matches_fresh(&session, &format!("{name} undo"));
        session.engine.redo(request + 2).unwrap();
        assert_render_matches_fresh(&session, &format!("{name} redo"));
        replica
            .apply_remote_update_v1(request, &session.engine.encoded_state().unwrap())
            .unwrap();
        let cache = replica.cached_render_blocks().unwrap();
        let fresh = CachedRenderBlocks::build(
            replica.document().unwrap(),
            replica.schema(),
            &ResourceLimits::default(),
        )
        .unwrap();
        assert_eq!(
            cache.materialize(),
            fresh.materialize(),
            "{name} remote render"
        );
        assert_eq!(
            cache.table_projection_index, fresh.table_projection_index,
            "{name} remote projection"
        );
        assert_eq!(
            cache.table_attributes, fresh.table_attributes,
            "{name} remote attributes"
        );
        assert_eq!(
            session.engine.document_json(),
            replica.document_json(),
            "{name} remote document converges"
        );
    }
}

fn assert_render_matches_fresh(session: &EditorSession, name: &str) {
    let transitioned = session
        .engine
        .cached_render_blocks()
        .expect("the fixture is ready");
    let fresh = CachedRenderBlocks::build(
        session.engine.document().expect("the fixture is ready"),
        session.engine.schema(),
        &ResourceLimits::default(),
    )
    .expect("the committed document renders");
    eprintln!(
        "{}: {} blocks, {} table records, {} pooled attributes",
        name,
        fresh.materialize().len(),
        table_records(&fresh).len(),
        fresh.table_attributes.len()
    );
    assert_eq!(
        transitioned.materialize(),
        fresh.materialize(),
        "{}: render elements",
        name
    );
    assert_eq!(
        table_records(&transitioned),
        table_records(&fresh),
        "{}: table records",
        name
    );
    assert_eq!(
        transitioned.table_attributes, fresh.table_attributes,
        "{}: attribute pool",
        name
    );
    assert_eq!(
        transitioned.table_projection_index, fresh.table_projection_index,
        "{name}: table projection"
    );
}

#[test]
fn a_large_table_keystroke_limits_document_wide_work_to_the_fallback_hash() {
    assert_large_table_edit_is_validated_locally(INSERT_INTENTS[0]);
}

#[test]
fn repeated_native_table_insertion_uses_the_held_read_scope_without_snapshot_scans() {
    let mut session =
        session_with_document(&plain_table_document(LARGE_TABLE_ROWS, LARGE_TABLE_COLUMNS));
    let cell = keystroke_cell(LARGE_TABLE_ROWS, LARGE_TABLE_COLUMNS);
    let (row, column) = (cell / LARGE_TABLE_COLUMNS, cell % LARGE_TABLE_COLUMNS);
    let block_path = [0, row as u32, column as u32, CELL_PARAGRAPH_INDEX];
    let caret = caret_scalar(&session, &block_path, CaretOffset::At(MIDDLE_OFFSET));
    let first = insert_request(&mut session, caret);
    submit_insert(&mut session, &first).expect("first edit consumes the import seal");
    session
        .engine
        .active_state()
        .expect("the first edit is displayed");
    let next_caret = caret + u32::try_from(INSERTED_TEXT.chars().count()).unwrap();
    let mut second: Value =
        serde_json::from_str(&insert_request(&mut session, next_caret)).unwrap();
    second["requestId"] = json!((INSERT_REQUEST_ID + 1).to_string());
    reset_full_pass_counts_for_test();
    submit_insert(&mut session, &second.to_string()).expect("the next real keystroke applies");
    let passes = take_full_pass_counts_for_test();
    let original = fixture_cell_text(row, column);
    let middle = usize::try_from(MIDDLE_OFFSET).unwrap();
    assert_eq!(
        session.engine.document_json().unwrap()["content"][0]["content"][row]["content"][column]
            ["content"][0]["content"][0]["text"],
        format!(
            "{}{INSERTED_TEXT}{INSERTED_TEXT}{}",
            &original[..middle],
            &original[middle..]
        )
    );
    assert_eq!(
        passes.compilation_snapshot_scans, 0,
        "ordinary repeated typing must use the continuously held read scope: {passes:#?}"
    );
}

#[test]
fn a_native_delete_in_a_large_table_is_validated_locally() {
    assert_large_table_edit_is_validated_locally("deleteBackward");
}

fn assert_large_table_edit_is_validated_locally(intent: &str) {
    let mut session =
        session_with_document(&plain_table_document(LARGE_TABLE_ROWS, LARGE_TABLE_COLUMNS));
    let cell = keystroke_cell(LARGE_TABLE_ROWS, LARGE_TABLE_COLUMNS);
    let block_path = [
        0,
        u32::try_from(cell / LARGE_TABLE_COLUMNS).expect("rows fit u32"),
        u32::try_from(cell % LARGE_TABLE_COLUMNS).expect("columns fit u32"),
        CELL_PARAGRAPH_INDEX,
    ];
    let caret = caret_scalar(&session, &block_path, CaretOffset::At(MIDDLE_OFFSET));
    let point = crate::yrs_engine::RevisionedPosition {
        offset: caret,
        kind: crate::yrs_engine::EditorOffsetKind::Scalar,
        affinity: crate::yrs_engine::Affinity::After,
    };
    session
        .engine
        .apply_typed_transaction_with_result(crate::yrs_engine::TypedTransaction {
            request_id: INSERT_REQUEST_ID - 1,
            base_document_revision: session.engine.revision(),
            origin: crate::yrs_engine::TransactionOrigin::LocalApi,
            operations: Vec::new(),
            selection_intent: crate::yrs_engine::SelectionIntent::Set(
                crate::yrs_engine::SelectionInput::Text {
                    anchor: point,
                    head: point,
                },
            ),
            history_policy: crate::yrs_engine::HistoryPolicy::Skip,
        })
        .unwrap();
    session
        .engine
        .active_state()
        .expect("the displayed caret has current command availability");
    let request = insert_request(&mut session, caret);
    let mut request: Value = serde_json::from_str(&request).expect("request is JSON");
    request["intent"]["type"] = json!(intent);
    if intent != INSERT_INTENTS[0] {
        request["intent"].as_object_mut().unwrap().remove("text");
    }
    let request = request.to_string();

    take_localized_leaf_text_hashes_for_test();
    reset_full_pass_counts_for_test();
    submit_insert(&mut session, &request).expect("the keystroke applies");
    let passes = take_full_pass_counts_for_test();
    assert_eq!(
        take_localized_leaf_text_hashes_for_test(),
        1,
        "only the edited cell leaf is rehashed"
    );
    eprintln!("1000x20 native keystroke: {passes:#?}");

    let (row, column) = (cell / LARGE_TABLE_COLUMNS, cell % LARGE_TABLE_COLUMNS);
    let text = fixture_cell_text(row, column);
    let middle = usize::try_from(MIDDLE_OFFSET).expect("offsets fit usize");
    assert_eq!(
        session
            .engine
            .document_json()
            .expect("the fixture is ready")["content"][0]["content"][row]["content"][column]
            ["content"][0]["content"][0]["text"],
        if intent == INSERT_INTENTS[0] {
            format!("{}{INSERTED_TEXT}{}", &text[..middle], &text[middle..])
        } else {
            format!("{}{}", &text[..middle - 1], &text[middle..])
        },
        "the keystroke lands in the keystroke cell"
    );
    assert!(
        passes.canonical_identity_predicate_nodes_visited <= IDENTITY_PREDICATE_VISIT_CEILING,
        "canonical identity walked {} nodes",
        passes.canonical_identity_predicate_nodes_visited,
    );
    assert_eq!(
        (
            passes.canonical_projections,
            passes.canonical_serializations,
            passes.canonical_hashes
        ),
        (0, 1, 1),
        "an over-budget history snapshot streams one eager digest without projecting a JSON tree",
    );
    assert!(passes.position_map_clones <= 1, "{passes:#?}");
    assert!(passes.position_map_compactions <= 1, "{passes:#?}");
    assert_eq!(
        passes,
        FullPassCounts {
            canonical_mark_nodes_visited: if intent == INSERT_INTENTS[0] {
                INSERT_MARK_VALIDATION_NODES
            } else {
                DELETE_MARK_VALIDATION_NODES
            },
            canonical_serializations: 1,
            canonical_hashes: 1,
            canonical_identity_predicate_nodes_visited: passes
                .canonical_identity_predicate_nodes_visited,
            position_map_clones: passes.position_map_clones,
            position_map_compactions: passes.position_map_compactions,
            cell_content_keys: 1,
            cell_content_generations: 1,
            whole_state_encodings: FIRST_EDIT_AFTER_LOAD_REPLICA_ENCODINGS,
            ..FullPassCounts::default()
        }
    );
}

fn storage_reuse_audit() -> (
    FullPassCounts,
    Vec<TableRenderRecord>,
    Vec<TableRenderRecord>,
) {
    const ROWS: usize = 50;
    const COLUMNS: usize = 4;
    let mut session = session_with_document(&plain_table_document(ROWS, COLUMNS));
    let before = table_records(&session.engine.cached_render_blocks().unwrap());
    let target = keystroke_cell(ROWS, COLUMNS);
    let path = [0, (target / COLUMNS) as u32, (target % COLUMNS) as u32, 0];
    let caret = caret_scalar(&session, &path, CaretOffset::At(MIDDLE_OFFSET));
    let request = insert_request(&mut session, caret);
    reset_full_pass_counts_for_test();
    submit_insert(&mut session, &request).expect("the keystroke applies");
    let counts = take_full_pass_counts_for_test();
    let after = table_records(&session.engine.cached_render_blocks().unwrap());
    for (index, (old, new)) in before[0].cells.iter().zip(&after[0].cells).enumerate() {
        if index == target {
            assert_ne!(
                old.content_key, new.content_key,
                "edited cell gets new content"
            );
        } else {
            assert_eq!(
                old.content_key, new.content_key,
                "cell {index} retains content"
            );
        }
    }
    (counts, before, after)
}

#[test]
fn storage_identical_cells_reuse_their_render_entry_without_hashing() {
    let (counts, before, after) = storage_reuse_audit();
    assert_eq!(
        counts.cell_content_keys, 1,
        "one key for the edited cell: {counts:#?}"
    );
    assert_eq!(
        counts.attribute_serializations, 0,
        "no attributes changed: {counts:#?}"
    );
    for (index, (old, new)) in before[0].cells.iter().zip(&after[0].cells).enumerate() {
        if old.content_key == new.content_key {
            assert!(
                std::sync::Arc::ptr_eq(old, new),
                "cell {index} reuses its whole entry"
            );
        }
    }
}

#[test]
fn a_textblock_edit_carries_the_table_projection() {
    let case = textblock_edit_cases()
        .into_iter()
        .find(|case| case.name == "cell mid-leaf")
        .unwrap();
    let (mut session, request) = prepared_session(&case, true);
    let old = session.engine.document().unwrap().clone();
    let cache = session.engine.cached_render_blocks().unwrap();
    submit_insert(&mut session, &request).unwrap();
    let new = session.engine.document().unwrap();
    reset_full_pass_counts_for_test();
    let carried = cache
        .transition_localized_textblock(
            &old,
            new,
            session.engine.schema(),
            PROSE_TABLE_INDEX as usize,
            INSERTED_TEXT.chars().count() as i32,
            &ResourceLimits::default(),
        )
        .unwrap();
    let counts = take_full_pass_counts_for_test();
    assert_eq!(
        counts.table_projection_derivations, 0,
        "text does not change table geometry: {counts:#?}"
    );
    let fresh = CachedRenderBlocks::build(new, session.engine.schema(), &ResourceLimits::default())
        .unwrap();
    assert_eq!(
        carried.cache.table_projection_index,
        fresh.table_projection_index
    );
    assert_eq!(carried.cache.materialize(), fresh.materialize());
}

#[test]
fn the_first_keystroke_into_an_empty_cell_replaces_its_branch_entry() {
    let case = textblock_edit_cases()
        .into_iter()
        .find(|case| case.name == "first keystroke into an empty cell")
        .expect("empty cell case");
    assert_next_keystroke_stays_indexed(&case, true);
}

#[test]
fn range_edits_keep_the_next_keystroke_indexed() {
    for case in textblock_range_cases()
        .into_iter()
        .filter(|case| case.route == ExpectedRoute::Localized && case.block_path.len() > 1)
    {
        assert_next_keystroke_stays_indexed(&case, false);
    }
}

fn assert_next_keystroke_stays_indexed(case: &TextblockEditCase, creates_branch: bool) {
    let (mut session, request) = prepared_session(case, true);
    let block_index = (0..session.engine.position_map().unwrap().block_count())
        .find(|index| {
            session
                .engine
                .position_map()
                .unwrap()
                .block(*index)
                .unwrap()
                .node_path
                .as_slice()
                == case.block_path
        })
        .unwrap();
    let before = session
        .engine
        .block_branch_index_for_test()
        .unwrap()
        .block_branches(block_index)
        .unwrap()
        .texts
        .clone();
    for keystroke in 0..2 {
        let mut request: Value = serde_json::from_str(&request).unwrap();
        request["requestId"] = json!((INSERT_REQUEST_ID + keystroke).to_string());
        if keystroke != 0 {
            let ResolvedSelection::Text { head, .. } = session.engine.resolved_selection().unwrap()
            else {
                panic!("{} leaves a text caret", case.name);
            };
            let caret = head.scalar;
            request = serde_json::from_str(&insert_request(&mut session, caret)).unwrap();
            request["requestId"] = json!((INSERT_REQUEST_ID + keystroke).to_string());
        }
        crate::yrs_engine::reset_import_lookup_event_count_for_test();
        reset_full_pass_counts_for_test();
        submit_insert(&mut session, &request.to_string()).unwrap();
        let counts = take_full_pass_counts_for_test();
        let lookup_events = crate::yrs_engine::take_import_lookup_event_count_for_test();
        assert!(
            session.engine.mutation_lookup_matches_fresh_for_test(),
            "{} keystroke {keystroke}: retained lookup payload matches a fresh full build",
            case.name
        );
        const LOCAL_LOOKUP_EVENT_CEILING: usize = 8;
        assert!(
            lookup_events <= LOCAL_LOOKUP_EVENT_CEILING,
            "keystroke {keystroke}: full lookup hydration visited {lookup_events} nodes"
        );
        assert_eq!(
            counts.yrs_tree_walks, 0,
            "keystroke {keystroke}: {counts:#?}"
        );
        assert_eq!(
            counts.document_validations, 0,
            "keystroke {keystroke} remains local"
        );
        assert_eq!(
            counts.cell_content_keys, 1,
            "keystroke {keystroke} reuses other cells"
        );
        let after = session.engine.block_branch_index_for_test().unwrap();
        if keystroke != 0 || creates_branch {
            assert!(!after.block_branches(block_index).unwrap().texts.is_empty());
        }
        if keystroke == 0 && creates_branch {
            assert_ne!(
                before,
                after.block_branches(block_index).unwrap().texts,
                "new XmlText branch is indexed"
            );
        }
        assert_render_matches_fresh(&session, &format!("{} keystroke {keystroke}", case.name));
    }
}

fn node_free_paragraph_document() -> Value {
    json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [{ "type": "text", "text": NODE_FREE_TEXT }]
        }]
    })
}

fn with_trailing_paragraphs(mut document: Value) -> Value {
    let content = document["content"]
        .as_array_mut()
        .expect("the fixture document has content");
    content.extend((0..TRAILING_PARAGRAPHS).map(|_| {
        json!({
            "type": "paragraph",
            "content": [{ "type": "text", "text": TRAILING_PARAGRAPH_TEXT }]
        })
    }));
    document
}

fn inline_tag_session(document: &Value) -> EditorSession {
    let mut session = session_with_schema_and_document(inline_tag_schema(), document);
    session.attach_collaboration_runtime();
    session
}

fn without_edited_block_work(passes: FullPassCounts) -> FullPassCounts {
    FullPassCounts {
        canonical_mark_nodes_visited: 0,
        canonical_identity_predicate_nodes_visited: 0,
        ..passes
    }
}

fn edited_block_work_added_by_the_node(
    node_free: FullPassCounts,
    tagged: FullPassCounts,
) -> [Option<usize>; 2] {
    [
        tagged
            .canonical_mark_nodes_visited
            .checked_sub(node_free.canonical_mark_nodes_visited),
        tagged
            .canonical_identity_predicate_nodes_visited
            .checked_sub(node_free.canonical_identity_predicate_nodes_visited),
    ]
}

fn assert_inline_node_adds_no_document_wide_work(
    name: &str,
    edit_node_free: impl Fn(&mut EditorSession) -> FullPassCounts,
    edit_tagged: impl Fn(&mut EditorSession) -> FullPassCounts,
) -> EditorSession {
    let run = |document: Value, edit: &dyn Fn(&mut EditorSession) -> FullPassCounts| {
        let mut session = inline_tag_session(&document);
        take_localized_leaf_text_hashes_for_test();
        let passes = edit(&mut session);
        (session, passes, take_localized_leaf_text_hashes_for_test())
    };
    let (_, node_free, node_free_hashes) = run(node_free_paragraph_document(), &edit_node_free);
    let (_, long_node_free, long_node_free_hashes) = run(
        with_trailing_paragraphs(node_free_paragraph_document()),
        &edit_node_free,
    );
    let (tagged_session, tagged, tagged_hashes) = run(tag_doc_json(), &edit_tagged);
    let (_, long_tagged, long_tagged_hashes) =
        run(with_trailing_paragraphs(tag_doc_json()), &edit_tagged);
    eprintln!(
        "{name}\nnode-free {node_free:#?}\ntagged {tagged:#?}\nnode-free with {TRAILING_PARAGRAPHS} trailing paragraphs {long_node_free:#?}\ntagged with {TRAILING_PARAGRAPHS} trailing paragraphs {long_tagged:#?}"
    );
    assert_eq!(
        (long_node_free_hashes, long_tagged_hashes),
        (node_free_hashes, tagged_hashes),
        "{name}: the localized text index is carried, so rehashed leaves must not grow with the document"
    );
    assert_eq!(
        without_edited_block_work(tagged),
        without_edited_block_work(node_free),
        "{name}: document-wide work must equal the same edit in a node-free paragraph"
    );
    assert_eq!(
        without_edited_block_work(long_tagged),
        without_edited_block_work(long_node_free),
        "{name}: document-wide work in a long document must equal the same edit in a node-free paragraph"
    );
    let added = edited_block_work_added_by_the_node(node_free, tagged);
    assert!(
        added.iter().all(Option::is_some),
        "{name}: the node can only add work inside the edited paragraph: {added:?}"
    );
    assert_eq!(
        edited_block_work_added_by_the_node(long_node_free, long_tagged),
        added,
        "{name}: the work the node adds must not grow with the document"
    );
    tagged_session
}

fn type_at_doc_pos(session: &mut EditorSession, doc_pos: u32) -> FullPassCounts {
    let caret = session
        .engine
        .position_map()
        .expect("the fixture is ready")
        .doc_to_scalar(
            doc_pos,
            session.engine.document().expect("the fixture is ready"),
        );
    let mut request: Value =
        serde_json::from_str(&insert_request(session, caret)).expect("request is JSON");
    request["intent"]["text"] = json!(INLINE_NODE_TYPED_TEXT);
    reset_full_pass_counts_for_test();
    let outcome = submit_insert(session, &request.to_string());
    let passes = take_full_pass_counts_for_test();
    assert!(
        outcome.is_ok(),
        "typing at document position {doc_pos}: {outcome:?}"
    );
    for (kind, count) in document_wide_passes(&passes) {
        assert_eq!(
            count, 0,
            "typing at document position {doc_pos} left the localized insert and ran {kind}: {passes:#?}"
        );
    }
    passes
}

fn toggle_bold_over_doc_range(session: &mut EditorSession, from: u32, to: u32) -> FullPassCounts {
    let (passes, format_lowering) =
        toggle_mark_counting_format_lowering(session, BOLD_MARK, from, to);
    assert_eq!(
        format_lowering,
        (LOCALIZED_FORMAT_HITS_PER_TOGGLE, 0),
        "toggling bold over {from}..{to} must lower through the localized format path"
    );
    passes
}

fn toggle_mark_counting_format_lowering(
    session: &mut EditorSession,
    mark_type: &str,
    from: u32,
    to: u32,
) -> (FullPassCounts, (usize, usize)) {
    let document = session.engine.document().expect("the fixture is ready");
    let map = session.engine.position_map().expect("the fixture is ready");
    let point = |doc_pos| RevisionedPosition {
        offset: map.doc_to_scalar(doc_pos, document),
        kind: EditorOffsetKind::Scalar,
        affinity: Affinity::Before,
    };
    let selection = TypedTransaction {
        request_id: BOLD_RANGE_SELECTION_REQUEST_ID,
        base_document_revision: session.engine.revision(),
        origin: TransactionOrigin::LocalApi,
        operations: Vec::new(),
        selection_intent: SelectionIntent::Set(SelectionInput::Text {
            anchor: point(from),
            head: point(to),
        }),
        history_policy: HistoryPolicy::Skip,
    };
    session
        .engine
        .apply_typed_transaction(selection)
        .expect("the fixture selects the range");
    reset_full_pass_counts_for_test();
    reset_range_format_lowering_counts_for_test();
    let toggled = session.engine.apply_command(
        INSERT_REQUEST_ID,
        TypedCommand::ToggleMark {
            mark_type: mark_type.into(),
        },
    );
    let passes = take_full_pass_counts_for_test();
    let (_, _, localized_format_hits, eager_format_fallbacks) =
        take_range_format_lowering_counts_for_test();
    assert!(
        toggled.as_ref().is_ok_and(Option::is_some),
        "toggling {mark_type} over {from}..{to}: {toggled:?}"
    );
    (passes, (localized_format_hits, eager_format_fallbacks))
}

fn assert_derived_state_matches_a_fresh_build(session: &EditorSession, name: &str) {
    let document = session.engine.document().expect("the fixture is ready");
    let schema = session.engine.schema();
    let carried = session.engine.position_map().expect("the fixture is ready");
    let fresh = crate::position::PositionMap::build(document, schema);
    assert_eq!(
        (carried.block_count(), carried.total_scalars()),
        (fresh.block_count(), fresh.total_scalars()),
        "{name}: position map shape"
    );
    for position in 0..=document.content_size() {
        assert_eq!(
            carried.doc_to_scalar(position, document),
            fresh.doc_to_scalar(position, document),
            "{name}: document position {position}"
        );
    }
    let rendered = session
        .engine
        .cached_render_blocks()
        .expect("the fixture is ready")
        .rendered_text(schema);
    assert_eq!(
        u32::try_from(rendered.chars().count()).expect("rendered text fits u32"),
        carried.total_scalars(),
        "{name}: rendered text and position map scalar parity"
    );
    assert!(
        session.engine.mutation_lookup_matches_fresh_for_test(),
        "{name}: retained lookup payload matches a fresh full build"
    );
    assert!(
        session
            .engine
            .localized_text_index_matches_rebuild_for_test(),
        "{name}: carried localized text index matches a rebuild"
    );
    assert_render_matches_fresh(session, name);
}

fn stored_document_json(session: &EditorSession) -> Option<Value> {
    let mut replica = YrsDocumentEngine::new(YrsEngineConfig {
        schema: session.engine.schema().clone(),
        fragment_name: FRAGMENT_NAME.into(),
        initialization_mode: InitializationMode::AwaitRemote,
        resource_limits: ResourceLimits::default(),
        editing_limits: EditingLimits::default(),
        max_length: None,
        scope: None,
    })
    .expect("the replica initializes");
    replica
        .apply_remote_update_v1(
            REPLICA_REQUEST_ID,
            &session.engine.encoded_state().expect("the fixture encodes"),
        )
        .expect("the replica applies the stored state");
    replica.document_json()
}

fn assert_storage_matches_the_derived_document(session: &EditorSession, name: &str) {
    let rebuilt = inline_tag_session(
        &session
            .engine
            .document_json()
            .expect("the fixture is ready"),
    );
    assert_eq!(
        stored_document_json(session),
        stored_document_json(&rebuilt),
        "{name}: the stored document equals one rebuilt from the exported document"
    );
}

#[test]
fn typing_beside_an_inline_node_stays_on_the_localized_path() {
    let _clients = super::deterministic_clients::DeterministicClients::new();
    let tagged = assert_inline_node_adds_no_document_wide_work(
        "typing beside an inline node",
        |session| type_at_doc_pos(session, NODE_FREE_CONTENT_END),
        |session| type_at_doc_pos(session, TAG_DOC_CONTENT_END),
    );
    assert_eq!(
        tagged.engine.document_json().expect("the fixture is ready")["content"][0]["content"][2],
        json!({ "type": "text", "text": format!("cd{INLINE_NODE_TYPED_TEXT}") })
    );
    assert_derived_state_matches_a_fresh_build(&tagged, "typing beside an inline node");
    assert_storage_matches_the_derived_document(&tagged, "typing beside an inline node");
}

#[test]
fn typing_against_either_side_of_an_inline_node_stays_on_the_localized_path() {
    let _clients = super::deterministic_clients::DeterministicClients::new();
    for (name, node_free_position, tagged_position, expected_runs) in [
        (
            "typing directly before an inline node",
            NODE_FREE_AB_END,
            TAG_DOC_NODE_POSITION,
            [format!("ab{INLINE_NODE_TYPED_TEXT}"), "cd".to_owned()],
        ),
        (
            "typing directly after an inline node",
            NODE_FREE_CD_START,
            TAG_DOC_AFTER_NODE_POSITION,
            ["ab".to_owned(), format!("{INLINE_NODE_TYPED_TEXT}cd")],
        ),
    ] {
        let tagged = assert_inline_node_adds_no_document_wide_work(
            name,
            |session| type_at_doc_pos(session, node_free_position),
            |session| type_at_doc_pos(session, tagged_position),
        );
        let document = tagged.engine.document_json().expect("the fixture is ready");
        let runs = &document["content"][0]["content"];
        assert_eq!(
            [
                &runs[0]["text"],
                &runs[1]["content"][0]["text"],
                &runs[2]["text"]
            ],
            [
                &json!(expected_runs[0]),
                &json!("xy"),
                &json!(expected_runs[1])
            ],
            "{name}: {document}"
        );
        assert_derived_state_matches_a_fresh_build(&tagged, name);
        assert_storage_matches_the_derived_document(&tagged, name);
    }
}

#[test]
fn typing_before_an_inline_node_shifts_its_render_position() {
    let _clients = super::deterministic_clients::DeterministicClients::new();
    let session = assert_inline_node_adds_no_document_wide_work(
        "typing before an inline node",
        |session| type_at_doc_pos(session, PARAGRAPH_CONTENT_START),
        |session| type_at_doc_pos(session, PARAGRAPH_CONTENT_START),
    );
    let cache = session
        .engine
        .cached_render_blocks()
        .expect("the fixture is ready");
    let node_positions: Vec<u32> = cache
        .materialize()
        .iter()
        .flatten()
        .filter_map(|element| match element {
            RenderElement::InlineNodeStart { doc_pos, .. } => Some(*doc_pos),
            _ => None,
        })
        .collect();
    assert_eq!(node_positions, [TAG_DOC_TYPED_NODE_POSITION]);
    assert_eq!(
        cache.rendered_text(session.engine.schema()),
        format!("{INLINE_NODE_TYPED_TEXT}ab{INLINE_NODE_START_EDGE}xy{INLINE_NODE_END_EDGE}cd")
    );
    assert_derived_state_matches_a_fresh_build(&session, "typing before an inline node");
    assert_storage_matches_the_derived_document(&session, "typing before an inline node");
}

#[test]
fn toggling_bold_across_an_inline_node_uses_the_localized_format_path() {
    let _clients = super::deterministic_clients::DeterministicClients::new();
    let tagged = assert_inline_node_adds_no_document_wide_work(
        "toggling bold across an inline node",
        |session| {
            toggle_bold_over_doc_range(session, PARAGRAPH_CONTENT_START, NODE_FREE_CONTENT_END)
        },
        |session| toggle_bold_over_doc_range(session, PARAGRAPH_CONTENT_START, TAG_DOC_CONTENT_END),
    );
    assert_derived_state_matches_a_fresh_build(&tagged, "toggling bold across an inline node");
    assert_storage_matches_the_derived_document(&tagged, "toggling bold across an inline node");
}

#[test]
fn toggling_marks_across_paragraphs_skips_inline_node_text_in_the_model_and_in_storage() {
    let _clients = super::deterministic_clients::DeterministicClients::new();
    let bold = json!([{ "type": BOLD_MARK }]);
    let mut document = tag_doc_json();
    for pointer in TAG_DOC_TEXT_POINTERS {
        document
            .pointer_mut(pointer)
            .expect("the fixture holds the text")["marks"] = bold.clone();
    }
    document["content"]
        .as_array_mut()
        .expect("the fixture document has content")
        .push(json!({
            "type": "paragraph",
            "content": [{ "type": "text", "text": TRAILING_PARAGRAPH_TEXT, "marks": bold }]
        }));
    let node = document
        .pointer(TAG_DOC_NODE_POINTER)
        .expect("the fixture holds the node")
        .clone();
    let mut session = inline_tag_session(&document);
    let selection_end = TAG_DOC_CONTENT_END
        + PARAGRAPH_BOUNDARY_TOKENS
        + u32::try_from(TRAILING_PARAGRAPH_TEXT.chars().count()).expect("the text fits u32");
    for (mark_type, outside_text) in [
        (BOLD_MARK, json!({ "type": "text" })),
        (
            ITALIC_MARK,
            json!({ "type": "text", "marks": [{ "type": ITALIC_MARK }] }),
        ),
    ] {
        let name = format!("toggling {mark_type} across paragraphs");
        let text = |value: &str| {
            let mut text = outside_text.clone();
            text["text"] = json!(value);
            text
        };
        let (_, (localized_format_hits, _)) = toggle_mark_counting_format_lowering(
            &mut session,
            mark_type,
            PARAGRAPH_CONTENT_START,
            selection_end,
        );
        assert_eq!(
            localized_format_hits, 0,
            "{name}: a toggle across paragraphs lowers through the generic format path"
        );
        let exported = session
            .engine
            .document_json()
            .expect("the fixture is ready");
        assert_eq!(
            exported["content"],
            json!([
                { "type": "paragraph", "content": [text("ab"), node, text("cd")] },
                { "type": "paragraph", "content": [text(TRAILING_PARAGRAPH_TEXT)] },
            ]),
            "{name}: {exported}"
        );
        assert_derived_state_matches_a_fresh_build(&session, &name);
        assert_storage_matches_the_derived_document(&session, &name);
    }
}

fn voids_without_inline_nodes_document() -> Value {
    json!({
        "type": "doc",
        "content": [{
            "type": "paragraph",
            "content": [
                { "type": "text", "text": "ab" },
                { "type": MENTION_NODE, "attrs": { "label": MENTION_LABEL } },
                { "type": HARD_BREAK_NODE },
                { "type": "text", "text": "cd" }
            ]
        }]
    })
}

fn first_paragraph_content_end(session: &EditorSession) -> u32 {
    let paragraph = session
        .engine
        .document()
        .expect("the fixture is ready")
        .root()
        .content()
        .and_then(|content| content.child(0))
        .expect("the fixture starts with a paragraph");
    PARAGRAPH_CONTENT_START + paragraph.content_size()
}

#[test]
fn typing_beside_voids_in_a_paragraph_without_inline_nodes_looks_up_no_inline_node() {
    let _clients = super::deterministic_clients::DeterministicClients::new();
    let mut node_free = inline_tag_session(&voids_without_inline_nodes_document());
    let content_end = first_paragraph_content_end(&node_free);
    take_localized_inline_content_node_lookups_for_test();
    type_at_doc_pos(&mut node_free, content_end);
    assert_eq!(
        take_localized_inline_content_node_lookups_for_test(),
        0,
        "typing in a paragraph holding only text and voids must keep the node-free walk"
    );
    assert_eq!(
        node_free
            .engine
            .document_json()
            .expect("the fixture is ready")["content"][0]["content"][3],
        json!({ "type": "text", "text": format!("cd{INLINE_NODE_TYPED_TEXT}") })
    );

    let mut tagged = inline_tag_session(&tag_doc_json());
    take_localized_inline_content_node_lookups_for_test();
    type_at_doc_pos(&mut tagged, TAG_DOC_CONTENT_END);
    assert!(
        take_localized_inline_content_node_lookups_for_test() > 0,
        "typing in a paragraph holding an inline node walks its children by node"
    );
}
