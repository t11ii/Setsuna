//! The Windows viewer offers a same-folder save only for a hand-placed box.
use crate::highlight::UnitRect;
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};

pub(crate) fn signed_name(source: &Path, number: u32) -> OsString {
    let mut name = source
        .file_stem()
        .unwrap_or(OsStr::new("document"))
        .to_owned();
    name.push("-signed");
    if number > 1 {
        name.push(format!("-{number}"));
    }
    name.push(".pdf");
    name
}

pub(crate) fn save_beside(source: &Path, bytes: &[u8]) -> Result<PathBuf, String> {
    // Reserve the name with the final move. A collision must never overwrite
    // another copy or ask the certificate provider to sign the PDF again.
    let mut file = crate::stage_copy(source, bytes)?;
    for number in 1..=u32::MAX {
        let path = source.with_file_name(signed_name(source, number));
        match file.persist_noclobber(&path) {
            Ok(_) => return Ok(path),
            Err(e) if e.error.kind() == std::io::ErrorKind::AlreadyExists => file = e.file,
            Err(e) => return Err(format!("Could not save {}. {e}", path.display())),
        }
    }
    Err("No available name for the signed copy.".into())
}

#[derive(Clone, Copy)]
pub(crate) struct DrawnBox {
    pub page: u32,
    pub area: UnitRect,
    pub end_right: bool,
    pub end_bottom: bool,
}

impl DrawnBox {
    pub fn matches_page(self, page: u32, area: Option<UnitRect>) -> bool {
        self.page == page && Some(self.area) == area
    }

    /// Stay close to the released corner. Flip at the viewport edge and
    /// keep the signature visible even at high DPI or near the page footer.
    pub fn button_position(
        self,
        [left, top, right, bottom]: [i32; 4],
        (width, height): (i32, i32),
        (w, h): (i32, i32),
        gap: i32,
    ) -> Option<(i32, i32)> {
        if left < 0
            || top < 0
            || right > width
            || bottom > height
            || width < w + 2 * gap
            || height < h + 2 * gap
        {
            return None;
        }
        let x = if self.end_right { right - w } else { left }.clamp(gap, width - w - gap);
        let below = bottom + gap;
        let above = top - gap - h;
        let vertical = if self.end_bottom {
            [below, above]
        } else {
            [above, below]
        };
        for y in vertical {
            if y >= gap && y + h <= height - gap {
                return Some((x, y));
            }
        }
        let y = if self.end_bottom { bottom - h } else { top }.clamp(gap, height - h - gap);
        let after = right + gap;
        let before = left - gap - w;
        let horizontal = if self.end_right {
            [after, before]
        } else {
            [before, after]
        };
        if let Some(x) = horizontal
            .into_iter()
            .find(|x| *x >= gap && *x + w <= width - gap)
        {
            return Some((x, y));
        }
        // A nearly full-canvas box can leave no room outside its border.
        Some((x, y))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn concurrent_signed_copies_preserve_the_original_and_existing_names() {
        let dir = tempfile::tempdir().unwrap();
        let original = dir.path().join("契約 & 添付.v2.PDF");
        std::fs::write(&original, b"original").unwrap();
        let first = save_beside(&original, b"first").unwrap();
        assert_eq!(first, dir.path().join("契約 & 添付.v2-signed.pdf"));
        let mut copies = std::thread::scope(|scope| {
            let jobs = [b"alice", b"carol"].map(|bytes| {
                let original = &original;
                scope.spawn(move || {
                    let output = save_beside(original, bytes).unwrap();
                    assert_eq!(std::fs::read(&output).unwrap(), bytes);
                    output
                })
            });
            jobs.map(|job| job.join().unwrap())
        });
        copies.sort();
        assert_eq!(
            copies,
            [
                dir.path().join("契約 & 添付.v2-signed-2.pdf"),
                dir.path().join("契約 & 添付.v2-signed-3.pdf")
            ]
        );
        assert_eq!(std::fs::read(original).unwrap(), b"original");
        assert_eq!(std::fs::read(first).unwrap(), b"first");
        assert_eq!(dir.path().read_dir().unwrap().count(), 4);
    }

    #[test]
    fn failed_save_does_not_write_to_another_directory() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("missing").join("test.pdf");
        assert!(save_beside(&path, b"signed").is_err());
        assert_eq!(dir.path().read_dir().unwrap().count(), 0);
    }

    fn drawn() -> DrawnBox {
        DrawnBox {
            page: 2,
            area: UnitRect {
                left: 0.1,
                top: 0.2,
                right: 0.6,
                bottom: 0.3,
            },
            end_right: true,
            end_bottom: true,
        }
    }

    #[test]
    fn unrelated_page_or_previous_rectangle_is_not_a_target() {
        let b = drawn();
        assert!(b.matches_page(2, Some(b.area)));
        assert!(!b.matches_page(1, Some(b.area)));
        assert!(!b.matches_page(2, None));
        assert!(!b.matches_page(
            2,
            Some(UnitRect {
                left: 0.2,
                ..b.area
            })
        ));
    }

    #[test]
    fn action_tracks_the_release_corner_and_flips_at_the_page_edge() {
        let b = drawn();
        for scale in [1, 2, 3] {
            let place = |b: DrawnBox, r: [i32; 4]| {
                b.button_position(
                    r.map(|n| n * scale),
                    (600 * scale, 440 * scale),
                    (124 * scale, 34 * scale),
                    6 * scale,
                )
            };
            assert_eq!(
                place(b, [100, 120, 350, 220]),
                Some((226 * scale, 226 * scale))
            );
            assert_eq!(
                place(
                    DrawnBox {
                        end_right: false,
                        end_bottom: false,
                        ..b
                    },
                    [100, 120, 350, 220]
                ),
                Some((100 * scale, 80 * scale))
            );
            assert_eq!(
                place(b, [300, 360, 600, 439]),
                Some((470 * scale, 320 * scale))
            );
            assert_eq!(place(b, [0, 0, 200, 440]), Some((206 * scale, 400 * scale)));
            assert_eq!(place(b, [0, 0, 600, 440]), Some((470 * scale, 400 * scale)));
            assert_eq!(place(b, [0, 500, 600, 540]), None);
        }
    }
}
