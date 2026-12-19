//! Small, antialiased line icons for the main Windows toolbar. Coordinates
//! are in a 20 × 20 view box. Each stroke has round joins and end caps.

pub(super) const SIZE: i32 = 17;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Glyph {
    Open,
    Previous,
    Next,
    ZoomOut,
    ZoomIn,
    Fit,
    Width,
    Find,
    Marker,
    Underline,
    Eraser,
    Undo,
    Redo,
    Save,
    Sign,
    Edit,
    Done,
}

// Keep one coverage mask per glyph at the current DPI. Hover, focus and
// enabled-state changes only need to recolor a small, reusable DIB buffer.
#[derive(Default)]
pub(super) struct Cache {
    side: usize,
    masks: Vec<(Glyph, Vec<u8>)>,
    pixels: Vec<u32>,
}

impl Cache {
    pub(super) fn pixels(&mut self, glyph: Glyph, side: usize, fg: u32, bg: u32) -> &[u32] {
        if self.side != side {
            self.side = side;
            self.masks.clear();
            self.pixels.resize(side * side, 0);
        }
        let mask = match self.masks.iter().find(|(g, _)| *g == glyph) {
            Some((_, mask)) => mask,
            None => {
                self.masks.push((glyph, glyph.mask(side)));
                &self.masks.last().unwrap().1
            }
        };
        // COLORREF is 0x00BBGGRR, a top-down 32-bit BI_RGB pixel is 0x00RRGGBB.
        let [r, g, b, _] = fg.to_le_bytes();
        let [br, bg, bb, _] = bg.to_le_bytes();
        for (pixel, &coverage) in self.pixels.iter_mut().zip(mask) {
            let a = u16::from(coverage);
            let mix =
                |f: u8, b: u8| ((u16::from(f) * a + u16::from(b) * (255 - a) + 127) / 255) as u8;
            *pixel = u32::from_le_bytes([mix(b, bb), mix(g, bg), mix(r, br), 0]);
        }
        &self.pixels
    }
}

