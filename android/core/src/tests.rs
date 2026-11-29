// SPDX-License-Identifier: AGPL-3.0-only
use super::*;

fn view(pages: i32) -> Viewport {
    Viewport::new(pages, 400, 500, 1.0, 1.0)
}

fn visible(v: &mut Viewport) -> Vec<(i32, i32, i32)> {
    let mut pages: Vec<_> = v
        .plan()
        .iter()
        .filter(|r| r[9] == 1)
        .map(|r| (r[0], r[2], r[4]))
        .collect();
    pages.sort_unstable();
    pages
}

fn same_point(a: Anchor, b: Anchor) {
    assert_eq!(a.page, b.page);
    assert!((a.x_fraction - b.x_fraction).abs() < 1e-8);
    assert!((a.page_fraction - b.page_fraction).abs() < 1e-8);
    assert_eq!(a.after_page, b.after_page);
}

#[test]
fn width_fit_and_continuous_mixed_proportions() {
    let mut v = view(4);
    v.set_ratio(1, 2.0);
    v.set_ratio(2, 0.5);
    assert_eq!(v.zoom(), 1.0);
    assert_eq!(visible(&mut v), vec![(0, 0, 400), (1, 408, 200)]);
    v.scroll_by(1234.0, 390.0);
    assert_eq!(
        visible(&mut v),
        vec![(0, -390, 400), (1, 18, 200), (2, 226, 800)]
    );
    assert!(v.plan().iter().all(|r| r[1] == 0 && r[3] == 400));
    v.scroll_by(0.0, 18.0);
    assert_eq!(v.page(), 1);
    assert_eq!(v.plan()[0][0], 1);
}

#[test]
fn moving_pinch_focus_and_incremental_scale_preserve_the_page_point() {
    let mut v = view(12);
    v.go_to(4);
    v.scroll_by(0.0, 125.25);
    let anchor = v.capture(220.0, 170.0);
    v.pinch(220.0, 170.0, 190.0, 100.0, 2.0);
    assert_eq!(v.zoom(), 2.0);
    same_point(anchor, v.capture(190.0, 100.0));
    let anchor = v.capture(190.0, 100.0);
    v.pinch(190.0, 100.0, 212.0, 147.0, 1.5);
    assert_eq!(v.zoom(), 3.0);
    same_point(anchor, v.capture(212.0, 147.0));
    let anchor = v.capture(212.0, 147.0);
    v.pinch(212.0, 147.0, 204.0, 143.0, 1.0);
    same_point(anchor, v.capture(204.0, 143.0));
}

#[test]
fn pinch_preserves_the_second_visible_page_and_gutter() {
    let mut v = view(5);
    v.set_ratio(0, 2.0);
    let anchor = v.capture(100.0, 255.0);
    assert_eq!(anchor.page, 1);
    v.pinch(100.0, 255.0, 98.0, 230.0, 3.0);
    same_point(anchor, v.capture(98.0, 230.0));
    v.go_to(1);
    v.scroll_by(0.0, -4.0);
    let gutter = v.capture(100.0, 0.0);
    assert_eq!(gutter.page, 0);
    assert_eq!(gutter.after_page, subpixels(4.0));
    v.pinch(100.0, 0.0, 100.0, 0.0, 0.75);
    same_point(gutter, v.capture(100.0, 0.0));
}

#[test]
fn clamps_scroll_and_zoom_and_accumulates_subpixel_deltas() {
    let mut v = view(4);
    v.pinch(150.0, 180.0, 150.0, 180.0, 600.0);
    assert_eq!(v.zoom(), MAX_ZOOM);
    v.scroll_by(f64::MAX, f64::MAX);
    assert_eq!(v.page(), 3);
    let r = *v.plan().iter().find(|r| r[0] == 3).unwrap();
    assert_eq!((r[1] + r[3], r[2] + r[4]), (400, 500));
    let ticket = v.generation();
    v.scroll_by(1000.0, 1000.0);
    assert_eq!(v.generation(), ticket);
    v.pinch(200.0, 250.0, 200.0, 250.0, 1e-200);
    v.scroll_by(-f64::MAX, -f64::MAX);
    assert_eq!(v.zoom(), 1.0);
    assert_eq!(v.origin_y, 0);
    assert_eq!(v.pan_x, 0.0);
    for _ in 0..8 {
        v.scroll_by(0.0, 0.125);
    }
    assert_eq!(v.plan()[0][2], -1);
}

