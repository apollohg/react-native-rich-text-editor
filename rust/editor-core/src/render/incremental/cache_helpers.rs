fn max_cached_elements(limits: &ResourceLimits) -> Result<usize, CachedRenderError> {
    limits
        .max_document_nodes
        .checked_mul(3)
        .and_then(|records| records.checked_add(limits.max_table_grid_slots))
        .ok_or(CachedRenderError::ResourceLimitExceeded)
}

fn ordered_list_start(node: &Node) -> Result<u32, CachedRenderError> {
    match crate::render::ordered_list_start(node) {
        Ok(start) => Ok(start),
        Err(GenerateError::RenderPreparationFailed) => {
            Err(CachedRenderError::CacheInvariantViolation)
        }
        Err(GenerateError::OrderedListStartOutOfRange) => {
            Err(CachedRenderError::InvalidOrderedListStart)
        }
        Err(GenerateError::ListItemCountOutOfRange)
        | Err(GenerateError::OrderedListIndexOverflow) => Err(CachedRenderError::PositionOverflow),
    }
}

fn ensure_document_render_limits(
    document: &Document,
    schema: &Schema,
    limits: &ResourceLimits,
) -> Result<(), CachedRenderError> {
    #[cfg(test)]
    crate::yrs_engine::observability::record_render_limit_tree_scan();
    let mut stack = Vec::new();
    stack
        .try_reserve(1)
        .map_err(|_| CachedRenderError::AllocationFailed)?;
    stack.push((document.root(), 1usize));
    let mut count = 0usize;
    while let Some((node, depth)) = stack.pop() {
        count = count
            .checked_add(1)
            .ok_or(CachedRenderError::ResourceLimitExceeded)?;
        if count > limits.max_document_nodes
            || depth > limits.max_document_depth
            || depth > usize::from(u16::MAX)
        {
            return Err(CachedRenderError::ResourceLimitExceeded);
        }
        if schema
            .node(node.node_type())
            .is_some_and(|spec| matches!(spec.role, NodeRole::List { ordered: true }))
        {
            let start = ordered_list_start(node)?;
            let total = u32::try_from(node.child_count())
                .map_err(|_| CachedRenderError::PositionOverflow)?;
            if total > 0 {
                start
                    .checked_add(total - 1)
                    .ok_or(CachedRenderError::PositionOverflow)?;
            }
        }
        let remaining_nodes = limits
            .max_document_nodes
            .checked_sub(count)
            .ok_or(CachedRenderError::ResourceLimitExceeded)?;
        let pending_nodes = stack
            .len()
            .checked_add(node.child_count())
            .ok_or(CachedRenderError::ResourceLimitExceeded)?;
        if pending_nodes > remaining_nodes {
            return Err(CachedRenderError::ResourceLimitExceeded);
        }
        stack
            .try_reserve_exact(node.child_count())
            .map_err(|_| CachedRenderError::AllocationFailed)?;
        let child_depth = depth
            .checked_add(1)
            .ok_or(CachedRenderError::ResourceLimitExceeded)?;
        for index in 0..node.child_count() {
            stack.push((
                node.child(index)
                    .ok_or(CachedRenderError::CacheInvariantViolation)?,
                child_depth,
            ));
        }
    }
    Ok(())
}

fn ensure_document_render_arithmetic(
    document: &Document,
    schema: &Schema,
) -> Result<(), CachedRenderError> {
    let mut stack = Vec::new();
    stack
        .try_reserve(1)
        .map_err(|_| CachedRenderError::AllocationFailed)?;
    stack.push(document.root());
    while let Some(node) = stack.pop() {
        if schema
            .node(node.node_type())
            .is_some_and(|spec| matches!(spec.role, NodeRole::List { ordered: true }))
        {
            let start = ordered_list_start(node)?;
            let total = u32::try_from(node.child_count())
                .map_err(|_| CachedRenderError::PositionOverflow)?;
            if total > 0 {
                start
                    .checked_add(total - 1)
                    .ok_or(CachedRenderError::PositionOverflow)?;
            }
        }
        stack
            .try_reserve(node.child_count())
            .map_err(|_| CachedRenderError::AllocationFailed)?;
        for index in 0..node.child_count() {
            stack.push(
                node.child(index)
                    .ok_or(CachedRenderError::CacheInvariantViolation)?,
            );
        }
    }
    Ok(())
}

