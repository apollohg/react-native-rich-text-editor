use crate::model::{Document, Node};
use crate::render::{
    empty_text_block_placeholder_string, inline_atom_label, inline_atom_mention_theme,
    opaque_node_is_inline, task_list_marker_metadata, ListContext, RenderElement, RenderMark,
};
use crate::schema::{NodeRole, Schema};

/// Failure while deriving a flat render sequence before emitting any output.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GenerateError {
    RenderPreparationFailed,
    OrderedListStartOutOfRange,
    ListItemCountOutOfRange,
    OrderedListIndexOverflow,
}

#[allow(dead_code)]
fn render_marks(node: &Node) -> Vec<RenderMark> {
    node.marks()
        .iter()
        .map(|mark| RenderMark {
            mark_type: mark.mark_type().to_string(),
            attrs: mark.attrs().clone(),
        })
        .collect()
}

/// Generate a complete flat sequence of `RenderElement` values from a document.
///
/// Walks the document tree depth-first, emitting BlockStart/BlockEnd pairs
/// around block-level nodes, TextRun for text, and VoidInline/VoidBlock for
/// atomic nodes. List nodes are transparent containers that provide
/// `ListContext` to their list-item children.
#[allow(dead_code)]
pub fn generate(doc: &Document, schema: &Schema) -> Result<Vec<RenderElement>, GenerateError> {
    crate::render::incremental::try_render_blocks(doc, schema)
        .map(|blocks| crate::render::incremental::flatten_render_blocks(&blocks))
        .map_err(|error| match error {
            crate::render::incremental::CachedRenderError::InvalidOrderedListStart => {
                GenerateError::OrderedListStartOutOfRange
            }
            _ => GenerateError::RenderPreparationFailed,
        })
}

