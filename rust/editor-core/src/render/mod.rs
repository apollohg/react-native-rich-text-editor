pub mod generate;
pub mod incremental;
pub(crate) mod output_bytes;

use crate::model::{integral_unsigned, Document, Node};
use crate::schema::{NodeRole, Schema};

use generate::GenerateError;

pub const DEFAULT_ORDERED_LIST_START: u32 = 1;

pub(crate) const INLINE_NODE_START_EDGE: &str = "\u{FFFC}\u{2068}\u{2060}";
pub(crate) const INLINE_NODE_END_EDGE: &str = "\u{2060}\u{2069}\u{FFFC}";
const HARD_BREAK_SCALAR_LEN: u32 = 1;
pub(crate) const INLINE_NODE_TOKEN_SIZE: u32 = 1;

pub(crate) fn ordered_list_start(node: &Node) -> Result<u32, GenerateError> {
    match node.attrs().get("start") {
        None | Some(serde_json::Value::Null) => Ok(DEFAULT_ORDERED_LIST_START),
        Some(value) => {
            let start =
                integral_unsigned(value).ok_or(GenerateError::OrderedListStartOutOfRange)?;
            u32::try_from(start).map_err(|_| GenerateError::OrderedListStartOutOfRange)
        }
    }
}

/// Context for list items, providing numbering and position metadata.
#[derive(Debug, Clone, PartialEq)]
pub struct ListContext {
    pub ordered: bool,
    pub index: u32,
    pub total: u32,
    pub start: u32,
    pub is_first: bool,
    pub is_last: bool,
    pub kind: Option<String>,
    pub checked: Option<bool>,
}

/// A renderable inline mark for native text builders.
#[derive(Debug)]
pub struct RenderMark {
    pub mark_type: String,
    pub attrs: std::collections::HashMap<String, serde_json::Value>,
}

impl Clone for RenderMark {
    fn clone(&self) -> Self {
        Self {
            mark_type: self.mark_type.clone(),
            attrs: crate::boundary::clone_json_object_stack_safe(&self.attrs),
        }
    }
}

impl PartialEq for RenderMark {
    fn eq(&self, other: &Self) -> bool {
        self.mark_type == other.mark_type
            && crate::boundary::json_objects_equal_stack_safe(&self.attrs, &other.attrs)
    }
}

impl Eq for RenderMark {}

impl Drop for RenderMark {
    fn drop(&mut self) {
        crate::boundary::drop_json_object_values_stack_safe(&mut self.attrs);
    }
}

/// A flat render element that native platform views consume to build
/// attributed strings (NSAttributedString / SpannableStringBuilder).
#[derive(Debug, PartialEq)]
pub enum RenderElement {
    Table {
        table: crate::tables::render::TableRenderRecord,
        doc_offset: u32,
    },
    /// A run of text with applied mark names.
    TextRun {
        text: String,
        marks: Vec<RenderMark>,
    },
    /// An inline void node (e.g. hardBreak).
    VoidInline {
        node_type: String,
        doc_pos: u32,
        attrs: Box<std::collections::HashMap<String, serde_json::Value>>,
    },
    /// A block-level void node (e.g. horizontalRule).
    VoidBlock {
        node_type: String,
        doc_pos: u32,
        attrs: Box<std::collections::HashMap<String, serde_json::Value>>,
    },
    /// An opaque inline atom (unrecognised inline void).
    OpaqueInlineAtom {
        node_type: String,
        label: Box<str>,
        doc_pos: u32,
        attrs: Box<std::collections::HashMap<String, serde_json::Value>>,
        mention_theme: Option<Box<std::collections::HashMap<String, serde_json::Value>>>,
    },
    /// An opaque block atom (unrecognised block void).
    OpaqueBlockAtom {
        node_type: String,
        label: Box<str>,
        doc_pos: u32,
        attrs: Box<std::collections::HashMap<String, serde_json::Value>>,
    },
    /// Start of a block-level container (paragraph, listItem, etc.).
    BlockStart {
        text_align: Option<crate::alignment::TextAlign>,
        node_type: String,
        language: Option<String>,
        depth: u16,
        list_context: Option<Box<ListContext>>,
        is_container: bool,
    },
    /// End of a block-level container.
    BlockEnd,
    InlineNodeStart {
        node_type: String,
        doc_pos: u32,
        attrs: Box<std::collections::HashMap<String, serde_json::Value>>,
    },
    InlineNodeEnd,
}

