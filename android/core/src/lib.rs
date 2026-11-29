// SPDX-License-Identifier: AGPL-3.0-only
//! Continuous, fit-width PDF layout in Android surface pixels.

use std::collections::HashMap;

// Page heights are stored in fractions of the fitted width. Integer subpixels
// keep a distant jump and small subsequent gestures accurate on long documents.
const UNIT: i128 = 1 << 24;
const MAX_ZOOM: f64 = 8.0;
// These bounds leave every scaled page dimension representable in a Java int,
// including a 32K display and pages over eight thousand times taller than wide.
const MAX_SURFACE: i32 = 32_768;
const MAX_HEIGHT_IN_WIDTHS: f64 = 8191.0;
const FALLBACK_RATIO: f64 = 210.0 / 297.0;

fn height_units(ratio: f64) -> Option<i128> {
    (ratio.is_finite() && ratio > 0.0).then(|| {
        ((1.0 / ratio).min(MAX_HEIGHT_IN_WIDTHS) * UNIT as f64)
            .round()
            .max(1.0) as i128
    })
}

fn subpixels(px: f64) -> i128 {
    (px * UNIT as f64).round() as i128
}

fn pixels(sub: i128) -> i64 {
    (sub + UNIT / 2).div_euclid(UNIT) as i64
}

struct Heights {
    count: usize,
    default: i128,
    measured: HashMap<usize, i128>,
    // One-based Fenwick nodes store deviations from the estimated heights.
    tree: HashMap<usize, i128>,
}

impl Heights {
    fn new(count: i32, first_ratio: f64) -> Self {
        Self {
            count: count.max(0) as usize,
            default: height_units(first_ratio)
                .unwrap_or_else(|| height_units(FALLBACK_RATIO).unwrap()),
            measured: HashMap::new(),
            tree: HashMap::new(),
        }
    }

    fn get(&self, page: usize) -> i128 {
        self.measured.get(&page).copied().unwrap_or(self.default)
    }

    fn set(&mut self, page: usize, units: i128) -> bool {
        let delta = units - self.get(page);
        if page >= self.count || delta == 0 {
            return false;
        }
        // A measurement equal to the estimate needs no storage.
        if units == self.default {
            self.measured.remove(&page);
        } else {
            self.measured.insert(page, units);
        }
        let mut node = page + 1;
        while node <= self.count {
            let sum = self.tree.entry(node).or_default();
            *sum += delta;
            if *sum == 0 {
                self.tree.remove(&node);
            }
            node += 1usize << node.trailing_zeros();
        }
        true
    }

    fn top(&self, page: usize, width: i32, gap: i128) -> i128 {
        let mut units = page as i128 * self.default;
        let mut node = page;
        while node != 0 {
            units += self.tree.get(&node).copied().unwrap_or(0);
            node &= node - 1;
        }
        units * i128::from(width) + page as i128 * gap
    }

    /// Find the page whose stride contains y, and its top, in O(log pages).
    fn locate(&self, y: i128, width: i32, gap: i128) -> (usize, i128) {
        if self.count == 0 {
            return (0, 0);
        }
        let mut page = 0;
        let mut top = 0;
        let mut step = 1usize << self.count.ilog2();
        while step != 0 {
            let next = page + step;
            if next < self.count {
                let units =
                    self.default * step as i128 + self.tree.get(&next).copied().unwrap_or(0);
                let end = top + units * i128::from(width) + step as i128 * gap;
                if end <= y {
                    page = next;
                    top = end;
                }
            }
            step >>= 1;
        }
        (page, top)
    }
}

struct Anchor {
    page: usize,
    // Preserve document coordinates inside a page and pixel offsets in a gutter.
    page_fraction: f64,
    after_page: i128,
    x_fraction: f64,
}

/// [page, left, top, fullWidth, fullHeight, cropX, cropY, cropWidth, cropHeight, visible]
pub type PlanRow = [i32; 10];

pub struct Viewport {
    heights: Heights,
    width: i32,
    height: i32,
    gap: i128,
    zoom: f64,
    pan_x: f64,
    origin_y: i128,
    current: usize,
    forward: bool,
    generation: u64,
    dirty: bool,
    rows: Vec<PlanRow>,
}

impl Viewport {
    pub fn new(pages: i32, width: i32, height: i32, density: f32, first_ratio: f64) -> Self {
        let density = if density.is_finite() && density > 0.0 {
            f64::from(density)
        } else {
            1.0
        };
        Self {
            heights: Heights::new(pages, first_ratio),
            width: width.clamp(1, MAX_SURFACE),
            height: height.clamp(1, MAX_SURFACE),
            gap: subpixels((8.0 * density).round().clamp(1.0, 512.0)),
            zoom: 1.0,
            pan_x: 0.0,
            origin_y: 0,
            current: 0,
            forward: true,
            generation: 1,
            dirty: true,
            rows: Vec::new(),
        }
    }

