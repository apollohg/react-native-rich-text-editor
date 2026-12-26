//! Input rules run on filtered, committed native text before the Yrs write.
#[path = "input_rules/block.rs"]
mod block;
#[path = "input_rules/config.rs"]
mod config;

use config::Rule;
pub(crate) use config::{InputRules, InputRulesConfig};

use crate::command_planner::{
    canonical_marks, insertion_marks, MarkCommandPlan, SemanticCommandHistory, SemanticCommandPlan,
    SemanticOperation,
};
use crate::model::{Document, Fragment, Mark, Node};
use crate::schema::Schema;
use crate::selection::Selection;
use crate::transform::steps::merge_adjacent_text_nodes;
use crate::yrs_engine::{scalar_offset_to_byte, ResolvedSelection, YrsDocumentEngine};
use std::sync::Arc;

const MAX_MATCH_SCALARS: usize = 512;

pub(crate) struct InputRuleMatch {
    pub edit: Arc<MarkCommandPlan>,
    pub inverse: Arc<MarkCommandPlan>,
}

pub(crate) struct InputRuleUndo {
    pub owner_id: u64,
    revision: u64,
    state_revision: u64,
    caret: u32,
    pub inverse: Arc<MarkCommandPlan>,
}

impl InputRuleUndo {
    pub fn new(
        owner_id: u64,
        engine: &YrsDocumentEngine,
        inverse: Arc<MarkCommandPlan>,
    ) -> Option<Self> {
        let ResolvedSelection::Text { anchor, head } = engine.resolved_selection()? else {
            return None;
        };
        (anchor == head).then_some(Self {
            owner_id,
            revision: engine.revision(),
            state_revision: engine.state_revision(),
            caret: head.scalar,
            inverse,
        })
    }

    pub fn applies(
        &self,
        owner_id: u64,
        engine: &YrsDocumentEngine,
        anchor: u32,
        head: u32,
    ) -> bool {
        self.owner_id == owner_id
            && anchor == head
            && self.caret == head
            && self.revision == engine.revision()
            && self.state_revision == engine.state_revision()
    }

    pub fn retain_after_selection_echo(&mut self, engine: &YrsDocumentEngine) {
        self.state_revision = engine.state_revision();
    }
}

fn edit(
    operations: Vec<SemanticOperation>,
    caret: u32,
    stored_marks_after: Option<Vec<Mark>>,
) -> Arc<MarkCommandPlan> {
    Arc::new(MarkCommandPlan {
        semantic: SemanticCommandPlan {
            operations,
            selection_after: Some(Selection::cursor(caret)),
            history: SemanticCommandHistory::InputBoundary,
        },
        stored_marks_after,
    })
}

struct Input<'a> {
    document: &'a Document,
    schema: &'a Schema,
    block: &'a Node,
    block_start: u32,
    from: u32,
    to: u32,
    marks: Vec<Mark>,
    // Byte offsets in the match window. Document positions are Unicode scalars.
    runs: Vec<(usize, &'a [Mark])>,
    window: String,
    incoming: usize,
}

impl InputRules {
    pub fn might_match(&self, text: &str) -> bool {
        !self.0.is_empty()
            && text
                .chars()
                .next_back()
                .is_some_and(|last| self.0.iter().any(|rule| rule.may_end_with(last)))
            && text.chars().take(MAX_MATCH_SCALARS + 1).count() <= MAX_MATCH_SCALARS
            && !text.contains(['\n', '\r'])
    }

    pub fn plan(
        &self,
        engine: &YrsDocumentEngine,
        selection: &ResolvedSelection,
        stored: Option<&[Mark]>,
        text: &str,
        collaborative: bool,
    ) -> Option<InputRuleMatch> {
        let document = engine.document()?;
        let schema = engine.schema();
        let map = engine.position_map()?;
        let ResolvedSelection::Text { anchor, head } = selection else {
            return None;
        };
        let from = anchor.document.min(head.document);
        let to = anchor.document.max(head.document);
        let index = map.find_block_for_doc_pos(from)?;
        let block_start = map.effective_doc_start(index);
        let block = document.node_at(map.block_path(index)?)?;
        if !schema.is_text_block(block.node_type())
            || from < block_start
            || to > map.effective_doc_end(index)
            || Some(block.node_type()) == crate::command_planner::code_block_node_name(schema)
        {
            return None;
        }
        let last = text.chars().next_back()?;
        let preceding = (from - block_start) as usize;
        let budget = MAX_MATCH_SCALARS.checked_sub(text.chars().count())?;
        let block_eligible = preceding <= budget
            && Some(block.node_type()) == crate::editor_state::paragraph_node_name(schema);
        if !block_eligible
            && !self
                .0
                .iter()
                .any(|rule| matches!(rule, Rule::Inline { .. }) && rule.may_end_with(last))
        {
            return None;
        }
        let code = schema.mark_by_html_tag("code");
        let contains_code = |marks: &[Mark]| {
            code.is_some_and(|spec| marks.iter().any(|mark| mark.mark_type() == spec.name))
        };
        let marks = insertion_marks(document, schema, from, stored, to);
        if contains_code(&marks) {
            return None;
        }

        let first = from.saturating_sub(budget as u32);
        let mut window = String::new();
        let mut runs = Vec::new();
        let mut start = block_start;
        for node in block.content()?.iter() {
            if start >= to {
                break;
            }
            let end = start + node.node_size();
            if end > first {
                if !node.is_text() || contains_code(node.marks()) {
                    if end > from {
                        return None;
                    }
                    window.clear();
                    runs.clear();
                } else if start < from && first < from {
                    let value = node.text_str()?;
                    let through = if end <= from {
                        value.len()
                    } else {
                        scalar_offset_to_byte(value, from - start)?
                    };
                    let take = from.min(end) - first.max(start);
                    let left = value[..through]
                        .char_indices()
                        .rev()
                        .nth(take as usize - 1)?
                        .0;
                    runs.push((window.len(), node.marks()));
                    window.push_str(&value[left..through]);
                }
            }
            start = end;
        }
        let incoming = window.len();
        window.push_str(text);
        let input = Input {
            document,
            schema,
            block,
            block_start,
            from,
            to,
            marks,
            runs,
            window,
            incoming,
        };
        self.0
            .iter()
            .filter(|rule| rule.may_end_with(last))
            .find_map(|rule| match rule {
                Rule::Block(rule)
                    if block_eligible && input.window[..incoming].chars().count() == preceding =>
                {
                    input.block_rule(rule.target(&input.window)?)
                }
                Rule::Block(_) => None,
                Rule::Inline {
                    open,
                    close,
                    mark_type,
                } => input.inline_rule(open, close, mark_type, collaborative),
            })
    }
}