impl Clone for RenderElement {
    fn clone(&self) -> Self {
        match self {
            Self::Table { table, doc_offset } => Self::Table {
                table: table.clone(),
                doc_offset: *doc_offset,
            },
            Self::TextRun { text, marks } => Self::TextRun {
                text: text.clone(),
                marks: marks.clone(),
            },
            Self::VoidInline {
                node_type,
                doc_pos,
                attrs,
            } => Self::VoidInline {
                node_type: node_type.clone(),
                doc_pos: *doc_pos,
                attrs: Box::new(crate::boundary::clone_json_object_stack_safe(attrs)),
            },
            Self::VoidBlock {
                node_type,
                doc_pos,
                attrs,
            } => Self::VoidBlock {
                node_type: node_type.clone(),
                doc_pos: *doc_pos,
                attrs: Box::new(crate::boundary::clone_json_object_stack_safe(attrs)),
            },
            Self::OpaqueInlineAtom {
                node_type,
                label,
                doc_pos,
                attrs,
                mention_theme,
            } => Self::OpaqueInlineAtom {
                node_type: node_type.clone(),
                label: label.clone(),
                doc_pos: *doc_pos,
                attrs: Box::new(crate::boundary::clone_json_object_stack_safe(attrs)),
                mention_theme: mention_theme
                    .as_ref()
                    .map(|theme| Box::new(crate::boundary::clone_json_object_stack_safe(theme))),
            },
            Self::OpaqueBlockAtom {
                node_type,
                label,
                doc_pos,
                attrs,
            } => Self::OpaqueBlockAtom {
                node_type: node_type.clone(),
                label: label.clone(),
                doc_pos: *doc_pos,
                attrs: Box::new(crate::boundary::clone_json_object_stack_safe(attrs)),
            },
            Self::BlockStart {
                text_align,
                node_type,
                language,
                depth,
                list_context,
                is_container,
            } => Self::BlockStart {
                text_align: *text_align,
                node_type: node_type.clone(),
                language: language.clone(),
                depth: *depth,
                list_context: list_context.clone(),
                is_container: *is_container,
            },
            Self::BlockEnd => Self::BlockEnd,
            Self::InlineNodeStart {
                node_type,
                doc_pos,
                attrs,
            } => Self::InlineNodeStart {
                node_type: node_type.clone(),
                doc_pos: *doc_pos,
                attrs: Box::new(crate::boundary::clone_json_object_stack_safe(attrs)),
            },
            Self::InlineNodeEnd => Self::InlineNodeEnd,
        }
    }
}

impl RenderElement {
    pub(crate) fn drain_json_payloads(&mut self) {
        match self {
            // The final cell owner drains its payloads on the guarded drop stack.
            Self::Table { .. } => {}
            Self::TextRun { marks, .. } => marks.clear(),
            Self::VoidInline { attrs, .. }
            | Self::VoidBlock { attrs, .. }
            | Self::InlineNodeStart { attrs, .. } => {
                crate::boundary::drop_json_object_values_stack_safe(attrs);
            }
            Self::OpaqueInlineAtom {
                attrs,
                mention_theme,
                ..
            } => {
                crate::boundary::drop_json_object_values_stack_safe(attrs);
                if let Some(theme) = mention_theme {
                    crate::boundary::drop_json_object_values_stack_safe(theme);
                }
            }
            Self::OpaqueBlockAtom { attrs, .. } => {
                crate::boundary::drop_json_object_values_stack_safe(attrs)
            }
            Self::BlockStart { .. } | Self::BlockEnd | Self::InlineNodeEnd => {}
        }
    }
}

/// Reconstruct the exact flat visible string consumed by scalar editor
/// offsets and the position map.
pub(crate) fn rendered_text(document: &Document, schema: &Schema) -> String {
    #[cfg(test)]
    crate::yrs_engine::observability::record_rendered_text_derivation();
    let blocks = incremental::render_blocks(document, schema);
    rendered_text_builder(&blocks, schema).finish()
}