fn checked_top_level_starts(
    document: &Document,
    limits: &ResourceLimits,
) -> Result<Vec<u32>, CachedRenderError> {
    #[cfg(test)]
    crate::yrs_engine::observability::record_render_top_level_start_scan();
    let root = document.root();
    if root.child_count() > limits.max_document_nodes {
        return Err(CachedRenderError::ResourceLimitExceeded);
    }
    let mut starts = Vec::new();
    starts
        .try_reserve_exact(root.child_count())
        .map_err(|_| CachedRenderError::AllocationFailed)?;
    let mut start = 0u32;
    for index in 0..root.child_count() {
        starts.push(start);
        start = start
            .checked_add(
                root.child(index)
                    .ok_or(CachedRenderError::CacheInvariantViolation)?
                    .node_size(),
            )
            .ok_or(CachedRenderError::PositionOverflow)?;
    }
    Ok(starts)
}

const BLOCK_BOUNDARY_RENDER_ELEMENTS: usize = 2;
const SINGLE_RENDER_ELEMENT: usize = 1;

fn render_element_capacity(node: &Node) -> usize {
    if node.is_void() {
        SINGLE_RENDER_ELEMENT
    } else {
        BLOCK_BOUNDARY_RENDER_ELEMENTS.saturating_add(node.child_count().max(SINGLE_RENDER_ELEMENT))
    }
}

fn render_cached_block(
    node: &Node,
    schema: &Schema,
    start_pos: u32,
    context: &mut TableRenderContext,
    mut rendered_text: Option<&mut crate::render::RenderedTextBuilder>,
) -> Result<CachedRenderBlock, CachedRenderError> {
    let expected_end = start_pos
        .checked_add(node.node_size())
        .ok_or(CachedRenderError::PositionOverflow)?;
    let mut elements = Vec::new();
    elements
        .try_reserve_exact(render_element_capacity(node))
        .map_err(|_| CachedRenderError::AllocationFailed)?;
    let mut rendered_end = start_pos;
    generate_block(
        node,
        schema,
        &mut elements,
        &mut rendered_end,
        0,
        None,
        0,
        context,
        false,
    )?;
    if rendered_end != expected_end {
        return Err(CachedRenderError::CacheInvariantViolation);
    }
    let mut position_element_indices = Vec::new();
    position_element_indices
        .try_reserve(elements.len())
        .map_err(|_| CachedRenderError::AllocationFailed)?;
    for (index, element) in elements.iter().enumerate() {
        if render_element_doc_pos(element).is_some() {
            position_element_indices.push(index);
        }
    }
    let mut element_count = 0usize;
    for element in crate::tables::render::all_elements(&elements) {
        if !matches!(element, RenderElement::Table { .. }) {
            if let Some(text) = rendered_text.as_deref_mut() {
                text.push(element, schema);
            }
        }
        element_count = element_count
            .checked_add(crate::tables::render::element_shallow_count(element))
            .ok_or(CachedRenderError::ResourceLimitExceeded)?;
    }
    Ok(CachedRenderBlock {
        node: Arc::new(node.clone()),
        start_pos,
        node_size: node.node_size(),
        elements: Arc::new(elements),
        element_count,
        position_element_indices: Arc::new(position_element_indices),
        cell_output_bytes: std::sync::OnceLock::new(),
        history_snapshot_retained_bytes: std::sync::OnceLock::new(),
    })
}