impl Glyph {
    fn mask(self, side: usize) -> Vec<u8> {
        let mut mask = vec![0; side * side];
        let scale = side as f32 / 20.;
        let mirror = matches!(self, Self::Next | Self::Redo);
        let project_x = |x: f32| if mirror { 20. - x } else { x };
        let coverage = |distance: f32| ((0.5 + scale * (0.9 - distance)) * 255. + 0.5) as u8;
        // Distance to the nearest point on each segment, with a one-pixel
        // coverage ramp at the edge of the 1.8-unit stroke.
        let mut stroke = |points: &[(f32, f32)]| {
            for pair in points.windows(2) {
                let (x, y) = (project_x(pair[0].0), pair[0].1);
                let (dx, dy) = (project_x(pair[1].0) - x, pair[1].1 - y);
                let len2 = dx * dx + dy * dy;
                for (j, row) in mask.chunks_exact_mut(side).enumerate() {
                    let v = (j as f32 + 0.5) / scale - y;
                    if v < dy.min(0.) - 1.5 || v > dy.max(0.) + 1.5 {
                        continue;
                    }
                    for (i, alpha) in row.iter_mut().enumerate() {
                        let u = (i as f32 + 0.5) / scale - x;
                        let t = ((u * dx + v * dy) / len2).clamp(0., 1.);
                        let (u, v) = (u - t * dx, v - t * dy);
                        *alpha = (*alpha).max(coverage((u * u + v * v).sqrt()));
                    }
                }
            }
        };
        match self {
            Self::Open => {
                stroke(&[
                    (2., 16.),
                    (2., 3.5),
                    (8., 3.5),
                    (10., 5.5),
                    (17., 5.5),
                    (17., 8.),
                ]);
                stroke(&[(2., 16.), (5., 8.), (18., 8.), (16., 16.), (2., 16.)]);
            }
            Self::Previous | Self::Next => stroke(&[(12.5, 4.), (6.5, 10.), (12.5, 16.)]),
            Self::ZoomOut | Self::ZoomIn | Self::Find => {
                stroke(&[(13., 13.), (18., 18.)]);
                if self != Self::Find {
                    stroke(&[(5.6, 8.5), (11.4, 8.5)]);
                }
                if self == Self::ZoomIn {
                    stroke(&[(8.5, 5.6), (8.5, 11.4)]);
                }
                for (i, alpha) in mask.iter_mut().enumerate() {
                    let x = ((i % side) as f32 + 0.5) / scale - 8.5;
                    let y = ((i / side) as f32 + 0.5) / scale - 8.5;
                    let d = ((x * x + y * y).sqrt() - 6.5).abs();
                    *alpha = (*alpha).max(coverage(d));
                }
            }
            Self::Fit => {
                stroke(&[(5., 2.), (2., 2.), (2., 6.)]);
                stroke(&[(15., 2.), (18., 2.), (18., 6.)]);
                stroke(&[(5., 18.), (2., 18.), (2., 14.)]);
                stroke(&[(15., 18.), (18., 18.), (18., 14.)]);
                stroke(&[
                    (6.5, 5.5),
                    (13.5, 5.5),
                    (13.5, 14.5),
                    (6.5, 14.5),
                    (6.5, 5.5),
                ]);
            }
            Self::Width => {
                stroke(&[(2., 3.5), (2., 16.5)]);
                stroke(&[(18., 3.5), (18., 16.5)]);
                stroke(&[(4.6, 10.), (15.4, 10.)]);
                stroke(&[(7.6, 7.), (4.6, 10.), (7.6, 13.)]);
                stroke(&[(12.4, 7.), (15.4, 10.), (12.4, 13.)]);
            }
            Self::Marker => {
                stroke(&[
                    (4.1, 10.3),
                    (13.5, 1.5),
                    (18.5, 6.4),
                    (9.6, 15.8),
                    (8.6, 14.8),
                    (6.7, 14.8),
                    (5.1, 13.2),
                    (5.1, 11.3),
                    (4.1, 10.3),
                ]);
                stroke(&[(5., 9.4), (10.5, 14.9)]);
                stroke(&[(5.2, 12.8), (2.3, 15.7), (5.4, 15.7), (6.7, 14.4)]);
            }
            Self::Underline => {
                stroke(&[
                    (4.5, 2.7),
                    (4.5, 8.6),
                    (4.9, 10.7),
                    (6.1, 12.5),
                    (7.9, 13.7),
                    (10., 14.1),
                    (12.1, 13.7),
                    (13.9, 12.5),
                    (15.1, 10.7),
                    (15.5, 8.6),
                    (15.5, 2.7),
                ]);
                stroke(&[(3.4, 17.3), (16.6, 17.3)]);
            }
            Self::Eraser => {
                stroke(&[
                    (2., 12.2),
                    (11.4, 2.8),
                    (18., 9.4),
                    (11.2, 17.),
                    (6.1, 17.),
                    (2., 12.2),
                ]);
                stroke(&[(6.2, 7.4), (13.5, 14.7)]);
                stroke(&[(11., 17.), (18., 17.)]);
            }
            Self::Undo | Self::Redo => {
                stroke(&[(6.3, 3.8), (2., 8.), (6.3, 12.2)]);
                stroke(&[
                    (2., 8.),
                    (11.8, 8.),
                    (13.9, 8.4),
                    (15.6, 9.6),
                    (16.8, 11.3),
                    (17.2, 13.4),
                    (17.2, 16.),
                ]);
            }
            Self::Save => {
                stroke(&[
                    (2.5, 2.5),
                    (13.7, 2.5),
                    (17.5, 6.3),
                    (17.5, 17.5),
                    (2.5, 17.5),
                    (2.5, 2.5),
                ]);
                stroke(&[(6., 2.5), (6., 7.5), (13., 7.5), (13., 2.5)]);
                stroke(&[(6., 17.5), (6., 10.8), (14., 10.8), (14., 17.5)]);
            }
            Self::Sign => {
                stroke(&[
                    (3., 17.),
                    (5.3, 7.2),
                    (11.4, 4.3),
                    (14.5, 1.6),
                    (18.4, 5.5),
                    (15.7, 8.6),
                    (12.8, 14.6),
                    (3., 17.),
                    (8.3, 11.7),
                ]);
                stroke(&[(11.4, 4.3), (15.7, 8.6)]);
                stroke(&[(8., 10.6), (9.4, 9.2), (10.8, 10.6), (9.4, 12.), (8., 10.6)]);
                stroke(&[(10.3, 17.7), (17.8, 17.7)]);
            }
            Self::Edit => {
                stroke(&[
                    (2., 18.),
                    (3., 13.6),
                    (15., 1.8),
                    (18.4, 5.),
                    (6.6, 17.1),
                    (2., 18.),
                ]);
                stroke(&[(12., 4.7), (15.5, 8.2)]);
                stroke(&[(10.5, 17.5), (18., 17.5)]);
            }
            Self::Done => stroke(&[(3., 10.), (7.5, 14.5), (17., 5.)]),
        }
        mask
    }
}

#[cfg(test)]
mod tests {
    use super::{Cache, Glyph::*, SIZE};
    use std::collections::HashSet;

    #[test]
    fn toolbar_icons_remain_distinct_at_common_scales() {
        let mut cache = Cache::default();
        for dpi in [96, 120, 144, 192, 288] {
            let side = ((SIZE * dpi + 48) / 96) as usize;
            let mut shapes = HashSet::new();
            for glyph in [
                Open, Previous, Next, ZoomOut, ZoomIn, Fit, Width, Find, Marker, Underline, Eraser,
                Undo, Redo, Save, Sign, Edit, Done,
            ] {
                let pixels = cache.pixels(glyph, side, 0xffffff, 0);
                assert_eq!(pixels.len(), side * side);
                assert!(pixels.contains(&0) && pixels.contains(&0xffffff));
                assert!(pixels.iter().any(|&p| p > 0 && p < 0xffffff));
                assert!(shapes.insert(pixels.to_vec()), "{glyph:?} at {dpi} DPI");
            }
            assert_eq!(cache.masks.len(), shapes.len());
        }
    }

    #[test]
    fn recoloring_reuses_geometry_and_converts_colorref_to_dib() {
        let mut cache = Cache::default();
        let side = SIZE as usize;
        let first = cache.pixels(Sign, side, 0x242616, 0xcddb9c).to_vec();
        assert!(first.contains(&0x162624) && first.contains(&0x9cdbcd));
        assert_ne!(cache.pixels(Sign, side, 0xcddb9c, 0x3f4430), first);
        assert_eq!(cache.pixels(Sign, side, 0x242616, 0xcddb9c), first);
        assert_eq!(cache.masks.len(), 1);
    }
}