pub(crate) fn rendered_root_children_text(
    document: &Document,
    schema: &Schema,
    root_children: std::ops::Range<usize>,
) -> Option<Option<String>> {
    let indices = root_children.collect::<Vec<_>>();
    let blocks = incremental::try_incremental(document, schema, &indices)
        .ok()?
        .into_iter()
        .map(|(_, elements)| elements)
        .collect::<Vec<_>>();
    let builder = rendered_text_builder(&blocks, schema);
    builder
        .pending_prefix
        .is_empty()
        .then(|| builder.started_block.then(|| builder.finish()))
}

fn rendered_text_builder(blocks: &[Vec<RenderElement>], schema: &Schema) -> RenderedTextBuilder {
    let elements = incremental::flatten_render_blocks(blocks);
    let mut text = RenderedTextBuilder::default();
    for element in crate::tables::render::source_elements(&elements) {
        text.push(element, schema);
    }
    text
}

pub(crate) const RENDERED_BLOCK_SEPARATOR: char = '\n';

#[derive(Default)]
pub(crate) struct RenderedTextBuilder {
    text: String,
    pending_prefix: String,
    started_block: bool,
}

impl RenderedTextBuilder {
    fn begin_block(&mut self) {
        if self.started_block {
            self.text.push(RENDERED_BLOCK_SEPARATOR);
        }
        self.started_block = true;
    }

    pub(crate) fn push(&mut self, element: &RenderElement, schema: &Schema) {
        match element {
            RenderElement::Table { .. } => unreachable!("source traversal expands tables"),
            RenderElement::BlockStart {
                node_type,
                list_context,
                ..
            } => {
                if let Some(context) = list_context {
                    self.pending_prefix = if context.kind.as_deref() == Some("task") {
                        task_list_marker_string(context.checked.unwrap_or(false))
                    } else {
                        list_marker_string(context.ordered, context.index)
                    };
                }
                if schema
                    .node(node_type)
                    .is_some_and(|spec| matches!(spec.role, NodeRole::TextBlock))
                {
                    self.begin_block();
                    self.text.push_str(&self.pending_prefix);
                    self.pending_prefix.clear();
                }
            }
            RenderElement::TextRun { text, .. } => self.text.push_str(text),
            RenderElement::VoidInline { .. } => self.text.push('\n'),
            RenderElement::VoidBlock { .. } => {
                self.begin_block();
                self.text.push('\u{fffc}');
            }
            RenderElement::OpaqueInlineAtom {
                node_type, label, ..
            } => self
                .text
                .push_str(&opaque_atom_visible_string(node_type, label)),
            RenderElement::OpaqueBlockAtom {
                node_type, label, ..
            } => {
                self.begin_block();
                self.text
                    .push_str(&opaque_atom_visible_string(node_type, label));
            }
            RenderElement::BlockEnd => {}
            RenderElement::InlineNodeStart { .. } => self.text.push_str(INLINE_NODE_START_EDGE),
            RenderElement::InlineNodeEnd => self.text.push_str(INLINE_NODE_END_EDGE),
        }
    }

    pub(crate) fn finish(mut self) -> String {
        self.text.shrink_to_fit();
        self.text
    }
}

/// Visible text used for an ordered or unordered list marker.
pub fn list_marker_string(ordered: bool, index: u32) -> String {
    if ordered {
        format!("{index}. ")
    } else {
        "\u{2022} ".to_string()
    }
}

/// Visible text used for a task-list marker.
pub fn task_list_marker_string(checked: bool) -> String {
    if checked {
        "\u{2611} ".to_string()
    } else {
        "\u{2610} ".to_string()
    }
}