fn render_localized_table_block(
    old: &CachedRenderBlock,
    new: &Node,
    schema: &Schema,
    changed_position: u32,
    document_delta: i32,
    context: &mut TableRenderContext,
) -> Result<Option<CachedRenderBlock>, CachedRenderError> {
    let eligible = (|| {
        let [RenderElement::Table { table, doc_offset }] = old.elements.as_slice() else {
            return None;
        };
        if *doc_offset != old.start_pos
            || table.structure.failure.is_some()
            || table.source_fallback.is_some()
            || table.structure.read_only_descendants
            || context
                .index
                .has_nested_table(old.start_pos, old.start_pos.checked_add(new.node_size())?)
            || schema.node(new.node_type())?.table_role != Some(crate::tables::TableRole::Table)
            || table
                .structure
                .doc_size
                .checked_add_signed(document_delta)?
                != new.node_size()
        {
            return None;
        }
        let (index, start) = crate::tables::render::absolute_cell_starts(table, old.start_pos)
            .enumerate()
            .take_while(|(_, start)| *start < changed_position)
            .last()?;
        let prior = table.cells.get(index)?;
        if changed_position >= start.checked_add(prior.doc_size)? {
            return None;
        }
        let row = usize::try_from(prior.source_row).ok()?;
        let mut preceding = 0usize;
        if table.structure.source_rows.len() != old.node.child_count() {
            return None;
        }
        for (row_index, source_row) in table.structure.source_rows.iter().enumerate() {
            let count = usize::try_from(source_row.cell_count).ok()?;
            if old.node.child(row_index)?.child_count() != count {
                return None;
            }
            if row_index < row {
                preceding = preceding.checked_add(count)?;
            }
        }
        let ordinal = index.checked_sub(preceding)?;
        let old_cell = old.node.child(row)?.child(ordinal)?;
        let new_cell = new.child(row)?.child(ordinal)?;
        if old_cell.node_size() != prior.doc_size
            || prior.doc_size.checked_add_signed(document_delta)? != new_cell.node_size()
        {
            return None;
        }
        Some((table, new_cell, index, start))
    })();
    let Some((table, cell, index, start)) = eligible else {
        return Ok(None);
    };
    let (content_key, elements) =
        crate::tables::render::render_cell_content(cell, schema, start, context)?;
    let element_count = old
        .element_count
        .checked_sub(crate::tables::render::element_count(
            &table.cells[index].elements,
        ))
        .and_then(|count| count.checked_add(crate::tables::render::element_count(&elements)))
        .ok_or(CachedRenderError::ResourceLimitExceeded)?;
    let mut replacement = (*table.cells[index]).clone();
    replacement.doc_size = cell.node_size();
    replacement.content_key = content_key;
    replacement.elements = elements;
    let mut cells = table.try_clone_cells()?;
    let cell_output_bytes = std::sync::OnceLock::new();
    if let Some(previous) = old
        .cell_output_bytes
        .get()
        .filter(|bytes| **bytes != usize::MAX)
    {
        let meter = crate::render::output_bytes::render_element_bytes;
        if let Some(updated) = previous
            .checked_sub(table.cells[index].retained_bytes(meter))
            .and_then(|bytes| bytes.checked_add(replacement.retained_bytes(meter)))
        {
            let _ = cell_output_bytes.set(updated);
        }
    }
    cells[index] = Arc::new(replacement);
    let mut structure = table.structure.clone();
    structure.doc_size = new.node_size();
    let table = crate::tables::render::TableRenderRecord::new(structure, cells, None);
    let mut elements = Vec::new();
    elements
        .try_reserve_exact(old.elements.capacity())
        .map_err(|_| CachedRenderError::AllocationFailed)?;
    elements.push(RenderElement::Table {
        doc_offset: old.start_pos,
        table,
    });
    Ok(Some(CachedRenderBlock {
        node: Arc::new(new.clone()),
        node_size: new.node_size(),
        start_pos: old.start_pos,
        elements: Arc::new(elements),
        element_count,
        position_element_indices: Arc::clone(&old.position_element_indices),
        cell_output_bytes,
        history_snapshot_retained_bytes: std::sync::OnceLock::new(),
    }))
}

