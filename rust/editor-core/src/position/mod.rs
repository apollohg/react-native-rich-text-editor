pub mod build;
pub mod delta_tree;
mod fuzz_tests;
mod storage;
pub mod update;

use smallvec::SmallVec;
use std::borrow::Cow;
use std::collections::HashSet;
use std::sync::Arc;
use storage::Blocks;

use crate::model::node::Node;
use crate::model::resolved_pos::ResolvedPos;
use crate::model::Document;
use crate::render;
use crate::render::InlineNodeRoles;
use crate::schema::Schema;

use delta_tree::DeltaTree;

const BLOCK_PATH_INLINE_CAPACITY: usize = 8;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum InlineNodeExit {
    Nearest,
    Before,
    After,
}

impl InlineNodeExit {
    pub(crate) fn for_endpoints(first: u32, second: u32) -> (Self, Self) {
        match first.cmp(&second) {
            std::cmp::Ordering::Equal => (Self::Nearest, Self::Nearest),
            std::cmp::Ordering::Less => (Self::Before, Self::After),
            std::cmp::Ordering::Greater => (Self::After, Self::Before),
        }
    }

    fn side(self, before: u32, after: u32, distance_before: u32, distance_after: u32) -> u32 {
        match self {
            Self::Before => before,
            Self::After => after,
            Self::Nearest if distance_before < distance_after => before,
            Self::Nearest => after,
        }
    }
}

#[derive(Clone, Copy)]
struct InlineNodeTypes<'a> {
    hard_breaks: &'a HashSet<String>,
    inline_content_nodes: &'a HashSet<String>,
}

impl InlineNodeRoles for InlineNodeTypes<'_> {
    fn is_hard_break(&self, node_type: &str) -> bool {
        self.hard_breaks.contains(node_type)
    }

    fn is_inline_content_node(&self, node_type: &str) -> bool {
        self.inline_content_nodes.contains(node_type)
    }
}

