use super::config::{BlockTarget, START};
use super::{edit, Input, InputRuleMatch};
use crate::command_planner::{
    apply_operations, compatible_declared_attrs, plan_toggle_heading, SemanticOperation,
    WRAPPING_LIST_AND_ITEM_OPENING_TOKENS,
};
use crate::editor_state::{parent_accepts_replacement, selected_text_block_range};
use crate::model::{Fragment, Node};
use crate::schema::{Schema, TASK_CHECKED_ATTR};
use crate::selection::Selection;
use std::collections::HashMap;

impl Input<'_> {
    pub(super) fn block_rule(&self, target: BlockTarget<'_>) -> Option<InputRuleMatch> {
        let selection = Selection::cursor(self.block_start);
        let range = selected_text_block_range(self.document, self.schema, &selection)?;
        let trimmed = if self.to == self.block_start {
            self.document.clone()
        } else {
            apply_operations(
                self.document,
                self.schema,
                &[SemanticOperation::DeleteRange {
                    from: self.block_start,
                    to: self.to,
                }],
            )
            .ok()?
        };
        let mut from = range.replace_from;
        let mut restore = Vec::new();
        let (content, caret) = match target {
            BlockTarget::Heading(level) => {
                let replacement = plan_toggle_heading(&trimmed, self.schema, &selection, level)?;
                (replacement.content, self.block_start)
            }
            BlockTarget::List {
                list_type,
                item_type,
                start,
                checked,
            } => {
                let index = range.first_child_index;
                let parent = trimmed.node_at(&range.parent_path)?;
                let paragraph = parent.child(index)?;
                let item_attrs = attributes(
                    self.schema,
                    item_type,
                    TASK_CHECKED_ATTR,
                    checked.map(Into::into),
                )?;
                let list_attrs = attributes(self.schema, list_type, START, start.map(Into::into))?;
                let item = element(self.schema, item_type, item_attrs, vec![paragraph.clone()])?;
                let mut items = Vec::new();
                let previous = index
                    .checked_sub(1)
                    .and_then(|i| parent.child(i))
                    .filter(|node| {
                        node.node_type() == list_type
                            && compatible_list(node, &list_attrs, self.schema)
                    })
                    .filter(|_| {
                        parent_accepts_replacement(
                            self.document,
                            self.schema,
                            &range.parent_path,
                            index,
                            1,
                            &[],
                        )
                    });
                let (attrs, caret) = if let Some(previous) = previous {
                    from = from.checked_sub(previous.node_size())?;
                    restore.push(previous.clone());
                    items.extend(previous.content()?.iter().cloned());
                    (previous.attrs().clone(), self.block_start)
                } else {
                    if !parent_accepts_replacement(
                        self.document,
                        self.schema,
                        &range.parent_path,
                        index,
                        1,
                        &[list_type],
                    ) {
                        return None;
                    }
                    (
                        list_attrs,
                        self.block_start + WRAPPING_LIST_AND_ITEM_OPENING_TOKENS,
                    )
                };
                items.push(item);
                let list = element(self.schema, list_type, attrs, items)?;
                (Fragment::from(vec![list]), caret)
            }
        };
        let after = from + content.size();
        // Retain immutable handles to the affected siblings, never a document snapshot.
        restore.push(self.block.clone());
        let mut inverse = vec![SemanticOperation::ReplaceRange {
            from,
            to: after,
            content: Fragment::from(restore),
        }];
        if self.from < self.to {
            inverse.push(SemanticOperation::DeleteRange {
                from: self.from,
                to: self.to,
            });
        }
        let text = &self.window[self.incoming..];
        inverse.push(SemanticOperation::InsertText {
            pos: self.from,
            text: text.to_owned(),
            marks: self.marks.clone(),
        });
        Some(InputRuleMatch {
            edit: edit(
                vec![SemanticOperation::ReplaceRange {
                    from,
                    to: range.replace_to,
                    content,
                }],
                caret,
                None,
            ),
            inverse: edit(
                inverse,
                self.from + text.chars().count() as u32,
                Some(self.marks.clone()),
            ),
        })
    }
}

pub(super) fn attributes(
    schema: &Schema,
    name: &str,
    key: &str,
    value: Option<serde_json::Value>,
) -> Option<HashMap<String, serde_json::Value>> {
    let mut attrs = HashMap::new();
    if let Some(value) = value {
        schema
            .node(name)?
            .attrs
            .get(key)?
            .validate_value(&value)
            .ok()?;
        attrs.insert(key.into(), value);
    }
    compatible_declared_attrs(schema, name, &attrs)
}

fn element(
    schema: &Schema,
    name: &str,
    attrs: HashMap<String, serde_json::Value>,
    children: Vec<Node>,
) -> Option<Node> {
    let types = children.iter().map(Node::node_type).collect::<Vec<_>>();
    schema
        .node(name)?
        .content
        .matches(&types, |child, symbol| {
            schema.node_matches_symbol(child, symbol)
        })
        .then(|| Node::element(name.into(), attrs, Fragment::from(children)))
}

fn compatible_list(
    previous: &Node,
    attrs: &HashMap<String, serde_json::Value>,
    schema: &Schema,
) -> bool {
    let ordered = schema.is_ordered_list(previous.node_type());
    if ordered {
        let next = crate::render::ordered_list_start(previous)
            .ok()
            .and_then(|start| start.checked_add(previous.child_count() as u32));
        let requested = attrs
            .get(START)
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(crate::render::DEFAULT_ORDERED_LIST_START.into());
        if next.map(u64::from) != Some(requested) {
            return false;
        }
    }
    let compatible = |(key, value): (&String, &serde_json::Value)| {
        (ordered && key == START) || attrs.get(key) == Some(value)
    };
    previous.attrs().iter().all(compatible)
        && attrs
            .keys()
            .all(|key| (ordered && key == START) || previous.attrs().contains_key(key))
}
