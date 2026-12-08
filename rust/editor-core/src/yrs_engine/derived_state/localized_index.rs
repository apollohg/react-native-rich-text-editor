use super::history_snapshot::arc_allocation_bound;
use super::insert_admission::LocalizedTextblockEditAdmission;
#[cfg(test)]
use super::observability::{
    forced_localized_index_allocation_stage, LocalizedIndexAllocationStage,
    FORCE_LOCALIZED_INDEX_ALLOCATION_FAILURE, FORCE_LOCALIZED_INDEX_BUDGET,
    LOCALIZED_INDEX_BUILD_COUNT, LOCALIZED_INDEX_BUILD_VISITS, LOCALIZED_INDEX_LOOKUP_COMPARISONS,
    LOCALIZED_INDEX_PATH_HOPS,
};
use super::validation::DocumentValidationCertificate;
use crate::boundary::ResourceLimits;
use crate::model::{Document, Mark};
use crate::position::build::{classify_position_block, PositionBlockKind};
use crate::position::PositionMap;
use crate::schema::Schema;
use crate::yrs_engine::canonical::CanonicalArtifact;
use sha2::Digest;
use std::sync::Arc;

#[cfg(test)]
thread_local! {
    static CARRIED_LEAF_COPIES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

pub(super) const LEAVES_MEETING_AT_A_POSITION: usize = 2;

/// A rendered text leaf identity and its exact document/scalar/UTF-16 ranges.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct LocalizedTextLeafCertificate {
    pub(super) block_index: usize,
    pub(super) child_ordinal: u32,
    pub(super) doc_start: u32,
    pub(super) doc_end: u32,
    pub(super) scalar_start: u32,
    pub(super) scalar_end: u32,
    pub(super) utf16_start: u32,
    pub(super) utf16_end: u32,
    pub(super) text_sha256: [u8; 32],
    pub(super) text_scalars: u32,
    pub(super) text_utf16: u32,
    pub(super) text_utf8_bytes: usize,
    pub(super) marks_sha256: [u8; 32],
}

#[allow(dead_code)]
impl LocalizedTextLeafCertificate {
    pub(crate) fn doc_start(&self) -> u32 {
        self.doc_start
    }

    pub(crate) fn doc_end(&self) -> u32 {
        self.doc_end
    }

    pub(super) fn resolve<'a>(
        &self,
        document: &'a Document,
        position_map: &PositionMap,
    ) -> Option<&'a crate::model::Node> {
        let block = position_map.block(self.block_index)?;
        document
            .node_at(&block.node_path)?
            .content()?
            .child(usize::try_from(self.child_ordinal).ok()?)
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
struct LeafOffsets {
    document: u32,
    scalar: u32,
    utf16: u32,
}

impl LeafOffsets {
    fn checked_add(self, other: Self) -> Option<Self> {
        Some(Self {
            document: self.document.checked_add(other.document)?,
            scalar: self.scalar.checked_add(other.scalar)?,
            utf16: self.utf16.checked_add(other.utf16)?,
        })
    }

    fn include(&mut self, leaf: &LocalizedTextLeafCertificate) {
        self.document = self.document.max(leaf.doc_start).max(leaf.doc_end);
        self.scalar = self.scalar.max(leaf.scalar_start).max(leaf.scalar_end);
        self.utf16 = self.utf16.max(leaf.utf16_start).max(leaf.utf16_end);
    }