#[cfg(test)]
std::thread_local! {
    pub(crate) static DOCUMENT_BLOCK_LOOKUP_PROBES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// Maps one "rendered block" between doc positions and scalar offsets.
///
/// A block is either:
/// - A text block (e.g. paragraph) that directly contains inline content
/// - A block-level void node (e.g. horizontalRule) rendered as a placeholder
#[derive(Debug)]
pub struct BlockMapping {
    /// Doc position at the start of this block's content (after the open tag).
    /// For void blocks, this is the position of the void node itself.
    pub doc_start: u32,
    /// Doc position at the end of this block's content (before the close tag).
    /// For void blocks, this equals `doc_start`.
    pub doc_end: u32,
    /// Rendered-text scalar offset where this block begins.
    pub scalar_start: u32,
    /// Number of rendered scalars in this block's content.
    pub scalar_len: u32,
    /// Number of rendered scalars prepended ahead of the block content
    /// (for example list markers like "1. " or "• ").
    pub scalar_prefix_len: u32,
    /// Number of scalars for the separator after this block (0 for terminal).
    pub rendered_break_after: u32,
    /// Path from doc root to this block's node (child indices at each level).
    pub node_path: SmallVec<[u32; BLOCK_PATH_INLINE_CAPACITY]>,
    /// Whether this block maps a block-level void node instead of text content.
    pub is_void_block: bool,
}

#[cfg(test)]
std::thread_local! {
    static BLOCK_MAPPING_CLONES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

impl Clone for BlockMapping {
    fn clone(&self) -> Self {
        #[cfg(test)]
        BLOCK_MAPPING_CLONES.set(BLOCK_MAPPING_CLONES.get() + 1);
        Self {
            doc_start: self.doc_start,
            doc_end: self.doc_end,
            scalar_start: self.scalar_start,
            scalar_len: self.scalar_len,
            scalar_prefix_len: self.scalar_prefix_len,
            rendered_break_after: self.rendered_break_after,
            node_path: if self.node_path.spilled() {
                self.node_path.clone()
            } else {
                SmallVec::from_slice(&self.node_path)
            },
            is_void_block: self.is_void_block,
        }
    }
}

/// Bidirectional index for converting between doc positions and rendered-text
/// scalar offsets.
///
/// Doc positions are ProseMirror-style token offsets (including structural
/// open/close tokens). Rendered-text scalar offsets are the flat visible text
/// shown in the native text view.
#[derive(Debug, Clone)]
pub struct PositionMap {
    blocks: Blocks,
    prefix_deltas: DeltaTree,
    hard_break_node_types: Arc<HashSet<String>>,
    inline_content_node_types: Arc<HashSet<String>>,
}

impl PositionMap {
    /// Build a position map from a document.
    pub fn build(doc: &Document, schema: &Schema) -> Self {
        build::build_position_map(doc, schema)
    }

    /// Create from pre-built block mappings (used by the build module).
    pub(crate) fn from_blocks(blocks: Vec<BlockMapping>, schema: &Schema) -> Self {
        Self {
            blocks: Blocks::Dense(blocks),
            prefix_deltas: DeltaTree::empty(),
            hard_break_node_types: Arc::new(
                schema.hard_break_node_types().map(str::to_owned).collect(),
            ),
            inline_content_node_types: Arc::new(
                schema
                    .inline_content_node_types()
                    .map(str::to_owned)
                    .collect(),
            ),
        }
    }

    fn inline_node_types(&self) -> InlineNodeTypes<'_> {
        InlineNodeTypes {
            hard_breaks: &self.hard_break_node_types,
            inline_content_nodes: &self.inline_content_node_types,
        }
    }

    /// Number of blocks in the map.
    pub fn block_count(&self) -> usize {
        self.blocks.len()
    }

    /// Access a block mapping by index.
    pub fn block(&self, index: usize) -> Option<Cow<'_, BlockMapping>> {
        self.blocks.get(index)
    }

    /// Total rendered scalar count (sum of all block scalars + inter-block breaks).
    pub fn total_scalars(&self) -> u32 {
        if self.blocks.is_empty() {
            return 0;
        }
        let last = self.blocks.get(self.blocks.len() - 1).unwrap();
        let (_, sd) = self.prefix_deltas.accumulated_delta(self.blocks.len() - 1);
        let last_scalar_start = (last.scalar_start as i64 + sd as i64) as u32;
        last_scalar_start + last.scalar_prefix_len + last.scalar_len + last.rendered_break_after
    }

    /// Get the effective doc_start for a block, accounting for pending deltas.
    pub(crate) fn effective_doc_start(&self, block_idx: usize) -> u32 {
        let (doc_start, _, _) = self.blocks.offsets(block_idx).unwrap();
        let (dd, _) = self.prefix_deltas.accumulated_delta(block_idx);
        (doc_start as i64 + dd as i64) as u32
    }

    /// Get the effective doc_end for a block, accounting for pending deltas.
    pub(crate) fn effective_doc_end(&self, block_idx: usize) -> u32 {
        let (_, doc_end, _) = self.blocks.offsets(block_idx).unwrap();
        let (dd, _) = self.prefix_deltas.accumulated_delta(block_idx);
        (doc_end as i64 + dd as i64) as u32
    }

    /// Get the effective scalar_start for a block, accounting for pending deltas.
    pub(crate) fn effective_scalar_start(&self, block_idx: usize) -> u32 {
        let (_, _, scalar_start) = self.blocks.offsets(block_idx).unwrap();
        let (_, sd) = self.prefix_deltas.accumulated_delta(block_idx);
        (scalar_start as i64 + sd as i64) as u32
    }

    /// Convert a rendered-text scalar offset to a doc position.
    ///
    /// The scalar offset must be within `0..total_scalars()`. Offsets that
    /// fall on a block break are mapped to the end of the preceding block's
    /// content.
    pub fn scalar_to_doc(&self, scalar_offset: u32, doc: &Document) -> u32 {
        self.scalar_to_doc_exiting(scalar_offset, doc, InlineNodeExit::Nearest)
    }

    pub(crate) fn scalar_to_doc_exiting(
        &self,
        scalar_offset: u32,
        doc: &Document,
        exit: InlineNodeExit,
    ) -> u32 {
        self.scalar_to_doc_metered(scalar_offset, doc, exit, |_| true)
            .map(|(position, _)| position)
            .unwrap_or(0)
    }

    pub(crate) fn scalar_range_to_doc(
        &self,
        scalar_from: u32,
        scalar_to: u32,
        doc: &Document,
    ) -> (u32, u32) {
        (
            self.scalar_to_doc_exiting(scalar_from, doc, InlineNodeExit::Before),
            self.scalar_to_doc_exiting(scalar_to, doc, InlineNodeExit::After),
        )
    }

    pub(crate) fn exit_inline_node(
        &self,
        doc_pos: u32,
        doc: &Document,
        exit: InlineNodeExit,
    ) -> u32 {
        if !self.declares_inline_content_nodes() {
            return doc_pos;
        }
        self.find_block_for_doc_pos(doc_pos)
            .and_then(|block_idx| self.enclosing_inline_node_bounds(block_idx, doc_pos, doc))
            .map_or(doc_pos, |(before, after)| {
                exit.side(before, after, doc_pos - before, after - doc_pos)
            })
    }

    pub(crate) fn declares_inline_content_nodes(&self) -> bool {
        !self.inline_content_node_types.is_empty()
    }

    pub(crate) fn scalar_is_inside_inline_node(&self, scalar_offset: u32, doc: &Document) -> bool {
        if !self.declares_inline_content_nodes() {
            return false;
        }
        let before = self.scalar_to_doc_exiting(scalar_offset, doc, InlineNodeExit::Before);
        self.inline_content_node_at(before, doc)
            .and_then(|node| self.inline_content_node_scalar_len(node))
            .is_some_and(|node_scalars| {
                let node_start = self.doc_to_scalar(before, doc);
                node_start < scalar_offset
                    && scalar_offset < node_start.saturating_add(node_scalars)
            })
    }

    fn inline_content_node_at<'doc>(
        &self,
        doc_pos: u32,
        doc: &'doc Document,
    ) -> Option<&'doc Node> {
        let resolved = doc.resolve(doc_pos).ok()?;
        let mut child_start = 0u32;
        for child in resolved.parent(doc).content()?.iter() {
            if child_start == resolved.parent_offset {
                return self.is_inline_content_node(child).then_some(child);
            }
            if child_start > resolved.parent_offset {
                return None;
            }
            child_start = child_start.checked_add(child.node_size())?;
        }
        None
    }

    pub(crate) fn ranges_outside_inline_nodes(
        &self,
        from: u32,
        to: u32,
        doc: &Document,
    ) -> SmallVec<[(u32, u32); 1]> {
        let whole = SmallVec::from_buf([(from, to)]);
        if !self.declares_inline_content_nodes() {
            return whole;
        }
        let Ok(resolved) = doc.resolve(from) else {
            return whole;
        };
        let Some(content) = resolved.parent(doc).content() else {
            return whole;
        };
        let mut ranges = SmallVec::new();
        let mut start = from;
        let mut child_start = from - resolved.parent_offset;
        for child in content.iter() {
            if child_start >= to {
                break;
            }
            let child_end = child_start.saturating_add(child.node_size());
            if child_end > start && self.is_inline_content_node(child) {
                if child_start > start {
                    ranges.push((start, child_start));
                }
                start = child_end;
            }
            child_start = child_end;
        }
        if start < to {
            ranges.push((start, to));
        }
        ranges
    }

    pub(crate) fn is_inside_inline_node(
        &self,
        block_idx: usize,
        doc_pos: u32,
        doc: &Document,
    ) -> bool {
        self.declares_inline_content_nodes()
            && self
                .enclosing_inline_node_bounds(block_idx, doc_pos, doc)
                .is_some()
    }

    fn enclosing_inline_node_bounds(
        &self,
        block_idx: usize,
        doc_pos: u32,
        doc: &Document,
    ) -> Option<(u32, u32)> {
        let block = self.blocks.get(block_idx)?;
        if block.is_void_block {
            return None;
        }
        let mut child_start = self.effective_doc_start(block_idx);
        for child in doc.node_at(&block.node_path)?.content()?.iter() {
            if doc_pos <= child_start {
                return None;
            }
            let child_end = child_start.checked_add(child.node_size())?;
            if doc_pos < child_end {
                return self
                    .is_inline_content_node(child)
                    .then_some((child_start, child_end));
            }
            child_start = child_end;
        }
        None
    }

    pub(crate) fn block_range_for_path(&self, path: &[u32]) -> std::ops::Range<usize> {
        let start = self
            .blocks
            .partition_point(|block| block.node_path.as_slice() < path);
        let end = self.blocks.partition_point(|block| {
            block.node_path.as_slice() < path || block.node_path.starts_with(path)
        });
        start..end
    }

    pub(crate) fn block_range_for_root_children(
        &self,
        children: std::ops::Range<u32>,
    ) -> std::ops::Range<usize> {
        let blocks_before = |bound: u32| {
            self.blocks.partition_point(|block| {
                block.node_path.first().is_some_and(|first| *first < bound)
            })
        };
        blocks_before(children.start)..blocks_before(children.end)
    }

    pub(crate) fn block_doc_positions(
        &self,
        block_index: usize,
        doc: &Document,
    ) -> Option<Vec<u32>> {
        let block = self.block(block_index)?;
        let scalar_start = self.effective_scalar_start(block_index);
        let scalar_end = if block_index + 1 < self.block_count() {
            self.effective_scalar_start(block_index + 1)
        } else {
            self.total_scalars().checked_add(1)?
        };
        let doc_start = self.effective_doc_start(block_index);
        let mut node = doc.root();
        for &index in &block.node_path {
            node = node.child(usize::try_from(index).ok()?)?;
        }
        let mut positions = Vec::new();
        positions
            .try_reserve_exact(usize::try_from(scalar_end.checked_sub(scalar_start)?).ok()?)
            .ok()?;
        for scalar in scalar_start..scalar_end {
            let intra = scalar - scalar_start;
            let position = if block.is_void_block {
                doc_start.checked_add(u32::from(intra >= block.scalar_len))?
            } else if intra < block.scalar_prefix_len {
                doc_start
            } else {
                doc_start.checked_add(scalar_to_doc_intra_block_metered(
                    node,
                    intra - block.scalar_prefix_len,
                    self.inline_node_types(),
                    InlineNodeExit::Nearest,
                    &mut |_| true,
                )?)?
            };
            positions.push(position);
        }
        Some(positions)
    }

    pub(crate) fn scalar_to_doc_metered(
        &self,
        scalar_offset: u32,
        doc: &Document,
        exit: InlineNodeExit,
        mut consume: impl FnMut(usize) -> bool,
    ) -> Option<(u32, usize)> {
        if self.blocks.is_empty() {
            return Some((0, 0));
        }

        let mut lo = 0usize;
        let mut hi = self.blocks.len();
        while lo < hi {
            if !consume(1) {
                return None;
            }
            let mid = lo + (hi - lo) / 2;
            if self.effective_scalar_start(mid) <= scalar_offset {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        let block_idx = lo.saturating_sub(1);
        let block = self.blocks.get(block_idx).unwrap();
        let eff_scalar_start = self.effective_scalar_start(block_idx);
        let eff_doc_start = self.effective_doc_start(block_idx);

        if block.is_void_block {
            let visible_len = block.scalar_len;
            let intra_scalar = scalar_offset.saturating_sub(eff_scalar_start);
            return Some((
                if intra_scalar >= visible_len {
                    eff_doc_start.saturating_add(1)
                } else {
                    eff_doc_start
                },
                block_idx,
            ));
        }

        let intra_scalar = scalar_offset.saturating_sub(eff_scalar_start);
        if intra_scalar < block.scalar_prefix_len {
            return Some((eff_doc_start, block_idx));
        }
        let intra_scalar = intra_scalar - block.scalar_prefix_len;

        let mut block_node = Some(doc.root());
        for &index in &block.node_path {
            if !consume(1) {
                return None;
            }
            block_node = block_node?.child(usize::try_from(index).ok()?);
        }
        let doc_intra_offset = match block_node {
            Some(node) => scalar_to_doc_intra_block_metered(
                node,
                intra_scalar,
                self.inline_node_types(),
                exit,
                &mut consume,
            )?,
            None => intra_scalar, // fallback: assume 1:1 mapping
        };

        eff_doc_start
            .checked_add(doc_intra_offset)
            .map(|position| (position, block_idx))
    }

    /// Convert a doc position to a rendered-text scalar offset.
    ///
    /// If the position falls on a structural token (between blocks), it is
    /// snapped to the nearest cursorable position.
    pub fn doc_to_scalar(&self, doc_pos: u32, doc: &Document) -> u32 {
        if self.blocks.is_empty() {
            return 0;
        }

        match self.find_block_for_doc_pos(doc_pos) {
            Some(block_idx) => {
                let eff_doc_start = self.effective_doc_start(block_idx);
                let eff_doc_end = self.effective_doc_end(block_idx);
                let eff_scalar_start = self.effective_scalar_start(block_idx);
                let block = self.blocks.get(block_idx).unwrap();

                if block.is_void_block {
                    if doc_pos <= eff_doc_start {
                        return eff_scalar_start;
                    }
                    return eff_scalar_start + block.scalar_len;
                }

                if block.doc_start == block.doc_end && block.scalar_len > 0 {
                    if doc_pos < eff_doc_start {
                        return eff_scalar_start + block.scalar_prefix_len;
                    }
                    return eff_scalar_start + block.scalar_prefix_len + block.scalar_len;
                }

                if doc_pos < eff_doc_start {
                    return eff_scalar_start + block.scalar_prefix_len;
                }

                if doc_pos > eff_doc_end {
                    return eff_scalar_start + block.scalar_prefix_len + block.scalar_len;
                }

                let intra_doc = doc_pos - eff_doc_start;
                let block_node = doc.node_at(&block.node_path);
                let intra_scalar = match block_node {
                    Some(node) => {
                        doc_to_scalar_intra_block(node, intra_doc, self.inline_node_types())
                    }
                    None => intra_doc, // fallback
                };

                eff_scalar_start + block.scalar_prefix_len + intra_scalar
            }
            None => self.total_scalars(),
        }
    }

    /// Resolve a doc position to a `ResolvedPos` using the underlying document.
    #[allow(dead_code)]
    pub fn resolve(&self, doc_pos: u32, doc: &Document) -> Result<ResolvedPos, String> {
        doc.resolve(doc_pos)
    }

    /// Snap a doc position to the nearest cursorable position.
    ///
    /// - If inside text content: already cursorable, return as-is.
    /// - If on a structural token (node open/close): snap to nearest content.
    ///   - Node open tag: snap to first content position inside the node.
    ///   - Node close tag: snap to last content position inside the node.
    ///   - Between blocks: snap to start of next block's content, or end of
    ///     previous block's content.
    pub(crate) fn normalize_cursor_pos(
        &self,
        doc_pos: u32,
        doc: &Document,
        exit: InlineNodeExit,
    ) -> u32 {
        self.exit_inline_node(self.snap_to_block_content(doc_pos), doc, exit)
    }

    fn snap_to_block_content(&self, doc_pos: u32) -> u32 {
        if self.blocks.is_empty() {
            return 0;
        }

        let last_idx = self.blocks.len() - 1;

        if let Some(block_idx) = self.find_block_for_doc_pos(doc_pos) {
            let eff_doc_start = self.effective_doc_start(block_idx);
            let eff_doc_end = self.effective_doc_end(block_idx);
            let block = self.blocks.get(block_idx).unwrap();

            if block.doc_start == block.doc_end {
                return eff_doc_start;
            }

            if doc_pos >= eff_doc_start && doc_pos <= eff_doc_end {
                return doc_pos;
            }

            if doc_pos < eff_doc_start {
                return eff_doc_start;
            }

            return eff_doc_end;
        }

        self.effective_doc_end(last_idx)
    }

    pub(crate) fn forward_cursor_pos(&self, doc_pos: u32, doc: &Document) -> u32 {
        let snapped = self.snap_to_block_content(doc_pos);
        if snapped == doc_pos {
            return self.exit_inline_node(doc_pos, doc, InlineNodeExit::After);
        }
        self.next_block_start(doc_pos)
            .or_else(|| self.previous_block_end(doc_pos))
            .unwrap_or(snapped)
    }

    pub(crate) fn backward_cursor_pos(&self, doc_pos: u32, doc: &Document) -> u32 {
        let snapped = self.snap_to_block_content(doc_pos);
        if snapped == doc_pos {
            return self.exit_inline_node(doc_pos, doc, InlineNodeExit::Before);
        }
        self.previous_block_end(doc_pos)
            .or_else(|| self.next_block_start(doc_pos))
            .unwrap_or(snapped)
    }

    fn next_block_start(&self, doc_pos: u32) -> Option<u32> {
        (0..self.blocks.len())
            .map(|block_idx| self.effective_doc_start(block_idx))
            .find(|start| *start >= doc_pos)
    }

    fn previous_block_end(&self, doc_pos: u32) -> Option<u32> {
        (0..self.blocks.len())
            .rev()
            .map(|block_idx| self.effective_doc_end(block_idx))
            .find(|end| *end <= doc_pos)
    }

    /// Find the containing or nearest block, preserving zero-width block boundaries.
    pub(crate) fn find_block_for_doc_pos(&self, doc_pos: u32) -> Option<usize> {
        let mut lo = 0usize;
        let mut hi = self.blocks.len();
        while lo < hi {
            #[cfg(test)]
            DOCUMENT_BLOCK_LOOKUP_PROBES.set(DOCUMENT_BLOCK_LOOKUP_PROBES.get() + 1);
            let mid = lo + (hi - lo) / 2;
            if self.effective_doc_end(mid) < doc_pos {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        let Some(block) = self.blocks.get(lo) else {
            return lo.checked_sub(1);
        };
        let start = self.effective_doc_start(lo);
        if doc_pos >= start {
            return Some(lo);
        }
        let previous = lo.checked_sub(1);
        // Empty paragraphs share the existing zero-width boundary behavior.
        if block.doc_start == block.doc_end {
            return previous;
        }
        if let Some(previous) = previous {
            if doc_pos - self.effective_doc_end(previous) <= start - doc_pos {
                return Some(previous);
            }
        }
        Some(lo)
    }

    #[cfg(test)]
    pub fn blocks(
        &self,
    ) -> impl ExactSizeIterator<Item = Cow<'_, BlockMapping>> + DoubleEndedIterator {
        self.blocks.iter()
    }

    pub(crate) fn block_path(&self, index: usize) -> Option<&[u32]> {
        self.blocks.path(index)
    }

    pub(crate) fn block_partition_point(
        &self,
        predicate: impl FnMut(&BlockMapping) -> bool,
    ) -> usize {
        self.blocks.partition_point(predicate)
    }

    /// Rendered scalar width of an inline void in this map's schema domain.
    /// Localized derived indexes use this while streaming a block once.
    pub(crate) fn inline_void_scalar_len(&self, node: &Node) -> Option<u32> {
        node.is_void()
            .then(|| inline_void_visible_scalar_len(node, &self.hard_break_node_types))
    }

    pub(crate) fn is_inline_content_node(&self, node: &Node) -> bool {
        node.is_element() && self.inline_content_node_types.contains(node.node_type())
    }

    pub(crate) fn inline_content_node_scalar_len(&self, node: &Node) -> Option<u32> {
        self.is_inline_content_node(node)
            .then(|| render::inline_content_node_scalar_len(node, &self.inline_node_types()))
    }

    pub(crate) fn has_effective_stored_bounds(&self) -> bool {
        self.prefix_deltas.is_empty()
    }

    /// Upper bound for heap allocations produced by cloning this map into a
    /// history snapshot. Source capacities bound the corresponding clone
    /// requests; spilled `SmallVec` paths are charged individually.
    pub(crate) fn history_snapshot_clone_retained_bytes(&self) -> Option<usize> {
        let block_bytes = self
            .blocks
            .capacity()
            .checked_mul(std::mem::size_of::<BlockMapping>())?;
        let spilled_path_bytes = self.blocks.spilled_path_bytes()?;

        block_bytes
            .checked_add(spilled_path_bytes)?
            .checked_add(self.prefix_deltas.history_snapshot_clone_retained_bytes()?)?
            .checked_add(node_type_set_clone_retained_bytes(
                &self.hard_break_node_types,
            )?)?
            .checked_add(node_type_set_clone_retained_bytes(
                &self.inline_content_node_types,
            )?)
    }
}

fn node_type_set_clone_retained_bytes(node_types: &HashSet<String>) -> Option<usize> {
    let capacity = node_types.capacity();
    let bucket_count_bound = if capacity == 0 {
        0
    } else {
        // `HashSet::capacity()` reports the element capacity at its load
        // factor. Twice that capacity plus one bounds both buckets and the
        // trailing control group without relying on hashbrown internals.
        capacity.checked_mul(2)?.checked_add(1)?
    };
    // A bucket stores one String plus control metadata. One usize of
    // control charge per bucket also covers the trailing SIMD control
    // group used by the standard hash-table implementation.
    let table_bytes = bucket_count_bound
        .checked_mul(std::mem::size_of::<String>().checked_add(std::mem::size_of::<usize>())?)?;
    let string_bytes = node_types
        .iter()
        .try_fold(0usize, |total, value| total.checked_add(value.capacity()))?;
    table_bytes.checked_add(string_bytes)
}

/// Walk a text block node's content and convert a scalar offset to a doc
/// token offset within the block.
///
/// Text nodes: 1 scalar = 1 doc token (both count Unicode scalars).
/// Void nodes: 1 scalar (placeholder) = 1 doc token.
fn scalar_to_doc_intra_block_metered(
    block_node: &Node,
    scalar_offset: u32,
    types: InlineNodeTypes<'_>,
    exit: InlineNodeExit,
    consume: &mut impl FnMut(usize) -> bool,
) -> Option<u32> {
    let content = block_node.content()?;

    let mut scalars_consumed: u32 = 0;
    let mut doc_offset: u32 = 0;

    for child in content.iter() {
        if !consume(1) {
            return None;
        }
        if child.is_text() {
            if !consume(child.text_str()?.len()) {
                return None;
            }
            let text_scalars = child.node_size();
            if scalars_consumed.checked_add(text_scalars)? > scalar_offset {
                let remaining = scalar_offset - scalars_consumed;
                return doc_offset.checked_add(remaining);
            }
            scalars_consumed = scalars_consumed.checked_add(text_scalars)?;
            doc_offset = doc_offset.checked_add(text_scalars)?;
        } else if child.is_void() {
            if !consume(inline_void_render_work(child)?) {
                return None;
            }
            let visible_len = inline_void_visible_scalar_len(child, types.hard_breaks);
            if scalars_consumed.checked_add(visible_len)? > scalar_offset {
                return Some(doc_offset);
            }
            scalars_consumed = scalars_consumed.checked_add(visible_len)?;
            doc_offset = doc_offset.checked_add(1)?; // void = 1 doc token
        } else if types.is_inline_content_node(child.node_type()) {
            consume_inline_content_node_work(child, types, consume)?;
            let node_scalars = render::inline_content_node_scalar_len(child, &types);
            let scalars_after = scalars_consumed.checked_add(node_scalars)?;
            let doc_after = doc_offset.checked_add(child.node_size())?;
            if scalars_after > scalar_offset {
                let scalars_inside = scalar_offset - scalars_consumed;
                return Some(if scalars_inside == 0 {
                    doc_offset
                } else {
                    exit.side(
                        doc_offset,
                        doc_after,
                        scalars_inside,
                        scalars_after - scalar_offset,
                    )
                });
            }
            scalars_consumed = scalars_after;
            doc_offset = doc_after;
        } else {
            doc_offset = doc_offset.checked_add(child.node_size())?;
        }
    }

    Some(doc_offset)
}

fn consume_inline_content_node_work(
    node: &Node,
    types: InlineNodeTypes<'_>,
    consume: &mut impl FnMut(usize) -> bool,
) -> Option<()> {
    for inline in render::flattened_inline_content(node, &types) {
        let work = match inline.kind {
            render::FlattenedInlineKind::Text => inline.node.text_str()?.len(),
            render::FlattenedInlineKind::HardBreak | render::FlattenedInlineKind::Void => {
                inline_void_render_work(inline.node)?
            }
        };
        if !consume(1) || !consume(work) {
            return None;
        }
    }
    Some(())
}

fn inline_void_render_work(node: &Node) -> Option<usize> {
    let label_len = render::inline_atom_label_text(node.node_type(), node.attrs()).len();
    let trigger_len = if node.node_type() == "mention" {
        node.attrs()
            .get("mentionSuggestionChar")
            .and_then(serde_json::Value::as_str)
            .map(str::len)
            .unwrap_or(0)
    } else {
        0
    };
    node.node_type()
        .len()
        .checked_add(label_len)?
        .checked_add(trigger_len)?
        .checked_add(1)
}

/// Walk a text block node's content and convert a doc token offset to a
/// scalar offset within the block.
///
/// Mirrors `scalar_to_doc_intra_block_metered` in reverse.
fn doc_to_scalar_intra_block(
    block_node: &Node,
    doc_offset: u32,
    types: InlineNodeTypes<'_>,
) -> u32 {
    let content = match block_node.content() {
        Some(c) => c,
        None => return doc_offset,
    };

    let mut doc_consumed: u32 = 0;
    let mut scalar_offset: u32 = 0;

    for child in content.iter() {
        if child.is_text() {
            let text_size = child.node_size();
            if doc_consumed + text_size > doc_offset {
                let remaining = doc_offset - doc_consumed;
                return scalar_offset + remaining;
            }
            doc_consumed += text_size;
            scalar_offset += text_size;
        } else if child.is_void() {
            if doc_consumed + 1 > doc_offset {
                return scalar_offset;
            }
            doc_consumed += 1;
            scalar_offset += inline_void_visible_scalar_len(child, types.hard_breaks);
        } else {
            let node_size = child.node_size();
            let is_inline_content_node = types.is_inline_content_node(child.node_type());
            if doc_consumed + node_size > doc_offset {
                if is_inline_content_node {
                    scalar_offset += inline_content_node_offset_to_scalar(
                        child,
                        doc_offset - doc_consumed,
                        types,
                    );
                }
                return scalar_offset;
            }
            doc_consumed += node_size;
            if is_inline_content_node {
                scalar_offset += render::inline_content_node_scalar_len(child, &types);
            }
        }
    }

    scalar_offset
}

fn inline_content_node_offset_to_scalar(
    node: &Node,
    node_offset: u32,
    types: InlineNodeTypes<'_>,
) -> u32 {
    let Some(content_offset) = node_offset.checked_sub(render::INLINE_NODE_TOKEN_SIZE) else {
        return 0;
    };
    let mut scalars = render::inline_node_edge_scalar_len(render::INLINE_NODE_START_EDGE);
    for inline in render::flattened_inline_content(node, &types) {
        if content_offset <= inline.content_offset {
            break;
        }
        let entered = content_offset - inline.content_offset;
        scalars += match inline.kind {
            render::FlattenedInlineKind::Text => entered.min(inline.node.node_size()),
            render::FlattenedInlineKind::HardBreak | render::FlattenedInlineKind::Void => {
                inline.scalar_len()
            }
        };
    }
    scalars
}

fn inline_void_visible_scalar_len(node: &Node, hard_break_node_types: &HashSet<String>) -> u32 {
    let label = render::inline_atom_label(node.node_type(), node.attrs());
    render::inline_node_visible_scalar_len(
        node.node_type(),
        Some(label.as_str()),
        hard_break_node_types.contains(node.node_type()),
    )
}

#[cfg(test)]
mod retained_size_tests {
    use smallvec::smallvec;

    use super::{BlockMapping, PositionMap, BLOCK_PATH_INLINE_CAPACITY};
    use crate::schema::presets::tiptap_schema;

    fn block(path: smallvec::SmallVec<[u32; BLOCK_PATH_INLINE_CAPACITY]>) -> BlockMapping {
        BlockMapping {
            doc_start: 0,
            doc_end: 0,
            scalar_start: 0,
            scalar_len: 0,
            scalar_prefix_len: 0,
            rendered_break_after: 0,
            node_path: path,
            is_void_block: false,
        }
    }

    #[test]
    fn block_clone_preserves_inline_and_spilled_storage_and_independence() {
        const DEEP_PATH: usize = 128;
        for depth in (0..=16).chain(std::iter::once(DEEP_PATH)) {
            for force_spill in [false, true] {
                let mut source = block((0..depth as u32).collect());
                if force_spill {
                    source.node_path.reserve(DEEP_PATH);
                }
                source.doc_start = 2;
                source.doc_end = 7;
                source.scalar_start = 11;
                source.scalar_len = 5;
                source.scalar_prefix_len = 3;
                source.rendered_break_after = 1;
                source.is_void_block = true;
                let expected_path = source.node_path.clone();
                let copy = source.clone();
                assert_eq!(format!("{copy:?}"), format!("{source:?}"));
                assert_eq!(
                    copy.node_path.capacity(),
                    expected_path.capacity(),
                    "depth={depth}, forced={force_spill}"
                );
                assert_eq!(copy.node_path.spilled(), expected_path.spilled());
                source.node_path.clear();
                source.node_path.push(u32::MAX);
                assert_eq!(copy.node_path, expected_path, "cloned paths must not alias");
            }
        }
    }

    #[test]
    fn history_snapshot_clone_charge_scales_with_summed_spilled_path_depth() {
        let schema = tiptap_schema();
        let shallow =
            PositionMap::from_blocks(vec![block(smallvec![0, 0, 0, 0, 0, 0, 0, 0]); 24], &schema);
        let deep_blocks = (9..=32)
            .map(|depth| block(smallvec::SmallVec::from_vec(vec![0; depth])))
            .collect::<Vec<_>>();
        let summed_spilled_capacity = deep_blocks
            .iter()
            .map(|block| block.node_path.capacity())
            .sum::<usize>();
        let deep = PositionMap::from_blocks(deep_blocks, &schema);

        let shallow_bytes = shallow.history_snapshot_clone_retained_bytes().unwrap();
        let deep_bytes = deep.history_snapshot_clone_retained_bytes().unwrap();
        let spilled_path_bytes = summed_spilled_capacity * std::mem::size_of::<u32>();

        assert!(deep_bytes >= shallow_bytes.saturating_add(spilled_path_bytes));
    }
}