    fn full_width(&self) -> i32 {
        (f64::from(self.width) * self.zoom).round() as i32
    }

    fn page_top(&self, page: usize) -> i128 {
        self.heights.top(page, self.full_width(), self.gap)
    }

    fn page_height(&self, page: usize) -> i128 {
        self.heights.get(page) * i128::from(self.full_width())
    }

    fn maximum_y(&self) -> i128 {
        (self.page_top(self.heights.count) - self.gap - i128::from(self.height) * UNIT).max(0)
    }

    fn clamp(&mut self) {
        self.pan_x = self
            .pan_x
            .clamp(0.0, f64::from(self.full_width() - self.width));
        self.origin_y = self.origin_y.clamp(0, self.maximum_y());
    }

    fn changed(&mut self) {
        self.dirty = true;
        self.generation = self.generation.wrapping_add(1);
    }

    fn capture(&self, x: f64, y: f64) -> Anchor {
        let coordinate = self.origin_y + subpixels(y);
        let (page, top) = self.heights.locate(coordinate, self.full_width(), self.gap);
        let height = self.page_height(page);
        let local = coordinate - top;
        Anchor {
            page,
            page_fraction: local.min(height) as f64 / height as f64,
            after_page: (local - height).max(0),
            x_fraction: (self.pan_x + x) / f64::from(self.full_width()),
        }
    }

    fn place_anchor(&mut self, anchor: Anchor, x: f64, y: f64) {
        self.pan_x = anchor.x_fraction * f64::from(self.full_width()) - x;
        self.origin_y = self.page_top(anchor.page)
            + (self.page_height(anchor.page) as f64 * anchor.page_fraction).round() as i128
            + anchor.after_page
            - subpixels(y);
        self.clamp();
    }

    fn leading_page(&self) -> usize {
        let (page, top) = self
            .heights
            .locate(self.origin_y, self.full_width(), self.gap);
        if page + 1 < self.heights.count && top + self.page_height(page) <= self.origin_y {
            page + 1
        } else {
            page
        }
    }

    fn update_current(&mut self) {
        self.current = if self.origin_y > 0 && self.origin_y == self.maximum_y() {
            self.heights.count.saturating_sub(1)
        } else {
            self.leading_page()
        };
    }

    fn keep_current_if_visible(&mut self) {
        let top = self.page_top(self.current) - self.origin_y;
        if top >= i128::from(self.height) * UNIT || top + self.page_height(self.current) <= 0 {
            self.update_current();
        }
    }

    pub fn resize(&mut self, width: i32, height: i32) {
        let width = width.clamp(1, MAX_SURFACE);
        let height = height.clamp(1, MAX_SURFACE);
        if (width, height) == (self.width, self.height) {
            return;
        }
        let anchor = self.capture(f64::from(self.width) / 2.0, 0.0);
        self.width = width;
        self.height = height;
        self.place_anchor(anchor, f64::from(width) / 2.0, 0.0);
        self.keep_current_if_visible();
        self.changed();
    }

    pub fn set_ratio(&mut self, page: i32, ratio: f64) {
        let Some(units) = height_units(ratio) else {
            return;
        };
        let page = page as usize;
        if page >= self.heights.count || units == self.heights.get(page) {
            return;
        }
        let anchor = self.capture(0.0, 0.0);
        self.heights.set(page, units);
        self.place_anchor(anchor, 0.0, 0.0);
        self.keep_current_if_visible();
        self.changed();
    }

    pub fn scroll_by(&mut self, dx: f64, dy: f64) {
        if self.heights.count == 0 || !dx.is_finite() || !dy.is_finite() {
            return;
        }
        let old = (self.pan_x, self.origin_y);
        self.pan_x += dx;
        self.origin_y = self.origin_y.saturating_add(subpixels(dy));
        self.clamp();
        if self.origin_y != old.1 {
            self.forward = self.origin_y > old.1;
            self.update_current();
        }
        if (self.pan_x, self.origin_y) != old {
            self.changed();
        }
    }

    pub fn pinch(&mut self, old_x: f64, old_y: f64, new_x: f64, new_y: f64, factor: f64) {
        if self.heights.count == 0
            || ![old_x, old_y, new_x, new_y, factor]
                .iter()
                .all(|v| v.is_finite())
            || factor <= 0.0
        {
            return;
        }
        let old_x = old_x.clamp(0.0, f64::from(self.width));
        let new_x = new_x.clamp(0.0, f64::from(self.width));
        let old_y = old_y.clamp(0.0, f64::from(self.height));
        let new_y = new_y.clamp(0.0, f64::from(self.height));
        let zoom = (self.zoom * factor).clamp(1.0, MAX_ZOOM);
        if zoom == self.zoom && (old_x, old_y) == (new_x, new_y) {
            return;
        }
        let old = (self.pan_x, self.origin_y, self.zoom);
        let anchor = self.capture(old_x, old_y);
        self.zoom = zoom;
        self.place_anchor(anchor, new_x, new_y);
        if (self.pan_x, self.origin_y, self.zoom) != old {
            if old_y != new_y {
                self.forward = old_y > new_y;
            }
            self.update_current();
            self.changed();
        }
    }