/// Walk the children of `parent`, emitting render elements.
///
/// `depth` is the nesting depth for BlockStart (0 = top-level blocks).
/// `list_info` is set when `parent` is a list node, carrying
/// (list_node_type, ordered, start, total_items).
#[allow(dead_code)]
fn walk_children(
    parent: &Node,
    schema: &Schema,
    elements: &mut Vec<RenderElement>,
    pos: &mut u32,
    depth: u16,
    list_info: Option<(String, bool, u32, u32)>,
) -> Result<(), GenerateError> {
    for i in 0..parent.child_count() {
        let child = parent.child(i).expect("child index in bounds");
        let spec = schema.node(child.node_type());
        let role = spec.map(|s| &s.role);

        match role {
            Some(NodeRole::Text) => {
                let text = child.text_str().unwrap_or("").to_string();
                let marks = render_marks(child);
                elements.push(RenderElement::TextRun { text, marks });
                *pos += child.node_size();
            }
            Some(NodeRole::HardBreak) => {
                elements.push(RenderElement::VoidInline {
                    node_type: child.node_type().to_string(),
                    doc_pos: *pos,
                    attrs: Box::new(child.attrs().clone()),
                });
                *pos += child.node_size(); // 1 for void
            }
            Some(NodeRole::List { ordered }) => {
                // List is a transparent container. Walk its children (listItems)
                // providing list context. The list node's open tag consumes 1 token.
                let ordered = *ordered;
                let start_attr = crate::render::ordered_list_start(child)?;
                let total = u32::try_from(child.child_count())
                    .map_err(|_| GenerateError::ListItemCountOutOfRange)?;

                *pos += 1; // list open tag
                walk_children(
                    child,
                    schema,
                    elements,
                    pos,
                    depth,
                    Some((child.node_type().to_string(), ordered, start_attr, total)),
                )?;
                *pos += 1; // list close tag
            }
            Some(NodeRole::ListItem) => {
                let list_context =
                    if let Some((list_node_type, ordered, start, total)) = list_info.as_ref() {
                        let index_0based =
                            u32::try_from(i).map_err(|_| GenerateError::ListItemCountOutOfRange)?;
                        let index = if *ordered {
                            start
                                .checked_add(index_0based)
                                .ok_or(GenerateError::OrderedListIndexOverflow)?
                        } else {
                            index_0based
                                .checked_add(1)
                                .ok_or(GenerateError::ListItemCountOutOfRange)?
                        };
                        let (kind, checked) = task_list_marker_metadata(list_node_type, child);
                        Some(ListContext {
                            ordered: *ordered,
                            index,
                            total: *total,
                            start: *start,
                            is_first: i == 0,
                            is_last: i == (*total as usize - 1),
                            kind,
                            checked,
                        })
                    } else {
                        None
                    };
                elements.push(RenderElement::BlockStart {
                    text_align: crate::alignment::render_value(child, schema),
                    node_type: child.node_type().to_string(),
                    language: child
                        .attrs()
                        .get("language")
                        .and_then(serde_json::Value::as_str)
                        .map(str::to_owned),
                    depth,
                    list_context: list_context.map(Box::new),
                    is_container: false,
                });
                *pos += 1; // listItem open tag
                walk_children(child, schema, elements, pos, depth + 1, None)?;
                *pos += 1; // listItem close tag
                elements.push(RenderElement::BlockEnd);
            }
            Some(NodeRole::TextBlock) => {
                elements.push(RenderElement::BlockStart {
                    text_align: crate::alignment::render_value(child, schema),
                    node_type: child.node_type().to_string(),
                    language: child
                        .attrs()
                        .get("language")
                        .and_then(serde_json::Value::as_str)
                        .map(str::to_owned),
                    depth,
                    list_context: None,
                    is_container: false,
                });
                *pos += 1; // open tag
                if child.child_count() == 0 {
                    elements.push(RenderElement::TextRun {
                        text: empty_text_block_placeholder_string(),
                        marks: vec![],
                    });
                } else {
                    walk_children(child, schema, elements, pos, depth + 1, None)?;
                }
                *pos += 1; // close tag
                elements.push(RenderElement::BlockEnd);
            }
            Some(NodeRole::Block) if child.is_void() => {
                elements.push(RenderElement::VoidBlock {
                    node_type: child.node_type().to_string(),
                    doc_pos: *pos,
                    attrs: Box::new(child.attrs().clone()),
                });
                *pos += child.node_size(); // 1 for void
            }
            Some(NodeRole::Block) => {
                elements.push(RenderElement::BlockStart {
                    text_align: crate::alignment::render_value(child, schema),
                    node_type: child.node_type().to_string(),
                    language: child
                        .attrs()
                        .get("language")
                        .and_then(serde_json::Value::as_str)
                        .map(str::to_owned),
                    depth,
                    list_context: None,
                    is_container: true,
                });
                *pos += 1; // open tag
                walk_children(child, schema, elements, pos, depth + 1, None)?;
                *pos += 1; // close tag
                elements.push(RenderElement::BlockEnd);
            }
            Some(NodeRole::Inline) if child.is_void() => {
                elements.push(RenderElement::OpaqueInlineAtom {
                    node_type: child.node_type().to_string(),
                    label: inline_atom_label(child.node_type(), child.attrs()).into(),
                    doc_pos: *pos,
                    attrs: Box::new(child.attrs().clone()),
                    mention_theme: inline_atom_mention_theme(child.node_type(), child.attrs())
                        .map(Box::new),
                });
                *pos += child.node_size();
            }
            Some(NodeRole::Inline) => {
                *pos += child.node_size();
            }
            Some(NodeRole::Doc) => {
                *pos += 1;
                walk_children(child, schema, elements, pos, depth, None)?;
                *pos += 1;
            }
            None => {
                if child.is_void() {
                    let is_inline = opaque_node_is_inline(child, schema);
                    if is_inline {
                        elements.push(RenderElement::OpaqueInlineAtom {
                            node_type: child.node_type().to_string(),
                            label: inline_atom_label(child.node_type(), child.attrs()).into(),
                            doc_pos: *pos,
                            attrs: Box::new(child.attrs().clone()),
                            mention_theme: inline_atom_mention_theme(
                                child.node_type(),
                                child.attrs(),
                            )
                            .map(Box::new),
                        });
                    } else {
                        elements.push(RenderElement::OpaqueBlockAtom {
                            node_type: child.node_type().to_string(),
                            label: inline_atom_label(child.node_type(), child.attrs()).into(),
                            doc_pos: *pos,
                            attrs: Box::new(child.attrs().clone()),
                        });
                    }
                    *pos += child.node_size();
                } else if child.is_text() {
                    let text = child.text_str().unwrap_or("").to_string();
                    let marks = render_marks(child);
                    elements.push(RenderElement::TextRun { text, marks });
                    *pos += child.node_size();
                } else {
                    *pos += child.node_size();
                }
            }
        }
    }
    Ok(())
}