fn render_element_doc_pos(element: &RenderElement) -> Option<u32> {
    match element {
        RenderElement::Table { doc_offset, .. } => Some(*doc_offset),
        RenderElement::VoidInline { doc_pos, .. }
        | RenderElement::VoidBlock { doc_pos, .. }
        | RenderElement::OpaqueInlineAtom { doc_pos, .. }
        | RenderElement::OpaqueBlockAtom { doc_pos, .. }
        | RenderElement::InlineNodeStart { doc_pos, .. } => Some(*doc_pos),
        RenderElement::TextRun { .. }
        | RenderElement::BlockStart { .. }
        | RenderElement::BlockEnd
        | RenderElement::InlineNodeEnd => None,
    }
}

fn set_render_element_doc_pos(element: &mut RenderElement, doc_pos: u32) -> bool {
    match element {
        RenderElement::Table { doc_offset, .. } => {
            *doc_offset = doc_pos;
            true
        }
        RenderElement::VoidInline {
            doc_pos: current, ..
        }
        | RenderElement::VoidBlock {
            doc_pos: current, ..
        }
        | RenderElement::OpaqueInlineAtom {
            doc_pos: current, ..
        }
        | RenderElement::OpaqueBlockAtom {
            doc_pos: current, ..
        }
        | RenderElement::InlineNodeStart {
            doc_pos: current, ..
        } => {
            *current = doc_pos;
            true
        }
        RenderElement::TextRun { .. }
        | RenderElement::BlockStart { .. }
        | RenderElement::BlockEnd
        | RenderElement::InlineNodeEnd => false,
    }
}

fn rebase_cached_block(
    old_block: &CachedRenderBlock,
    new_node: &Node,
    new_start: u32,
) -> Option<CachedRenderBlock> {
    if old_block.node.as_ref() != new_node || old_block.node_size != new_node.node_size() {
        return None;
    }
    let delta = i64::from(new_start) - i64::from(old_block.start_pos);
    let shares_elements = delta == 0 || old_block.position_element_indices.is_empty();
    let elements = if shares_elements {
        Arc::clone(&old_block.elements)
    } else {
        let mut rebased = old_block.elements.as_ref().clone();
        for index in old_block.position_element_indices.iter() {
            let element = rebased.get_mut(*index)?;
            let old_pos = render_element_doc_pos(element)?;
            let new_pos = u32::try_from(i64::from(old_pos).checked_add(delta)?).ok()?;
            if !set_render_element_doc_pos(element, new_pos) {
                return None;
            }
        }
        Arc::new(rebased)
    };
    Some(CachedRenderBlock {
        node: Arc::clone(&old_block.node),
        start_pos: new_start,
        node_size: new_node.node_size(),
        elements,
        element_count: old_block.element_count,
        position_element_indices: Arc::clone(&old_block.position_element_indices),
        cell_output_bytes: old_block.cell_output_bytes.clone(),
        history_snapshot_retained_bytes: if shares_elements {
            old_block.history_snapshot_retained_bytes.clone()
        } else {
            std::sync::OnceLock::new()
        },
    })
}