#[test]
fn late_sizes_and_rotation_keep_the_top_reading_location() {
    let mut v = view(1000);
    v.go_to(820);
    v.scroll_by(0.0, 125.0);
    let before = v.plan().to_vec();
    let anchor = v.capture(200.0, 0.0);
    v.set_ratio(12, 0.05);
    assert_eq!(v.plan(), before);
    v.set_ratio(820, 0.5);
    same_point(anchor, v.capture(200.0, 0.0));
    assert_eq!(v.plan()[0][2], -250);
    let anchor = v.capture(200.0, 0.0);
    v.resize(640, 320);
    same_point(anchor, v.capture(320.0, 0.0));
    assert_eq!((v.plan()[0][2], v.plan()[0][3]), (-400, 640));
    v.pinch(320.0, 130.0, 320.0, 130.0, 2.0);
    let anchor = v.capture(320.0, 0.0);
    v.resize(310, 500);
    same_point(anchor, v.capture(155.0, 0.0));
}

#[test]
fn navigation_selects_short_pages_even_at_the_same_document_end() {
    let mut v = Viewport::new(8, 400, 500, 1.0, 4.0);
    v.go_to(6);
    let initial = v.origin_y;
    assert_eq!(v.page(), 6);
    assert_eq!(v.plan()[0][0], 6);
    v.go_to(v.page() + 1);
    assert_eq!(v.origin_y, initial);
    assert_eq!(v.page(), 7);
    assert_eq!(v.plan()[0][0], 7);
    for expected in (0..7).rev() {
        v.go_to(v.page() - 1);
        assert_eq!(v.page(), expected);
    }
    v.go_to(i32::MIN);
    assert_eq!(v.page(), 0);
    v.go_to(i32::MAX);
    assert_eq!(v.page(), 7);
    let last = v.plan()[0];
    assert_eq!(last[2] + last[4], 500);
}

#[test]
fn prioritizes_visible_pages_then_the_next_neighbour_in_the_scroll_direction() {
    let mut v = Viewport::new(100, 200, 220, 1.0, 1.0);
    v.go_to(50);
    v.scroll_by(0.0, 12.0);
    let pages = |v: &mut Viewport| v.plan().iter().map(|r| (r[0], r[9])).collect::<Vec<_>>();
    assert_eq!(pages(&mut v), [(50, 1), (51, 1), (52, 0), (49, 0)]);
    v.scroll_by(0.0, -3.0);
    assert_eq!(pages(&mut v), [(50, 1), (51, 1), (49, 0), (52, 0)]);
    v.set_ratio(50, 0.01);
    v.go_to(50);
    v.scroll_by(0.0, 1500.0);
    assert_eq!(pages(&mut v), [(50, 1)]);
}

#[test]
fn patches_cover_each_visible_pixel_in_page_space_and_stay_bounded_at_high_zoom() {
    let mut v = view(10);
    v.go_to(2);
    v.pinch(320.0, 321.0, 270.0, 202.0, 8.0);
    for dx in [0.0, 70.0, 5000.0, -410.0, -99999.0] {
        v.scroll_by(dx, 275.0);
        let rows = v.plan();
        assert!(rows.iter().any(|r| r[9] == 1));
        for &[_, left, top, w, h, x, y, cw, ch, shown] in rows {
            assert!(x >= 0 && y >= 0 && cw > 0 && ch > 0 && x + cw <= w && y + ch <= h);
            assert!(cw <= 400 + 4 * 50 && ch <= 500 + 4 * 62);
            if shown == 1 {
                assert!(x <= (-left).max(0) && x + cw >= (400 - left).min(w));
                assert!(y <= (-top).max(0) && y + ch >= (500 - top).min(h));
            } else if top < 0 {
                assert_eq!(y + ch, h);
            } else {
                assert_eq!(y, 0);
            }
        }
    }
}

