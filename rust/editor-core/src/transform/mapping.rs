use crate::model::{Document, Node};

/// A position mapping that tracks how document positions shift after steps.
///
/// Each entry represents a single insertion or deletion:
/// - `(pos, 0, inserted)` — insertion of `inserted` chars at `pos`
/// - `(pos, deleted, 0)` — deletion of `deleted` chars starting at `pos`
/// - `(pos, deleted, inserted)` — replacement
#[derive(Debug, Clone)]
pub struct StepMap {
    /// Each entry is `(pos, deleted_len, inserted_len)`.
    ranges: Vec<(u32, u32, u32)>,
}

impl StepMap {
    /// Create an empty map (identity mapping).
    pub fn empty() -> Self {
        Self { ranges: Vec::new() }
    }

    /// Create a map from a single insertion.
    pub fn from_insert(pos: u32, len: u32) -> Self {
        Self {
            ranges: vec![(pos, 0, len)],
        }
    }

    pub(crate) fn try_from_insert(pos: u32, len: u32) -> Option<Self> {
        let mut ranges = Vec::new();
        ranges.try_reserve_exact(1).ok()?;
        ranges.push((pos, 0, len));
        Some(Self { ranges })
    }

    /// Create a map from a single deletion.
    pub fn from_delete(pos: u32, len: u32) -> Self {
        Self {
            ranges: vec![(pos, len, 0)],
        }
    }

    /// Create a map from a single replacement (delete + insert at same position).
    pub fn from_replace(pos: u32, deleted: u32, inserted: u32) -> Self {
        Self {
            ranges: vec![(pos, deleted, inserted)],
        }
    }

    pub(crate) fn between(before: &Document, after: &Document) -> Self {
        let Some(start) = first_difference(before.root(), after.root()) else {
            return Self::empty();
        };
        let (before_end, after_end) = last_difference(before.root(), after.root());
        let overlap = start.saturating_sub(before_end.min(after_end));
        Self::from_replace(
            start,
            before_end + overlap - start,
            after_end + overlap - start,
        )
    }

    /// Map an old position through this step map to get the new position.
    ///
    /// Positions before the change are unaffected. Positions inside a deleted
    /// range collapse to the deletion point. Positions after the change are
    /// shifted by the net delta.
    pub fn map_pos(&self, pos: u32) -> u32 {
        self.map_position(pos, false)
            .expect("text positions always map")
    }

    pub(crate) fn map_node_pos(&self, pos: u32) -> Option<u32> {
        self.map_position(pos, true)
    }

    fn map_position(&self, mut pos: u32, reject_deleted_node: bool) -> Option<u32> {
        for &(range_pos, deleted, inserted) in &self.ranges {
            if reject_deleted_node
                && deleted > 0
                && pos >= range_pos
                && pos < range_pos.saturating_add(deleted)
            {
                return None;
            }
            if pos <= range_pos {
                // Position is before (or exactly at the start of) this range.
                // No shift needed from this entry.
                // Actually — if pos < range_pos, no shift. If pos == range_pos
                // and there's an insertion, the convention is to push the
                // position forward (cursor stays after inserted text).
                if pos == range_pos && inserted > 0 {
                    pos += inserted;
                }
            } else if pos <= range_pos + deleted {
                // Position falls inside the deleted range → collapse to
                // the deletion point, then shift by inserted length.
                pos = range_pos + inserted;
            } else {
                // Position is after the deleted range → shift by net delta.
                let delta = inserted as i64 - deleted as i64;
                pos = (pos as i64 + delta) as u32;
            }
        }
        Some(pos)
    }

    /// Access the raw range entries.
    pub fn ranges(&self) -> &[(u32, u32, u32)] {
        &self.ranges
    }

    /// Compose two step maps into one that represents applying `self` first,
    /// then `other`.
    pub fn compose(&self, other: &StepMap) -> StepMap {
        #[cfg(test)]
        crate::yrs_engine::observability::record_step_map_prefix_copy(self.ranges.len());
        let mut combined = self.clone();
        combined.append(other);
        combined
    }

    pub(crate) fn append(&mut self, other: &StepMap) {
        self.ranges.extend_from_slice(&other.ranges);
    }
}

fn same_markup(left: &Node, right: &Node) -> bool {
    left.node_type() == right.node_type()
        && left.marks() == right.marks()
        && crate::boundary::json_objects_equal_stack_safe(left.attrs(), right.attrs())
}

fn matching_chars(left: impl Iterator<Item = char>, right: impl Iterator<Item = char>) -> u32 {
    left.zip(right)
        .take_while(|(left, right)| left == right)
        .count() as u32
}

fn first_difference(before: &Node, after: &Node) -> Option<u32> {
    let (mut before, mut after) = (before, after);
    let mut position = 0;
    loop {
        let shared = before.child_count().min(after.child_count());
        let Some((left, right)) = (0..shared)
            .filter_map(|index| before.child(index).zip(after.child(index)))
            .find(|(left, right)| {
                let equal = left == right;
                if equal {
                    position += left.node_size();
                }
                !equal
            })
        else {
            return (before.child_count() != after.child_count()).then_some(position);
        };
        if !same_markup(left, right) {
            return Some(position);
        }
        if let (Some(left), Some(right)) = (left.text_str(), right.text_str()) {
            return Some(position + matching_chars(left.chars(), right.chars()));
        }
        position += 1;
        (before, after) = (left, right);
    }
}

fn last_difference(before: &Node, after: &Node) -> (u32, u32) {
    let (mut before, mut after) = (before, after);
    let (mut before_end, mut after_end) = (before.content_size(), after.content_size());
    loop {
        let (before_count, after_count) = (before.child_count(), after.child_count());
        let Some((left, right)) = (1..=before_count.min(after_count))
            .filter_map(|offset| {
                before
                    .child(before_count - offset)
                    .zip(after.child(after_count - offset))
            })
            .find(|(left, right)| {
                let equal = left == right;
                if equal {
                    before_end -= left.node_size();
                    after_end -= right.node_size();
                }
                !equal
            })
        else {
            return (before_end, after_end);
        };
        if !same_markup(left, right) {
            return (before_end, after_end);
        }
        if let (Some(left), Some(right)) = (left.text_str(), right.text_str()) {
            let shared = matching_chars(left.chars().rev(), right.chars().rev());
            return (before_end - shared, after_end - shared);
        }
        before_end -= 1;
        after_end -= 1;
        (before, after) = (left, right);
    }
}