/// Single source of truth for deciding whether a list item renders with a
/// task (checkbox) marker, and whether it is checked.
///
/// Render generation, incremental patches, AND the position map all derive
/// marker text/length from this function — the marker's scalar length is part
/// of the scalar<->doc position contract, so a divergent copy corrupts
/// position mapping.
pub fn task_list_marker_metadata(
    list_node_type: &str,
    item: &Node,
) -> (Option<String>, Option<bool>) {
    // Schemas may give every list item a default `checked: false` attribute.
    // Marker semantics belong to the containing list, not to the presence of a
    // child attribute, so ordinary bullet and ordered lists never become task
    // lists merely because their item schema shares that attribute.
    let is_task = list_node_type.to_ascii_lowercase().contains("task");
    if !is_task {
        return (None, None);
    }

    (
        Some("task".to_string()),
        Some(
            item.attrs()
                .get("checked")
                .and_then(|value| value.as_bool())
                .unwrap_or(false),
        ),
    )
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use serde_json::Value;

    use super::task_list_marker_metadata;
    use crate::model::Node;

    fn list_item_with_checked(checked: bool) -> Node {
        Node::void(
            "listItem".to_string(),
            HashMap::from([("checked".to_string(), Value::Bool(checked))]),
        )
    }

    #[test]
    fn default_checked_items_remain_ordinary_in_bullet_and_ordered_lists() {
        for list_type in ["bulletList", "orderedList"] {
            assert_eq!(
                task_list_marker_metadata(list_type, &list_item_with_checked(false)),
                (None, None),
                "{list_type} must not infer taskness from a default checked attribute",
            );
        }
    }

    #[test]
    fn containing_task_list_preserves_item_checked_state() {
        assert_eq!(
            task_list_marker_metadata("taskList", &list_item_with_checked(false)),
            (Some("task".to_string()), Some(false)),
        );
        assert_eq!(
            task_list_marker_metadata("taskList", &list_item_with_checked(true)),
            (Some("task".to_string()), Some(true)),
        );
    }
}

/// Visible text used for opaque inline and block atoms.
pub fn opaque_atom_string(label: &str) -> String {
    format!("[{label}]")
}

pub fn opaque_atom_visible_string(node_type: &str, label: &str) -> String {
    if node_type == "mention" {
        label.to_string()
    } else {
        opaque_atom_string(label)
    }
}

pub(crate) fn opaque_node_is_inline(node: &crate::model::Node, schema: &Schema) -> bool {
    node.attrs()
        .get("opaque_placement")
        .and_then(serde_json::Value::as_str)
        .map_or_else(
            || {
                schema
                    .node(node.node_type())
                    .and_then(|spec| spec.group.as_deref())
                    .is_some_and(|group| group == "inline")
            },
            |placement| placement == "inline",
        )
}

pub fn mention_label_with_trigger(
    label: &str,
    attrs: &std::collections::HashMap<String, serde_json::Value>,
) -> String {
    let Some(trigger) = attrs
        .get("mentionSuggestionChar")
        .and_then(|value| value.as_str())
        .filter(|value| !value.is_empty())
    else {
        return label.to_string();
    };

    if label.starts_with(trigger) {
        label.to_string()
    } else {
        format!("{trigger}{label}")
    }
}

pub fn inline_atom_label_text<'a>(
    node_type: &'a str,
    attrs: &'a std::collections::HashMap<String, serde_json::Value>,
) -> &'a str {
    attrs
        .get("label")
        .and_then(|value| value.as_str())
        .filter(|value| !value.is_empty())
        .or_else(|| {
            (node_type == "__opaque_json")
                .then(|| attrs.get("original_type").and_then(|value| value.as_str()))
                .flatten()
        })
        .unwrap_or(node_type)
}

pub fn inline_atom_label(
    node_type: &str,
    attrs: &std::collections::HashMap<String, serde_json::Value>,
) -> String {
    let label = inline_atom_label_text(node_type, attrs);
    if node_type == "mention" {
        mention_label_with_trigger(label, attrs)
    } else {
        label.to_string()
    }
}

pub fn inline_atom_mention_theme(
    node_type: &str,
    attrs: &std::collections::HashMap<String, serde_json::Value>,
) -> Option<std::collections::HashMap<String, serde_json::Value>> {
    if node_type != "mention" {
        return None;
    }

    attrs
        .get("mentionTheme")
        .and_then(|value| value.as_object())
        .map(|theme| {
            theme
                .iter()
                .map(|(key, value)| {
                    (
                        key.clone(),
                        crate::boundary::clone_json_value_stack_safe(value),
                    )
                })
                .collect()
        })
}

/// Invisible placeholder rendered for empty text blocks so native text views
/// have a real paragraph anchor for caret placement and paragraph styling.
pub fn empty_text_block_placeholder_string() -> String {
    "\u{200B}".to_string()
}

/// Number of visible scalars for an inline node in rendered text.
pub fn inline_node_visible_scalar_len(
    node_type: &str,
    label: Option<&str>,
    is_known_hard_break: bool,
) -> u32 {
    if is_known_hard_break || matches!(node_type, "hardBreak" | "hard_break") {
        HARD_BREAK_SCALAR_LEN
    } else {
        opaque_atom_visible_string(node_type, label.unwrap_or(node_type))
            .chars()
            .count() as u32
    }
}