#[test]
fn tickets_change_on_geometry_or_navigation_and_survive_no_op_inputs() {
    let mut v = view(40);
    let start = v.generation();
    v.plan();
    v.go_to(0);
    v.resize(400, 500);
    v.scroll_by(0.0, -999.0);
    v.set_ratio(1, 1.0);
    v.pinch(0.0, 0.0, 0.0, 0.0, 0.5);
    assert_eq!(start, v.generation());
    v.scroll_by(0.0, 75.0);
    let scrolled = v.generation();
    v.pinch(150.0, 125.0, 150.0, 125.0, 2.0);
    let zoomed = v.generation();
    v.go_to(12);
    let navigated = v.generation();
    v.set_ratio(3, 0.7);
    let measured = v.generation();
    v.resize(500, 400);
    let resized = v.generation();
    assert!(
        start < scrolled
            && scrolled < zoomed
            && zoomed < navigated
            && navigated < measured
            && measured < resized
    );
    v.plan();
    v.set_ratio(3, 0.7);
    assert_eq!(resized, v.generation());
}

#[test]
fn sparse_geometry_and_fractional_gestures_remain_accurate_at_distant_pages() {
    let mut v = Viewport::new(i32::MAX, 2048, 1024, 2.5, 0.0125);
    for p in [1, 49, 567_890_123, i32::MAX - 4] {
        v.set_ratio(p, 1.25);
    }
    assert_eq!(v.heights.measured.len(), 4);
    assert!(v.heights.tree.len() <= 4 * 31);
    v.go_to(i32::MAX - 3);
    v.scroll_by(0.0, 0.25);
    v.scroll_by(0.0, 0.25);
    v.scroll_by(0.0, 0.25);
    assert_eq!(v.page(), i32::MAX - 3);
    assert_eq!(v.plan()[0][2], -1);
    assert_eq!(
        v.origin_y - v.page_top(i32::MAX as usize - 3),
        subpixels(0.75)
    );
    v.scroll_by(0.0, f64::MAX);
    assert_eq!(v.page(), i32::MAX - 1);
    v.scroll_by(0.0, -f64::MAX);
    assert_eq!(v.page(), 0);
    v.set_ratio(49, 0.0125);
    assert_eq!(v.heights.measured.len(), 3);
}

#[test]
fn sparse_lookup_matches_sequential_geometry_after_replacing_and_cancelling_sizes() {
    let mut h = Heights::new(185, 1.0);
    for page in (0..185).step_by(3) {
        h.set(page, height_units(0.5).unwrap());
    }
    for page in (1..185).step_by(3) {
        h.set(page, height_units(2.0).unwrap());
    }
    for page in (0..185).step_by(7) {
        h.set(page, height_units(1.0).unwrap());
    }
    let mut top = 0;
    let gap = 7 * UNIT;
    for page in 0..185 {
        assert_eq!(h.top(page, 363, gap), top);
        assert_eq!(h.locate(top, 363, gap), (page, top));
        let next = top + h.get(page) * 363 + gap;
        assert_eq!(h.locate(next - 1, 363, gap), (page, top));
        top = next;
    }
    assert_eq!(h.top(185, 363, gap), top);
}

#[test]
fn invalid_empty_and_gutter_only_inputs_have_bounded_plans() {
    let mut empty = Viewport::new(-7, 0, -1, f32::NAN, f64::INFINITY);
    empty.go_to(7);
    empty.scroll_by(30.0, 200.0);
    empty.resize(450, 600);
    assert_eq!(empty.page(), -1);
    assert!(empty.plan().is_empty());
    let mut v = Viewport::new(3, 1, 1, 1.0, 1.0);
    let ticket = v.generation();
    v.set_ratio(-1, 2.0);
    v.set_ratio(42, 2.0);
    for invalid in [f64::NAN, f64::INFINITY, 0.0, -1.0] {
        v.set_ratio(0, invalid);
        v.pinch(0.0, 0.0, 0.0, 0.0, invalid);
    }
    v.scroll_by(f64::NAN, 140.0);
    assert_eq!(v.generation(), ticket);
    v.scroll_by(0.0, 4.0);
    assert_eq!(
        v.plan().iter().map(|r| (r[0], r[9])).collect::<Vec<_>>(),
        [(1, 0), (0, 0)]
    );
    v.resize(i32::MAX, i32::MAX);
    v.set_ratio(0, 1e-300);
    v.pinch(0.0, 0.0, 0.0, 0.0, f64::MAX);
    assert!(v
        .plan()
        .iter()
        .all(|r| r[3] > 0 && r[4] > 0 && r[7] > 0 && r[8] > 0));
}