    fn apply(self, mut leaf: LocalizedTextLeafCertificate) -> Option<LocalizedTextLeafCertificate> {
        leaf.doc_start = leaf.doc_start.checked_add(self.document)?;
        leaf.doc_end = leaf.doc_end.checked_add(self.document)?;
        leaf.scalar_start = leaf.scalar_start.checked_add(self.scalar)?;
        leaf.scalar_end = leaf.scalar_end.checked_add(self.scalar)?;
        leaf.utf16_start = leaf.utf16_start.checked_add(self.utf16)?;
        leaf.utf16_end = leaf.utf16_end.checked_add(self.utf16)?;
        Some(leaf)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct LocalizedLeafOverlay {
    // The shared allocation omits the inline target and owns no prior index or artifact.
    base: Arc<Vec<LocalizedTextLeafCertificate>>,
    target: usize,
    leaf: LocalizedTextLeafCertificate,
    offsets: LeafOffsets,
    suffix_maxima: Option<LeafOffsets>,
}

impl LocalizedLeafOverlay {
    fn heap_bytes(&self) -> Option<usize> {
        self.base
            .capacity()
            .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?
            .checked_add(arc_allocation_bound(std::mem::size_of::<
                Vec<LocalizedTextLeafCertificate>,
            >())?)
    }
}

#[derive(Debug, Eq)]
#[cfg_attr(test, derive(Clone))]
pub(crate) struct LocalizedTextLeafIndex {
    pub(super) leaves: Vec<LocalizedTextLeafCertificate>,
    overlay: Option<LocalizedLeafOverlay>,
    pub(super) schema_fingerprint: Arc<str>,
    pub(super) canonical_artifact: CanonicalArtifact,
    pub(super) canonical_fingerprint: [u8; 32],
    pub(super) canonical_fingerprint_materialized: bool,
    pub(super) document_revision: u64,
    pub(super) retained_bytes: usize,
}

impl PartialEq for LocalizedTextLeafIndex {
    fn eq(&self, other: &Self) -> bool {
        self.schema_fingerprint == other.schema_fingerprint
            && self.canonical_artifact == other.canonical_artifact
            && self.canonical_fingerprint == other.canonical_fingerprint
            && self.canonical_fingerprint_materialized == other.canonical_fingerprint_materialized
            && self.document_revision == other.document_revision
            && self.retained_bytes == other.retained_bytes
            && self.leaf_count() == other.leaf_count()
            && (0..self.leaf_count()).all(|index| self.leaf(index) == other.leaf(index))
    }
}

#[allow(dead_code)]
impl LocalizedTextLeafIndex {
    pub(super) fn build(
        document: &Document,
        position_map: &PositionMap,
        rendered_text: &str,
        validation: &DocumentValidationCertificate,
        resource_limits: &ResourceLimits,
        schema: &Schema,
    ) -> Option<Self> {
        #[cfg(test)]
        LOCALIZED_INDEX_BUILD_COUNT.set(LOCALIZED_INDEX_BUILD_COUNT.get().saturating_add(1));
        #[cfg(test)]
        if FORCE_LOCALIZED_INDEX_ALLOCATION_FAILURE.get() {
            return None;
        }
        if !position_map.has_effective_stored_bounds() {
            return None;
        }
        let cache_budget = resource_limits.max_input_bytes;
        #[cfg(test)]
        let cache_budget = FORCE_LOCALIZED_INDEX_BUDGET.get().unwrap_or(cache_budget);
        let path_bytes = validation
            .stats
            .max_depth
            .checked_mul(std::mem::size_of::<u32>())?;
        let leaf_budget = cache_budget.checked_sub(path_bytes)?;
        let leaf_size = std::mem::size_of::<LocalizedTextLeafCertificate>();
        let max_leaf_capacity = leaf_budget.checked_div(leaf_size)?;
        let initial_leaf_capacity = position_map
            .block_count()
            .min(resource_limits.max_document_nodes)
            .min(max_leaf_capacity);
        let mut leaves = Vec::new();
        #[cfg(test)]
        if forced_localized_index_allocation_stage(
            LocalizedIndexAllocationStage::InitialLeafCapacity,
        ) {
            return None;
        }
        leaves.try_reserve_exact(initial_leaf_capacity).ok()?;
        let initial_leaf_capacity_bytes = leaves.capacity().checked_mul(leaf_size)?;
        if initial_leaf_capacity_bytes > leaf_budget {
            return None;
        }
        let mut rendered_cursor = RenderedCursor::new(rendered_text);
        let mut retained_bytes = initial_leaf_capacity_bytes;
        let mut path = Vec::new();
        #[cfg(test)]
        if forced_localized_index_allocation_stage(LocalizedIndexAllocationStage::TraversalPath) {
            return None;
        }
        path.try_reserve_exact(validation.stats.max_depth).ok()?;
        let path_capacity_bytes = path.capacity().checked_mul(std::mem::size_of::<u32>())?;
        if path_capacity_bytes.checked_add(retained_bytes)? > cache_budget {
            return None;
        }
        let mut next_block_index = 0usize;
        collect_localized_index_streamed(
            document.root(),
            &mut path,
            position_map,
            schema,
            0,
            &mut next_block_index,
            &mut leaves,
            &mut rendered_cursor,
            &mut retained_bytes,
            cache_budget,
            path_capacity_bytes,
        )?;
        if next_block_index != position_map.block_count() {
            return None;
        }
        Some(Self {
            leaves,
            overlay: None,
            schema_fingerprint: Arc::clone(&validation.schema_fingerprint),
            canonical_artifact: validation.canonical_artifact.clone(),
            canonical_fingerprint: validation.canonical_fingerprint,
            canonical_fingerprint_materialized: validation.canonical_fingerprint_materialized,
            document_revision: validation.document_revision,
            retained_bytes,
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn splice_root_window(
        &self,
        previous_document: &Document,
        previous_position_map: &PositionMap,
        previous_rendered_text: &str,
        document: &Document,
        position_map: &PositionMap,
        rendered_text: &str,
        validation: &DocumentValidationCertificate,
        resource_limits: &ResourceLimits,
        schema: &Schema,
    ) -> Option<Self> {
        if !position_map.has_effective_stored_bounds()
            || !previous_position_map.has_effective_stored_bounds()
        {
            return None;
        }
        let window = super::RootChildWindow::between(previous_document.root(), document.root())?;
        let child_bound = |child: usize| u32::try_from(child).ok();
        let prefix_blocks = position_map
            .block_range_for_root_children(0..child_bound(window.from())?)
            .end;
        let old_window_end = previous_position_map
            .block_range_for_root_children(
                child_bound(window.from())?..child_bound(window.old_to())?,
            )
            .end;
        let new_window_end = position_map
            .block_range_for_root_children(
                child_bound(window.from())?..child_bound(window.new_to())?,
            )
            .end;
        let suffix_blocks = previous_position_map
            .block_count()
            .checked_sub(old_window_end)?;
        if previous_position_map
            .block_range_for_root_children(0..child_bound(window.from())?)
            .end
            != prefix_blocks
            || position_map.block_count().checked_sub(new_window_end)? != suffix_blocks
        {
            return None;
        }
        let prefix_leaves = self.partition_point(|leaf| leaf.block_index < prefix_blocks)?;
        let suffix_leaves = self.partition_point(|leaf| leaf.block_index < old_window_end)?;
        let cache_budget = resource_limits.max_input_bytes;
        let path_capacity_bytes = validation
            .stats
            .max_depth
            .checked_mul(std::mem::size_of::<u32>())?;
        let window_start_scalar = match prefix_blocks.checked_sub(1) {
            Some(last_prefix) => {
                let block = position_map.block(last_prefix)?;
                position_map
                    .effective_scalar_start(last_prefix)
                    .checked_add(block.scalar_prefix_len)?
                    .checked_add(block.scalar_len)?
            }
            None => 0,
        };
        let (window_start_byte, window_start_utf16) =
            crate::yrs_engine::scalar_offset_to_byte_and_utf16(rendered_text, window_start_scalar)?;
        let mut rendered_cursor = RenderedCursor {
            characters: rendered_text.get(window_start_byte..)?.chars(),
            scalar: window_start_scalar,
            utf16: window_start_utf16,
        };
        let mut window_leaves = Vec::new();
        let mut window_retained_bytes = 0usize;
        let mut path = Vec::new();
        path.try_reserve_exact(validation.stats.max_depth).ok()?;
        let mut next_block_index = prefix_blocks;
        let root = document.root().content()?;
        let mut child_doc_offset = root
            .iter()
            .take(window.from())
            .try_fold(0u32, |offset, child| offset.checked_add(child.node_size()))?;
        for (child_index, child) in root
            .iter()
            .enumerate()
            .take(window.new_to())
            .skip(window.from())
        {
            path.push(u32::try_from(child_index).ok()?);
            collect_localized_index_streamed(
                child,
                &mut path,
                position_map,
                schema,
                if child.is_element() {
                    child_doc_offset.checked_add(1)?
                } else {
                    child_doc_offset
                },
                &mut next_block_index,
                &mut window_leaves,
                &mut rendered_cursor,
                &mut window_retained_bytes,
                cache_budget,
                path_capacity_bytes,
            )?;
            path.pop()?;
            child_doc_offset = child_doc_offset.checked_add(child.node_size())?;
        }
        if next_block_index != new_window_end {
            return None;
        }
        let offsets = if suffix_leaves < self.leaf_count() {
            let utf16_at = |text: &str, scalar: u32| {
                crate::yrs_engine::scalar_offset_to_byte_and_utf16(text, scalar)
                    .map(|(_, utf16)| i64::from(utf16))
            };
            let new_suffix = position_map.effective_scalar_start(new_window_end);
            let old_suffix = previous_position_map.effective_scalar_start(old_window_end);
            Some((
                i64::try_from(new_window_end).ok()? - i64::try_from(old_window_end).ok()?,
                i64::from(position_map.effective_doc_start(new_window_end))
                    - i64::from(previous_position_map.effective_doc_start(old_window_end)),
                i64::from(new_suffix) - i64::from(old_suffix),
                utf16_at(rendered_text, new_suffix)?
                    - utf16_at(previous_rendered_text, old_suffix)?,
            ))
        } else {
            None
        };
        let leaf_count = prefix_leaves
            .checked_add(window_leaves.len())?
            .checked_add(self.leaf_count().checked_sub(suffix_leaves)?)?;
        let mut leaves = Vec::new();
        leaves.try_reserve_exact(leaf_count).ok()?;
        let retained_bytes = leaves
            .capacity()
            .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        if path_capacity_bytes.checked_add(retained_bytes)? > cache_budget {
            return None;
        }
        self.copy_leaves(0..prefix_leaves, &mut leaves)?;
        leaves.extend_from_slice(&window_leaves);
        if let Some((blocks, document_shift, scalar_shift, utf16_shift)) = offsets {
            let shift = |value: u32, delta: i64| u32::try_from(i64::from(value) + delta).ok();
            for index in suffix_leaves..self.leaf_count() {
                let mut leaf = self.leaf(index)?;
                leaf.block_index =
                    usize::try_from(i64::try_from(leaf.block_index).ok()? + blocks).ok()?;
                leaf.doc_start = shift(leaf.doc_start, document_shift)?;
                leaf.doc_end = shift(leaf.doc_end, document_shift)?;
                leaf.scalar_start = shift(leaf.scalar_start, scalar_shift)?;
                leaf.scalar_end = shift(leaf.scalar_end, scalar_shift)?;
                leaf.utf16_start = shift(leaf.utf16_start, utf16_shift)?;
                leaf.utf16_end = shift(leaf.utf16_end, utf16_shift)?;
                leaves.push(leaf);
            }
        }
        Some(Self {
            leaves,
            overlay: None,
            schema_fingerprint: Arc::clone(&validation.schema_fingerprint),
            canonical_artifact: validation.canonical_artifact.clone(),
            canonical_fingerprint: validation.canonical_fingerprint,
            canonical_fingerprint_materialized: validation.canonical_fingerprint_materialized,
            document_revision: validation.document_revision,
            retained_bytes,
        })
    }

    #[cfg(test)]
    pub(crate) fn take_carried_leaf_copies_for_test() -> usize {
        CARRIED_LEAF_COPIES.replace(0)
    }

    pub(crate) fn leaf_count(&self) -> usize {
        self.overlay
            .as_ref()
            .map_or(self.leaves.len(), |overlay| overlay.base.len() + 1)
    }

    pub(crate) fn leaf(&self, index: usize) -> Option<LocalizedTextLeafCertificate> {
        let Some(overlay) = &self.overlay else {
            return self.leaves.get(index).copied();
        };
        if index == overlay.target {
            return Some(overlay.leaf);
        }
        if index < overlay.target {
            return overlay.base.get(index).copied();
        }
        overlay
            .offsets
            .apply(*overlay.base.get(index.checked_sub(1)?)?)
    }

    #[cfg(test)]
    pub(crate) fn leaves(&self) -> Vec<LocalizedTextLeafCertificate> {
        (0..self.leaf_count())
            .map(|index| self.leaf(index).unwrap())
            .collect()
    }

    fn partition_point(
        &self,
        predicate: impl Fn(LocalizedTextLeafCertificate) -> bool,
    ) -> Option<usize> {
        let (mut left, mut right) = (0, self.leaf_count());
        while left < right {
            let middle = left + (right - left) / 2;
            if predicate(self.leaf(middle)?) {
                left = middle + 1;
            } else {
                right = middle;
            }
        }
        Some(left)
    }

    pub(super) fn leaf_slot(&self, document_position: u32) -> Option<usize> {
        self.partition_point(|leaf| {
            #[cfg(test)]
            LOCALIZED_INDEX_LOOKUP_COMPARISONS
                .set(LOCALIZED_INDEX_LOOKUP_COMPARISONS.get().saturating_add(1));
            leaf.doc_end < document_position
        })
    }

    pub(super) fn joined_leaf(
        &self,
        block_index: usize,
        document_position: u32,
        marks_sha256: [u8; 32],
    ) -> Option<usize> {
        let slot = self.leaf_slot(document_position)?;
        for index in (slot..self.leaf_count()).take(LEAVES_MEETING_AT_A_POSITION) {
            let leaf = self.leaf(index)?;
            if leaf.block_index == block_index
                && leaf.doc_start <= document_position
                && document_position <= leaf.doc_end
                && leaf.marks_sha256 == marks_sha256
            {
                return Some(index);
            }
        }
        None
    }

    fn copy_leaves(
        &self,
        range: std::ops::Range<usize>,
        destination: &mut Vec<LocalizedTextLeafCertificate>,
    ) -> Option<()> {
        #[cfg(test)]
        CARRIED_LEAF_COPIES.set(CARRIED_LEAF_COPIES.get().saturating_add(range.len()));
        if self.overlay.is_none() {
            destination.extend_from_slice(self.leaves.get(range)?);
        } else {
            for index in range {
                destination.push(self.leaf(index)?);
            }
        }
        Some(())
    }

    pub(super) fn matches(&self, validation: &DocumentValidationCertificate) -> bool {
        self.schema_fingerprint == validation.schema_fingerprint
            && if self.canonical_fingerprint_materialized
                && validation.canonical_fingerprint_materialized
            {
                self.canonical_fingerprint == validation.canonical_fingerprint
            } else {
                !self.canonical_fingerprint_materialized
                    && !validation.canonical_fingerprint_materialized
                    && self
                        .canonical_artifact
                        .ptr_eq(&validation.canonical_artifact)
            }
            && self.document_revision == validation.document_revision
    }

    // Keep the certificate and every sealed identity dimension explicit at this proof boundary.
    #[allow(clippy::too_many_arguments)]
    pub(super) fn matches_materialized_identity(
        &self,
        validation: &DocumentValidationCertificate,
        canonical_artifact: &CanonicalArtifact,
        canonical_fingerprint: [u8; 32],
        canonical_serialized_len: usize,
        resource_limits: &ResourceLimits,
        schema_fingerprint: &str,
        document_revision: u64,
        state_revision: u64,
        yrs_state_epoch: u64,
    ) -> bool {
        self.schema_fingerprint == validation.schema_fingerprint
            && self.schema_fingerprint.as_ref() == schema_fingerprint
            && self.document_revision == document_revision
            && self.document_revision == validation.document_revision
            && self.canonical_artifact.ptr_eq(canonical_artifact)
            && validation.matches_materialized_identity(
                canonical_artifact,
                canonical_fingerprint,
                canonical_serialized_len,
                resource_limits,
                schema_fingerprint,
                document_revision,
                state_revision,
                yrs_state_epoch,
            )
            && if self.canonical_fingerprint_materialized {
                self.canonical_fingerprint == canonical_fingerprint
            } else {
                canonical_artifact.sha256() == canonical_fingerprint
            }
    }

    pub(super) fn materialize_canonical_fingerprint(
        &mut self,
        validation: &DocumentValidationCertificate,
    ) {
        self.canonical_fingerprint = validation.canonical_fingerprint;
        self.canonical_fingerprint_materialized = true;
    }

    #[cfg(test)]
    pub(crate) fn canonical_fingerprint_materialized_for_test(&self) -> bool {
        self.canonical_fingerprint_materialized
    }

    pub(super) fn retained_bytes(&self) -> usize {
        self.retained_bytes
    }

    #[cfg(test)]
    pub(crate) fn promotion_transient_budget_for_test(&self) -> Option<usize> {
        let mut promoted = Vec::<LocalizedTextLeafCertificate>::new();
        promoted.try_reserve_exact(self.leaf_count()).ok()?;
        let promoted_bytes = promoted
            .capacity()
            .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        self.retained_bytes.checked_add(promoted_bytes)
    }

    pub(super) fn try_clone(&self, cache_budget: usize) -> Option<Self> {
        if self.retained_bytes > cache_budget {
            return None;
        }
        let required_bytes = self
            .leaf_count()
            .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        let available_bytes = cache_budget.checked_sub(self.retained_bytes)?;
        if required_bytes > available_bytes {
            return None;
        }
        #[cfg(test)]
        if forced_localized_index_allocation_stage(
            LocalizedIndexAllocationStage::InitialLeafCapacity,
        ) {
            return None;
        }
        let mut leaves = Vec::new();
        leaves.try_reserve_exact(self.leaf_count()).ok()?;
        let retained_bytes = leaves
            .capacity()
            .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        if retained_bytes > available_bytes {
            return None;
        }
        let overlay = if let Some(overlay) = &self.overlay {
            if overlay.heap_bytes()? > retained_bytes {
                return None;
            }
            drop(leaves);
            leaves = Vec::new();
            Some(overlay.clone())
        } else {
            self.copy_leaves(0..self.leaf_count(), &mut leaves)?;
            None
        };
        Some(Self {
            leaves,
            overlay,
            schema_fingerprint: Arc::clone(&self.schema_fingerprint),
            canonical_artifact: self.canonical_artifact.clone(),
            canonical_fingerprint: self.canonical_fingerprint,
            canonical_fingerprint_materialized: self.canonical_fingerprint_materialized,
            document_revision: self.document_revision,
            retained_bytes,
        })
    }

    pub(super) fn carry_after_textblock_edit(
        &self,
        validation: &DocumentValidationCertificate,
        admission: &LocalizedTextblockEditAdmission,
        block_path: &[u32],
        preview: &Document,
        canonical_artifact: &CanonicalArtifact,
        cache_budget: usize,
        position_map: &PositionMap,
        rendered_text: &str,
    ) -> Option<Self> {
        #[cfg(test)]
        if FORCE_LOCALIZED_INDEX_ALLOCATION_FAILURE.get() {
            return None;
        }
        let plan = &admission.plan;
        if !self.matches(validation) || self.retained_bytes > cache_budget {
            return None;
        }
        #[cfg(test)]
        if forced_localized_index_allocation_stage(LocalizedIndexAllocationStage::PromotionClone) {
            return None;
        }
        let range_slots = self.partition_point(|leaf| leaf.block_index < plan.leaf.block_index)?
            ..self.partition_point(|leaf| leaf.block_index <= plan.leaf.block_index)?;
        let promoted_len = if plan.removed_scalars > 0 {
            self.leaf_count()
                .checked_sub(range_slots.len())?
                .checked_add(preview.node_at(block_path)?.child_count())?
        } else {
            self.leaf_count()
                .checked_add(usize::from(plan.creates_leaf))?
        };
        let required_bytes =
            promoted_len.checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        let available_bytes = cache_budget.checked_sub(self.retained_bytes)?;
        if required_bytes > available_bytes {
            return None;
        }
        let mut leaves = Vec::new();
        leaves.try_reserve_exact(promoted_len).ok()?;
        let retained_bytes = leaves
            .capacity()
            .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        if retained_bytes > available_bytes {
            return None;
        }
        #[cfg(test)]
        if forced_localized_index_allocation_stage(LocalizedIndexAllocationStage::PromotionGrowth) {
            return None;
        }
        let mut overlay = None;
        let overlay_eligible = plan.removed_scalars == 0
            && !plan.creates_leaf
            && plan.rendered_scalar_delta >= 0
            && plan.rendered_utf16_delta >= 0;
        let target = if overlay_eligible {
            self.joined_leaf(
                plan.leaf.block_index,
                admission.inserted_document_position,
                plan.leaf.marks_sha256,
            )
        } else {
            None
        };
        let use_overlay = target.is_some_and(|target| {
            self.overlay
                .as_ref()
                .is_none_or(|overlay| overlay.target == target)
        });
        if use_overlay {
            let target = target?;
            let mut leaf = self.leaf(target)?;
            if leaf != plan.leaf {
                return None;
            }
            #[cfg(test)]
            if forced_localized_index_allocation_stage(
                LocalizedIndexAllocationStage::PromotionUpdate,
            ) {
                return None;
            }
            update_leaf(&mut leaf, admission, preview, block_path)?;
            let offsets = LeafOffsets {
                document: plan.inserted_scalars,
                scalar: u32::try_from(plan.rendered_scalar_delta).ok()?,
                utf16: u32::try_from(plan.rendered_utf16_delta).ok()?,
            };
            // Admission still reserves and charges the full legacy destination capacity.
            drop(leaves);
            leaves = Vec::new();
            overlay = Some(if let Some(previous) = &self.overlay {
                if previous.heap_bytes()? > retained_bytes {
                    return None;
                }
                let offsets = previous.offsets.checked_add(offsets)?;
                if let Some(maxima) = previous.suffix_maxima {
                    maxima.checked_add(offsets)?;
                }
                LocalizedLeafOverlay {
                    leaf,
                    offsets,
                    ..previous.clone()
                }
            } else {
                let mut base = Vec::new();
                base.try_reserve_exact(promoted_len.checked_sub(1)?).ok()?;
                let base_bytes = base
                    .capacity()
                    .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
                let arc_bytes =
                    arc_allocation_bound(std::mem::size_of::<Vec<LocalizedTextLeafCertificate>>())?;
                if base_bytes.checked_add(arc_bytes)? > retained_bytes {
                    return None;
                }
                self.copy_leaves(0..target, &mut base)?;
                self.copy_leaves(target + 1..self.leaf_count(), &mut base)?;
                let mut suffix_maxima = None;
                for leaf in &base[target..] {
                    suffix_maxima
                        .get_or_insert_with(LeafOffsets::default)
                        .include(leaf);
                }
                if let Some(maxima) = suffix_maxima {
                    maxima.checked_add(offsets)?;
                }
                let mut publication_probe = Vec::<u8>::new();
                publication_probe.try_reserve_exact(arc_bytes).ok()?;
                if base_bytes.checked_add(publication_probe.capacity())? > retained_bytes {
                    return None;
                }
                drop(publication_probe);
                LocalizedLeafOverlay {
                    base: Arc::new(base),
                    target,
                    leaf,
                    offsets,
                    suffix_maxima,
                }
            });
        } else if plan.removed_scalars > 0 {
            self.copy_leaves(0..range_slots.start, &mut leaves)?;
            let block = position_map.block(plan.leaf.block_index)?;
            let mut cursor = RenderedCursor::new(rendered_text);
            let mut range_retained_bytes = retained_bytes;
            collect_localized_text_leaves_streamed(
                position_map,
                preview.node_at(block_path)?,
                block.doc_start,
                block.scalar_start.checked_add(block.scalar_prefix_len)?,
                plan.leaf.block_index,
                &mut leaves,
                &mut cursor,
                &mut range_retained_bytes,
                available_bytes,
                0,
            )?;
            let suffix = leaves.len();
            self.copy_leaves(range_slots.end..self.leaf_count(), &mut leaves)?;
            let doc_delta = i32::try_from(plan.inserted_scalars)
                .ok()?
                .checked_sub(i32::try_from(plan.removed_scalars).ok()?)?;
            for leaf in leaves.iter_mut().skip(suffix) {
                leaf.doc_start = leaf.doc_start.checked_add_signed(doc_delta)?;
                leaf.doc_end = leaf.doc_end.checked_add_signed(doc_delta)?;
                leaf.scalar_start = leaf
                    .scalar_start
                    .checked_add_signed(plan.rendered_scalar_delta)?;
                leaf.scalar_end = leaf
                    .scalar_end
                    .checked_add_signed(plan.rendered_scalar_delta)?;
                leaf.utf16_start = leaf
                    .utf16_start
                    .checked_add_signed(plan.rendered_utf16_delta)?;
                leaf.utf16_end = leaf
                    .utf16_end
                    .checked_add_signed(plan.rendered_utf16_delta)?;
            }
        } else {
            let target = if plan.creates_leaf {
                let slot = self.leaf_slot(admission.inserted_document_position)?;
                self.copy_leaves(0..slot, &mut leaves)?;
                leaves.push(plan.leaf);
                self.copy_leaves(slot..self.leaf_count(), &mut leaves)?;
                slot
            } else {
                self.copy_leaves(0..self.leaf_count(), &mut leaves)?;
                let target = self.joined_leaf(
                    plan.leaf.block_index,
                    admission.inserted_document_position,
                    plan.leaf.marks_sha256,
                )?;
                if leaves.get(target)? != &plan.leaf {
                    return None;
                }
                target
            };
            #[cfg(test)]
            if forced_localized_index_allocation_stage(
                LocalizedIndexAllocationStage::PromotionUpdate,
            ) {
                return None;
            }
            let inserted_scalars = plan.inserted_scalars;
            update_leaf(leaves.get_mut(target)?, admission, preview, block_path)?;
            for leaf in leaves.iter_mut().skip(target + 1) {
                leaf.doc_start = leaf.doc_start.checked_add(inserted_scalars)?;
                leaf.doc_end = leaf.doc_end.checked_add(inserted_scalars)?;
                leaf.scalar_start = leaf
                    .scalar_start
                    .checked_add_signed(plan.rendered_scalar_delta)?;
                leaf.scalar_end = leaf
                    .scalar_end
                    .checked_add_signed(plan.rendered_scalar_delta)?;
                leaf.utf16_start = leaf
                    .utf16_start
                    .checked_add_signed(plan.rendered_utf16_delta)?;
                leaf.utf16_end = leaf
                    .utf16_end
                    .checked_add_signed(plan.rendered_utf16_delta)?;
            }
        }
        Some(Self {
            leaves,
            overlay,
            schema_fingerprint: Arc::clone(&validation.schema_fingerprint),
            canonical_artifact: canonical_artifact.clone(),
            canonical_fingerprint: [0; 32],
            canonical_fingerprint_materialized: false,
            document_revision: validation.document_revision,
            retained_bytes,
        })
    }

    pub(super) fn carry_after_textblock_marks(
        &self,
        base_validation: &DocumentValidationCertificate,
        validation: &DocumentValidationCertificate,
        block_index: usize,
        base_block: &crate::model::Node,
        block: &crate::model::Node,
        position_map: &PositionMap,
        cache_budget: usize,
    ) -> Option<Self> {
        #[cfg(test)]
        if FORCE_LOCALIZED_INDEX_ALLOCATION_FAILURE.get() {
            return None;
        }
        if !position_map.has_effective_stored_bounds()
            || !self.matches(base_validation)
            || self.retained_bytes > cache_budget
        {
            return None;
        }
        let range_slots = self.partition_point(|leaf| leaf.block_index < block_index)?
            ..self.partition_point(|leaf| leaf.block_index <= block_index)?;
        let block_leaves = block
            .content()?
            .iter()
            .filter(|child| child.is_text())
            .count();
        let promoted_len = self
            .leaf_count()
            .checked_sub(range_slots.len())?
            .checked_add(block_leaves)?;
        let required_bytes =
            promoted_len.checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        let available_bytes = cache_budget.checked_sub(self.retained_bytes)?;
        if required_bytes > available_bytes {
            return None;
        }
        let mut leaves = Vec::new();
        leaves.try_reserve_exact(promoted_len).ok()?;
        let retained_bytes = leaves
            .capacity()
            .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
        if retained_bytes > available_bytes {
            return None;
        }
        self.copy_leaves(0..range_slots.start, &mut leaves)?;
        let mapped = position_map.block(block_index)?;
        let base_content = base_block.content()?;
        let mut base_slot = range_slots.start;
        let mut child_start = mapped.doc_start;
        let mut child_scalar_start = mapped.scalar_start.checked_add(mapped.scalar_prefix_len)?;
        for (child_index, child) in block.content()?.iter().enumerate() {
            if let Some(text) = child.text_str() {
                let doc_end = child_start.checked_add(child.node_size())?;
                let scalar_end = child_scalar_start.checked_add(child.node_size())?;
                while self.leaf(base_slot)?.doc_end <= child_start {
                    base_slot = base_slot.checked_add(1)?;
                }
                let base_leaf = self.leaf(base_slot)?;
                if base_slot >= range_slots.end
                    || base_leaf.doc_start > child_start
                    || base_leaf
                        .scalar_start
                        .checked_add(child_start - base_leaf.doc_start)?
                        != child_scalar_start
                {
                    return None;
                }
                let base_text = base_content
                    .child(usize::try_from(base_leaf.child_ordinal).ok()?)?
                    .text_str()?;
                let leading_utf16 = base_text
                    .chars()
                    .take(usize::try_from(child_start - base_leaf.doc_start).ok()?)
                    .map(char::len_utf16)
                    .sum::<usize>();
                let utf16_start = base_leaf
                    .utf16_start
                    .checked_add(u32::try_from(leading_utf16).ok()?)?;
                let text_utf16 = u32::try_from(text.encode_utf16().count()).ok()?;
                leaves.push(LocalizedTextLeafCertificate {
                    block_index,
                    child_ordinal: u32::try_from(child_index).ok()?,
                    doc_start: child_start,
                    doc_end,
                    scalar_start: child_scalar_start,
                    scalar_end,
                    utf16_start,
                    utf16_end: utf16_start.checked_add(text_utf16)?,
                    text_sha256: leaf_text_sha256(text),
                    text_scalars: child.node_size(),
                    text_utf16,
                    text_utf8_bytes: text.len(),
                    marks_sha256: canonical_marks_sha256(child.marks())?,
                });
                child_scalar_start = scalar_end;
            } else if let Some(child_scalars) = inline_child_scalar_len(position_map, child) {
                child_scalar_start = child_scalar_start.checked_add(child_scalars)?;
            }
            child_start = child_start.checked_add(child.node_size())?;
        }
        self.copy_leaves(range_slots.end..self.leaf_count(), &mut leaves)?;
        Some(Self {
            leaves,
            overlay: None,
            schema_fingerprint: Arc::clone(&validation.schema_fingerprint),
            canonical_artifact: validation.canonical_artifact.clone(),
            canonical_fingerprint: validation.canonical_fingerprint,
            canonical_fingerprint_materialized: validation.canonical_fingerprint_materialized,
            document_revision: validation.document_revision,
            retained_bytes,
        })
    }
}

fn update_leaf(
    target_leaf: &mut LocalizedTextLeafCertificate,
    admission: &LocalizedTextblockEditAdmission,
    preview: &Document,
    block_path: &[u32],
) -> Option<()> {
    let plan = &admission.plan;
    let block = preview.node_at(block_path)?;
    let next_leaf = block
        .content()?
        .child(usize::try_from(plan.leaf.child_ordinal).ok()?)?;
    let next_text = next_leaf.text_str()?;
    let inserted_scalars = plan.inserted_scalars;
    let inserted_utf16 = plan.inserted_utf16;

    target_leaf.doc_end = target_leaf.doc_end.checked_add(inserted_scalars)?;
    target_leaf.scalar_end = target_leaf.scalar_end.checked_add(inserted_scalars)?;
    target_leaf.utf16_end = target_leaf.utf16_end.checked_add(inserted_utf16)?;
    target_leaf.text_scalars = target_leaf.text_scalars.checked_add(inserted_scalars)?;
    target_leaf.text_utf16 = target_leaf.text_utf16.checked_add(inserted_utf16)?;
    target_leaf.text_utf8_bytes = target_leaf
        .text_utf8_bytes
        .checked_add(plan.inserted_utf8_bytes)?;
    target_leaf.text_sha256 = leaf_text_sha256(next_text);
    target_leaf.marks_sha256 = canonical_marks_sha256(next_leaf.marks())?;
    Some(())
}

#[allow(clippy::too_many_arguments)]
pub(super) fn collect_localized_index_streamed(
    node: &crate::model::Node,
    path: &mut Vec<u32>,
    position_map: &PositionMap,
    schema: &Schema,
    doc_offset: u32,
    next_block_index: &mut usize,
    leaves: &mut Vec<LocalizedTextLeafCertificate>,
    rendered_cursor: &mut RenderedCursor<'_>,
    retained_bytes: &mut usize,
    cache_budget: usize,
    path_capacity_bytes: usize,
) -> Option<()> {
    #[cfg(test)]
    LOCALIZED_INDEX_BUILD_VISITS.set(LOCALIZED_INDEX_BUILD_VISITS.get().saturating_add(1));
    if let Some(kind) = classify_position_block(node, schema) {
        let block = position_map.block(*next_block_index)?;
        let is_void = kind == PositionBlockKind::Void;
        let expected_doc_end = if is_void {
            doc_offset
        } else {
            doc_offset.checked_add(node.content()?.size())?
        };
        if block.is_void_block != is_void
            || block.node_path.len() != path.len()
            || block.doc_start != doc_offset
            || block.doc_end != expected_doc_end
        {
            return None;
        }
        let block_index = *next_block_index;
        *next_block_index = next_block_index.checked_add(1)?;
        if !is_void {
            collect_localized_text_leaves_streamed(
                position_map,
                node,
                block.doc_start,
                block.scalar_start.checked_add(block.scalar_prefix_len)?,
                block_index,
                leaves,
                rendered_cursor,
                retained_bytes,
                cache_budget,
                path_capacity_bytes,
            )?;
        }
        return Some(());
    }
    let Some(content) = node.content() else {
        return Some(());
    };
    let mut child_doc_offset = doc_offset;
    for (child_index, child) in content.iter().enumerate() {
        #[cfg(test)]
        LOCALIZED_INDEX_PATH_HOPS.set(LOCALIZED_INDEX_PATH_HOPS.get().saturating_add(1));
        path.push(u32::try_from(child_index).ok()?);
        collect_localized_index_streamed(
            child,
            path,
            position_map,
            schema,
            if child.is_element() {
                child_doc_offset.checked_add(1)?
            } else {
                child_doc_offset
            },
            next_block_index,
            leaves,
            rendered_cursor,
            retained_bytes,
            cache_budget,
            path_capacity_bytes,
        )?;
        path.pop()?;
        child_doc_offset = child_doc_offset.checked_add(child.node_size())?;
    }
    Some(())
}

pub(super) struct RenderedCursor<'a> {
    pub(super) characters: std::str::Chars<'a>,
    pub(super) scalar: u32,
    pub(super) utf16: u32,
}

impl<'a> RenderedCursor<'a> {
    pub(super) fn new(rendered: &'a str) -> Self {
        Self {
            characters: rendered.chars(),
            scalar: 0,
            utf16: 0,
        }
    }

    pub(super) fn advance_to(&mut self, target: u32) -> Option<()> {
        while self.scalar < target {
            let character = self.characters.next()?;
            self.scalar = self.scalar.checked_add(1)?;
            self.utf16 = self
                .utf16
                .checked_add(u32::try_from(character.len_utf16()).ok()?)?;
        }
        (self.scalar == target).then_some(())
    }

    pub(super) fn match_text(&mut self, text: &str) -> Option<(u32, u32)> {
        let start = self.utf16;
        for expected in text.chars() {
            if self.characters.next()? != expected {
                return None;
            }
            self.scalar = self.scalar.checked_add(1)?;
            self.utf16 = self
                .utf16
                .checked_add(u32::try_from(expected.len_utf16()).ok()?)?;
        }
        Some((start, self.utf16))
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn collect_localized_text_leaves_streamed(
    position_map: &PositionMap,
    node: &crate::model::Node,
    content_start: u32,
    scalar_content_start: u32,
    block_index: usize,
    leaves: &mut Vec<LocalizedTextLeafCertificate>,
    rendered_cursor: &mut RenderedCursor<'_>,
    retained_bytes: &mut usize,
    cache_budget: usize,
    path_capacity_bytes: usize,
) -> Option<()> {
    let content = node.content()?;
    let mut child_start = content_start;
    let mut child_scalar_start = scalar_content_start;
    for (child_index, child) in content.iter().enumerate() {
        #[cfg(test)]
        {
            LOCALIZED_INDEX_BUILD_VISITS.set(LOCALIZED_INDEX_BUILD_VISITS.get().saturating_add(1));
            LOCALIZED_INDEX_PATH_HOPS.set(LOCALIZED_INDEX_PATH_HOPS.get().saturating_add(1));
        }
        if let Some(text) = child.text_str() {
            let doc_end = child_start.checked_add(child.node_size())?;
            let scalar_end = child_scalar_start.checked_add(child.node_size())?;
            rendered_cursor.advance_to(child_scalar_start)?;
            let (utf16_start, utf16_end) = rendered_cursor.match_text(text)?;
            let next_len = leaves.len().checked_add(1)?;
            let logical_leaf_bytes =
                next_len.checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
            if path_capacity_bytes.checked_add(logical_leaf_bytes)? > cache_budget {
                return None;
            }
            if leaves.len() == leaves.capacity() {
                #[cfg(test)]
                if forced_localized_index_allocation_stage(
                    LocalizedIndexAllocationStage::LeafGrowth,
                ) {
                    return None;
                }
                let old_capacity_bytes = leaves
                    .capacity()
                    .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
                let maximum_capacity = cache_budget
                    .checked_sub(path_capacity_bytes)?
                    .checked_sub(old_capacity_bytes)?
                    .checked_div(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
                let doubled_capacity = leaves.capacity().checked_mul(2).unwrap_or(maximum_capacity);
                let target_capacity = doubled_capacity.max(next_len).min(maximum_capacity);
                let additional = target_capacity.checked_sub(leaves.capacity())?;
                if additional == 0 {
                    return None;
                }
                leaves.try_reserve_exact(additional).ok()?;
                let new_capacity_bytes = leaves
                    .capacity()
                    .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
                if path_capacity_bytes
                    .checked_add(old_capacity_bytes)?
                    .checked_add(new_capacity_bytes)?
                    > cache_budget
                {
                    return None;
                }
            }
            *retained_bytes = leaves
                .capacity()
                .checked_mul(std::mem::size_of::<LocalizedTextLeafCertificate>())?;
            if path_capacity_bytes.checked_add(*retained_bytes)? > cache_budget {
                return None;
            }
            leaves.push(LocalizedTextLeafCertificate {
                block_index,
                child_ordinal: u32::try_from(child_index).ok()?,
                doc_start: child_start,
                doc_end,
                scalar_start: child_scalar_start,
                scalar_end,
                utf16_start,
                utf16_end,
                text_sha256: leaf_text_sha256(text),
                text_scalars: child.node_size(),
                text_utf16: utf16_end.checked_sub(utf16_start)?,
                text_utf8_bytes: text.len(),
                marks_sha256: canonical_marks_sha256(child.marks())?,
            });
            child_scalar_start = scalar_end;
        } else if let Some(child_scalars) = inline_child_scalar_len(position_map, child) {
            child_scalar_start = child_scalar_start.checked_add(child_scalars)?;
        }
        child_start = child_start.checked_add(child.node_size())?;
    }
    Some(())
}

fn inline_child_scalar_len(position_map: &PositionMap, child: &crate::model::Node) -> Option<u32> {
    position_map
        .inline_void_scalar_len(child)
        .or_else(|| position_map.inline_content_node_scalar_len(child))
}

pub(super) struct Sha256Writer(sha2::Sha256);

impl std::io::Write for Sha256Writer {
    fn write(&mut self, buffer: &[u8]) -> std::io::Result<usize> {
        self.0.update(buffer);
        Ok(buffer.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

pub(super) fn canonical_marks_sha256(marks: &[Mark]) -> Option<[u8; 32]> {
    let mut writer = Sha256Writer(sha2::Sha256::new());
    std::io::Write::write_all(&mut writer, &u64::try_from(marks.len()).ok()?.to_le_bytes()).ok()?;
    for mark in marks {
        std::io::Write::write_all(&mut writer, b"{\"type\":").ok()?;
        serde_json::to_writer(&mut writer, mark.mark_type()).ok()?;
        std::io::Write::write_all(&mut writer, b",\"attrs\":{").ok()?;
        for (index, (key, value)) in mark.attrs().iter().enumerate() {
            if index != 0 {
                std::io::Write::write_all(&mut writer, b",").ok()?;
            }
            serde_json::to_writer(&mut writer, key).ok()?;
            std::io::Write::write_all(&mut writer, b":").ok()?;
            std::io::Write::write_all(
                &mut writer,
                &crate::boundary::serialize_json_value_stack_safe(value, 0),
            )
            .ok()?;
        }
        std::io::Write::write_all(&mut writer, b"}}").ok()?;
    }
    Some(writer.0.finalize().into())
}

pub(super) fn node_path_sha256(path: &[u32]) -> [u8; 32] {
    let mut digest = sha2::Sha256::new();
    digest.update(u64::try_from(path.len()).unwrap_or(u64::MAX).to_le_bytes());
    for index in path {
        digest.update(index.to_le_bytes());
    }
    digest.finalize().into()
}

fn leaf_text_sha256(text: &str) -> [u8; 32] {
    #[cfg(test)]
    super::observability::LOCALIZED_LEAF_TEXT_HASHES
        .with(|count| count.set(count.get().saturating_add(1)));
    sha2::Sha256::digest(text.as_bytes()).into()
}

#[cfg(test)]
#[path = "localized_index_tests.rs"]
mod tests;