pub(crate) trait InlineNodeRoles {
    fn is_hard_break(&self, node_type: &str) -> bool;
    fn is_inline_content_node(&self, node_type: &str) -> bool;
}

impl InlineNodeRoles for Schema {
    fn is_hard_break(&self, node_type: &str) -> bool {
        self.node(node_type)
            .is_some_and(|spec| matches!(spec.role, NodeRole::HardBreak))
    }

    fn is_inline_content_node(&self, node_type: &str) -> bool {
        Schema::is_inline_content_node(self, node_type)
    }
}

pub(crate) enum FlattenedInlineKind {
    Text,
    HardBreak,
    Void,
}

pub(crate) struct FlattenedInline<'a> {
    pub(crate) node: &'a Node,
    pub(crate) kind: FlattenedInlineKind,
    pub(crate) content_offset: u32,
}

impl FlattenedInline<'_> {
    pub(crate) fn void_text(&self) -> String {
        opaque_atom_visible_string(
            self.node.node_type(),
            &inline_atom_label(self.node.node_type(), self.node.attrs()),
        )
    }

    pub(crate) fn scalar_len(&self) -> u32 {
        match self.kind {
            FlattenedInlineKind::Text => self.node.node_size(),
            FlattenedInlineKind::HardBreak => HARD_BREAK_SCALAR_LEN,
            FlattenedInlineKind::Void => self.void_text().chars().count() as u32,
        }
    }
}

const FLATTENED_INLINE_NESTING_INLINE_CAPACITY: usize = 4;

pub(crate) struct FlattenedInlineContent<'a, R> {
    roles: &'a R,
    open: smallvec::SmallVec<[(&'a Node, usize); FLATTENED_INLINE_NESTING_INLINE_CAPACITY]>,
    content_offset: u32,
}

pub(crate) fn flattened_inline_content<'a, R: InlineNodeRoles>(
    node: &'a Node,
    roles: &'a R,
) -> FlattenedInlineContent<'a, R> {
    FlattenedInlineContent {
        roles,
        open: smallvec::smallvec![(node, 0)],
        content_offset: 0,
    }
}

impl<'a, R: InlineNodeRoles> Iterator for FlattenedInlineContent<'a, R> {
    type Item = FlattenedInline<'a>;

    fn next(&mut self) -> Option<Self::Item> {
        loop {
            let &mut (parent, ref mut next_child) = self.open.last_mut()?;
            let Some(child) = parent.child(*next_child) else {
                self.open.pop();
                if !self.open.is_empty() {
                    self.content_offset += INLINE_NODE_TOKEN_SIZE;
                }
                continue;
            };
            *next_child += 1;
            let content_offset = self.content_offset;
            let kind = if child.is_text() {
                FlattenedInlineKind::Text
            } else if child.is_void() {
                if self.roles.is_hard_break(child.node_type()) {
                    FlattenedInlineKind::HardBreak
                } else {
                    FlattenedInlineKind::Void
                }
            } else {
                if self.roles.is_inline_content_node(child.node_type()) {
                    self.content_offset += INLINE_NODE_TOKEN_SIZE;
                    self.open.push((child, 0));
                } else {
                    self.content_offset += child.node_size();
                }
                continue;
            };
            self.content_offset += child.node_size();
            return Some(FlattenedInline {
                node: child,
                kind,
                content_offset,
            });
        }
    }
}

pub(crate) fn inline_node_edge_scalar_len(edge: &str) -> u32 {
    edge.chars().count() as u32
}

pub(crate) fn inline_content_node_scalar_len(node: &Node, roles: &impl InlineNodeRoles) -> u32 {
    inline_node_edge_scalar_len(INLINE_NODE_START_EDGE)
        + flattened_inline_content(node, roles)
            .map(|inline| inline.scalar_len())
            .sum::<u32>()
        + inline_node_edge_scalar_len(INLINE_NODE_END_EDGE)
}

/// Number of visible scalars for a block-level void node in rendered text.
pub fn block_node_visible_scalar_len(
    node_type: &str,
    label: Option<&str>,
    is_known_rule: bool,
) -> u32 {
    if is_known_rule || matches!(node_type, "horizontalRule" | "horizontal_rule" | "image") {
        1
    } else {
        opaque_atom_visible_string(node_type, label.unwrap_or(node_type))
            .chars()
            .count() as u32
    }
}
