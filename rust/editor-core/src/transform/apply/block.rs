fn apply_split_block(
    doc: &Document,
    pos: u32,
    new_node_type: &str,
    new_attrs: &HashMap<String, serde_json::Value>,
    schema: &Schema,
) -> Result<(Document, StepMap), TransformError> {
    let resolved = doc.resolve(pos).map_err(TransformError::OutOfBounds)?;

    // The resolved position should be inside a text block (e.g. paragraph).
    // We need to find the text block in the path and determine what to split.
    let text_block = resolved.parent(doc);
    let text_block_spec = schema.node(text_block.node_type());

    match text_block_spec {
        Some(spec) => match spec.role {
            NodeRole::TextBlock => {}
            _ => {
                return Err(TransformError::InvalidTarget(format!(
                    "cannot split non-text-block '{}' (role {:?})",
                    text_block.node_type(),
                    spec.role
                )));
            }
        },
        None => {
            return Err(TransformError::InvalidTarget(format!(
                "node type '{}' not found in schema",
                text_block.node_type()
            )));
        }
    }

    let parent_offset = resolved.parent_offset;

    let (left_children, right_children) = split_children_at(text_block, parent_offset);

    // Build the two new blocks.
    // First block: same type as the original text block.
    let left_block = rebuild_element(text_block, left_children);
    let mut right_attrs =
        crate::command_planner::default_attrs(schema, new_node_type).unwrap_or_default();
    right_attrs.extend(new_attrs.clone());
    if let Some(spec) = schema
        .node(new_node_type)
        .filter(|spec| crate::alignment::eligible(spec))
    {
        right_attrs.insert(
            crate::alignment::TEXT_ALIGN_ATTR.to_owned(),
            crate::alignment::value(text_block)
                .filter(|align| crate::alignment::accepts(spec, *align))
                .map_or(serde_json::Value::Null, |align| serde_json::json!(align)),
        );
    }
    let right_block = Node::element(
        new_node_type.to_string(),
        right_attrs,
        Fragment::from(right_children),
    );

    // Now we need to determine what the grandparent is and how to splice.
    // The text block's path in the tree is `resolved.node_path`.
    // If the text block is directly inside doc (path len == 1), we replace
    // the text block with the two new blocks in doc's children.
    // If the text block is inside a list item (path len > 1), we may need
    // to split the list item as well.
    let text_block_path = &resolved.node_path;

    if text_block_path.is_empty() {
        // Position resolved to the doc level itself — shouldn't happen for text blocks.
        return Err(TransformError::InvalidTarget(
            "cannot split at document level".to_string(),
        ));
    }

    if text_block_path.len() >= 2 {
        let grandparent_path = &text_block_path[..text_block_path.len() - 1];
        let grandparent = doc
            .node_at(grandparent_path)
            .ok_or_else(|| TransformError::OutOfBounds("grandparent path invalid".to_string()))?;

        if let Some(gp_spec) = schema.node(grandparent.node_type()) {
            if matches!(gp_spec.role, NodeRole::ListItem) {
                let text_block_idx = *text_block_path.last().unwrap() as usize;
                let gp_content = grandparent
                    .content()
                    .expect("list item should have content");

                // Distribute the list item's children between the two new list items.
                // Children before the split text block go into the first list item
                // (along with left_block). Children after go into the second
                // (along with right_block).
                let mut li1_children: Vec<Node> = Vec::new();
                let mut li2_children: Vec<Node> = Vec::new();

                for (i, child) in gp_content.iter().enumerate() {
                    if i < text_block_idx {
                        li1_children.push(child.clone());
                    } else if i == text_block_idx {
                        li1_children.push(left_block.clone());
                        li2_children.push(right_block.clone());
                    } else {
                        li2_children.push(child.clone());
                    }
                }

                let list_path = &grandparent_path[..grandparent_path.len() - 1];
                let is_checked_task = grandparent.attrs().get(crate::schema::TASK_CHECKED_ATTR)
                    == Some(&serde_json::Value::Bool(true))
                    && doc
                        .node_at(list_path)
                        .is_some_and(|list| crate::schema::is_task_list_type(list.node_type()));
                let build_item = |children, is_new: bool| {
                    if !is_new || !is_checked_task {
                        return rebuild_element(grandparent, children);
                    }
                    let mut attrs =
                        crate::boundary::clone_json_object_stack_safe(grandparent.attrs());
                    attrs.insert(crate::schema::TASK_CHECKED_ATTR.into(), false.into());
                    Node::element(
                        grandparent.node_type().to_owned(),
                        attrs,
                        Fragment::from(children),
                    )
                };
                // At the very start, the original item stays on the right.
                let insert_before = text_block_idx == 0 && parent_offset == 0;
                let li1 = build_item(li1_children, insert_before);
                let li2 = build_item(li2_children, !insert_before);

                // Replace the grandparent (list item) with the two new list items
                // in the great-grandparent.
                let new_root = replace_node_with_two(doc.root(), grandparent_path, &li1, &li2);
                let new_doc = Document::new(new_root);
                // Splitting inside a list item adds both the standard block split
                // tokens (+2 for the new right block) and a second list-item
                // wrapper (+2 for the new listItem open/close), so the cursor at
                // the split point must advance by 4 into the new item.
                let map = StepMap::from_insert(pos, 4);

                return Ok((new_doc, map));
            }
        }
    }

    let new_root = replace_node_with_two(doc.root(), text_block_path, &left_block, &right_block);
    let new_doc = Document::new(new_root);
    let map = StepMap::from_insert(pos, 2);

    Ok((new_doc, map))
}

