//! Shape the full signer name with Core Text, including native fallback fonts.
use super::NameMask;
use std::ffi::c_void;

unsafe extern "C" {
    fn sumi_render_name_mask(
        bytes: *const u8,
        length: usize,
        width: *mut u32,
        height: *mut u32,
    ) -> *mut u8;
    fn free(allocation: *mut c_void);
}

pub(super) fn render(name: &str) -> Result<NameMask, String> {
    let (mut width, mut height) = (0, 0);
    // The native helper returns malloc-owned width × height bytes, bounded to 8 MiB.
    let pixels =
        unsafe { sumi_render_name_mask(name.as_ptr(), name.len(), &mut width, &mut height) };
    if pixels.is_null() {
        return Err("macOS のフォントで証明書の表示名を描画できませんでした。".into());
    }
    let coverage = unsafe {
        let bytes = std::slice::from_raw_parts(pixels, width as usize * height as usize).to_vec();
        free(pixels.cast());
        bytes
    };
    Ok(NameMask {
        width,
        height,
        coverage,
    })
}
