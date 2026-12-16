//! Per-document histories. Neither holds rendered pages or parsed text.
use crate::{continuous::Position, highlight::Mark, raster_size::Zoom};
use std::collections::VecDeque;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Location {
    pub anchor: Position,
    pub pan: (i32, i32),
    pub zoom: Zoom,
}

impl Location {
    pub fn at(page: u32) -> Self {
        Self {
            anchor: Position::at(page),
            ..Self::default()
        }
    }
}

#[derive(Default)]
pub struct Navigation {
    back: VecDeque<Location>,
    forward: Vec<Location>,
}

impl Navigation {
    pub fn jumped(&mut self, from: Location, to: Location) {
        if from == to {
            return;
        }
        if self.back.len() == 100 {
            self.back.pop_front();
        }
        self.back.push_back(from);
        self.forward.clear();
    }

    pub fn back(&mut self, current: Location) -> Option<Location> {
        let target = self.back.pop_back()?;
        self.forward.push(current);
        Some(target)
    }

    pub fn forward(&mut self, current: Location) -> Option<Location> {
        let target = self.forward.pop()?;
        self.back.push_back(current);
        Some(target)
    }
}

// Store each removed mark only once. Reinserting at the original index also
// restores the painting order for overlapping marks.
enum Change {
    Insert(usize, Mark),
    Remove(usize),
}

impl Change {
    fn apply(self, marks: &mut Vec<Mark>) -> (u32, Self) {
        match self {
            Self::Insert(index, mark) => {
                let page = mark.page;
                marks.insert(index, mark);
                (page, Self::Remove(index))
            }
            Self::Remove(index) => {
                let mark = marks.remove(index);
                (mark.page, Self::Insert(index, mark))
            }
        }
    }
}

#[derive(Default)]
pub struct Edits {
    marks: Vec<Mark>,
    saved: Vec<Mark>,
    undo: Vec<Change>,
    redo: Vec<Change>,
}

impl Edits {
    pub fn marks(&self) -> &[Mark] {
        &self.marks
    }

    pub fn dirty(&self) -> bool {
        self.marks != self.saved
    }

    pub fn can_save(&self) -> bool {
        !self.marks.is_empty() || !self.saved.is_empty()
    }

    pub fn saved(&mut self) {
        self.saved.clone_from(&self.marks);
    }

    pub fn add(&mut self, mark: Mark) {
        self.undo.push(Change::Remove(self.marks.len()));
        self.marks.push(mark);
        self.redo.clear();
    }

    pub fn erase(&mut self, index: usize) {
        if index < self.marks.len() {
            self.undo
                .push(Change::Insert(index, self.marks.remove(index)));
            self.redo.clear();
        }
    }

    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }

    pub fn undo(&mut self) -> Option<u32> {
        let (page, inverse) = self.undo.pop()?.apply(&mut self.marks);
        self.redo.push(inverse);
        Some(page)
    }

    pub fn redo(&mut self) -> Option<u32> {
        let (page, inverse) = self.redo.pop()?.apply(&mut self.marks);
        self.undo.push(inverse);
        Some(page)
    }
}

/// Only the current document's overlay is editable. Use the rendered ink for
/// each run (including rotated underlines), never a multiline bounding box.
pub fn mark_at(
    marks: &[Mark],
    page: u32,
    (x, y): (f32, f32),
    (dx, dy): (f32, f32),
) -> Option<usize> {
    marks.iter().rposition(|mark| {
        mark.page == page
            && mark.runs.iter().any(|run| {
                let ink = run.ink(mark.style.kind);
                x >= ink.left - dx
                    && x <= ink.right + dx
                    && y >= ink.top - dy
                    && y <= ink.bottom + dy
            })
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::highlight::{Direction, MarkColor, MarkKind, MarkStyle, TextRun, UnitRect};

    fn mark(page: u32, kind: MarkKind) -> Mark {
        Mark {
            page,
            style: MarkStyle {
                kind,
                color: MarkColor::Yellow,
            },
            runs: vec![TextRun::horizontal(UnitRect {
                left: 0.1,
                top: 0.1,
                right: 0.5,
                bottom: 0.2,
            })],
        }
    }

    #[test]
    fn erase_undo_redo_and_save_preserve_order_and_dirty_state() {
        let mut edits = Edits::default();
        let first = mark(3, MarkKind::Highlight);
        let last = mark(7, MarkKind::Underline);
        edits.add(first.clone());
        edits.add(last.clone());
        edits.saved();
        edits.erase(0);
        assert!(edits.dirty() && edits.can_undo());
        assert_eq!(edits.undo(), Some(3));
        assert_eq!(edits.marks(), &[first, last.clone()]);
        assert!(!edits.dirty() && edits.can_redo());
        assert_eq!(edits.redo(), Some(3));
        assert_eq!(edits.marks(), &[last]);
        edits.erase(0);
        assert!(edits.can_save() && edits.can_undo());
        assert_eq!(edits.undo(), Some(7));
        assert_eq!(edits.undo(), Some(3));
        assert_eq!(edits.undo(), Some(7));
        assert_eq!(edits.redo(), Some(7));
        edits.add(mark(4, MarkKind::Highlight));
        assert_eq!(edits.redo(), None);
    }

    #[test]
    fn erasing_targets_topmost_ink_and_skips_blank_gaps() {
        let mut underline = mark(0, MarkKind::Underline);
        underline.runs[0].direction = Direction::Down;
        let mut highlight = mark(0, MarkKind::Highlight);
        highlight.runs.push(TextRun::horizontal(UnitRect {
            left: 0.1,
            top: 0.3,
            right: 0.5,
            bottom: 0.4,
        }));
        let marks = [highlight, underline, mark(1, MarkKind::Highlight)];
        let hit = |x, y| mark_at(&marks, 0, (x, y), (0.003, 0.003));
        assert_eq!(hit(0.099, 0.15), Some(1));
        assert_eq!(hit(0.25, 0.15), Some(0));
        assert_eq!(hit(0.25, 0.25), None);
        assert_eq!(hit(0.25, 0.35), Some(0));
        assert_eq!(hit(0.55, 0.15), None);
    }

    #[test]
    fn navigation_keeps_actual_departure_position_and_branches_on_new_jump() {
        let mut history = Navigation::default();
        let a = Location::at(0);
        let b = Location::at(12);
        let c = Location {
            zoom: Zoom::Width,
            pan: (0, 60),
            ..b
        };
        history.jumped(a, b);
        assert_eq!(history.back(c), Some(a));
        history.jumped(a, a);
        assert_eq!(history.forward(a), Some(c));
        assert_eq!(history.back(c), Some(a));
        history.jumped(a, Location::at(5));
        assert_eq!(history.forward(Location::at(5)), None);
        for i in 0..105 {
            history.jumped(Location::at(i), Location::at(i + 1));
        }
        for i in (5..105).rev() {
            assert_eq!(history.back(Location::at(i + 1)), Some(Location::at(i)));
        }
        assert_eq!(history.back(a), None);
    }
}