fn classify_cached_transition(
    old_cache: &CachedRenderBlocks,
    new_cache: &CachedRenderBlocks,
    affected_indices: &[usize],
    document_changed: bool,
) -> CachedRenderTransitionUpdate {
    let old_len = old_cache.blocks.len();
    let new_len = new_cache.blocks.len();
    let widest_len = old_len.max(new_len);
    if affected_indices.iter().any(|index| *index >= widest_len) {
        return CachedRenderTransitionUpdate::Full(new_cache.materialize());
    }

    let mut prefix = 0usize;
    while prefix < old_len
        && prefix < new_len
        && same_cached_elements(&old_cache.blocks[prefix], &new_cache.blocks[prefix])
    {
        prefix += 1;
    }
    let mut old_end = old_len;
    let mut new_end = new_len;
    while old_end > prefix
        && new_end > prefix
        && same_cached_elements(&old_cache.blocks[old_end - 1], &new_cache.blocks[new_end - 1])
    {
        old_end -= 1;
        new_end -= 1;
    }
    if prefix == old_len && prefix == new_len {
        return if document_changed {
            CachedRenderTransitionUpdate::Full(new_cache.materialize())
        } else {
            CachedRenderTransitionUpdate::None
        };
    }

    let mut start = prefix;
    for index in affected_indices {
        start = start.min(*index);
        if *index < old_len {
            old_end = old_end.max(index.saturating_add(1));
        }
        if *index < new_len {
            new_end = new_end.max(index.saturating_add(1));
        }
    }
    if !cached_patch_reconstructs(old_cache, new_cache, start, old_end, new_end) {
        return CachedRenderTransitionUpdate::Full(new_cache.materialize());
    }

    CachedRenderTransitionUpdate::Patch(RenderBlocksPatch {
        start_index: start,
        delete_count: old_end.saturating_sub(start),
        blocks: new_cache.blocks[start..new_end]
            .iter()
            .map(|block| block.elements.as_ref().clone())
            .collect(),
    })
}

fn cached_patch_reconstructs(
    old_cache: &CachedRenderBlocks,
    new_cache: &CachedRenderBlocks,
    start: usize,
    old_end: usize,
    new_end: usize,
) -> bool {
    if start > old_end
        || start > new_end
        || old_end > old_cache.blocks.len()
        || new_end > new_cache.blocks.len()
    {
        return false;
    }
    if old_cache.blocks[..start]
        .iter()
        .zip(&new_cache.blocks[..start])
        .any(|(old, new)| !same_cached_elements(old, new))
    {
        return false;
    }
    let old_suffix = &old_cache.blocks[old_end..];
    let new_suffix = &new_cache.blocks[new_end..];
    old_suffix.len() == new_suffix.len()
        && old_suffix
            .iter()
            .zip(new_suffix)
            .all(|(old, new)| same_cached_elements(old, new))
}

fn same_cached_elements(old: &CachedRenderBlock, new: &CachedRenderBlock) -> bool {
    Arc::ptr_eq(&old.elements, &new.elements) || old.elements == new.elements
}

fn subtree_contains_table(root: &Node, schema: &Schema) -> bool {
    let mut pending = vec![root];
    while let Some(node) = pending.pop() {
        if schema
            .node(node.node_type())
            .is_some_and(|spec| spec.table_role == Some(crate::tables::TableRole::Table))
        {
            return true;
        }
        if let Some(content) = node.content() {
            pending.extend(content.iter());
        }
    }
    false
}

fn changed_textblock_position(
    old: &Node,
    new: &Node,
    mut position: u32,
    schema: &Schema,
) -> Option<u32> {
    let (mut old, mut new) = (old, new);
    loop {
        if old.node_type() != new.node_type()
            || !crate::boundary::json_objects_equal_stack_safe(old.attrs(), new.attrs())
        {
            return None;
        }
        if schema
            .node(old.node_type())
            .is_some_and(|spec| matches!(spec.role, NodeRole::TextBlock))
        {
            if subtree_contains_table(old, schema) || subtree_contains_table(new, schema) {
                return None;
            }
            return position.checked_add(crate::tables::commands::NODE_OPENING_TOKENS);
        }
        if old.child_count() != new.child_count() {
            return None;
        }
        let mut changed = None;
        let mut child_pos = position.checked_add(crate::tables::commands::NODE_OPENING_TOKENS)?;
        for index in 0..old.child_count() {
            let old_child = old.child(index)?;
            let new_child = new.child(index)?;
            if !old_child.shares_storage_with(new_child) {
                if changed.is_some() {
                    return None;
                }
                changed = Some((old_child, new_child, child_pos));
            }
            child_pos = child_pos.checked_add(old_child.node_size())?;
        }
        (old, new, position) = changed?;
    }
}