fn escaped(text: &str, offset: usize) -> bool {
    text[..offset]
        .bytes()
        .rev()
        .take_while(|byte| *byte == b'\\')
        .count()
        % 2
        == 1
}

impl Input<'_> {
    fn literal(&self, begin: usize) -> Vec<Node> {
        let mut nodes = Vec::new();
        for (index, (start, marks)) in self.runs.iter().enumerate() {
            let end = self
                .runs
                .get(index + 1)
                .map_or(self.incoming, |(end, _)| *end);
            if end > begin {
                nodes.push(Node::text(
                    self.window[begin.max(*start)..end].to_owned(),
                    marks.to_vec(),
                ));
            }
        }
        nodes.push(Node::text(
            self.window[begin.max(self.incoming)..].to_owned(),
            self.marks.clone(),
        ));
        nodes
    }

    fn inline_rule(
        &self,
        open: &str,
        close: &str,
        mark_type: &str,
        collaborative: bool,
    ) -> Option<InputRuleMatch> {
        let before_close = self.window.strip_suffix(close)?;
        let begin = before_close.rfind(open)?;
        let inner = begin + open.len();
        let end = before_close.len();
        let body = &self.window[inner..end];
        if body.trim().is_empty()
            || body.contains(close)
            || body.contains(['\r', '\n'])
            || escaped(&self.window, begin)
            || escaped(&self.window, end)
        {
            return None;
        }
        let spec = self.schema.mark(mark_type)?;
        let block = self.schema.node(self.block.node_type())?;
        let allowed = |marks: &[Mark]| {
            self.schema
                .allows_mark_at(block, spec, marks.iter().map(Mark::mark_type))
        };
        if !allowed(&self.marks) {
            return None;
        }
        let mut uniform = true;
        for (index, (start, marks)) in self.runs.iter().enumerate() {
            let through = self
                .runs
                .get(index + 1)
                .map_or(self.incoming, |(end, _)| *end);
            if *start < end && through > inner {
                if !allowed(marks) {
                    return None;
                }
                uniform &= *marks == self.marks;
            }
        }
        let mark = Mark::new(mark_type.to_owned(), Default::default());
        let mut marked = self.marks.clone();
        if !marked.iter().any(|m| m.mark_type() == mark_type) {
            marked.push(mark.clone());
            marked = canonical_marks(&marked, self.schema);
        }
        crate::transform::validate_input_mark_set(&marked, self.schema).ok()?;
        let position = |byte: usize| {
            if byte >= self.incoming {
                self.from + self.window[self.incoming..byte].chars().count() as u32
            } else {
                self.from - self.window[byte..self.incoming].chars().count() as u32
            }
        };
        let start = position(begin);
        let caret = start + body.chars().count() as u32;
        let mut operations = Vec::new();
        // Only replace existing text when both Yrs identities and mixed marks are irrelevant.
        let replace = uniform && !collaborative && inner < self.incoming;
        let (stored_start, stored_end) = if replace {
            (start, start)
        } else {
            (
                position(inner.min(self.incoming)),
                position(end.min(self.incoming)),
            )
        };
        if stored_start < stored_end {
            operations.push(SemanticOperation::AddMark {
                from: stored_start,
                to: stored_end,
                mark,
            });
        }
        if stored_end < self.to {
            operations.push(SemanticOperation::DeleteRange {
                from: stored_end,
                to: self.to,
            });
        }
        if start < stored_start {
            operations.push(SemanticOperation::DeleteRange {
                from: start,
                to: stored_start,
            });
        }
        if begin > self.incoming {
            operations.push(SemanticOperation::InsertText {
                pos: self.from,
                text: self.window[self.incoming..begin].to_owned(),
                marks: self.marks.clone(),
            });
        }
        let insert_from = if replace {
            inner
        } else {
            self.incoming.max(inner)
        };
        if insert_from < end {
            operations.push(SemanticOperation::InsertText {
                pos: start + (stored_end - stored_start),
                text: self.window[insert_from..end].to_owned(),
                marks: marked,
            });
        }
        let literal = Fragment::from(merge_adjacent_text_nodes(self.literal(begin)));
        let literal_caret = start + literal.size();
        Some(InputRuleMatch {
            edit: edit(operations, caret, Some(self.marks.clone())),
            inverse: edit(
                vec![SemanticOperation::ReplaceRange {
                    from: start,
                    to: caret,
                    content: literal,
                }],
                literal_caret,
                Some(self.marks.clone()),
            ),
        })
    }
}