    pub fn go_to(&mut self, page: i32) {
        if self.heights.count == 0 {
            return;
        }
        let target = (page.max(0) as usize).min(self.heights.count - 1);
        let top = self.page_top(target).min(self.maximum_y());
        if self.current != target || self.origin_y != top {
            self.forward = if top != self.origin_y {
                top > self.origin_y
            } else {
                target > self.current
            };
            self.current = target;
            self.origin_y = top;
            self.changed();
        }
    }

    pub fn page(&self) -> i32 {
        if self.heights.count == 0 {
            -1
        } else {
            self.current as i32
        }
    }

    pub fn zoom(&self) -> f64 {
        self.zoom
    }

    pub fn generation(&self) -> u64 {
        self.generation
    }

    fn make_row(&self, page: usize, top: i64, height: i64, visible: bool) -> PlanRow {
        let width = i64::from(self.full_width());
        let left = -self.pan_x.round() as i64;
        let surface_h = i64::from(self.height);
        let (y0, y1) = if visible {
            ((-top).max(0), (surface_h - top).min(height))
        } else if top < 0 {
            ((height - surface_h).max(0), height)
        } else {
            (0, height.min(surface_h))
        };
        let (crop_x, crop_w) = crop_axis(-left, -left + i64::from(self.width), width, self.width);
        let (crop_y, crop_h) = crop_axis(y0, y1, height, self.height);
        [
            page as i32,
            left as i32,
            top.clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32,
            width as i32,
            height as i32,
            crop_x,
            crop_y,
            crop_w,
            crop_h,
            i32::from(visible),
        ]
    }

    fn prefetch(&mut self, page: usize, ahead: bool) {
        let top = pixels(self.page_top(page) - self.origin_y);
        let height = pixels(self.page_height(page)).max(1);
        let distance = if top < 0 {
            -(top + height)
        } else {
            top - i64::from(self.height)
        };
        let reach = i64::from(self.height).max(pixels(self.gap)) * if ahead { 2 } else { 1 };
        if distance <= reach {
            self.rows.push(self.make_row(page, top, height, false));
        }
    }

    pub fn plan(&mut self) -> &[PlanRow] {
        if !self.dirty {
            return &self.rows;
        }
        self.dirty = false;
        self.rows.clear();
        if self.heights.count == 0 {
            return &self.rows;
        }

        let (at_origin, mut top) = self
            .heights
            .locate(self.origin_y, self.full_width(), self.gap);
        let mut page = at_origin;
        let end = self.origin_y + i128::from(self.height) * UNIT;
        while page < self.heights.count && top < end {
            let height = self.page_height(page);
            let top_px = pixels(top - self.origin_y);
            let height_px = pixels(height).max(1);
            if top_px < i64::from(self.height) && top_px + height_px > 0 {
                self.rows.push(self.make_row(page, top_px, height_px, true));
            }
            top += height + self.gap;
            page += 1;
        }
        let neighbours = if let (Some(first), Some(last)) = (self.rows.first(), self.rows.last()) {
            let (first, last) = (first[0] as usize, last[0] as usize);
            let current = self.current.clamp(first, last) - first;
            if self.forward {
                self.rows[..current].reverse();
                self.rows.rotate_left(current);
            } else {
                self.rows[..=current].reverse();
            }
            (
                first.checked_sub(1),
                (last + 1 < self.heights.count).then_some(last + 1),
            )
        } else {
            // A tiny surface can fit entirely inside a page gutter.
            (
                Some(at_origin),
                (at_origin + 1 < self.heights.count).then_some(at_origin + 1),
            )
        };
        let (ahead, behind) = if self.forward {
            (neighbours.1, neighbours.0)
        } else {
            neighbours
        };
        if let Some(page) = ahead {
            self.prefetch(page, true);
        }
        if let Some(page) = behind {
            self.prefetch(page, false);
        }
        &self.rows
    }
}

// Quantized overscan lets a completed patch serve subsequent small movements.
// Each edge adds less than two grid cells, even at maximum zoom.
fn crop_axis(start: i64, end: i64, full: i64, screen: i32) -> (i32, i32) {
    let grid = i64::from((screen / 8).clamp(1, 128));
    let low = ((start - grid).div_euclid(grid) * grid).clamp(0, full - 1);
    let high = (((end + 2 * grid - 1).div_euclid(grid)) * grid).clamp(low + 1, full);
    (low as i32, (high - low) as i32)
}

mod ffi;
#[cfg(test)]
mod tests;