/// Split a parent node's children at the given content offset into two vecs.
/// Text nodes straddling the split point are themselves split.
pub(crate) fn split_children_at(parent: &Node, offset: u32) -> (Vec<Node>, Vec<Node>) {
    let content = match parent.content() {
        Some(c) => c,
        None => return (vec![], vec![]),
    };

    let mut left: Vec<Node> = Vec::new();
    let mut right: Vec<Node> = Vec::new();
    let mut current_offset: u32 = 0;
    let mut split_done = false;

    for child in content.iter() {
        if split_done {
            right.push(child.clone());
            continue;
        }

        let child_size = child.node_size();

        if current_offset + child_size <= offset {
            left.push(child.clone());
            current_offset += child_size;
        } else if current_offset >= offset {
            right.push(child.clone());
            split_done = true;
        } else {
            let inner_offset = offset - current_offset;

            if child.is_text() {
                let (left_part, right_part) = split_text_node(child, inner_offset);
                if let Some(l) = left_part {
                    left.push(l);
                }
                if let Some(r) = right_part {
                    right.push(r);
                }
            } else {
                // Non-text child straddling the split — shouldn't happen for
                // inline content, but keep the child on the left side.
                left.push(child.clone());
            }
            split_done = true;
            current_offset += child_size;
        }
    }

    (
        merge_adjacent_text_nodes(left),
        merge_adjacent_text_nodes(right),
    )
}

fn apply_join_blocks(doc: &Document, pos: u32) -> Result<(Document, StepMap), TransformError> {
    let resolved = doc.resolve(pos).map_err(TransformError::OutOfBounds)?;

    // The position should be at a block boundary in the parent.
    // That means it should resolve to a parent (e.g. doc or list) and the
    // parent_offset should sit exactly between two element children.
    let parent = resolved.parent(doc);
    let parent_offset = resolved.parent_offset;

    let content = parent.content().ok_or_else(|| {
        TransformError::InvalidTarget("join position parent has no content".to_string())
    })?;

    let mut offset: u32 = 0;
    let mut boundary_idx: Option<usize> = None;

    for (i, child) in content.iter().enumerate() {
        let child_size = child.node_size();

        if offset == parent_offset && i > 0 {
            // We're at the start of child `i`, meaning between child `i-1` and child `i`.
            boundary_idx = Some(i);
            break;
        }

        offset += child_size;
    }

    let idx = boundary_idx.ok_or_else(|| {
        TransformError::InvalidTarget(format!(
            "position {} (parent_offset {}) is not at a block boundary in '{}'",
            pos,
            parent_offset,
            parent.node_type()
        ))
    })?;

    let first = content.child(idx - 1).unwrap();
    let second = content.child(idx).unwrap();

    if !first.is_element() || !second.is_element() {
        return Err(TransformError::InvalidTarget(
            "JoinBlocks requires two adjacent element nodes at the boundary".to_string(),
        ));
    }

    let first_content = first.content().unwrap();
    let second_content = second.content().unwrap();

    let mut merged_children: Vec<Node> =
        Vec::with_capacity(first_content.child_count() + second_content.child_count());

    for child in first_content.iter() {
        merged_children.push(child.clone());
    }
    for child in second_content.iter() {
        merged_children.push(child.clone());
    }

    let merged_children = merge_adjacent_text_nodes(merged_children);

    let merged_block = Node::element(
        first.node_type().to_string(),
        first.attrs().clone(),
        Fragment::from(merged_children),
    );

    let mut new_parent_children: Vec<Node> = Vec::with_capacity(content.child_count() - 1);
    for (i, child) in content.iter().enumerate() {
        if i == idx - 1 {
            new_parent_children.push(merged_block.clone());
        } else if i == idx {
        } else {
            new_parent_children.push(child.clone());
        }
    }

    let new_parent = rebuild_element(parent, new_parent_children);

    let new_root = replace_node_at_path(doc.root(), &resolved.node_path, &new_parent);
    let new_doc = Document::new(new_root);

    // The join removes 2 tokens: one close tag + one open tag.
    let map = StepMap::from_delete(pos, 2);

    Ok((new_doc, map))
}
